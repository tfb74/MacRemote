//! One running session's media (D32 stage 2): the native WebRTC connection, the video thread
//! (capture → NV12 → H.264) and the control channel (input, video limits).

use super::encode::{Encoded, Rate};
use super::inject::Injector;
use super::rtc::{HostPeer, PeerEvent};
use crate::proto::messages::SignalMessage;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::sync::mpsc;

/// What the session needs from the server.
pub trait Link: Send + Sync + 'static {
    /// Offer and candidates for the client.
    fn signal(&self, message: SignalMessage);
    /// The connection failed or closed.
    fn ended(&self);
}

/// Shared between the control task and the video thread.
pub struct VideoState {
    pub rate: Mutex<Rate>,
    pub paused: AtomicBool,
    pub key_frame: AtomicBool,
    pub stop: AtomicBool,
    /// Captured size, known once the video thread has started.
    pub size: Mutex<Option<(usize, usize)>>,
}

impl VideoState {
    fn new() -> Arc<Self> {
        Arc::new(VideoState {
            rate: Mutex::new(Rate::DEFAULT),
            paused: AtomicBool::new(false),
            key_frame: AtomicBool::new(true),
            stop: AtomicBool::new(false),
            size: Mutex::new(None),
        })
    }

    /// `videoLimits{_0:{maxFramesPerSecond, maxPixelDimension, maxBitrateKbps, isPaused}}`.
    pub fn apply_limits(&self, limits: &Value) {
        let fps = limits["maxFramesPerSecond"].as_u64().unwrap_or(30) as u32;
        let kbps = limits["maxBitrateKbps"].as_u64().unwrap_or(8_000) as u32;
        *self.rate.lock().unwrap() = Rate::clamped(fps, kbps);
        let paused = limits["isPaused"].as_bool().unwrap_or(false);
        if self.paused.swap(paused, Ordering::SeqCst) && !paused {
            self.key_frame.store(true, Ordering::SeqCst);
        }
    }
}

/// `displays` as the Mac host sends it; one display in stage 1 (primary monitor).
pub fn displays_message(width: usize, height: usize) -> Value {
    json!({ "displays": { "_0": [{ "id": 1, "name": "Display", "width": width as f64, "height": height as f64 }], "activeID": 1 } })
}

pub struct MediaSession {
    peer: Mutex<Option<Arc<HostPeer>>>,
    /// Answer and candidates, applied in order once the connection exists.
    signals: mpsc::UnboundedSender<SignalMessage>,
    video: Arc<VideoState>,
    tasks: Mutex<Vec<tokio::task::JoinHandle<()>>>,
}

impl MediaSession {
    pub fn start(link: Arc<dyn Link>) -> Arc<Self> {
        let (signals, mut incoming) = mpsc::unbounded_channel();
        let session = Arc::new(MediaSession { peer: Mutex::new(None), signals, video: VideoState::new(), tasks: Mutex::new(Vec::new()) });
        let (events_tx, mut events) = mpsc::unbounded_channel();
        let (frames_tx, mut frames) = mpsc::channel::<(Encoded, Duration)>(4);
        let me = Arc::clone(&session);
        let main = super::spawn(async move {
            let peer = match HostPeer::start(events_tx).await {
                Ok(peer) => peer,
                Err(e) => {
                    log::error!("host media: no peer connection: {e}");
                    link.ended();
                    return;
                }
            };
            *me.peer.lock().unwrap() = Some(Arc::clone(&peer));
            let receiver = Arc::clone(&peer);
            me.tasks.lock().unwrap().push(tokio::spawn(async move {
                while let Some(message) = incoming.recv().await {
                    receiver.handle(message).await;
                }
            }));
            let sender = Arc::clone(&peer);
            me.tasks.lock().unwrap().push(tokio::spawn(async move {
                while let Some((frame, duration)) = frames.recv().await {
                    sender.send_video(frame.data, duration).await;
                }
            }));
            let mut injector = Injector::default();
            let mut video_started = false;
            while let Some(event) = events.recv().await {
                match event {
                    PeerEvent::Signal(message) => link.signal(message),
                    PeerEvent::Connected if !video_started => {
                        video_started = true;
                        start_video(Arc::clone(&me.video), frames_tx.clone());
                    }
                    PeerEvent::Connected => {}
                    PeerEvent::Closed => break,
                    PeerEvent::ControlOpen => {
                        // The size comes from the video thread; wait for it briefly.
                        for _ in 0..50 {
                            if me.video.size.lock().unwrap().is_some() {
                                break;
                            }
                            tokio::time::sleep(Duration::from_millis(40)).await;
                        }
                        let (w, h) = me.video.size.lock().unwrap().unwrap_or_else(primary_size);
                        peer.send_control(displays_message(w, h).to_string().as_bytes()).await;
                    }
                    PeerEvent::Control(data) => {
                        let Ok(message) = serde_json::from_slice::<Value>(&data) else { continue };
                        if let Some(limits) = message.get("videoLimits") {
                            me.video.apply_limits(&limits["_0"]);
                        } else if let Some(input) = super::input::parse(&message) {
                            injector.apply(input);
                        }
                    }
                    PeerEvent::Files { .. } => {
                        log::info!("host media: file transfer to Windows not supported yet");
                    }
                    PeerEvent::KeyFrame => me.video.key_frame.store(true, Ordering::SeqCst),
                }
            }
            injector.release_all();
            me.video.stop.store(true, Ordering::SeqCst);
            link.ended();
        });
        session.tasks.lock().unwrap().push(main);
        session
    }

    pub fn handle(&self, message: SignalMessage) {
        let _ = self.signals.send(message);
    }

    pub async fn stop(&self) {
        self.video.stop.store(true, Ordering::SeqCst);
        let peer = self.peer.lock().unwrap().take();
        if let Some(peer) = peer {
            peer.close().await;
        }
        for task in self.tasks.lock().unwrap().drain(..) {
            task.abort();
        }
    }
}

fn primary_size() -> (usize, usize) {
    let r = super::inject::captured_monitor_size();
    (r.0.max(1), r.1.max(1))
}

#[cfg(windows)]
fn start_video(state: Arc<VideoState>, frames: mpsc::Sender<(Encoded, Duration)>) {
    use super::capture::Capturer;
    use super::convert::{bgra_to_nv12, even, Bgra};
    use super::encode::Encoder;
    std::thread::spawn(move || {
        let mut capturer = None;
        let mut encoder: Option<Encoder> = None;
        let mut nv12 = Vec::new();
        let mut applied = Rate::DEFAULT;
        let mut next = std::time::Instant::now();
        while !state.stop.load(Ordering::SeqCst) {
            let rate = *state.rate.lock().unwrap();
            let interval = Duration::from_secs_f64(1.0 / rate.fps as f64);
            let now = std::time::Instant::now();
            if next > now {
                std::thread::sleep(next - now);
            }
            next = std::time::Instant::now() + interval;
            if state.paused.load(Ordering::SeqCst) {
                continue;
            }
            if capturer.is_none() {
                match Capturer::new() {
                    Ok(c) => capturer = Some(c),
                    Err(e) => {
                        // Secure desktop (UAC, lock screen) or mode change: try again shortly.
                        log::warn!("host capture: {e}");
                        std::thread::sleep(Duration::from_millis(500));
                        continue;
                    }
                }
            }
            let frame = match capturer.as_mut().unwrap().next(0) {
                Ok(frame) => frame,
                Err(e) => {
                    log::warn!("host capture lost: {e}");
                    capturer = None;
                    continue;
                }
            };
            let size = even(frame.width, frame.height);
            *state.size.lock().unwrap() = Some((frame.width, frame.height));
            if encoder.as_ref().map(|e| e.size()) != Some(size) {
                encoder = match Encoder::new(size.0, size.1, rate) {
                    Ok(e) => Some(e),
                    Err(e) => {
                        log::error!("host encoder: {e}");
                        std::thread::sleep(Duration::from_secs(1));
                        continue;
                    }
                };
                applied = rate;
            }
            let enc = encoder.as_mut().unwrap();
            if rate != applied {
                enc.set_rate(rate);
                applied = rate;
            }
            if state.key_frame.swap(false, Ordering::SeqCst) {
                enc.request_key_frame();
            }
            bgra_to_nv12(&Bgra { data: &frame.data, width: frame.width, height: frame.height, stride: frame.stride() }, &mut nv12);
            match enc.encode(&nv12) {
                Ok(out) => {
                    for encoded in out {
                        // Behind (slow network): drop, the next key frame request recovers.
                        if frames.try_send((encoded, interval)).is_err() {
                            state.key_frame.store(true, Ordering::SeqCst);
                        }
                    }
                }
                Err(e) => {
                    log::error!("host encode: {e}");
                    encoder = None;
                }
            }
        }
    });
}

/// Elsewhere (tests on the Mac) a video source can be plugged in; none by default.
#[cfg(not(windows))]
fn start_video(_state: Arc<VideoState>, _frames: mpsc::Sender<(Encoded, Duration)>) {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn limits_pause_and_resume_with_key_frame() {
        let state = VideoState::new();
        state.key_frame.store(false, Ordering::SeqCst);
        state.apply_limits(&json!({"maxFramesPerSecond": 15, "maxPixelDimension": 1920, "maxBitrateKbps": 2000, "isPaused": true}));
        assert_eq!(*state.rate.lock().unwrap(), Rate { fps: 15, bitrate_kbps: 2000 });
        assert!(state.paused.load(Ordering::SeqCst));
        assert!(!state.key_frame.load(Ordering::SeqCst));
        state.apply_limits(&json!({"maxFramesPerSecond": 30, "maxBitrateKbps": 8000, "isPaused": false}));
        assert!(state.key_frame.load(Ordering::SeqCst));
    }

    #[test]
    fn displays_message_matches_the_swift_form() {
        assert_eq!(
            displays_message(1920, 1080),
            json!({"displays": {"_0": [{"id": 1, "name": "Display", "width": 1920.0, "height": 1080.0}], "activeID": 1}})
        );
    }

    /// A real WebRTC connection on this machine: offer, answer and trickled candidates through
    /// the `Link`, `control` opens and carries `displays`, and H.264 samples arrive as RTP.
    #[tokio::test(flavor = "multi_thread")]
    async fn loopback_connection_carries_control_and_video() {
        use rtc::peer_connection::configuration::interceptor_registry::{register_default_interceptors, Registry};
        use rtc::peer_connection::configuration::media_engine::MediaEngine;
        use rtc::peer_connection::sdp::RTCSessionDescription;
        use rtc::peer_connection::transport::RTCIceCandidateInit;
        use webrtc::data_channel::{DataChannel, DataChannelEvent};
        use webrtc::media_stream::track_remote::{TrackRemote, TrackRemoteEvent};
        use webrtc::peer_connection::{PeerConnection, PeerConnectionBuilder, PeerConnectionEventHandler, RTCPeerConnectionIceEvent};

        struct TestLink(mpsc::UnboundedSender<SignalMessage>);
        impl Link for TestLink {
            fn signal(&self, message: SignalMessage) {
                let _ = self.0.send(message);
            }
            fn ended(&self) {}
        }

        enum Seen {
            Candidate(SignalMessage),
            Control(String),
            Rtp,
        }
        struct Client(mpsc::UnboundedSender<Seen>);
        #[async_trait::async_trait]
        impl PeerConnectionEventHandler for Client {
            async fn on_ice_candidate(&self, event: RTCPeerConnectionIceEvent) {
                let Ok(init) = event.candidate.to_json() else { return };
                let _ = self.0.send(Seen::Candidate(SignalMessage::Candidate {
                    sdp: init.candidate,
                    sdp_mline_index: init.sdp_mline_index.unwrap_or(0) as i32,
                    sdp_mid: init.sdp_mid,
                }));
            }
            async fn on_data_channel(&self, channel: Arc<dyn DataChannel>) {
                let seen = self.0.clone();
                tokio::spawn(async move {
                    if channel.label().await.ok().as_deref() != Some("control") {
                        return;
                    }
                    while let Some(event) = channel.poll().await {
                        if let DataChannelEvent::OnMessage(m) = event {
                            let _ = seen.send(Seen::Control(String::from_utf8_lossy(&m.data).into_owned()));
                        }
                    }
                });
            }
            async fn on_track(&self, track: Arc<dyn TrackRemote>) {
                let seen = self.0.clone();
                tokio::spawn(async move {
                    while let Some(event) = track.poll().await {
                        if let TrackRemoteEvent::OnRtpPacket(_) = event {
                            let _ = seen.send(Seen::Rtp);
                        }
                    }
                });
            }
        }

        let (to_client, mut from_host) = mpsc::unbounded_channel();
        let session = MediaSession::start(Arc::new(TestLink(to_client)));
        let Some(SignalMessage::Offer { sdp }) = from_host.recv().await else { panic!("no offer") };

        let (seen_tx, mut seen) = mpsc::unbounded_channel();
        let mut media = MediaEngine::default();
        media.register_default_codecs().unwrap();
        let registry = register_default_interceptors(Registry::new(), &mut media).unwrap();
        let client = PeerConnectionBuilder::new()
            .with_media_engine(media)
            .with_interceptor_registry(registry)
            .with_handler(Arc::new(Client(seen_tx)))
            .with_udp_addrs(vec!["127.0.0.1:0".to_string()])
            .build()
            .await
            .unwrap();
        client.set_remote_description(RTCSessionDescription::offer(sdp).unwrap()).await.unwrap();
        let answer = client.create_answer(None).await.unwrap();
        session.handle(SignalMessage::Answer { sdp: answer.sdp.clone() });
        client.set_local_description(answer).await.unwrap();

        let deadline = tokio::time::Instant::now() + Duration::from_secs(20);
        let (mut displays, mut rtp, mut sending) = (false, false, false);
        while !(displays && rtp) {
            tokio::select! {
                Some(message) = from_host.recv() => {
                    if let SignalMessage::Candidate { sdp, sdp_mline_index, sdp_mid } = message {
                        let init = RTCIceCandidateInit { candidate: sdp, sdp_mid, sdp_mline_index: Some(sdp_mline_index as u16), ..Default::default() };
                        let _ = client.add_ice_candidate(init).await;
                    }
                }
                Some(event) = seen.recv() => match event {
                    Seen::Candidate(c) => session.handle(c),
                    Seen::Control(text) => {
                        assert!(text.contains("\"displays\""), "{text}");
                        displays = true;
                    }
                    Seen::Rtp => rtp = true,
                },
                _ = tokio::time::sleep(Duration::from_millis(100)) => {
                    // Once connected, feed made-up H.264 (SPS, PPS, IDR) as the video thread would.
                    let peer = session.peer.lock().unwrap().clone();
                    if let Some(peer) = peer {
                        if displays || sending {
                            sending = true;
                            let nal = vec![0, 0, 0, 1, 0x67, 0x42, 0xe0, 0x1f, 0, 0, 0, 1, 0x68, 0xce, 0x06, 0xe2, 0, 0, 0, 1, 0x65, 0x88, 0x84, 0x21];
                            peer.send_video(nal, Duration::from_millis(33)).await;
                        }
                    }
                }
                _ = tokio::time::sleep_until(deadline) => panic!("timed out: displays {displays}, rtp {rtp}"),
            }
        }
        session.stop().await;
        let _ = client.close().await;
    }
}

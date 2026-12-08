//! The host's end of the WebRTC connection, native in Rust (D32 stage 2), so the picture goes
//! out without the WebView and without anyone at the PC. Same shape as the Mac host's
//! `PeerSession`: the host makes the offer, ordered channels `control` and `files`, one H.264
//! video track; candidates trickle over the signaling connection.

use crate::proto::messages::SignalMessage;
use bytes::BytesMut;
use rtc::interceptor::{Attribute, Interceptor, Packet, Slot, StreamInfo, TaggedPacket};
use rtc::media::Sample;
use rtc::media_stream::MediaStreamTrack;
use rtc::peer_connection::configuration::interceptor_registry::{register_default_interceptors, Registry};
use rtc::peer_connection::configuration::media_engine::{MediaEngine, MIME_TYPE_H264};
use rtc::peer_connection::configuration::RTCConfigurationBuilder;
use rtc::peer_connection::sdp::RTCSessionDescription;
use rtc::peer_connection::transport::{RTCIceCandidateInit, RTCIceServer};
use rtc::rtcp::payload_feedbacks::full_intra_request::FullIntraRequest;
use rtc::rtcp::payload_feedbacks::picture_loss_indication::PictureLossIndication;
use rtc::rtp_transceiver::rtp_sender::{RTCRtpCodec, RTCRtpCodecParameters, RTCRtpCodingParameters, RTCRtpEncodingParameters, RtpCodecKind};
use rtc::sansio::Protocol;
use std::collections::VecDeque;
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::mpsc::UnboundedSender;
use webrtc::data_channel::{DataChannel, DataChannelEvent};
use webrtc::media_stream::track_local::static_sample::TrackLocalStaticSample;
use webrtc::media_stream::track_local::{TrackLocal, TrackLocalEvent};
use webrtc::media_stream::Track;
use webrtc::peer_connection::{PeerConnection, PeerConnectionBuilder, PeerConnectionEventHandler, RTCPeerConnectionState};
use webrtc::peer_connection::RTCPeerConnectionIceEvent;

/// What the connection reports to the session.
#[derive(Debug)]
pub enum PeerEvent {
    /// Offer or candidate for the client.
    Signal(SignalMessage),
    Connected,
    /// Failed or closed; the session ends.
    Closed,
    /// The `control` channel is open, messages can go out.
    ControlOpen,
    /// A message on `control` (JSON).
    Control(Vec<u8>),
    /// A message on `files`; `binary` as sent.
    Files { data: Vec<u8>, binary: bool },
    /// The client lost picture and asks for a key frame.
    KeyFrame,
}

/// Same STUN servers as the Mac host; the host never takes ICE servers from the client (D27).
const STUN: [&str; 2] = ["stun:stun.l.google.com:19302", "stun:stun.cloudflare.com:3478"];

fn h264() -> RTCRtpCodec {
    RTCRtpCodec {
        mime_type: MIME_TYPE_H264.to_owned(),
        clock_rate: 90_000,
        channels: 0,
        // Constrained Baseline, as the encoder produces; every client decodes it.
        sdp_fmtp_line: "level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f".to_owned(),
        rtcp_feedback: vec![],
    }
}

struct Handler(UnboundedSender<PeerEvent>);

#[async_trait::async_trait]
impl PeerConnectionEventHandler for Handler {
    async fn on_ice_candidate(&self, event: RTCPeerConnectionIceEvent) {
        let Ok(init) = event.candidate.to_json() else { return };
        let _ = self.0.send(PeerEvent::Signal(SignalMessage::Candidate {
            sdp: init.candidate,
            sdp_mline_index: init.sdp_mline_index.unwrap_or(0) as i32,
            sdp_mid: init.sdp_mid,
        }));
    }

    async fn on_connection_state_change(&self, state: RTCPeerConnectionState) {
        log::info!("host peer: {state}");
        let _ = self.0.send(match state {
            RTCPeerConnectionState::Connected => PeerEvent::Connected,
            RTCPeerConnectionState::Failed | RTCPeerConnectionState::Closed => PeerEvent::Closed,
            _ => return,
        });
    }
}

pub struct HostPeer {
    connection: Box<dyn PeerConnection>,
    control: Arc<dyn DataChannel>,
    files: Arc<dyn DataChannel>,
    video: Arc<TrackLocalStaticSample>,
    started: Instant,
}

impl HostPeer {
    /// Builds the connection and sends the offer through `events`.
    pub async fn start(events: UnboundedSender<PeerEvent>) -> webrtc::error::Result<Arc<Self>> {
        let mut media = MediaEngine::default();
        let codec = RTCRtpCodecParameters { rtp_codec: h264(), payload_type: 102, ..Default::default() };
        media.register_codec(codec, RtpCodecKind::Video)?;
        let registry = register_default_interceptors(Registry::new(), &mut media)?;
        let registry = registry.with(Slot::from(14_000), KeyFrameRequests::default());
        let config = RTCConfigurationBuilder::new()
            .with_ice_servers(vec![RTCIceServer {
                urls: STUN.iter().map(|s| s.to_string()).collect(),
                ..Default::default()
            }])
            .build();
        let connection = PeerConnectionBuilder::new()
            .with_configuration(config)
            .with_media_engine(media)
            .with_interceptor_registry(registry)
            .with_handler(Arc::new(Handler(events.clone())))
            .with_udp_addrs(vec!["0.0.0.0:0".to_string()])
            .build()
            .await?;
        let ordered = Some(rtc::data_channel::RTCDataChannelInit { ordered: true, ..Default::default() });
        let control = connection.create_data_channel("control", ordered.clone()).await?;
        let files = connection.create_data_channel("files", ordered).await?;
        let started = Instant::now();
        let video = Arc::new(TrackLocalStaticSample::new(
            started,
            MediaStreamTrack::new(
                "screen".to_string(),
                "screen".to_string(),
                "screen".to_string(),
                RtpCodecKind::Video,
                vec![RTCRtpEncodingParameters {
                    rtp_coding_parameters: RTCRtpCodingParameters { ssrc: Some(rand::random()), ..Default::default() },
                    codec: h264(),
                    ..Default::default()
                }],
            ),
        )?);
        connection.add_track(Arc::clone(&video) as Arc<dyn TrackLocal>).await?;
        let peer = Arc::new(HostPeer { connection: Box::new(connection), control, files, video, started });

        let offer = peer.connection.create_offer(None).await?;
        let sdp = offer.sdp.clone();
        peer.connection.set_local_description(offer).await?;
        let _ = events.send(PeerEvent::Signal(SignalMessage::Offer { sdp }));

        Self::pump_channel(Arc::clone(&peer.control), events.clone(), true);
        Self::pump_channel(Arc::clone(&peer.files), events.clone(), false);
        let track = Arc::clone(&peer.video);
        tokio::spawn(async move {
            while let Some(event) = track.poll().await {
                if let TrackLocalEvent::OnRtcpPacket(_) = event {
                    let _ = events.send(PeerEvent::KeyFrame);
                }
            }
        });
        Ok(peer)
    }

    fn pump_channel(channel: Arc<dyn DataChannel>, events: UnboundedSender<PeerEvent>, control: bool) {
        tokio::spawn(async move {
            while let Some(event) = channel.poll().await {
                match event {
                    DataChannelEvent::OnOpen if control => {
                        let _ = events.send(PeerEvent::ControlOpen);
                    }
                    DataChannelEvent::OnMessage(message) => {
                        let data = message.data.to_vec();
                        let _ = events.send(if control {
                            PeerEvent::Control(data)
                        } else {
                            PeerEvent::Files { data, binary: !message.is_string }
                        });
                    }
                    DataChannelEvent::OnClose => break,
                    _ => {}
                }
            }
        });
    }

    /// Answer and candidates from the client.
    pub async fn handle(&self, message: SignalMessage) {
        let result = match message {
            SignalMessage::Answer { sdp } => match RTCSessionDescription::answer(sdp) {
                Ok(answer) => self.connection.set_remote_description(answer).await,
                Err(e) => Err(e),
            },
            SignalMessage::Candidate { sdp, sdp_mline_index, sdp_mid } => {
                self.connection
                    .add_ice_candidate(RTCIceCandidateInit {
                        candidate: sdp,
                        sdp_mid,
                        sdp_mline_index: u16::try_from(sdp_mline_index).ok(),
                        ..Default::default()
                    })
                    .await
            }
            _ => Ok(()),
        };
        if let Err(e) = result {
            log::warn!("host peer: signal not applied: {e}");
        }
    }

    /// JSON on `control`, binary as the Swift clients send it.
    pub async fn send_control(&self, json: &[u8]) {
        if let Err(e) = self.control.send(BytesMut::from(json)).await {
            log::warn!("host peer: control not sent: {e}");
        }
    }

    pub async fn send_files(&self, data: &[u8], binary: bool) {
        let result = if binary {
            self.files.send(BytesMut::from(data)).await
        } else {
            self.files.send_text(&String::from_utf8_lossy(data)).await
        };
        if let Err(e) = result {
            log::warn!("host peer: file data not sent: {e}");
        }
    }

    /// One encoded picture (Annex B) lasting `duration`.
    pub async fn send_video(&self, data: Vec<u8>, duration: Duration) {
        let Some(&ssrc) = self.video.ssrcs().await.first() else { return };
        let sample = Sample { data: data.into(), duration, ..Sample::new(Instant::now()) };
        if let Err(e) = self.video.sample_writer(ssrc, 102).write_sample(&sample).await {
            log::debug!("host peer: video not sent: {e}");
        }
    }

    pub fn uptime(&self) -> Duration {
        self.started.elapsed()
    }

    pub async fn close(&self) {
        let _ = self.connection.close().await;
    }
}

/// Lets PLI and FIR through to the application (they answer with a key frame); all other
/// incoming RTCP stays with the interceptors that act on it.
#[derive(Default)]
struct KeyFrameRequests {
    read: VecDeque<TaggedPacket>,
    write: VecDeque<TaggedPacket>,
}

impl Protocol<TaggedPacket, TaggedPacket, ()> for KeyFrameRequests {
    type Rout = TaggedPacket;
    type Wout = TaggedPacket;
    type Eout = ();
    type Error = rtc::shared::error::Error;
    type Time = Instant;

    fn handle_read(&mut self, mut msg: TaggedPacket) -> Result<(), Self::Error> {
        if let Packet::Rtcp(packets) = &msg.message.packet {
            let requests: Vec<Box<dyn rtc::rtcp::Packet>> = packets
                .iter()
                .filter(|p| p.as_any().is::<PictureLossIndication>() || p.as_any().is::<FullIntraRequest>())
                .cloned()
                .collect();
            if requests.is_empty() {
                return Ok(());
            }
            msg.message.packet = Packet::Rtcp(requests);
            msg.message.add(Attribute::DeliverToApplication);
        }
        self.read.push_back(msg);
        Ok(())
    }

    fn poll_read(&mut self) -> Option<Self::Rout> {
        self.read.pop_front()
    }

    fn handle_write(&mut self, msg: TaggedPacket) -> Result<(), Self::Error> {
        self.write.push_back(msg);
        Ok(())
    }

    fn poll_write(&mut self) -> Option<Self::Wout> {
        self.write.pop_front()
    }
}

impl Interceptor for KeyFrameRequests {
    fn bind_local_stream(&mut self, _info: &StreamInfo) {}
    fn unbind_local_stream(&mut self, _info: &StreamInfo) {}
    fn bind_remote_stream(&mut self, _info: &StreamInfo) {}
    fn unbind_remote_stream(&mut self, _info: &StreamInfo) {}
}

//! Network side of the Windows host (D32): TCP listener announced as `_macremote._tcp` with the
//! device ID in TXT `id`, the encrypted LAN handshake (docs/PROTOCOL.md §3) as the host, and
//! carrying out `core`'s actions. Same wire format as the Mac host.

use super::core::{Action, Core, PAIRING_TIMEOUT, PENDING_TIMEOUT};
use crate::controller::Events;
use crate::proto::crypto::{HostHandshake, Identity};
use crate::proto::frames;
use crate::proto::messages::SignalMessage;
use mdns_sd::{ServiceDaemon, ServiceInfo};
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use super::media::{Link, MediaSession};
use std::sync::{Arc, Mutex, Weak};
use std::time::Duration;
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc;

const SERVICE_TYPE: &str = "_macremote._tcp.local.";
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);

enum Outgoing {
    Message(SignalMessage),
    Close,
}

pub fn now() -> f64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
}

/// Called with the config whenever `core` asks to store it.
pub type SaveConfig = Box<dyn Fn(&super::core::HostConfig) + Send + Sync>;

pub struct Server {
    pub core: Arc<Mutex<Core>>,
    senders: Arc<Mutex<HashMap<u64, mpsc::UnboundedSender<Outgoing>>>>,
    events: Arc<dyn Events>,
    save: Arc<SaveConfig>,
    next_id: AtomicU64,
    running: Mutex<Option<Running>>,
    media: Mutex<Option<Arc<MediaSession>>>,
    me: Weak<Server>,
}

/// The media session talks back to the server through this; a stale session (replaced by a
/// newer one) is ignored.
struct MediaLink {
    server: Weak<Server>,
    session: Mutex<Weak<MediaSession>>,
}

impl MediaLink {
    fn current(&self) -> Option<Arc<Server>> {
        let server = self.server.upgrade()?;
        let mine = self.session.lock().unwrap().upgrade()?;
        let current = server.media.lock().unwrap().clone()?;
        Arc::ptr_eq(&mine, &current).then_some(server)
    }
}

impl Link for MediaLink {
    fn signal(&self, message: SignalMessage) {
        if let Some(server) = self.current() {
            server.run(|core| core.outgoing(message));
        }
    }

    fn ended(&self) {
        if let Some(server) = self.current() {
            server.run(|core| core.end_session(true));
        }
    }
}

struct Running {
    accept_task: tokio::task::JoinHandle<()>,
    mdns: ServiceDaemon,
    port: u16,
}

impl Server {
    pub fn new(core: Core, events: Arc<dyn Events>, save: SaveConfig) -> Arc<Self> {
        Arc::new_cyclic(|me| Server {
            core: Arc::new(Mutex::new(core)),
            senders: Arc::new(Mutex::new(HashMap::new())),
            events,
            save: Arc::new(save),
            next_id: AtomicU64::new(1),
            running: Mutex::new(None),
            media: Mutex::new(None),
            me: me.clone(),
        })
    }

    pub fn port(&self) -> Option<u16> {
        self.running.lock().unwrap().as_ref().map(|r| r.port)
    }

    /// Starts listening and announces the service. Idempotent.
    pub async fn start(self: &Arc<Self>, identity: [u8; 32]) -> Result<u16, String> {
        if let Some(port) = self.port() {
            return Ok(port);
        }
        let listener = TcpListener::bind(("0.0.0.0", 0)).await.map_err(|e| e.to_string())?;
        let port = listener.local_addr().map_err(|e| e.to_string())?.port();
        let (name, device_id) = {
            let core = self.core.lock().unwrap();
            (core.name.clone(), core.device_id.clone())
        };
        let mdns = ServiceDaemon::new().map_err(|e| e.to_string())?;
        let host_name = format!("macremote-{}.local.", &device_id.to_lowercase().replace('-', "")[..12.min(device_id.len())]);
        let properties = [("id", device_id.as_str())];
        let info = ServiceInfo::new(SERVICE_TYPE, &name, &host_name, "", port, &properties[..])
            .map_err(|e| e.to_string())?
            .enable_addr_auto();
        mdns.register(info).map_err(|e| e.to_string())?;

        let server = Arc::clone(self);
        let accept_task = tokio::spawn(async move {
            while let Ok((stream, address)) = listener.accept().await {
                let _ = stream.set_nodelay(true);
                let id = server.next_id.fetch_add(1, Ordering::Relaxed);
                let server = Arc::clone(&server);
                tokio::spawn(async move { server.serve(id, stream, address.ip().to_string(), identity).await });
            }
        });
        *self.running.lock().unwrap() = Some(Running { accept_task, mdns, port });
        log::info!("host listening on port {port}");
        Ok(port)
    }

    /// Stops listening, ends the session and closes every connection.
    pub fn stop(&self) {
        if let Some(running) = self.running.lock().unwrap().take() {
            running.accept_task.abort();
            let _ = running.mdns.shutdown();
        }
        let actions = self.core.lock().unwrap().end_session(true);
        self.apply(actions);
        for sender in self.senders.lock().unwrap().values() {
            let _ = sender.send(Outgoing::Close);
        }
    }

    async fn serve(self: Arc<Self>, id: u64, stream: TcpStream, address: String, identity: [u8; 32]) {
        let (mut reader, mut writer) = stream.into_split();
        let mut handshake = HostHandshake::new(Identity::from_bytes(identity), Identity::generate());
        let setup = async {
            let first = frames::read(&mut reader).await.ok()?;
            let reply = handshake.reply(&first).ok()?;
            frames::write(&mut writer, &reply).await.ok()?;
            let third = frames::read(&mut reader).await.ok()?;
            handshake.finish(&third).ok()
        };
        let Ok(Some((mut session, client_key))) = tokio::time::timeout(HANDSHAKE_TIMEOUT, setup).await else { return };

        let (sender, mut outgoing) = mpsc::unbounded_channel();
        self.senders.lock().unwrap().insert(id, sender);
        let actions = self.core.lock().unwrap().opened(id, &address, client_key, now());
        self.apply(actions);
        self.after(PENDING_TIMEOUT, move |core| core.pending_expired(id));

        let (frame_tx, mut frame_rx) = mpsc::unbounded_channel::<Vec<u8>>();
        let reader_task = tokio::spawn(async move {
            while let Ok(frame) = frames::read(&mut reader).await {
                if frame_tx.send(frame).is_err() {
                    break;
                }
            }
        });
        loop {
            tokio::select! {
                frame = frame_rx.recv() => {
                    let Some(frame) = frame else { break };
                    // A frame that does not open is an attack or corruption: never skip it.
                    let Ok(body) = session.open(&frame) else { break };
                    let Ok(message) = SignalMessage::decode(&body) else { continue };
                    let starts_pairing = matches!(message, SignalMessage::PairRequest { .. });
                    let actions = self.core.lock().unwrap().message(id, message, now());
                    self.apply(actions);
                    if starts_pairing {
                        self.after(PAIRING_TIMEOUT, move |core| core.pairing_expired(id));
                    }
                }
                out = outgoing.recv() => match out {
                    Some(Outgoing::Message(message)) => {
                        let frame = session.seal(&message.encode());
                        if frames::write(&mut writer, &frame).await.is_err() { break; }
                    }
                    Some(Outgoing::Close) | None => break,
                },
            }
        }
        reader_task.abort();
        use tokio::io::AsyncWriteExt;
        let _ = writer.shutdown().await;
        self.senders.lock().unwrap().remove(&id);
        let actions = self.core.lock().unwrap().closed(id);
        self.apply(actions);
    }

    fn after(self: &Arc<Self>, seconds: f64, step: impl FnOnce(&mut Core) -> Vec<Action> + Send + 'static) {
        let server = Arc::clone(self);
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs_f64(seconds)).await;
            let actions = step(&mut server.core.lock().unwrap());
            server.apply(actions);
        });
    }

    pub fn apply(&self, actions: Vec<Action>) {
        for action in actions {
            match action {
                Action::Send(id, message) => {
                    if let Some(sender) = self.senders.lock().unwrap().get(&id) {
                        let _ = sender.send(Outgoing::Message(message));
                    }
                }
                Action::Close(id) => {
                    if let Some(sender) = self.senders.lock().unwrap().get(&id) {
                        let _ = sender.send(Outgoing::Close);
                    }
                }
                Action::Emit(event, payload) => self.events.emit(event, payload),
                Action::Save => {
                    let config = self.core.lock().unwrap().config.clone();
                    (self.save)(&config);
                }
                Action::StartMedia => {
                    let link = Arc::new(MediaLink { server: self.me.clone(), session: Mutex::new(Weak::new()) });
                    let session = MediaSession::start(Arc::clone(&link) as Arc<dyn Link>);
                    *link.session.lock().unwrap() = Arc::downgrade(&session);
                    if let Some(old) = self.media.lock().unwrap().replace(session) {
                        tokio::spawn(async move { old.stop().await });
                    }
                }
                Action::StopMedia => {
                    if let Some(old) = self.media.lock().unwrap().take() {
                        tokio::spawn(async move { old.stop().await });
                    }
                }
                Action::ToMedia(message) => {
                    if let Some(session) = self.media.lock().unwrap().as_ref() {
                        session.handle(message);
                    }
                }
            }
        }
    }

    /// Runs a step on the core and carries out its actions (UI commands).
    pub fn run(&self, step: impl FnOnce(&mut Core) -> Vec<Action>) {
        let actions = step(&mut self.core.lock().unwrap());
        self.apply(actions);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::core::HostConfig;
    use crate::proto::crypto::ClientHandshake;
    use base64::Engine;

    struct NoEvents;
    impl Events for NoEvents {
        fn emit(&self, _: &str, _: serde_json::Value) {}
    }

    /// A client speaks the real handshake to the host over TCP and gets the pairing info.
    #[tokio::test]
    async fn pairing_request_over_tcp() {
        let host_identity = Identity::generate();
        let host_key = host_identity.public_key();
        let mut config = HostConfig { enabled: true, ..HostConfig::default() };
        config.totp_secret = base64::engine::general_purpose::STANDARD.encode(b"12345678901234567890");
        config.ensure_id();
        let core = Core::new(config, host_key, "HOST".into(), "PC".into());
        let server = Server::new(core, Arc::new(NoEvents), Box::new(|_| {}));
        let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let host_bytes = host_identity.to_bytes();
        let accepting = Arc::clone(&server);
        tokio::spawn(async move {
            let (stream, address) = listener.accept().await.unwrap();
            accepting.serve(1, stream, address.ip().to_string(), host_bytes).await;
        });

        let client_identity = Identity::generate();
        let client_key = client_identity.public_key();
        let stream = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
        let (mut reader, mut writer) = stream.into_split();
        let handshake = ClientHandshake::new(client_identity, Some(host_key));
        frames::write(&mut writer, &handshake.first_message()).await.unwrap();
        let reply = frames::read(&mut reader).await.unwrap();
        let result = handshake.finish(&reply).unwrap();
        frames::write(&mut writer, &result.message).await.unwrap();
        let mut session = result.session;

        let code = crate::host::totp::Totp { secret: b"12345678901234567890".to_vec() }.code(now());
        let request = SignalMessage::PairRequest {
            device_name: "Test".into(), device_id: "DEV".into(), public_key: client_key.to_vec(), code,
        };
        frames::write(&mut writer, &session.seal(&request.encode())).await.unwrap();
        let frame = frames::read(&mut reader).await.unwrap();
        let reply = SignalMessage::decode(&session.open(&frame).unwrap()).unwrap();
        let SignalMessage::PairInfo { public_key, device_id, .. } = reply else { panic!("{reply:?}") };
        assert_eq!(public_key, host_key.to_vec());
        assert_eq!(device_id, "HOST");
    }
}

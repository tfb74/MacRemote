//! LAN: finding Macs with Bonjour/mDNS and the encrypted TCP signaling (docs/PROTOCOL.md §2, §3).

use crate::channel::{Channel, ChannelEvent, EventSender, Outgoing, Route};
use crate::proto::crypto::{ClientHandshake, CryptoError, Identity};
use crate::proto::frames;
use crate::proto::messages::SignalMessage;
use mdns_sd::{ServiceDaemon, ServiceEvent};
use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::net::TcpStream;
use tokio::sync::mpsc;

pub const SERVICE_TYPE: &str = "_macremote._tcp.local.";
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);

/// A Mac announced in the local network. `id` comes from the TXT record and is spoofable:
/// only the handshake with the paired key proves who answers.
#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Discovered {
    pub service: String,
    pub name: String,
    pub id: Option<String>,
    #[serde(skip)]
    pub addrs: Vec<SocketAddr>,
}

#[derive(Clone, Default)]
pub struct Discovery {
    found: Arc<Mutex<HashMap<String, Discovered>>>,
}

impl Discovery {
    pub fn list(&self) -> Vec<Discovered> {
        let mut list: Vec<_> = self.found.lock().unwrap().values().cloned().collect();
        list.sort_by(|a, b| a.name.cmp(&b.name));
        list
    }

    pub fn by_service(&self, service: &str) -> Option<Discovered> {
        self.found.lock().unwrap().get(service).cloned()
    }

    pub fn by_mac_id(&self, id: &str) -> Option<Discovered> {
        self.found.lock().unwrap().values().find(|d| d.id.as_deref() == Some(id)).cloned()
    }

    /// Browses in the background; `on_change` runs after every change.
    pub fn start(&self, on_change: impl Fn() + Send + 'static) -> Result<(), String> {
        let daemon = ServiceDaemon::new().map_err(|e| e.to_string())?;
        let receiver = daemon.browse(SERVICE_TYPE).map_err(|e| e.to_string())?;
        let found = self.found.clone();
        std::thread::Builder::new()
            .name("mdns-browse".into())
            .spawn(move || {
                let _daemon = daemon; // keeps browsing alive
                while let Ok(event) = receiver.recv() {
                    let changed = match event {
                        ServiceEvent::ServiceResolved(info) => {
                            let service = info.get_fullname().to_string();
                            let name = instance_name(&service);
                            let id = info.get_property_val_str("id").map(str::to_string);
                            let mut addrs: Vec<SocketAddr> = info
                                .get_addresses()
                                .iter()
                                .filter(|ip| usable(ip))
                                .map(|ip| SocketAddr::new(*ip, info.get_port()))
                                .collect();
                            addrs.sort_by_key(|a| !a.is_ipv4()); // IPv4 first
                            found.lock().unwrap().insert(service.clone(), Discovered { service, name, id, addrs });
                            true
                        }
                        ServiceEvent::ServiceRemoved(_, service) => found.lock().unwrap().remove(&service).is_some(),
                        _ => false,
                    };
                    if changed {
                        on_change();
                    }
                }
            })
            .map_err(|e| e.to_string())?;
        Ok(())
    }
}

/// "Felix\032MacBook._macremote._tcp.local." → "Felix MacBook"
fn instance_name(fullname: &str) -> String {
    let raw = fullname.strip_suffix(&format!(".{SERVICE_TYPE}")).unwrap_or(fullname);
    let mut out = String::new();
    let mut chars = raw.chars().peekable();
    let mut bytes: Vec<u8> = Vec::new();
    while let Some(c) = chars.next() {
        if c == '\\' {
            let digits: String = chars.clone().take(3).collect();
            if digits.len() == 3 && digits.chars().all(|d| d.is_ascii_digit()) {
                if let Ok(byte) = digits.parse::<u8>() {
                    bytes.push(byte);
                    for _ in 0..3 {
                        chars.next();
                    }
                    continue;
                }
            }
            if let Some(next) = chars.next() {
                flush(&mut bytes, &mut out);
                out.push(next);
            }
            continue;
        }
        flush(&mut bytes, &mut out);
        out.push(c);
    }
    flush(&mut bytes, &mut out);
    crate::text::display_name(&out)
}

fn flush(bytes: &mut Vec<u8>, out: &mut String) {
    if !bytes.is_empty() {
        out.push_str(&String::from_utf8_lossy(bytes));
        bytes.clear();
    }
}

/// IPv6 link-local addresses need a scope ID that mDNS does not give us here.
fn usable(ip: &IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => !v4.is_loopback() || cfg!(debug_assertions),
        IpAddr::V6(v6) => (v6.segments()[0] & 0xffc0) != 0xfe80 && !v6.is_loopback(),
    }
}

/// Opens the encrypted signaling connection; events go to `events` under `id`.
pub fn connect(
    id: u64,
    addrs: Vec<SocketAddr>,
    identity: Identity,
    expected_host_key: Option<[u8; 32]>,
    events: EventSender,
) -> Channel {
    let (channel, outgoing) = Channel::new(id, Route::Lan);
    tokio::spawn(async move {
        let failure = run(id, addrs, identity, expected_host_key, &events, outgoing).await.err();
        let _ = events.send((id, ChannelEvent::Closed { failure }));
    });
    channel
}

async fn open_stream(addrs: &[SocketAddr]) -> Option<TcpStream> {
    for addr in addrs {
        if let Ok(Ok(stream)) = tokio::time::timeout(CONNECT_TIMEOUT, TcpStream::connect(addr)).await {
            let _ = stream.set_nodelay(true);
            return Some(stream);
        }
    }
    None
}

/// `Err` only for failures before the session was up.
async fn run(
    id: u64,
    addrs: Vec<SocketAddr>,
    identity: Identity,
    expected_host_key: Option<[u8; 32]>,
    events: &EventSender,
    mut outgoing: mpsc::UnboundedReceiver<Outgoing>,
) -> Result<(), &'static str> {
    let stream = open_stream(&addrs).await.ok_or("unreachable")?;
    let (mut reader, mut writer) = stream.into_split();

    let handshake = ClientHandshake::new(identity, expected_host_key);
    let setup = async {
        frames::write(&mut writer, &handshake.first_message()).await.map_err(|_| "handshake")?;
        let reply = frames::read(&mut reader).await.map_err(|_| "handshake")?;
        let result = handshake.finish(&reply).map_err(|e| match e {
            CryptoError::WrongHost => "wrongHost",
            _ => "handshake",
        })?;
        frames::write(&mut writer, &result.message).await.map_err(|_| "handshake")?;
        Ok::<_, &'static str>(result)
    };
    let result = tokio::time::timeout(HANDSHAKE_TIMEOUT, setup).await.map_err(|_| "handshake")??;
    let mut session = result.session;
    let _ = events.send((id, ChannelEvent::Open { remote_key: Some(result.host_key) }));

    // Reading in its own task, so a slow peer cannot block sending.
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
                match SignalMessage::decode(&body) {
                    Ok(message) => { let _ = events.send((id, ChannelEvent::Message(message))); }
                    Err(e) => log::warn!("unknown signaling message ignored: {e}"),
                }
            }
            out = outgoing.recv() => {
                match out {
                    Some(Outgoing::Message(message)) => {
                        let frame = session.seal(&message.encode());
                        if frames::write(&mut writer, &frame).await.is_err() { break; }
                    }
                    Some(Outgoing::Close) | None => break,
                }
            }
        }
    }
    reader_task.abort();
    use tokio::io::AsyncWriteExt;
    let _ = writer.shutdown().await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::instance_name;

    #[test]
    fn decodes_escaped_instance_names() {
        assert_eq!(instance_name("Felix\\032MacBook._macremote._tcp.local."), "Felix MacBook");
        assert_eq!(instance_name("Felix\\226\\128\\153 Mac._macremote._tcp.local."), "Felix’ Mac");
        assert_eq!(instance_name("A\\.B._macremote._tcp.local."), "A.B");
    }
}

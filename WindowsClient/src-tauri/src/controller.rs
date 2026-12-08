//! One connection at a time: pairing (LAN or relay) or a session, as on the iPad
//! (`SessionController.swift`). Security-relevant checks live here, not in the UI: the Mac's key
//! must be the one the handshake proved, the commitment must match, and a pairing is stored only
//! after both screens showed the same number (D14, D20). The UI only gets WebRTC signaling.
//!
//! Events go to the UI as `session` events (see `docs/WINDOWS.md` for the list).

use crate::channel::{Channel, ChannelEvent, EventSender, Route};
use crate::lan::{self, Discovered};
use crate::proto::crypto::{commitment, comparison_code, random_bytes};
use crate::proto::messages::{IceServerConfig, SignalMessage};
use crate::relay::{HostAnnouncement, Relay};
use crate::store::{PairedMac, Store};
use crate::text::display_name;
use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

pub trait Events: Send + Sync + 'static {
    fn emit(&self, event: &str, payload: Value);
}

struct LanPairing {
    code: String,
    info: Option<PairInfo>,
    client_nonce: Option<[u8; 32]>,
    revealed: bool,
    user_confirmed: bool,
}

struct PairInfo {
    mac: PairedMac,
    public_key: [u8; 32],
    commitment: Vec<u8>,
}

enum Mode {
    LanPairing(LanPairing),
    /// Waiting for the Mac's nonce and decision; the Mac record comes from `host-<MacID>`.
    RelayPairing(PairedMac),
    Session,
}

#[derive(PartialEq)]
enum HelloCode {
    None,
    Code,
    Token,
}

struct Current {
    channel: Channel,
    mode: Mode,
    mac: Option<PairedMac>,
    remote_key: Option<[u8; 32]>,
    hello: HelloCode,
    accepted: bool,
    /// Code for the hello of a session, entered by the user.
    code: Option<String>,
}

pub struct Controller {
    events: Arc<dyn Events>,
    store: Arc<Mutex<Store>>,
    channel_events: EventSender,
    relay: Option<Arc<Relay>>,
    device_name: String,
    /// Session tokens per Mac (12 h on the Mac's side); in memory only, like on the iPad.
    tokens: HashMap<String, String>,
    next_id: u64,
    current: Option<Current>,
}

impl Controller {
    pub fn new(events: Arc<dyn Events>, store: Arc<Mutex<Store>>, channel_events: EventSender, device_name: String) -> Self {
        Controller {
            events,
            store,
            channel_events,
            relay: None,
            device_name,
            tokens: HashMap::new(),
            next_id: 1,
            current: None,
        }
    }

    pub fn set_relay(&mut self, relay: Arc<Relay>) {
        self.relay = Some(relay);
    }

    fn emit(&self, payload: Value) {
        self.events.emit("session", payload);
    }

    fn new_id(&mut self) -> u64 {
        self.next_id += 1;
        self.next_id
    }

    fn our_key(&self) -> [u8; 32] {
        self.store.lock().unwrap().identity().public_key()
    }

    fn device_id(&self) -> String {
        self.store.lock().unwrap().state.device_id.clone()
    }

    pub fn is_busy(&self) -> bool {
        self.current.is_some()
    }

    /// Closes the current connection without a UI event (the UI started something new).
    fn drop_current(&mut self) {
        if let Some(current) = self.current.take() {
            if let (Mode::RelayPairing(_), Some(relay)) = (&current.mode, &self.relay) {
                relay.end_pairing(current.channel.id);
            }
            if current.accepted {
                current.channel.send(SignalMessage::Bye {});
            }
            current.channel.close();
        }
    }

    fn end(&mut self, reason: &str, extra: Value) {
        self.drop_current();
        let mut payload = json!({ "type": "ended", "reason": reason });
        if let (Some(map), Value::Object(more)) = (payload.as_object_mut(), extra) {
            map.extend(more);
        }
        self.emit(payload);
    }

    // MARK: Starting

    pub fn pair_lan(&mut self, mac: Discovered, code: String) {
        self.drop_current();
        let id = self.new_id();
        let identity = self.store.lock().unwrap().identity();
        // No expected key yet: the number comparison checks the key instead.
        let channel = lan::connect(id, mac.addrs, identity, None, self.channel_events.clone());
        self.current = Some(Current {
            channel,
            mode: Mode::LanPairing(LanPairing { code, info: None, client_nonce: None, revealed: false, user_confirmed: false }),
            mac: None,
            remote_key: None,
            hello: HelloCode::None,
            accepted: false,
            code: None,
        });
        self.emit(json!({ "type": "connecting", "route": "lan", "pairing": true }));
    }

    /// Starts relay pairing; the caller then writes the request with `Relay::send_pair_request`.
    pub fn begin_relay_pairing(&mut self, host: &HostAnnouncement) -> Result<u64, &'static str> {
        let mac = PairedMac {
            id: host.device_id.clone(),
            name: display_name(&host.name),
            public_key: STANDARD.encode(host.public_key),
            mac_id: host.mac_id.clone(),
        };
        if let Some(existing) = self.store.lock().unwrap().mac(&mac.id) {
            if existing.public_key != mac.public_key {
                return Err("macIdTaken");
            }
        }
        self.drop_current();
        let id = self.new_id();
        let (channel, _unused) = Channel::new(id, Route::Relay);
        self.current = Some(Current {
            channel,
            mode: Mode::RelayPairing(mac),
            mac: None,
            remote_key: Some(host.public_key),
            hello: HelloCode::None,
            accepted: false,
            code: None,
        });
        self.emit(json!({ "type": "connecting", "route": "relay", "pairing": true }));
        Ok(id)
    }

    /// Connects to a paired Mac: in the LAN when it is announced there, else over the relay.
    pub fn connect(&mut self, mac_id: &str, code: Option<String>, lan: Option<Discovered>) {
        self.drop_current();
        let Some(mac) = self.store.lock().unwrap().mac(mac_id).cloned() else {
            return self.end("notPaired", json!({}));
        };
        let Some(key) = mac.key() else { return self.end("notPaired", json!({})) };
        let id = self.new_id();
        let (channel, route) = if let Some(found) = lan.filter(|d| !d.addrs.is_empty()) {
            let identity = self.store.lock().unwrap().identity();
            (lan::connect(id, found.addrs, identity, Some(key), self.channel_events.clone()), Route::Lan)
        } else if let Some(relay) = self.relay.clone().filter(|r| r.is_ready()) {
            (relay.open_session(id, &mac), Route::Relay)
        } else {
            return self.end("noRoute", json!({}));
        };
        self.current = Some(Current {
            channel,
            mode: Mode::Session,
            mac: Some(mac.clone()),
            remote_key: None,
            hello: HelloCode::None,
            accepted: false,
            code: code.map(|c| c.chars().filter(char::is_ascii_digit).collect()),
        });
        self.emit(json!({ "type": "connecting", "route": route, "pairing": false, "mac": mac }));
    }

    // MARK: From the UI

    pub fn confirm_comparison(&mut self, matches: bool) {
        let Some(current) = self.current.as_mut() else { return };
        match &mut current.mode {
            Mode::LanPairing(pairing) if pairing.revealed && !pairing.user_confirmed => {
                if !matches {
                    return self.end("pairingCancelled", json!({}));
                }
                pairing.user_confirmed = true;
                current.channel.send(SignalMessage::PairConfirmed {});
                self.emit(json!({ "type": "waitingForMac" }));
            }
            Mode::RelayPairing(_) if !matches => self.end("pairingCancelled", json!({})),
            _ => {}
        }
    }

    /// WebRTC answer and candidates from the UI; nothing else may be sent on its behalf.
    pub fn send_from_ui(&mut self, message: Value) -> Result<(), String> {
        let current = self.current.as_ref().ok_or("no session")?;
        if !matches!(current.mode, Mode::Session) || !current.accepted {
            return Err("no session".into());
        }
        let message: SignalMessage = serde_json::from_value(message).map_err(|e| e.to_string())?;
        match message {
            SignalMessage::Answer { .. } | SignalMessage::Candidate { .. } => {
                current.channel.send(message);
                Ok(())
            }
            _ => Err("not allowed".into()),
        }
    }

    pub fn disconnect(&mut self) {
        self.drop_current();
    }

    // MARK: Channel events

    pub fn handle(&mut self, id: u64, event: ChannelEvent) {
        if self.current.as_ref().map(|c| c.channel.id) != Some(id) {
            return; // an old connection
        }
        match event {
            ChannelEvent::Open { remote_key } => self.opened(remote_key),
            ChannelEvent::Message(message) => self.message(message),
            ChannelEvent::HostName(name) => self.host_name(&name),
            ChannelEvent::Closed { failure } => self.closed(failure),
        }
    }

    fn opened(&mut self, remote_key: Option<[u8; 32]>) {
        let (device_name, device_id, our_key) = (self.device_name.clone(), self.device_id(), self.our_key());
        let Some(current) = self.current.as_mut() else { return };
        current.remote_key = remote_key.or(current.remote_key);
        match &current.mode {
            Mode::LanPairing(pairing) => current.channel.send(SignalMessage::PairRequest {
                device_name,
                device_id,
                public_key: our_key.to_vec(),
                code: pairing.code.clone(),
            }),
            Mode::Session => self.send_hello(false),
            Mode::RelayPairing(_) => {}
        }
    }

    fn send_hello(&mut self, just_paired: bool) {
        let (device_name, device_id) = (self.device_name.clone(), self.device_id());
        let Some(current) = self.current.as_mut() else { return };
        let mac_id = current.mac.as_ref().map(|m| m.id.clone()).unwrap_or_default();
        let code = if just_paired {
            current.hello = HelloCode::None;
            None
        } else if let Some(code) = current.code.take().filter(|c| !c.is_empty()) {
            current.hello = HelloCode::Code;
            Some(code)
        } else if let Some(token) = self.tokens.get(&mac_id) {
            current.hello = HelloCode::Token;
            Some(format!("t:{token}"))
        } else {
            current.hello = HelloCode::None;
            None
        };
        current.channel.send(SignalMessage::Hello { device_name, device_id, code });
    }

    fn closed(&mut self, failure: Option<&'static str>) {
        let Some(current) = self.current.as_ref() else { return };
        let reason = match (failure, &current.mode, current.accepted) {
            (Some(failure), _, _) => failure,
            (None, Mode::Session, true) => "connectionLost",
            (None, Mode::Session, false) => "connectionLost",
            (None, _, _) => "pairingAborted",
        };
        self.drop_current();
        self.emit(json!({ "type": "ended", "reason": reason }));
    }

    /// Relay pairing: the record only had a placeholder; the Mac names itself after the code check.
    fn host_name(&mut self, name: &str) {
        if let Some(Current { mode: Mode::RelayPairing(mac), .. }) = self.current.as_mut() {
            mac.name = display_name(name);
        }
    }

    fn message(&mut self, message: SignalMessage) {
        let our_key = self.our_key();
        let Some(current) = self.current.as_mut() else { return };
        match (&mut current.mode, message) {
            (_, SignalMessage::Denied { reason, key }) => {
                if matches!(current.mode, Mode::Session) && current.hello == HelloCode::Token {
                    // Expired or the Mac restarted: ask for the code without an error message.
                    if let Some(mac) = &current.mac {
                        self.tokens.remove(&mac.id);
                    }
                    self.drop_current();
                    return self.emit(json!({ "type": "needsCode" }));
                }
                let is_session = matches!(current.mode, Mode::Session);
                let wrong_code = key.as_ref().is_some_and(|k| {
                    ["wrongCode", "codeReused", "lockedOut", "sessionExpired", "pairingCodeMissing"].contains(&k.id.as_str())
                });
                if is_session && wrong_code {
                    self.drop_current();
                    return self.emit(json!({ "type": "needsCode", "reason": reason, "key": key }));
                }
                self.end("denied", json!({ "text": reason, "key": key }));
            }
            (_, SignalMessage::Rejected {}) => self.end("rejected", json!({})),

            // LAN pairing: commit, nonce, reveal, compare (D20).
            (Mode::LanPairing(pairing), SignalMessage::PairInfo { device_id, name, public_key, mac_id, commitment }) => {
                let key: Option<[u8; 32]> = public_key.as_slice().try_into().ok();
                if pairing.info.is_some() || key.is_none() || key != current.remote_key {
                    return self.end("macNotIdentified", json!({}));
                }
                let nonce = random_bytes::<32>();
                pairing.client_nonce = Some(nonce);
                pairing.info = Some(PairInfo {
                    mac: PairedMac {
                        id: device_id,
                        name: display_name(&name),
                        public_key: STANDARD.encode(&public_key),
                        mac_id,
                    },
                    public_key: key.unwrap(),
                    commitment,
                });
                current.channel.send(SignalMessage::PairNonce { nonce: nonce.to_vec() });
            }
            (Mode::LanPairing(pairing), SignalMessage::PairReveal { nonce }) => {
                let (Some(info), Some(client_nonce)) = (&pairing.info, pairing.client_nonce) else {
                    return self.end("macNotIdentified", json!({}));
                };
                if pairing.revealed || commitment(&info.public_key, &our_key, &nonce).as_slice() != info.commitment.as_slice() {
                    return self.end("macNotIdentified", json!({}));
                }
                pairing.revealed = true;
                let code = comparison_code(&info.public_key, &our_key, &[&client_nonce[..], &nonce].concat());
                let name = info.mac.name.clone();
                self.emit(json!({ "type": "comparing", "code": code, "confirmHere": true, "name": name }));
            }
            (Mode::LanPairing(pairing), SignalMessage::PairConfirmed {}) => {
                // Only counts after our own user confirmed the number.
                if !pairing.user_confirmed {
                    return;
                }
                let Some(info) = pairing.info.take() else { return };
                let mac = info.mac;
                if !self.store.lock().unwrap().add_mac(mac.clone()) {
                    return self.end("macIdTaken", json!({}));
                }
                if let Some(current) = self.current.as_mut() {
                    current.mode = Mode::Session;
                    current.mac = Some(mac.clone());
                }
                self.events.emit("macs-changed", json!({}));
                self.emit(json!({ "type": "paired", "mac": mac, "route": "lan" }));
                // The pairing on this connection counts as sign-in.
                self.send_hello(true);
            }

            // Relay pairing: the Mac picks its nonce after our key arrived.
            (Mode::RelayPairing(mac), SignalMessage::PairReveal { nonce }) => {
                let Some(host_key) = current.remote_key else { return };
                let code = comparison_code(&host_key, &our_key, &nonce);
                let name = mac.name.clone();
                self.emit(json!({ "type": "comparing", "code": code, "confirmHere": false, "name": name }));
            }
            (Mode::RelayPairing(mac), SignalMessage::Accepted { .. }) => {
                let mac = mac.clone();
                if !self.store.lock().unwrap().add_mac(mac.clone()) {
                    return self.end("macIdTaken", json!({}));
                }
                self.drop_current();
                self.events.emit("macs-changed", json!({}));
                self.emit(json!({ "type": "paired", "mac": mac, "route": "relay" }));
            }

            // Session.
            (Mode::Session, SignalMessage::Accepted { platform }) => {
                current.accepted = true;
                let route = current.channel.route;
                let mac = current.mac.clone();
                let platform = platform.unwrap_or_else(|| "mac".into());
                self.emit(json!({ "type": "accepted", "route": route, "mac": mac, "platform": platform }));
            }
            (Mode::Session, SignalMessage::SessionToken { token }) => {
                if let Some(mac) = &current.mac {
                    self.tokens.insert(mac.id.clone(), token);
                }
            }
            (Mode::Session, SignalMessage::CodeRequired {}) => {
                self.drop_current();
                self.emit(json!({ "type": "needsCode" }));
            }
            (Mode::Session, SignalMessage::IceConfig { servers, relay_only }) => {
                let servers = IceServerConfig::trusted(&servers);
                self.emit(json!({ "type": "signal", "message": SignalMessage::IceConfig { servers, relay_only } }));
            }
            (Mode::Session, message @ (SignalMessage::Offer { .. } | SignalMessage::Candidate { .. })) => {
                if current.accepted {
                    self.emit(json!({ "type": "signal", "message": message }));
                }
            }
            (Mode::Session, SignalMessage::Bye {}) => {
                self.current = None;
                self.emit(json!({ "type": "ended", "reason": "macEnded" }));
            }
            _ => {}
        }
    }

    /// The relay could not write the pairing request.
    pub fn relay_pairing_failed(&mut self, id: u64, reason: &str) {
        if self.current.as_ref().map(|c| c.channel.id) == Some(id) {
            self.end(reason, json!({}));
        }
    }
}

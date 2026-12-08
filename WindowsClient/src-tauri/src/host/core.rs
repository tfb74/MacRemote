//! The Windows host's signaling decisions per connection (D32), as the Mac's `HostController`:
//! pairing with code and number comparison, hello with key + code/token, one session at a time.
//! No I/O here: every call returns the actions to carry out, so the flow can be tested.

use super::auth::{self, HelloDecision, LanPairing, PairedDevice, Reason, SessionTokens};
use super::totp::{Check, GuardState, Purpose, Totp};
use crate::proto::crypto::{commitment, random_bytes};
use crate::proto::messages::SignalMessage;
use crate::text;
use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};

/// Stored with the app state (DPAPI-protected file).
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct HostConfig {
    /// Allow remote control of this PC; off by default.
    pub enabled: bool,
    /// 8-character ID shown to the user (as the Mac's MacRemote ID).
    pub host_id: String,
    /// Base64 of the authenticator secret; empty until set up.
    pub totp_secret: String,
    pub guard: GuardState,
    pub devices: Vec<PairedDevice>,
    pub requires_code_each_session: bool,
}

impl Default for HostConfig {
    fn default() -> Self {
        HostConfig {
            enabled: false,
            host_id: String::new(),
            totp_secret: String::new(),
            guard: GuardState::default(),
            devices: Vec::new(),
            requires_code_each_session: true,
        }
    }
}

impl HostConfig {
    pub fn ensure_id(&mut self) {
        if self.host_id.is_empty() {
            const ALPHABET: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
            self.host_id = random_bytes::<8>().iter().map(|b| ALPHABET[(*b as usize) % ALPHABET.len()] as char).collect();
        }
    }

    pub fn totp(&self) -> Option<Totp> {
        let secret = STANDARD.decode(&self.totp_secret).ok().filter(|s| s.len() >= 16)?;
        Some(Totp { secret })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum Action {
    Send(u64, SignalMessage),
    Close(u64),
    Emit(&'static str, Value),
    /// The config changed and must be stored.
    Save,
    /// Build the WebRTC connection for the running session; it sends the offer.
    StartMedia,
    StopMedia,
    /// Answer or candidate from the client for the WebRTC connection.
    ToMedia(SignalMessage),
}

pub struct Core {
    pub config: HostConfig,
    pub public_key: [u8; 32],
    pub device_id: String,
    pub name: String,
    pub consent_accepted: bool,
    tokens: SessionTokens,
    pairings: HashMap<u64, LanPairing>,
    just_paired: HashSet<u64>,
    /// Connections that have not sent their hello yet: address, since.
    pending: HashMap<u64, (String, f64)>,
    remote_keys: HashMap<u64, [u8; 32]>,
    /// The pairing whose comparison dialog is open on the PC.
    dialog: Option<u64>,
    pub session: Option<Session>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Session {
    pub connection: u64,
    pub device_id: String,
    pub name: String,
}

pub const MAX_PENDING: usize = 8;
pub const MAX_PENDING_PER_ADDRESS: usize = 2;
pub const PENDING_TIMEOUT: f64 = 20.0;
pub const PAIRING_TIMEOUT: f64 = 180.0;

impl Core {
    pub fn new(config: HostConfig, public_key: [u8; 32], device_id: String, name: String) -> Self {
        Core {
            config,
            public_key,
            device_id,
            name,
            consent_accepted: true,
            tokens: SessionTokens::default(),
            pairings: HashMap::new(),
            just_paired: HashSet::new(),
            pending: HashMap::new(),
            remote_keys: HashMap::new(),
            dialog: None,
            session: None,
        }
    }

    fn refuse(connection: u64, reason: Option<Reason>) -> Vec<Action> {
        vec![
            Action::Send(connection, reason.map_or(SignalMessage::Rejected {}, |r| r.message())),
            Action::Close(connection),
        ]
    }

    /// A connection finished the encrypted handshake; `remote_key` is the key it proved.
    pub fn opened(&mut self, connection: u64, address: &str, remote_key: [u8; 32], now: f64) -> Vec<Action> {
        let waiting: Vec<(u64, String, f64)> = self
            .pending
            .iter()
            .filter(|(id, _)| !self.pairings.contains_key(id))
            .map(|(id, (addr, since))| (*id, addr.clone(), *since))
            .collect();
        let mut actions: Vec<Action> = auth::evictions(&waiting, address, MAX_PENDING, MAX_PENDING_PER_ADDRESS)
            .into_iter()
            .flat_map(|id| {
                self.pending.remove(&id);
                vec![Action::Close(id)]
            })
            .collect();
        self.pending.insert(connection, (address.to_string(), now));
        self.remote_keys.insert(connection, remote_key);
        actions.extend(Vec::new());
        actions
    }

    /// Called `PENDING_TIMEOUT` after `opened`: a real client sends its hello within a second.
    pub fn pending_expired(&mut self, connection: u64) -> Vec<Action> {
        if self.pending.contains_key(&connection) && !self.pairings.contains_key(&connection) {
            return vec![Action::Close(connection)];
        }
        vec![]
    }

    pub fn closed(&mut self, connection: u64) -> Vec<Action> {
        self.pending.remove(&connection);
        self.remote_keys.remove(&connection);
        self.just_paired.remove(&connection);
        let mut actions = Vec::new();
        if self.pairings.remove(&connection).is_some() && self.dialog == Some(connection) {
            self.dialog = None;
            actions.push(Action::Emit("host-pairing-ended", json!({ "connection": connection })));
        }
        if self.session.as_ref().is_some_and(|s| s.connection == connection) {
            self.session = None;
            actions.push(Action::StopMedia);
            actions.push(Action::Emit("host-session-ended", json!({})));
        }
        actions
    }

    fn check_code(&mut self, code: &str, purpose: Purpose, now: f64) -> (Option<Reason>, Vec<Action>) {
        let Some(totp) = self.config.totp() else { return (Some(Reason::HostNotReady), vec![]) };
        let result = self.config.guard.check(&totp, code, purpose, now);
        let mut actions = vec![Action::Save];
        let reason = match result {
            Check::Accepted => None,
            Check::WrongCode => {
                if self.config.guard.lockout_remaining(purpose, now) > 0.0 {
                    actions.push(Action::Emit("host-log", json!({ "event": "lockedOut", "purpose": purpose })));
                }
                Some(Reason::WrongCode)
            }
            Check::Reused => Some(Reason::CodeReused),
            Check::LockedOut => Some(Reason::LockedOut {
                minutes: (self.config.guard.lockout_remaining(purpose, now) / 60.0).ceil() as i64,
            }),
        };
        (reason, actions)
    }

    pub fn message(&mut self, connection: u64, message: SignalMessage, now: f64) -> Vec<Action> {
        let ready = self.config.enabled && self.consent_accepted && self.config.totp().is_some();
        match message {
            SignalMessage::Hello { .. } | SignalMessage::PairRequest { .. } if !ready => {
                Self::refuse(connection, Some(Reason::HostNotReady))
            }
            SignalMessage::PairRequest { device_name, device_id, public_key, code } => {
                self.pair_request(connection, text::display_name(&device_name), device_id, public_key, code, now)
            }
            SignalMessage::PairNonce { nonce } => self.pair_nonce(connection, &nonce),
            SignalMessage::PairConfirmed {} => {
                let Some(pairing) = self.pairings.get_mut(&connection) else { return vec![] };
                // Only counts once the device could show the number.
                if !pairing.confirm_on_device() {
                    self.pairings.remove(&connection);
                    return Self::refuse(connection, None);
                }
                self.finish_pairing(connection, now)
            }
            SignalMessage::Hello { device_id, code, .. } => self.hello(connection, device_id, code, now),
            SignalMessage::Bye {} if self.is_session(connection) => self.end_session(false),
            SignalMessage::Answer { .. } | SignalMessage::Candidate { .. } if self.is_session(connection) => {
                vec![Action::ToMedia(message)]
            }
            _ => vec![],
        }
    }

    fn is_session(&self, connection: u64) -> bool {
        self.session.as_ref().is_some_and(|s| s.connection == connection)
    }

    fn pair_request(&mut self, connection: u64, name: String, device_id: String, public_key: Vec<u8>, code: String, now: f64) -> Vec<Action> {
        let Some(remote_key) = self.remote_keys.get(&connection).copied() else { return Self::refuse(connection, None) };
        let taken = self.config.devices.iter().any(|d| d.id == device_id && d.key() != Some(remote_key));
        let mut extra = Vec::new();
        let decision = auth::decide_pair_request(
            &remote_key,
            &public_key,
            self.pairings.contains_key(&connection),
            taken,
            self.dialog.is_some(),
            || {
                let (reason, actions) = self.check_code(&code, Purpose::Pairing, now);
                extra = actions;
                reason
            },
        );
        if let Err(reason) = decision {
            let mut actions = extra;
            actions.extend(Self::refuse(connection, reason));
            return actions;
        }
        let device = PairedDevice { id: device_id, name, public_key: STANDARD.encode(remote_key), paired_at: now };
        let pairing = LanPairing::new(device, remote_key);
        let info = SignalMessage::PairInfo {
            device_id: self.device_id.clone(),
            name: self.name.clone(),
            public_key: self.public_key.to_vec(),
            mac_id: self.config.host_id.clone(),
            commitment: commitment(&self.public_key, &remote_key, &pairing.nonce).to_vec(),
        };
        self.pairings.insert(connection, pairing);
        let mut actions = extra;
        actions.push(Action::Send(connection, info));
        actions
    }

    /// Called `PAIRING_TIMEOUT` after the request: give up if nobody finished it.
    pub fn pairing_expired(&mut self, connection: u64) -> Vec<Action> {
        if self.pairings.remove(&connection).is_none() {
            return vec![];
        }
        let mut actions = Self::refuse(connection, Some(Reason::PairingTimedOut));
        if self.dialog == Some(connection) {
            self.dialog = None;
            actions.push(Action::Emit("host-pairing-ended", json!({ "connection": connection })));
        }
        actions
    }

    fn pair_nonce(&mut self, connection: u64, nonce: &[u8]) -> Vec<Action> {
        let public_key = self.public_key;
        let Some(pairing) = self.pairings.get_mut(&connection) else { return Self::refuse(connection, None) };
        if !pairing.receive_device_nonce(nonce) {
            self.pairings.remove(&connection);
            return Self::refuse(connection, None);
        }
        let Some(code) = pairing.comparison_code(&public_key) else { return Self::refuse(connection, None) };
        let reveal = SignalMessage::PairReveal { nonce: pairing.nonce.to_vec() };
        let name = pairing.device.name.clone();
        if self.dialog.is_some() {
            self.pairings.remove(&connection);
            let mut actions = vec![Action::Send(connection, reveal)];
            actions.extend(Self::refuse(connection, Some(Reason::PairingBusy)));
            return actions;
        }
        self.dialog = Some(connection);
        vec![
            Action::Send(connection, reveal),
            Action::Emit("host-pairing", json!({ "connection": connection, "name": name, "code": code })),
        ]
    }

    /// The person at the PC compared the number.
    pub fn confirm_pairing(&mut self, connection: u64, matches: bool, now: f64) -> Vec<Action> {
        if self.dialog == Some(connection) {
            self.dialog = None;
        }
        let Some(pairing) = self.pairings.get_mut(&connection) else { return vec![] };
        if !matches || !pairing.confirm_on_host() {
            self.pairings.remove(&connection);
            let mut actions = Self::refuse(connection, Some(Reason::RejectedOnHost));
            actions.push(Action::Emit("host-log", json!({ "event": "pairingRejected" })));
            return actions;
        }
        self.finish_pairing(connection, now)
    }

    fn finish_pairing(&mut self, connection: u64, _now: f64) -> Vec<Action> {
        if !self.pairings.get(&connection).is_some_and(LanPairing::is_complete) {
            return vec![];
        }
        let pairing = self.pairings.remove(&connection).expect("checked above");
        self.config.devices.retain(|d| d.id != pairing.device.id);
        let name = pairing.device.name.clone();
        self.config.devices.push(pairing.device);
        self.just_paired.insert(connection);
        vec![
            Action::Save,
            Action::Send(connection, SignalMessage::PairConfirmed {}),
            Action::Emit("host-devices-changed", json!({})),
            Action::Emit("host-log", json!({ "event": "paired", "name": name })),
        ]
    }

    fn hello(&mut self, connection: u64, device_id: String, code: Option<String>, now: f64) -> Vec<Action> {
        if self.pending.remove(&connection).is_none() {
            return vec![];
        }
        let Some(remote_key) = self.remote_keys.get(&connection).copied() else { return Self::refuse(connection, None) };
        let peer = auth::authenticated_peer(&device_id, &remote_key, &self.config.devices).cloned();
        let just_paired = self.just_paired.remove(&connection);
        let mut extra = Vec::new();
        let token_ok = code.as_deref().and_then(|c| c.strip_prefix("t:")).is_some_and(|t| self.tokens.is_valid(t, &device_id, now));
        let requires_code = self.config.requires_code_each_session;
        let decision = auth::decide_hello(peer.is_some(), just_paired, code.as_deref(), requires_code, |_| token_ok, |code| {
            let (reason, actions) = self.check_code(code, Purpose::Session, now);
            extra = actions;
            reason
        });
        let mut actions = extra;
        let (how, issue_token) = match decision {
            HelloDecision::Accept { how, issue_token } => (how, issue_token),
            HelloDecision::NotPaired => {
                actions.extend(Self::refuse(connection, Some(Reason::NotPaired)));
                return actions;
            }
            HelloDecision::SessionExpired => {
                actions.extend(Self::refuse(connection, Some(Reason::SessionExpired)));
                return actions;
            }
            HelloDecision::CodeRequired => {
                actions.push(Action::Send(connection, SignalMessage::CodeRequired {}));
                actions.push(Action::Close(connection));
                return actions;
            }
            HelloDecision::Refused(reason) => {
                actions.extend(Self::refuse(connection, Some(reason)));
                return actions;
            }
        };
        let peer = peer.expect("accepted hellos have a peer");
        // A new session replaces the old one, so a client that lost its network gets back at once.
        if let Some(old) = self.session.take() {
            actions.push(Action::Send(old.connection, SignalMessage::Bye {}));
            actions.push(Action::Close(old.connection));
            actions.push(Action::StopMedia);
            actions.push(Action::Emit("host-session-ended", json!({})));
        }
        self.session = Some(Session { connection, device_id: device_id.clone(), name: peer.name.clone() });
        actions.push(Action::Send(connection, SignalMessage::Accepted { platform: Some("windows".into()) }));
        if issue_token {
            let token = self.tokens.issue(&device_id, now);
            actions.push(Action::Send(connection, SignalMessage::SessionToken { token }));
        }
        actions.push(Action::StartMedia);
        actions.push(Action::Emit("host-session-started", json!({ "name": peer.name, "how": how.as_str() })));
        actions
    }

    /// Offer and candidates from the WebRTC connection; nothing else leaves this way.
    pub fn outgoing(&mut self, message: SignalMessage) -> Vec<Action> {
        let Some(session) = &self.session else { return vec![] };
        match message {
            SignalMessage::Offer { .. } | SignalMessage::Candidate { .. } => vec![Action::Send(session.connection, message)],
            _ => vec![],
        }
    }

    /// Ends the session; `say_bye` when the PC ends it (the client then does not reconnect).
    pub fn end_session(&mut self, say_bye: bool) -> Vec<Action> {
        let Some(session) = self.session.take() else { return vec![] };
        let mut actions = Vec::new();
        if say_bye {
            actions.push(Action::Send(session.connection, SignalMessage::Bye {}));
        }
        actions.push(Action::Close(session.connection));
        actions.push(Action::StopMedia);
        actions.push(Action::Emit("host-session-ended", json!({})));
        actions
    }

    pub fn remove_device(&mut self, id: &str) -> Vec<Action> {
        self.config.devices.retain(|d| d.id != id);
        self.tokens.revoke(id);
        let mut actions = vec![Action::Save, Action::Emit("host-devices-changed", json!({}))];
        if self.session.as_ref().is_some_and(|s| s.device_id == id) {
            actions.extend(self.end_session(true));
        }
        actions
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto::crypto::comparison_code;

    const NOW: f64 = 1_000_000.0;

    fn core() -> Core {
        let mut config = HostConfig { enabled: true, ..HostConfig::default() };
        config.totp_secret = STANDARD.encode(b"12345678901234567890");
        config.ensure_id();
        Core::new(config, [9; 32], "HOST-ID".into(), "Felix PC".into())
    }

    fn code(at: f64) -> String {
        Totp { secret: b"12345678901234567890".to_vec() }.code(at)
    }

    fn sent(actions: &[Action]) -> Vec<SignalMessage> {
        actions.iter().filter_map(|a| if let Action::Send(_, m) = a { Some(m.clone()) } else { None }).collect()
    }

    fn pair(core: &mut Core, connection: u64, key: [u8; 32]) {
        core.opened(connection, "10.0.0.2", key, NOW);
        let actions = core.message(connection, SignalMessage::PairRequest {
            device_name: "iPad".into(), device_id: "IPAD".into(), public_key: key.to_vec(), code: code(NOW),
        }, NOW);
        let SignalMessage::PairInfo { commitment: c, mac_id, .. } = &sent(&actions)[0] else { panic!("{actions:?}") };
        assert_eq!(mac_id, &core.config.host_id);
        let actions = core.message(connection, SignalMessage::PairNonce { nonce: vec![5; 32] }, NOW);
        let SignalMessage::PairReveal { nonce } = &sent(&actions)[0] else { panic!() };
        // The commitment binds the revealed nonce, and both sides compute the same number.
        assert_eq!(c, &commitment(&[9; 32], &key, nonce).to_vec());
        let shown = actions.iter().find_map(|a| match a {
            Action::Emit("host-pairing", v) => Some(v["code"].as_str().unwrap().to_string()),
            _ => None,
        }).unwrap();
        assert_eq!(shown, comparison_code(&[9; 32], &key, &[&[5u8; 32][..], nonce].concat()));
        assert!(core.confirm_pairing(connection, true, NOW).is_empty());
        let done = core.message(connection, SignalMessage::PairConfirmed {}, NOW);
        assert!(sent(&done).contains(&SignalMessage::PairConfirmed {}));
        assert!(done.contains(&Action::Save));
    }

    #[test]
    fn pairing_then_hello_starts_a_session_with_platform() {
        let mut core = core();
        pair(&mut core, 1, [1; 32]);
        let actions = core.message(1, SignalMessage::Hello { device_name: "iPad".into(), device_id: "IPAD".into(), code: None }, NOW);
        let messages = sent(&actions);
        assert_eq!(messages[0], SignalMessage::Accepted { platform: Some("windows".into()) });
        assert!(matches!(messages[1], SignalMessage::SessionToken { .. }));
        assert_eq!(core.session.as_ref().unwrap().name, "iPad");
        assert!(actions.contains(&Action::StartMedia));
    }

    #[test]
    fn hello_needs_key_and_code() {
        let mut core = core();
        pair(&mut core, 1, [1; 32]);
        core.closed(1);
        // Same claimed ID, other key: not paired.
        core.opened(2, "10.0.0.3", [2; 32], NOW);
        let actions = core.message(2, SignalMessage::Hello { device_name: "x".into(), device_id: "IPAD".into(), code: None }, NOW);
        assert!(matches!(&sent(&actions)[0], SignalMessage::Denied { key: Some(k), .. } if k.id == "notPaired"));
        // Right key, no code: the PC asks for one.
        core.opened(3, "10.0.0.2", [1; 32], NOW);
        let actions = core.message(3, SignalMessage::Hello { device_name: "iPad".into(), device_id: "IPAD".into(), code: None }, NOW);
        assert_eq!(sent(&actions), vec![SignalMessage::CodeRequired {}]);
        // With a fresh code it gets in and a token.
        core.opened(4, "10.0.0.2", [1; 32], NOW + 60.0);
        let actions = core.message(4, SignalMessage::Hello { device_name: "iPad".into(), device_id: "IPAD".into(), code: Some(code(NOW + 60.0)) }, NOW + 60.0);
        let SignalMessage::SessionToken { token } = &sent(&actions)[1] else { panic!("{actions:?}") };
        // The token works on the next connection and replaces the session.
        core.opened(5, "10.0.0.2", [1; 32], NOW + 61.0);
        let actions = core.message(5, SignalMessage::Hello { device_name: "iPad".into(), device_id: "IPAD".into(), code: Some(format!("t:{token}")) }, NOW + 61.0);
        assert!(actions.contains(&Action::Close(4)));
        assert_eq!(core.session.as_ref().unwrap().connection, 5);
    }

    #[test]
    fn disabled_or_unset_host_refuses() {
        let mut core = core();
        core.config.enabled = false;
        core.opened(1, "a", [1; 32], NOW);
        let actions = core.message(1, SignalMessage::PairRequest { device_name: "x".into(), device_id: "X".into(), public_key: vec![1; 32], code: code(NOW) }, NOW);
        assert!(matches!(&sent(&actions)[0], SignalMessage::Denied { key: Some(k), .. } if k.id == "macNotReady"));
    }

    #[test]
    fn rejected_pairing_stores_nothing() {
        let mut core = core();
        core.opened(1, "a", [1; 32], NOW);
        core.message(1, SignalMessage::PairRequest { device_name: "x".into(), device_id: "X".into(), public_key: vec![1; 32], code: code(NOW) }, NOW);
        core.message(1, SignalMessage::PairNonce { nonce: vec![5; 32] }, NOW);
        let actions = core.confirm_pairing(1, false, NOW);
        assert!(matches!(&sent(&actions)[0], SignalMessage::Denied { key: Some(k), .. } if k.id == "rejectedOnMac"));
        assert!(core.config.devices.is_empty());
    }

    #[test]
    fn wrong_pairing_code_is_refused_and_counted() {
        let mut core = core();
        core.opened(1, "a", [1; 32], NOW);
        let actions = core.message(1, SignalMessage::PairRequest { device_name: "x".into(), device_id: "X".into(), public_key: vec![1; 32], code: "000000".into() }, NOW);
        assert!(actions.contains(&Action::Save));
        assert!(matches!(&sent(&actions)[0], SignalMessage::Denied { key: Some(k), .. } if k.id == "wrongCode"));
    }

    #[test]
    fn only_offer_and_candidates_go_out_and_answers_go_to_media() {
        let mut core = core();
        pair(&mut core, 1, [1; 32]);
        core.message(1, SignalMessage::Hello { device_name: "iPad".into(), device_id: "IPAD".into(), code: None }, NOW);
        assert_eq!(core.outgoing(SignalMessage::Offer { sdp: "v=0".into() }).len(), 1);
        assert!(core.outgoing(SignalMessage::PairConfirmed {}).is_empty());
        let answer = core.message(1, SignalMessage::Answer { sdp: "v=0".into() }, NOW);
        assert!(matches!(&answer[0], Action::ToMedia(SignalMessage::Answer { .. })));
        assert!(core.end_session(true).contains(&Action::StopMedia));
    }

    #[test]
    fn floods_from_one_address_only_evict_their_own() {
        let mut core = core();
        core.opened(1, "a", [1; 32], 1.0);
        core.opened(2, "a", [1; 32], 2.0);
        let actions = core.opened(3, "a", [1; 32], 3.0);
        assert_eq!(actions, vec![Action::Close(1)]);
    }
}

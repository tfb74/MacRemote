//! Who gets in on the Windows host (D13, D20, D27, D32): the same decisions as the Mac's
//! `HostAuthorization.swift`, free of UI and networking so they can be tested.

use crate::proto::crypto::{comparison_code, random_bytes};
use crate::proto::messages::{ReasonKey, SignalMessage};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashMap;

/// A device allowed to control this PC; its key was proven in the pairing handshake.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairedDevice {
    pub id: String,
    pub name: String,
    /// Base64 of the X25519 key.
    pub public_key: String,
    pub paired_at: f64,
}

impl PairedDevice {
    pub fn key(&self) -> Option<[u8; 32]> {
        use base64::Engine;
        base64::engine::general_purpose::STANDARD.decode(&self.public_key).ok()?.try_into().ok()
    }
}

/// Why a connection was refused; the client words it in its own language (D23).
#[derive(Debug, Clone, PartialEq)]
pub enum Reason {
    WrongCode,
    CodeReused,
    LockedOut { minutes: i64 },
    NotPaired,
    SessionExpired,
    PairingBusy,
    DeviceIdTaken,
    PairingTimedOut,
    RejectedOnHost,
    HostNotReady,
}

impl Reason {
    pub fn message(&self) -> SignalMessage {
        let (id, text, minutes) = match self {
            Reason::WrongCode => ("wrongCode", "Wrong code.".to_string(), None),
            Reason::CodeReused => ("codeReused", "This code was already used. Wait for the next one.".to_string(), None),
            Reason::LockedOut { minutes } => (
                "lockedOut",
                format!("Too many failed attempts. Please wait {minutes} minutes."),
                Some(*minutes),
            ),
            Reason::NotPaired => ("notPaired", "This device is not paired with this PC.".to_string(), None),
            Reason::SessionExpired => ("sessionExpired", "The session expired. Enter a new code.".to_string(), None),
            Reason::PairingBusy => ("pairingBusy", "The PC is already pairing with another device.".to_string(), None),
            Reason::DeviceIdTaken => ("deviceIDTaken", "Another device with this ID is already paired.".to_string(), None),
            Reason::PairingTimedOut => ("pairingTimedOut", "Pairing timed out.".to_string(), None),
            Reason::RejectedOnHost => ("rejectedOnMac", "Pairing was rejected on the PC.".to_string(), None),
            Reason::HostNotReady => ("macNotReady", "The PC is not ready yet.".to_string(), None),
        };
        SignalMessage::Denied {
            reason: text,
            key: Some(ReasonKey { id: id.into(), minutes, detail: None, name: None }),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HowAuthorized {
    JustPaired,
    WithoutCode,
    SessionToken,
    AuthenticatorCode,
}

impl HowAuthorized {
    pub fn as_str(self) -> &'static str {
        match self {
            HowAuthorized::JustPaired => "justPaired",
            HowAuthorized::WithoutCode => "withoutCode",
            HowAuthorized::SessionToken => "sessionToken",
            HowAuthorized::AuthenticatorCode => "authenticatorCode",
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum HelloDecision {
    Accept { how: HowAuthorized, issue_token: bool },
    NotPaired,
    SessionExpired,
    CodeRequired,
    Refused(Reason),
}

/// The paired device behind a LAN connection, by the key the handshake proved – never by the
/// claimed ID alone.
pub fn authenticated_peer<'a>(claimed_id: &str, remote_key: &[u8; 32], peers: &'a [PairedDevice]) -> Option<&'a PairedDevice> {
    peers.iter().find(|p| p.id == claimed_id && p.key().as_ref() == Some(remote_key))
}

pub fn decide_hello(
    peer_known: bool,
    just_paired: bool,
    code: Option<&str>,
    requires_code_each_session: bool,
    token_is_valid: impl FnOnce(&str) -> bool,
    check_code: impl FnOnce(&str) -> Option<Reason>,
) -> HelloDecision {
    if !peer_known {
        return HelloDecision::NotPaired;
    }
    if just_paired {
        return HelloDecision::Accept { how: HowAuthorized::JustPaired, issue_token: true };
    }
    match code {
        Some(code) if code.starts_with("t:") => {
            if token_is_valid(&code[2..]) {
                HelloDecision::Accept { how: HowAuthorized::SessionToken, issue_token: false }
            } else {
                HelloDecision::SessionExpired
            }
        }
        Some(code) => match check_code(code) {
            Some(reason) => HelloDecision::Refused(reason),
            None => HelloDecision::Accept { how: HowAuthorized::AuthenticatorCode, issue_token: true },
        },
        None if requires_code_each_session => HelloDecision::CodeRequired,
        None => HelloDecision::Accept { how: HowAuthorized::WithoutCode, issue_token: false },
    }
}

/// A LAN pairing request. The code is checked last, so a busy PC or a taken ID never uses up
/// one of the few attempts. `None`: refuse without a reason (malformed or out of order).
pub fn decide_pair_request(
    remote_key: &[u8; 32],
    claimed_key: &[u8],
    already_pairing: bool,
    device_id_taken: bool,
    dialog_open: bool,
    check_code: impl FnOnce() -> Option<Reason>,
) -> Result<(), Option<Reason>> {
    if claimed_key != remote_key || already_pairing {
        return Err(None);
    }
    if device_id_taken {
        return Err(Some(Reason::DeviceIdTaken));
    }
    if dialog_open {
        return Err(Some(Reason::PairingBusy));
    }
    if let Some(reason) = check_code() {
        return Err(Some(reason));
    }
    Ok(())
}

/// One LAN pairing on one connection, steps only in this order: commitment sent → device nonce
/// → reveal → both people confirm the number → paired.
pub struct LanPairing {
    pub device: PairedDevice,
    pub device_key: [u8; 32],
    pub nonce: [u8; 32],
    device_nonce: Option<Vec<u8>>,
    pub host_confirmed: bool,
    pub device_confirmed: bool,
}

impl LanPairing {
    pub fn new(device: PairedDevice, device_key: [u8; 32]) -> Self {
        Self::with_nonce(device, device_key, random_bytes::<32>())
    }

    pub fn with_nonce(device: PairedDevice, device_key: [u8; 32], nonce: [u8; 32]) -> Self {
        LanPairing { device, device_key, nonce, device_nonce: None, host_confirmed: false, device_confirmed: false }
    }

    pub fn revealed(&self) -> bool {
        self.device_nonce.is_some()
    }

    pub fn receive_device_nonce(&mut self, nonce: &[u8]) -> bool {
        if self.device_nonce.is_some() || nonce.len() != 32 {
            return false;
        }
        self.device_nonce = Some(nonce.to_vec());
        true
    }

    /// The number both screens show: device nonce, then ours (as `LANPairingFlow`).
    pub fn comparison_code(&self, host_key: &[u8; 32]) -> Option<String> {
        let device_nonce = self.device_nonce.as_ref()?;
        Some(comparison_code(host_key, &self.device_key, &[&device_nonce[..], &self.nonce[..]].concat()))
    }

    pub fn confirm_on_host(&mut self) -> bool {
        self.host_confirmed = self.revealed();
        self.host_confirmed
    }

    pub fn confirm_on_device(&mut self) -> bool {
        self.device_confirmed = self.revealed();
        self.device_confirmed
    }

    pub fn is_complete(&self) -> bool {
        self.host_confirmed && self.device_confirmed
    }
}

/// Short-lived tokens that let a device reconnect without a code (12 h, memory only).
#[derive(Default)]
pub struct SessionTokens {
    tokens: HashMap<String, ([u8; 32], f64)>,
}

impl SessionTokens {
    pub const LIFETIME: f64 = 12.0 * 3600.0;

    pub fn issue(&mut self, device_id: &str, now: f64) -> String {
        use base64::Engine;
        let token = base64::engine::general_purpose::STANDARD.encode(random_bytes::<32>());
        self.tokens.insert(device_id.to_string(), (Self::hash(&token), now + Self::LIFETIME));
        token
    }

    pub fn is_valid(&self, token: &str, device_id: &str, now: f64) -> bool {
        self.tokens
            .get(device_id)
            .is_some_and(|(hash, expires)| *expires > now && *hash == Self::hash(token))
    }

    pub fn revoke(&mut self, device_id: &str) {
        self.tokens.remove(device_id);
    }

    fn hash(token: &str) -> [u8; 32] {
        Sha256::digest(token.as_bytes()).into()
    }
}

/// Which waiting connections to close for a new one from `new_address` (as the Mac's
/// `PendingConnectionLimits`): a flood from one address only pushes out its own connections.
pub fn evictions(waiting: &[(u64, String, f64)], new_address: &str, max_total: usize, max_per_address: usize) -> Vec<u64> {
    let mut remaining: Vec<(u64, String, f64)> = waiting.to_vec();
    let mut evicted = Vec::new();
    let mut evict_oldest = |entries: Vec<(u64, String, f64)>, remaining: &mut Vec<(u64, String, f64)>| {
        if let Some(oldest) = entries.iter().min_by(|a, b| a.2.total_cmp(&b.2)) {
            evicted.push(oldest.0);
            remaining.retain(|e| e.0 != oldest.0);
        }
    };
    let same: Vec<_> = remaining.iter().filter(|e| e.1 == new_address).cloned().collect();
    if same.len() >= max_per_address {
        evict_oldest(same, &mut remaining);
    }
    if remaining.len() >= max_total {
        let all = remaining.clone();
        evict_oldest(all, &mut remaining);
    }
    evicted
}

#[cfg(test)]
mod tests {
    use super::*;

    fn device(key: [u8; 32]) -> PairedDevice {
        use base64::Engine;
        PairedDevice {
            id: "DEV".into(),
            name: "iPad".into(),
            public_key: base64::engine::general_purpose::STANDARD.encode(key),
            paired_at: 0.0,
        }
    }

    #[test]
    fn peer_needs_the_proven_key() {
        let peers = vec![device([1; 32])];
        assert!(authenticated_peer("DEV", &[1; 32], &peers).is_some());
        assert!(authenticated_peer("DEV", &[2; 32], &peers).is_none());
        assert!(authenticated_peer("OTHER", &[1; 32], &peers).is_none());
    }

    #[test]
    fn hello_decisions_match_the_mac() {
        let never = |_: &str| -> bool { panic!("token checked") };
        let no_code = |_: &str| -> Option<Reason> { panic!("code checked") };
        assert_eq!(decide_hello(false, false, None, false, never, no_code), HelloDecision::NotPaired);
        assert_eq!(
            decide_hello(true, true, Some("123456"), true, never, no_code),
            HelloDecision::Accept { how: HowAuthorized::JustPaired, issue_token: true }
        );
        assert_eq!(
            decide_hello(true, false, Some("t:abc"), true, |t| t == "abc", no_code),
            HelloDecision::Accept { how: HowAuthorized::SessionToken, issue_token: false }
        );
        assert_eq!(decide_hello(true, false, Some("t:x"), true, |_| false, no_code), HelloDecision::SessionExpired);
        assert_eq!(
            decide_hello(true, false, Some("123456"), true, never, |_| Some(Reason::WrongCode)),
            HelloDecision::Refused(Reason::WrongCode)
        );
        assert_eq!(
            decide_hello(true, false, Some("123456"), false, never, |_| None),
            HelloDecision::Accept { how: HowAuthorized::AuthenticatorCode, issue_token: true }
        );
        assert_eq!(decide_hello(true, false, None, true, never, no_code), HelloDecision::CodeRequired);
        assert_eq!(
            decide_hello(true, false, None, false, never, no_code),
            HelloDecision::Accept { how: HowAuthorized::WithoutCode, issue_token: false }
        );
    }

    #[test]
    fn pair_request_checks_the_code_last() {
        let key = [7; 32];
        let no_code = || -> Option<Reason> { panic!("code checked") };
        assert_eq!(decide_pair_request(&key, &[8; 32], false, false, false, no_code), Err(None));
        assert_eq!(decide_pair_request(&key, &key, true, false, false, no_code), Err(None));
        assert_eq!(decide_pair_request(&key, &key, false, true, false, no_code), Err(Some(Reason::DeviceIdTaken)));
        assert_eq!(decide_pair_request(&key, &key, false, false, true, no_code), Err(Some(Reason::PairingBusy)));
        assert_eq!(decide_pair_request(&key, &key, false, false, false, || Some(Reason::WrongCode)), Err(Some(Reason::WrongCode)));
        assert_eq!(decide_pair_request(&key, &key, false, false, false, || None), Ok(()));
    }

    #[test]
    fn pairing_steps_only_in_order() {
        let mut pairing = LanPairing::with_nonce(device([1; 32]), [1; 32], [2; 32]);
        assert!(!pairing.confirm_on_host());
        assert!(pairing.comparison_code(&[3; 32]).is_none());
        assert!(!pairing.receive_device_nonce(&[4; 31]));
        assert!(pairing.receive_device_nonce(&[4; 32]));
        assert!(!pairing.receive_device_nonce(&[4; 32]));
        let code = pairing.comparison_code(&[3; 32]).unwrap();
        assert_eq!(code, comparison_code(&[3; 32], &[1; 32], &[[4u8; 32], [2u8; 32]].concat()));
        assert!(pairing.confirm_on_host());
        assert!(!pairing.is_complete());
        assert!(pairing.confirm_on_device());
        assert!(pairing.is_complete());
    }

    #[test]
    fn tokens_are_per_device_and_expire() {
        let mut tokens = SessionTokens::default();
        let token = tokens.issue("A", 0.0);
        assert!(tokens.is_valid(&token, "A", 10.0));
        assert!(!tokens.is_valid(&token, "B", 10.0));
        assert!(!tokens.is_valid(&token, "A", SessionTokens::LIFETIME + 1.0));
        tokens.revoke("A");
        assert!(!tokens.is_valid(&token, "A", 10.0));
    }

    #[test]
    fn evictions_limit_floods() {
        let waiting = vec![(1, "a".to_string(), 1.0), (2, "a".to_string(), 2.0), (3, "b".to_string(), 0.5)];
        assert_eq!(evictions(&waiting, "a", 8, 2), vec![1]);
        assert_eq!(evictions(&waiting, "c", 3, 2), vec![3]);
        assert!(evictions(&waiting, "c", 8, 2).is_empty());
    }

    #[test]
    fn reasons_carry_keys() {
        let SignalMessage::Denied { key: Some(key), .. } = Reason::LockedOut { minutes: 4 }.message() else { panic!() };
        assert_eq!(key.id, "lockedOut");
        assert_eq!(key.minutes, Some(4));
    }
}

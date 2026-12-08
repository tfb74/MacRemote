//! Authenticator codes on the Windows host (D13, D20, D27): RFC 6238 (HMAC-SHA1, 6 digits, 30 s),
//! one-time use, and lockouts that double per round of failures. Same rules as the Mac
//! (`TOTP.swift`), so a Windows PC is no easier to guess than a Mac.

use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use sha1::Sha1;
use std::collections::HashMap;

pub struct Totp {
    pub secret: Vec<u8>,
}

impl Totp {
    pub const PERIOD: f64 = 30.0;

    pub fn generate_secret() -> Vec<u8> {
        crate::proto::crypto::random_bytes::<20>().to_vec()
    }

    pub fn step(now: f64) -> u64 {
        (now / Self::PERIOD).floor().max(0.0) as u64
    }

    pub fn code_for_step(&self, step: u64) -> String {
        let mut mac = Hmac::<Sha1>::new_from_slice(&self.secret).expect("HMAC takes any key length");
        mac.update(&step.to_be_bytes());
        let hash = mac.finalize().into_bytes();
        let offset = (hash[hash.len() - 1] & 0x0f) as usize;
        let binary = (u32::from(hash[offset] & 0x7f) << 24)
            | (u32::from(hash[offset + 1]) << 16)
            | (u32::from(hash[offset + 2]) << 8)
            | u32::from(hash[offset + 3]);
        format!("{:06}", binary % 1_000_000)
    }

    pub fn code(&self, now: f64) -> String {
        self.code_for_step(Self::step(now))
    }

    /// The matching step, allowing one step of clock drift either way.
    pub fn matching_step(&self, code: &str, now: f64) -> Option<u64> {
        let current = Self::step(now);
        [current, current.wrapping_sub(1), current + 1]
            .into_iter()
            .find(|step| self.code_for_step(*step) == code)
    }

    /// otpauth:// URI for the QR code authenticator apps scan.
    pub fn provisioning_uri(&self, account: &str) -> String {
        let issuer = "MacRemote";
        format!(
            "otpauth://totp/{}:{}?secret={}&issuer={}&algorithm=SHA1&digits=6&period=30",
            urlencoding::encode(issuer),
            urlencoding::encode(account),
            base32_encode(&self.secret),
            issuer
        )
    }
}

const ALPHABET: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

/// RFC 4648 Base32 without padding, the secret format of authenticator apps.
pub fn base32_encode(data: &[u8]) -> String {
    let mut out = String::new();
    let (mut buffer, mut bits) = (0u32, 0u32);
    for byte in data {
        buffer = (buffer << 8) | u32::from(*byte);
        bits += 8;
        while bits >= 5 {
            out.push(ALPHABET[((buffer >> (bits - 5)) & 31) as usize] as char);
            bits -= 5;
        }
        buffer &= (1 << bits) - 1;
    }
    if bits > 0 {
        out.push(ALPHABET[((buffer << (5 - bits)) & 31) as usize] as char);
    }
    out
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Purpose {
    Pairing,
    Session,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Check {
    Accepted,
    WrongCode,
    Reused,
    LockedOut,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct Bucket {
    failures: u32,
    lockouts: u32,
    locked_until: f64,
}

/// What must survive a restart (stored with the host state): the last used step and lockouts.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct GuardState {
    last_used_step: u64,
    buckets: HashMap<Purpose, Bucket>,
}

impl GuardState {
    pub const MAX_FAILURES: u32 = 5;
    pub const BASE_LOCKOUT: f64 = 60.0;
    pub const MAX_LOCKOUT: f64 = 3600.0;

    pub fn check(&mut self, totp: &Totp, code: &str, purpose: Purpose, now: f64) -> Check {
        let bucket = self.buckets.entry(purpose).or_default();
        if now < bucket.locked_until {
            return Check::LockedOut;
        }
        let digits: String = code.chars().filter(char::is_ascii_digit).collect();
        let Some(step) = totp.matching_step(&digits, now) else {
            bucket.failures += 1;
            if bucket.failures >= Self::MAX_FAILURES {
                let lockout = (Self::BASE_LOCKOUT * 2f64.powi(bucket.lockouts as i32)).min(Self::MAX_LOCKOUT);
                bucket.locked_until = now + lockout;
                bucket.lockouts += 1;
                bucket.failures = 0;
            }
            return Check::WrongCode;
        };
        if step <= self.last_used_step {
            return Check::Reused;
        }
        self.last_used_step = step;
        *bucket = Bucket::default();
        Check::Accepted
    }

    pub fn lockout_remaining(&self, purpose: Purpose, now: f64) -> f64 {
        self.buckets.get(&purpose).map_or(0.0, |b| (b.locked_until - now).max(0.0))
    }

    /// The person at the PC lifts a lockout; a used code stays used.
    pub fn clear_lockout(&mut self, purpose: Purpose) {
        self.buckets.insert(purpose, Bucket::default());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rfc() -> Totp {
        Totp { secret: b"12345678901234567890".to_vec() }
    }

    #[test]
    fn rfc6238_vectors() {
        // RFC 6238 appendix B (SHA1), last six digits.
        assert_eq!(rfc().code(59.0), "287082");
        assert_eq!(rfc().code(1_111_111_109.0), "081804");
        assert_eq!(rfc().code(1_234_567_890.0), "005924");
        assert_eq!(rfc().code(2_000_000_000.0), "279037");
    }

    #[test]
    fn base32_matches_rfc4648() {
        assert_eq!(base32_encode(b"foobar"), "MZXW6YTBOI");
        assert_eq!(base32_encode(b"12345678901234567890"), "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ");
    }

    #[test]
    fn codes_are_single_use_and_drift_tolerant() {
        let totp = rfc();
        let mut guard = GuardState::default();
        let now = 1_000_000.0;
        assert_eq!(guard.check(&totp, &totp.code(now - 30.0), Purpose::Session, now), Check::Accepted);
        assert_eq!(guard.check(&totp, &totp.code(now - 30.0), Purpose::Session, now), Check::Reused);
        assert_eq!(guard.check(&totp, &totp.code(now), Purpose::Session, now), Check::Accepted);
    }

    #[test]
    fn lockout_doubles_and_purposes_are_separate() {
        let totp = rfc();
        let mut guard = GuardState::default();
        let now = 1_000_000.0;
        for _ in 0..5 {
            assert_eq!(guard.check(&totp, "000000", Purpose::Pairing, now), Check::WrongCode);
        }
        assert_eq!(guard.check(&totp, &totp.code(now), Purpose::Pairing, now), Check::LockedOut);
        assert_eq!(guard.lockout_remaining(Purpose::Pairing, now), 60.0);
        // Strangers locking pairing do not lock the owner's sessions.
        assert_eq!(guard.check(&totp, &totp.code(now), Purpose::Session, now), Check::Accepted);
        let later = now + 61.0;
        for _ in 0..5 {
            guard.check(&totp, "000000", Purpose::Pairing, later);
        }
        assert_eq!(guard.lockout_remaining(Purpose::Pairing, later), 120.0);
        guard.clear_lockout(Purpose::Pairing);
        assert_eq!(guard.lockout_remaining(Purpose::Pairing, later), 0.0);
    }

    #[test]
    fn state_survives_a_round_trip() {
        let totp = rfc();
        let mut guard = GuardState::default();
        guard.check(&totp, &totp.code(500.0), Purpose::Session, 500.0);
        let restored: GuardState = serde_json::from_str(&serde_json::to_string(&guard).unwrap()).unwrap();
        let mut restored = restored;
        assert_eq!(restored.check(&totp, &totp.code(500.0), Purpose::Session, 500.0), Check::Reused);
    }
}

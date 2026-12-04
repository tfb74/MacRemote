//! Cryptography of the MacRemote protocol (docs/PROTOCOL.md §3, §5, §6), byte-compatible with
//! the Swift kit and checked against `Packages/MacRemoteKit/TestVectors/protocol-v1.json`.

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Nonce};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use rand::rngs::OsRng;
use rand::RngCore;
use sha2::{Digest, Sha256};
use x25519_dalek::{PublicKey, StaticSecret};

pub const KEY_LEN: usize = 32;
const TAG_LEN: usize = 16;
const LAN_SALT: &[u8] = b"macremote-lan-v1";

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum CryptoError {
    Malformed,
    /// The host's long-term key is not the paired Mac's.
    WrongHost,
    DecryptionFailed,
}

impl std::fmt::Display for CryptoError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for CryptoError {}

/// A device's long-term X25519 key.
#[derive(Clone)]
pub struct Identity(StaticSecret);

impl Identity {
    pub fn generate() -> Self {
        Identity(StaticSecret::random_from_rng(OsRng))
    }

    pub fn from_bytes(bytes: [u8; 32]) -> Self {
        Identity(StaticSecret::from(bytes))
    }

    pub fn to_bytes(&self) -> [u8; 32] {
        self.0.to_bytes()
    }

    pub fn public_key(&self) -> [u8; 32] {
        PublicKey::from(&self.0).to_bytes()
    }

    pub(crate) fn secret(&self) -> &StaticSecret {
        &self.0
    }
}

fn to_key(bytes: &[u8]) -> Result<[u8; 32], CryptoError> {
    bytes.try_into().map_err(|_| CryptoError::Malformed)
}

/// X25519; an all-zero result (low-order public key) is refused.
fn dh(secret: &StaticSecret, public: &[u8]) -> Result<[u8; 32], CryptoError> {
    let shared = secret.diffie_hellman(&PublicKey::from(to_key(public)?)).to_bytes();
    if shared.iter().all(|b| *b == 0) {
        return Err(CryptoError::Malformed);
    }
    Ok(shared)
}

fn hkdf(ikm: &[u8], salt: &[u8], info: &[u8], len: usize) -> Vec<u8> {
    let mut out = vec![0u8; len];
    Hkdf::<Sha256>::new(Some(salt), ikm)
        .expand(info, &mut out)
        .expect("HKDF output length is valid");
    out
}

fn seal_raw(key: &[u8], nonce: &[u8; 12], plaintext: &[u8], aad: &[u8]) -> Vec<u8> {
    ChaCha20Poly1305::new_from_slice(key)
        .expect("32-byte key")
        .encrypt(Nonce::from_slice(nonce), Payload { msg: plaintext, aad })
        .expect("ChaCha20-Poly1305 encryption cannot fail")
}

fn open_raw(key: &[u8], nonce: &[u8; 12], sealed: &[u8], aad: &[u8]) -> Result<Vec<u8>, CryptoError> {
    if sealed.len() < TAG_LEN {
        return Err(CryptoError::Malformed);
    }
    ChaCha20Poly1305::new_from_slice(key)
        .expect("32-byte key")
        .decrypt(Nonce::from_slice(nonce), Payload { msg: sealed, aad })
        .map_err(|_| CryptoError::DecryptionFailed)
}

pub fn random_bytes<const N: usize>() -> [u8; N] {
    let mut out = [0u8; N];
    OsRng.fill_bytes(&mut out);
    out
}

// MARK: LAN handshake (§3)

/// Encrypts and decrypts frames after the handshake; nonces are per-direction counters.
pub struct Session {
    send_key: [u8; 32],
    receive_key: [u8; 32],
    send_counter: u64,
    receive_counter: u64,
}

impl Session {
    fn nonce(counter: u64) -> [u8; 12] {
        let mut nonce = [0u8; 12];
        nonce[4..].copy_from_slice(&counter.to_be_bytes());
        nonce
    }

    pub fn seal(&mut self, plaintext: &[u8]) -> Vec<u8> {
        let frame = seal_raw(&self.send_key, &Self::nonce(self.send_counter), plaintext, &[]);
        self.send_counter += 1;
        frame
    }

    pub fn open(&mut self, frame: &[u8]) -> Result<Vec<u8>, CryptoError> {
        let plaintext = open_raw(&self.receive_key, &Self::nonce(self.receive_counter), frame, &[])?;
        self.receive_counter += 1;
        Ok(plaintext)
    }

    pub fn send_key(&self) -> &[u8; 32] {
        &self.send_key
    }

    pub fn receive_key(&self) -> &[u8; 32] {
        &self.receive_key
    }
}

/// Client side of the three-message handshake.
pub struct ClientHandshake {
    identity: Identity,
    ephemeral: StaticSecret,
    expected_host_key: Option<[u8; 32]>,
}

pub struct HandshakeResult {
    pub message: Vec<u8>,
    pub session: Session,
    pub host_key: [u8; 32],
}

impl ClientHandshake {
    /// `expected_host_key`: the paired Mac's key; `None` only while pairing.
    pub fn new(identity: Identity, expected_host_key: Option<[u8; 32]>) -> Self {
        Self::with_ephemeral(identity, expected_host_key, Identity::generate())
    }

    /// Fixed ephemeral key, only for tests.
    pub fn with_ephemeral(identity: Identity, expected_host_key: Option<[u8; 32]>, ephemeral: Identity) -> Self {
        ClientHandshake { identity, ephemeral: ephemeral.0, expected_host_key }
    }

    pub fn first_message(&self) -> [u8; 32] {
        PublicKey::from(&self.ephemeral).to_bytes()
    }

    /// Takes message 2; returns message 3, the session and the host's long-term key.
    pub fn finish(&self, reply: &[u8]) -> Result<HandshakeResult, CryptoError> {
        if reply.len() != 2 * KEY_LEN {
            return Err(CryptoError::Malformed);
        }
        let host_ephemeral = &reply[..KEY_LEN];
        let host_key = to_key(&reply[KEY_LEN..])?;
        if let Some(expected) = self.expected_host_key {
            if expected != host_key {
                return Err(CryptoError::WrongHost);
            }
        }
        let ee = dh(&self.ephemeral, host_ephemeral)?;
        let es = dh(&self.ephemeral, &host_key)?;
        let transcript = [&self.first_message()[..], host_ephemeral, &host_key].concat();
        let static_key = hkdf(&[ee, es].concat(), LAN_SALT, &transcript, KEY_LEN);
        let identity_key = self.identity.public_key();
        let message = seal_raw(&static_key, &[0u8; 12], &identity_key, &transcript);

        let se = dh(&self.identity.0, host_ephemeral)?;
        let keys = hkdf(&[ee, es, se].concat(), LAN_SALT, &[&transcript[..], &identity_key].concat(), 2 * KEY_LEN);
        let session = Session {
            send_key: to_key(&keys[..KEY_LEN])?,
            receive_key: to_key(&keys[KEY_LEN..])?,
            send_counter: 0,
            receive_counter: 0,
        };
        Ok(HandshakeResult { message, session, host_key })
    }
}

/// Host side, used by tests (a stand-in Mac) only.
pub struct HostHandshake {
    identity: Identity,
    ephemeral: StaticSecret,
    client_ephemeral: Option<[u8; 32]>,
}

impl HostHandshake {
    pub fn new(identity: Identity, ephemeral: Identity) -> Self {
        HostHandshake { identity, ephemeral: ephemeral.0, client_ephemeral: None }
    }

    pub fn reply(&mut self, first: &[u8]) -> Result<Vec<u8>, CryptoError> {
        self.client_ephemeral = Some(to_key(first)?);
        Ok([PublicKey::from(&self.ephemeral).to_bytes(), self.identity.public_key()].concat())
    }

    pub fn finish(&self, third: &[u8]) -> Result<(Session, [u8; 32]), CryptoError> {
        let client_ephemeral = self.client_ephemeral.ok_or(CryptoError::Malformed)?;
        if third.len() != KEY_LEN + TAG_LEN {
            return Err(CryptoError::Malformed);
        }
        let ee = dh(&self.ephemeral, &client_ephemeral)?;
        let es = dh(&self.identity.0, &client_ephemeral)?;
        let transcript = [
            &client_ephemeral[..],
            &PublicKey::from(&self.ephemeral).to_bytes(),
            &self.identity.public_key(),
        ]
        .concat();
        let static_key = hkdf(&[ee, es].concat(), LAN_SALT, &transcript, KEY_LEN);
        let client_key = to_key(&open_raw(&static_key, &[0u8; 12], third, &transcript)?)?;
        let se = dh(&self.ephemeral, &client_key)?;
        let keys = hkdf(&[ee, es, se].concat(), LAN_SALT, &[&transcript[..], &client_key].concat(), 2 * KEY_LEN);
        let session = Session {
            send_key: to_key(&keys[KEY_LEN..])?,
            receive_key: to_key(&keys[..KEY_LEN])?,
            send_counter: 0,
            receive_counter: 0,
        };
        Ok((session, client_key))
    }
}

// MARK: Pairing (§5)

/// The number both screens show: "123 456".
pub fn comparison_code(host_key: &[u8], client_key: &[u8], nonces: &[u8]) -> String {
    let digest = Sha256::new()
        .chain_update(b"compare-v2")
        .chain_update(host_key)
        .chain_update(client_key)
        .chain_update(nonces)
        .finalize();
    let value = u32::from_be_bytes([digest[0], digest[1], digest[2], digest[3]]) % 1_000_000;
    let digits = format!("{value:06}");
    format!("{} {}", &digits[..3], &digits[3..])
}

pub fn commitment(host_key: &[u8], client_key: &[u8], nonce: &[u8]) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"commit-v1")
        .chain_update(host_key)
        .chain_update(client_key)
        .chain_update(nonce)
        .finalize()
        .into()
}

/// MacRemote IDs: 8 characters without 0/O/1/I; accepts any case and separators.
pub fn normalize_mac_id(input: &str) -> Option<String> {
    const ALPHABET: &str = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    let code: String = input.to_uppercase().chars().filter(|c| ALPHABET.contains(*c)).collect();
    (code.chars().count() == 8).then_some(code)
}

// MARK: Relay (§6)

pub fn relay_shared_key(identity: &Identity, their_public_key: &[u8]) -> Result<[u8; 32], CryptoError> {
    let secret = identity.secret().diffie_hellman(&PublicKey::from(to_key(their_public_key)?)).to_bytes();
    to_key(&hkdf(&secret, b"macremote", b"relay-v1", KEY_LEN))
}

pub fn stream_id(key: &[u8; 32], sender_id: &str) -> String {
    let mut mac = <Hmac<Sha256> as Mac>::new_from_slice(key).expect("any key length");
    mac.update(format!("stream:{sender_id}").as_bytes());
    hex::encode(&mac.finalize().into_bytes()[..16])
}

/// nonce ‖ ciphertext ‖ tag; the record name is authenticated.
pub fn relay_seal(plaintext: &[u8], key: &[u8; 32], record_name: &str) -> Vec<u8> {
    relay_seal_with_nonce(plaintext, key, record_name, random_bytes::<12>())
}

pub fn relay_seal_with_nonce(plaintext: &[u8], key: &[u8; 32], record_name: &str, nonce: [u8; 12]) -> Vec<u8> {
    [&nonce[..], &seal_raw(key, &nonce, plaintext, record_name.as_bytes())].concat()
}

pub fn relay_open(sealed: &[u8], key: &[u8; 32], record_name: &str) -> Result<Vec<u8>, CryptoError> {
    if sealed.len() < 12 + TAG_LEN {
        return Err(CryptoError::Malformed);
    }
    let nonce: [u8; 12] = sealed[..12].try_into().expect("checked length");
    open_raw(key, &nonce, &sealed[12..], record_name.as_bytes())
}

pub fn sha256_hex(data: &[u8]) -> String {
    hex::encode(Sha256::digest(data))
}

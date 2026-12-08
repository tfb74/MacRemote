//! Everything the client keeps between runs (D28): one JSON document, encrypted with DPAPI for
//! the current Windows user. A copy on another PC or user account does not open, so the portable
//! version on a lost USB stick gives no access to a Mac; there the Mac is simply paired again.
//!
//! Location: `data\` next to the exe when a file `portable` lies there, else `%APPDATA%\MacRemote`.
//! On macOS (development only) the file is plain JSON with owner-only permissions.

use crate::proto::crypto::Identity;
use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairedMac {
    /// The Mac's device ID (UUID).
    pub id: String,
    pub name: String,
    /// Base64 of the Mac's X25519 public key.
    pub public_key: String,
    /// MacRemote ID, for the relay (`host-<MacID>`).
    pub mac_id: String,
}

impl PairedMac {
    pub fn key(&self) -> Option<[u8; 32]> {
        STANDARD.decode(&self.public_key).ok()?.try_into().ok()
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// Windows Ctrl acts as ⌘ and the Windows key as Control (Ctrl+C copies on the Mac).
    pub ctrl_as_command: bool,
    /// Windows key, Alt+Tab and Ctrl+Esc go to the Mac while the session window is in front.
    pub capture_system_keys: bool,
    pub sync_clipboard: bool,
    /// "en", "de", "es"; `None` follows Windows.
    pub language: Option<String>,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { ctrl_as_command: true, capture_system_keys: true, sync_clipboard: true, language: None }
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct RelayState {
    pub web_auth_token: Option<String>,
    /// Next number to write per outgoing stream.
    pub out_seq: HashMap<String, i64>,
    /// Next number to read per incoming stream.
    pub in_next: HashMap<String, i64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct State {
    /// Base64 of the 32-byte X25519 private key.
    pub identity: String,
    pub device_id: String,
    pub consent_version: u32,
    pub settings: Settings,
    pub macs: Vec<PairedMac>,
    pub relay: RelayState,
    /// Last `wakeInfo` per Mac ID, as sent by the Mac (validated before use).
    pub wake: HashMap<String, serde_json::Value>,
}

pub struct Store {
    path: PathBuf,
    pub dir: PathBuf,
    pub portable: bool,
    pub state: State,
}

impl Store {
    pub fn data_dir() -> (PathBuf, bool) {
        if let Some(exe_dir) = std::env::current_exe().ok().and_then(|p| p.parent().map(Path::to_path_buf)) {
            if exe_dir.join("portable").exists() {
                return (exe_dir.join("data"), true);
            }
        }
        let base = dirs::config_dir().unwrap_or_else(std::env::temp_dir);
        (base.join("MacRemote"), false)
    }

    pub fn open() -> std::io::Result<Self> {
        let (dir, portable) = Self::data_dir();
        Self::open_in(dir, portable)
    }

    /// Only a missing `state.bin` means "new". Any other read error is returned, so a file we
    /// can't read right now (locked, permissions, a passing I/O error) is never replaced.
    pub fn open_in(dir: PathBuf, portable: bool) -> std::io::Result<Self> {
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("state.bin");
        let existing = match std::fs::read(&path) {
            Ok(data) => Some(data),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
            Err(e) => {
                log::error!("state.bin could not be read: {e}");
                return Err(e);
            }
        };
        let mut state = existing
            .as_ref()
            .and_then(|data| unprotect(data))
            .and_then(|json| serde_json::from_slice::<State>(&json).ok())
            .unwrap_or_default();
        if existing.is_some() && Self::identity_of(&state).is_none() {
            // Never overwrite pairings we could not read (a passing DPAPI error, a newer format):
            // the old file is kept next to the new one.
            let aside = dir.join(format!("state-unreadable-{}.bin", std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_secs())
                .unwrap_or(0)));
            match std::fs::rename(&path, &aside) {
                Ok(()) => log::warn!("state.bin unreadable, kept as {}", aside.display()),
                Err(e) => log::error!("state.bin unreadable and could not be moved aside: {e}"),
            }
        }
        if Self::identity_of(&state).is_none() {
            // New, unreadable (other PC or user) or damaged: start over with a fresh identity.
            state = State { settings: state.settings, consent_version: state.consent_version, ..State::default() };
            state.identity = STANDARD.encode(Identity::generate().to_bytes());
        }
        if state.device_id.is_empty() {
            state.device_id = uuid::Uuid::new_v4().to_string().to_uppercase();
        }
        let store = Store { path, dir, portable, state };
        store.save();
        Ok(store)
    }

    fn identity_of(state: &State) -> Option<Identity> {
        let bytes: [u8; 32] = STANDARD.decode(&state.identity).ok()?.try_into().ok()?;
        Some(Identity::from_bytes(bytes))
    }

    pub fn identity(&self) -> Identity {
        Self::identity_of(&self.state).expect("identity is set on open")
    }

    pub fn save(&self) {
        let json = serde_json::to_vec(&self.state).expect("state encodes");
        let Some(data) = protect(&json) else {
            log::error!("could not protect the state");
            return;
        };
        let temp = self.path.with_extension("tmp");
        if std::fs::write(&temp, data).is_ok() {
            restrict_permissions(&temp);
            let _ = std::fs::rename(&temp, &self.path);
        }
    }

    pub fn mac(&self, id: &str) -> Option<&PairedMac> {
        self.state.macs.iter().find(|m| m.id == id)
    }

    /// Adds or updates a paired Mac. A known ID with a different key is refused: that would let
    /// another machine take over an existing pairing.
    pub fn add_mac(&mut self, mac: PairedMac) -> bool {
        if let Some(existing) = self.state.macs.iter_mut().find(|m| m.id == mac.id) {
            if existing.public_key != mac.public_key {
                return false;
            }
            *existing = mac;
        } else {
            self.state.macs.push(mac);
        }
        self.save();
        true
    }

    pub fn remove_mac(&mut self, id: &str) {
        self.state.macs.retain(|m| m.id != id);
        self.state.wake.remove(id);
        self.save();
    }
}

#[cfg(unix)]
fn restrict_permissions(path: &Path) {
    use std::os::unix::fs::PermissionsExt;
    let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
}

#[cfg(not(unix))]
fn restrict_permissions(_path: &Path) {}

#[cfg(windows)]
mod dpapi {
    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{LocalFree, HLOCAL};
    use windows::Win32::Security::Cryptography::{
        CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    };

    const ENTROPY: &[u8] = b"MacRemote state v1";

    fn blob(data: &[u8]) -> CRYPT_INTEGER_BLOB {
        CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 }
    }

    unsafe fn take(out: CRYPT_INTEGER_BLOB) -> Vec<u8> {
        let bytes = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        let _ = LocalFree(HLOCAL(out.pbData as *mut core::ffi::c_void));
        bytes
    }

    pub fn protect(data: &[u8]) -> Option<Vec<u8>> {
        let entropy = blob(ENTROPY);
        let mut out = CRYPT_INTEGER_BLOB::default();
        unsafe {
            CryptProtectData(&blob(data), PCWSTR::null(), Some(&entropy), None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out)
                .ok()?;
            Some(take(out))
        }
    }

    pub fn unprotect(data: &[u8]) -> Option<Vec<u8>> {
        let entropy = blob(ENTROPY);
        let mut out = CRYPT_INTEGER_BLOB::default();
        unsafe {
            CryptUnprotectData(&blob(data), None, Some(&entropy), None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out)
                .ok()?;
            Some(take(out))
        }
    }
}

#[cfg(windows)]
fn protect(data: &[u8]) -> Option<Vec<u8>> {
    dpapi::protect(data)
}

#[cfg(windows)]
fn unprotect(data: &[u8]) -> Option<Vec<u8>> {
    dpapi::unprotect(data)
}

#[cfg(not(windows))]
fn protect(data: &[u8]) -> Option<Vec<u8>> {
    Some(data.to_vec())
}

#[cfg(not(windows))]
fn unprotect(data: &[u8]) -> Option<Vec<u8>> {
    Some(data.to_vec())
}

#[cfg(test)]
mod read_error_tests {
    use super::*;

    /// A state file that exists but cannot be read now (here: a folder in its place) is no
    /// reason to start over: opening fails and nothing is written.
    #[test]
    fn read_errors_do_not_overwrite_the_state() {
        let dir = std::env::temp_dir().join(format!("macremote-store-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(dir.join("state.bin")).unwrap();
        std::fs::write(dir.join("state.bin").join("keep"), b"x").unwrap();
        assert!(Store::open_in(dir.clone(), true).is_err());
        assert!(dir.join("state.bin").join("keep").exists());
        let names: Vec<String> = std::fs::read_dir(&dir).unwrap().filter_map(|e| e.ok()).map(|e| e.file_name().to_string_lossy().into_owned()).collect();
        assert_eq!(names, vec!["state.bin".to_string()], "no new or moved-aside files");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_missing_file_starts_fresh() {
        let dir = std::env::temp_dir().join(format!("macremote-store-{}", uuid::Uuid::new_v4()));
        let store = Store::open_in(dir.clone(), true).unwrap();
        assert!(!store.state.identity.is_empty());
        assert!(dir.join("state.bin").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }
}

#[cfg(test)]
mod unreadable_tests {
    use super::*;

    #[test]
    fn unreadable_state_is_kept_aside() {
        let dir = std::env::temp_dir().join(format!("macremote-store-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("state.bin"), b"not a state file").unwrap();
        let store = Store::open_in(dir.clone(), true).unwrap();
        assert!(!store.state.identity.is_empty(), "a fresh identity");
        let kept: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().starts_with("state-unreadable-"))
            .collect();
        assert_eq!(kept.len(), 1);
        assert_eq!(std::fs::read(kept[0].path()).unwrap(), b"not a state file");

        // A readable file stays where it is and keeps its identity.
        let identity = store.state.identity.clone();
        drop(store);
        let again = Store::open_in(dir.clone(), true).unwrap();
        assert_eq!(again.state.identity, identity);
        let _ = std::fs::remove_dir_all(&dir);
    }
}

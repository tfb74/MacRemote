//! The host's own file `host.bin` next to `state.bin`, DPAPI-protected for the current Windows
//! user (as D28 for the client). Own key pair and device ID: the PC as host is a different peer
//! from the PC as client. Unreadable files are kept aside, never overwritten.

use super::core::HostConfig;
use crate::proto::crypto::Identity;
use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct HostFile {
    pub identity: String,
    pub device_id: String,
    pub config: HostConfig,
}

impl HostFile {
    pub fn identity_bytes(&self) -> Option<[u8; 32]> {
        STANDARD.decode(&self.identity).ok()?.try_into().ok()
    }
}

pub struct Storage {
    path: PathBuf,
}

impl Storage {
    pub fn new(dir: PathBuf) -> Self {
        let _ = std::fs::create_dir_all(&dir);
        Storage { path: dir.join("host.bin") }
    }

    pub fn load(&self) -> HostFile {
        let existing = std::fs::read(&self.path).ok();
        let parsed = existing
            .as_ref()
            .and_then(|data| unprotect(data))
            .and_then(|json| serde_json::from_slice::<HostFile>(&json).ok())
            .filter(|file| file.identity_bytes().is_some());
        let mut file = match (parsed, existing) {
            (Some(file), _) => file,
            (None, Some(_)) => {
                let aside = self.path.with_file_name(format!("host-unreadable-{}.bin", super::server::now() as u64));
                let _ = std::fs::rename(&self.path, aside);
                HostFile::default()
            }
            (None, None) => HostFile::default(),
        };
        if file.identity_bytes().is_none() {
            file.identity = STANDARD.encode(Identity::generate().to_bytes());
        }
        if file.device_id.is_empty() {
            file.device_id = uuid::Uuid::new_v4().to_string().to_uppercase();
        }
        file.config.ensure_id();
        self.save(&file);
        file
    }

    pub fn save(&self, file: &HostFile) {
        let Ok(json) = serde_json::to_vec(file) else { return };
        let Some(sealed) = protect(&json) else {
            log::error!("host.bin could not be protected; not saved");
            return;
        };
        let temp = self.path.with_extension("tmp");
        if std::fs::write(&temp, sealed).is_ok() {
            let _ = std::fs::rename(&temp, &self.path);
        }
    }
}

#[cfg(windows)]
mod dpapi {
    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{LocalFree, HLOCAL};
    use windows::Win32::Security::Cryptography::{
        CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    };

    const ENTROPY: &[u8] = b"MacRemote host v1";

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
            CryptProtectData(&blob(data), PCWSTR::null(), Some(&entropy), None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out).ok()?;
            Some(take(out))
        }
    }

    pub fn unprotect(data: &[u8]) -> Option<Vec<u8>> {
        let entropy = blob(ENTROPY);
        let mut out = CRYPT_INTEGER_BLOB::default();
        unsafe {
            CryptUnprotectData(&blob(data), None, Some(&entropy), None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out).ok()?;
            Some(take(out))
        }
    }
}

#[cfg(windows)]
use dpapi::{protect, unprotect};

/// Development on the Mac only (the host runs on Windows): plain file, owner-readable.
#[cfg(not(windows))]
fn protect(data: &[u8]) -> Option<Vec<u8>> {
    Some(data.to_vec())
}

#[cfg(not(windows))]
fn unprotect(data: &[u8]) -> Option<Vec<u8>> {
    Some(data.to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn creates_identity_and_id_once() {
        let dir = std::env::temp_dir().join(format!("macremote-host-{}", uuid::Uuid::new_v4()));
        let storage = Storage::new(dir.clone());
        let first = storage.load();
        assert!(first.identity_bytes().is_some());
        assert_eq!(first.config.host_id.len(), 8);
        let second = storage.load();
        assert_eq!(first.identity, second.identity);
        assert_eq!(first.config.host_id, second.config.host_id);
        let _ = std::fs::remove_dir_all(dir);
    }
}

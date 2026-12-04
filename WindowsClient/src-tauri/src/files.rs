//! Files from the Mac (channel `files`, docs/PROTOCOL.md §5): the UI hands over the chunks, this
//! writes them to disk with the limits of D27 and checks the SHA-256 before the file is kept.

use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs::File;
use std::io::Write;
use std::path::{Path, PathBuf};

pub const MAX_FILE: u64 = 20 * 1024 * 1024 * 1024;
pub const MAX_CLIPBOARD: u64 = 50 * 1024 * 1024;
const MAX_INCOMING: usize = 4;
const RESERVED_SPACE: u64 = 1024 * 1024 * 1024;

struct Incoming {
    name: String,
    size: u64,
    received: u64,
    clipboard: bool,
    part: PathBuf,
    file: File,
    hasher: Sha256,
}

pub enum Finished {
    Saved(PathBuf),
    Clipboard(Vec<u8>),
}

#[derive(Default)]
pub struct Receiver {
    incoming: HashMap<String, Incoming>,
    /// Files this app saved; only these may be shown in Explorer.
    saved: Vec<PathBuf>,
}

pub fn downloads_dir() -> PathBuf {
    dirs::download_dir().unwrap_or_else(|| dirs::home_dir().unwrap_or_else(std::env::temp_dir))
}

/// No path parts, reserved device names or characters Windows refuses.
pub fn safe_file_name(name: &str) -> String {
    let base = name.rsplit(['/', '\\']).next().unwrap_or("");
    let mut clean: String = base
        .chars()
        .map(|c| if c.is_control() || "<>:\"/\\|?*".contains(c) { '_' } else { c })
        .collect();
    clean = clean.trim().trim_end_matches(['.', ' ']).to_string();
    let stem = clean.split('.').next().unwrap_or("").to_uppercase();
    let reserved = ["CON", "PRN", "AUX", "NUL"].contains(&stem.as_str())
        || ((stem.starts_with("COM") || stem.starts_with("LPT")) && stem.len() == 4 && stem.as_bytes()[3].is_ascii_digit());
    if clean.is_empty() || clean == "." || clean == ".." || reserved {
        clean = format!("file_{clean}");
    }
    clean.chars().take(200).collect()
}

fn unique_path(dir: &Path, name: &str) -> PathBuf {
    let candidate = dir.join(name);
    if !candidate.exists() {
        return candidate;
    }
    let (stem, ext) = match name.rfind('.') {
        Some(i) if i > 0 => (&name[..i], &name[i..]),
        _ => (name, ""),
    };
    (2..10_000)
        .map(|n| dir.join(format!("{stem} ({n}){ext}")))
        .find(|p| !p.exists())
        .unwrap_or_else(|| dir.join(format!("{stem}-{}{ext}", uuid::Uuid::new_v4())))
}

impl Receiver {
    pub fn begin(&mut self, id: &str, name: &str, size: u64, clipboard: bool) -> Result<(), String> {
        if self.incoming.contains_key(id) {
            return Err("duplicate".into());
        }
        if self.incoming.len() >= MAX_INCOMING {
            return Err("tooMany".into());
        }
        if size > if clipboard { MAX_CLIPBOARD } else { MAX_FILE } {
            return Err("tooLarge".into());
        }
        let dir = if clipboard { std::env::temp_dir() } else { downloads_dir() };
        let free = fs2::available_space(&dir).unwrap_or(u64::MAX);
        if free < size.saturating_add(RESERVED_SPACE) {
            return Err("diskFull".into());
        }
        let part = dir.join(format!(".macremote-{}.part", uuid::Uuid::new_v4()));
        let file = File::create(&part).map_err(|e| e.to_string())?;
        self.incoming.insert(
            id.to_string(),
            Incoming { name: safe_file_name(name), size, received: 0, clipboard, part, file, hasher: Sha256::new() },
        );
        Ok(())
    }

    pub fn chunk(&mut self, id: &str, data: &[u8]) -> Result<u64, String> {
        let transfer = self.incoming.get_mut(id).ok_or("unknown")?;
        // Never more than announced.
        if transfer.received + data.len() as u64 > transfer.size {
            self.abort(id);
            return Err("tooLarge".into());
        }
        transfer.file.write_all(data).map_err(|e| e.to_string())?;
        transfer.hasher.update(data);
        transfer.received += data.len() as u64;
        Ok(transfer.received)
    }

    pub fn finish(&mut self, id: &str, sha256: &str) -> Result<Finished, String> {
        let transfer = self.incoming.remove(id).ok_or("unknown")?;
        let Incoming { name, size, received, clipboard, part, file, hasher } = transfer;
        drop(file);
        if received != size || hex::encode(hasher.finalize()) != sha256.to_lowercase() {
            let _ = std::fs::remove_file(&part);
            return Err("checksum".into());
        }
        if clipboard {
            let data = std::fs::read(&part).map_err(|e| e.to_string());
            let _ = std::fs::remove_file(&part);
            return data.map(Finished::Clipboard);
        }
        let target = unique_path(&downloads_dir(), &name);
        std::fs::rename(&part, &target).map_err(|e| e.to_string())?;
        self.saved.push(target.clone());
        Ok(Finished::Saved(target))
    }

    pub fn abort(&mut self, id: &str) {
        if let Some(transfer) = self.incoming.remove(id) {
            drop(transfer.file);
            let _ = std::fs::remove_file(transfer.part);
        }
    }

    pub fn abort_all(&mut self) {
        let ids: Vec<String> = self.incoming.keys().cloned().collect();
        for id in ids {
            self.abort(&id);
        }
    }

    pub fn was_saved(&self, path: &Path) -> bool {
        self.saved.iter().any(|p| p == path)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_safe() {
        assert_eq!(safe_file_name("../../evil.exe"), "evil.exe");
        assert_eq!(safe_file_name("C:\\Windows\\a.txt"), "a.txt");
        assert_eq!(safe_file_name("CON.txt"), "file_CON.txt");
        assert_eq!(safe_file_name("a<b>.pdf"), "a_b_.pdf");
        assert_eq!(safe_file_name("..."), "file_");
        assert_eq!(safe_file_name("Bericht.pdf"), "Bericht.pdf");
    }

    #[test]
    fn checks_size_and_hash() {
        let mut receiver = Receiver::default();
        receiver.begin("1", "x.bin", 3, true).unwrap();
        receiver.chunk("1", b"abc").unwrap();
        assert!(matches!(receiver.finish("1", &crate::proto::crypto::sha256_hex(b"abc")), Ok(Finished::Clipboard(d)) if d == b"abc"));

        receiver.begin("2", "x.bin", 2, true).unwrap();
        assert!(receiver.chunk("2", b"abc").is_err(), "more than announced");

        receiver.begin("3", "x.bin", 3, true).unwrap();
        receiver.chunk("3", b"abc").unwrap();
        assert!(receiver.finish("3", "00").is_err());
        assert!(receiver.begin("4", "x", MAX_CLIPBOARD + 1, true).is_err());
    }
}

//! The Windows host (M8, D32): lets paired iPads, Macs and Windows PCs control this PC.
//! Stage 1: local network only, primary monitor, no admin rights (no UAC or sign-in screen).
//! Signaling and access decisions in Rust (`core`), picture and WebRTC in the UI
//! (`ui/host-session.js`), input injected here (`inject`).

pub mod auth;
pub mod capture;
pub mod convert;
pub mod core;
pub mod encode;
pub mod inject;
pub mod input;
pub mod keymap;
pub mod media;
pub mod plugin;
pub mod rtc;
pub mod server;
pub mod storage;
pub mod totp;

/// Spawns on the current Tokio runtime, or on Tauri's when called from a plain thread
/// (synchronous plugin commands run on the main thread).
pub(crate) fn spawn<F>(future: F) -> tokio::task::JoinHandle<()>
where
    F: std::future::Future<Output = ()> + Send + 'static,
{
    match tokio::runtime::Handle::try_current() {
        Ok(handle) => handle.spawn(future),
        Err(_) => tauri::async_runtime::handle().inner().spawn(future),
    }
}

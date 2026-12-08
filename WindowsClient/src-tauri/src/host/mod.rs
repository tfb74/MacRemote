//! The Windows host (M8, D32): lets paired iPads, Macs and Windows PCs control this PC.
//! Stage 1: local network only, primary monitor, no admin rights (no UAC or sign-in screen).
//! Signaling and access decisions in Rust (`core`), picture and WebRTC in the UI
//! (`ui/host-session.js`), input injected here (`inject`).

pub mod auth;
pub mod core;
pub mod inject;
pub mod input;
pub mod keymap;
pub mod plugin;
pub mod server;
pub mod storage;
pub mod totp;

//! The host as a Tauri plugin (`plugin:host|…`), so the app only registers it once (D32).
//! Commands are allowed for the main window only (capabilities/default.json, build.rs).

use super::core::{Core, HostConfig};
use super::inject::Injector;
use super::server::{now, Server};
use super::storage::{HostFile, Storage};
use super::totp::{Purpose, Totp};
use crate::controller::Events;
use crate::proto::messages::SignalMessage;
use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use serde_json::{json, Value};
use std::sync::{Arc, Mutex};
use tauri::plugin::{Builder, TauriPlugin};
use tauri::{AppHandle, Emitter, Manager, State, Wry};

type Result<T> = std::result::Result<T, String>;

struct HostEvents(AppHandle);

impl Events for HostEvents {
    fn emit(&self, event: &str, payload: Value) {
        let _ = self.0.emit(event, payload);
    }
}

pub struct Host {
    server: Arc<Server>,
    storage: Arc<Storage>,
    file: Arc<Mutex<HostFile>>,
    injector: Mutex<Injector>,
    /// A new authenticator secret, used only after a code from it was entered.
    pending_secret: Mutex<Option<Vec<u8>>>,
}

impl Host {
    fn identity(&self) -> [u8; 32] {
        self.file.lock().unwrap().identity_bytes().expect("checked on load")
    }

    fn save_config(&self) {
        let config = self.server.core.lock().unwrap().config.clone();
        let mut file = self.file.lock().unwrap();
        file.config = config;
        self.storage.save(&file);
    }
}

pub fn init() -> TauriPlugin<Wry> {
    Builder::new("host")
        .invoke_handler(tauri::generate_handler![
            status,
            set_enabled,
            setup_authenticator,
            confirm_authenticator,
            set_requires_code,
            confirm_pairing,
            unlock_pairing,
            remove_device,
            signal,
            end_session,
            input,
        ])
        .setup(|app, _api| {
            let (dir, _) = crate::store::Store::data_dir();
            let storage = Arc::new(Storage::new(dir));
            let file = storage.load();
            let identity = file.identity_bytes().expect("load creates one");
            let public_key = crate::proto::crypto::Identity::from_bytes(identity).public_key();
            let name = {
                let raw = whoami::devicename();
                crate::text::display_name(if raw.trim().is_empty() { "Windows PC" } else { &raw })
            };
            let core = Core::new(file.config.clone(), public_key, file.device_id.clone(), name);
            let file = Arc::new(Mutex::new(file));
            let save_storage = Arc::clone(&storage);
            let save_file = Arc::clone(&file);
            let server = Server::new(
                core,
                Arc::new(HostEvents(app.clone())),
                Box::new(move |config: &HostConfig| {
                    let mut file = save_file.lock().unwrap();
                    file.config = config.clone();
                    save_storage.save(&file);
                }),
            );
            let enabled = server.core.lock().unwrap().config.enabled;
            app.manage(Host { server: Arc::clone(&server), storage, file, injector: Mutex::new(Injector::default()), pending_secret: Mutex::new(None) });
            if enabled {
                let app = app.clone();
                tauri::async_runtime::spawn(async move {
                    let host = app.state::<Host>();
                    if let Err(e) = host.server.start(host.identity()).await {
                        log::error!("host could not start: {e}");
                    }
                    exclude_from_capture(&app, true);
                });
            }
            Ok(())
        })
        .build()
}

/// MacRemote's own window is left out of the picture while hosting (as on the Mac, D27), so a
/// remote user can neither read nor operate pairing and settings.
fn exclude_from_capture(app: &AppHandle, exclude: bool) {
    #[cfg(windows)]
    if let Some(window) = app.get_webview_window("main") {
        use windows::Win32::UI::WindowsAndMessaging::{SetWindowDisplayAffinity, WDA_EXCLUDEFROMCAPTURE, WDA_NONE};
        if let Ok(hwnd) = window.hwnd() {
            let affinity = if exclude { WDA_EXCLUDEFROMCAPTURE } else { WDA_NONE };
            unsafe {
                let _ = SetWindowDisplayAffinity(windows::Win32::Foundation::HWND(hwnd.0 as _), affinity);
            }
        }
    }
    #[cfg(not(windows))]
    let _ = (app, exclude);
}

#[tauri::command]
fn status(host: State<'_, Host>) -> Value {
    let core = host.server.core.lock().unwrap();
    let devices: Vec<Value> = core
        .config
        .devices
        .iter()
        .map(|d| json!({ "id": d.id, "name": d.name, "pairedAt": d.paired_at }))
        .collect();
    json!({
        "enabled": core.config.enabled,
        "listening": host.server.port().is_some(),
        "hostId": core.config.host_id,
        "name": core.name,
        "authenticatorSet": core.config.totp().is_some(),
        "requiresCode": core.config.requires_code_each_session,
        "devices": devices,
        "session": core.session.as_ref().map(|s| json!({ "name": s.name })),
        "pairingLockedSeconds": core.config.guard.lockout_remaining(Purpose::Pairing, now()).ceil(),
    })
}

#[tauri::command]
async fn set_enabled(enabled: bool, app: AppHandle, host: State<'_, Host>) -> Result<Value> {
    host.server.core.lock().unwrap().config.enabled = enabled;
    host.save_config();
    if enabled {
        host.server.start(host.identity()).await?;
    } else {
        host.server.stop();
        host.injector.lock().unwrap().release_all();
    }
    exclude_from_capture(&app, enabled);
    Ok(status(host))
}

/// A new secret as QR code and text; it only replaces the old one after `confirm_authenticator`.
#[tauri::command]
fn setup_authenticator(host: State<'_, Host>) -> Result<Value> {
    let secret = Totp::generate_secret();
    let totp = Totp { secret: secret.clone() };
    let name = host.server.core.lock().unwrap().name.clone();
    let uri = totp.provisioning_uri(&name);
    let svg = qrcode::QrCode::new(uri.as_bytes())
        .map_err(|e| e.to_string())?
        .render::<qrcode::render::svg::Color>()
        .min_dimensions(200, 200)
        .build();
    *host.pending_secret.lock().unwrap() = Some(secret.clone());
    Ok(json!({ "secret": super::totp::base32_encode(&secret), "uri": uri, "qrSvg": svg }))
}

#[tauri::command]
fn confirm_authenticator(code: String, host: State<'_, Host>) -> Result<()> {
    let pending = host.pending_secret.lock().unwrap().clone().ok_or("no secret")?;
    let digits: String = code.chars().filter(char::is_ascii_digit).collect();
    if (Totp { secret: pending.clone() }).matching_step(&digits, now()).is_none() {
        return Err("wrongCode".into());
    }
    {
        let mut core = host.server.core.lock().unwrap();
        core.config.totp_secret = STANDARD.encode(&pending);
        core.config.guard = Default::default();
    }
    *host.pending_secret.lock().unwrap() = None;
    host.save_config();
    Ok(())
}

#[tauri::command]
fn set_requires_code(requires: bool, host: State<'_, Host>) {
    host.server.core.lock().unwrap().config.requires_code_each_session = requires;
    host.save_config();
}

#[tauri::command]
fn confirm_pairing(connection: u64, matches: bool, host: State<'_, Host>) {
    host.server.run(|core| core.confirm_pairing(connection, matches, now()));
}

#[tauri::command]
fn unlock_pairing(host: State<'_, Host>) {
    host.server.core.lock().unwrap().config.guard.clear_lockout(Purpose::Pairing);
    host.save_config();
}

#[tauri::command]
fn remove_device(id: String, host: State<'_, Host>) {
    host.server.run(|core| core.remove_device(&id));
}

/// Offer and ICE candidates from the UI's peer connection.
#[tauri::command]
fn signal(message: Value, host: State<'_, Host>) -> Result<()> {
    let message: SignalMessage = serde_json::from_value(message).map_err(|e| e.to_string())?;
    host.server.run(|core| core.outgoing(message));
    Ok(())
}

#[tauri::command]
fn end_session(host: State<'_, Host>) {
    host.server.run(|core| core.end_session(true));
    host.injector.lock().unwrap().release_all();
}

/// Input from the session's control channel; only while a session runs.
#[tauri::command]
fn input(message: Value, host: State<'_, Host>) {
    if host.server.core.lock().unwrap().session.is_none() {
        return;
    }
    if let Some(input) = super::input::parse(&message) {
        host.injector.lock().unwrap().apply(input);
    }
}

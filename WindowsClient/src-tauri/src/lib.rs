//! MacRemote for Windows (M6, D28): Rust for discovery, signaling, keys, files and clipboard;
//! the UI (`ui/`) runs WebRTC, video and input in WebView2.

pub mod channel;
pub mod clipboard;
pub mod controller;
pub mod files;
pub mod host;
pub mod lan;
pub mod legal;
pub mod proto;
pub mod relay;
pub mod signin;
pub mod store;
pub mod syskeys;
pub mod text;
pub mod wake;

use controller::{Controller, Events};
use relay::{Relay, RelayConfig};
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use store::{Settings, Store};
use tauri::{AppHandle, Emitter, Manager, State, WebviewUrl, WebviewWindowBuilder};

struct TauriEvents(AppHandle);

impl Events for TauriEvents {
    fn emit(&self, event: &str, payload: Value) {
        let _ = self.0.emit(event, payload);
    }
}

struct AppState {
    store: Arc<Mutex<Store>>,
    discovery: lan::Discovery,
    controller: Arc<tokio::sync::Mutex<Controller>>,
    relay: Arc<Relay>,
    clipboard: Mutex<clipboard::Sync>,
    files: Mutex<files::Receiver>,
    device_name: String,
}

type Result<T> = std::result::Result<T, String>;

fn device_name() -> String {
    let name = whoami::devicename();
    text::display_name(if name.trim().is_empty() { "Windows PC" } else { &name })
}

// MARK: App and settings

#[tauri::command]
fn app_info(app: AppHandle, state: State<AppState>) -> Value {
    let store = state.store.lock().unwrap();
    json!({
        "version": app.package_info().version.to_string(),
        "deviceName": state.device_name,
        "deviceId": store.state.device_id,
        "portable": store.portable,
        "consentAccepted": store.state.consent_version >= legal::CONSENT_VERSION,
        "settings": store.state.settings,
        "platform": std::env::consts::OS,
    })
}

#[tauri::command]
fn accept_terms(state: State<AppState>) {
    let mut store = state.store.lock().unwrap();
    store.state.consent_version = legal::CONSENT_VERSION;
    store.save();
}

#[tauri::command]
fn legal_text(document: String, language: String) -> &'static str {
    legal::text(&document, &language)
}

#[tauri::command]
fn save_settings(settings: Settings, state: State<AppState>) {
    let mut store = state.store.lock().unwrap();
    store.state.settings = settings;
    store.save();
}

// MARK: Macs

#[tauri::command]
fn macs(state: State<AppState>) -> Value {
    let store = state.store.lock().unwrap();
    let hosts = state.relay.hosts();
    let discovered = state.discovery.list();
    let paired: Vec<Value> = store
        .state
        .macs
        .iter()
        .map(|mac| {
            let host = hosts.get(&mac.id);
            json!({
                "id": mac.id,
                "name": mac.name,
                "macId": mac.mac_id,
                "lan": discovered.iter().any(|d| d.id.as_deref() == Some(mac.id.as_str())),
                "online": host.is_some_and(|h| h.is_online()),
                "lastSeen": host.map(|h| h.last_seen),
                "canWake": store.state.wake.contains_key(&mac.id),
            })
        })
        .collect();
    let unpaired: Vec<&lan::Discovered> = discovered
        .iter()
        .filter(|d| !store.state.macs.iter().any(|m| Some(m.id.as_str()) == d.id.as_deref()))
        .collect();
    json!({ "paired": paired, "discovered": unpaired, "relay": state.relay.status() })
}

#[tauri::command]
fn remove_mac(id: String, state: State<AppState>, app: AppHandle) {
    state.store.lock().unwrap().remove_mac(&id);
    let _ = app.emit("macs-changed", json!({}));
}

// MARK: Pairing and sessions

#[tauri::command]
async fn pair_lan(service: String, code: String, state: State<'_, AppState>) -> Result<()> {
    let mac = state.discovery.by_service(&service).ok_or("unreachable")?;
    state.controller.lock().await.pair_lan(mac, code.chars().filter(char::is_ascii_digit).collect());
    Ok(())
}

#[tauri::command]
async fn pair_relay(mac_id: String, code: String, state: State<'_, AppState>) -> Result<()> {
    let mac_id = proto::crypto::normalize_mac_id(&mac_id).ok_or("invalidMacId")?;
    if !state.relay.is_ready() {
        return Err("relayNotReady".into());
    }
    let host = state.relay.fetch_host(&mac_id).await?.ok_or("unknownMac")?;
    let id = state.controller.lock().await.begin_relay_pairing(&host).map_err(str::to_string)?;
    let code: String = code.chars().filter(char::is_ascii_digit).collect();
    if let Err(error) = state.relay.send_pair_request(id, &host, &code, &state.device_name).await {
        state.controller.lock().await.relay_pairing_failed(id, &error);
    }
    Ok(())
}

#[tauri::command]
async fn confirm_comparison(matches: bool, state: State<'_, AppState>) -> Result<()> {
    state.controller.lock().await.confirm_comparison(matches);
    Ok(())
}

#[tauri::command]
async fn connect(mac_id: String, code: Option<String>, state: State<'_, AppState>) -> Result<()> {
    let lan = state.discovery.by_mac_id(&mac_id);
    // Debug builds only: test the relay route with the Mac in the same network.
    #[cfg(debug_assertions)]
    let lan = lan.filter(|_| std::env::var_os("MACREMOTE_FORCE_RELAY").is_none());
    state.controller.lock().await.connect(&mac_id, code, lan);
    Ok(())
}

#[tauri::command]
async fn send_signal(message: Value, state: State<'_, AppState>) -> Result<()> {
    state.controller.lock().await.send_from_ui(message)
}

#[tauri::command]
async fn disconnect(state: State<'_, AppState>) -> Result<()> {
    state.controller.lock().await.disconnect();
    state.files.lock().unwrap().abort_all();
    syskeys::set(false, 0);
    Ok(())
}

// MARK: iCloud

#[tauri::command]
async fn relay_sign_in(app: AppHandle, state: State<'_, AppState>) -> Result<()> {
    let Some(url) = state.relay.sign_in_url().await? else { return Ok(()) };
    let url: tauri::Url = url.parse().map_err(|_| "bad sign-in URL")?;
    if let Some(existing) = app.get_webview_window("apple-signin") {
        let _ = existing.close();
    }
    let relay = state.relay.clone();
    let handle = app.clone();
    if signin::decide(&url) != signin::Navigation::Allow {
        return Err("sign-in URL is not an Apple page".into());
    }
    // Only Apple's pages load here. Apple sends the browser to the token's callback URL with
    // `ckWebAuthToken`; we take the token from that navigation and never load the callback.
    WebviewWindowBuilder::new(&app, "apple-signin", WebviewUrl::External(url))
        .title("Apple ID")
        .inner_size(520.0, 720.0)
        .on_navigation(move |url| match signin::decide(url) {
            signin::Navigation::Allow => true,
            signin::Navigation::Block => {
                log::warn!("sign-in window: blocked navigation to {}", url.host_str().unwrap_or("?"));
                false
            }
            signin::Navigation::Token(token) => {
                relay.finish_sign_in(token);
                let handle = handle.clone();
                let _ = handle.clone().run_on_main_thread(move || {
                    if let Some(window) = handle.get_webview_window("apple-signin") {
                        let _ = window.close();
                    }
                });
                false
            }
        })
        .build()
        .map_err(|e| e.to_string())?;
    Ok(())
}

#[tauri::command]
fn relay_sign_out(state: State<AppState>) {
    state.relay.sign_out();
}

// MARK: Clipboard

#[tauri::command]
fn clipboard_poll(state: State<AppState>) -> clipboard::Change {
    state.clipboard.lock().unwrap().poll()
}

#[tauri::command]
fn clipboard_image(state: State<AppState>) -> Result<tauri::ipc::Response> {
    let png = state.clipboard.lock().unwrap().image_png().ok_or("no image")?;
    if png.len() as u64 > files::MAX_CLIPBOARD {
        return Err("tooLarge".into());
    }
    Ok(tauri::ipc::Response::new(png))
}

#[tauri::command]
fn clipboard_set_text(text: String, state: State<AppState>) {
    state.clipboard.lock().unwrap().set_text(&text);
}

// MARK: Files from the Mac

#[tauri::command]
fn file_begin(id: String, name: String, size: u64, purpose: Option<String>, state: State<AppState>) -> Result<()> {
    state.files.lock().unwrap().begin(&id, &name, size, purpose.as_deref() == Some("clipboard"))
}

#[tauri::command]
fn file_chunk(request: tauri::ipc::Request<'_>, state: State<AppState>) -> Result<u64> {
    let id = request.headers().get("x-id").and_then(|v| v.to_str().ok()).ok_or("no id")?.to_string();
    let tauri::ipc::InvokeBody::Raw(data) = request.body() else { return Err("expected bytes".into()) };
    state.files.lock().unwrap().chunk(&id, data)
}

#[tauri::command]
fn file_finish(id: String, sha256: String, state: State<AppState>) -> Result<Value> {
    let finished = state.files.lock().unwrap().finish(&id, &sha256)?;
    match finished {
        files::Finished::Saved(path) => Ok(json!({ "path": path })),
        files::Finished::Clipboard(png) => {
            state.clipboard.lock().unwrap().set_png(&png)?;
            Ok(json!({ "clipboard": true }))
        }
    }
}

#[tauri::command]
fn file_abort(id: String, state: State<AppState>) {
    state.files.lock().unwrap().abort(&id);
}

/// `/select,"<path>"` for Explorer; nothing in the path can end the quotes.
pub fn explorer_select_arg(path: &std::path::Path) -> String {
    format!("/select,\"{}\"", path.display().to_string().replace('"', ""))
}

#[tauri::command]
fn reveal_file(path: String, state: State<AppState>) -> Result<()> {
    let path = PathBuf::from(path);
    if !state.files.lock().unwrap().was_saved(&path) {
        return Err("unknown file".into());
    }
    // Quoted as one raw argument: Explorer splits its arguments at commas, and a name from the
    // Mac may contain them. Windows file names can't contain `"`.
    #[cfg(windows)]
    let result = {
        use std::os::windows::process::CommandExt;
        std::process::Command::new("explorer").raw_arg(explorer_select_arg(&path)).spawn()
    };
    #[cfg(target_os = "macos")]
    let result = std::process::Command::new("open").arg("-R").arg(&path).spawn();
    #[cfg(not(any(windows, target_os = "macos")))]
    let result = std::process::Command::new("xdg-open").arg(path.parent().unwrap_or(&path)).spawn();
    result.map(|_| ()).map_err(|e| e.to_string())
}

// MARK: Wake-on-LAN, system keys

#[tauri::command]
fn store_wake_info(mac_id: String, info: Value, state: State<AppState>) {
    let mut store = state.store.lock().unwrap();
    if store.mac(&mac_id).is_some() {
        store.state.wake.insert(mac_id, info);
        store.save();
    }
}

#[tauri::command]
fn wake_mac(mac_id: String, state: State<AppState>) -> Result<usize> {
    let info = state.store.lock().unwrap().state.wake.get(&mac_id).cloned().ok_or("noWakeInfo")?;
    wake::wake(&info)
}

#[tauri::command]
fn set_key_capture(enabled: bool, app: AppHandle) {
    #[cfg(windows)]
    {
        let hwnd = app.get_webview_window("main").and_then(|w| w.hwnd().ok()).map(|h| h.0 as isize).unwrap_or(0);
        syskeys::set(enabled, hwnd);
    }
    #[cfg(not(windows))]
    {
        let _ = (enabled, app);
    }
}

pub fn run() {
    tauri::Builder::default()
        .plugin(host::plugin::init())
        .setup(|app| {
            let handle = app.handle().clone();
            let events: Arc<dyn Events> = Arc::new(TauriEvents(handle.clone()));
            // A state file that exists but can't be read stops the start instead of being replaced.
            let store = Arc::new(Mutex::new(Store::open().map_err(|e| format!("MacRemote could not read its saved state: {e}"))?));
            let (channel_tx, mut channel_rx) = tokio::sync::mpsc::unbounded_channel();
            let name = device_name();
            let controller = Arc::new(tokio::sync::Mutex::new(Controller::new(events.clone(), store.clone(), channel_tx.clone(), name.clone())));
            let config = RelayConfig::load(&store.lock().unwrap().dir);
            let relay = Relay::new(config, store.clone(), channel_tx, events.clone());

            let ctl = controller.clone();
            let relay_for_ctl = relay.clone();
            tauri::async_runtime::spawn(async move {
                ctl.lock().await.set_relay(relay_for_ctl);
                while let Some((id, event)) = channel_rx.recv().await {
                    ctl.lock().await.handle(id, event);
                }
            });
            tauri::async_runtime::spawn(relay.clone().run());

            let discovery = lan::Discovery::default();
            let changed = handle.clone();
            if let Err(e) = discovery.start(move || {
                let _ = changed.emit("macs-changed", json!({}));
            }) {
                log::error!("Bonjour unavailable: {e}");
            }

            let keys = handle.clone();
            syskeys::install(Box::new(move |code, down| {
                let _ = keys.emit("syskey", json!({ "code": code, "down": down }));
            }));

            app.manage(AppState {
                store,
                discovery,
                controller,
                relay,
                clipboard: Mutex::new(clipboard::Sync::default()),
                files: Mutex::new(files::Receiver::default()),
                device_name: name,
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            app_info,
            accept_terms,
            legal_text,
            save_settings,
            macs,
            remove_mac,
            pair_lan,
            pair_relay,
            confirm_comparison,
            connect,
            send_signal,
            disconnect,
            relay_sign_in,
            relay_sign_out,
            clipboard_poll,
            clipboard_image,
            clipboard_set_text,
            file_begin,
            file_chunk,
            file_finish,
            file_abort,
            reveal_file,
            store_wake_info,
            wake_mac,
            set_key_capture,
        ])
        .run(tauri::generate_context!())
        .expect("error while running MacRemote");
}

#[cfg(test)]
mod reveal_tests {
    use super::explorer_select_arg;
    use std::path::Path;

    #[test]
    fn names_with_commas_stay_one_path() {
        let arg = explorer_select_arg(Path::new(r"C:\Users\a\Downloads\a,b, \x.txt"));
        assert_eq!(arg, r#"/select,"C:\Users\a\Downloads\a,b, \x.txt""#);
        assert_eq!(explorer_select_arg(Path::new(r#"C:\x"y.txt"#)), r#"/select,"C:\xy.txt""#);
    }
}

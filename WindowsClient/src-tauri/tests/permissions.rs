//! App commands need a permission, and only the main window has them (build.rs,
//! capabilities/default.json): Apple's sign-in window must not reach the app.

use tauri::ipc::{CallbackFn, InvokeBody};
use tauri::test::{get_ipc_response, mock_builder, INVOKE_KEY};
use tauri::webview::InvokeRequest;
use tauri::{WebviewUrl, WebviewWindowBuilder};

// Same name as the real command; the permission check looks at the name only.
#[tauri::command]
fn app_info() -> &'static str {
    "ok"
}

fn request() -> InvokeRequest {
    InvokeRequest {
        cmd: "app_info".into(),
        callback: CallbackFn(0),
        error: CallbackFn(1),
        // The app's own origin: Windows (WebView2) serves local pages from http://tauri.localhost.
        url: if cfg!(windows) { "http://tauri.localhost" } else { "tauri://localhost" }.parse().unwrap(),
        body: InvokeBody::default(),
        headers: Default::default(),
        invoke_key: INVOKE_KEY.to_string(),
    }
}

#[test]
fn only_the_main_window_may_call_app_commands() {
    let app = mock_builder()
        .invoke_handler(tauri::generate_handler![app_info])
        .build(tauri::generate_context!())
        .expect("app");
    let main = WebviewWindowBuilder::new(&app, "main", WebviewUrl::default()).build().unwrap();
    let signin = WebviewWindowBuilder::new(&app, "apple-signin", WebviewUrl::default()).build().unwrap();

    let allowed = get_ipc_response(&main, request());
    assert_eq!(allowed.map(|body| body.deserialize::<String>().unwrap()), Ok("ok".to_string()));

    let denied = get_ipc_response(&signin, request());
    assert!(denied.is_err(), "the sign-in window reached an app command");
}

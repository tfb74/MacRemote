// Every app command is listed, so Tauri requires a permission for it. Only the main window
// gets them (capabilities/default.json); Apple's sign-in window can call nothing.
const COMMANDS: &[&str] = &[
    "app_info",
    "accept_terms",
    "legal_text",
    "save_settings",
    "macs",
    "remove_mac",
    "pair_lan",
    "pair_relay",
    "confirm_comparison",
    "connect",
    "send_signal",
    "disconnect",
    "relay_sign_in",
    "relay_sign_out",
    "clipboard_poll",
    "clipboard_image",
    "clipboard_set_text",
    "file_begin",
    "file_chunk",
    "file_finish",
    "file_abort",
    "reveal_file",
    "store_wake_info",
    "wake_mac",
    "set_key_capture",
];

fn main() {
    tauri_build::try_build(
        tauri_build::Attributes::new().app_manifest(tauri_build::AppManifest::new().commands(COMMANDS)),
    )
    .expect("tauri build");
}

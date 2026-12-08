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

/// The Windows host (D32) as an inlined plugin: `plugin:host|…`, granted by `host:default`.
const HOST_COMMANDS: &[&str] = &[
    "status",
    "set_enabled",
    "setup_authenticator",
    "confirm_authenticator",
    "set_requires_code",
    "confirm_pairing",
    "unlock_pairing",
    "remove_device",
    "end_session",
];

fn main() {
    tauri_build::try_build(
        tauri_build::Attributes::new()
            .app_manifest(tauri_build::AppManifest::new().commands(COMMANDS))
            .plugin(
                "host",
                tauri_build::InlinedPlugin::new()
                    .commands(HOST_COMMANDS)
                    .default_permission(tauri_build::DefaultPermissionRule::AllowAllCommands),
            ),
    )
    .expect("tauri build");
}

//! Windows key, Alt+Tab, Alt+Esc and Ctrl+Esc never reach a web page: Windows handles them first.
//! While a session window is in front, a low-level keyboard hook takes them and hands them to the
//! UI, which sends them to the Mac. Ctrl+Alt+Del cannot be taken by any program, by design.

/// Called with the key's `KeyboardEvent.code` name and whether it went down.
pub type Sink = Box<dyn Fn(&'static str, bool) + Send + Sync>;

#[cfg(windows)]
mod imp {
    use super::Sink;
    use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering};
    use std::sync::OnceLock;
    use windows::Win32::Foundation::{HINSTANCE, LPARAM, LRESULT, WPARAM};
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::UI::Input::KeyboardAndMouse::{GetAsyncKeyState, VK_CONTROL, VK_ESCAPE, VK_LWIN, VK_RWIN, VK_TAB};
    use windows::Win32::UI::WindowsAndMessaging::{
        CallNextHookEx, GetForegroundWindow, GetMessageW, SetWindowsHookExW, HHOOK, KBDLLHOOKSTRUCT, LLKHF_ALTDOWN, MSG,
        WH_KEYBOARD_LL, WM_KEYDOWN, WM_SYSKEYDOWN,
    };

    static ENABLED: AtomicBool = AtomicBool::new(false);
    static WINDOW: AtomicIsize = AtomicIsize::new(0);
    static SINK: OnceLock<Sink> = OnceLock::new();

    unsafe extern "system" fn hook(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
        if code >= 0 && ENABLED.load(Ordering::Relaxed) && GetForegroundWindow().0 as isize == WINDOW.load(Ordering::Relaxed) {
            let info = &*(lparam.0 as *const KBDLLHOOKSTRUCT);
            let message = wparam.0 as u32;
            let down = message == WM_KEYDOWN || message == WM_SYSKEYDOWN;
            let alt = (info.flags.0 & LLKHF_ALTDOWN.0) != 0;
            let ctrl = GetAsyncKeyState(VK_CONTROL.0 as i32) < 0;
            let vk = info.vkCode as u16;
            let name = if vk == VK_LWIN.0 {
                Some("MetaLeft")
            } else if vk == VK_RWIN.0 {
                Some("MetaRight")
            } else if vk == VK_TAB.0 && alt {
                Some("Tab")
            } else if vk == VK_ESCAPE.0 && (alt || ctrl) {
                Some("Escape")
            } else {
                None
            };
            if let (Some(name), Some(sink)) = (name, SINK.get()) {
                sink(name, down);
                return LRESULT(1);
            }
        }
        CallNextHookEx(HHOOK::default(), code, wparam, lparam)
    }

    pub fn install(sink: Sink) {
        if SINK.set(sink).is_err() {
            return;
        }
        std::thread::Builder::new()
            .name("syskeys".into())
            .spawn(|| unsafe {
                let module = GetModuleHandleW(None).unwrap_or_default();
                if SetWindowsHookExW(WH_KEYBOARD_LL, Some(hook), HINSTANCE(module.0), 0).is_err() {
                    log::error!("keyboard hook not installed");
                    return;
                }
                // The hook runs on this thread's message loop.
                let mut msg = MSG::default();
                while GetMessageW(&mut msg, None, 0, 0).as_bool() {}
            })
            .ok();
    }

    pub fn set(enabled: bool, window: isize) {
        WINDOW.store(window, Ordering::Relaxed);
        ENABLED.store(enabled, Ordering::Relaxed);
    }
}

#[cfg(windows)]
pub use imp::{install, set};

#[cfg(not(windows))]
pub fn install(_sink: Sink) {}

#[cfg(not(windows))]
pub fn set(_enabled: bool, _window: isize) {}

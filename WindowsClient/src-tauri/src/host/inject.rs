//! `SendInput` for the Windows host (D32). Input aimed at this app's own windows is dropped, as
//! on the Mac (D27): they are hidden from the picture, and a remote user must not click its
//! pairing or settings controls blindly.

use super::input::{absolute, Input, Rect, Scroll};
use super::keymap::{KeyAction, KeyState};

pub struct Injector {
    keys: KeyState,
    scroll: Scroll,
    pointer: (f64, f64),
    buttons: Vec<bool>,
}

impl Default for Injector {
    fn default() -> Self {
        Injector { keys: KeyState::default(), scroll: Scroll::default(), pointer: (0.5, 0.5), buttons: Vec::new() }
    }
}

impl Injector {
    pub fn apply(&mut self, input: Input) {
        match input {
            Input::PointerMove { x, y } => {
                self.pointer = (x, y);
                platform::move_to(self.target());
            }
            Input::Button { right, down } => {
                if platform::points_at_own_window() {
                    return;
                }
                if down {
                    self.buttons.push(right);
                } else if let Some(index) = self.buttons.iter().position(|b| *b == right) {
                    self.buttons.remove(index);
                } else {
                    return;
                }
                platform::button(right, down);
            }
            Input::Click { right, count } => {
                if platform::points_at_own_window() {
                    return;
                }
                // Windows counts double clicks itself by time and place.
                for _ in 0..count {
                    platform::button(right, true);
                    platform::button(right, false);
                }
            }
            Input::Scroll { dx, dy } => {
                if platform::points_at_own_window() {
                    return;
                }
                let (vertical, horizontal) = self.scroll.wheel(dx, dy);
                platform::wheel(vertical, horizontal);
            }
            Input::Key { code, down, modifiers } => {
                if down && platform::own_window_in_front() {
                    return;
                }
                platform::keys(&self.keys.key(code, down, modifiers));
            }
            Input::Text(text) => {
                if !platform::own_window_in_front() {
                    platform::text(&text);
                }
            }
        }
    }

    /// Nothing stays pressed when the session ends.
    pub fn release_all(&mut self) {
        platform::keys(&self.keys.release_all());
        for right in std::mem::take(&mut self.buttons) {
            platform::button(right, false);
        }
    }

    fn target(&self) -> (i32, i32) {
        absolute(self.pointer.0, self.pointer.1, platform::captured_monitor(), platform::virtual_desktop())
    }
}

#[cfg(windows)]
mod platform {
    use super::{KeyAction, Rect};
    use windows::Win32::Foundation::POINT;
    use windows::Win32::System::Threading::GetCurrentProcessId;
    use windows::Win32::UI::Input::KeyboardAndMouse::*;
    use windows::Win32::UI::WindowsAndMessaging::*;

    fn send(inputs: &[INPUT]) {
        if inputs.is_empty() {
            return;
        }
        unsafe {
            SendInput(inputs, std::mem::size_of::<INPUT>() as i32);
        }
    }

    fn mouse(flags: MOUSE_EVENT_FLAGS, dx: i32, dy: i32, data: i32) -> INPUT {
        INPUT {
            r#type: INPUT_MOUSE,
            Anonymous: INPUT_0 {
                mi: MOUSEINPUT { dx, dy, mouseData: data as u32, dwFlags: flags, time: 0, dwExtraInfo: 0 },
            },
        }
    }

    /// Stage 1 captures the primary monitor (D32).
    pub fn captured_monitor() -> Rect {
        unsafe { Rect { left: 0, top: 0, width: GetSystemMetrics(SM_CXSCREEN), height: GetSystemMetrics(SM_CYSCREEN) } }
    }

    pub fn virtual_desktop() -> Rect {
        unsafe {
            Rect {
                left: GetSystemMetrics(SM_XVIRTUALSCREEN),
                top: GetSystemMetrics(SM_YVIRTUALSCREEN),
                width: GetSystemMetrics(SM_CXVIRTUALSCREEN),
                height: GetSystemMetrics(SM_CYVIRTUALSCREEN),
            }
        }
    }

    pub fn move_to((x, y): (i32, i32)) {
        send(&[mouse(MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, x, y, 0)]);
    }

    pub fn button(right: bool, down: bool) {
        let flags = match (right, down) {
            (false, true) => MOUSEEVENTF_LEFTDOWN,
            (false, false) => MOUSEEVENTF_LEFTUP,
            (true, true) => MOUSEEVENTF_RIGHTDOWN,
            (true, false) => MOUSEEVENTF_RIGHTUP,
        };
        send(&[mouse(flags, 0, 0, 0)]);
    }

    pub fn wheel(vertical: i32, horizontal: i32) {
        let mut inputs = Vec::new();
        if vertical != 0 {
            inputs.push(mouse(MOUSEEVENTF_WHEEL, 0, 0, vertical));
        }
        if horizontal != 0 {
            inputs.push(mouse(MOUSEEVENTF_HWHEEL, 0, 0, horizontal));
        }
        send(&inputs);
    }

    pub fn keys(actions: &[KeyAction]) {
        let inputs: Vec<INPUT> = actions
            .iter()
            .map(|action| {
                let mut flags = KEYEVENTF_SCANCODE;
                if action.scan.extended {
                    flags |= KEYEVENTF_EXTENDEDKEY;
                }
                if action.up {
                    flags |= KEYEVENTF_KEYUP;
                }
                INPUT {
                    r#type: INPUT_KEYBOARD,
                    Anonymous: INPUT_0 {
                        ki: KEYBDINPUT { wVk: VIRTUAL_KEY(0), wScan: action.scan.code, dwFlags: flags, time: 0, dwExtraInfo: 0 },
                    },
                }
            })
            .collect();
        send(&inputs);
    }

    /// Characters the client could not send as keys (soft keyboards, dictation, emoji).
    pub fn text(text: &str) {
        let mut inputs = Vec::new();
        for unit in text.encode_utf16() {
            for up in [false, true] {
                let mut flags = KEYEVENTF_UNICODE;
                if up {
                    flags |= KEYEVENTF_KEYUP;
                }
                inputs.push(INPUT {
                    r#type: INPUT_KEYBOARD,
                    Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: VIRTUAL_KEY(0), wScan: unit, dwFlags: flags, time: 0, dwExtraInfo: 0 } },
                });
            }
        }
        send(&inputs);
    }

    fn is_own(window: windows::Win32::Foundation::HWND) -> bool {
        if window.is_invalid() {
            return false;
        }
        let mut process = 0u32;
        unsafe {
            GetWindowThreadProcessId(window, Some(&mut process));
            process == GetCurrentProcessId()
        }
    }

    pub fn points_at_own_window() -> bool {
        let mut point = POINT::default();
        unsafe {
            if GetCursorPos(&mut point).is_err() {
                return false;
            }
            is_own(WindowFromPoint(point))
        }
    }

    pub fn own_window_in_front() -> bool {
        unsafe { is_own(GetForegroundWindow()) }
    }
}

/// Other systems build and test the logic only; nothing is injected.
#[cfg(not(windows))]
mod platform {
    use super::{KeyAction, Rect};

    pub fn captured_monitor() -> Rect {
        Rect { left: 0, top: 0, width: 1920, height: 1080 }
    }
    pub fn virtual_desktop() -> Rect {
        captured_monitor()
    }
    pub fn move_to(_: (i32, i32)) {}
    pub fn button(_: bool, _: bool) {}
    pub fn wheel(_: i32, _: i32) {}
    pub fn keys(_: &[KeyAction]) {}
    pub fn text(_: &str) {}
    pub fn points_at_own_window() -> bool {
        false
    }
    pub fn own_window_in_front() -> bool {
        false
    }
}

/// Size of the monitor that is captured and controlled (primary in stage 1).
pub fn captured_monitor_size() -> (usize, usize) {
    let r = platform::captured_monitor();
    (r.width.max(0) as usize, r.height.max(0) as usize)
}

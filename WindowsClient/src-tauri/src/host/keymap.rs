//! Mac virtual key codes (the wire format, `MacKeyCode`) to PC set-1 scancodes for `SendInput`
//! (D32). Keys are positional: Windows applies its own layout, as the Mac does for its keys.
//! The host applies modifiers 1:1: command = Win, control = Ctrl, option = Alt.

/// A scancode and whether it needs the E0 prefix (`KEYEVENTF_EXTENDEDKEY`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Scan {
    pub code: u16,
    pub extended: bool,
}

const fn s(code: u16) -> Option<Scan> {
    Some(Scan { code, extended: false })
}

const fn e(code: u16) -> Option<Scan> {
    Some(Scan { code, extended: true })
}

pub fn scancode(mac: u16) -> Option<Scan> {
    match mac {
        // Letters
        0 => s(0x1E), 11 => s(0x30), 8 => s(0x2E), 2 => s(0x20), 14 => s(0x12), 3 => s(0x21),
        5 => s(0x22), 4 => s(0x23), 34 => s(0x17), 38 => s(0x24), 40 => s(0x25), 37 => s(0x26),
        46 => s(0x32), 45 => s(0x31), 31 => s(0x18), 35 => s(0x19), 12 => s(0x10), 15 => s(0x13),
        1 => s(0x1F), 17 => s(0x14), 32 => s(0x16), 9 => s(0x2F), 13 => s(0x11), 7 => s(0x2D),
        16 => s(0x15), 6 => s(0x2C),
        // Digits 1…9, 0
        18 => s(0x02), 19 => s(0x03), 20 => s(0x04), 21 => s(0x05), 23 => s(0x06),
        22 => s(0x07), 26 => s(0x08), 28 => s(0x09), 25 => s(0x0A), 29 => s(0x0B),
        // Whitespace and editing
        36 => s(0x1C), 53 => s(0x01), 51 => s(0x0E), 48 => s(0x0F), 49 => s(0x39),
        // Punctuation (US positions)
        27 => s(0x0C), 24 => s(0x0D), 33 => s(0x1A), 30 => s(0x1B), 42 => s(0x2B), 41 => s(0x27),
        39 => s(0x28), 50 => s(0x29), 43 => s(0x33), 47 => s(0x34), 44 => s(0x35),
        // ISO key left of Z (<> on German keyboards)
        10 => s(0x56),
        57 => s(0x3A),
        // F1…F20
        122 => s(0x3B), 120 => s(0x3C), 99 => s(0x3D), 118 => s(0x3E), 96 => s(0x3F), 97 => s(0x40),
        98 => s(0x41), 100 => s(0x42), 101 => s(0x43), 109 => s(0x44), 103 => s(0x57), 111 => s(0x58),
        105 => s(0x64), 107 => s(0x65), 113 => s(0x66), 106 => s(0x67), 64 => s(0x68), 79 => s(0x69),
        80 => s(0x6A), 90 => s(0x6B),
        // Navigation
        114 => e(0x52), // Help = Insert
        115 => e(0x47), 116 => e(0x49), 117 => e(0x53), 119 => e(0x4F), 121 => e(0x51),
        123 => e(0x4B), 124 => e(0x4D), 125 => e(0x50), 126 => e(0x48),
        // Modifiers: control = Ctrl, option = Alt (right: AltGr), command = Win
        59 => s(0x1D), 62 => e(0x1D), 56 => s(0x2A), 60 => s(0x36), 58 => s(0x38), 61 => e(0x38),
        55 => e(0x5B), 54 => e(0x5C),
        // Keypad
        82 => s(0x52), 83 => s(0x4F), 84 => s(0x50), 85 => s(0x51), 86 => s(0x4B), 87 => s(0x4C),
        88 => s(0x4D), 89 => s(0x47), 91 => s(0x48), 92 => s(0x49), 65 => s(0x53), 67 => s(0x37),
        69 => s(0x4E), 78 => s(0x4A), 75 => e(0x35), 76 => e(0x1C), 81 => s(0x59), 71 => s(0x45),
        // JIS
        93 => s(0x7D), 94 => s(0x73),
        _ => None,
    }
}

/// Modifier bits of the wire format (`KeyModifiers`).
pub const SHIFT: u8 = 1;
pub const CONTROL: u8 = 2;
pub const OPTION: u8 = 4;
pub const COMMAND: u8 = 8;

/// The modifier a key is, as a bit; 0 for other keys.
pub fn modifier_bit(mac: u16) -> u8 {
    match mac {
        56 | 60 => SHIFT,
        59 | 62 => CONTROL,
        58 | 61 => OPTION,
        55 | 54 => COMMAND,
        _ => 0,
    }
}

/// The key pressed for a modifier bit that only came as a flag.
fn modifier_key(bit: u8) -> u16 {
    match bit {
        SHIFT => 56,
        CONTROL => 59,
        OPTION => 58,
        _ => 55,
    }
}

/// One key event to inject.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KeyAction {
    pub scan: Scan,
    pub up: bool,
}

/// Keeps track of what is down on the host. Clients send modifiers either as their own key events
/// (hardware keyboards) or only as flags on the next key (iPad special-keys bar, menu shortcuts);
/// flags without a held modifier key are pressed around that key.
#[derive(Default)]
pub struct KeyState {
    held: Vec<u16>,
    /// Modifiers pressed for a flag, released after the key that needed them.
    synthetic: Vec<u16>,
}

impl KeyState {
    pub fn key(&mut self, mac: u16, down: bool, modifiers: u8) -> Vec<KeyAction> {
        let Some(scan) = scancode(mac) else { return vec![] };
        let mut actions = Vec::new();
        if down {
            let held_bits = self.held.iter().fold(0, |bits, key| bits | modifier_bit(*key));
            for bit in [SHIFT, CONTROL, OPTION, COMMAND] {
                if modifiers & bit != 0 && held_bits & bit == 0 && modifier_bit(mac) != bit {
                    let key = modifier_key(bit);
                    if let Some(modifier) = scancode(key) {
                        actions.push(KeyAction { scan: modifier, up: false });
                        self.synthetic.push(key);
                    }
                }
            }
            if !self.held.contains(&mac) {
                self.held.push(mac);
            }
            actions.push(KeyAction { scan, up: false });
        } else {
            // A key up we never saw going down (lost focus, older client) is dropped, as on the Mac.
            let Some(index) = self.held.iter().position(|k| *k == mac) else { return vec![] };
            self.held.remove(index);
            actions.push(KeyAction { scan, up: true });
            if modifier_bit(mac) == 0 {
                actions.extend(self.release_synthetic());
            }
        }
        actions
    }

    fn release_synthetic(&mut self) -> Vec<KeyAction> {
        self.synthetic
            .drain(..)
            .rev()
            .filter_map(|key| scancode(key).map(|scan| KeyAction { scan, up: true }))
            .collect()
    }

    /// Everything still down, e.g. when the session ends.
    pub fn release_all(&mut self) -> Vec<KeyAction> {
        let mut actions: Vec<KeyAction> = self
            .held
            .drain(..)
            .rev()
            .filter_map(|key| scancode(key).map(|scan| KeyAction { scan, up: true }))
            .collect();
        actions.extend(self.release_synthetic());
        actions
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn letters_digits_and_extended_keys() {
        assert_eq!(scancode(0), s(0x1E)); // A
        assert_eq!(scancode(6), s(0x2C)); // Z (positional: Y on German layouts)
        assert_eq!(scancode(29), s(0x0B)); // 0
        assert_eq!(scancode(126), e(0x48)); // up arrow
        assert_eq!(scancode(55), e(0x5B)); // command = left Win
        assert_eq!(scancode(61), e(0x38)); // right option = AltGr
        assert_eq!(scancode(10), s(0x56)); // ISO <>
        assert_eq!(scancode(63), None); // fn
    }

    #[test]
    fn every_hid_mapped_mac_key_has_a_scancode() {
        // The keys clients send from hardware keyboards (MacKeyCode.hidTable / protocol.js).
        let sent = [
            0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,
            18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 36, 53, 51, 48, 49, 27, 24, 33, 30, 42, 41, 39, 50,
            43, 47, 44, 57, 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 115, 116, 117, 119,
            121, 124, 123, 125, 126, 10, 59, 56, 58, 55, 62, 60, 61, 54,
        ];
        for key in sent {
            assert!(scancode(key).is_some(), "no scancode for Mac key {key}");
        }
    }

    #[test]
    fn flag_only_modifiers_are_pressed_around_the_key() {
        let mut state = KeyState::default();
        // Ctrl (control flag) + C from the iPad special-keys bar, no Ctrl key event.
        let down = state.key(8, true, CONTROL);
        assert_eq!(down, vec![KeyAction { scan: Scan { code: 0x1D, extended: false }, up: false },
                              KeyAction { scan: Scan { code: 0x2E, extended: false }, up: false }]);
        let up = state.key(8, false, CONTROL);
        assert_eq!(up, vec![KeyAction { scan: Scan { code: 0x2E, extended: false }, up: true },
                            KeyAction { scan: Scan { code: 0x1D, extended: false }, up: true }]);
    }

    #[test]
    fn real_modifier_keys_are_not_doubled() {
        let mut state = KeyState::default();
        assert_eq!(state.key(59, true, CONTROL).len(), 1); // Ctrl down
        assert_eq!(state.key(8, true, CONTROL).len(), 1); // C down, Ctrl already held
        assert_eq!(state.key(8, false, CONTROL).len(), 1);
        assert_eq!(state.key(59, false, 0).len(), 1);
    }

    #[test]
    fn unknown_key_up_is_dropped_and_release_all_clears() {
        let mut state = KeyState::default();
        assert!(state.key(0, false, 0).is_empty());
        state.key(56, true, SHIFT);
        state.key(0, true, SHIFT);
        let released = state.release_all();
        assert_eq!(released.len(), 2);
        assert!(released.iter().all(|a| a.up));
        assert!(state.release_all().is_empty());
    }
}

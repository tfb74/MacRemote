// Messages on the WebRTC data channels in the JSON form of Swift's Codable (docs/PROTOCOL.md §4, §5),
// and the keyboard table. Pure functions, tested with `node --test` against the kit's vectors.

/** Client → Mac on channel `control`. */
export const control = {
  selectDisplay: (id) => ({ selectDisplay: { _0: id } }),
  pointerMove: (x, y) => ({ pointerMove: { x, y } }),
  mouseButton: (button, isDown) => ({ mouseButton: { _0: button, isDown } }),
  click: (button, count) => ({ click: { _0: button, count } }),
  scroll: (dx, dy) => ({ scroll: { dx, dy } }),
  key: (code, isDown, modifiers) => ({ key: { code, isDown, modifiers } }),
  text: (text) => ({ text: { _0: text } }),
  clipboard: (text) => ({ clipboard: { _0: text } }),
  videoLimits: (limits) => ({ videoLimits: { _0: limits } }),
};

/** Text frames on channel `files`. */
export const files = {
  offer: (id, name, size, purpose) => ({ offer: purpose ? { id, name, size, purpose } : { id, name, size } }),
  complete: (id, sha256) => ({ complete: { id, sha256 } }),
  cancel: (id) => ({ cancel: { id } }),
};

/** `{"case": {...}}` → `{ type: "case", ...values }`; unlabeled `_0` becomes `value`. */
export function parse(message) {
  if (!message || typeof message !== 'object') return null;
  const keys = Object.keys(message);
  if (keys.length !== 1) return null;
  const type = keys[0];
  const body = message[type] && typeof message[type] === 'object' ? message[type] : {};
  const out = { type };
  for (const [key, value] of Object.entries(body)) out[key === '_0' ? 'value' : key] = value;
  return out;
}

export const CLIPBOARD_LIMIT = 100_000;
export const CHUNK_SIZE = 64 * 1024;
export const MAX_FILE = 20 * 1024 ** 3;
export const MAX_CLIPBOARD_FILE = 50 * 1024 ** 2;

/** UUID text ↔ the 16 raw bytes in front of every binary chunk. */
export function uuidBytes(uuid) {
  const hex = uuid.replace(/-/g, '');
  if (!/^[0-9a-fA-F]{32}$/.test(hex)) throw new Error('bad UUID');
  const bytes = new Uint8Array(16);
  for (let i = 0; i < 16; i++) bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return bytes;
}

export function uuidString(bytes) {
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('').toUpperCase();
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

// MARK: Keyboard

/** USB HID usage → macOS virtual key code; identical to MacKeyCode.swift (checked by the tests). */
export const HID_TO_MAC = {
  0x04: 0, 0x05: 11, 0x06: 8, 0x07: 2, 0x08: 14, 0x09: 3, 0x0a: 5, 0x0b: 4, 0x0c: 34, 0x0d: 38,
  0x0e: 40, 0x0f: 37, 0x10: 46, 0x11: 45, 0x12: 31, 0x13: 35, 0x14: 12, 0x15: 15, 0x16: 1, 0x17: 17,
  0x18: 32, 0x19: 9, 0x1a: 13, 0x1b: 7, 0x1c: 16, 0x1d: 6,
  0x1e: 18, 0x1f: 19, 0x20: 20, 0x21: 21, 0x22: 23, 0x23: 22, 0x24: 26, 0x25: 28, 0x26: 25, 0x27: 29,
  0x28: 36, 0x29: 53, 0x2a: 51, 0x2b: 48, 0x2c: 49, 0x2d: 27, 0x2e: 24, 0x2f: 33, 0x30: 30, 0x31: 42,
  0x32: 42, 0x33: 41, 0x34: 39, 0x35: 50, 0x36: 43, 0x37: 47, 0x38: 44, 0x39: 57,
  0x3a: 122, 0x3b: 120, 0x3c: 99, 0x3d: 118, 0x3e: 96, 0x3f: 97, 0x40: 98, 0x41: 100, 0x42: 101,
  0x43: 109, 0x44: 103, 0x45: 111,
  0x4a: 115, 0x4b: 116, 0x4c: 117, 0x4d: 119, 0x4e: 121, 0x4f: 124, 0x50: 123, 0x51: 125, 0x52: 126,
  0x64: 10,
  0xe0: 59, 0xe1: 56, 0xe2: 58, 0xe3: 55, 0xe4: 62, 0xe5: 60, 0xe6: 61, 0xe7: 54,
};

/** `KeyboardEvent.code` (physical position, independent of the Windows layout) → HID usage. */
export const CODE_TO_HID = (() => {
  const table = {};
  'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.split('').forEach((c, i) => { table[`Key${c}`] = 0x04 + i; });
  '1234567890'.split('').forEach((d, i) => { table[`Digit${d}`] = 0x1e + i; });
  Object.assign(table, {
    Enter: 0x28, Escape: 0x29, Backspace: 0x2a, Tab: 0x2b, Space: 0x2c, Minus: 0x2d, Equal: 0x2e,
    BracketLeft: 0x2f, BracketRight: 0x30, Backslash: 0x31, Semicolon: 0x33, Quote: 0x34,
    Backquote: 0x35, Comma: 0x36, Period: 0x37, Slash: 0x38, CapsLock: 0x39,
    Home: 0x4a, PageUp: 0x4b, Delete: 0x4c, End: 0x4d, PageDown: 0x4e,
    ArrowRight: 0x4f, ArrowLeft: 0x50, ArrowDown: 0x51, ArrowUp: 0x52, IntlBackslash: 0x64,
    ControlLeft: 0xe0, ShiftLeft: 0xe1, AltLeft: 0xe2, MetaLeft: 0xe3,
    ControlRight: 0xe4, ShiftRight: 0xe5, AltRight: 0xe6, MetaRight: 0xe7,
  });
  for (let i = 1; i <= 12; i++) table[`F${i}`] = 0x3a + i - 1;
  return table;
})();

/** Keys without a HID entry in the kit: the numeric keypad and F13–F19 (Carbon kVK_*). */
const EXTRA_MAC_CODES = {
  Numpad0: 82, Numpad1: 83, Numpad2: 84, Numpad3: 85, Numpad4: 86, Numpad5: 87, Numpad6: 88,
  Numpad7: 89, Numpad8: 91, Numpad9: 92, NumpadDecimal: 65, NumpadMultiply: 67, NumpadAdd: 69,
  NumpadSubtract: 78, NumpadDivide: 75, NumpadEnter: 76, NumpadEqual: 81, NumLock: 71,
  F13: 105, F14: 107, F15: 113, F16: 106, F17: 64, F18: 79, F19: 80,
};

export const MAC = { command: 55, shift: 56, option: 58, control: 59, rightCommand: 54, rightShift: 60, rightOption: 61, rightControl: 62 };

/**
 * Mac key code for a physical key. With `ctrlAsCommand` the Windows Ctrl keys act as ⌘ and the
 * Windows keys as Control, so Ctrl+C copies on the Mac as Windows users expect.
 */
export function macKeyCode(code, ctrlAsCommand) {
  if (ctrlAsCommand) {
    const swapped = { ControlLeft: MAC.command, ControlRight: MAC.rightCommand, MetaLeft: MAC.control, MetaRight: MAC.rightControl };
    if (code in swapped) return swapped[code];
  }
  if (code in EXTRA_MAC_CODES) return EXTRA_MAC_CODES[code];
  const hid = CODE_TO_HID[code];
  return hid === undefined ? undefined : HID_TO_MAC[hid];
}

/** Modifier bit mask (Shift 1, Control 2, Option 4, Command 8) of the Mac keys held down. */
export function modifierMask(heldMacCodes) {
  let mask = 0;
  for (const code of heldMacCodes) {
    if (code === MAC.shift || code === MAC.rightShift) mask |= 1;
    if (code === MAC.control || code === MAC.rightControl) mask |= 2;
    if (code === MAC.option || code === MAC.rightOption) mask |= 4;
    if (code === MAC.command || code === MAC.rightCommand) mask |= 8;
  }
  return mask;
}

// MARK: Pointer

/**
 * Position inside the video picture as 0…1, or null outside it. `box` is the element's rect;
 * the picture keeps its aspect ratio inside (object-fit: contain).
 */
export function normalizedPoint(clientX, clientY, box, videoWidth, videoHeight) {
  if (!videoWidth || !videoHeight || !box.width || !box.height) return null;
  const scale = Math.min(box.width / videoWidth, box.height / videoHeight);
  const width = videoWidth * scale;
  const height = videoHeight * scale;
  const left = box.left + (box.width - width) / 2;
  const top = box.top + (box.height - height) / 2;
  const x = (clientX - left) / width;
  const y = (clientY - top) / height;
  if (x < 0 || x > 1 || y < 0 || y > 1) return null;
  return { x, y };
}

/** Wheel deltas → Mac pixel scroll; positive moves the content down (natural, like the iPad). */
export function scrollDelta(event) {
  const factor = event.deltaMode === 1 ? 40 : event.deltaMode === 2 ? 800 : 1;
  return { dx: Math.round(-event.deltaX * factor) || 0, dy: Math.round(-event.deltaY * factor) || 0 };
}

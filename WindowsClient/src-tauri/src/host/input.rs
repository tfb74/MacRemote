//! Control messages from the client (docs/PROTOCOL.md, `ControlMessage`) as the Windows host
//! applies them (D32). Parsing and the arithmetic are platform-free and tested; `SendInput`
//! lives in `inject.rs` (Windows only).

use serde_json::Value;

#[derive(Debug, Clone, PartialEq)]
pub enum Input {
    PointerMove { x: f64, y: f64 },
    Button { right: bool, down: bool },
    Click { right: bool, count: u32 },
    Scroll { dx: f64, dy: f64 },
    Key { code: u16, down: bool, modifiers: u8 },
    Text(String),
}

/// Input messages only; everything else (clipboard, display choice, limits) is handled elsewhere.
pub fn parse(message: &Value) -> Option<Input> {
    let (case, body) = message.as_object()?.iter().next()?;
    let num = |key: &str| body.get(key).and_then(Value::as_f64).filter(|v| v.is_finite());
    let right = || body.get("_0").and_then(Value::as_str) == Some("right");
    match case.as_str() {
        "pointerMove" => Some(Input::PointerMove { x: num("x")?.clamp(0.0, 1.0), y: num("y")?.clamp(0.0, 1.0) }),
        "mouseButton" => Some(Input::Button { right: right(), down: body.get("isDown")?.as_bool()? }),
        "click" => Some(Input::Click { right: right(), count: num("count")?.clamp(1.0, 3.0) as u32 }),
        "scroll" => Some(Input::Scroll { dx: num("dx")?.clamp(-10_000.0, 10_000.0), dy: num("dy")?.clamp(-10_000.0, 10_000.0) }),
        "key" => Some(Input::Key {
            code: u16::try_from(body.get("code")?.as_u64()?).ok()?,
            down: body.get("isDown")?.as_bool()?,
            modifiers: u8::try_from(body.get("modifiers").and_then(Value::as_u64).unwrap_or(0)).ok()?,
        }),
        "text" => {
            let text: String = body.get("_0")?.as_str()?.chars().take(1000).collect();
            Some(Input::Text(text))
        }
        _ => None,
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Rect {
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
}

/// A normalized point on `monitor` as `SendInput` wants it with `MOUSEEVENTF_VIRTUALDESK`:
/// 0…65535 across the whole virtual desktop.
pub fn absolute(x: f64, y: f64, monitor: Rect, desktop: Rect) -> (i32, i32) {
    let px = monitor.left as f64 + x * (monitor.width - 1).max(0) as f64;
    let py = monitor.top as f64 + y * (monitor.height - 1).max(0) as f64;
    let scale = |value: f64, origin: i32, length: i32| -> i32 {
        let span = (length - 1).max(1) as f64;
        (((value - origin as f64) * 65535.0 / span).round() as i32).clamp(0, 65535)
    };
    (scale(px, desktop.left, desktop.width), scale(py, desktop.top, desktop.height))
}

/// Pixel scrolling (as the Mac posts it) to wheel units: 120 per notch, about 40 px per notch.
/// Fractions are kept, so slow trackpad scrolling still moves.
#[derive(Default)]
pub struct Scroll {
    rest_x: f64,
    rest_y: f64,
}

impl Scroll {
    pub const PIXELS_PER_NOTCH: f64 = 40.0;

    /// Returns (vertical wheel, horizontal wheel). Positive dy scrolls up as on the Mac;
    /// Windows' horizontal wheel is positive to the right, the Mac's to the left.
    pub fn wheel(&mut self, dx: f64, dy: f64) -> (i32, i32) {
        self.rest_y += dy * 120.0 / Self::PIXELS_PER_NOTCH;
        self.rest_x += -dx * 120.0 / Self::PIXELS_PER_NOTCH;
        let vertical = self.rest_y.trunc();
        let horizontal = self.rest_x.trunc();
        self.rest_y -= vertical;
        self.rest_x -= horizontal;
        (vertical as i32, horizontal as i32)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn parses_the_swift_json_forms() {
        assert_eq!(parse(&json!({"pointerMove": {"x": 0.25, "y": 1.5}})), Some(Input::PointerMove { x: 0.25, y: 1.0 }));
        assert_eq!(parse(&json!({"mouseButton": {"_0": "left", "isDown": true}})), Some(Input::Button { right: false, down: true }));
        assert_eq!(parse(&json!({"click": {"_0": "right", "count": 7}})), Some(Input::Click { right: true, count: 3 }));
        assert_eq!(parse(&json!({"key": {"code": 36, "isDown": true, "modifiers": 9}})),
                   Some(Input::Key { code: 36, down: true, modifiers: 9 }));
        assert_eq!(parse(&json!({"text": {"_0": "Grüße"}})), Some(Input::Text("Grüße".into())));
        assert_eq!(parse(&json!({"key": {"code": 70000, "isDown": true, "modifiers": 0}})), None);
        assert_eq!(parse(&json!({"clipboard": {"_0": "x"}})), None);
        assert_eq!(parse(&json!({"scroll": {"dx": "a", "dy": 1}})), None);
    }

    #[test]
    fn absolute_covers_the_monitor_inside_the_desktop() {
        let primary = Rect { left: 0, top: 0, width: 1920, height: 1080 };
        assert_eq!(absolute(0.0, 0.0, primary, primary), (0, 0));
        assert_eq!(absolute(1.0, 1.0, primary, primary), (65535, 65535));
        // Second monitor left of the primary one: desktop from -1280 to 1920.
        let desktop = Rect { left: -1280, top: 0, width: 3200, height: 1080 };
        let (x, _) = absolute(0.0, 0.5, primary, desktop);
        assert_eq!(x, (1280.0 * 65535.0 / 3199.0_f64).round() as i32);
    }

    #[test]
    fn scroll_keeps_fractions() {
        let mut scroll = Scroll::default();
        assert_eq!(scroll.wheel(0.0, 10.0), (30, 0));
        assert_eq!(scroll.wheel(0.0, 0.2), (0, 0));
        assert_eq!(scroll.wheel(0.0, 0.2), (1, 0));
        assert_eq!(scroll.wheel(40.0, 0.0), (0, -120));
    }
}

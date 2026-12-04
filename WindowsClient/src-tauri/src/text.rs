//! Names chosen by the other side (Mac names) end up in the UI: no line breaks, invisible or
//! direction-changing characters, at most 40 characters (like `DisplayName` in the kit, D27).

pub const MAX_NAME: usize = 40;

fn invisible(c: char) -> bool {
    let u = c as u32;
    c.is_control()
        || matches!(u,
            0x00AD | 0x061C | 0x180E | 0x200B..=0x200F | 0x2028..=0x202E | 0x2060..=0x206F
            | 0xFEFF | 0xFFF9..=0xFFFB | 0xE000..=0xF8FF | 0xF0000..=0x10FFFF)
}

pub fn display_name(name: &str) -> String {
    let visible: String = name.chars().map(|c| if invisible(c) { ' ' } else { c }).collect();
    let collapsed = visible.split_whitespace().collect::<Vec<_>>().join(" ");
    let short = if collapsed.chars().count() > MAX_NAME {
        collapsed.chars().take(MAX_NAME - 1).collect::<String>() + "…"
    } else {
        collapsed
    };
    if short.is_empty() { "?".into() } else { short }
}

#[cfg(test)]
mod tests {
    use super::display_name;

    #[test]
    fn sanitizes() {
        assert_eq!(display_name("Felix\n MacBook\u{202E}"), "Felix MacBook");
        assert_eq!(display_name(""), "?");
        assert_eq!(display_name(&"x".repeat(60)).chars().count(), 40);
    }
}

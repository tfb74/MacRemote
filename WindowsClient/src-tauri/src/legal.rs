//! Terms of use and privacy policy (D26): the same Markdown files as the Mac and iPad apps.

/// Raise together with `LegalConsent.currentVersion` in the kit: everyone agrees again.
pub const CONSENT_VERSION: u32 = 2;

macro_rules! doc {
    ($lang:literal, $file:literal) => {
        include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../Packages/MacRemoteKit/Sources/MacRemoteKit/Resources/",
            $lang,
            ".lproj/",
            $file
        ))
    };
}

pub fn text(document: &str, language: &str) -> &'static str {
    match (document, language) {
        ("terms", "de") => doc!("de", "Terms.md"),
        ("terms", "es") => doc!("es", "Terms.md"),
        ("terms", _) => doc!("en", "Terms.md"),
        ("privacy", "de") => doc!("de", "Privacy.md"),
        ("privacy", "es") => doc!("es", "Privacy.md"),
        (_, _) => doc!("en", "Privacy.md"),
    }
}

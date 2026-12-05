//! Navigation rules for the Apple ID sign-in window.
//!
//! The window shows Apple's pages only. The token is taken only from the redirect to the
//! callback address set for the API token in the CloudKit Console (docs/WINDOWS.md).

use tauri::Url;

/// Host of the "Sign in Callback" URL. `.invalid` never resolves, so the page is never loaded.
pub const CALLBACK_HOST: &str = "macremote.invalid";

/// Apple's sign-in pages and what they load as top-level pages.
const APPLE_DOMAINS: &[&str] = &["apple.com", "icloud.com", "apple-cloudkit.com", "cdn-apple.com"];

#[derive(Debug, PartialEq, Eq)]
pub enum Navigation {
    /// Apple page: load it.
    Allow,
    /// The callback with the token: keep the token, don't load the page.
    Token(String),
    /// Anything else: don't load it.
    Block,
}

pub fn decide(url: &Url) -> Navigation {
    if url.scheme() != "https" {
        return Navigation::Block;
    }
    let Some(host) = url.host_str() else { return Navigation::Block };
    let host = host.to_ascii_lowercase();
    if host == CALLBACK_HOST {
        let token = url.query_pairs().find(|(k, _)| k == "ckWebAuthToken").map(|(_, v)| v.to_string());
        return match token {
            Some(token) if !token.is_empty() => Navigation::Token(token),
            _ => Navigation::Block,
        };
    }
    let apple = APPLE_DOMAINS
        .iter()
        .any(|domain| host == *domain || host.ends_with(&format!(".{domain}")));
    if apple {
        Navigation::Allow
    } else {
        Navigation::Block
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn decide_str(url: &str) -> Navigation {
        decide(&Url::parse(url).unwrap())
    }

    #[test]
    fn apple_pages_load() {
        assert_eq!(decide_str("https://idmsa.apple.com/appleauth/auth/signin"), Navigation::Allow);
        assert_eq!(decide_str("https://api.apple-cloudkit.com/database/1/x"), Navigation::Allow);
        assert_eq!(decide_str("https://www.icloud.com/"), Navigation::Allow);
    }

    #[test]
    fn other_pages_are_blocked() {
        assert_eq!(decide_str("https://example.com/"), Navigation::Block);
        assert_eq!(decide_str("https://apple.com.example.com/"), Navigation::Block);
        assert_eq!(decide_str("https://evilapple.com/"), Navigation::Block);
        assert_eq!(decide_str("http://idmsa.apple.com/"), Navigation::Block);
        assert_eq!(decide_str("data:text/html,hi"), Navigation::Block);
    }

    #[test]
    fn token_only_from_the_callback_host() {
        assert_eq!(
            decide_str("https://macremote.invalid/callback?ckWebAuthToken=abc%2B1"),
            Navigation::Token("abc+1".into())
        );
        assert_eq!(decide_str("https://example.com/cb?ckWebAuthToken=abc"), Navigation::Block);
        assert_eq!(decide_str("https://idmsa.apple.com/x?ckWebAuthToken=abc"), Navigation::Allow);
        assert_eq!(decide_str("https://macremote.invalid/callback"), Navigation::Block);
        assert_eq!(decide_str("http://macremote.invalid/callback?ckWebAuthToken=abc"), Navigation::Block);
    }
}

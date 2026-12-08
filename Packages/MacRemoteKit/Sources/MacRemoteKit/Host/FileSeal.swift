import CryptoKit
import Foundation

/// Notices when a file was changed or deleted by someone else: its digest is kept where other
/// processes of the same user can't write (the app's Keychain entry).
public enum FileSeal {
    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// - Parameters:
    ///   - data: the file now; nil when it is missing.
    ///   - storedDigest: from the last save; nil when the file was never sealed (first run).
    public static func isIntact(data: Data?, storedDigest: String?) -> Bool {
        guard let storedDigest else { return true }
        guard let data else { return false }
        return digest(data) == storedDigest
    }

    /// File name of the security log. Each app seals its log in its own Keychain, so the Dev build
    /// (D30) must not share the release's file; the release keeps the original name.
    public static func securityLogName(bundleID: String?, releaseBundleID: String?) -> String {
        guard let bundleID, !bundleID.isEmpty, bundleID != releaseBundleID else { return "security-log.json" }
        let safe = bundleID.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        return "security-log-\(safe).json"
    }
}

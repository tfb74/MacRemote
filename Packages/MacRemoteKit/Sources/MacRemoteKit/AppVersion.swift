import Foundation

/// The running app's version, e.g. "0.1.0 (202611011230)" – shown so testers can tell which build they have.
public enum AppVersion {
    public static var display: String { display(for: .main) }

    static func display(for bundle: Bundle) -> String {
        let info = bundle.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

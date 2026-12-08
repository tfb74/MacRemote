import Foundation
import MacRemoteKit
import UserNotifications

/// What happened with remote access to this Mac, so the user notices anything unexpected:
/// sessions, pairings and refused attempts. Kept in Application Support, newest first.
@MainActor
final class SecurityLog: ObservableObject {
    struct Entry: Codable, Identifiable, Hashable {
        enum Kind: String, Codable {
            case sessionStarted, sessionEnded, paired, refused
            /// The file was changed or deleted outside MacRemote.
            case tampered
        }

        var id = UUID()
        let date: Date
        let kind: Kind
        let text: String
    }

    static let maxEntries = 200
    /// Refused attempts can come from strangers in any number; they only ever push out other
    /// refused attempts, never the record of sessions and pairings (D27).
    static let maxRefused = 50

    @Published private(set) var entries: [Entry] = []

    /// One file per app: the seal lives in each app's own Keychain, so the Dev build (D30) and the
    /// release must not share a file. The release keeps the original name.
    private let file: URL = {
        let id = Bundle.main.bundleIdentifier ?? ""
        let name = id == "com.felixbaumann.macremote.host" || id.isEmpty ? "security-log.json" : "security-log-\(id).json"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacRemote").appendingPathComponent(name)
    }()

    /// Digest of the file as last written, in the Keychain: other processes of this user can
    /// edit the file, but not this entry.
    private static let sealName = "securityLogDigest"

    init() {
        let data = try? Data(contentsOf: file)
        if let data {
            entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        if !FileSeal.isIntact(data: data, storedDigest: PeerStore.secret(Self.sealName)) {
            record(.tampered, String(localized: "The security log was changed or deleted outside MacRemote. Entries may be missing.",
                                     comment: "Security log and notification text."),
                   notify: String(localized: "Security log changed", comment: "Notification title."))
        }
    }

    /// Records the event; sessions and pairings also show a notification on the Mac.
    func record(_ kind: Entry.Kind, _ text: String, notify title: String? = nil) {
        entries.insert(Entry(date: Date(), kind: kind, text: text), at: 0)
        while entries.filter({ $0.kind == .refused }).count > Self.maxRefused,
              let oldest = entries.lastIndex(where: { $0.kind == .refused }) {
            entries.remove(at: oldest)
        }
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
        save()
        Log.session.info("Security log: \(text, privacy: .public)")
        guard let title else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func clear() {
        entries = []
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(entries) else { return }
        do {
            try data.write(to: file, options: .atomic)
            PeerStore.setSecret(FileSeal.digest(data), for: Self.sealName)
        } catch {
            Log.session.error("Security log not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}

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

    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MacRemote").appendingPathComponent("security-log.json")

    init() {
        if let data = try? Data(contentsOf: file) {
            entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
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
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: file, options: .atomic) }
    }
}

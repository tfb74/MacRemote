import AppKit
import MacRemoteKit

/// Mirrors text copied on the Mac to the client and applies text the client sends.
@MainActor
final class ClipboardSync {
    var onLocalCopy: ((String) -> Void)?

    private let pasteboard = NSPasteboard.general
    private var lastChangeCount = NSPasteboard.general.changeCount
    private var timer: Timer?

    func start() {
        // Only copies made during the session are sent, not whatever was on the clipboard before.
        lastChangeCount = pasteboard.changeCount
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func apply(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        // Our own write must not bounce back to the client.
        lastChangeCount = pasteboard.changeCount
    }

    private func check() {
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        guard let text = pasteboard.string(forType: .string), !text.isEmpty,
              text.count <= ControlMessage.clipboardLimit else { return }
        onLocalCopy?(text)
    }
}

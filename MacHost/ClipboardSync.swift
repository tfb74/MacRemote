import AppKit
import MacRemoteKit

/// Mirrors text copied on the Mac to the client and applies text the client sends.
@MainActor
final class ClipboardSync {
    var onLocalCopy: ((String) -> Void)?
    /// PNG data of a copied image (text wins if both are on the clipboard).
    var onLocalImage: ((Data) -> Void)?
    static let imageLimit = 20 * 1024 * 1024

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
        Log.session.info("Clipboard: text from client applied (\(text.count) chars)")
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        // Our own write must not bounce back to the client.
        lastChangeCount = pasteboard.changeCount
    }

    func applyImage(_ png: Data) {
        Log.session.info("Clipboard: image from client applied (\(png.count) bytes)")
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        lastChangeCount = pasteboard.changeCount
    }

    /// Screenshots and most apps provide PNG; others only TIFF, which is converted.
    private func pngData() -> Data? {
        if let png = pasteboard.data(forType: .png) { return png }
        guard let tiff = pasteboard.data(forType: .tiff) else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    private func check() {
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            guard text.count <= ControlMessage.clipboardLimit else { return }
            Log.session.info("Clipboard: text to client (\(text.count) chars)")
            onLocalCopy?(text)
        } else if let png = pngData(), png.count <= Self.imageLimit {
            Log.session.info("Clipboard: image to client (\(png.count) bytes)")
            onLocalImage?(png)
        }
    }
}

import AppKit
import SwiftUI

/// A small badge above all windows while someone controls this Mac, with a button to end the
/// session right there. Whoever sits at the Mac always sees remote control and can stop it.
@MainActor
final class SessionIndicator {
    private var panel: NSPanel?

    /// The badge is for whoever sits at the Mac; the remote side knows it is in control.
    /// Screen capture leaves this window out, so it does not show up on the iPad twice.
    var windowIDs: Set<CGWindowID> {
        panel.map { [CGWindowID($0.windowNumber)] } ?? []
    }

    func show(deviceName: String, route: String, onDisconnect: @escaping () -> Void) {
        hide()
        let view = NSHostingView(rootView: Badge(deviceName: deviceName, route: route, onDisconnect: onDisconnect))
        let size = view.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.sharingType = .none
        // Above the privacy curtain (screen saver level - 1).
        panel.level = .screenSaver
        // Fixed in place: a remote click must never be able to drag it off-screen (D27).
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.maxX - size.width - 12, y: frame.maxY - size.height - 8))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }

    /// The badge is not in the stream, so the iPad cannot see it: while the remote side uses
    /// the mouse, clicks go through it to whatever is below; local mouse use makes it clickable again.
    var isPassThrough: Bool { panel?.ignoresMouseEvents ?? true }

    func setPassThrough(_ passThrough: Bool) {
        guard let panel, panel.ignoresMouseEvents != passThrough else { return }
        panel.ignoresMouseEvents = passThrough
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    private struct Badge: View {
        let deviceName: String
        let route: String
        let onDisconnect: () -> Void

        var body: some View {
            HStack(spacing: 10) {
                Circle().fill(.red).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Remote-controlled by “\(deviceName)”").font(.callout.weight(.semibold))
                    Text(route).font(.caption).foregroundStyle(.secondary)
                }
                Button("Disconnect", role: .destructive, action: onDisconnect)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.red.opacity(0.8), lineWidth: 1.5))
        }
    }
}

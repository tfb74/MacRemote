import AppKit
import MacRemoteKit
import SwiftUI

/// Transparent layer over the picture that takes mouse and keyboard and sends them to the host.
struct MacInputView: NSViewRepresentable {
    let controller: SessionController

    func makeNSView(context: Context) -> InputNSView {
        let view = InputNSView()
        view.controller = controller
        return view
    }

    func updateNSView(_ view: InputNSView, context: Context) {
        view.controller = controller
    }

    static func dismantleNSView(_ view: InputNSView, coordinator: ()) {
        view.releaseAll()
    }
}

final class InputNSView: NSView {
    weak var controller: SessionController?
    /// The host draws its own cursor into the picture; the local one would be a second arrow.
    private static let hiddenCursor = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)
    private var trackingArea: NSTrackingArea?
    /// Keys and buttons that went down here, released when the window loses focus.
    private var heldKeys: Set<UInt16> = []
    private var heldButtons: Set<MouseButton> = []
    /// Double and triple clicks go as one `click` with the count on mouse up (as the Windows client).
    private var multiClick: [MouseButton: Int] = [:]
    private var resignObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer = resignObserver { NotificationCenter.default.removeObserver(observer) }
        resignObserver = nil
        guard let window else { return }
        window.makeFirstResponder(self)
        window.acceptsMouseMovedEvents = true
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseAll() }
        }
    }

    deinit {
        if let observer = resignObserver { NotificationCenter.default.removeObserver(observer) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        Self.hiddenCursor.set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: Self.hiddenCursor)
    }

    // MARK: Mouse

    private func move(_ event: NSEvent) {
        guard let controller else { return }
        let point = convert(event.locationInWindow, from: nil)
        let normalized = controller.normalized(screenPoint: point, in: bounds.size)
        guard (0...1).contains(normalized.x), (0...1).contains(normalized.y) else { return }
        controller.moveCursor(to: normalized)
    }

    override func mouseMoved(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }

    override func mouseDown(with event: NSEvent) { buttonDown(.left, event) }
    override func mouseUp(with event: NSEvent) { buttonUp(.left, event) }
    override func rightMouseDown(with event: NSEvent) { buttonDown(.right, event) }
    override func rightMouseUp(with event: NSEvent) { buttonUp(.right, event) }

    private func buttonDown(_ button: MouseButton, _ event: NSEvent) {
        window?.makeFirstResponder(self)
        move(event)
        if event.clickCount >= 2 {
            multiClick[button] = min(event.clickCount, 3)
            return
        }
        heldButtons.insert(button)
        controller?.setButton(button, down: true)
    }

    private func buttonUp(_ button: MouseButton, _ event: NSEvent) {
        if let count = multiClick.removeValue(forKey: button) {
            controller?.sendClick(button, count: count)
            return
        }
        guard heldButtons.remove(button) != nil else { return }
        controller?.setButton(button, down: false)
    }

    override func scrollWheel(with event: NSEvent) {
        // Pixel deltas from trackpads and Magic Mouse; a classic wheel reports lines.
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let dx = event.scrollingDeltaX * factor, dy = event.scrollingDeltaY * factor
        guard dx != 0 || dy != 0 else { return }
        controller?.scroll(dx: dx, dy: dy)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        heldKeys.insert(event.keyCode)
        controller?.sendKey(event.keyCode, isDown: true, modifiers: MacKeyModifier.modifiers(event.modifierFlags))
    }

    override func keyUp(with event: NSEvent) {
        guard heldKeys.remove(event.keyCode) != nil else { return }
        controller?.sendKey(event.keyCode, isDown: false, modifiers: MacKeyModifier.modifiers(event.modifierFlags))
    }

    override func flagsChanged(with event: NSEvent) {
        let flag = MacKeyModifier.flag(for: event.keyCode)
        guard !flag.isEmpty else { return }
        let isDown = MacKeyModifier.modifiers(event.modifierFlags).contains(flag)
        if isDown { heldKeys.insert(event.keyCode) } else if heldKeys.remove(event.keyCode) == nil { return }
        controller?.sendKey(event.keyCode, isDown: isDown, modifiers: MacKeyModifier.modifiers(event.modifierFlags))
    }

    /// ⌘ shortcuts would otherwise go to this app's menu (⌘Q would quit it). While the picture has
    /// the focus they belong to the host. macOS sends no key up for keys pressed with ⌘ held, so
    /// the key is released right away.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let modifiers = MacKeyModifier.modifiers(event.modifierFlags)
        controller?.sendKey(event.keyCode, isDown: true, modifiers: modifiers)
        controller?.sendKey(event.keyCode, isDown: false, modifiers: modifiers)
        return true
    }

    /// Nothing stays pressed on the host when this window loses focus or closes.
    func releaseAll() {
        for key in heldKeys {
            controller?.sendKey(key, isDown: false, modifiers: [])
        }
        heldKeys.removeAll()
        for button in heldButtons {
            controller?.setButton(button, down: false)
        }
        heldButtons.removeAll()
        multiClick.removeAll()
    }
}

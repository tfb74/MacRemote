import CoreGraphics
import Foundation
import MacRemoteKit

/// Turns `ControlMessage`s from the client into real mouse and keyboard events.
/// Requires the Accessibility permission.
final class InputInjector {
    var displayID: CGDirectDisplayID = CGMainDisplayID()

    private let source = CGEventSource(stateID: .hidSystemState)
    private var location: CGPoint = .zero
    private var pressedButton: MouseButton?

    func handle(_ message: ControlMessage) {
        switch message {
        case let .pointerMove(x, y):
            moveTo(normalizedX: x, y: y)
        case let .mouseButton(button, isDown):
            pressedButton = isDown ? button : nil
            post(mouse: isDown ? button.downType : button.upType, button: button, clickState: 1)
        case let .click(button, count):
            post(mouse: button.downType, button: button, clickState: count)
            post(mouse: button.upType, button: button, clickState: count)
        case let .scroll(dx, dy):
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
            event?.post(tap: .cghidEventTap)
        case let .key(code, isDown, modifiers):
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
            event?.flags = modifiers.cgFlags
            event?.post(tap: .cghidEventTap)
        case let .text(text):
            type(text)
        case .displays, .selectDisplay, .cursorPosition, .notice, .info, .textFocus, .wakeInfo, .screenLocked, .clipboard, .videoLimits:
            break
        }
    }

    /// Returns the normalized cursor position if someone moved the mouse at the Mac itself
    /// since our last injected event, nil otherwise.
    func cursorMovedLocally() -> (x: Double, y: Double)? {
        let current = CGEvent(source: nil)?.location ?? location
        guard hypot(current.x - location.x, current.y - location.y) > 2 else { return nil }
        return normalizedCursorPosition()
    }

    /// The current cursor position, normalized to the active display (clamped to 0...1).
    func normalizedCursorPosition() -> (x: Double, y: Double) {
        let current = CGEvent(source: nil)?.location ?? .zero
        let bounds = CGDisplayBounds(displayID)
        location = current
        return (min(max((current.x - bounds.minX) / bounds.width, 0), 1),
                min(max((current.y - bounds.minY) / bounds.height, 0), 1))
    }

    private func moveTo(normalizedX x: Double, y: Double) {
        let bounds = CGDisplayBounds(displayID)
        location = CGPoint(x: bounds.minX + min(max(x, 0), 1) * bounds.width,
                           y: bounds.minY + min(max(y, 0), 1) * bounds.height)
        let type: CGEventType
        switch pressedButton {
        case .left: type = .leftMouseDragged
        case .right: type = .rightMouseDragged
        case nil: type = .mouseMoved
        }
        post(mouse: type, button: pressedButton ?? .left, clickState: 0)
    }

    private func post(mouse type: CGEventType, button: MouseButton, clickState: Int) {
        let cgButton: CGMouseButton = button == .left ? .left : .right
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: cgButton) else { return }
        if clickState > 0 {
            event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        }
        event.post(tap: .cghidEventTap)
    }

    /// Types arbitrary Unicode text independent of the Mac's keyboard layout.
    private func type(_ text: String) {
        let utf16 = Array(text.utf16)
        // CGEvent accepts at most 20 UTF-16 units per event.
        for start in stride(from: 0, to: utf16.count, by: 20) {
            var chunk = Array(utf16[start..<min(start + 20, utf16.count)])
            for keyDown in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown) else { continue }
                event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                event.post(tap: .cghidEventTap)
            }
        }
    }
}

private extension MouseButton {
    var downType: CGEventType { self == .left ? .leftMouseDown : .rightMouseDown }
    var upType: CGEventType { self == .left ? .leftMouseUp : .rightMouseUp }
}

private extension KeyModifiers {
    var cgFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.shift) { flags.insert(.maskShift) }
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.command) { flags.insert(.maskCommand) }
        return flags
    }
}

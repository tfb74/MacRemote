import CoreGraphics
import Foundation
import MacRemoteKit

/// Turns `ControlMessage`s from the client into real mouse and keyboard events.
/// Requires the Accessibility permission.
final class InputInjector {
    var displayID: CGDirectDisplayID = CGMainDisplayID()

    /// Set on every injected event so the Mac can tell remote input from local input (D24).
    static let remoteMarker: Int64 = 0x4D52_454D // "MREM"

    private let source: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = InputInjector.remoteMarker
        return source
    }()
    /// Called before any remote mouse event, so windows hidden from the stream can step aside.
    var onRemoteMouse: (() -> Void)?
    /// MacRemote Host's own windows only take local input (D27): the host says where a remote
    /// click would land on one, and whether one has the keyboard focus.
    var blocksPoint: ((CGPoint) -> Bool)?
    var blocksKeys: (() -> Bool)?
    var onBlocked: (() -> Void)?
    private var location: CGPoint = .zero
    private var pressedButton: MouseButton?
    /// All buttons held down right now (left and right can overlap).
    private var pressedButtons: Set<MouseButton> = []
    /// Keys the client pressed and did not release yet; released when the session ends.
    private var pressedKeys: Set<UInt16> = []

    func handle(_ message: ControlMessage) {
        switch message {
        case .pointerMove, .mouseButton, .click, .scroll:
            onRemoteMouse?()
        default:
            break
        }
        switch message {
        case let .pointerMove(x, y):
            guard x.isFinite, y.isFinite else { return }
            moveTo(normalizedX: x, y: y)
        case let .mouseButton(button, isDown):
            if isDown, blocksPoint?(location) == true { return blocked() }
            // A release only for a press that went through.
            if !isDown, !pressedButtons.contains(button) { return }
            if isDown { pressedButtons.insert(button) } else { pressedButtons.remove(button) }
            pressedButton = isDown ? button : pressedButtons.first
            post(mouse: isDown ? button.downType : button.upType, button: button, clickState: 1)
        case let .click(button, count):
            if blocksPoint?(location) == true { return blocked() }
            let count = min(max(count, 1), 3)
            post(mouse: button.downType, button: button, clickState: count)
            post(mouse: button.upType, button: button, clickState: count)
        case let .scroll(dx, dy):
            if blocksPoint?(location) == true { return blocked() }
            // Values come from the network: out-of-range doubles would trap in Int32(_:).
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                wheel1: Self.wheel(dy), wheel2: Self.wheel(dx), wheel3: 0)
            event?.post(tap: .cghidEventTap)
        case let .key(code, isDown, modifiers):
            if isDown, blocksKeys?() == true { return blocked() }
            if !isDown, !pressedKeys.contains(code) { return }
            if isDown { pressedKeys.insert(code) } else { pressedKeys.remove(code) }
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
            event?.flags = modifiers.cgFlags
            event?.post(tap: .cghidEventTap)
        case let .text(text):
            if blocksKeys?() == true { return blocked() }
            type(text)
        case .displays, .selectDisplay, .cursorPosition, .notice, .info, .textFocus, .wakeInfo, .screenLocked, .clipboard, .videoLimits:
            break
        }
    }

    private func blocked() {
        onBlocked?()
    }

    /// Session end: nothing stays pressed on the Mac, e.g. after a dropped connection mid-drag.
    func releaseAll() {
        for button in pressedButtons {
            post(mouse: button.upType, button: button, clickState: 1)
        }
        pressedButtons = []
        pressedButton = nil
        for code in pressedKeys {
            CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
        }
        pressedKeys = []
    }

    static func wheel(_ delta: Double) -> Int32 {
        guard delta.isFinite else { return 0 }
        return Int32(min(max(delta, -10_000), 10_000).rounded())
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

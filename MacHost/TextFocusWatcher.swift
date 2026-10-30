import AppKit
import ApplicationServices

/// Tells whether the focused UI element on the Mac takes text input, via the
/// Accessibility API (the host already has that permission for input injection).
@MainActor
final class TextFocusWatcher {
    private let systemWide = AXUIElementCreateSystemWide()
    private var lastState: Bool?
    private var enhancedPIDs: Set<pid_t> = []

    private static let textRoles: Set<String> = [
        kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField",
    ]

    /// Returns the new state when it changed since the last call, else nil.
    func poll() -> Bool? {
        enableWebAccessibility()
        let editable = focusedElementIsEditable()
        guard editable != lastState else { return nil }
        lastState = editable
        return editable
    }

    func reset() {
        lastState = nil
    }

    private func focusedElementIsEditable() -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
        let element = value as! AXUIElement
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        if let role = role as? String, Self.textRoles.contains(role) { return true }
        // contenteditable areas in browsers report a settable text selection.
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable) == .success,
           settable.boolValue {
            var editable: CFTypeRef?
            AXUIElementCopyAttributeValue(element, "AXEditableAncestor" as CFString, &editable)
            return editable != nil
        }
        return false
    }

    /// Chrome and Electron apps only build their accessibility tree when asked to.
    private func enableWebAccessibility() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              !enhancedPIDs.contains(app.processIdentifier) else { return }
        enhancedPIDs.insert(app.processIdentifier)
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
}

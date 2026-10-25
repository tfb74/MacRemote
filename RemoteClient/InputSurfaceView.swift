import AVFoundation
import MacRemoteKit
import SwiftUI
import UIKit

/// Transparent view over the video that turns touches and key presses into Mac input.
///
/// Gestures: tap = click, two-finger tap = right click, pan = move cursor,
/// two-finger pan = scroll, long press + move = drag.
final class InputSurfaceView: UIView {
    weak var controller: SessionController?
    let keyInput = KeyInputView()

    private var lastPan = CGPoint.zero
    private var lastScroll = CGPoint.zero
    private var lastDrag = CGPoint.zero
    private var pinchStartZoom: CGFloat = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true

        addSubview(keyInput)
        keyInput.surface = self

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap))
        twoFingerTap.numberOfTouchesRequired = 2
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        let drag = UILongPressGestureRecognizer(target: self, action: #selector(handleDrag))
        drag.minimumPressDuration = 0.35
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))
        [tap, twoFingerTap, pan, scroll, drag, pinch].forEach(addGestureRecognizer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Where the video is drawn (aspect fit), so touches map onto the Mac screen.
    private var contentRect: CGRect {
        let ratio = controller?.activeDisplay?.aspectRatio ?? 16.0 / 9.0
        return AVMakeRect(aspectRatio: CGSize(width: ratio, height: 1), insideRect: bounds)
    }

    private func normalized(_ point: CGPoint) -> CGPoint {
        let rect = contentRect
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }

    /// Converts a finger movement into a relative cursor movement.
    private func trackpadDelta(_ delta: CGPoint) -> CGPoint {
        let rect = contentRect
        let speed: CGFloat = 1.2
        return CGPoint(x: delta.x / rect.width * speed, y: delta.y / rect.height * speed)
    }

    // MARK: Gestures

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard let controller else { return }
        if controller.mode == .direct {
            controller.moveCursor(to: normalized(gesture.location(in: self)))
        }
        controller.click(.left)
    }

    @objc private func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
        guard let controller else { return }
        if controller.mode == .direct {
            controller.moveCursor(to: normalized(gesture.location(in: self)))
        }
        controller.click(.right)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let controller else { return }
        let translation = gesture.translation(in: self)
        if gesture.state == .began { lastPan = .zero }
        switch controller.mode {
        case .trackpad:
            controller.moveCursor(by: trackpadDelta(CGPoint(x: translation.x - lastPan.x, y: translation.y - lastPan.y)))
        case .direct:
            controller.moveCursor(to: normalized(gesture.location(in: self)))
        }
        lastPan = translation
    }

    @objc private func handleScroll(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        if gesture.state == .began { lastScroll = .zero }
        // Natural scrolling, like on a Mac trackpad.
        controller?.scroll(dx: (translation.x - lastScroll.x) * 2, dy: (translation.y - lastScroll.y) * 2)
        lastScroll = translation
    }

    /// Zooms the local view only; nothing is sent to the Mac. Touch locations are in this
    /// view's own (untransformed) coordinates, so the mapping to the Mac stays correct.
    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard let controller else { return }
        if gesture.state == .began { pinchStartZoom = controller.zoom }
        controller.setZoom(pinchStartZoom * gesture.scale, focus: normalized(gesture.location(in: self)))
    }

    @objc private func handleDrag(_ gesture: UILongPressGestureRecognizer) {
        guard let controller else { return }
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            if controller.mode == .direct { controller.moveCursor(to: normalized(location)) }
            lastDrag = location
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            controller.setButton(.left, down: true)
        case .changed:
            if controller.mode == .direct {
                controller.moveCursor(to: normalized(location))
            } else {
                controller.moveCursor(by: trackpadDelta(CGPoint(x: location.x - lastDrag.x, y: location.y - lastDrag.y)))
            }
            lastDrag = location
        case .ended, .cancelled, .failed:
            controller.setButton(.left, down: false)
        default:
            break
        }
    }

    // MARK: Hardware keyboard

    override var canBecomeFirstResponder: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handle(presses, isDown: true) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handle(presses, isDown: false) { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handle(presses, isDown: false) { super.pressesCancelled(presses, with: event) }
    }

    /// Forwards hardware key presses as positional Mac key codes. Returns false if any press was not handled.
    func handle(_ presses: Set<UIPress>, isDown: Bool) -> Bool {
        guard let controller else { return false }
        var handledAll = true
        for press in presses {
            guard let key = press.key, let code = MacKeyCode.fromHIDUsage(key.keyCode.rawValue) else {
                handledAll = false
                continue
            }
            controller.sendKey(code, isDown: isDown, modifiers: KeyModifiers(key.modifierFlags))
        }
        return handledAll
    }
}

/// Invisible text input that brings up the software keyboard.
final class KeyInputView: UIView, UIKeyInput {
    weak var surface: InputSurfaceView?

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }

    func insertText(_ text: String) {
        surface?.controller?.typeText(text)
    }

    func deleteBackward() {
        surface?.controller?.sendKey(MacKeyCode.delete)
    }

    // Hardware keys go out as key codes, not as inserted text.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if surface?.handle(presses, isDown: true) != true { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if surface?.handle(presses, isDown: false) != true { super.pressesEnded(presses, with: event) }
    }
}

private extension KeyModifiers {
    init(_ flags: UIKeyModifierFlags) {
        var modifiers: KeyModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.alternate) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        self = modifiers
    }
}

struct InputSurface: UIViewRepresentable {
    let controller: SessionController
    let isKeyboardVisible: Bool

    func makeUIView(context: Context) -> InputSurfaceView {
        let view = InputSurfaceView()
        view.controller = controller
        return view
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var keyboardVisible: Bool?
    }

    func updateUIView(_ view: InputSurfaceView, context: Context) {
        view.controller = controller
        // Zoom updates re-render often; only touch the first responder when it actually changes.
        guard context.coordinator.keyboardVisible != isKeyboardVisible else { return }
        context.coordinator.keyboardVisible = isKeyboardVisible
        // Defer until the view is in a window; first responder changes are ignored before that.
        DispatchQueue.main.async {
            if isKeyboardVisible {
                view.keyInput.becomeFirstResponder()
            } else if !view.isFirstResponder {
                view.becomeFirstResponder()
            }
        }
    }
}

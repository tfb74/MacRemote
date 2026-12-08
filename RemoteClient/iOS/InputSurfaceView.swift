import MacRemoteKit
import SwiftUI
import UIKit

/// Transparent view over the video that turns touches and key presses into Mac input.
///
/// Gestures: tap = click, two-finger tap = right click, pan = move cursor,
/// two-finger pan = scroll, long press + move = drag.
/// Apple Pencil: always absolute – hover moves, tap clicks, stroke drags, double tap /
/// squeeze = right click. While the pencil is near the screen, finger and palm touches
/// are ignored.
final class InputSurfaceView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    weak var controller: SessionController?
    let keyInput = KeyInputView()

    private var lastPan = CGPoint.zero
    private var lastScroll = CGPoint.zero
    private var lastDrag = CGPoint.zero
    /// Long press held still for 2 s → ask for the keyboard (text field on the Mac).
    private var holdStart = CGPoint.zero
    private var holdTimer: DispatchWorkItem?
    private var holdArmed = false
    private var pinchStartZoom: CGFloat = 1
    private var pinchStartScale: CGFloat = 1
    /// Normalized Mac point under the fingers when the zoom started; it stays under them.
    private var pinchAnchor = CGPoint.zero
    /// A finger was lifted mid-pinch; restart from the new centroid once both are down.
    private var pinchNeedsRebase = false
    /// Two fingers either scroll the Mac or zoom the view, decided once per gesture.
    private enum TwoFingerIntent { case undecided, scroll, zoom }
    private var twoFingerIntent = TwoFingerIntent.undecided
    private weak var scrollGesture: UIPanGestureRecognizer?
    private weak var pinchGesture: UIPinchGestureRecognizer?
    /// Finger touches are ignored until then (palm rejection while writing).
    private var pencilActiveUntil = Date.distantPast
    /// Set once the pencil was used; with „Nur Pencil“ in the iPad settings single
    /// fingers then no longer point, they only scroll and zoom.
    private var pencilUsed = false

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
        let fingerGestures = [tap, twoFingerTap, pan, scroll, drag, pinch]
        for gesture in fingerGestures {
            gesture.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
            gesture.delegate = self
        }
        oneFingerGestures = [tap, pan, drag]
        scrollGesture = scroll
        pinchGesture = pinch
        fingerGestures.forEach(addGestureRecognizer)

        let pencil = [UITouch.TouchType.pencil.rawValue as NSNumber]
        let pencilTap = UITapGestureRecognizer(target: self, action: #selector(handlePencilTap))
        pencilTap.allowedTouchTypes = pencil
        let pencilStroke = UIPanGestureRecognizer(target: self, action: #selector(handlePencilStroke))
        pencilStroke.allowedTouchTypes = pencil
        pencilStroke.maximumNumberOfTouches = 1
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover))
        [pencilTap, pencilStroke, hover].forEach(addGestureRecognizer)

        let interaction = UIPencilInteraction()
        interaction.delegate = self
        addInteraction(interaction)
    }

    private var oneFingerGestures: [UIGestureRecognizer] = []

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// This view is not zoomed: a touch (screen point) maps through the controller's
    /// viewport onto the Mac screen.
    private func normalized(_ point: CGPoint) -> CGPoint {
        controller?.normalized(screenPoint: point, in: bounds.size) ?? .zero
    }

    private var zoom: CGFloat { controller?.zoom ?? 1 }

    /// Converts a finger movement into a relative cursor movement; zoomed in, the same
    /// finger movement covers less of the Mac screen.
    private func trackpadDelta(_ delta: CGPoint) -> CGPoint {
        guard let rect = controller?.contentRect(in: bounds.size) else { return .zero }
        let speed: CGFloat = 1.2 / zoom
        return CGPoint(x: delta.x / rect.width * speed, y: delta.y / rect.height * speed)
    }

    // MARK: Pinch vs. scroll

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Both watch the same two fingers; the first clear movement decides (`twoFingerIntent`).
        let pair: Set<UIGestureRecognizer?> = [scrollGesture, pinchGesture]
        return pair.contains(gestureRecognizer) && pair.contains(other)
    }

    // MARK: Palm rejection

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard touch.type == .direct else { return true }
        if Date() < pencilActiveUntil { return false }
        if pencilUsed {
            // A resting hand is a large contact; a fingertip is not.
            if touch.majorRadius > 30 { return false }
            if UIPencilInteraction.prefersPencilOnlyDrawing, oneFingerGestures.contains(gestureRecognizer) { return false }
        }
        return true
    }

    private func notePencil(holdFor seconds: TimeInterval = 0.8) {
        pencilUsed = true
        pencilActiveUntil = Date().addingTimeInterval(seconds)
        // Cancel finger gestures the palm may already have started.
        for gesture in gestureRecognizers ?? [] where gesture.allowedTouchTypes == [UITouch.TouchType.direct.rawValue as NSNumber] {
            if gesture.state == .began || gesture.state == .changed {
                gesture.isEnabled = false
                gesture.isEnabled = true
            }
        }
    }

    // MARK: Pencil

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        guard let controller, gesture.state == .began || gesture.state == .changed else { return }
        // Pencil hover (iPad Pro M2 and later) or a connected mouse/trackpad pointer.
        if gesture.zOffset > 0 { notePencil() }
        controller.moveCursor(to: normalized(gesture.location(in: self)))
    }

    @objc private func handlePencilTap(_ gesture: UITapGestureRecognizer) {
        guard let controller else { return }
        notePencil()
        controller.moveCursor(to: normalized(gesture.location(in: self)))
        controller.click(.left)
    }

    /// A pencil stroke is a drag with the left button held, starting where the tip touched.
    @objc private func handlePencilStroke(_ gesture: UIPanGestureRecognizer) {
        guard let controller else { return }
        notePencil()
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            let translation = gesture.translation(in: self)
            controller.moveCursor(to: normalized(CGPoint(x: location.x - translation.x, y: location.y - translation.y)))
            controller.setButton(.left, down: true)
            controller.moveCursor(to: normalized(location))
        case .changed:
            controller.moveCursor(to: normalized(location))
        case .ended, .cancelled, .failed:
            controller.moveCursor(to: normalized(location))
            controller.setButton(.left, down: false)
        default:
            break
        }
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        controller?.click(.right)
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        if squeeze.phase == .ended { controller?.click(.right) }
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
        switch gesture.state {
        case .began:
            if pinchGesture?.state != .changed, pinchGesture?.state != .began { twoFingerIntent = .undecided }
            lastScroll = .zero
        case .changed:
            break
        default:
            return
        }
        if twoFingerIntent == .undecided, hypot(translation.x, translation.y) > 14 {
            twoFingerIntent = .scroll
            // Direct mode: scroll the window under the fingers. Move the cursor once to where
            // the two fingers first touched (centroid), not along with them while scrolling.
            if let controller, controller.mode == .direct {
                let location = gesture.location(in: self)
                controller.moveCursor(to: normalized(CGPoint(x: location.x - translation.x, y: location.y - translation.y)))
            }
        }
        // Held back until decided; the first scroll then catches up from zero.
        guard twoFingerIntent == .scroll else { return }
        // Natural scrolling, like on a Mac trackpad; zoomed in, the Mac content follows the fingers.
        let factor = 2 / zoom
        controller?.scroll(dx: (translation.x - lastScroll.x) * factor, dy: (translation.y - lastScroll.y) * factor)
        lastScroll = translation
    }

    /// Zooms the local view only; nothing is sent to the Mac. Like in Photos, the Mac point
    /// under the fingers stays under them, and moving the fingers pans the zoomed view.
    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard let controller else { return }
        switch gesture.state {
        case .began:
            if scrollGesture?.state != .changed, scrollGesture?.state != .began { twoFingerIntent = .undecided }
        case .changed:
            break
        default:
            return
        }
        // A lifted finger moves the centroid; wait for both again.
        guard gesture.numberOfTouches == 2 else {
            pinchNeedsRebase = true
            return
        }
        let location = gesture.location(in: self)
        if twoFingerIntent == .undecided, abs(log(gesture.scale)) > 0.06 {
            twoFingerIntent = .zoom
            pinchNeedsRebase = true
        }
        guard twoFingerIntent == .zoom else { return }
        if pinchNeedsRebase {
            pinchNeedsRebase = false
            rebasePinch(gesture)
        }
        controller.setZoom(pinchStartZoom * gesture.scale / pinchStartScale,
                           keeping: pinchAnchor, at: location, in: bounds.size)
    }

    /// Starts the zoom from the current state, so it continues without a jump.
    private func rebasePinch(_ gesture: UIPinchGestureRecognizer) {
        guard let controller else { return }
        pinchStartZoom = controller.zoom
        pinchStartScale = gesture.scale
        pinchAnchor = normalized(gesture.location(in: self))
    }

    @objc private func handleDrag(_ gesture: UILongPressGestureRecognizer) {
        guard let controller else { return }
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            if controller.mode == .direct { controller.moveCursor(to: normalized(location)) }
            lastDrag = location
            holdStart = location
            holdArmed = false
            let timer = DispatchWorkItem { [weak self] in
                self?.holdArmed = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            holdTimer = timer
            // The press began after 0.35 s; arm the keyboard at 2 s in total.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.65, execute: timer)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            controller.setButton(.left, down: true)
        case .changed:
            if hypot(location.x - holdStart.x, location.y - holdStart.y) > 12 {
                holdTimer?.cancel()
                holdArmed = false
            }
            if controller.mode == .direct {
                controller.moveCursor(to: normalized(location))
            } else {
                controller.moveCursor(by: trackpadDelta(CGPoint(x: location.x - lastDrag.x, y: location.y - lastDrag.y)))
            }
            lastDrag = location
        case .ended, .cancelled, .failed:
            holdTimer?.cancel()
            controller.setButton(.left, down: false)
            if holdArmed, gesture.state == .ended { controller.requestKeyboardForTextField() }
            holdArmed = false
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

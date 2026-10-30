import AppKit
import MacRemoteKit
import SwiftUI

/// Black windows over every screen while a session runs (D24): people at the Mac see that it is
/// being controlled, not what is done. Left out of the screen capture, so the iPad sees the
/// desktop as usual. Purely visual: mouse events pass through to the apps below.
@MainActor
final class PrivacyCurtain {
    private var windows: [NSWindow] = []

    var windowIDs: Set<CGWindowID> { Set(windows.map { CGWindowID($0.windowNumber) }) }
    var isShown: Bool { !windows.isEmpty }

    func show() {
        hide()
        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: CurtainView())
            window.backgroundColor = .black
            window.isOpaque = true
            window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
            window.ignoresMouseEvents = true
            window.sharingType = .none
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.setFrame(screen.frame, display: false)
            window.orderFrontRegardless()
            windows.append(window)
        }
    }

    func hide() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }

    private struct CurtainView: View {
        var body: some View {
            VStack(spacing: 12) {
                Image(systemName: "lock.display").font(.system(size: 44))
                Text("This Mac is being controlled remotely.")
                    .font(.title2.weight(.semibold))
                Text("The screen is covered for privacy. “Disconnect” at the top right ends the session.")
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.white.opacity(0.55))
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        }
    }
}

/// Brightness of the built-in display via the private DisplayServices framework (the host is
/// distributed outside the Mac App Store, D3). External displays are left alone.
@MainActor
final class DisplayDimmer {
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let get: GetBrightness?
    private let set: SetBrightness?
    /// Brightness before dimming, per display; empty when not dimmed.
    private var saved: [CGDirectDisplayID: Float] = [:]

    var isDimmed: Bool { !saved.isEmpty }

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        get = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetBrightness.self) }
        set = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetBrightness.self) }
    }

    func dimToMinimum() {
        guard !isDimmed, let get, let set else { return }
        for display in Self.builtInDisplays() {
            var value: Float = 0
            guard get(display, &value) == 0 else { continue }
            saved[display] = value
            _ = set(display, 0)
        }
        if isDimmed { Log.session.info("Display dimmed") }
    }

    func restore() {
        guard isDimmed, let set else { return }
        for (display, value) in saved { _ = set(display, value) }
        saved = [:]
        Log.session.info("Display brightness restored")
    }

    private static func builtInDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)
        return displays.filter { CGDisplayIsBuiltin($0) != 0 }
    }
}

/// Tells local input (someone at the Mac) apart from what the iPad injects, which carries
/// `InputInjector.remoteMarker` in its event source user data.
@MainActor
final class LocalInputWatcher {
    private(set) var lastLocalInput = Date()
    var onLocalInput: (() -> Void)?
    private var monitors: [Any] = []

    private static let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown,
                                                         .leftMouseDragged, .scrollWheel, .keyDown]

    func start() {
        stop()
        lastLocalInput = Date()
        if let global = NSEvent.addGlobalMonitorForEvents(matching: Self.events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: Self.events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) { monitors.append(local) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func handle(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != InputInjector.remoteMarker else { return }
        lastLocalInput = Date()
        onLocalInput?()
    }
}

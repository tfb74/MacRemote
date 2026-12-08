import AppKit
import MacRemoteKit
import SwiftUI
import UniformTypeIdentifiers
import WebRTC

/// The session screen of this platform, pushed from the host list.
typealias SessionScreen = MacSessionView

/// A session in the Mac client: the picture fills the window, mouse and keyboard go to the host.
struct MacSessionView: View {
    @StateObject private var controller: SessionController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @State private var picksFiles = false
    @State private var clipboardWatcher = ClipboardWatcher()

    init(target: SessionTarget, relay: RelayMailbox) {
        _controller = StateObject(wrappedValue: SessionController(target: target, relay: relay))
    }

    var body: some View {
        ZStack {
            Color.black
            GeometryReader { geometry in
                let content = controller.contentRect(in: geometry.size)
                ZStack(alignment: .topLeading) {
                    // The Metal view stretches; the frame keeps the host's aspect ratio, and the
                    // input view maps through the same rectangle.
                    MacVideoView(track: controller.videoTrack)
                        .frame(width: content.width, height: content.height)
                        .offset(x: content.minX, y: content.minY)
                    if controller.status == .connected {
                        MacInputView(controller: controller)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .onAppear { controller.setScreenLongEdge(max(geometry.size.width, geometry.size.height) * displayScale) }
                .onChange(of: geometry.size) { _, size in
                    controller.setScreenLongEdge(max(size.width, size.height) * displayScale)
                }
            }
            SessionStatusOverlay(controller: controller) { dismiss() }
        }
        .frame(minWidth: 640, minHeight: 400)
        .navigationTitle(controller.target.name)
        .toolbar { toolbar }
        .overlay(alignment: .bottomTrailing) {
            if let transfer = controller.transfer {
                HStack(spacing: 10) {
                    Image(systemName: transfer.direction == .incoming ? "arrow.down.doc" : "arrow.up.doc")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(transfer.name).font(.caption).lineLimit(1)
                        ProgressView(value: transfer.fraction).frame(width: 160)
                    }
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding()
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = controller.notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .padding(12)
                    .background(.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.white)
                    .padding()
                    .onTapGesture { controller.notice = nil }
            } else if let info = controller.info {
                Label(info, systemImage: "checkmark.circle.fill")
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                    .onTapGesture { controller.info = nil }
            } else if controller.isMacLocked, controller.status == .connected {
                Label("Mac locked – enter password, then Return", systemImage: "lock.fill")
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
            }
        }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { controller.sendFiles(urls) }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard controller.status == .connected else { return false }
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { controller.sendFiles([url]) }
                }
            }
            return true
        }
        .onAppear(perform: controller.start)
        .onDisappear {
            clipboardWatcher.stop()
            controller.disconnect()
        }
        .onChange(of: controller.status) { _, status in
            if status == .connected {
                clipboardWatcher.start(controller: controller)
            } else {
                clipboardWatcher.stop()
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if controller.displays.count > 1 {
                Menu {
                    ForEach(controller.displays) { display in
                        Button {
                            controller.selectDisplay(display.id)
                        } label: {
                            if display.id == controller.activeDisplayID {
                                Label(display.name, systemImage: "checkmark")
                            } else {
                                Text(display.name)
                            }
                        }
                    }
                } label: {
                    Label("Display", systemImage: "display.2")
                }
            }
            Menu {
                ForEach(KeyCombo.combos(for: controller.hostPlatform)) { combo in
                    Button { combo.press(on: controller) } label: { Text(combo.title) }
                }
            } label: {
                Label("Keys", systemImage: "command")
            }
            .disabled(controller.status != .connected)
            Button { picksFiles = true } label: {
                Label("Send file", systemImage: "doc.badge.arrow.up")
            }
            .disabled(controller.status != .connected)
            Button { dismiss() } label: {
                Label("Disconnect", systemImage: "xmark.circle")
            }
        }
    }
}

/// Shortcuts the local Mac would take for itself (⌘-Tab, ⌘-Space) or that are awkward to type.
/// Written in Apple terms; `SessionController.sendKey` swaps ⌘ ↔ ⌃ for a Windows host (D32).
struct KeyCombo: Identifiable {
    let id: String
    let title: LocalizedStringResource
    let keys: [UInt16]

    static func combos(for platform: HostPlatform) -> [KeyCombo] {
        if platform.usesControlForShortcuts {
            return [
                KeyCombo(id: "altTab", title: "Alt Tab", keys: [MacKeyCode.option, MacKeyCode.tab]),
                KeyCombo(id: "start", title: "Start menu (Win)", keys: [MacKeyCode.control]),
                KeyCombo(id: "taskManager", title: "Task Manager (Ctrl+Shift+Esc)", keys: [MacKeyCode.command, MacKeyCode.shift, MacKeyCode.escape]),
                KeyCombo(id: "winLock", title: "Lock screen (Win+L)", keys: [MacKeyCode.control, 37]),
            ]
        }
        return [
            KeyCombo(id: "cmdTab", title: "⌘ Tab", keys: [MacKeyCode.command, MacKeyCode.tab]),
            KeyCombo(id: "cmdSpace", title: "⌘ Space", keys: [MacKeyCode.command, MacKeyCode.space]),
            KeyCombo(id: "missionControl", title: "Mission Control", keys: [MacKeyCode.control, MacKeyCode.upArrow]),
            KeyCombo(id: "lock", title: "Lock screen (⌃⌘Q)", keys: [MacKeyCode.control, MacKeyCode.command, 12]),
        ]
    }

    /// Presses the keys in order and releases them in reverse, with the modifiers held so far.
    @MainActor
    func press(on controller: SessionController) {
        var held: KeyModifiers = []
        for key in keys {
            held.formUnion(MacKeyModifier.flag(for: key))
            controller.sendKey(key, isDown: true, modifiers: held)
        }
        for key in keys.reversed() {
            held.subtract(MacKeyModifier.flag(for: key))
            controller.sendKey(key, isDown: false, modifiers: held)
        }
    }
}

enum MacKeyModifier {
    /// The modifier a modifier key stands for; empty for other keys.
    static func flag(for code: UInt16) -> KeyModifiers {
        switch code {
        case MacKeyCode.command, MacKeyCode.rightCommand: return .command
        case MacKeyCode.shift, 60: return .shift
        case MacKeyCode.option, 61: return .option
        case MacKeyCode.control, MacKeyCode.rightControl: return .control
        default: return []
        }
    }

    static func modifiers(_ flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var result: KeyModifiers = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        return result
    }
}

/// Sends what is copied on this Mac to the host while the session runs (like the Windows client).
/// Content that came from the host is skipped, so it does not bounce back.
@MainActor
final class ClipboardWatcher {
    private var timer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount

    func start(controller: SessionController) {
        stop()
        lastChangeCount = NSPasteboard.general.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self, weak controller] _ in
            MainActor.assumeIsolated {
                guard let self, let controller, NSApp.isActive else { return }
                self.poll(controller)
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll(_ controller: SessionController) {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        guard pasteboard.changeCount != ClientPlatform.ownChangeCount else { return }
        if let png = pasteboard.data(forType: .png)
            ?? pasteboard.data(forType: .tiff).flatMap(NSImage.init(data:)).flatMap(ClientPlatform.pngData) {
            controller.sendClipboardImage(png)
        } else if let text = pasteboard.string(forType: .string) {
            controller.sendClipboard(text)
        }
    }
}

struct MacVideoView: NSViewRepresentable {
    let track: RTCVideoTrack?

    func makeNSView(context: Context) -> RTCMTLNSVideoView {
        let view = RTCMTLNSVideoView(frame: .zero)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        return view
    }

    func updateNSView(_ view: RTCMTLNSVideoView, context: Context) {
        guard context.coordinator.track !== track else { return }
        context.coordinator.track?.remove(view)
        track?.add(view)
        context.coordinator.track = track
    }

    static func dismantleNSView(_ view: RTCMTLNSVideoView, coordinator: Coordinator) {
        coordinator.track?.remove(view)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var track: RTCVideoTrack?
    }
}

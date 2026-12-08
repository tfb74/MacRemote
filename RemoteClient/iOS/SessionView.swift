import MacRemoteKit
import SwiftUI
import WebRTC

struct SessionView: View {
    @StateObject private var controller: SessionController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @State private var picksFiles = false
    @State private var showsHelp = false
    @State private var showsTopBar = false
    @State private var showsKeysBar = false

    init(target: SessionTarget, relay: RelayMailbox) {
        _controller = StateObject(wrappedValue: SessionController(target: target, relay: relay))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    RemoteVideoView(track: controller.videoTrack, isRendering: !controller.isInBackground)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .scaleEffect(controller.zoom, anchor: .topLeading)
                        .offset(controller.viewportOffset(in: geometry.size))
                    // Not zoomed itself: touches arrive in screen coordinates and the surface maps
                    // them through the controller's viewport, so pinch anchoring stays exact.
                    // Only while connected: it grabs first responder, which would steal
                    // the focus from the code field.
                    if controller.status == .connected {
                        InputSurface(controller: controller, isKeyboardVisible: controller.isKeyboardVisible)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .onAppear { controller.setScreenLongEdge(max(geometry.size.width, geometry.size.height) * displayScale) }
                .onChange(of: geometry.size) { _, size in
                    controller.setScreenLongEdge(max(size.width, size.height) * displayScale)
                }
            }
            .clipped()
            // Full screen: the bars float over the picture instead of taking space.
            .ignoresSafeArea(.container)
            SessionStatusOverlay(controller: controller) { dismiss() }
        }
        .sheet(isPresented: $showsHelp) { GestureHelpView() }
        .onChange(of: controller.status) { _, status in
            // First successful session: explain the gestures once.
            if status == .connected, !UserDefaults.standard.bool(forKey: GestureHelpView.seenKey) {
                showsHelp = true
            }
        }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { controller.sendFiles(urls) }
        }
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
            if let info = controller.info, controller.notice == nil {
                Label(info, systemImage: "checkmark.circle.fill")
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                    .onTapGesture { controller.info = nil }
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
            }
        }
        .overlay(alignment: .bottom) {
            if controller.isMacLocked, controller.status == .connected {
                // Side by side when it fits, stacked on narrow screens (longer languages).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { lockBannerContent }
                    VStack(spacing: 8) { lockBannerContent }
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
        }
        .overlay(alignment: .topLeading) {
            if controller.showsStats, controller.status == .connected {
                StatsOverlay(stats: controller.stats, profile: controller.energyDecision.summary).padding(8)
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 4) {
                // Before the session is up the bar stays open: it holds the back button.
                if showsTopBar || controller.status != .connected {
                    topBar.transition(.move(edge: .top).combined(with: .opacity))
                }
                if controller.status == .connected {
                    BarHandle(edge: .top, isOpen: $showsTopBar)
                }
            }
            .padding(.top, 4)
        }
        .overlay(alignment: .bottom) {
            if controller.status == .connected {
                VStack(spacing: 4) {
                    BarHandle(edge: .bottom, isOpen: $showsKeysBar)
                    if showsKeysBar {
                        SpecialKeysBar(controller: controller)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.bottom, 4)
            }
        }
        .animation(.snappy(duration: 0.2), value: showsTopBar)
        .animation(.snappy(duration: 0.2), value: showsKeysBar)
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear(perform: controller.start)
        .onDisappear(perform: controller.disconnect)
        .onChange(of: scenePhase) { _, phase in
            // .inactive (Control Center, app switcher) keeps the picture: it may still be visible.
            switch phase {
            case .background:
                controller.setBackground(true)
            case .active:
                controller.setBackground(false)
                controller.resumeIfNeeded()
            default:
                break
            }
        }
    }

    @ViewBuilder
    private var lockBannerContent: some View {
        Label("Mac locked – enter password, then Return", systemImage: "lock.fill")
            .fixedSize(horizontal: false, vertical: true)
        if !controller.isKeyboardVisible {
            Button("Keyboard") { controller.isKeyboardVisible = true }
                .buttonStyle(.borderedProminent)
        }
    }

    /// Back button, name and actions; floats translucent over the picture.
    private var topBar: some View {
        HStack(spacing: 14) {
            Button { dismiss() } label: { Image(systemName: "chevron.left") }
            Label {
                Text(controller.target.name)
            } icon: {
                Image(systemName: controller.target.route.isCloud ? "icloud" : "wifi")
            }
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 8)
            if controller.zoom > 1 {
                Button(action: controller.resetZoom) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                }
            }
            Button {
                controller.setStatsVisible(!controller.showsStats)
            } label: {
                Image(systemName: controller.showsStats ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.33percent")
            }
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
                    Image(systemName: "display.2")
                }
            }
            Button { showsHelp = true } label: { Image(systemName: "questionmark.circle") }
            Button { picksFiles = true } label: { Image(systemName: "doc.badge.arrow.up") }
                .disabled(controller.status != .connected)
            // PasteButton reads the clipboard without iOS asking for permission each time.
            PasteButton(supportedContentTypes: [.image, .plainText]) { providers in
                controller.sendClipboard(providers)
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .disabled(controller.status != .connected)
            Menu {
                Picker("Input", selection: $controller.mode) {
                    ForEach(InputMode.allCases) { mode in
                        Label { Text(mode.title) } icon: { Image(systemName: mode.icon) }.tag(mode)
                    }
                }
            } label: {
                Image(systemName: controller.mode.icon)
            }
            Menu {
                Picker("Picture", selection: $controller.energyMode) {
                    ForEach(EnergyMode.allCases) { mode in
                        Label { Text(mode.title) } icon: { Image(systemName: mode.icon) }.tag(mode)
                    }
                }
                if controller.energyMode == .automatic {
                    Text("Currently: \(controller.energyDecision.summary)")
                }
            } label: {
                Image(systemName: controller.energyDecision.usesSaver ? "leaf.fill" : "leaf")
            }
            Button {
                controller.isKeyboardVisible.toggle()
            } label: {
                Image(systemName: controller.isKeyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
            }
        }
        .font(.body)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial.opacity(0.85), in: Capsule())
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 12)
    }
}

/// A finger-wide grip in the middle of the top or bottom edge: tap or swipe toward the
/// center opens its bar, swipe back or tap again closes it.
private struct BarHandle: View {
    let edge: VerticalEdge
    @Binding var isOpen: Bool

    var body: some View {
        Capsule()
            .fill(.white.opacity(0.75))
            .frame(width: 36, height: 5)
            .frame(width: 64, height: 22)
            .background(.black.opacity(0.35), in: Capsule())
            .contentShape(Rectangle().inset(by: -8))
            .onTapGesture { isOpen.toggle() }
            .gesture(DragGesture(minimumDistance: 6).onEnded { value in
                let towardCenter = edge == .top ? value.translation.height > 0 : value.translation.height < 0
                isOpen = towardCenter
            })
            .accessibilityLabel(edge == .top ? Text("Top bar") : Text("Special keys"))
            .accessibilityAddTraits(.isButton)
    }
}

private struct StatsOverlay: View {
    let stats: ConnectionStats
    let profile: String

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
            GridRow {
                Text(verbatim: "RTT")
                Text(verbatim: format(stats.roundTripMs, fractionDigits: 0, unit: "ms"))
            }
            GridRow {
                Text(verbatim: "FPS")
                Text(verbatim: format(stats.framesPerSecond, fractionDigits: 0))
            }
            GridRow {
                Text("Rate", comment: "Stats overlay label: data rate.")
                Text(verbatim: format(stats.bitrateKbps.map { $0 / 1000 }, fractionDigits: 1, unit: "Mbit/s"))
            }
            GridRow {
                Text("Route", comment: "Stats overlay label: connection route (LAN, internet, relay).")
                routeName
            }
            GridRow {
                Text("Picture", comment: "Stats overlay label: picture profile (full / power saving).")
                Text(verbatim: profile)
            }
        }
        .font(.caption.monospaced())
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
    }

    private var routeName: Text {
        switch stats.route {
        case "host": return Text("Direct LAN")
        case "srflx", "prflx": return Text(verbatim: "Internet P2P")
        case "relay": return Text(verbatim: "Relay (TURN)")
        default: return Text(verbatim: "–")
        }
    }

    /// Locale-aware number (decimal comma in de/es) with an optional unit.
    private func format(_ value: Double?, fractionDigits: Int, unit: String? = nil) -> String {
        guard let value else { return "–" }
        let number = value.formatted(.number.precision(.fractionLength(fractionDigits)))
        return unit.map { "\(number) \($0)" } ?? number
    }
}

/// Keys the iOS software keyboard lacks. Modifiers are sticky for the next key.
private struct SpecialKeysBar: View {
    @ObservedObject var controller: SessionController

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                key("esc") { controller.sendKey(MacKeyCode.escape) }
                key("⇥") { controller.sendKey(MacKeyCode.tab) }
                if controller.hostPlatform.usesControlForShortcuts {
                    // Windows host: keys are swapped ⌘ ↔ ⌃ on the way (D32).
                    modifier(String(localized: "Ctrl", comment: "Label of the Windows Control key in the special keys bar."), .command)
                    modifier("Win", .control)
                    modifier("Alt", .option)
                    modifier("⇧", .shift)
                } else {
                    modifier("⌃", .control)
                    modifier("⌥", .option)
                    modifier("⇧", .shift)
                    modifier("⌘", .command)
                }
                key("←") { controller.sendKey(MacKeyCode.leftArrow) }
                key("↑") { controller.sendKey(MacKeyCode.upArrow) }
                key("↓") { controller.sendKey(MacKeyCode.downArrow) }
                key("→") { controller.sendKey(MacKeyCode.rightArrow) }
                key("⌦") { controller.sendKey(MacKeyCode.forwardDelete) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .controlSize(.small)
        .background(.ultraThinMaterial.opacity(0.85), in: Capsule())
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 12)
        .frame(maxWidth: 640)
    }

    private func key(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .font(.body.monospaced())
    }

    private func modifier(_ title: String, _ modifier: KeyModifiers) -> some View {
        let active = controller.stickyModifiers.contains(modifier)
        return Button(title) { controller.toggleSticky(modifier) }
            .buttonStyle(.bordered)
            .tint(active ? .accentColor : .secondary)
            .font(.body.monospaced())
    }
}

struct RemoteVideoView: UIViewRepresentable {
    let track: RTCVideoTrack?
    /// Off in the background: the Metal view stops drawing.
    var isRendering = true

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView()
        view.videoContentMode = .scaleAspectFit
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: RTCMTLVideoView, context: Context) {
        // Before the guard: the track stays the same when the app goes to the background.
        if view.isEnabled != isRendering { view.isEnabled = isRendering }
        guard context.coordinator.track !== track else { return }
        context.coordinator.track?.remove(view)
        track?.add(view)
        context.coordinator.track = track
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var track: RTCVideoTrack?
    }
}

extension EnergyMode {
    var title: LocalizedStringResource {
        switch self {
        case .automatic: return "Automatic"
        case .quality: return "Best quality"
        case .saver: return "Power saving"
        }
    }

    var icon: String {
        switch self {
        case .automatic: return "wand.and.stars"
        case .quality: return "sparkles.tv"
        case .saver: return "leaf"
        }
    }
}

extension EnergyDecision {
    /// Short description for the menu and the stats overlay (one format per reason).
    var summary: String {
        let profile = usesSaver ? String(localized: "Power saving")
            : String(localized: "Full", comment: "Picture profile: full quality (opposite of power saving).")
        switch reason {
        case .lowPowerMode: return String(localized: "\(profile) – Low Power Mode", comment: "Picture profile and reason; argument is the profile name.")
        case .thermal: return String(localized: "\(profile) – iPad warm", comment: "Picture profile and reason; argument is the profile name.")
        case .lowBattery: return String(localized: "\(profile) – battery low", comment: "Picture profile and reason; argument is the profile name.")
        case .expensiveNetwork: return String(localized: "\(profile) – mobile data", comment: "Picture profile and reason; argument is the profile name.")
        case .userChoice, .none: return profile
        }
    }
}

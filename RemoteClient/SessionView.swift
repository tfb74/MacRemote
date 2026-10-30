import AVFoundation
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
                ZStack {
                    RemoteVideoView(track: controller.videoTrack, isRendering: !controller.isInBackground)
                    // Only while connected: it grabs first responder, which would steal
                    // the focus from the code field.
                    if controller.status == .connected {
                        InputSurface(controller: controller, isKeyboardVisible: controller.isKeyboardVisible)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .scaleEffect(controller.zoom, anchor: .topLeading)
                .offset(viewportOffset(in: geometry.size))
                .onAppear { controller.setScreenLongEdge(max(geometry.size.width, geometry.size.height) * displayScale) }
                .onChange(of: geometry.size) { _, size in
                    controller.setScreenLongEdge(max(size.width, size.height) * displayScale)
                }
            }
            .clipped()
            // Full screen: the bars float over the picture instead of taking space.
            .ignoresSafeArea(.container)
            statusOverlay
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
                HStack(spacing: 12) {
                    Label("Mac gesperrt – Passwort eingeben, dann Return", systemImage: "lock.fill")
                    if !controller.isKeyboardVisible {
                        Button("Tastatur") { controller.isKeyboardVisible = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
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

    /// Shifts the zoomed content so `viewportFocus` is centered, without showing empty space.
    private func viewportOffset(in size: CGSize) -> CGSize {
        let zoom = controller.zoom
        guard zoom > 1 else { return .zero }
        let ratio = controller.activeDisplay?.aspectRatio ?? 16.0 / 9.0
        let content = AVMakeRect(aspectRatio: CGSize(width: ratio, height: 1), insideRect: CGRect(origin: .zero, size: size))
        let focus = CGPoint(x: content.minX + controller.viewportFocus.x * content.width,
                            y: content.minY + controller.viewportFocus.y * content.height)
        // Clamp against the video itself, not the view: letterbox bars must not scroll in.
        func offset(focus: CGFloat, contentMin: CGFloat, contentLength: CGFloat, viewLength: CGFloat) -> CGFloat {
            let scaledLength = contentLength * zoom
            guard scaledLength > viewLength else {
                return viewLength / 2 - (contentMin + contentLength / 2) * zoom
            }
            let wanted = viewLength / 2 - focus * zoom
            return min(max(wanted, viewLength - (contentMin + contentLength) * zoom), -contentMin * zoom)
        }
        return CGSize(width: offset(focus: focus.x, contentMin: content.minX, contentLength: content.width, viewLength: size.width),
                      height: offset(focus: focus.y, contentMin: content.minY, contentLength: content.height, viewLength: size.height))
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch controller.status {
        case .connected:
            if controller.videoTrack == nil { ProgressView().tint(.white) }
        case .connecting:
            StatusCard(icon: "hourglass", text: "Verbinde …", showsProgress: true)
        case .waitingForApproval:
            StatusCard(icon: "lock.shield", text: "Bitte die Verbindung am Mac bestätigen.", showsProgress: true)
        case let .comparing(code):
            VStack(spacing: 12) {
                Image(systemName: "link.badge.plus").font(.largeTitle)
                Text(code).font(.system(size: 44, weight: .semibold, design: .monospaced))
                if controller.hasConfirmedComparison {
                    Text("Jetzt am Mac bestätigen, dass dort dieselbe Zahl steht.").multilineTextAlignment(.center)
                    ProgressView()
                } else {
                    Text("Steht am Mac genau dieselbe Zahl? Nur dann bestätigen.").multilineTextAlignment(.center)
                    HStack {
                        Button("Abbrechen", role: .cancel) { controller.confirmComparison(false) }
                            .buttonStyle(.bordered)
                        Button("Stimmt überein") { controller.confirmComparison(true) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        case let .needsCode(message):
            CodeEntryCard(message: message, isPairing: controller.target.needsPairing,
                          onSubmit: controller.submit(code:), onSkip: controller.connectWithoutCode)
        case let .reconnecting(attempt):
            StatusCard(icon: "arrow.triangle.2.circlepath", text: "Verbindung unterbrochen – neuer Versuch (\(attempt)) …", showsProgress: true)
        case let .ended(reason):
            VStack(spacing: 16) {
                StatusCard(icon: "xmark.circle", text: reason, showsProgress: false)
                Button("Zurück") { dismiss() }.buttonStyle(.borderedProminent)
            }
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
                Picker("Eingabe", selection: $controller.mode) {
                    ForEach(InputMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.icon).tag(mode)
                    }
                }
            } label: {
                Image(systemName: controller.mode.icon)
            }
            Menu {
                Picker("Bild", selection: $controller.energyMode) {
                    ForEach(EnergyMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.icon).tag(mode)
                    }
                }
                if controller.energyMode == .automatic {
                    Text("Gerade: \(controller.energyDecision.summary)")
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
            .accessibilityLabel(edge == .top ? "Leiste oben" : "Sondertasten")
            .accessibilityAddTraits(.isButton)
    }
}

/// Asks for the authenticator code; iOS can fill it from the Passwords app.
private struct CodeEntryCard: View {
    let message: String?
    let isPairing: Bool
    let onSubmit: (String) -> Void
    /// Offered when the Mac may not need a code („Code bei jeder Verbindung“ off there); never for pairing.
    let onSkip: () -> Void
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.rotation").font(.largeTitle)
            Text("Code aus deiner Authenticator-App").font(.headline)
            if isPairing {
                Text("Zum Koppeln mit diesem Mac. Danach bestätigst du hier und am Mac dieselbe Zahl.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let message {
                Text(message).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            TextField("000000", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.title.monospaced())
                .multilineTextAlignment(.center)
                .focused($focused)
                .onChange(of: code) { _, newValue in
                    if newValue.filter(\.isNumber).count == 6 { submit() }
                }
            Button("Verbinden", action: submit)
                .buttonStyle(.borderedProminent)
                .disabled(code.filter(\.isNumber).count != 6)
            if !isPairing {
                Button("Ohne Code versuchen", action: onSkip)
                    .font(.footnote)
            }
        }
        .padding(24)
        .frame(maxWidth: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onAppear { focused = true }
    }

    private func submit() {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { return }
        code = ""
        onSubmit(digits)
    }
}

private struct StatusCard: View {
    let icon: String
    let text: String
    let showsProgress: Bool

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.largeTitle)
            Text(text).multilineTextAlignment(.center)
            if showsProgress { ProgressView() }
        }
        .padding(24)
        .frame(maxWidth: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct StatsOverlay: View {
    let stats: ConnectionStats
    let profile: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("RTT  \(format(stats.roundTripMs, "%.0f ms"))")
            Text("FPS  \(format(stats.framesPerSecond, "%.0f"))")
            Text("Rate \(format(stats.bitrateKbps.map { $0 / 1000 }, "%.1f Mbit/s"))")
            Text("Weg  \(routeName)")
            Text("Bild \(profile)")
        }
        .font(.caption.monospaced())
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
    }

    private var routeName: String {
        switch stats.route {
        case "host": return "LAN direkt"
        case "srflx", "prflx": return "Internet P2P"
        case "relay": return "Relay (TURN)"
        default: return "–"
        }
    }

    private func format(_ value: Double?, _ pattern: String) -> String {
        value.map { String(format: pattern, $0) } ?? "–"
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
                modifier("⌃", .control)
                modifier("⌥", .option)
                modifier("⇧", .shift)
                modifier("⌘", .command)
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
    var title: String {
        switch self {
        case .automatic: return "Automatisch"
        case .quality: return "Beste Qualität"
        case .saver: return "Energiesparen"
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
    /// Short German description for the menu and the stats overlay.
    var summary: String {
        let profile = usesSaver ? "Energiesparen" : "Voll"
        switch reason {
        case .lowPowerMode: return "\(profile) – Stromsparmodus"
        case .thermal: return "\(profile) – iPad warm"
        case .lowBattery: return "\(profile) – Akku niedrig"
        case .expensiveNetwork: return "\(profile) – Mobile Daten"
        case .userChoice, .none: return profile
        }
    }
}

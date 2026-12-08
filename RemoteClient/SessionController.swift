import AVFoundation
import Foundation
import MacRemoteKit
import UIKit
import UniformTypeIdentifiers
import WebRTC

enum InputMode: String, CaseIterable, Identifiable {
    /// The screen acts like a MacBook trackpad; the cursor moves relatively.
    case trackpad
    /// The finger position is the cursor position.
    case direct

    var id: String { rawValue }
    var title: LocalizedStringResource { self == .trackpad ? "Trackpad" : "Direct" }
    var icon: String { self == .trackpad ? "rectangle.and.hand.point.up.left" : "hand.point.up.left" }
}

@MainActor
final class SessionController: ObservableObject {
    enum Status: Equatable {
        case connecting
        case waitingForApproval
        case connected
        case reconnecting(attempt: Int)
        /// The Mac wants the authenticator code; optional message from a failed attempt.
        case needsCode(String?)
        /// LAN pairing: both screens show this number; confirm here and on the Mac (D14, D20).
        case comparing(String)
        case ended(String)
    }

    private static let maxReconnectAttempts = 3

    @Published private(set) var status: Status = .connecting
    @Published private(set) var displays: [DisplayInfo] = []
    @Published private(set) var activeDisplayID: UInt32?
    @Published private(set) var videoTrack: RTCVideoTrack?
    /// The finger is the cursor by default; the choice is remembered across sessions.
    @Published var mode: InputMode = InputMode(rawValue: UserDefaults.standard.string(forKey: SessionController.modeKey) ?? "") ?? .direct {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    @Published var isKeyboardVisible = false {
        // Opened or closed by hand: focus changes on the Mac no longer close it.
        didSet { if isKeyboardVisible != oldValue, !changesKeyboardAutomatically { keyboardShownForTextField = false } }
    }
    private static let modeKey = "inputMode"
    private var keyboardShownForTextField = false
    private var changesKeyboardAutomatically = false
    private var macTextFocused = false
    private var keyboardRequestedUntil: Date?
    /// Modifiers tapped in the special-keys bar, applied to the next key.
    @Published var stickyModifiers: KeyModifiers = []

    /// Magnification of the remote screen (1 = fit).
    @Published private(set) var zoom: CGFloat = 1
    /// Normalized point the zoomed viewport is centered on.
    @Published private(set) var viewportFocus = CGPoint(x: 0.5, y: 0.5)
    @Published var showsStats = false
    /// Picture profile (D18); remembered across sessions.
    @Published var energyMode: EnergyMode = EnergyMode(rawValue: UserDefaults.standard.string(forKey: SessionController.energyKey) ?? "") ?? .automatic {
        didSet {
            UserDefaults.standard.set(energyMode.rawValue, forKey: Self.energyKey)
            updateVideoLimits()
        }
    }
    @Published private(set) var energyDecision = EnergyDecision(usesSaver: false, reason: .none)
    /// True while the app is in the background: video paused, nothing drawn.
    @Published private(set) var isInBackground = false
    /// The Mac shows its lock screen; a banner explains how to unlock.
    @Published private(set) var isMacLocked = false
    private static let energyKey = "energyMode"
    private let conditionsMonitor = DeviceConditionsMonitor()
    private var conditions = DeviceConditions()
    private var screenLongEdge = 2048
    private var sentLimits: VideoLimits?
    /// Message from the Mac, e.g. a failed screen capture.
    @Published var notice: String? {
        didSet { if notice != nil { info = nil } }
    }
    /// Neutral message, e.g. a received file; disappears by itself.
    @Published var info: String? {
        didSet {
            guard let info else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                if self?.info == info { self?.info = nil }
            }
        }
    }
    /// Running file transfer for the progress capsule.
    @Published private(set) var transfer: FileTransferProgress?

    /// Visible in the Files app under "On My iPad › MacRemote › MacRemote" (L6: fixed name; an old
    /// "Vom Mac" folder stays untouched).
    static let receivedFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MacRemote")
    @Published private(set) var stats = ConnectionStats()

    /// Cursor position, normalized to the active display.
    private(set) var cursor = CGPoint(x: 0.5, y: 0.5)
    private var statsTimer: Timer?

    let target: SessionTarget
    private let relay: RelayMailbox
    /// Sent with the next hello, then forgotten (codes are single-use).
    private var pendingCode: String?
    private var pairInfo: (deviceID: String, name: String, publicKey: Data, macID: String, commitment: Data)?
    /// Our nonce for the number comparison, sent after the Mac committed to its own.
    private var pairNonce: Data?
    private var didPair = false
    /// The user confirmed on this device that both screens show the same number.
    @Published private(set) var hasConfirmedComparison = false
    /// ID of the Mac paired in this session (LAN pairing).
    private var pairedMacID: String?
    private var channel: SignalingChannel?
    private var session: PeerSession?
    private var lastClick: (time: Date, location: CGPoint, count: Int)?
    private var reconnectAttempts = 0
    /// Set when the user left on purpose; no automatic reconnect then.
    private var userDisconnected = false

    init(target: SessionTarget, relay: RelayMailbox) {
        self.target = target
        self.relay = relay
    }

    var activeDisplay: DisplayInfo? {
        displays.first { $0.id == activeDisplayID } ?? displays.first
    }

    /// Entry point of the view. Pairing always needs the code, and over iCloud the Mac asks for
    /// one by default, so ask right away instead of a slow round trip that only says "code required".
    func start() {
        if target.needsPairing || (target.route.isCloud && sessionToken == nil && !macAllowsNoCode) {
            status = .needsCode(nil)
        } else {
            connect()
        }
    }

    // MARK: Session token

    /// Tokens the Macs handed out after a code, per Mac (in memory, valid 12 h on the Mac).
    private static var sessionTokens: [String: String] = [:]
    private var usedToken = false

    /// The Mac's device ID, for tokens: they are per Mac, on both routes.
    private var macPeerID: String? {
        switch target.route {
        case let .cloud(deviceID): return deviceID
        case let .lan(_, host): return host?.id ?? pairedMacID
        }
    }

    private var sessionToken: String? {
        get { macPeerID.flatMap { Self.sessionTokens[$0] } }
        set { if let id = macPeerID { Self.sessionTokens[id] = newValue } }
    }

    /// Remembered per Mac: it accepted a session without code, i.e. „Code bei jeder Verbindung“ is
    /// off there. Only saves the slow iCloud round trip; the Mac still decides every time.
    private var macAllowsNoCode: Bool {
        get { macPeerID.map { UserDefaults.standard.bool(forKey: "noCode.\($0)") } ?? false }
        set { if let id = macPeerID { UserDefaults.standard.set(newValue, forKey: "noCode.\(id)") } }
    }

    private var lastHelloHadCode = false

    /// From the code prompt: try without one, for a Mac that does not ask for codes.
    func connectWithoutCode() {
        status = .connecting
        connect()
    }

    func submit(code: String) {
        pendingCode = code.filter(\.isNumber)
        status = .connecting
        connect()
    }

    func connect() {
        guard channel == nil else { return }
        conditionsMonitor.start { [weak self] conditions in
            self?.conditions = conditions
            self?.updateVideoLimits()
        }
        let channel: SignalingChannel
        switch target.route {
        case let .lan(endpoint, host):
            // Encrypted, and the Mac must prove the paired key – also on reconnects right after
            // pairing here. nil only while pairing (D20).
            let hostKey = host?.publicKey ?? (didPair ? pairInfo?.publicKey : nil)
            channel = SecureConnection(endpoint: endpoint, role: .client(identity: PeerStore.identityKey(),
                                                                         expectedHostKey: hostKey))
        case let .cloud(deviceID):
            channel = RelaySignalingChannel(peerID: deviceID, mailbox: relay)
            relay.pollFast(for: 60)
        }
        let session = PeerSession(role: .client, signaling: channel)
        session.delegate = self
        setUpFileTransfers(session)
        // Callbacks of a replaced connection must not touch the new one.
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, self.channel === channel else { return }
            self.handleSignal(message)
        }
        channel.onClose = { [weak self, weak channel] in
            // The host keeps the LAN signaling connection open for the whole session, so
            // losing it means the session is gone (e.g. the Mac app restarted). Relay
            // channels only close on purpose.
            guard let self, self.channel === channel else { return }
            if (channel as? SecureConnection)?.failure == .wrongHost {
                self.end(String(localized: "The device on the Wi-Fi could not identify itself as “\(self.target.name)”. Connection aborted for security reasons.",
                                comment: "Session ended: LAN host failed the key check; argument is the Mac name."))
            } else {
                self.end(String(localized: "Connection to the Mac lost.", comment: "Session ended."), retry: true)
            }
        }
        self.channel = channel
        self.session = session
        channel.start()
        if target.needsPairing, !didPair, !target.route.isCloud {
            hasConfirmedComparison = false
            pairInfo = nil
            pairNonce = nil
            channel.send(.pairRequest(deviceName: UIDevice.current.name, deviceID: DeviceIdentity.current,
                                      publicKey: relay.publicKey, code: pendingCode ?? ""))
            pendingCode = nil
            status = .waitingForApproval
            return
        }
        sendHello()
    }

    private func sendHello() {
        guard let channel else { return }
        // Reconnects and new sessions reuse the token instead of asking for a fresh code.
        usedToken = pendingCode == nil && sessionToken != nil
        if usedToken, let token = sessionToken { pendingCode = "t:\(token)" }
        channel.send(.hello(deviceName: UIDevice.current.name, deviceID: DeviceIdentity.current, code: pendingCode))
        let sentCode = pendingCode != nil
        lastHelloHadCode = sentCode
        pendingCode = nil
        if case .reconnecting = status { return }
        status = sentCode ? .connecting : .waitingForApproval
    }

    func disconnect() {
        userDisconnected = true
        channel?.send(.bye)
        end(String(localized: "Disconnected.", comment: "Session ended: the user left on purpose."))
    }

    /// Called when the app comes back to the foreground.
    func resumeIfNeeded() {
        guard !userDisconnected, case .ended = status else { return }
        reconnectAttempts = 0
        connect()
    }

    // MARK: Energy

    /// Pixel length of the longest edge of our view, rounded up to steps of 256 so that
    /// Stage Manager resizing does not reconfigure the stream all the time.
    func setScreenLongEdge(_ pixels: CGFloat) {
        let rounded = Int((pixels / 256).rounded(.up)) * 256
        guard rounded > 0, rounded != screenLongEdge else { return }
        screenLongEdge = rounded
        updateVideoLimits()
    }

    func setBackground(_ background: Bool) {
        guard background != isInBackground else { return }
        isInBackground = background
        updateVideoLimits()
    }

    /// Decides the profile and sends the resulting limits to the Mac, only when they change.
    private func updateVideoLimits() {
        energyDecision = EnergyPolicy.decide(mode: energyMode, conditions: conditions)
        guard status == .connected, let session else { return }
        let limits = energyDecision.limits(screenLongEdge: screenLongEdge, isBackground: isInBackground)
        guard limits != sentLimits else { return }
        sentLimits = limits
        session.send(.videoLimits(limits))
        Log.session.info("Video limits sent: \(limits.maxFramesPerSecond) fps, \(limits.maxPixelDimension) px, \(limits.maxBitrateKbps) kbps, paused: \(limits.isPaused), reason: \(String(describing: self.energyDecision.reason), privacy: .public)")
    }

    // MARK: Files

    /// Files picked in the Files app are only readable inside the security scope, so copy first.
    func sendFiles(_ urls: [URL]) {
        guard let session else { return }
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathComponent(url.lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: url, to: copy)
                session.files.send(fileAt: copy, removeWhenDone: true)
            } catch {
                notice = String(localized: "“\(url.lastPathComponent)” could not be read.", comment: "Argument is a file name.")
            }
        }
    }

    private func setUpFileTransfers(_ session: PeerSession) {
        session.files.onProgress = { [weak self] progress in
            self?.transfer = progress.isDone ? nil : progress
        }
        session.files.onReceived = { [weak self] url, name in
            do {
                let saved = try FileNames.moveUnique(url, into: Self.receivedFolder, name: name)
                self?.info = String(localized: "“\(saved.lastPathComponent)” received – Files › MacRemote › MacRemote",
                                    comment: "Info after receiving a file; argument is the file name. The folder names are literal (Files app: app folder, then receive folder).")
            } catch {
                self?.notice = String(localized: "“\(name)” could not be saved.", comment: "Argument is a file name.")
            }
        }
        session.files.onFailed = { [weak self] message in
            self?.transfer = nil
            self?.notice = message
        }
        session.files.onClipboardFile = { [weak self] url in
            // Already PNG; only checked to be a real image before it replaces the clipboard.
            if let png = try? Data(contentsOf: url), UIImage(data: png) != nil {
                Log.session.info("Clipboard: image from Mac")
                Self.putOnPasteboard([UTType.png.identifier: png])
                self?.info = String(localized: "Image from the Mac clipboard applied", comment: "Info after the Mac clipboard image was put on the iPad clipboard.")
            }
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    /// From the paste button: images go over the file channel, text over the control channel.
    func sendClipboard(_ providers: [NSItemProvider]) {
        guard let provider = providers.first else { return }
        if provider.canLoadObject(ofClass: UIImage.self) {
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                guard let png = (object as? UIImage)?.pngData() else { return }
                DispatchQueue.main.async { self.sendClipboardImage(png) }
            }
        } else if provider.canLoadObject(ofClass: String.self) {
            _ = provider.loadObject(ofClass: String.self) { text, _ in
                guard let text else { return }
                DispatchQueue.main.async { self.sendClipboard(text) }
            }
        }
    }

    private func sendClipboardImage(_ png: Data) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        guard (try? png.write(to: url)) != nil else { return }
        session?.files.send(fileAt: url, purpose: FileTransferManager.clipboardPurpose, removeWhenDone: true)
    }

    /// Content from the Mac stays on this device (no Handoff to other Apple devices) and expires,
    /// so it does not linger for other apps (D22).
    private static func putOnPasteboard(_ item: [String: Any]) {
        UIPasteboard.general.setItems([item], options: [.localOnly: true,
                                                        .expirationDate: Date().addingTimeInterval(10 * 60)])
    }

    func sendClipboard(_ text: String) {
        guard !text.isEmpty else { return }
        guard text.count <= ControlMessage.clipboardLimit else {
            notice = String(localized: "Text too long for the clipboard (max. \(100_000.formatted()) characters).", comment: "Argument is the formatted character limit.")
            return
        }
        Log.session.info("Clipboard: text to Mac (\(text.count) chars)")
        session?.send(.clipboard(text))
    }

    func selectDisplay(_ id: UInt32) {
        session?.send(.selectDisplay(id))
    }

    // MARK: Pointer

    /// Absolute move (finger or pencil is the cursor). A zoomed view only scrolls when the
    /// point reaches the edge, otherwise the content would slide away under the finger.
    func moveCursor(to point: CGPoint) {
        setCursor(point)
        if zoom > 1 { followEdge() }
    }

    private func setCursor(_ point: CGPoint) {
        cursor = CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        session?.send(.pointerMove(x: cursor.x, y: cursor.y))
    }

    /// Direct mode: keep the cursor out of the outer 15 % of the visible area.
    private func followEdge() {
        let half = 0.5 / zoom
        let margin = half * 0.3
        func follow(_ focus: CGFloat, _ position: CGFloat) -> CGFloat {
            var focus = focus
            if position > focus + half - margin { focus = position - half + margin }
            if position < focus - half + margin { focus = position + half - margin }
            return min(max(focus, half), 1 - half)
        }
        viewportFocus = CGPoint(x: follow(viewportFocus.x, cursor.x), y: follow(viewportFocus.y, cursor.y))
    }

    // MARK: Zoom

    /// Where the video is drawn (aspect fit) inside a view of `size`, before zooming.
    func contentRect(in size: CGSize) -> CGRect {
        let ratio = activeDisplay?.aspectRatio ?? 16.0 / 9.0
        return AVMakeRect(aspectRatio: CGSize(width: ratio, height: 1), insideRect: CGRect(origin: .zero, size: size))
    }

    /// Translation applied after scaling by `zoom` (anchor top leading), so `viewportFocus`
    /// is centered without letterbox bars scrolling in. Screen point = content point * zoom + offset.
    func viewportOffset(in size: CGSize) -> CGSize {
        guard zoom > 1 else { return .zero }
        let content = contentRect(in: size)
        let focus = CGPoint(x: content.minX + viewportFocus.x * content.width,
                            y: content.minY + viewportFocus.y * content.height)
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

    /// Screen point (in a view of `size`) → normalized point on the Mac screen.
    func normalized(screenPoint point: CGPoint, in size: CGSize) -> CGPoint {
        let offset = viewportOffset(in: size)
        let content = contentRect(in: size)
        let x = (point.x - offset.width) / zoom
        let y = (point.y - offset.height) / zoom
        return CGPoint(x: (x - content.minX) / content.width, y: (y - content.minY) / content.height)
    }

    /// Pinch zoom like in Photos: the normalized Mac point `anchor` stays under `screenPoint`
    /// (the fingers' centroid), so moving the fingers while pinching also pans.
    func setZoom(_ value: CGFloat, keeping anchor: CGPoint, at screenPoint: CGPoint, in size: CGSize) {
        zoom = min(max(value, 1), 5)
        guard zoom > 1 else {
            viewportFocus = CGPoint(x: 0.5, y: 0.5)
            return
        }
        let content = contentRect(in: size)
        // Content point a must land on s: offset = s - a * zoom; the view center then shows
        // c = (view / 2 - offset) / zoom.
        func focus(anchor: CGFloat, screen: CGFloat, contentMin: CGFloat, contentLength: CGFloat, viewLength: CGFloat) -> CGFloat {
            let a = contentMin + anchor * contentLength
            let center = (viewLength / 2 - (screen - a * zoom)) / zoom
            let half = viewLength / (2 * zoom * contentLength)
            // Fits entirely: centered. Otherwise keep the stored focus inside what can be shown.
            guard half < 0.5 else { return 0.5 }
            return min(max((center - contentMin) / contentLength, half), 1 - half)
        }
        viewportFocus = CGPoint(
            x: focus(anchor: anchor.x, screen: screenPoint.x, contentMin: content.minX, contentLength: content.width, viewLength: size.width),
            y: focus(anchor: anchor.y, screen: screenPoint.y, contentMin: content.minY, contentLength: content.height, viewLength: size.height))
    }

    func resetZoom() {
        zoom = 1
        viewportFocus = CGPoint(x: 0.5, y: 0.5)
    }

    // MARK: Stats

    func setStatsVisible(_ visible: Bool) {
        showsStats = visible
        statsTimer?.invalidate()
        statsTimer = nil
        guard visible else { return }
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.session?.fetchStats { stats in self?.stats = stats }
            }
        }
    }

    /// Relative move (trackpad mode); a zoomed view follows the cursor.
    func moveCursor(by delta: CGPoint) {
        setCursor(CGPoint(x: cursor.x + delta.x, y: cursor.y + delta.y))
        if zoom > 1 { viewportFocus = cursor }
    }

    func click(_ button: MouseButton = .left) {
        var count = 1
        if button == .left, let last = lastClick,
           Date().timeIntervalSince(last.time) < 0.4,
           hypot(last.location.x - cursor.x, last.location.y - cursor.y) < 0.02 {
            count = min(last.count + 1, 3)
        }
        lastClick = button == .left ? (Date(), cursor, count) : nil
        session?.send(.click(button, count: count))
    }

    func setButton(_ button: MouseButton, down: Bool) {
        session?.send(.mouseButton(button, isDown: down))
    }

    func scroll(dx: Double, dy: Double) {
        session?.send(.scroll(dx: dx, dy: dy))
    }

    // MARK: Keyboard

    func sendKey(_ code: UInt16, modifiers: KeyModifiers = []) {
        let all = modifiers.union(stickyModifiers)
        stickyModifiers = []
        session?.send(.key(code: code, isDown: true, modifiers: all))
        session?.send(.key(code: code, isDown: false, modifiers: all))
    }

    func sendKey(_ code: UInt16, isDown: Bool, modifiers: KeyModifiers) {
        session?.send(.key(code: code, isDown: isDown, modifiers: modifiers))
    }

    func typeText(_ text: String) {
        if text == "\n" {
            sendKey(MacKeyCode.returnKey)
        } else if !stickyModifiers.isEmpty, text.count == 1, let code = MacKeyCode.forCharacter(Character(text)) {
            // ⌘C & co. need key codes; plain text would ignore the modifiers.
            sendKey(code)
        } else {
            session?.send(.text(text))
        }
    }

    func toggleSticky(_ modifier: KeyModifiers) {
        stickyModifiers.formSymmetricDifference(modifier)
    }

    // MARK: Private

    private func handleSignal(_ message: SignalMessage) {
        // Until the LAN pairing is confirmed, the other side is not yet known to be the Mac:
        // only pairing messages and an ending count, nothing reaches WebRTC.
        if target.needsPairing, !didPair, !target.route.isCloud {
            switch message {
            case .pairInfo, .pairReveal, .pairConfirmed, .rejected, .bye: break
            default: return
            }
        }
        switch message {
        case .accepted:
            if !lastHelloHadCode, target.route.isCloud { macAllowsNoCode = true }
            status = .connecting
        case .rejected:
            end(String(localized: "The Mac declined the connection.", comment: "Session ended."))
        case let .pairInfo(deviceID, name, publicKey, macID, commitment):
            // The key must be the one the encrypted connection was made with.
            guard !didPair, pairNonce == nil, (channel as? SecureConnection)?.remoteKey == publicKey else {
                return end(String(localized: "The Mac could not identify itself. Pairing aborted.", comment: "Session ended during pairing."))
            }
            pairInfo = (deviceID, DisplayName.sanitized(name), publicKey, macID, commitment)
            let nonce = RelayCrypto.pairingNonce()
            pairNonce = nonce
            channel?.send(.pairNonce(nonce))
        case let .pairReveal(hostNonce):
            // The Mac fixed its nonce before it saw ours, so nobody can steer the number.
            guard !didPair, let info = pairInfo, let nonce = pairNonce,
                  RelayCrypto.commitment(hostKey: info.publicKey, clientKey: relay.publicKey, nonce: hostNonce) == info.commitment else {
                return end(String(localized: "The Mac could not identify itself. Pairing aborted.", comment: "Session ended during pairing."))
            }
            status = .comparing(RelayCrypto.comparisonCode(hostKey: info.publicKey, clientKey: relay.publicKey,
                                                           nonces: nonce + hostNonce))
        case .pairConfirmed:
            // Only counts after our own user confirmed the number, for the pairing we asked for.
            guard !didPair, hasConfirmedComparison, let info = pairInfo else { return }
            // From now on this Mac is reachable over iCloud as well.
            guard relay.addPairedPeer(PairedPeer(id: info.deviceID, name: info.name, publicKey: info.publicKey,
                                                 presenceRecord: "host-\(info.macID)", confirmed: true)) else {
                return end(String(localized: "Another Mac with the same ID is already paired. Please remove it first.", comment: "Pairing failed."))
            }
            pairedMacID = info.deviceID
            didPair = true
            status = .connecting
            sendHello()
        case let .sessionToken(token):
            sessionToken = token
        case .codeRequired:
            macAllowsNoCode = false
            tearDown()
            status = .needsCode(nil)
        case let .denied(reason, key):
            tearDown()
            if usedToken {
                // Expired or the Mac restarted: fall back to the code without an error message.
                sessionToken = nil
                status = .needsCode(nil)
            } else {
                status = .needsCode(key.displayText(fallback: reason))
            }
        case .bye:
            end(String(localized: "The Mac ended the connection.", comment: "Session ended."))
        default:
            session?.handle(message)
        }
    }

    /// The user compared the number with the Mac's. On a match the Mac learns it; it stores the
    /// pairing only when its own user confirmed too.
    func confirmComparison(_ matches: Bool) {
        guard case .comparing = status, !hasConfirmedComparison else { return }
        guard matches else {
            userDisconnected = true
            return end(String(localized: "Pairing cancelled.", comment: "Session ended: the numbers did not match."))
        }
        hasConfirmedComparison = true
        channel?.send(.pairConfirmed)
    }

    private func tearDown() {
        conditionsMonitor.stop()
        sentLimits = nil
        // The next session reports the lock state again.
        isMacLocked = false
        statsTimer?.invalidate()
        statsTimer = nil
        session?.delegate = nil
        session?.close()
        channel?.close()
        session = nil
        channel = nil
        videoTrack = nil
    }

    private func end(_ reason: String, retry: Bool = false) {
        let wasShowingStats = showsStats
        tearDown()

        guard retry, !userDisconnected, reconnectAttempts < Self.maxReconnectAttempts else {
            status = .ended(reason)
            return
        }
        reconnectAttempts += 1
        status = .reconnecting(attempt: reconnectAttempts)
        let delay = pow(2, Double(reconnectAttempts - 1))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, case .reconnecting = self.status else { return }
            self.connect()
            if wasShowingStats { self.setStatsVisible(true) }
        }
    }
}

extension SessionController: PeerSessionDelegate {
    func peerSession(_ session: PeerSession, didChangeState state: PeerSession.State) {
        switch state {
        case .connecting: break
        case .connected:
            status = .connected
            reconnectAttempts = 0
            // A new host session starts at full quality; tell it what we want.
            sentLimits = nil
            updateVideoLimits()
        case .disconnected: end(String(localized: "Connection ended.", comment: "Session ended."), retry: true)
        case .failed: end(String(localized: "Connection failed.", comment: "Session ended."), retry: true)
        }
    }

    func peerSession(_ session: PeerSession, didReceive message: ControlMessage) {
        switch message {
        case let .displays(displays, activeID):
            self.displays = displays
            activeDisplayID = activeID
        case let .notice(text, key):
            notice = key.displayText(fallback: text)
        case let .info(text, key):
            info = key.displayText(fallback: text)
        case let .clipboard(text):
            // Copied on the Mac → available for pasting on the iPad.
            Log.session.info("Clipboard: text from Mac (\(text.count) chars)")
            Self.putOnPasteboard([UTType.utf8PlainText.identifier: text])
        case let .cursorPosition(x, y):
            cursor = CGPoint(x: x, y: y)
            if mode == .trackpad, zoom > 1 { viewportFocus = cursor }
        case let .textFocus(editable):
            textFocusChanged(editable)
        case let .screenLocked(locked):
            isMacLocked = locked
        case let .wakeInfo(info):
            // Only from a paired Mac in the LAN, filed under its ID.
            if !target.route.isCloud, let id = macPeerID { WakeSender.store(info, for: id) }
        default:
            break
        }
    }

    /// The finger was held still for 2 s: show the keyboard if that press focused a text
    /// field on the Mac. The focus report may arrive shortly after the release.
    func requestKeyboardForTextField() {
        keyboardRequestedUntil = Date().addingTimeInterval(1.5)
        if macTextFocused { showKeyboardForTextField() }
    }

    /// A text field on the Mac got or lost the focus. The keyboard only appears after a
    /// 2-s hold (tapping alone was too eager) and is hidden again only if shown that way.
    private func textFocusChanged(_ editable: Bool) {
        macTextFocused = editable
        if editable, let until = keyboardRequestedUntil, Date() < until {
            showKeyboardForTextField()
        } else if !editable, keyboardShownForTextField {
            changesKeyboardAutomatically = true
            isKeyboardVisible = false
            changesKeyboardAutomatically = false
            keyboardShownForTextField = false
        }
    }

    private func showKeyboardForTextField() {
        keyboardRequestedUntil = nil
        guard !isKeyboardVisible else { return }
        changesKeyboardAutomatically = true
        isKeyboardVisible = true
        changesKeyboardAutomatically = false
        keyboardShownForTextField = true
    }

    func peerSession(_ session: PeerSession, didReceiveRemoteVideoTrack track: RTCVideoTrack) {
        videoTrack = track
    }
}

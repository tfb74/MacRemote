import AppKit
import ApplicationServices
import Foundation
import MacRemoteKit
import ServiceManagement
import WebRTC

@MainActor
final class HostController: ObservableObject {
    /// One instance for the menu bar scene and the AppKit welcome window.
    static let shared = HostController()

    enum Status: Equatable {
        case starting
        case waiting
        case connecting(String)
        case connected(String)
        case error(String)
    }

    @Published private(set) var status: Status = .starting
    @Published private(set) var hasScreenPermission = CGPreflightScreenCaptureAccess()
    @Published private(set) var hasAccessibilityPermission = AXIsProcessTrusted()
    @Published private(set) var hasTrustedDevices = !(UserDefaults.standard.stringArray(forKey: "trustedDevices") ?? []).isEmpty

    private let listener = BonjourHostListener()
    private let injector = InputInjector()
    /// Signaling over iCloud for connections from outside the LAN (D13).
    let relay = RelayMailbox(role: .host)
    @Published private(set) var cloudStatus: RelayMailbox.Status = .starting
    @Published private(set) var pairedDevices: [PairedPeer] = []
    /// Remote sessions need the authenticator code unless the user switched that off.
    @Published var requiresCodeEachSession = UserDefaults.standard.object(forKey: "requiresCode") as? Bool ?? true {
        didSet { UserDefaults.standard.set(requiresCodeEachSession, forKey: "requiresCode") }
    }
    private(set) var totp = TOTP(secret: PeerStore.totpSecret())
    private lazy var codeGuard = TOTPGuard(totp: totp)
    private var channel: SignalingChannel?
    private var session: PeerSession?
    private var capturer: ScreenCapturer?
    private var activeDisplayID = CGMainDisplayID()
    private var clientName = ""
    private var cursorTimer: Timer?
    private let textFocus = TextFocusWatcher()
    let power = PowerManager()
    private var lastLocked: Bool?
    @Published var keepsAwake = true {
        didSet { power.keepsAwake = keepsAwake }
    }
    /// „Bei Netzwerkzugriff aufwachen“; nil = unknown.
    @Published private(set) var wakesForNetworkAccess: Bool?
    private let clipboard = ClipboardSync()
    private var sessionTokens = SessionTokens()
    /// Latest file transfer line for the menu, e.g. "Empfangen: Bericht.pdf".
    @Published private(set) var transferStatus: String?
    static let downloadFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MacRemote")
    /// Sent once the data channel is open if capture failed before.
    private var captureNotice: String?

    init() {
        keepsAwake = power.keepsAwake
        power.start()
        listener.onConnection = { [weak self] connection in self?.accept(connection) }
        listener.onStateChange = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready where self.session == nil: self.status = .waiting
            case let .failed(error): self.status = .error(error.localizedDescription)
            default: break
            }
        }
        let name = Host.current().localizedName ?? "Mac"
        do {
            try listener.start(name: name, deviceID: relay.deviceID)
        } catch {
            status = .error(error.localizedDescription)
        }
        relay.deviceName = name
        relay.onStatusChange = { [weak self] status in self?.cloudStatus = status }
        relay.onPeersChange = { [weak self] peers in self?.pairedDevices = peers }
        relay.onIncomingSession = { [weak self] channel in self?.accept(channel) }
        relay.onPairRequest = { [weak self] request in
            // nil means accepted, so it must not be replaced by a fallback.
            guard let self else { return "Mac nicht bereit." }
            return self.checkPairing(request)
        }
        AppDelegate.onRemoteNotification = { [weak self] in self?.relay.refresh() }
        AppDelegate.onTerminate = { [weak self] in await self?.relay.goOffline() }
        pairedDevices = relay.peers
        relay.start()
    }

    // MARK: Launch at login

    @Published private(set) var launchesAtLogin = SMAppService.mainApp.status == .enabled

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Log.session.error("Launch at login: \(error.localizedDescription, privacy: .public)")
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Files

    var canSendFiles: Bool { isConnected }

    func revealDownloadFolder() {
        try? FileManager.default.createDirectory(at: Self.downloadFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([Self.downloadFolder])
    }

    /// Lets the person at the Mac – or the remote user via the menu bar – pick files for the iPad.
    func chooseFilesToSend() {
        guard let session else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Diese Dateien an \(clientName) senden"
        panel.prompt = "Senden"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { session.files.send(fileAt: url) }
    }

    private func setUpFileTransfers(_ session: PeerSession) {
        session.files.onProgress = { [weak self] progress in
            guard !progress.isDone else { return }
            let verb = progress.direction == .incoming ? "Empfange" : "Sende"
            self?.transferStatus = "\(verb) \(progress.name) – \(Int(progress.fraction * 100)) %"
        }
        session.files.onReceived = { [weak self, weak session] url, name in
            do {
                let saved = try FileNames.moveUnique(url, into: Self.downloadFolder, name: name)
                self?.transferStatus = "Empfangen: \(saved.lastPathComponent)"
                session?.send(.info("„\(saved.lastPathComponent)“ liegt am Mac in Downloads › MacRemote."))
            } catch {
                self?.transferStatus = "Speichern fehlgeschlagen: \(name)"
            }
        }
        session.files.onFailed = { [weak self] message in self?.transferStatus = message }
        session.files.onClipboardFile = { [weak self] url in
            if let png = try? Data(contentsOf: url) { self?.clipboard.applyImage(png) }
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    // MARK: Authenticator (D13)

    var macID: String { PairingCode.display(relay.macID) }

    var authenticatorURI: String {
        totp.provisioningURI(account: "\(relay.deviceName) (\(macID))")
    }

    /// New secret: every authenticator entry for this Mac stops working.
    func resetAuthenticator() {
        totp = TOTP(secret: PeerStore.resetTOTPSecret())
        codeGuard = TOTPGuard(totp: totp)
        objectWillChange.send()
    }

    func unpair(_ peer: PairedPeer) {
        sessionTokens.revoke(for: peer.id)
        relay.removePeer(id: peer.id)
        trustedDevices.remove(peer.id)
    }

    /// nil = accepted, otherwise the reason shown on the iPad.
    private func checkPairing(_ request: PairRequest) -> String? {
        if request.code.isEmpty {
            guard confirmPairing(request.deviceName, comparisonCode: request.comparisonCode) else {
                return "Am Mac abgelehnt."
            }
        } else if let reason = checkCode(request.code) {
            return reason
        }
        trustedDevices.insert(request.deviceID)
        return nil
    }

    /// Number comparison (D14): both screens show the same number unless someone sits in between.
    private func confirmPairing(_ deviceName: String, comparisonCode: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "„\(deviceName)“ möchte sich mit diesem Mac koppeln"
        alert.informativeText = "Zeigt das Gerät dieselbe Zahl? Danach kann es diesen Mac auch von unterwegs steuern."
        let number = NSTextField(labelWithString: comparisonCode)
        number.font = .monospacedDigitSystemFont(ofSize: 34, weight: .semibold)
        number.alignment = .center
        number.frame = NSRect(x: 0, y: 0, width: 240, height: 44)
        alert.accessoryView = number
        alert.addButton(withTitle: "Stimmt überein")
        alert.addButton(withTitle: "Abbrechen")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// LAN pairing: the client sent its key over Bonjour; answer with ours, then ask on the Mac.
    private func handlePairRequest(deviceName: String, deviceID: String, publicKey: Data, from connection: SignalingChannel) {
        connection.send(.pairInfo(deviceID: relay.deviceID, name: relay.deviceName,
                                  publicKey: relay.publicKey, macID: relay.macID))
        let code = RelayCrypto.comparisonCode(hostKey: relay.publicKey, clientKey: publicKey)
        guard confirmPairing(deviceName, comparisonCode: code) else {
            connection.send(.rejected)
            connection.close()
            return
        }
        relay.addPairedPeer(PairedPeer(id: deviceID, name: deviceName, publicKey: publicKey,
                                       presenceRecord: "", confirmed: true))
        trustedDevices.insert(deviceID)
        Log.signaling.info("Paired in LAN with \(deviceName, privacy: .public)")
        connection.send(.pairConfirmed)
    }

    private func checkCode(_ code: String) -> String? {
        switch codeGuard.check(code) {
        case .accepted: return nil
        case .wrongCode: return "Falscher Code."
        case .reused: return "Dieser Code wurde schon benutzt. Bitte den nächsten abwarten."
        case .lockedOut: return "Zu viele Fehlversuche. Bitte eine Minute warten."
        }
    }

    // MARK: Permissions

    func refreshPermissions() {
        hasScreenPermission = CGPreflightScreenCaptureAccess()
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    func requestScreenPermission() {
        CGRequestScreenCaptureAccess()
        refreshPermissions()
    }

    func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
        refreshPermissions()
    }

    // MARK: Session

    func disconnect() {
        channel?.send(.bye)
        endSession()
    }

    /// New connections wait here until their `hello` is approved. An approved one replaces
    /// the current session, so a client that lost its network can reconnect immediately.
    private var pendingConnections: [ObjectIdentifier: SignalingChannel] = [:]

    private func accept(_ connection: SignalingChannel) {
        let id = ObjectIdentifier(connection)
        pendingConnections[id] = connection
        connection.onMessage = { [weak self, unowned connection] message in
            self?.handleSignal(message, from: connection)
        }
        connection.onClose = { [weak self] in
            guard let self else { return }
            self.pendingConnections[id] = nil
            if self.channel === connection { self.endSession() }
        }
        connection.start()
    }

    private func handleSignal(_ message: SignalMessage, from connection: SignalingChannel) {
        if case let .pairRequest(deviceName, deviceID, publicKey) = message {
            // Over the relay, pairing runs through pairing records instead.
            guard !(connection is RelaySignalingChannel) else { return }
            handlePairRequest(deviceName: deviceName, deviceID: deviceID, publicKey: publicKey, from: connection)
            return
        }
        if case let .hello(deviceName, deviceID, code) = message {
            pendingConnections[ObjectIdentifier(connection)] = nil
            // Over iCloud the sender is known from the decryption key; it must match the claim.
            let remote = connection as? RelaySignalingChannel
            if let remote, remote.peerID != deviceID {
                Log.signaling.error("hello with mismatching device ID from \(remote.peerID, privacy: .public)")
                connection.send(.rejected)
                connection.close()
                return
            }
            let trusted = trustedDevices.contains(deviceID)
            Log.signaling.info("hello from \(deviceName, privacy: .public), trusted: \(trusted), remote: \(remote != nil), code: \(code != nil)")
            var issueToken = false
            if let code, code.hasPrefix("t:") {
                // Session token from an earlier code-authorized session of this very device.
                guard sessionTokens.isValid(String(code.dropFirst(2)), for: deviceID) else {
                    connection.send(.denied(reason: "Sitzung abgelaufen. Bitte den Code neu eingeben."))
                    connection.close()
                    return
                }
            } else if let code {
                issueToken = true
                // A valid authenticator code authorizes the session on any route.
                if let reason = checkCode(code) {
                    Log.signaling.info("Denied \(deviceName, privacy: .public): \(reason, privacy: .public)")
                    connection.send(.denied(reason: reason))
                    connection.close()
                    return
                }
            } else if remote != nil {
                // Only paired devices can reach us over the relay; the code is the second factor.
                guard !requiresCodeEachSession else {
                    connection.send(.codeRequired)
                    connection.close()
                    return
                }
            } else {
                // LAN without code: someone is near the Mac, so ask there.
                guard trusted || confirm(deviceName, deviceID: deviceID) else {
                    Log.signaling.info("Rejected \(deviceName, privacy: .public)")
                    connection.send(.rejected)
                    connection.close()
                    return
                }
            }
            if channel != nil { endSession() }
            channel = connection
            clientName = deviceName
            connection.send(.accepted)
            if issueToken {
                connection.send(.sessionToken(sessionTokens.issue(for: deviceID)))
            }
            startSession()
            return
        }
        // Everything else only counts on the active connection.
        guard connection === channel else { return }
        if case .bye = message {
            endSession()
        } else {
            session?.handle(message)
        }
    }

    /// Nobody controls this Mac without an explicit OK on the Mac itself.
    private func confirm(_ deviceName: String, deviceID: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "„\(deviceName)“ möchte diesen Mac steuern"
        alert.informativeText = "Das Gerät sieht deinen Bildschirm und kann Maus und Tastatur bedienen."
        alert.addButton(withTitle: "Erlauben")
        alert.addButton(withTitle: "Ablehnen")
        alert.addButton(withTitle: "Immer erlauben")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return true
        case .alertThirdButtonReturn:
            trustedDevices.insert(deviceID)
            return true
        default:
            return false
        }
    }

    // MARK: Trusted devices

    private static let trustedDevicesKey = "trustedDevices"

    /// Devices allowed to connect without asking. LAN-only for now (see DECISIONS D8).
    private var trustedDevices: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.trustedDevicesKey) ?? []) }
        set {
            UserDefaults.standard.set(Array(newValue), forKey: Self.trustedDevicesKey)
            hasTrustedDevices = !newValue.isEmpty
        }
    }

    func forgetTrustedDevices() {
        Log.session.info("Trusted devices cleared by user")
        trustedDevices = []
    }

    private func startSession() {
        guard let channel else { return }
        refreshPermissions()
        Log.session.info("Session start for \(self.clientName, privacy: .public); screen: \(self.hasScreenPermission), accessibility: \(self.hasAccessibilityPermission)")
        // Display on before capturing; a sleeping display has nothing to capture.
        power.beginSession()
        status = .connecting(clientName)

        Task {
            // TURN first: the client must know the servers before the offer arrives (D16).
            let turn = await turnServers()
            guard self.channel === channel else { return } // replaced while waiting
            let session = PeerSession(role: .host, signaling: channel,
                                      bundlesCandidates: channel is RelaySignalingChannel)
            session.delegate = self
            setUpFileTransfers(session)
            if !turn.isEmpty {
                let relayOnly = forcesRelay
                session.applyIceConfig(servers: turn, relayOnly: relayOnly)
                channel.send(.iceConfig(servers: turn, relayOnly: relayOnly))
            }
            let capturer = ScreenCapturer(source: session.makeVideoSource())
            self.session = session
            self.capturer = capturer
            session.startAsOfferer()
            startCapture(displayID: activeDisplayID)
        }
    }

    // MARK: TURN relay (D16)

    @Published var turnKeyID = PeerStore.secret("turnKeyID") ?? ""
    @Published private(set) var turnStatus: String?
    /// Testing aid: route everything through TURN, as a strict VPN or firewall would force.
    @Published var forcesRelay = UserDefaults.standard.bool(forKey: "forcesRelay") {
        didSet { UserDefaults.standard.set(forcesRelay, forKey: "forcesRelay") }
    }
    var hasTurnToken: Bool { PeerStore.secret("turnToken") != nil }

    /// Saves Key-ID and (if given) token, then proves them with a real credential request.
    func saveTurnSettings(keyID: String, token: String) async {
        PeerStore.setSecret(keyID.trimmingCharacters(in: .whitespacesAndNewlines), for: "turnKeyID")
        if !token.isEmpty { PeerStore.setSecret(token.trimmingCharacters(in: .whitespacesAndNewlines), for: "turnToken") }
        turnKeyID = PeerStore.secret("turnKeyID") ?? ""
        turnStatus = "Prüfe …"
        do {
            let servers = try await fetchTurn()
            let count = servers.reduce(0) { $0 + $1.urls.count }
            turnStatus = "Funktioniert – \(count) Relay-Adressen von Cloudflare."
        } catch {
            turnStatus = "Fehler: \(error.localizedDescription)"
        }
        objectWillChange.send()
    }

    func removeTurnSettings() {
        PeerStore.setSecret("", for: "turnKeyID")
        PeerStore.setSecret("", for: "turnToken")
        turnKeyID = ""
        turnStatus = nil
        forcesRelay = false
        objectWillChange.send()
    }

    private func fetchTurn() async throws -> [IceServerConfig] {
        guard let keyID = PeerStore.secret("turnKeyID"), let token = PeerStore.secret("turnToken") else {
            throw CloudflareTurn.TurnError.missingCredentials
        }
        return try await CloudflareTurn.fetch(keyID: keyID, apiToken: token)
    }

    /// Empty when not configured or Cloudflare is unreachable – then the session runs without TURN.
    private func turnServers() async -> [IceServerConfig] {
        guard PeerStore.secret("turnKeyID") != nil else { return [] }
        do {
            let servers = try await fetchTurn()
            Log.session.info("TURN credentials fetched")
            return servers
        } catch {
            Log.session.error("TURN unavailable: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private func startCapture(displayID: CGDirectDisplayID) {
        activeDisplayID = displayID
        injector.displayID = displayID
        guard let capturer else { return }
        Task {
            do {
                try await capturer.start(displayID: displayID)
            } catch {
                Log.capture.error("Capture failed: \(error.localizedDescription, privacy: .public)")
                status = .error("Bildschirmaufnahme fehlgeschlagen: \(error.localizedDescription)")
                // Without this the client would only see a black screen.
                let hint = hasScreenPermission
                    ? "Bildschirmaufnahme am Mac fehlgeschlagen: \(error.localizedDescription)"
                    : "Der Mac hat MacRemote noch keine Bildschirmaufnahme erlaubt (Systemeinstellungen → Datenschutz)."
                captureNotice = hint
                session?.send(.notice(hint))
            }
        }
    }

    /// Keeps the client's trackpad cursor in sync when someone uses the Mac's own mouse,
    /// and tells it when a text field gets the focus.
    private func startCursorWatch() {
        cursorTimer?.invalidate()
        textFocus.reset()
        lastLocked = nil
        cursorTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let position = self.injector.cursorMovedLocally() {
                    self.session?.send(.cursorPosition(x: position.x, y: position.y))
                }
                if let editable = self.textFocus.poll() {
                    Log.session.info("Text focus: \(editable)")
                    self.session?.send(.textFocus(editable))
                }
                let locked = self.power.isScreenLocked
                if locked != self.lastLocked {
                    // The first check only reports a lock, not "unlocked".
                    if locked {
                        self.session?.send(.notice("Der Mac ist gesperrt. Den Sperrbildschirm kann MacRemote nicht zeigen – bitte am Mac entsperren."))
                    } else if self.lastLocked == true {
                        self.session?.send(.info("Mac entsperrt."))
                    }
                    Log.session.info("Screen locked: \(locked)")
                    self.lastLocked = locked
                }
            }
        }
    }

    private func endSession() {
        Log.session.info("Session end")
        power.endSession()
        captureNotice = nil
        clipboard.stop()
        cursorTimer?.invalidate()
        cursorTimer = nil
        let oldCapturer = capturer
        Task { await oldCapturer?.stop() }
        session?.delegate = nil
        session?.close()
        channel?.close()
        session = nil
        capturer = nil
        channel = nil
        status = .waiting
    }

    func refreshWakeSetting() {
        wakesForNetworkAccess = power.wakesForNetworkAccess
    }

    private func sendDisplays() {
        let displays = NSScreen.screens.compactMap { screen -> DisplayInfo? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return DisplayInfo(id: number.uint32Value, name: screen.localizedName,
                               width: screen.frame.width, height: screen.frame.height)
        }
        session?.send(.displays(displays, activeID: activeDisplayID))
        let cursor = injector.normalizedCursorPosition()
        session?.send(.cursorPosition(x: cursor.x, y: cursor.y))
    }
}

extension HostController: PeerSessionDelegate {
    func peerSession(_ session: PeerSession, didChangeState state: PeerSession.State) {
        switch state {
        case .connecting:
            break
        case .connected:
            status = .connected(clientName)
            sendDisplays()
            let wake = power.wakeInfo()
            Log.session.info("Wake info: \(wake.interfaces.count) interface(s)")
            session.send(.wakeInfo(wake))
            if let captureNotice { session.send(.notice(captureNotice)) }
            clipboard.onLocalCopy = { [weak session] text in session?.send(.clipboard(text)) }
            clipboard.onLocalImage = { [weak session] png in
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
                guard (try? png.write(to: url)) != nil else { return }
                session?.files.send(fileAt: url, purpose: FileTransferManager.clipboardPurpose)
            }
            clipboard.start()
            startCursorWatch()
        case .disconnected, .failed:
            endSession()
        }
    }

    func peerSession(_ session: PeerSession, didReceive message: ControlMessage) {
        if case let .selectDisplay(id) = message {
            startCapture(displayID: id)
            sendDisplays()
        } else if case let .clipboard(text) = message {
            clipboard.apply(text)
        } else if case let .videoLimits(requested) = message {
            let limits = requested.clamped()
            Log.capture.info("Video limits: \(limits.maxFramesPerSecond) fps, \(limits.maxPixelDimension) px, \(limits.maxBitrateKbps) kbps, paused: \(limits.isPaused)")
            session.setVideoLimits(limits)
            capturer?.apply(limits)
        } else {
            injector.handle(message)
        }
    }
}

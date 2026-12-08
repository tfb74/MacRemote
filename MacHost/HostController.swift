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

    private let listener = BonjourHostListener()
    private let injector = InputInjector()
    /// Signaling over iCloud for connections from outside the LAN (D13).
    let relay = RelayMailbox(role: .host)
    @Published private(set) var cloudStatus: RelayMailbox.Status = .starting
    @Published private(set) var pairedDevices: [PairedPeer] = []
    /// Sessions of paired devices need the authenticator code (or a recent session token) on every
    /// route unless the user switched that off.
    @Published var requiresCodeEachSession = HostController.loadRequiresCode() {
        didSet { PeerStore.setSecret(requiresCodeEachSession ? "1" : "0", for: "requiresCode") }
    }

    /// In the Keychain, not in UserDefaults: other programs of this user cannot switch the code
    /// off with `defaults write` (D22).
    private static func loadRequiresCode() -> Bool {
        if let stored = PeerStore.secret("requiresCode") { return stored != "0" }
        let legacy = UserDefaults.standard.object(forKey: "requiresCode") as? Bool ?? true
        UserDefaults.standard.removeObject(forKey: "requiresCode")
        PeerStore.setSecret(legacy ? "1" : "0", for: "requiresCode")
        return legacy
    }

    /// Sessions, pairings and refused attempts, shown in the settings (D22).
    let securityLog = SecurityLog()
    private let indicator = SessionIndicator()
    private let curtain = PrivacyCurtain()
    private let dimmer = DisplayDimmer()
    private let localInput = LocalInputWatcher()
    private var dimTimer: Timer?
    /// Read once per session; `pmset` is a process launch.
    private var displaySleepMinutes: Int?
    /// Covers the Mac's own screen during a session (D24). Off (default since D31): work together –
    /// the screen stays visible, only the badge at the top right shows the session; the display
    /// dims after the display-sleep time without local use. New key, so the old default (on) does
    /// not carry over.
    @Published var coversScreen = UserDefaults.standard.object(forKey: "coversScreenD31") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(coversScreen, forKey: "coversScreenD31")
            if session != nil { applyLocalScreen() }
        }
    }

    /// Our windows that let remote clicks through to what lies below (D24): the curtain always,
    /// the badge only while it is in pass-through mode – otherwise a remote click on it is blocked.
    private var passThroughWindowIDs: Set<CGWindowID> {
        indicator.isPassThrough ? indicator.windowIDs.union(curtain.windowIDs) : curtain.windowIDs
    }
    /// After local input the badge stays clickable this long, however much the iPad moves the mouse.
    private static let badgeLocalHold: TimeInterval = 15
    private var badgeClickableUntil = Date.distantPast
    private var lastBlockedNotice = Date.distantPast
    private var sessionStart: Date?
    private(set) var totp = TOTP(secret: PeerStore.totpSecret())
    /// Lockouts and the last used code survive restarts (kept in the Keychain, D27).
    private lazy var codeGuard = TOTPGuard(totp: totp, state: PeerStore.secret("totpGuard").flatMap { Data(base64Encoded: $0) })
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
    /// macOS "Wake for network access"; nil = unknown.
    @Published private(set) var wakesForNetworkAccess: Bool?
    private let clipboard = ClipboardSync()
    private var sessionTokens = SessionTokens()
    /// The paired device of the running session.
    private var activePeerID: String?
    /// Latest file transfer line for the menu, e.g. "Received: report.pdf".
    @Published private(set) var transferStatus: String?
    /// Shown when the Keychain refused a change asked for in the authenticator window.
    @Published var authenticatorError: String?
    /// Shown when the Keychain refused to remove a pairing.
    @Published var unpairError: String?
    static let downloadFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MacRemote")
    /// Sent once the data channel is open if capture failed before.
    private var captureNotice: HostNotice?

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
        // "Always allow" by device ID is gone (D20); only paired keys count.
        UserDefaults.standard.removeObject(forKey: "trustedDevices")
        do {
            try listener.start(name: name, deviceID: relay.deviceID, identity: PeerStore.identityKey())
        } catch {
            status = .error(error.localizedDescription)
        }
        relay.deviceName = name
        relay.onStatusChange = { [weak self] status in self?.cloudStatus = status }
        relay.onPeersChange = { [weak self] peers in self?.pairedDevices = peers }
        relay.onIncomingSession = { [weak self] channel in self?.accept(channel) }
        relay.onPairRequest = { [weak self] request, reveal in
            // nil means accepted, so it must not be replaced by a fallback.
            guard let self else { return .macNotReady }
            return self.checkPairing(request, reveal: reveal)
        }
        AppDelegate.onRemoteNotification = { [weak self] in self?.relay.refresh() }
        AppDelegate.onTerminate = { [weak self] in
            // Never leave the Mac dark or covered when the host quits.
            self?.endLocalScreen()
            await self?.relay.goOffline()
        }
        injector.onRemoteMouse = { [weak self] in
            // Remote mouse use lets clicks pass the (unseen) badge – but never right after local
            // input, or a remote client could keep the person at the Mac from clicking Disconnect.
            guard let self, Date() > self.badgeClickableUntil else { return }
            self.indicator.setPassThrough(true)
        }
        injector.blocksPoint = { [weak self] point in self?.isOwnWindow(at: point) ?? false }
        // One of our windows has the keyboard (settings, alert, menu panel – also while inactive).
        injector.blocksKeys = { NSApp.keyWindow?.isVisible == true }
        injector.onBlocked = { [weak self] in self?.noteBlockedInput() }
        localInput.onLocalInput = { [weak self] in self?.localInputSeen() }
        pairedDevices = relay.peers
        relay.start()
        updatePairingLock() // a lockout survives restarts
    }

    // MARK: Local screen during a session (D24)

    private func beginLocalScreen() {
        displaySleepMinutes = power.displaySleepMinutes
        localInput.start()
        applyLocalScreen()
        dimTimer?.invalidate()
        dimTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.dimIfIdle() }
        }
    }

    /// Curtain on: cover and dim right away. Off: uncover; dimming waits for local idle time.
    private func applyLocalScreen() {
        if coversScreen {
            curtain.show()
            dimmer.dimToMinimum()
        } else {
            curtain.hide()
            dimmer.restore()
        }
    }

    /// Without the curtain the Mac would never dim, because remote input counts as activity.
    /// Dim after the energy saver's display-sleep time without local input instead.
    /// With the curtain the screen goes dark a minute after the last local input – local input
    /// lights it up again, so whoever sits at the Mac always sees the curtain and the badge (D27).
    private func dimIfIdle() {
        guard !dimmer.isDimmed else { return }
        let idle = Date().timeIntervalSince(localInput.lastLocalInput)
        if coversScreen {
            if idle > 60 { dimmer.dimToMinimum() }
        } else if let minutes = displaySleepMinutes, minutes > 0, idle > Double(minutes) * 60 {
            dimmer.dimToMinimum()
        }
    }

    private func localInputSeen() {
        badgeClickableUntil = Date().addingTimeInterval(Self.badgeLocalHold)
        indicator.setPassThrough(false)
        dimmer.restore()
    }

    // MARK: Own windows are local only (D27)

    /// True if one of our windows – settings, authenticator, pairing alert, menu bar item – covers
    /// `point` (global display coordinates, top left), whatever another app puts above it. The
    /// curtain (and the badge in pass-through mode) never take clicks and don't count.
    private func isOwnWindow(at point: CGPoint) -> Bool {
        guard let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
            // Fail closed: without the window list, own windows cannot be told apart (D27).
            return true
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let windows = infos.compactMap { info -> OwnWindows.Window? in
            guard let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner == ownPID,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { return nil }
            return OwnWindows.Window(number: number, ownerPID: owner, bounds: bounds,
                                     alpha: info[kCGWindowAlpha as String] as? Double ?? 1)
        }
        return OwnWindows.covers(point, windows: windows, ownPID: ownPID, passThrough: passThroughWindowIDs)
    }

    /// The iPad learns why nothing happened, at most every 10 s.
    private func noteBlockedInput() {
        guard Date().timeIntervalSince(lastBlockedNotice) > 10 else { return }
        lastBlockedNotice = Date()
        Log.session.info("Remote input on MacRemote's own window blocked")
        session?.send(.notice(HostNotice.hostWindowsLocalOnly.text, key: .hostWindowsLocalOnly))
    }

    private func endLocalScreen() {
        dimTimer?.invalidate()
        dimTimer = nil
        localInput.stop()
        curtain.hide()
        dimmer.restore()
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
        panel.message = String(localized: "Send these files to \(clientName)",
                               comment: "Open panel message; the argument is the name of the connected iPad or iPhone.")
        panel.prompt = String(localized: "Send", comment: "Confirm button of the panel for choosing files to send to the iPad.")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { session.files.send(fileAt: url) }
    }

    private func setUpFileTransfers(_ session: PeerSession) {
        session.files.onProgress = { [weak self] progress in
            guard !progress.isDone else { return }
            let percent = progress.fraction.formatted(.percent.precision(.fractionLength(0)))
            self?.transferStatus = progress.direction == .incoming
                ? String(localized: "Receiving \(progress.name) – \(percent)",
                         comment: "Menu line during a file transfer: file name, then percent done.")
                : String(localized: "Sending \(progress.name) – \(percent)",
                         comment: "Menu line during a file transfer: file name, then percent done.")
        }
        session.files.onReceived = { [weak self, weak session] url, name in
            do {
                let saved = try FileNames.moveUnique(url, into: Self.downloadFolder, name: name)
                self?.transferStatus = String(localized: "Received: \(saved.lastPathComponent)",
                                              comment: "Menu line after a file arrived from the iPad; argument is the file name.")
                let notice = HostNotice.fileSavedOnMac(name: saved.lastPathComponent)
                session?.send(.info(notice.text, key: notice))
            } catch {
                self?.transferStatus = String(localized: "Saving failed: \(name)",
                                              comment: "Menu line when a received file could not be saved; argument is the file name.")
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

    /// New secret, for when a code or the secret may have leaked: every authenticator entry
    /// stops working, and so does everything that was granted with a code – pairings, session
    /// tokens and the running session.
    func resetAuthenticator() {
        guard let secret = PeerStore.resetTOTPSecret() else {
            authenticatorError = String(localized: "The new secret could not be saved in the Keychain. The old secret stays valid.",
                                        comment: "Alert after generating a new authenticator secret failed.")
            return
        }
        totp = TOTP(secret: secret)
        codeGuard = TOTPGuard(totp: totp)
        PeerStore.setSecret("", for: "totpGuard")
        updatePairingLock()
        sessionTokens = SessionTokens()
        let stillPaired = relay.peers.filter { !relay.removePeer(id: $0.id) }
        if !stillPaired.isEmpty {
            authenticatorError = String(localized: "The secret was replaced, but some devices could not be unpaired. Remove them in Settings.",
                                        comment: "Alert after a new authenticator secret: removing pairings failed.")
        }
        if channel != nil { disconnect() }
        objectWillChange.send()
    }

    func unpair(_ peer: PairedPeer) {
        sessionTokens.revoke(for: peer.id)
        if !relay.removePeer(id: peer.id) {
            unpairError = String(localized: "\(DisplayName.sanitized(peer.name)) could not be removed from the Keychain and stays paired.",
                                 comment: "Alert when unpairing failed; argument is the device name.")
        }
        if activePeerID == peer.id { disconnect() }
    }

    /// Pairing needs both factors (D20): the current authenticator code, and someone at the Mac
    /// confirming that both screens show the same number. The code is checked first, so strangers
    /// cannot pop up dialogs on the Mac.
    private func checkPairing(_ request: PairRequest, reveal: () -> Void) -> DenialReason? {
        guard LegalConsent.isAccepted else {
            WelcomeWindow.show(controller: self)
            return .macNotReady
        }
        // Busy first, so a valid code is not used up for nothing.
        guard !isPairingDialogOpen else { return .pairingBusy }
        if let reason = checkPairingCode(request.code) {
            securityLog.record(.refused, String(localized: "Pairing via iCloud (“\(request.deviceName)”): \(reason.text)",
                                                comment: "Security log: pairing request over iCloud was refused; device name, then the reason."))
            return reason
        }
        // Only now the device gets the nonce for its number: no reply traffic for wrong codes.
        reveal()
        guard confirmPairing(request.deviceName, comparisonCode: request.comparisonCode) else {
            securityLog.record(.refused, String(localized: "Pairing via iCloud (“\(request.deviceName)”) rejected on the Mac",
                                                comment: "Security log; argument is the device name."))
            return .rejectedOnMac
        }
        securityLog.record(.paired, String(localized: "“\(request.deviceName)” paired via iCloud",
                                           comment: "Security log and notification text; argument is the device name."),
                           notify: String(localized: "New device paired", comment: "Notification title."))
        return nil
    }

    private func checkPairingCode(_ code: String) -> DenialReason? {
        guard !code.isEmpty else { return .pairingCodeMissing }
        return checkCode(code, for: .pairing)
    }

    private static let pairingTimeout: TimeInterval = 180

    /// Only one pairing dialog at a time.
    private var isPairingDialogOpen = false

    /// Number comparison (D14): both screens show the same number unless someone sits in between.
    private func confirmPairing(_ deviceName: String, comparisonCode: String) -> Bool {
        isPairingDialogOpen = true
        defer { isPairingDialogOpen = false }
        NSApp.activate(ignoringOtherApps: true)
        // The curtain may have darkened the screen; the person at the Mac must see this.
        dimmer.restore()
        let alert = NSAlert()
        alert.messageText = String(localized: "A device wants to pair with this Mac")
        alert.informativeText = String(localized: "It calls itself “\(deviceName)” and has the correct authenticator code. Does it show exactly the same number? Only confirm then – afterwards it can also control this Mac from anywhere.",
                                       comment: "Pairing alert body; the argument is the device name.")
        let number = NSTextField(labelWithString: comparisonCode)
        number.font = .monospacedDigitSystemFont(ofSize: 34, weight: .semibold)
        number.alignment = .center
        number.frame = NSRect(x: 0, y: 0, width: 240, height: 44)
        alert.accessoryView = number
        // Cancel is the default (Return, Escape); confirming takes a deliberate click, which only
        // becomes possible after a moment – a stray keystroke never pairs a device (D27).
        alert.addButton(withTitle: String(localized: "Cancel"))
        let confirm = alert.addButton(withTitle: String(localized: "Numbers match", comment: "Pairing alert: confirm that both screens show the same number."))
        confirm.keyEquivalent = ""
        confirm.isEnabled = false
        // Above the privacy curtain, so the person at the Mac sees it (after layout, which may
        // set the level itself).
        alert.layout()
        alert.window.level = .screenSaver
        let enable = Timer(timeInterval: 2, repeats: false) { _ in confirm.isEnabled = true }
        // Nobody answers: give up, as the device does after a few minutes.
        let expire = Timer(timeInterval: Self.pairingDialogTimeout, repeats: false) { _ in NSApp.abortModal() }
        RunLoop.main.add(enable, forMode: .modalPanel)
        RunLoop.main.add(expire, forMode: .modalPanel)
        defer {
            enable.invalidate()
            expire.invalidate()
        }
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static let pairingDialogTimeout: TimeInterval = 120

    /// LAN pairings in progress (steps and their order: `LANPairingFlow`); stored only when both
    /// people confirmed the number.
    private var lanPairings: [ObjectIdentifier: LANPairingFlow] = [:]
    /// Connections whose pairing just proved code and approval; their first hello needs no code.
    private var pairedConnections: Set<ObjectIdentifier> = []

    /// LAN pairing over the encrypted connection: the key is the one proven by the handshake.
    /// Nothing about this Mac goes out before the code is accepted.
    private func handlePairRequest(deviceName: String, deviceID: String, publicKey: Data, code: String,
                                   from connection: SignalingChannel) {
        let id = ObjectIdentifier(connection)
        // Over the relay there is no proven key: pairing runs through pairing records there.
        let remoteKey = (connection as? SecureConnection)?.remoteKey
        var codeRefusal: DenialReason?
        let decision = HostAuthorization.decidePairRequest(
            remoteKey: remoteKey, claimedKey: publicKey, alreadyPairing: lanPairings[id] != nil,
            deviceIDTaken: remoteKey.map { relay.conflicts(id: deviceID, publicKey: $0) } ?? false,
            dialogOpen: isPairingDialogOpen,
            checkCode: {
                codeRefusal = checkPairingCode(code)
                return codeRefusal
            })
        guard decision == .proceed, let key = remoteKey, let connection = connection as? SecureConnection else {
            if let codeRefusal {
                securityLog.record(.refused, String(localized: "Pairing over Wi-Fi (“\(deviceName)”): \(codeRefusal.text)",
                                                    comment: "Security log: pairing request on the local network was refused; device name, then the reason."))
            }
            if case let .refuse(reason) = decision { return refuse(connection, reason: reason) }
            return refuse(connection)
        }

        let pairing = LANPairingFlow(peer: PairedPeer(id: deviceID, name: deviceName, publicKey: key,
                                                      presenceRecord: "", confirmed: true))
        lanPairings[id] = pairing
        connection.send(.pairInfo(deviceID: relay.deviceID, name: relay.deviceName, publicKey: relay.publicKey,
                                  macID: relay.macID,
                                  commitment: RelayCrypto.commitment(hostKey: relay.publicKey, clientKey: key, nonce: pairing.nonce)))
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pairingTimeout) { [weak self, weak connection] in
            guard let self, let connection, self.lanPairings[id] === pairing else { return }
            self.lanPairings[id] = nil
            self.refuse(connection, reason: .pairingTimedOut)
        }
    }

    /// The iPad's nonce arrived after our commitment: reveal ours, then both screens show the number.
    private func handlePairNonce(_ clientNonce: Data, from connection: SignalingChannel) {
        let id = ObjectIdentifier(connection)
        guard let pairing = lanPairings[id], pairing.receiveDeviceNonce(clientNonce),
              let comparison = pairing.comparisonCode(hostKey: relay.publicKey) else { return refuse(connection) }
        connection.send(.pairReveal(pairing.nonce))
        guard !isPairingDialogOpen else {
            lanPairings[id] = nil
            return refuse(connection, reason: .pairingBusy)
        }
        let confirmed = confirmPairing(pairing.peer.name, comparisonCode: comparison)
        // The connection may have closed while the dialog was open.
        guard lanPairings[id] === pairing else { return }
        guard confirmed else {
            lanPairings[id] = nil
            securityLog.record(.refused, String(localized: "Pairing over Wi-Fi (“\(pairing.peer.name)”) rejected on the Mac",
                                                comment: "Security log; argument is the device name."))
            return refuse(connection, reason: .rejectedOnMac)
        }
        _ = pairing.confirmOnMac()
        finishPairingIfConfirmed(on: connection)
    }

    private func finishPairingIfConfirmed(on connection: SignalingChannel) {
        let id = ObjectIdentifier(connection)
        guard let pairing = lanPairings[id], pairing.isComplete else { return }
        lanPairings[id] = nil
        guard relay.addPairedPeer(pairing.peer) else { return refuse(connection) }
        pairedConnections.insert(id)
        securityLog.record(.paired, String(localized: "“\(pairing.peer.name)” paired over Wi-Fi",
                                           comment: "Security log and notification text; argument is the device name."),
                           notify: String(localized: "New device paired", comment: "Notification title."))
        connection.send(.pairConfirmed)
    }

    /// The text goes along in the Mac's language for older iPads; the key lets newer ones translate it (D23).
    private func refuse(_ connection: SignalingChannel, reason: DenialReason? = nil) {
        connection.send(reason.map { .denied(reason: $0.text, key: $0) } ?? .rejected)
        connection.close()
    }

    /// Strangers who know the MacRemote ID can keep pairing locked with wrong codes; the person
    /// at the Mac can lift it (only here, as MacRemote's windows take local input only).
    @Published private(set) var isPairingLocked = false

    func unlockPairing() {
        codeGuard.clearLockout(for: .pairing)
        PeerStore.setSecret(codeGuard.state.base64EncodedString(), for: "totpGuard")
        isPairingLocked = false
        Log.session.info("Pairing lockout lifted on the Mac")
    }

    private func updatePairingLock() {
        let remaining = codeGuard.lockoutRemaining(for: .pairing)
        isPairingLocked = remaining > 0
        guard remaining > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining + 1) { [weak self] in self?.updatePairingLock() }
    }

    private func checkCode(_ code: String, for purpose: TOTPGuard.Purpose) -> DenialReason? {
        let result = codeGuard.check(code, for: purpose)
        PeerStore.setSecret(codeGuard.state.base64EncodedString(), for: "totpGuard")
        if purpose == .pairing { updatePairingLock() }
        switch result {
        case .accepted: return nil
        case .wrongCode:
            // The fifth wrong code in a row starts a lockout: worth telling the person at the Mac.
            let lockout = codeGuard.lockoutRemaining(for: purpose)
            if lockout > 0 {
                let minutes = Int((lockout / 60).rounded(.up))
                securityLog.record(.refused, String(localized: "Several wrong codes – input locked for \(minutes) min",
                                                    comment: "Security log and notification text; argument is minutes."),
                                   notify: String(localized: "Wrong authenticator codes", comment: "Notification title."))
            }
            return .wrongCode
        case .reused: return .codeReused
        case .lockedOut:
            let minutes = Int((codeGuard.lockoutRemaining(for: purpose) / 60).rounded(.up))
            return .lockedOut(minutes: minutes)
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
    private var pendingSince: [ObjectIdentifier: Date] = [:]
    /// Anyone in the LAN can open connections; these limits keep them from piling up.
    private static let maxPendingLANConnections = 8
    /// One device needs one connection at a time (two during a quick reconnect).
    private static let maxPendingPerAddress = 2
    private static let pendingTimeout: TimeInterval = 20

    private func accept(_ connection: SignalingChannel) {
        let id = ObjectIdentifier(connection)
        if connection is SecureConnection {
            // Make room for the newcomer: a real client sends its hello within a second.
            let waiting = pendingConnections.compactMap { key, value -> PendingConnectionLimits.Entry<ObjectIdentifier>? in
                guard let lan = value as? SecureConnection, lanPairings[key] == nil else { return nil }
                return .init(key: key, address: lan.remoteHost, since: pendingSince[key, default: .distantPast])
            }
            let evicted = PendingConnectionLimits.evictions(waiting: waiting,
                                                            newAddress: (connection as? SecureConnection)?.remoteHost,
                                                            maxTotal: Self.maxPendingLANConnections,
                                                            maxPerAddress: Self.maxPendingPerAddress)
            for key in evicted {
                Log.signaling.error("Too many pending LAN connections, closing the oldest")
                pendingConnections.removeValue(forKey: key)?.close()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.pendingTimeout) { [weak self, weak connection] in
                guard let self, let connection, self.pendingConnections[id] != nil, self.lanPairings[id] == nil else { return }
                connection.close()
            }
        }
        pendingConnections[id] = connection
        pendingSince[id] = Date()
        connection.onMessage = { [weak self, unowned connection] message in
            self?.handleSignal(message, from: connection)
        }
        connection.onClose = { [weak self] in
            guard let self else { return }
            self.pendingConnections[id] = nil
            self.pendingSince[id] = nil
            self.lanPairings[id] = nil
            self.pairedConnections.remove(id)
            if self.channel === connection { self.endSession() }
        }
        connection.start()
    }

    /// The paired device behind a connection, as proven by its key – never by the claimed ID.
    private func authenticatedPeer(of connection: SignalingChannel, claimedID: String) -> PairedPeer? {
        let route: HostAuthorization.Route
        if let remote = connection as? RelaySignalingChannel {
            route = .relay(peerID: remote.peerID)
        } else if let lan = connection as? SecureConnection {
            route = .lan(remoteKey: lan.remoteKey)
        } else {
            return nil
        }
        return HostAuthorization.authenticatedPeer(claimedID: claimedID, route: route, peers: relay.peers)
    }

    private func handleSignal(_ message: SignalMessage, from connection: SignalingChannel) {
        if !LegalConsent.isAccepted {
            switch message {
            case .hello, .pairRequest:
                // No remote control before the terms are accepted on this Mac (D26).
                Log.session.info("Connection refused: terms not accepted yet")
                WelcomeWindow.show(controller: self)
                return refuse(connection, reason: .macNotReady)
            default:
                break
            }
        }
        if case let .pairRequest(rawName, deviceID, publicKey, code) = message {
            handlePairRequest(deviceName: DisplayName.sanitized(rawName), deviceID: deviceID, publicKey: publicKey,
                              code: code, from: connection)
            return
        }
        if case let .pairNonce(nonce) = message {
            return handlePairNonce(nonce, from: connection)
        }
        if case .pairConfirmed = message, let pairing = lanPairings[ObjectIdentifier(connection)] {
            // Only counts once the iPad could show the number.
            guard pairing.confirmOnDevice() else { return refuse(connection) }
            finishPairingIfConfirmed(on: connection)
            return
        }
        if case let .hello(_, deviceID, code) = message {
            let id = ObjectIdentifier(connection)
            guard pendingConnections.removeValue(forKey: id) != nil else { return }
            let peer = authenticatedPeer(of: connection, claimedID: deviceID)
            let justPaired = pairedConnections.remove(id) != nil
            let decision = HostAuthorization.decideHello(
                peer: peer, justPaired: justPaired, code: code, requiresCodeEachSession: requiresCodeEachSession,
                tokenIsValid: { sessionTokens.isValid($0, for: deviceID) },
                checkCode: { checkCode($0, for: .session) })
            let how: HostAuthorization.HowAuthorized
            let issueToken: Bool
            switch decision {
            case let .accept(authorized, token):
                how = authorized
                issueToken = token
            case .notPaired:
                Log.signaling.error("hello from an unpaired device")
                securityLog.record(.refused, String(localized: "Connection from an unpaired device refused"))
                return refuse(connection, reason: .notPaired)
            case .sessionExpired:
                return refuse(connection, reason: .sessionExpired)
            case .codeRequired:
                connection.send(.codeRequired)
                connection.close()
                return
            case let .refused(reason):
                securityLog.record(.refused, String(localized: "“\(DisplayName.sanitized(peer?.name ?? ""))”: \(reason.text)",
                                                    comment: "Security log: connection refused; device name, then the reason."))
                return refuse(connection, reason: reason)
            }
            guard let peer else { return refuse(connection, reason: .notPaired) }
            Log.signaling.info("hello from \(peer.name, privacy: .public), remote: \(connection is RelaySignalingChannel), how: \(String(describing: how), privacy: .public)")
            if channel != nil { endSession() }
            channel = connection
            activePeerID = peer.id
            clientName = DisplayName.sanitized(peer.name)
            connection.send(.accepted(platform: .mac))
            let route = connection is RelaySignalingChannel
                ? String(localized: "Via iCloud", comment: "How the remote device connected; shown in the session badge.")
                : String(localized: "On Wi-Fi", comment: "How the remote device connected; shown in the session badge.")
            let howText = switch how {
            case .justPaired:
                String(localized: "right after pairing", comment: "How the session was authorized; follows the connection route.")
            case .withoutCode:
                String(localized: "without code", comment: "How the session was authorized; follows the connection route.")
            case .sessionToken:
                String(localized: "with session token", comment: "How the session was authorized; follows the connection route.")
            case .authenticatorCode:
                String(localized: "with authenticator code", comment: "How the session was authorized; follows the connection route.")
            }
            sessionStart = Date()
            securityLog.record(.sessionStarted, String(localized: "“\(clientName)” – \(route.lowercased()), \(howText)",
                                                       comment: "Security log and notification text: device name, connection route, authorization."),
                               notify: String(localized: "Remote control started", comment: "Notification title."))
            indicator.show(deviceName: clientName, route: "\(route) · \(howText)") { [weak self] in self?.disconnect() }
            beginLocalScreen()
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
            let session = PeerSession(role: .host, signaling: channel)
            session.delegate = self
            setUpFileTransfers(session)
            if !turn.isEmpty {
                let relayOnly = forcesRelay
                session.applyIceConfig(servers: turn, relayOnly: relayOnly)
                channel.send(.iceConfig(servers: turn, relayOnly: relayOnly))
            }
            let capturer = ScreenCapturer(source: session.makeVideoSource())
            capturer.onDisplayFallback = { [weak self] id in
                self?.activeDisplayID = id
                self?.injector.displayID = id
            }
            self.session = session
            self.capturer = capturer
            session.startAsOfferer()
            startCapture(displayID: activeDisplayID)
        }
    }

    // MARK: TURN relay (D16)

    @Published var turnKeyID = PeerStore.secret("turnKeyID") ?? ""
    /// Result of the last relay check; the settings view derives text and colour from it.
    enum TurnStatus: Equatable {
        case checking
        case ok(relayAddresses: Int)
        case failed(String)

        var text: String {
            switch self {
            case .checking:
                return String(localized: "Checking …", comment: "Relay settings: test of the Cloudflare credentials is running.")
            case let .ok(count):
                return String(localized: "Works – \(count) relay addresses from Cloudflare.",
                              comment: "Relay settings: test succeeded; argument is the number of addresses.")
            case let .failed(message):
                return String(localized: "Error: \(message)", comment: "Relay settings: test failed; argument is the error description.")
            }
        }

        var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    @Published private(set) var turnStatus: TurnStatus?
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
        turnStatus = .checking
        do {
            let servers = try await fetchTurn()
            let count = servers.reduce(0) { $0 + $1.urls.count }
            turnStatus = .ok(relayAddresses: count)
        } catch {
            turnStatus = .failed(error.localizedDescription)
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
                status = .error(String(localized: "Screen recording failed: \(error.localizedDescription)",
                                       comment: "Menu status; argument is the system's error description."))
                // Without this the client would only see a black screen.
                let hint: HostNotice = hasScreenPermission
                    ? .captureFailed(detail: error.localizedDescription)
                    : .captureNotPermitted
                captureNotice = hint
                session?.send(.notice(hint.text, key: hint))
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
                    self.session?.send(.screenLocked(locked))
                    Log.session.info("Screen locked: \(locked)")
                    self.lastLocked = locked
                }
            }
        }
    }

    private func endSession() {
        Log.session.info("Session end")
        injector.releaseAll()
        endLocalScreen()
        indicator.hide()
        if let start = sessionStart {
            let minutes = max(1, Int((Date().timeIntervalSince(start) / 60).rounded()))
            securityLog.record(.sessionEnded, String(localized: "“\(clientName)” disconnected after \(minutes) min",
                                                     comment: "Security log: device name, session length in minutes."))
            sessionStart = nil
        }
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
        activePeerID = nil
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
            // Only useful in the same network, so MAC and IP addresses never leave it (D22).
            if channel is SecureConnection {
                let wake = power.wakeInfo()
                Log.session.info("Wake info: \(wake.interfaces.count) interface(s)")
                session.send(.wakeInfo(wake))
            }
            if let captureNotice { session.send(.notice(captureNotice.text, key: captureNotice)) }
            clipboard.onLocalCopy = { [weak session] text in session?.send(.clipboard(text)) }
            clipboard.onLocalImage = { [weak session] png in
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
                guard (try? png.write(to: url)) != nil else { return }
                session?.files.send(fileAt: url, purpose: FileTransferManager.clipboardPurpose, removeWhenDone: true)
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
            power.noteRemoteInput()
            injector.handle(message)
        }
    }
}

import AppKit
import ApplicationServices
import Foundation
import MacRemoteKit
import WebRTC

@MainActor
final class HostController: ObservableObject {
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
    /// Signaling over iCloud for connections from outside the LAN (M2).
    let mailbox = CloudKitMailbox()
    @Published private(set) var cloudStatus: CloudKitMailbox.Status = .starting
    private var channel: SignalingChannel?
    private var session: PeerSession?
    private var capturer: ScreenCapturer?
    private var activeDisplayID = CGMainDisplayID()
    private var clientName = ""
    private var cursorTimer: Timer?

    init() {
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
            try listener.start(name: name)
        } catch {
            status = .error(error.localizedDescription)
        }
        mailbox.onStatusChange = { [weak self] status in self?.cloudStatus = status }
        AppDelegate.onRemoteNotification = { [weak self] in self?.mailbox.handleRemoteNotification() }
        mailbox.onIncomingSession = { [weak self] channel in self?.accept(channel) }
        mailbox.start(name: name, kind: .mac)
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
        if case let .hello(deviceName, deviceID) = message {
            pendingConnections[ObjectIdentifier(connection)] = nil
            // Over iCloud the sender's ID is known from the record; it must match the claim.
            if let cloud = connection as? CloudKitSignalingChannel, cloud.peerID != deviceID {
                Log.signaling.error("hello with mismatching device ID from \(cloud.peerID, privacy: .public)")
                connection.send(.rejected)
                connection.close()
                return
            }
            let trusted = trustedDevices.contains(deviceID)
            Log.signaling.info("hello from \(deviceName, privacy: .public), trusted: \(trusted)")
            guard trusted || confirm(deviceName, deviceID: deviceID) else {
                Log.signaling.info("Rejected \(deviceName, privacy: .public)")
                connection.send(.rejected)
                connection.close()
                return
            }
            if channel != nil { endSession() }
            channel = connection
            clientName = deviceName
            connection.send(.accepted)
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
        status = .connecting(clientName)

        let session = PeerSession(role: .host, signaling: channel,
                                  bundlesCandidates: channel is CloudKitSignalingChannel)
        session.delegate = self
        let capturer = ScreenCapturer(source: session.makeVideoSource())
        self.session = session
        self.capturer = capturer
        session.startAsOfferer()
        startCapture(displayID: activeDisplayID)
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
            }
        }
    }

    /// Keeps the client's trackpad cursor in sync when someone uses the Mac's own mouse.
    private func startCursorWatch() {
        cursorTimer?.invalidate()
        cursorTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let position = self.injector.cursorMovedLocally() else { return }
                self.session?.send(.cursorPosition(x: position.x, y: position.y))
            }
        }
    }

    private func endSession() {
        Log.session.info("Session end")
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
            startCursorWatch()
        case .disconnected, .failed:
            endSession()
        }
    }

    func peerSession(_ session: PeerSession, didReceive message: ControlMessage) {
        if case let .selectDisplay(id) = message {
            startCapture(displayID: id)
            sendDisplays()
        } else {
            injector.handle(message)
        }
    }
}

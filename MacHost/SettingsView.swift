import AppKit
import MacRemoteKit
import SwiftUI

/// MacRemote › Settings (⌘,): everything that is not needed during a session.
struct SettingsView: View {
    @ObservedObject var controller: HostController

    var body: some View {
        TabView {
            GeneralSettings(controller: controller)
                .tabItem { Label("General", systemImage: "gearshape") }
            SecuritySettings(controller: controller)
                .tabItem { Label("Security", systemImage: "lock.shield") }
            DeviceSettings(controller: controller)
                .tabItem { Label("Devices", systemImage: "ipad.and.iphone") }
            RelaySettings(controller: controller)
                .tabItem { Label("Connection", systemImage: "network") }
        }
        .frame(width: 480)
        .onAppear(perform: controller.refreshPermissions)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var controller: HostController
    @State private var language = AppLanguage.current
    @State private var asksRestart = false
    @State private var shownDocument: LegalDocument?

    var body: some View {
        Form {
            Toggle("Start automatically at login", isOn: Binding(
                get: { controller.launchesAtLogin },
                set: { controller.setLaunchesAtLogin($0) }))
            Picker("Language", selection: $language) {
                Text("Same as system").tag(nil as String?)
                ForEach(AppLanguage.supported, id: \.code) { option in
                    Text(verbatim: option.name).tag(option.code as String?)
                }
            }
            .onChange(of: language) { _, code in
                AppLanguage.current = code
                asksRestart = true
            }
            .alert("Restart MacRemote now?", isPresented: $asksRestart) {
                Button("Restart Now", action: AppLanguage.relaunch)
                Button("Later", role: .cancel) {}
            } message: {
                Text("The new language is used after a restart. A running remote session is disconnected.")
            }
            Section {
                Toggle("Keep Mac awake while plugged in", isOn: $controller.keepsAwake)
                LabeledContent("Wake over Wi-Fi (Wake-on-LAN)") {
                    switch controller.wakesForNetworkAccess {
                    case true?: Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case false?: Label("Off", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    case nil: Text("Unknown").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Reachability")
            } footer: {
                Text("Keep awake: the display may turn off, but the Mac does not go to sleep – so you can reach it from anywhere. If it does sleep, the iPad on the same Wi-Fi can wake it; for that, “Wake for network access” must be turned on in System Settings › Battery (or Energy) › Options. You unlock a locked Mac from the iPad with your password; this does not work after logging out or restarting.")
            }
            .onAppear(perform: controller.refreshWakeSetting)
            LabeledContent("Received files") {
                Button("Show in Finder", action: controller.revealDownloadFolder)
            }
            LabeledContent("Permissions") {
                VStack(alignment: .trailing, spacing: 6) {
                    PermissionBadge(title: "Screen Recording", granted: controller.hasScreenPermission,
                                    action: controller.requestScreenPermission)
                    PermissionBadge(title: "Accessibility", granted: controller.hasAccessibilityPermission,
                                    action: controller.requestAccessibilityPermission)
                }
            }
            LabeledContent("Introduction") {
                Button("Show Again …") { WelcomeWindow.show(controller: controller) }
            }
            LabeledContent("Legal") {
                HStack {
                    ForEach(LegalDocument.allCases) { document in
                        Button(document.title) { shownDocument = document }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $shownDocument) { LegalDocumentSheet(document: $0) }
    }
}

private struct SecuritySettings: View {
    @ObservedObject var controller: HostController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            LabeledContent("MacRemote ID") {
                HStack {
                    Text(controller.macID).font(.body.monospaced()).textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(controller.macID, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy")
                }
            }
            LabeledContent("Authenticator") {
                Button("Show QR Code …") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "authenticator")
                }
            }
            if controller.isPairingLocked {
                LabeledContent {
                    Button("Unlock Now", action: controller.unlockPairing)
                } label: {
                    Text("Pairing is locked after several wrong codes.")
                    Text("Did you not try to pair a device? Leave it locked – it opens again by itself.")
                }
            }
            Picker("During remote control", selection: $controller.coversScreen) {
                Text("Work together").tag(false)
                Text("Cover the screen").tag(true)
            }
            Group {
                if controller.coversScreen {
                    Text("People at the Mac see a dark screen with a notice and the Disconnect button, not what you do; the iPad sees the screen as usual.")
                } else {
                    Text("The Mac’s screen stays visible and usable: people at the Mac and the remote device can work at the same time. A badge at the top right shows who is connected and ends the session. Without local use, the display dims after the energy saver’s display-sleep time.")
                }
            }
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Require code for every connection", isOn: $controller.requiresCodeEachSession)
            Text("Applies on Wi-Fi and via iCloud. Off: paired devices connect without a code. After a code, the session stays valid for 12 hours without asking again. Unknown devices never get in – pairing always needs a code and confirmation on the Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct DeviceSettings: View {
    @ObservedObject var controller: HostController

    var body: some View {
        Form {
            Section("Paired devices") {
                if controller.pairedDevices.isEmpty {
                    Text("None yet. On Wi-Fi: open MacRemote on the iPad, tap this Mac and enter the authenticator code.")
                        .foregroundStyle(.secondary)
                }
                ForEach(controller.pairedDevices) { peer in
                    HStack {
                        Label(DisplayName.sanitized(peer.name), systemImage: "ipad")
                        Spacer()
                        Button("Unpair", role: .destructive) { controller.unpair(peer) }
                    }
                }
            }
            SecurityLogSection(log: controller.securityLog)
        }
        .formStyle(.grouped)
        .alert("Keychain Error", isPresented: Binding(get: { controller.unpairError != nil },
                                                      set: { if !$0 { controller.unpairError = nil } })) {
            Button("OK") {}
        } message: {
            Text(controller.unpairError ?? "")
        }
    }
}

/// Sessions, pairings and refused attempts (D22). Anything unexpected here: unpair the device
/// and create a new authenticator secret.
private struct SecurityLogSection: View {
    @ObservedObject var log: SecurityLog

    var body: some View {
        Section {
            if log.entries.isEmpty {
                Text("No entries yet.").foregroundStyle(.secondary)
            }
            ForEach(log.entries.prefix(100)) { entry in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: icon(entry.kind))
                        .foregroundStyle(entry.kind == .refused || entry.kind == .tampered ? .orange : .secondary)
                    Text(verbatim: entry.text)
                    Spacer()
                    Text(entry.date, format: .dateTime.day().month().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack {
                Text("Security log")
                Spacer()
                if !log.entries.isEmpty {
                    Button("Clear", action: log.clear).controlSize(.small)
                }
            }
        } footer: {
            Text("Something you did not do? Unpair the device and create a new secret under General › Authenticator.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func icon(_ kind: SecurityLog.Entry.Kind) -> String {
        switch kind {
        case .sessionStarted: return "play.circle"
        case .sessionEnded: return "stop.circle"
        case .paired: return "link"
        case .refused: return "exclamationmark.shield"
        case .tampered: return "exclamationmark.triangle"
        }
    }
}

/// Cloudflare TURN for networks that block direct connections (VPN, company firewalls) – D16.
private struct RelaySettings: View {
    @ObservedObject var controller: HostController
    @State private var keyID = ""
    @State private var token = ""
    @State private var isSaving = false

    private var tokenPlaceholder: LocalizedStringKey {
        controller.hasTurnToken ? "API token (saved – leave empty to keep it)" : "API token"
    }

    var body: some View {
        Form {
            Section {
                TextField("TURN key ID", text: $keyID)
                    .font(.body.monospaced())
                SecureField(tokenPlaceholder, text: $token)
                HStack {
                    if let status = controller.turnStatus {
                        Text(verbatim: status.text).font(.caption).foregroundStyle(status.isFailure ? .red : .secondary)
                    }
                    Spacer()
                    if controller.hasTurnToken {
                        Button("Remove", role: .destructive, action: controller.removeTurnSettings)
                    }
                    Button("Save & Test") {
                        isSaving = true
                        Task {
                            await controller.saveTurnSettings(keyID: keyID, token: token)
                            token = ""
                            isSaving = false
                        }
                    }
                    .disabled(keyID.isEmpty || (token.isEmpty && !controller.hasTurnToken) || isSaving)
                }
            } header: {
                Text("Relay for VPN and company networks (Cloudflare TURN)")
            } footer: {
                Text("If no direct connection is possible, the data goes through Cloudflare, encrypted. The token stays in this Mac’s Keychain; the iPad only gets short-lived credentials for each session.")
            }
            Section {
                Toggle("Connect only via relay (test)", isOn: $controller.forcesRelay)
                    .disabled(!controller.hasTurnToken)
                Text("Forces the route through Cloudflare, as a strict VPN would. The connection indicator on the iPad then shows “Relay (TURN)”.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { keyID = controller.turnKeyID }
    }
}

/// Per-app language, the same setting as System Settings › General › Language & Region › Applications.
private enum AppLanguage {
    /// Native names, so everyone finds their language regardless of the current one.
    static let supported = [(code: "en", name: "English"), (code: "de", name: "Deutsch"), (code: "es", name: "Español")]

    /// The chosen language code, or nil to follow the system.
    static var current: String? {
        get {
            let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
            return (domain?["AppleLanguages"] as? [String])?.first
        }
        set {
            if let newValue {
                UserDefaults.standard.set([newValue], forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            }
        }
    }

    /// Starts a new instance once this one has quit (normal quit, so paired iPads see the Mac go offline).
    static func relaunch() {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 $1 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                            Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
        do {
            try waiter.run()
        } catch {
            Log.session.error("Relaunch failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        NSApp.terminate(nil)
    }
}

private struct PermissionBadge: View {
    let title: LocalizedStringKey
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
            if !granted { Button("Allow", action: action) }
        }
    }
}

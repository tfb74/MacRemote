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

    var body: some View {
        Form {
            Toggle("Start automatically at login", isOn: Binding(
                get: { controller.launchesAtLogin },
                set: { controller.setLaunchesAtLogin($0) }))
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
        }
        .formStyle(.grouped)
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
            Toggle("Cover the Mac’s screen during remote control", isOn: $controller.coversScreen)
            Text("People at the Mac see a dark screen with a notice and the Disconnect button, not what you do; the iPad sees the screen as usual. Off: the display dims to minimum brightness after the energy saver’s display-sleep time without local use.")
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
                        Label(peer.name, systemImage: "ipad")
                        Spacer()
                        Button("Unpair", role: .destructive) { controller.unpair(peer) }
                    }
                }
            }
        }
        .formStyle(.grouped)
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

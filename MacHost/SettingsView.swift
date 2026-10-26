import AppKit
import MacRemoteKit
import SwiftUI

/// MacRemote › Einstellungen (⌘,): everything that is not needed during a session.
struct SettingsView: View {
    @ObservedObject var controller: HostController

    var body: some View {
        TabView {
            GeneralSettings(controller: controller)
                .tabItem { Label("Allgemein", systemImage: "gearshape") }
            SecuritySettings(controller: controller)
                .tabItem { Label("Sicherheit", systemImage: "lock.shield") }
            DeviceSettings(controller: controller)
                .tabItem { Label("Geräte", systemImage: "ipad.and.iphone") }
        }
        .frame(width: 480)
        .onAppear(perform: controller.refreshPermissions)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var controller: HostController

    var body: some View {
        Form {
            Toggle("Beim Anmelden automatisch starten", isOn: Binding(
                get: { controller.launchesAtLogin },
                set: { controller.setLaunchesAtLogin($0) }))
            LabeledContent("Empfangene Dateien") {
                Button("Im Finder zeigen", action: controller.revealDownloadFolder)
            }
            LabeledContent("Rechte") {
                VStack(alignment: .trailing, spacing: 6) {
                    PermissionBadge(title: "Bildschirmaufnahme", granted: controller.hasScreenPermission,
                                    action: controller.requestScreenPermission)
                    PermissionBadge(title: "Bedienungshilfen", granted: controller.hasAccessibilityPermission,
                                    action: controller.requestAccessibilityPermission)
                }
            }
            LabeledContent("Einführung") {
                Button("Erneut anzeigen …") { WelcomeWindow.show(controller: controller) }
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
            LabeledContent("MacRemote-ID") {
                HStack {
                    Text(controller.macID).font(.body.monospaced()).textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(controller.macID, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Kopieren")
                }
            }
            LabeledContent("Authenticator") {
                Button("QR-Code anzeigen …") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "authenticator")
                }
            }
            Toggle("Code bei jeder Verbindung über iCloud verlangen", isOn: $controller.requiresCodeEachSession)
            Text("Aus: gekoppelte Geräte verbinden sich von unterwegs ohne Code. Nach einem Code gilt die Sitzung 12 Stunden ohne erneute Abfrage.")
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
            Section("Gekoppelte Geräte") {
                if controller.pairedDevices.isEmpty {
                    Text("Noch keine. Im WLAN: MacRemote auf dem iPad öffnen und diesen Mac antippen.")
                        .foregroundStyle(.secondary)
                }
                ForEach(controller.pairedDevices) { peer in
                    HStack {
                        Label(peer.name, systemImage: "ipad")
                        Spacer()
                        Button("Entkoppeln", role: .destructive) { controller.unpair(peer) }
                    }
                }
            }
            if controller.hasTrustedDevices {
                Section("Im WLAN ohne Rückfrage erlaubt") {
                    Button("Allen vertrauten Geräten das Vertrauen entziehen", role: .destructive,
                           action: controller.forgetTrustedDevices)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct PermissionBadge: View {
    let title: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
            if !granted { Button("Erlauben", action: action) }
        }
    }
}

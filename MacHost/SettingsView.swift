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
            RelaySettings(controller: controller)
                .tabItem { Label("Verbindung", systemImage: "network") }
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
            Section {
                Toggle("Mac wach halten, solange am Strom", isOn: $controller.keepsAwake)
                LabeledContent("Im WLAN aufwecken (Wake-on-LAN)") {
                    switch controller.wakesForNetworkAccess {
                    case true?: Label("An", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case false?: Label("Aus", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    case nil: Text("Unbekannt").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Erreichbarkeit")
            } footer: {
                Text("Wach halten: Der Bildschirm darf ausgehen, der Mac schläft aber nicht ein – so erreichst du ihn auch von unterwegs. Schläft er doch, kann ihn das iPad im selben WLAN wecken; dafür muss in den Systemeinstellungen › Batterie (bzw. Energie) › Optionen „Bei Netzwerkzugriff aufwachen“ eingeschaltet sein. Einen gesperrten Mac entsperrst du vom iPad aus mit deinem Passwort; nach Abmelden oder Neustart geht das nicht.")
            }
            .onAppear(perform: controller.refreshWakeSetting)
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

/// Cloudflare TURN for networks that block direct connections (VPN, company firewalls) – D16.
private struct RelaySettings: View {
    @ObservedObject var controller: HostController
    @State private var keyID = ""
    @State private var token = ""
    @State private var isSaving = false

    var body: some View {
        Form {
            Section {
                TextField("TURN-Key-ID", text: $keyID)
                    .font(.body.monospaced())
                SecureField(controller.hasTurnToken ? "API-Token (gespeichert – leer lassen zum Behalten)" : "API-Token",
                            text: $token)
                HStack {
                    if let status = controller.turnStatus {
                        Text(status).font(.caption).foregroundStyle(status.hasPrefix("Fehler") ? .red : .secondary)
                    }
                    Spacer()
                    if controller.hasTurnToken {
                        Button("Entfernen", role: .destructive, action: controller.removeTurnSettings)
                    }
                    Button("Speichern & testen") {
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
                Text("Relay für VPN und Firmennetze (Cloudflare TURN)")
            } footer: {
                Text("Wenn keine direkte Verbindung möglich ist, laufen die Daten verschlüsselt über Cloudflare. Der Token bleibt im Schlüsselbund dieses Macs; das iPad bekommt pro Sitzung nur kurzlebige Zugangsdaten.")
            }
            Section {
                Toggle("Nur über Relay verbinden (Test)", isOn: $controller.forcesRelay)
                    .disabled(!controller.hasTurnToken)
                Text("Erzwingt den Weg über Cloudflare, wie es ein strenges VPN tun würde. Die Verbindungsanzeige auf dem iPad zeigt dann „Relay (TURN)“.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { keyID = controller.turnKeyID }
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

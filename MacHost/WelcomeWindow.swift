import AppKit
import Combine
import MacRemoteKit
import SwiftUI

/// First-run guide: permissions, how to connect, authenticator, launch at login.
@MainActor
enum WelcomeWindow {
    private static var window: NSWindow?
    private static let doneKey = "onboardingDone"

    /// On launch: after a first install or when a permission is missing.
    static func showIfNeeded(controller: HostController) {
        controller.refreshPermissions()
        let missingPermission = !controller.hasScreenPermission || !controller.hasAccessibilityPermission
        if !UserDefaults.standard.bool(forKey: doneKey) || missingPermission {
            show(controller: controller)
        }
    }

    static func show(controller: HostController) {
        if window == nil {
            let hosting = NSHostingView(rootView: WelcomeView(controller: controller) { close() })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Willkommen bei MacRemote"
            window.contentView = hosting
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private static func close() {
        UserDefaults.standard.set(true, forKey: doneKey)
        window?.close()
    }
}

private struct WelcomeView: View {
    @ObservedObject var controller: HostController
    let onDone: () -> Void
    @State private var showsAuthenticator = false
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "display").font(.system(size: 36))
                VStack(alignment: .leading) {
                    Text("MacRemote Host").font(.title2.bold())
                    Text("Steuere diesen Mac vom iPad oder iPhone – im WLAN und von unterwegs.")
                        .foregroundStyle(.secondary)
                }
            }

            Step(number: 1, title: "Bildschirmaufnahme erlauben",
                 detail: "Damit das iPad deinen Bildschirm sieht. macOS startet die App danach eventuell neu.",
                 done: controller.hasScreenPermission, action: ("Erlauben …", controller.requestScreenPermission))
            Step(number: 2, title: "Bedienungshilfen erlauben",
                 detail: "Damit Maus und Tastatur vom iPad hier ankommen.",
                 done: controller.hasAccessibilityPermission,
                 action: ("Erlauben …", controller.requestAccessibilityPermission))
            Step(number: 3, title: "iPad oder iPhone verbinden",
                 detail: "Im selben WLAN: MacRemote öffnen, diesen Mac antippen und die Zahl hier bestätigen. Von unterwegs: „Mac hinzufügen“ mit der MacRemote-ID \(controller.macID).",
                 done: !controller.pairedDevices.isEmpty, action: nil)
            Step(number: 4, title: "Authenticator einrichten (optional)",
                 detail: "Zum Koppeln ohne jemanden am Mac und als zweiter Faktor bei Verbindungen von unterwegs.",
                 done: false, action: ("Einrichten …", { showsAuthenticator = true }))

            Toggle("Beim Anmelden automatisch starten", isOn: Binding(
                get: { controller.launchesAtLogin },
                set: { controller.setLaunchesAtLogin($0) }))

            HStack {
                Spacer()
                Button("Fertig", action: onDone).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onReceive(refresh) { _ in controller.refreshPermissions() }
        .sheet(isPresented: $showsAuthenticator) {
            VStack {
                AuthenticatorSetupView(controller: controller)
                Button("Schließen") { showsAuthenticator = false }.padding(.bottom)
            }
        }
    }
}

private struct Step: View {
    let number: Int
    let title: String
    let detail: String
    let done: Bool
    let action: (String, () -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title2)
                .foregroundStyle(done ? .green : .secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let action, !done {
                Button(action.0, action: action.1)
            }
        }
    }
}

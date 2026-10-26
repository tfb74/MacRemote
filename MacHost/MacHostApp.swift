import AppKit
import MacRemoteKit
import SwiftUI

/// Receives CloudKit's silent pushes and forwards them to the mailbox.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var onRemoteNotification: (() -> Void)?
    /// Work to finish before quitting, e.g. telling paired devices we are gone.
    static var onTerminate: (() async -> Void)?

    // SwiftUI menu bar apps skip applicationShouldTerminate, so finish the work here by
    // spinning the run loop for at most 3 s – quitting must never hang on iCloud.
    func applicationWillTerminate(_ notification: Notification) {
        guard let onTerminate = Self.onTerminate else { return }
        var done = false
        Task { @MainActor in
            await onTerminate()
            done = true
        }
        let deadline = Date().addingTimeInterval(3)
        while !done, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        Log.signaling.info("Quit: offline announcement \(done ? "sent" : "timed out", privacy: .public)")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.registerForRemoteNotifications()
        MainActor.assumeIsolated { WelcomeWindow.showIfNeeded(controller: .shared) }
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        Self.onRemoteNotification?()
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Log.signaling.error("Push registration failed: \(error.localizedDescription, privacy: .public)")
    }
}

@main
struct MacHostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = HostController.shared

    var body: some Scene {
        MenuBarExtra {
            HostMenuView(controller: controller)
        } label: {
            Image(systemName: controller.isConnected ? "display.and.arrow.down" : "display")
        }
        .menuBarExtraStyle(.window)

        Window("Authenticator einrichten", id: "authenticator") {
            AuthenticatorSetupView(controller: controller)
        }
        .windowResizability(.contentSize)
    }
}

struct HostMenuView: View {
    @ObservedObject var controller: HostController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MacRemote").font(.headline)
            Label(controller.statusText, systemImage: controller.statusIcon)
            Label(controller.cloudStatusText, systemImage: "icloud")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            HStack {
                Text("MacRemote-ID")
                Spacer()
                Text(controller.macID).font(.body.monospaced()).textSelection(.enabled)
            }
            Button("Authenticator einrichten …") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "authenticator")
            }
            Toggle("Code bei jeder Verbindung", isOn: $controller.requiresCodeEachSession)
            Toggle("Beim Anmelden starten", isOn: Binding(
                get: { controller.launchesAtLogin },
                set: { controller.setLaunchesAtLogin($0) }))
            if !controller.pairedDevices.isEmpty {
                Menu("Gekoppelte Geräte (\(controller.pairedDevices.count))") {
                    ForEach(controller.pairedDevices) { peer in
                        Button("\(peer.name) entkoppeln") { controller.unpair(peer) }
                    }
                }
            }

            Divider()

            PermissionRow(title: "Bildschirmaufnahme", granted: controller.hasScreenPermission,
                          action: controller.requestScreenPermission)
            PermissionRow(title: "Bedienungshilfen", granted: controller.hasAccessibilityPermission,
                          action: controller.requestAccessibilityPermission)

            if controller.hasTrustedDevices {
                Button("Vertrauten Geräten nicht mehr vertrauen", action: controller.forgetTrustedDevices)
            }

            Divider()

            if controller.canSendFiles {
                Button("Datei an iPad senden …", action: controller.chooseFilesToSend)
            }
            if let transfer = controller.transferStatus {
                Text(transfer).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }

            HStack {
                if controller.isConnected {
                    Button("Trennen", role: .destructive, action: controller.disconnect)
                }
                Button("Einführung …") { WelcomeWindow.show(controller: controller) }
                Spacer()
                Button("Beenden") { NSApp.terminate(nil) }
            }
        }
        .padding()
        .frame(width: 300)
        .onAppear(perform: controller.refreshPermissions)
    }
}

private struct PermissionRow: View {
    let title: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
            Spacer()
            if !granted {
                Button("Erlauben", action: action)
            }
        }
    }
}

extension HostController {
    var isConnected: Bool {
        if case .connected = status { return true }
        return false
    }

    var statusText: String {
        switch status {
        case .starting: return "Startet …"
        case .waiting: return "Bereit – warte auf iPad/iPhone"
        case let .connecting(name): return "Verbinde mit \(name) …"
        case let .connected(name): return "Verbunden mit \(name)"
        case let .error(message): return message
        }
    }

    var cloudStatusText: String {
        switch cloudStatus {
        case .starting: return "iCloud: verbinde …"
        case .ready: return "iCloud: von unterwegs erreichbar"
        case let .unavailable(reason): return "iCloud: \(reason)"
        }
    }

    var statusIcon: String {
        switch status {
        case .starting, .connecting: return "hourglass"
        case .waiting: return "antenna.radiowaves.left.and.right"
        case .connected: return "checkmark.circle"
        case .error: return "xmark.octagon"
        }
    }
}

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

        Settings {
            SettingsView(controller: controller)
        }

        Window("Set Up Authenticator", id: "authenticator") {
            AuthenticatorSetupView(controller: controller)
        }
        .windowResizability(.contentSize)
    }
}

struct HostMenuView: View {
    @ObservedObject var controller: HostController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "MacRemote").font(.headline)
                Spacer()
                Text("Version \(AppVersion.display)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Label(controller.statusText, systemImage: controller.statusIcon)
            Label(controller.cloudStatusText, systemImage: "icloud")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text("MacRemote ID").foregroundStyle(.secondary)
                Spacer()
                Text(controller.macID).font(.body.monospaced()).textSelection(.enabled)
            }

            // Only what blocks remote control belongs here; the rest is in the settings.
            if !controller.hasScreenPermission || !controller.hasAccessibilityPermission {
                Divider()
                PermissionRow(title: "Screen Recording", granted: controller.hasScreenPermission,
                              action: controller.requestScreenPermission)
                PermissionRow(title: "Accessibility", granted: controller.hasAccessibilityPermission,
                              action: controller.requestAccessibilityPermission)
            }

            if controller.canSendFiles || controller.transferStatus != nil {
                Divider()
            }
            if controller.canSendFiles {
                Button("Send File to iPad …", action: controller.chooseFilesToSend)
            }
            if let transfer = controller.transferStatus {
                Text(transfer).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }

            Divider()

            HStack {
                if controller.isConnected {
                    Button("Disconnect", role: .destructive, action: controller.disconnect)
                }
                SettingsLink { Text("Settings …") }
                    .simultaneousGesture(TapGesture().onEnded { NSApp.activate(ignoringOtherApps: true) })
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding()
        .frame(width: 300)
        .onAppear(perform: controller.refreshPermissions)
    }
}

private struct PermissionRow: View {
    let title: LocalizedStringKey
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
            Spacer()
            if !granted {
                Button("Allow", action: action)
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
        case .starting: return String(localized: "Starting …", comment: "Menu status.")
        case .waiting: return String(localized: "Ready – waiting for iPad/iPhone", comment: "Menu status.")
        case let .connecting(name): return String(localized: "Connecting to \(name) …", comment: "Menu status; argument is the device name.")
        case let .connected(name): return String(localized: "Connected to \(name)", comment: "Menu status; argument is the device name.")
        case let .error(message): return message
        }
    }

    var cloudStatusText: String {
        switch cloudStatus {
        case .starting: return String(localized: "iCloud: connecting …", comment: "Menu status line for the iCloud relay.")
        case .ready: return String(localized: "iCloud: reachable from anywhere", comment: "Menu status line for the iCloud relay.")
        case let .unavailable(reason): return String(localized: "iCloud: \(reason)", comment: "Menu status line; argument is the reason why iCloud is unavailable.")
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

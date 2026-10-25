import SwiftUI

@main
struct MacHostApp: App {
    @StateObject private var controller = HostController()

    var body: some Scene {
        MenuBarExtra {
            HostMenuView(controller: controller)
        } label: {
            Image(systemName: controller.isConnected ? "display.and.arrow.down" : "display")
        }
        .menuBarExtraStyle(.window)
    }
}

struct HostMenuView: View {
    @ObservedObject var controller: HostController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MacRemote").font(.headline)
            Label(controller.statusText, systemImage: controller.statusIcon)

            Divider()

            PermissionRow(title: "Bildschirmaufnahme", granted: controller.hasScreenPermission,
                          action: controller.requestScreenPermission)
            PermissionRow(title: "Bedienungshilfen", granted: controller.hasAccessibilityPermission,
                          action: controller.requestAccessibilityPermission)

            if controller.hasTrustedDevices {
                Button("Vertrauten Geräten nicht mehr vertrauen", action: controller.forgetTrustedDevices)
            }

            Divider()

            HStack {
                if controller.isConnected {
                    Button("Trennen", role: .destructive, action: controller.disconnect)
                }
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

    var statusIcon: String {
        switch status {
        case .starting, .connecting: return "hourglass"
        case .waiting: return "antenna.radiowaves.left.and.right"
        case .connected: return "checkmark.circle"
        case .error: return "xmark.octagon"
        }
    }
}

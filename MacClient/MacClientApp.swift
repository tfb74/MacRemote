import AppKit
import MacRemoteKit
import SwiftUI

/// Receives CloudKit's silent pushes and forwards them to the mailbox.
final class MacClientDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.registerForRemoteNotifications()
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        RemoteNotifications.onReceive?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// The Mac client (M7, D32): the same host list, pairing and session logic as on the iPad,
/// with a session window driven by mouse and keyboard.
@main
struct MacClientApp: App {
    @NSApplicationDelegateAdaptor(MacClientDelegate.self) private var appDelegate
    @State private var acceptedTerms = LegalConsent.isAccepted

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                HostListView()
            }
            .frame(minWidth: 560, minHeight: 420)
            // Asked once before first use; again only when the documents change in substance (D26).
            .sheet(isPresented: .constant(!acceptedTerms)) {
                LegalConsentView { acceptedTerms = true }
                    .padding(32)
                    .frame(width: 560)
                    .interactiveDismissDisabled()
            }
        }
        .windowToolbarStyle(.unified)
    }
}

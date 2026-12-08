import MacRemoteKit
import SwiftUI
import UIKit

/// Receives CloudKit's silent pushes and forwards them to the mailbox.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        RemoteNotifications.onReceive?()
        completionHandler(.newData)
    }
}

/// The session screen of this platform, pushed from the host list.
typealias SessionScreen = SessionView

@main
struct RemoteClientApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var acceptedTerms = LegalConsent.isAccepted

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                HostListView()
            }
            // Asked once before first use; again only when the documents change in substance (D26).
            .fullScreenCover(isPresented: .constant(!acceptedTerms)) {
                LegalConsentView { acceptedTerms = true }
                    .padding(32)
                    .frame(maxWidth: 560)
            }
        }
    }
}

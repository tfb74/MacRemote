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
        if !UserDefaults.standard.bool(forKey: doneKey) || missingPermission || !LegalConsent.isAccepted {
            show(controller: controller)
        }
    }

    static func show(controller: HostController) {
        if window == nil {
            let hosting = NSHostingView(rootView: WelcomeView(controller: controller) { close() })
            // Height follows the content: translations differ in length.
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = String(localized: "Welcome to MacRemote", comment: "Title of the first-run window.")
            window.contentView = hosting
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Follows the content after it changed (consent → steps), keeping the top edge in place.
    static func fitToContent() {
        guard let window, let content = window.contentView else { return }
        let frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize))
        let old = window.frame
        window.setFrame(NSRect(x: old.minX, y: old.maxY - frame.height, width: frame.width, height: frame.height),
                        display: true, animate: true)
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
    @State private var accepted = LegalConsent.isAccepted
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        if accepted {
            steps
        } else {
            // Nothing else until the user agrees; the host refuses connections until then (D26).
            LegalConsentView {
                accepted = true
                DispatchQueue.main.async(execute: WelcomeWindow.fitToContent)
            }
                .padding(24)
                .frame(width: 520)
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "display").font(.system(size: 36))
                VStack(alignment: .leading) {
                    Text(verbatim: "MacRemote Host").font(.title2.bold())
                    Text("Control this Mac from your iPad or iPhone – on Wi-Fi and from anywhere.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Step(number: 1, title: "Allow Screen Recording",
                 detail: "So the iPad can see your screen. macOS may restart the app afterwards.",
                 done: controller.hasScreenPermission, action: ("Allow …", controller.requestScreenPermission))
            Step(number: 2, title: "Allow Accessibility",
                 detail: "So mouse and keyboard from the iPad arrive here.",
                 done: controller.hasAccessibilityPermission,
                 action: ("Allow …", controller.requestAccessibilityPermission))
            Step(number: 3, title: "Connect iPad or iPhone",
                 detail: "On the same Wi-Fi: open MacRemote, tap this Mac and confirm the number here. From anywhere: “Add Mac” with the MacRemote ID \(controller.macID).",
                 done: !controller.pairedDevices.isEmpty, action: nil)
            Step(number: 4, title: "Set up authenticator (optional)",
                 detail: "For pairing without anyone at the Mac and as a second factor for connections from anywhere.",
                 done: false, action: ("Set Up …", { showsAuthenticator = true }))

            Toggle("Start automatically at login", isOn: Binding(
                get: { controller.launchesAtLogin },
                set: { controller.setLaunchesAtLogin($0) }))

            HStack {
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onReceive(refresh) { _ in controller.refreshPermissions() }
        .sheet(isPresented: $showsAuthenticator) {
            VStack {
                AuthenticatorSetupView(controller: controller)
                Button("Close") { showsAuthenticator = false }.padding(.bottom)
            }
        }
    }
}

private struct Step: View {
    let number: Int
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let done: Bool
    let action: (LocalizedStringKey, () -> Void)?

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

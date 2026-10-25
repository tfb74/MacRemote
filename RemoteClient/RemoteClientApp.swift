import MacRemoteKit
import Network
import SwiftUI
import UIKit

/// Receives CloudKit's silent pushes and forwards them to the mailbox.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var onRemoteNotification: (() -> Void)?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        Self.onRemoteNotification?()
        completionHandler(.newData)
    }
}

@main
struct RemoteClientApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                HostListView()
            }
        }
    }
}

/// How a session reaches the Mac.
enum ConnectionRoute: Hashable {
    case lan(NWEndpoint)
    case cloud(deviceID: String)

    var isCloud: Bool {
        if case .cloud = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .lan: return "Lokal"
        case .cloud: return "Über iCloud"
        }
    }
}

struct SessionTarget: Hashable {
    let name: String
    let route: ConnectionRoute
}

/// A Mac found via Bonjour, iCloud or both (matched by name).
struct RemoteHost: Identifiable {
    let name: String
    var endpoint: NWEndpoint?
    var cloudDevice: CloudDevice?

    var id: String { name }
    var isCloudOnline: Bool { cloudDevice?.isOnline == true }

    /// LAN when possible: Bonjour signaling is instant, CloudKit takes seconds.
    var preferredRoute: ConnectionRoute? {
        if let endpoint { return .lan(endpoint) }
        if let cloudDevice, cloudDevice.isOnline { return .cloud(deviceID: cloudDevice.id) }
        return nil
    }
}

@MainActor
final class HostBrowser: ObservableObject {
    @Published private(set) var hosts: [RemoteHost] = []
    @Published private(set) var cloudStatus: CloudKitMailbox.Status = .starting

    let mailbox = CloudKitMailbox()
    private let browser = BonjourBrowser()
    private var lanHosts: [DiscoveredHost] = []
    private var cloudHosts: [CloudDevice] = []

    init() {
        browser.onChange = { [weak self] hosts in
            self?.lanHosts = hosts
            self?.merge()
        }
        mailbox.onDevicesChange = { [weak self] devices in
            self?.cloudHosts = devices.filter { $0.kind == .mac }
            self?.merge()
        }
        mailbox.onStatusChange = { [weak self] status in self?.cloudStatus = status }
        AppDelegate.onRemoteNotification = { [weak self] in self?.mailbox.handleRemoteNotification() }
        // The client only listens; it does not announce itself.
        mailbox.start(name: nil, kind: .mobile)
    }

    func start() {
        browser.start()
        mailbox.refresh()
    }

    func stop() { browser.stop() }

    private func merge() {
        var byName: [String: RemoteHost] = [:]
        for device in cloudHosts {
            byName[device.name] = RemoteHost(name: device.name, endpoint: nil, cloudDevice: device)
        }
        for host in lanHosts {
            byName[host.name, default: RemoteHost(name: host.name)].endpoint = host.endpoint
        }
        hosts = byName.values.sorted { $0.name < $1.name }
    }
}

struct HostListView: View {
    @StateObject private var browser = HostBrowser()

    var body: some View {
        List {
            Section {
                ForEach(browser.hosts) { host in
                    HostRow(host: host)
                }
            } footer: {
                Text(footerText)
            }
        }
        .overlay {
            if browser.hosts.isEmpty {
                ContentUnavailableView("Suche Macs …", systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text("Starte MacRemote Host auf deinem Mac."))
            }
        }
        .navigationTitle("MacRemote")
        .navigationDestination(for: SessionTarget.self) { target in
            SessionView(target: target, mailbox: browser.mailbox)
        }
        .refreshable { browser.mailbox.refresh() }
        .onAppear(perform: browser.start)
        .onDisappear(perform: browser.stop)
    }

    private var footerText: String {
        switch browser.cloudStatus {
        case .ready: return "Macs im selben Netzwerk und Macs deiner Apple-ID (über iCloud) erscheinen hier."
        case .starting: return "Macs im selben Netzwerk erscheinen hier. iCloud wird verbunden …"
        case let .unavailable(reason): return "Nur lokales Netzwerk – iCloud nicht verfügbar: \(reason)"
        }
    }
}

private struct HostRow: View {
    let host: RemoteHost

    var body: some View {
        Group {
            if let route = host.preferredRoute {
                NavigationLink(value: SessionTarget(name: host.name, route: route)) { label }
            } else {
                label.foregroundStyle(.secondary)
            }
        }
        .contextMenu {
            if let endpoint = host.endpoint {
                NavigationLink("Lokal verbinden", value: SessionTarget(name: host.name, route: .lan(endpoint)))
            }
            if let device = host.cloudDevice, device.isOnline {
                NavigationLink("Über iCloud verbinden", value: SessionTarget(name: host.name, route: .cloud(deviceID: device.id)))
            }
        }
    }

    private var label: some View {
        HStack {
            Label(host.name, systemImage: "desktopcomputer")
            Spacer()
            if host.endpoint != nil {
                Image(systemName: "wifi").foregroundStyle(.secondary)
            }
            if host.cloudDevice != nil {
                Image(systemName: host.isCloudOnline ? "icloud" : "icloud.slash").foregroundStyle(.secondary)
            }
        }
    }
}

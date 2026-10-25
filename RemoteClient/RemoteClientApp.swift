import MacRemoteKit
import SwiftUI

@main
struct RemoteClientApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                HostListView()
            }
        }
    }
}

@MainActor
final class HostBrowser: ObservableObject {
    @Published private(set) var hosts: [DiscoveredHost] = []
    private let browser = BonjourBrowser()

    init() {
        browser.onChange = { [weak self] hosts in self?.hosts = hosts }
    }

    func start() { browser.start() }
    func stop() { browser.stop() }
}

struct HostListView: View {
    @StateObject private var browser = HostBrowser()

    var body: some View {
        List {
            Section {
                ForEach(browser.hosts) { host in
                    NavigationLink(value: host) {
                        Label(host.name, systemImage: "desktopcomputer")
                    }
                }
            } footer: {
                Text("Macs mit laufendem MacRemote Host im selben Netzwerk erscheinen hier.")
            }
        }
        .overlay {
            if browser.hosts.isEmpty {
                ContentUnavailableView("Suche Macs …", systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text("Starte MacRemote Host auf deinem Mac."))
            }
        }
        .navigationTitle("MacRemote")
        .navigationDestination(for: DiscoveredHost.self) { host in
            SessionView(host: host)
        }
        .onAppear(perform: browser.start)
        .onDisappear(perform: browser.stop)
    }
}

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

/// How a session reaches the Mac.
enum ConnectionRoute: Hashable {
    /// `host` is the paired Mac whose key the LAN handshake must prove; nil only for pairing.
    case lan(NWEndpoint, host: PairedPeer?)
    case cloud(deviceID: String)

    var isCloud: Bool {
        if case .cloud = self { return true }
        return false
    }
}

struct SessionTarget: Hashable {
    let name: String
    let route: ConnectionRoute
    /// Unpaired Mac in the LAN: pair by number comparison first (D14).
    var needsPairing = false
}

/// A Mac found via Bonjour, paired over iCloud, or both (matched by the TXT device ID).
struct RemoteHost: Identifiable {
    /// The device ID (or Bonjour name for a Mac without one): two Macs may share a name.
    let key: String
    let name: String
    var endpoint: NWEndpoint?
    var paired: PairedPeer?
    var announcement: HostAnnouncement?

    var id: String { key }
    var isCloudOnline: Bool { announcement?.isOnline == true }

    /// LAN when possible: Bonjour signaling is instant, the iCloud relay takes seconds.
    var preferredRoute: ConnectionRoute? {
        if let endpoint { return .lan(endpoint, host: paired) }
        if let paired, isCloudOnline { return .cloud(deviceID: paired.id) }
        return nil
    }
}

@MainActor
final class HostBrowser: ObservableObject {
    @Published private(set) var hosts: [RemoteHost] = []
    @Published private(set) var cloudStatus: RelayMailbox.Status = .starting
    /// Name of a Mac whose pairing the Keychain refused to remove.
    @Published var forgetFailedName: String?

    let relay = RelayMailbox(role: .client)
    private let browser = BonjourBrowser()
    private var lanHosts: [DiscoveredHost] = []

    init() {
        browser.onChange = { [weak self] hosts in
            self?.lanHosts = hosts
            self?.merge()
        }
        relay.deviceName = UIDevice.current.name
        relay.onPeersChange = { [weak self] _ in self?.merge() }
        relay.onHostsChange = { [weak self] in self?.merge() }
        relay.onStatusChange = { [weak self] status in self?.cloudStatus = status }
        AppDelegate.onRemoteNotification = { [weak self] in self?.relay.refresh() }
        relay.start()
    }

    func start() {
        browser.start()
        relay.refresh()
    }

    func stop() { browser.stop() }

    /// After a wake packet: look for the Mac a few times while it boots its network.
    func lookAgainSoon() {
        for delay in [5.0, 12, 25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.browser.stop()
                self?.browser.start()
                self?.relay.refresh()
            }
        }
    }

    func forget(_ host: RemoteHost) {
        if let peer = host.paired {
            guard relay.removePeer(id: peer.id) else {
                forgetFailedName = host.name
                return
            }
            WakeSender.remove(for: peer.id)
            UserDefaults.standard.removeObject(forKey: "noCode.\(peer.id)")
        }
    }

    /// One row per Mac, matched by device ID (from the Bonjour TXT record). The ID is public, so a
    /// match only picks the row; the connection itself checks the paired key (D20).
    private func merge() {
        var byKey: [String: RemoteHost] = [:]
        for peer in relay.peers where peer.confirmed {
            byKey[peer.id] = RemoteHost(key: peer.id, name: DisplayName.sanitized(peer.name), paired: peer,
                                        announcement: relay.hosts[peer.id])
        }
        for host in lanHosts {
            let key = host.deviceID ?? "lan:\(host.name)"
            byKey[key, default: RemoteHost(key: key, name: DisplayName.sanitized(host.name))].endpoint = host.endpoint
        }
        hosts = byKey.values.sorted { $0.name < $1.name }
    }
}

struct HostListView: View {
    @StateObject private var browser = HostBrowser()
    @State private var showsAddMac = false
    @State private var shownDocument: LegalDocument?
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                ForEach(browser.hosts) { host in
                    HostRow(host: host, onForget: { browser.forget(host) }, onWake: browser.lookAgainSoon)
                }
            } footer: {
                Text(footerText)
            }
        }
        .overlay {
            if browser.hosts.isEmpty {
                ContentUnavailableView {
                    Label("No Mac yet", systemImage: "desktopcomputer")
                } description: {
                    Text("Macs on the same Wi-Fi appear automatically. To connect from afar, add a Mac with its MacRemote ID and authenticator code.")
                } actions: {
                    Button("Add Mac") { showsAddMac = true }.buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle(Text(verbatim: "MacRemote"))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    // iOS switches an app's language only in Settings (MacRemote › Language); this opens that page.
                    Button("Language", systemImage: "globe") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    Divider()
                    ForEach(LegalDocument.allCases) { document in
                        Button(document.title, systemImage: "doc.text") { shownDocument = document }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Text("Version \(AppVersion.display)")
                } label: {
                    Label("About", systemImage: "info.circle")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showsAddMac = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showsAddMac) {
            AddMacView(relay: browser.relay)
        }
        .sheet(item: $shownDocument) { LegalDocumentSheet(document: $0) }
        .alert("Could Not Remove", isPresented: Binding(get: { browser.forgetFailedName != nil },
                                                        set: { if !$0 { browser.forgetFailedName = nil } })) {
            Button("OK") {}
        } message: {
            Text("\(browser.forgetFailedName ?? "") stays paired because the Keychain could not be changed. Try again later.",
                 comment: "Alert when removing a Mac failed; argument is the Mac name.")
        }
        .navigationDestination(for: SessionTarget.self) { target in
            SessionView(target: target, relay: browser.relay)
        }
        .refreshable { browser.relay.refresh() }
        .onAppear(perform: browser.start)
        .onDisappear(perform: browser.stop)
    }

    private var footerText: LocalizedStringKey {
        switch browser.cloudStatus {
        case .ready: return "Macs on the same Wi-Fi and paired Macs (via iCloud) appear here."
        case .starting: return "Macs on the same Wi-Fi appear here. Connecting to iCloud …"
        case let .unavailable(reason): return "Local Wi-Fi only – iCloud unavailable: \(reason)"
        }
    }
}

private struct HostRow: View {
    let host: RemoteHost
    let onForget: () -> Void
    let onWake: () -> Void
    @State private var wakeSentAt: Date?

    private var wakeInfo: WakeInfo? { host.paired.flatMap { WakeSender.info(for: $0.id) } }

    var body: some View {
        Group {
            if let route = host.preferredRoute {
                NavigationLink(value: SessionTarget(name: host.name, route: route, needsPairing: host.paired == nil)) { label }
            } else if wakeInfo != nil {
                // Offline but known: a tap sends a Wake-on-LAN packet (only works in the same network).
                Button(action: wake) { label }
                    .foregroundStyle(.primary)
            } else {
                label.foregroundStyle(.secondary)
            }
        }
        .contextMenu {
            if wakeInfo != nil {
                Button("Wake (on Wi-Fi)", systemImage: "power", action: wake)
            }
            if let endpoint = host.endpoint {
                NavigationLink("Connect locally", value: SessionTarget(name: host.name, route: .lan(endpoint, host: host.paired),
                                                                       needsPairing: host.paired == nil))
            }
            if let peer = host.paired, host.isCloudOnline {
                NavigationLink("Connect via iCloud", value: SessionTarget(name: host.name, route: .cloud(deviceID: peer.id)))
            }
            if host.paired != nil {
                Button("Remove pairing", role: .destructive, action: onForget)
            }
        }
    }

    /// Says what a tap does, so nobody expects iCloud and silently gets the LAN.
    private var subtitle: LocalizedStringKey {
        switch host.preferredRoute {
        case .lan where host.paired == nil: return "On Wi-Fi · tap to pair"
        case .lan: return "Connects locally over Wi-Fi · long-press for iCloud"
        case .cloud: return "Connects via iCloud"
        case nil where wakeSentAt.map({ Date().timeIntervalSince($0) < 60 }) == true:
            return "Wake signal sent – the Mac will appear shortly if it is on the same Wi-Fi"
        case nil where wakeInfo != nil: return "Asleep or offline · tap to wake (on Wi-Fi)"
        case nil: return "Offline"
        }
    }

    private func wake() {
        guard let info = wakeInfo else { return }
        WakeSender.wake(info)
        wakeSentAt = Date()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onWake()
    }

    private var label: some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.name)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "desktopcomputer")
            }
            Spacer()
            if host.endpoint != nil {
                Image(systemName: "wifi").foregroundStyle(.secondary)
            }
            if host.paired != nil {
                Image(systemName: host.isCloudOnline ? "icloud" : "icloud.slash").foregroundStyle(.secondary)
            }
        }
    }
}

/// Pairs a Mac via its MacRemote ID and the current authenticator code (D13).
private struct AddMacView: View {
    let relay: RelayMailbox
    @Environment(\.dismiss) private var dismiss
    @State private var macID = ""
    @State private var code = ""
    @State private var isPairing = false
    @State private var comparisonCode: String?
    @State private var error: String?

    private var normalizedID: String? { PairingCode.normalize(macID) }
    private var digits: String { code.filter(\.isNumber) }
    /// Pairing needs the code and a confirmation of the number on the Mac (D20).
    private var isValid: Bool { normalizedID != nil && digits.count == 6 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("MacRemote ID, e.g. K7QM-4XPA", text: $macID)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    TextField("Authenticator code", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.body.monospaced())
                } footer: {
                    Text("The ID is shown in the MacRemote Host menu, the code in your authenticator app. Afterwards the Mac shows the same number as here – confirm it there.")
                }
                if let comparisonCode {
                    Section {
                        VStack(spacing: 8) {
                            Text(comparisonCode).font(.system(size: 44, weight: .semibold, design: .monospaced))
                            Text("Confirm on the Mac that it shows the same number.").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
            }
            .navigationTitle("Add Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // The system close glyph leaves room for the title on narrow screens (closed iPhone Duo).
                    if #available(iOS 26.0, *) {
                        Button(role: .cancel) { dismiss() }
                    } else {
                        Button("Cancel") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isPairing {
                        ProgressView()
                    } else {
                        Button("Pair", action: pair).disabled(!isValid)
                    }
                }
            }
        }
    }

    private func pair() {
        guard let id = normalizedID else { return }
        isPairing = true
        error = nil
        comparisonCode = nil
        Task {
            do {
                _ = try await relay.pair(macID: id, code: digits) { comparisonCode = $0 }
                dismiss()
            } catch {
                self.error = error.localizedDescription
                comparisonCode = nil
                isPairing = false
            }
        }
    }
}

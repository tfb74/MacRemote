import Foundation

// Texts the Mac sends to the iPad as keys plus arguments (D23): the iPad words them in its own
// language. The wire format is flat and tolerant (`{"id":"lockedOut","minutes":4}`); an id this
// version does not know decodes to `.unknown`, so later additions never break an older peer.

/// Why the Mac refused a connection or a pairing.
public enum DenialReason: Equatable, Sendable {
    case pairingCodeMissing, wrongCode, codeReused, lockedOut(minutes: Int)
    case pairingBusy, pairingTimedOut, rejectedOnMac, deviceIDTaken
    case notPaired, sessionExpired, macNotReady
    /// An id from a newer peer; callers fall back to the plain text that travels along.
    case unknown(String)

    /// The text in the current app language.
    public var text: String { text(in: KitLocalization.bundle) }

    func text(in bundle: Bundle, locale: Locale = .current) -> String {
        switch self {
        case .pairingCodeMissing:
            return String(localized: "Enter the code from your authenticator app to pair.", bundle: bundle, locale: locale,
                          comment: "Refusal reason: pairing needs the authenticator code.")
        case .wrongCode:
            return String(localized: "Wrong code.", bundle: bundle, locale: locale, comment: "Refusal reason.")
        case .codeReused:
            return String(localized: "This code has already been used. Please wait for the next one.", bundle: bundle, locale: locale,
                          comment: "Refusal reason: authenticator codes work once.")
        case let .lockedOut(minutes):
            return String(localized: "Too many failed attempts. Please wait \(minutes) minutes.", bundle: bundle, locale: locale,
                          comment: "Refusal reason after repeated wrong codes; plural in minutes.")
        case .pairingBusy:
            return String(localized: "Another pairing is already waiting on the Mac. Please try again in a moment.", bundle: bundle, locale: locale,
                          comment: "Refusal reason: only one pairing dialog at a time.")
        case .pairingTimedOut:
            return String(localized: "Pairing timed out.", bundle: bundle, locale: locale, comment: "Refusal reason.")
        case .rejectedOnMac:
            return String(localized: "Declined on the Mac.", bundle: bundle, locale: locale,
                          comment: "Refusal reason: the person at the Mac declined the pairing.")
        case .deviceIDTaken:
            return String(localized: "This device ID is already paired with a different device on the Mac.", bundle: bundle, locale: locale,
                          comment: "Refusal reason.")
        case .notPaired:
            return String(localized: "This device is not (or no longer) paired with the Mac.", bundle: bundle, locale: locale,
                          comment: "Refusal reason.")
        case .sessionExpired:
            return String(localized: "Session expired. Please enter the code again.", bundle: bundle, locale: locale,
                          comment: "Refusal reason: the saved session token is no longer valid.")
        case .macNotReady:
            return String(localized: "Mac not ready.", bundle: bundle, locale: locale, comment: "Refusal reason.")
        case let .unknown(id):
            return id
        }
    }
}

/// A message from the Mac about capture or files.
public enum HostNotice: Equatable, Sendable {
    case captureNotPermitted
    /// `detail` is the error text of the Mac, in the Mac's language.
    case captureFailed(detail: String)
    case fileSavedOnMac(name: String)
    /// Remote input on MacRemote's own windows (settings, authenticator, pairing) is blocked (D27).
    case hostWindowsLocalOnly
    case unknown(String)

    public var text: String { text(in: KitLocalization.bundle) }

    func text(in bundle: Bundle, locale: Locale = .current) -> String {
        switch self {
        case .captureNotPermitted:
            return String(localized: "The Mac has not yet allowed MacRemote to record the screen (System Settings → Privacy & Security).",
                          bundle: bundle, locale: locale, comment: "Notice from the Mac. 'Screen Recording' is the Apple term.")
        case let .captureFailed(detail):
            return String(localized: "Screen recording failed on the Mac: \(detail)", bundle: bundle, locale: locale,
                          comment: "Notice from the Mac; the detail is the Mac's own error text.")
        case let .fileSavedOnMac(name):
            return String(localized: "“\(name)” is on the Mac in Downloads › MacRemote.", bundle: bundle, locale: locale,
                          comment: "Info after sending a file to the Mac. The Mac chooses the folder name.")
        case .hostWindowsLocalOnly:
            return String(localized: "MacRemote’s own windows on the Mac can only be used by someone at the Mac.", bundle: bundle,
                          locale: locale, comment: "Notice when a remote click or key hits the host app's settings or dialogs.")
        case let .unknown(id):
            return id
        }
    }
}

public extension Optional where Wrapped == DenialReason {
    /// The key's text in the current language, or `fallback` (the Mac's own wording) for no or an unknown key.
    func displayText(fallback: String) -> String {
        guard let self else { return fallback }
        if case .unknown = self { return fallback }
        return self.text
    }
}

public extension Optional where Wrapped == HostNotice {
    func displayText(fallback: String) -> String {
        guard let self else { return fallback }
        if case .unknown = self { return fallback }
        return self.text
    }
}

// MARK: Codable

private struct WireKey: Codable {
    var id: String
    var minutes: Int?
    var detail: String?
    var name: String?
}

extension DenialReason: Codable {
    private static let simple: [String: DenialReason] = [
        "pairingCodeMissing": .pairingCodeMissing, "wrongCode": .wrongCode, "codeReused": .codeReused,
        "pairingBusy": .pairingBusy, "pairingTimedOut": .pairingTimedOut, "rejectedOnMac": .rejectedOnMac,
        "deviceIDTaken": .deviceIDTaken, "notPaired": .notPaired, "sessionExpired": .sessionExpired,
        "macNotReady": .macNotReady,
    ]

    public init(from decoder: Decoder) throws {
        let wire = try WireKey(from: decoder)
        if let known = Self.simple[wire.id] {
            self = known
        } else if wire.id == "lockedOut", let minutes = wire.minutes {
            self = .lockedOut(minutes: minutes)
        } else {
            self = .unknown(wire.id)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var wire: WireKey
        switch self {
        case let .lockedOut(minutes): wire = WireKey(id: "lockedOut", minutes: minutes)
        case let .unknown(id): wire = WireKey(id: id)
        default:
            let id = Self.simple.first { $0.value == self }?.key ?? "unknown"
            wire = WireKey(id: id)
        }
        try wire.encode(to: encoder)
    }
}

extension HostNotice: Codable {
    public init(from decoder: Decoder) throws {
        let wire = try WireKey(from: decoder)
        switch (wire.id, wire.detail, wire.name) {
        case ("captureNotPermitted", _, _): self = .captureNotPermitted
        case ("hostWindowsLocalOnly", _, _): self = .hostWindowsLocalOnly
        case let ("captureFailed", detail?, _): self = .captureFailed(detail: detail)
        case let ("fileSavedOnMac", _, name?): self = .fileSavedOnMac(name: name)
        default: self = .unknown(wire.id)
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .captureNotPermitted: try WireKey(id: "captureNotPermitted").encode(to: encoder)
        case .hostWindowsLocalOnly: try WireKey(id: "hostWindowsLocalOnly").encode(to: encoder)
        case let .captureFailed(detail): try WireKey(id: "captureFailed", detail: detail).encode(to: encoder)
        case let .fileSavedOnMac(name): try WireKey(id: "fileSavedOnMac", name: name).encode(to: encoder)
        case let .unknown(id): try WireKey(id: id).encode(to: encoder)
        }
    }
}

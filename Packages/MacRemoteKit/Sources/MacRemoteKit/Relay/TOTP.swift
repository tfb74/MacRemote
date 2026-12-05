import CryptoKit
import Foundation

/// Time-based one-time passwords (RFC 6238) as used by authenticator apps:
/// HMAC-SHA1, 6 digits, 30-second steps.
public struct TOTP {
    public let secret: Data
    public let digits: Int
    public let period: TimeInterval

    public init(secret: Data, digits: Int = 6, period: TimeInterval = 30) {
        self.secret = secret
        self.digits = digits
        self.period = period
    }

    /// A new random 160-bit secret, the length RFC 4226 recommends.
    public static func generateSecret() -> Data {
        Data((0..<20).map { _ in UInt8.random(in: .min ... .max) })
    }

    public func step(at date: Date) -> UInt64 {
        UInt64(date.timeIntervalSince1970 / period)
    }

    public func code(at date: Date = Date()) -> String {
        code(forStep: step(at: date))
    }

    public func code(forStep step: UInt64) -> String {
        var counter = step.bigEndian
        let message = Data(bytes: &counter, count: 8)
        let mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: secret)))
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let binary = (UInt32(mac[offset] & 0x7f) << 24) | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])
        let value = binary % UInt32(pow(10, Double(digits)))
        return String(format: "%0\(digits)d", value)
    }

    /// Returns the matching time step, allowing one step of clock drift either way.
    public func matchingStep(for code: String, at date: Date = Date()) -> UInt64? {
        let current = step(at: date)
        let candidates = [current, current &- 1, current + 1]
        return candidates.first { self.code(forStep: $0) == code }
    }

    /// otpauth:// URI for the QR code that authenticator apps scan.
    public func provisioningURI(account: String, issuer: String = "MacRemote") -> String {
        var components = URLComponents()
        components.scheme = "otpauth"
        components.host = "totp"
        components.path = "/\(issuer):\(account)"
        components.queryItems = [
            URLQueryItem(name: "secret", value: Base32.encode(secret)),
            URLQueryItem(name: "issuer", value: issuer),
            URLQueryItem(name: "algorithm", value: "SHA1"),
            URLQueryItem(name: "digits", value: String(digits)),
            URLQueryItem(name: "period", value: String(Int(period))),
        ]
        return components.string ?? ""
    }
}

/// RFC 4648 Base32 (no padding), the secret format of authenticator apps.
public enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public static func encode(_ data: Data) -> String {
        var output = ""
        var buffer = 0
        var bits = 0
        for byte in data {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                output.append(alphabet[(buffer >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { output.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return output
    }

    public static func decode(_ string: String) -> Data? {
        var output = Data()
        var buffer = 0
        var bits = 0
        for character in string.uppercased() where character != "=" && character != " " {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5) | index
            bits += 5
            if bits >= 8 {
                output.append(UInt8((buffer >> (bits - 8)) & 0xff))
                bits -= 8
            }
        }
        return output
    }
}

/// Host-side check of entered codes: one-time use and a lockout that doubles with every round of
/// failures (1 min, 2 min, 4 min … up to 1 h), so guessing 6 digits stays hopeless (D20).
/// Pairing attempts – open to anyone who knows the MacRemote ID – count separately from session
/// codes of paired devices, so strangers cannot lock the owner out of their sessions.
public final class TOTPGuard {
    public enum Purpose: String, Hashable, Codable {
        case pairing
        case session
    }

    private let totp: TOTP
    private var lastUsedStep: UInt64 = 0
    private var buckets: [Purpose: Bucket] = [:]
    public let maxFailures = 5
    public let baseLockout: TimeInterval = 60
    public let maxLockout: TimeInterval = 60 * 60

    private struct Bucket: Codable {
        var failures = 0
        var lockouts = 0
        var lockedUntil = Date.distantPast
    }

    private struct State: Codable {
        var lastUsedStep: UInt64
        var buckets: [Purpose: Bucket]
    }

    /// Restores lockouts and the last used code from `state`, so a restart (update, reboot,
    /// language switch) neither resets a lockout nor makes a used code valid again (D27).
    public init(totp: TOTP, state: Data? = nil) {
        self.totp = totp
        if let state, let saved = try? JSONDecoder().decode(State.self, from: state) {
            lastUsedStep = saved.lastUsedStep
            buckets = saved.buckets
        }
    }

    /// Everything a restart must keep; store it after each `check`.
    public var state: Data {
        (try? JSONEncoder().encode(State(lastUsedStep: lastUsedStep, buckets: buckets))) ?? Data()
    }

    public enum Result: Equatable {
        case accepted
        case wrongCode
        case reused
        case lockedOut
    }

    public func check(_ code: String, for purpose: Purpose = .session, at date: Date = Date()) -> Result {
        var bucket = buckets[purpose] ?? Bucket()
        defer { buckets[purpose] = bucket }
        guard date >= bucket.lockedUntil else { return .lockedOut }
        guard let step = totp.matchingStep(for: code.filter(\.isNumber), at: date) else {
            bucket.failures += 1
            if bucket.failures >= maxFailures {
                bucket.lockedUntil = date.addingTimeInterval(min(baseLockout * pow(2, Double(bucket.lockouts)), maxLockout))
                bucket.lockouts += 1
                bucket.failures = 0
            }
            return .wrongCode
        }
        guard step > lastUsedStep else { return .reused }
        lastUsedStep = step
        bucket = Bucket()
        return .accepted
    }

    /// The person at the Mac lifts a lockout, e.g. when strangers keep pairing locked. Starts the
    /// doubling from the beginning; a used code stays used.
    public func clearLockout(for purpose: Purpose) {
        buckets[purpose] = Bucket()
    }

    /// Seconds until codes for `purpose` are checked again; 0 when not locked.
    public func lockoutRemaining(for purpose: Purpose, at date: Date = Date()) -> TimeInterval {
        max(0, (buckets[purpose]?.lockedUntil ?? .distantPast).timeIntervalSince(date))
    }
}

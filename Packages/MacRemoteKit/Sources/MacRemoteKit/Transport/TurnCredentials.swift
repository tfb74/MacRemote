import Foundation
import WebRTC

/// One ICE server as it travels in signaling (D16).
public struct IceServerConfig: Codable, Equatable, Sendable {
    /// What a client accepts from the Mac (D27): only STUN/TURN at Cloudflare, so a malicious Mac
    /// cannot make the iPad open connections to arbitrary hosts in its network.
    public static func trusted(_ servers: [IceServerConfig]) -> [IceServerConfig] {
        servers.prefix(4).compactMap { server in
            let urls = server.urls.prefix(8).filter { url in
                // "turn:host:port?transport=udp" – parsed by hand; peer input, so never index blindly.
                let parts = url.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, ["stun", "turn", "turns"].contains(parts[0].lowercased()),
                      let host = parts[1].split(separator: "?", omittingEmptySubsequences: false).first?
                          .split(separator: ":", omittingEmptySubsequences: false).first?.lowercased(),
                      !host.isEmpty else { return false }
                return host == "cloudflare.com" || host.hasSuffix(".cloudflare.com")
            }
            return urls.isEmpty ? nil : IceServerConfig(urls: Array(urls), username: server.username, credential: server.credential)
        }
    }

    public let urls: [String]
    public let username: String?
    public let credential: String?

    public init(urls: [String], username: String? = nil, credential: String? = nil) {
        self.urls = urls
        self.username = username
        self.credential = credential
    }

    var rtcServer: RTCIceServer {
        RTCIceServer(urlStrings: urls, username: username, credential: credential)
    }
}

/// Fetches short-lived TURN credentials from Cloudflare Realtime TURN. Runs on the Mac only:
/// the API token is a long-term secret and must never reach the iPad (D16).
public enum CloudflareTurn {
    public enum TurnError: LocalizedError {
        case missingCredentials
        case http(Int, String)
        case unexpectedResponse

        public var errorDescription: String? {
            switch self {
            case .missingCredentials: return String(localized: "Key ID or API token is missing.", bundle: KitLocalization.bundle)
            case let .http(code, body): return String(localized: "Cloudflare responded with \(code): \(String(body.prefix(200)))", bundle: KitLocalization.bundle)
            case .unexpectedResponse: return String(localized: "Unexpected response from Cloudflare.", bundle: KitLocalization.bundle)
            }
        }
    }

    /// Longer than any session; the credentials die with it anyway.
    /// Long enough for a long session (TURN allocations refresh with these credentials), short
    /// enough that a device let in once cannot use the owner's Cloudflare account for a day (D27).
    public static let ttl = 8 * 60 * 60

    public static func fetch(keyID: String, apiToken: String, session: URLSession = .shared) async throws -> [IceServerConfig] {
        let keyID = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiToken = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyID.isEmpty, !apiToken.isEmpty,
              let url = URL(string: "https://rtc.live.cloudflare.com/v1/turn/keys/\(keyID)/credentials/generate-ice-servers")
        else { throw TurnError.missingCredentials }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["ttl": ttl])
        request.timeoutInterval = 10

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw TurnError.http(status, String(decoding: data, as: UTF8.self))
        }
        return try parse(data)
    }

    /// Port 53 is listed by Cloudflare as an alternative but tends to time out; we bundle
    /// candidates and would wait for it, so it is dropped.
    static func parse(_ data: Data) throws -> [IceServerConfig] {
        struct Response: Decodable { let iceServers: [IceServerConfig] }
        guard let servers = try? JSONDecoder().decode(Response.self, from: data).iceServers, !servers.isEmpty else {
            throw TurnError.unexpectedResponse
        }
        return servers.map { server in
            IceServerConfig(urls: server.urls.filter { !$0.contains(":53?") && !$0.hasSuffix(":53") },
                            username: server.username, credential: server.credential)
        }
        .filter { !$0.urls.isEmpty }
    }
}

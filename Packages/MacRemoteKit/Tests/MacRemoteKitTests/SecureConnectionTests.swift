import CryptoKit
import Network
import XCTest
@testable import MacRemoteKit

/// `SecureConnection` over real TCP on the loopback interface.
final class SecureConnectionTests: XCTestCase {
    private typealias Key = Curve25519.KeyAgreement.PrivateKey

    private var listener: NWListener?
    private var hostSide: SecureConnection?

    override func tearDown() {
        listener?.cancel()
        hostSide?.close()
        super.tearDown()
    }

    /// Starts a host on a free port and returns its endpoint.
    private func startHost(identity: Key, onConnection: @escaping (SecureConnection) -> Void) throws -> NWEndpoint {
        let listener = try NWListener(using: .tcp, on: .any)
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            DispatchQueue.main.async {
                let secure = SecureConnection(connection: connection, role: .host(identity: identity))
                self.hostSide = secure
                onConnection(secure)
                secure.start()
            }
        }
        listener.start(queue: .main)
        self.listener = listener
        wait(for: [ready], timeout: 5)
        return .hostPort(host: "127.0.0.1", port: listener.port!)
    }

    func testMessagesArriveWithProvenKeys() throws {
        let mac = Key(), iPad = Key()
        let received = expectation(description: "hello on host")
        let answered = expectation(description: "accepted on client")
        var hostConnection: SecureConnection?
        let endpoint = try startHost(identity: mac) { connection in
            hostConnection = connection
            connection.onMessage = { message in
                XCTAssertEqual(message, .hello(deviceName: "iPad", deviceID: "A", code: "123456"))
                XCTAssertEqual(connection.remoteKey, iPad.publicKey.rawRepresentation)
                connection.send(.accepted(platform: .windows))
                received.fulfill()
            }
        }
        let client = SecureConnection(endpoint: endpoint, role: .client(identity: iPad, expectedHostKey: mac.publicKey.rawRepresentation))
        client.onMessage = { message in
            XCTAssertEqual(message, .accepted(platform: .windows))
            XCTAssertEqual(client.remoteKey, mac.publicKey.rawRepresentation)
            answered.fulfill()
        }
        client.start()
        client.send(.hello(deviceName: "iPad", deviceID: "A", code: "123456")) // queued until the handshake is done
        wait(for: [received, answered], timeout: 5)
        XCTAssertNotNil(hostConnection)
        client.close()
    }

    /// A refusal with its reason must arrive even though the host closes right after sending it.
    func testMessageSentRightBeforeCloseArrives() throws {
        let mac = Key()
        let endpoint = try startHost(identity: mac) { connection in
            connection.onMessage = { _ in
                connection.send(.denied(reason: "Falscher Code."))
                connection.close()
            }
        }
        let denied = expectation(description: "denied arrives")
        let closed = expectation(description: "then closed")
        let client = SecureConnection(endpoint: endpoint, role: .client(identity: Key(), expectedHostKey: mac.publicKey.rawRepresentation))
        client.onMessage = { message in
            XCTAssertEqual(message, .denied(reason: "Falscher Code."))
            denied.fulfill()
        }
        client.onClose = { closed.fulfill() }
        client.start()
        client.send(.hello(deviceName: "iPad", deviceID: "A", code: "000000"))
        wait(for: [denied, closed], timeout: 5, enforceOrder: true)
    }

    /// A refusal carrying a localizable key travels over the encrypted LAN link without ending the handshake.
    func testDeniedWithKeyArrivesOverLAN() throws {
        let mac = Key()
        let expected = SignalMessage.denied(reason: "Falscher Code.", key: .lockedOut(minutes: 3))
        let endpoint = try startHost(identity: mac) { connection in
            connection.onMessage = { _ in
                connection.send(expected)
                connection.close()
            }
        }
        let denied = expectation(description: "denied with key arrives")
        let client = SecureConnection(endpoint: endpoint, role: .client(identity: Key(), expectedHostKey: mac.publicKey.rawRepresentation))
        client.onMessage = { message in
            XCTAssertEqual(message, expected)
            denied.fulfill()
        }
        client.start()
        client.send(.hello(deviceName: "iPad", deviceID: "A", code: "000000"))
        wait(for: [denied], timeout: 5)
        XCTAssertNil(client.failure)
    }

    func testClientRefusesHostWithAnotherKey() throws {
        let paired = Key(), rogue = Key()
        let hostGotNothing = expectation(description: "no message on host")
        hostGotNothing.isInverted = true
        let endpoint = try startHost(identity: rogue) { connection in
            connection.onMessage = { _ in hostGotNothing.fulfill() }
        }
        let closed = expectation(description: "client closed")
        let client = SecureConnection(endpoint: endpoint, role: .client(identity: Key(), expectedHostKey: paired.publicKey.rawRepresentation))
        client.onClose = {
            XCTAssertEqual(client.failure, .wrongHost)
            closed.fulfill()
        }
        client.start()
        client.send(.hello(deviceName: "iPad", deviceID: "A", code: "123456"))
        wait(for: [closed], timeout: 5)
        wait(for: [hostGotNothing], timeout: 0.5)
    }

    /// An unauthenticated peer announcing a 4 GiB frame is dropped right away.
    func testOversizedFrameClosesConnection() throws {
        let closed = expectation(description: "host closed")
        let endpoint = try startHost(identity: Key()) { connection in
            connection.onClose = { closed.fulfill() }
        }
        let raw = NWConnection(to: endpoint, using: .tcp)
        raw.start(queue: .main)
        raw.send(content: Data([0xff, 0xff, 0xff, 0xff]), completion: .contentProcessed { _ in })
        wait(for: [closed], timeout: 5)
        raw.cancel()
    }
}

import CryptoKit
import Foundation
import Network
import SentryKeyAgent
import SentryKeyAgentDevSupport
import SentryKeyProtocol
import SentryKeySimulator
import Testing

/// Plays the app's `SimulatorListener`, on an ephemeral loopback port so the
/// tests never touch the port of an app open in the simulator.
private final class FakeApp: Sendable {
    let port: UInt16
    private let listener: NWListener
    private let accepted: AsyncStream<FakeAppConnection>

    private init(listener: NWListener, port: UInt16, accepted: AsyncStream<FakeAppConnection>) {
        self.listener = listener
        self.port = port
        self.accepted = accepted
    }

    static func start() async throws -> FakeApp {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        let queue = DispatchQueue(label: "SentryKey.tests.fake-app")
        let (accepted, accept) = AsyncStream<FakeAppConnection>.makeStream()
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            accept.yield(FakeAppConnection(connection))
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return FakeApp(listener: listener, port: port, accepted: accepted)
    }

    /// A port nothing listens on: taken, then given back. Cancelling a
    /// listener is asynchronous, so this waits until it has really stopped.
    static func unusedPort() async throws -> UInt16 {
        let app = try await start()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            app.listener.stateUpdateHandler = { state in
                if case .cancelled = state { continuation.resume() }
            }
            app.listener.cancel()
        }
        return app.port
    }

    func nextConnection() async -> FakeAppConnection? {
        for await connection in accepted {
            return connection
        }
        return nil
    }

    func stop() {
        listener.cancel()
    }
}

/// The app's end of one connection. One task at a time calls `next()`.
private final class FakeAppConnection: @unchecked Sendable {
    // @unchecked: `reassembler` and `pending` are only used by the test task.
    private let connection: NWConnection
    private var reassembler = Reassembler(maxMessageLength: TransportMessage.maxLength)
    private var pending: [TransportMessage] = []

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func next() async throws -> TransportMessage {
        while pending.isEmpty {
            let data = try await receiveSome()
            pending += try reassembler.append(data).map(TransportMessage.parse)
        }
        return pending.removeFirst()
    }

    func send(_ message: TransportMessage) async throws {
        try await sendRaw(framed(message))
    }

    func sendRaw(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func close() {
        connection.cancel()
    }

    private func receiveSome() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, _ in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: SimulatorLinkError.disconnected)
                }
            }
        }
    }
}

private func framed(_ message: TransportMessage) throws -> [UInt8] {
    Array(try Framing.chunks(
        for: message.encoded(), chunkSize: 1 << 20, maxMessageLength: TransportMessage.maxLength
    ).joined())
}

/// A phone's identity key and SSH key blob, as the app would send them.
private func phoneKeys() throws -> (identityKey: [UInt8], sshKeyBlob: [UInt8]) {
    let identityKey = Array(P256.Signing.PrivateKey().publicKey.x963Representation)
    let sshKey = Array(P256.Signing.PrivateKey().publicKey.x963Representation)
    return (identityKey, try ECDSAP256.publicKeyBlob(x963Point: sshKey))
}

@Suite("Link to the app in the simulator", .timeLimit(.minutes(1)))
struct SimulatorLinkTests {
    @Test func carriesChannelMessagesBothWays() async throws {
        let app = try await FakeApp.start()
        defer { app.stop() }
        let connection = try await SimulatorPhoneConnector(port: app.port).connect()
        let appSide = try #require(await app.nextConnection())

        try await connection.send([1, 2, 3])
        #expect(try await appSide.next() == .channel([1, 2, 3]))

        // Sent in three pieces: the link must put the message back together.
        let large = (0..<3000).map { UInt8($0 % 251) }
        let bytes = try framed(.channel(large))
        for piece in [bytes[..<10], bytes[10..<1500], bytes[1500...]] {
            try await appSide.sendRaw(Array(piece))
        }
        #expect(try await connection.receive() == large)
        await connection.close()
    }

    @Test func endsTheConnectionWhenTheAppAsksForANewHandshake() async throws {
        let app = try await FakeApp.start()
        defer { app.stop() }
        let connection = try await SimulatorPhoneConnector(port: app.port).connect()
        let appSide = try #require(await app.nextConnection())

        try await appSide.send(.channelReset)
        await #expect(throws: PhoneLinkError.connectionLost) { try await connection.receive() }
    }

    @Test func endsTheConnectionOnALengthAboveTheLimit() async throws {
        let app = try await FakeApp.start()
        defer { app.stop() }
        let connection = try await SimulatorPhoneConnector(port: app.port).connect()
        let appSide = try #require(await app.nextConnection())

        try await appSide.sendRaw([0xFF, 0xFF, 0xFF, 0xFF, 1])
        await #expect(throws: PhoneLinkError.connectionLost) { try await connection.receive() }
    }

    @Test func endsTheConnectionOnAnUnknownMessageKind() async throws {
        let app = try await FakeApp.start()
        defer { app.stop() }
        let connection = try await SimulatorPhoneConnector(port: app.port).connect()
        let appSide = try #require(await app.nextConnection())

        try await appSide.sendRaw([0, 0, 0, 2, 99, 0])
        await #expect(throws: PhoneLinkError.connectionLost) { try await connection.receive() }
    }

    @Test func givesUpWhenNothingListens() async throws {
        let port = try await FakeApp.unusedPort()
        await #expect(throws: SimulatorLinkError.unreachable) {
            try await SimulatorPhoneConnector(port: port, connectTime: .milliseconds(600)).connect()
        }
    }

    @Test func pairsWithTheAppTheCodeWasPastedInto() async throws {
        let app = try await FakeApp.start()
        defer { app.stop() }
        let mac = SoftwareIdentity()
        let (codes, showCode) = AsyncStream<String>.makeStream()
        let pairing = Task { [port = app.port] in
            try await SimulatorPairing.pair(identity: mac, port: port) { showCode.yield($0) }
        }

        let code = try #require(await codes.first { _ in true })
        var phone = try PhonePairing(code: code)
        let keys = try phoneKeys()
        let request = try phone.request(phoneIdentityKey: keys.identityKey, sshKeyBlob: keys.sshKeyBlob)
        let appSide = try #require(await app.nextConnection())
        try await appSide.send(.pairingRequest(request.encoded()))

        guard case .pairingConfirmation(let body) = try await appSide.next() else {
            Issue.record("the Mac did not confirm the pairing")
            return
        }
        try phone.confirm(PairingConfirmation.parse(body: body))
        #expect(try await pairing.value == PairedPhone(identityKey: keys.identityKey, sshKeyBlob: keys.sshKeyBlob))
        #expect(phone.macIdentityKey == mac.publicKey)
    }

    @Test func doesNotPairWithAProgramThatDidNotSeeTheCode() async throws {
        let app = try await FakeApp.start()
        defer { app.stop() }
        let (codes, showCode) = AsyncStream<String>.makeStream()
        let pairing = Task { [port = app.port] in
            try await SimulatorPairing.pair(identity: SoftwareIdentity(), port: port) { showCode.yield($0) }
        }
        _ = await codes.first { _ in true }

        // On the right port, but built from another Mac's code.
        let otherCode = MacPairing(macIdentityKey: SoftwareIdentity().publicKey, now: Date()).offer.code
        var stranger = try PhonePairing(code: otherCode)
        let keys = try phoneKeys()
        let request = try stranger.request(phoneIdentityKey: keys.identityKey, sshKeyBlob: keys.sshKeyBlob)
        let appSide = try #require(await app.nextConnection())
        try await appSide.send(.pairingRequest(request.encoded()))
        appSide.close()

        do {
            _ = try await pairing.value
            Issue.record("paired with a program that did not see the code")
        } catch {
            #expect(error as? SimulatorLinkError == .disconnected)
        }
    }
}

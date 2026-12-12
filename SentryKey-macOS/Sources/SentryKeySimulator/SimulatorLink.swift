import Foundation
import Network
import os
import SentryKeyAgent
import SentryKeyProtocol

// The way to the SentryKey app running in the iOS simulator on this Mac,
// for a demo without an iPhone: a TCP connection on the loopback interface,
// in place of Bluetooth, which the simulator does not have.
//
// DEVELOPMENT ONLY, chosen with `sentrykey-agent ... --simulator`. It
// carries the same `TransportMessage`s as Bluetooth, framed the same way,
// so pairing, the handshake and the encryption on top are the real ones.
// Like Bluetooth it is an untrusted pipe: any program on this Mac can
// listen on the port or connect to it, and only the secure channel decides
// what is accepted.
//
// What it cannot show: radio range, Bluetooth attacks, and iOS waking the
// app in the background. The app must be open on screen.

public enum SimulatorLinkError: Error, Equatable {
    /// Nothing listens on the port: the app is not open in the simulator,
    /// or has not started listening yet.
    case unreachable
    case disconnected
}

/// One TCP connection to the app's `SimulatorListener`.
final class SimulatorLink: @unchecked Sendable {
    // @unchecked: `reassembler` is only touched by the receive callbacks,
    // which `connection` runs one at a time on `queue`.

    /// Wait between two tries while the app is not listening yet.
    private static let retryDelay: Duration = .milliseconds(250)
    private static let readSize = 64 * 1024

    let incoming: AsyncStream<TransportMessage>
    private let received: AsyncStream<TransportMessage>.Continuation
    private let connection: NWConnection
    private var reassembler = Reassembler(maxMessageLength: TransportMessage.maxLength)

    private init(connection: NWConnection) {
        self.connection = connection
        (incoming, received) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16))
        connection.stateUpdateHandler = { [received] state in
            switch state {
            case .failed, .cancelled: received.finish()
            default: break
            }
        }
    }

    /// Connects, trying again until `timeout`: during pairing the app only
    /// starts listening once the code has been pasted in.
    static func open(port: UInt16, timeout: Duration) async throws -> SimulatorLink {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let link = await attempt(port: port) {
                link.readNext()
                return link
            }
            guard ContinuousClock.now + retryDelay < deadline else { throw SimulatorLinkError.unreachable }
            try await Task.sleep(for: retryDelay)
        }
    }

    /// One try. Nil when nothing listens on the port.
    private static func attempt(port: UInt16) async -> SimulatorLink? {
        guard let port = NWEndpoint.Port(rawValue: port) else { return nil }
        let connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        let isReady = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let hasAnswered = OSAllocatedUnfairLock(initialState: false)
            connection.stateUpdateHandler = { state in
                let isReady: Bool
                switch state {
                case .ready: isReady = true
                // A refused connection leaves NWConnection waiting for a
                // network change that will never come: count it as a failure.
                case .waiting, .failed, .cancelled: isReady = false
                default: return
                }
                let isFirstAnswer = hasAnswered.withLock { hasAnswered in
                    defer { hasAnswered = true }
                    return !hasAnswered
                }
                if isFirstAnswer { continuation.resume(returning: isReady) }
            }
            connection.start(queue: DispatchQueue(label: "SentryKey.simulator-link"))
        }
        guard isReady else {
            connection.cancel()
            return nil
        }
        return SimulatorLink(connection: connection)
    }

    /// Sends one whole message.
    func send(_ message: TransportMessage) async throws {
        // One chunk: TCP has no write size limit to split for.
        let framed = try Framing.chunks(
            for: message.encoded(),
            chunkSize: TransportMessage.maxLength + 4,
            maxMessageLength: TransportMessage.maxLength
        )
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(framed.joined()), completion: .contentProcessed { error in
                if error == nil {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: SimulatorLinkError.disconnected)
                }
            })
        }
    }

    func close() {
        connection.cancel()
        received.finish()
    }

    private func readNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                guard let messages = try? self.reassembler.append(data) else {
                    // The stream is out of step and cannot be trusted any more.
                    return self.close()
                }
                for message in messages {
                    guard let parsed = try? TransportMessage.parse(message) else { return self.close() }
                    self.received.yield(parsed)
                }
            }
            if isComplete || error != nil { return self.close() }
            self.readNext()
        }
    }
}

/// Reaches the app in the simulator. `SecurePhoneLink` runs the handshake
/// and the encryption on top of the connections this opens, exactly as
/// with `BluetoothPhoneConnector`.
public struct SimulatorPhoneConnector: PhoneConnector {
    public static let defaultConnectTime: Duration = .seconds(2)

    private let port: UInt16
    private let connectTime: Duration

    public init(port: UInt16 = SimulatorLayout.port, connectTime: Duration = SimulatorPhoneConnector.defaultConnectTime) {
        self.port = port
        self.connectTime = connectTime
    }

    public func connect() async throws -> any PhoneConnection {
        SimulatorPhoneConnection(link: try await SimulatorLink.open(port: port, timeout: connectTime))
    }
}

struct SimulatorPhoneConnection: PhoneConnection {
    let link: SimulatorLink

    func send(_ message: [UInt8]) async throws {
        try await link.send(.channel(message))
    }

    /// Same rules as `BluetoothPhoneConnection.receive`.
    func receive() async throws -> [UInt8] {
        for await message in link.incoming {
            switch message {
            case .channel(let body):
                return body
            case .channelReset:
                // The app has no session for us: end the connection, so the
                // next request starts with a new handshake.
                link.close()
                throw PhoneLinkError.connectionLost
            case .pairingRequest, .pairingConfirmation:
                // Pairing messages have no place on an established link.
                continue
            }
        }
        throw PhoneLinkError.connectionLost
    }

    func close() async {
        link.close()
    }
}

/// Pairing with the app in the simulator: show the code's text, wait for
/// the app it was pasted into, check its answer. Same checks as
/// `BluetoothPairing`.
public enum SimulatorPairing {
    /// - Parameter showCode: called with the code's text, to copy into the
    ///   simulator (it has no camera to scan a QR code).
    public static func pair(
        identity: any IdentitySigner,
        port: UInt16 = SimulatorLayout.port,
        showCode: @Sendable (String) -> Void
    ) async throws -> PairedPhone {
        var pairing = MacPairing(macIdentityKey: identity.publicKey, now: Date())
        showCode(pairing.offer.code)

        let link = try await SimulatorLink.open(
            port: port, timeout: .seconds(PairingLimits.offerLifetimeSeconds)
        )
        defer { link.close() }
        for await message in link.incoming {
            guard case .pairingRequest(let body) = message,
                  let request = try? PairingRequest.parse(body: body),
                  // A request that fails the check is ignored: it comes from
                  // a program that did not see the code.
                  let accepted = try? pairing.accept(request, now: Date())
            else { continue }
            try await link.send(.pairingConfirmation(accepted.confirmation.encoded()))
            return accepted.phone
        }
        throw SimulatorLinkError.disconnected
    }
}

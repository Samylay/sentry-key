// SIMULATOR BUILDS ONLY. For an iPhone this file compiles to nothing, so
// the app on a device never listens on the network.
#if targetEnvironment(simulator)
import Foundation
import Network
import SentryKeyProtocol

/// The phone's end of the link when the app runs in the iOS simulator,
/// which has no Bluetooth: a TCP listener on the Mac's loopback interface,
/// in place of `BLEPeripheral`. The Mac agent reaches it with
/// `sentrykey-agent ... --simulator`.
///
/// It exists for a demo on one computer, without an iPhone. It carries the
/// same `TransportMessage`s as Bluetooth, framed the same way, so pairing,
/// the handshake and the encryption on top are the real ones.
///
/// Like Bluetooth, it is an untrusted pipe: any program on the Mac can
/// connect to the port. Nothing it hands over is trusted until the secure
/// channel has checked it.
///
/// What it cannot show: iOS waking the app in the background. A suspended
/// app accepts no connection, so the app must be open on screen.
///
/// NEEDS LINE-BY-LINE HUMAN REVIEW: it reads bytes from any program on the
/// Mac, before anyone is authenticated.
@MainActor
final class SimulatorListener: PhoneTransport {
    /// Same limit as `BLEPeripheral`: one per paired Mac, and strangers
    /// cannot take unlimited memory.
    private static let maxConnections = 4
    private static let readSize = 64 * 1024

    var onConnect: (UUID) -> Void = { _ in }
    var onDisconnect: (UUID) -> Void = { _ in }
    var onMessage: (UUID, [UInt8]) -> Void = { _, _ in }

    private struct Connection {
        let connection: NWConnection
        var reassembler = Reassembler(maxMessageLength: TransportMessage.maxLength)
        /// Connected and announced through `onConnect`.
        var isReady = false
    }

    private var listener: NWListener?
    private var connections: [UUID: Connection] = [:]

    func start() {
        guard listener == nil, let port = NWEndpoint.Port(rawValue: SimulatorLayout.port) else { return }
        let parameters = NWParameters.tcp
        // The Mac's loopback interface only: no other machine can connect.
        parameters.requiredInterfaceType = .loopback
        // The app is often relaunched from Xcode: take the port back at once.
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters, on: port) else { return }
        // Network calls these on the main queue, as asked in `start(queue:)`.
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                // Typically the port is taken. A later `start()` tries again.
                if case .failed = state { self?.stopListening() }
            }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    func send(_ message: [UInt8], to device: UUID) {
        guard let entry = connections[device], entry.isReady,
              // One chunk: TCP has no write size limit to split for.
              let framed = try? Framing.chunks(
                  for: message,
                  chunkSize: TransportMessage.maxLength + 4,
                  maxMessageLength: TransportMessage.maxLength
              )
        else {
            return
        }
        // Errors end the connection, and the state handler drops it.
        entry.connection.send(content: Data(framed.joined()), completion: .idempotent)
    }

    private func stopListening() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maxConnections else {
            connection.cancel()
            return
        }
        let device = UUID()
        connections[device] = Connection(connection: connection)
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready: self?.connectionReady(device)
                case .failed, .cancelled: self?.drop(device)
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func connectionReady(_ device: UUID) {
        guard var entry = connections[device], !entry.isReady else { return }
        entry.isReady = true
        connections[device] = entry
        onConnect(device)
        readNext(from: device)
    }

    private func readNext(from device: UUID) {
        guard let connection = connections[device]?.connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                self?.received(data, isFinished: isComplete || error != nil, from: device)
            }
        }
    }

    private func received(_ data: Data?, isFinished: Bool, from device: UUID) {
        guard var entry = connections[device] else { return }
        if let data, !data.isEmpty {
            guard let messages = try? entry.reassembler.append(data) else {
                // The stream is out of step and cannot be trusted any more.
                return drop(device)
            }
            connections[device] = entry
            for message in messages {
                onMessage(device, message)
            }
        }
        if isFinished { return drop(device) }
        readNext(from: device)
    }

    private func drop(_ device: UUID) {
        guard let entry = connections.removeValue(forKey: device) else { return }
        entry.connection.cancel()
        if entry.isReady { onDisconnect(device) }
    }
}
#endif

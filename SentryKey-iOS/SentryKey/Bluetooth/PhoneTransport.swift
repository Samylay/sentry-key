import Foundation

/// What `PhoneLinkController` needs from the link to the Mac: whole messages
/// to and from the devices connected to the phone.
///
/// Bluetooth on an iPhone (`BLEPeripheral`). The simulator has no
/// Bluetooth: there, `SimulatorListener` stands in, for a demo on one Mac.
///
/// A transport gives no security. Every message it hands over is untrusted
/// until the secure channel has checked it.
@MainActor
protocol PhoneTransport: AnyObject {
    /// A device connected: it can now receive messages.
    var onConnect: (UUID) -> Void { get set }
    var onDisconnect: (UUID) -> Void { get set }
    /// One whole message from a device, still untrusted.
    var onMessage: (UUID, [UInt8]) -> Void { get set }
    /// Starts accepting devices. Calling it again does nothing.
    func start()
    /// Sends one whole message to a connected device.
    func send(_ message: [UInt8], to device: UUID)
}

extension BLEPeripheral: PhoneTransport {}

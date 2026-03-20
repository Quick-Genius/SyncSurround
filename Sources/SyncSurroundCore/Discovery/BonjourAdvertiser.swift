import Foundation
import Network
import os

// MARK: - Bonjour Service Advertiser

/// Advertises a SyncSurround room on the local network using Bonjour/mDNS.
///
/// The service is discoverable by clients browsing for `_syncsurround._tcp`.
/// The TXT record contains room metadata for display in the client UI.
public final class BonjourAdvertiser: @unchecked Sendable {

    // MARK: - Constants

    public static let serviceType = "_syncsurround._tcp"

    // MARK: - Properties

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.syncsurround.bonjour.advertiser")
    private let logger = Logger(subsystem: "com.syncsurround", category: "BonjourAdvertiser")
    private var _isAdvertising = false
    private var roomInfo: RoomInfo?
    private let lock = NSLock()

    /// Callback when a client connects to the control channel.
    public var onClientConnected: ((NWConnection) -> Void)?

    /// Callback for state changes.
    public var onStateChanged: ((Bool) -> Void)?  // isAdvertising

    // MARK: - Init

    public init() {}

    // MARK: - Public API

    public var isAdvertising: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isAdvertising
    }

    /// Start advertising a room on the network.
    ///
    /// - Parameters:
    ///   - room: Room information to advertise.
    ///   - controlPort: TCP port for the control channel.
    public func startAdvertising(room: RoomInfo, controlPort: UInt16) throws {
        lock.lock()
        guard !_isAdvertising else {
            lock.unlock()
            return
        }
        roomInfo = room
        lock.unlock()

        // Create TLS parameters for the control channel
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 5

        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true
        params.allowLocalEndpointReuse = true

        let listener = try NWListener(using: params, on: NWEndpoint.Port(integerLiteral: controlPort))

        // Build the TXT record with room metadata
        let txtRecord = buildTXTRecord(room: room)
        listener.service = NWListener.Service(
            name: room.name,
            type: Self.serviceType,
            txtRecord: txtRecord
        )

        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.logger.info("Bonjour advertising started: \(room.name)")
                self?.lock.lock()
                self?._isAdvertising = true
                self?.lock.unlock()
                self?.onStateChanged?(true)
            case .failed(let error):
                self?.logger.error("Bonjour advertising failed: \(error)")
                self?.lock.lock()
                self?._isAdvertising = false
                self?.lock.unlock()
                self?.onStateChanged?(false)
            case .cancelled:
                self?.lock.lock()
                self?._isAdvertising = false
                self?.lock.unlock()
                self?.onStateChanged?(false)
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.logger.info("New client connection from \(String(describing: connection.endpoint))")
            self?.handleNewConnection(connection)
        }

        listener.start(queue: queue)
        self.listener = listener
    }

    /// Stop advertising.
    public func stopAdvertising() {
        listener?.cancel()
        listener = nil

        lock.lock()
        _isAdvertising = false
        roomInfo = nil
        lock.unlock()

        onStateChanged?(false)
        logger.info("Bonjour advertising stopped")
    }

    /// Update the TXT record (e.g., when device count changes).
    public func updateTXTRecord(connectedDevices: Int) {
        lock.lock()
        guard var room = roomInfo else {
            lock.unlock()
            return
        }
        room.connectedDevices = connectedDevices
        roomInfo = room
        lock.unlock()

        let txtRecord = buildTXTRecord(room: room)
        listener?.service = NWListener.Service(
            name: room.name,
            type: Self.serviceType,
            txtRecord: txtRecord
        )
    }

    // MARK: - Private

    private func buildTXTRecord(room: RoomInfo) -> NWTXTRecord {
        var txt = NWTXTRecord()
        txt["roomId"] = room.id.uuidString
        txt["roomCode"] = room.roomCode
        txt["hostName"] = room.hostName
        txt["devices"] = "\(room.connectedDevices)"
        txt["maxDevices"] = "\(room.maxDevices)"
        txt["version"] = "\(room.protocolVersion)"
        return txt
    }

    private func handleNewConnection(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.onClientConnected?(connection)
            case .failed(let error):
                self?.logger.error("Client connection failed: \(error)")
            default:
                break
            }
        }
        connection.start(queue: queue)
    }
}

import Foundation
import Network
import os

// MARK: - UDP Audio Sender

/// Sends timestamped audio packets to connected clients over UDP.
///
/// Maintains a per-client unicast UDP connection (v1 star topology).
/// Operates on a dedicated high-priority dispatch queue to minimize
/// packet dispatch jitter.
public final class UDPSender: @unchecked Sendable {

    // MARK: - Client Connection

    struct ClientConnection {
        let id: UUID
        let connection: NWConnection
        let endpoint: NWEndpoint
        var packetsSent: UInt64 = 0
        var bytesSent: UInt64 = 0
        var lastSendTime: UInt64 = 0
    }

    // MARK: - Properties

    private var clients: [UUID: ClientConnection] = [:]
    private let queue: DispatchQueue
    private let logger = Logger(subsystem: "com.syncsurround", category: "UDPSender")
    private var sequenceNumber: UInt32 = 0
    private var isRunning = false
    private let lock = NSLock()

    /// Callback for send errors.
    public var onError: ((UUID, Error) -> Void)?

    // MARK: - Init

    public init() {
        self.queue = DispatchQueue(
            label: "com.syncsurround.udp.sender",
            qos: .userInteractive  // High priority for audio
        )
    }

    // MARK: - Client Management

    /// Add a client to the send list.
    public func addClient(id: UUID, host: String, port: UInt16) {
        lock.lock()
        defer { lock.unlock() }

        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(integerLiteral: port)
        )

        let params = NWParameters.udp
        params.serviceClass = .interactiveVideo  // Low-latency QoS

        let connection = NWConnection(to: endpoint, using: params)

        connection.stateUpdateHandler = { [weak self, id] state in
            switch state {
            case .ready:
                self?.logger.info("UDP connection ready for client \(id)")
            case .failed(let error):
                self?.logger.error("UDP connection failed for client \(id): \(error)")
                self?.onError?(id, error)
            default:
                break
            }
        }

        connection.start(queue: queue)

        clients[id] = ClientConnection(
            id: id,
            connection: connection,
            endpoint: endpoint
        )

        logger.info("Added client \(id) at \(host):\(port)")
    }

    /// Remove a client from the send list.
    public func removeClient(id: UUID) {
        lock.lock()
        defer { lock.unlock() }

        if let client = clients.removeValue(forKey: id) {
            client.connection.cancel()
            logger.info("Removed client \(id)")
        }
    }

    /// Remove all clients.
    public func removeAllClients() {
        lock.lock()
        let allClients = clients
        clients.removeAll()
        lock.unlock()

        for (_, client) in allClients {
            client.connection.cancel()
        }
    }

    // MARK: - Sending

    /// Send an audio buffer to all connected clients.
    ///
    /// - Parameters:
    ///   - audioData: Raw PCM or Opus-encoded audio data.
    ///   - presentationTime: Synchronized clock time (ns) when this audio should play.
    ///   - config: Audio configuration for the stream.
    ///   - channelAssignments: Per-client channel assignments for surround routing.
    public func sendToAll(
        audioData: Data,
        presentationTime: UInt64,
        config: AudioConfig,
        flags: PacketFlags = [],
        channelAssignments: [UUID: Set<SurroundChannel>]? = nil
    ) {
        lock.lock()
        let clientsCopy = clients
        let seqNum = sequenceNumber
        sequenceNumber &+= 1
        lock.unlock()

        for (clientId, _) in clientsCopy {
            // Determine channel mask for this client
            let channelMask: UInt8
            if let assignments = channelAssignments, let channels = assignments[clientId] {
                channelMask = channels.reduce(0) { $0 | $1.bitmask }
            } else {
                channelMask = 0xFF  // All channels
            }

            let header = AudioPacketHeader(
                sequenceNumber: seqNum,
                presentationTime: presentationTime,
                sampleRate: UInt32(config.sampleRate),
                channels: UInt8(config.channels),
                channelMask: channelMask,
                payloadLength: UInt16(audioData.count),
                flags: flags,
                fecBlockId: 0
            )

            let packet = AudioPacket(header: header, payload: audioData)
            sendToClient(clientId: clientId, data: packet.serialize())
        }
    }

    /// Send raw data to a specific client.
    public func sendToClient(clientId: UUID, data: Data) {
        lock.lock()
        guard var client = clients[clientId] else {
            lock.unlock()
            return
        }
        lock.unlock()

        client.connection.send(
            content: data,
            completion: .contentProcessed { [weak self] error in
                if let error = error {
                    self?.logger.error("Send error to \(clientId): \(error)")
                    self?.onError?(clientId, error)
                }
            }
        )

        lock.lock()
        client.packetsSent += 1
        client.bytesSent += UInt64(data.count)
        client.lastSendTime = machAbsoluteTimeNs()
        clients[clientId] = client
        lock.unlock()
    }

    // MARK: - Statistics

    /// Get send statistics for a client.
    public func stats(for clientId: UUID) -> (packetsSent: UInt64, bytesSent: UInt64)? {
        lock.lock()
        defer { lock.unlock() }
        guard let client = clients[clientId] else { return nil }
        return (client.packetsSent, client.bytesSent)
    }

    /// Total number of connected clients.
    public var clientCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return clients.count
    }

    // MARK: - Lifecycle

    public func start() {
        lock.lock()
        isRunning = true
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        isRunning = false
        lock.unlock()
        removeAllClients()
    }
}

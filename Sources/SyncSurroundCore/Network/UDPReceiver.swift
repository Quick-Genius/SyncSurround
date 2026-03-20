import Foundation
import Network
import os

// MARK: - UDP Audio Receiver

/// Receives timestamped audio packets from the host over UDP.
///
/// Operates a UDP listener on a specified port and dispatches
/// received packets to the jitter buffer for synchronized playback.
public final class UDPReceiver: @unchecked Sendable {

    // MARK: - Properties

    private var listener: NWListener?
    private var connection: NWConnection?
    private let queue: DispatchQueue
    private let logger = Logger(subsystem: "com.syncsurround", category: "UDPReceiver")
    private var isRunning = false
    private let lock = NSLock()

    // Statistics
    private var packetsReceived: UInt64 = 0
    private var bytesReceived: UInt64 = 0
    private var lastSequenceNumber: UInt32 = 0
    private var packetsLost: UInt64 = 0
    private var packetsOutOfOrder: UInt64 = 0

    /// Callback when a valid audio packet is received.
    public var onPacketReceived: ((AudioPacket) -> Void)?

    /// Callback when packet loss is detected.
    public var onPacketLoss: ((UInt32, UInt32) -> Void)?  // (expected, received)

    /// Callback for receiver errors.
    public var onError: ((Error) -> Void)?

    // MARK: - Init

    public init() {
        self.queue = DispatchQueue(
            label: "com.syncsurround.udp.receiver",
            qos: .userInteractive
        )
    }

    // MARK: - Lifecycle

    /// Start listening for UDP audio packets on the specified port.
    public func start(port: UInt16) throws {
        lock.lock()
        guard !isRunning else {
            lock.unlock()
            return
        }
        isRunning = true
        lock.unlock()

        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        params.serviceClass = .interactiveVideo

        let nwPort = NWEndpoint.Port(integerLiteral: port)
        let listener = try NWListener(using: params, on: nwPort)

        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.logger.info("UDP receiver listening on port \(port)")
            case .failed(let error):
                self?.logger.error("UDP receiver failed: \(error)")
                self?.onError?(error)
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }

        listener.start(queue: queue)
        self.listener = listener
    }

    /// Start receiving from a specific host (client-side: connect to host).
    public func connect(host: String, port: UInt16) {
        lock.lock()
        guard !isRunning else {
            lock.unlock()
            return
        }
        isRunning = true
        lock.unlock()

        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(integerLiteral: port)
        )

        let params = NWParameters.udp
        params.serviceClass = .interactiveVideo

        let connection = NWConnection(to: endpoint, using: params)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.logger.info("UDP receiver connected to \(host):\(port)")
                self?.receiveLoop(connection: connection)
            case .failed(let error):
                self?.logger.error("UDP receiver connection failed: \(error)")
                self?.onError?(error)
            default:
                break
            }
        }

        connection.start(queue: queue)
        self.connection = connection
    }

    /// Stop the receiver.
    public func stop() {
        lock.lock()
        isRunning = false
        lock.unlock()

        listener?.cancel()
        listener = nil
        connection?.cancel()
        connection = nil
    }

    // MARK: - Connection Handling

    private func handleNewConnection(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receiveLoop(connection: connection)
            case .failed(let error):
                self?.logger.error("Connection failed: \(error)")
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveLoop(connection: NWConnection) {
        guard isRunning else { return }

        connection.receiveMessage { [weak self] content, _, isComplete, error in
            guard let self = self else { return }

            if let error = error {
                self.logger.error("Receive error: \(error)")
                self.onError?(error)
                return
            }

            if let data = content {
                self.processReceivedData(data)
            }

            // Continue receiving
            if self.isRunning {
                self.receiveLoop(connection: connection)
            }
        }
    }

    // MARK: - Packet Processing

    private func processReceivedData(_ data: Data) {
        guard let packet = AudioPacket.deserialize(from: data) else {
            logger.warning("Received invalid packet (\(data.count) bytes)")
            return
        }

        lock.lock()
        packetsReceived += 1
        bytesReceived += UInt64(data.count)

        // Detect packet loss and reordering
        let expectedSeq = lastSequenceNumber &+ 1
        if packetsReceived > 1 {
            if packet.header.sequenceNumber > expectedSeq {
                let lost = packet.header.sequenceNumber - expectedSeq
                packetsLost += UInt64(lost)
                lock.unlock()
                onPacketLoss?(expectedSeq, packet.header.sequenceNumber)
                lock.lock()
            } else if packet.header.sequenceNumber < lastSequenceNumber {
                packetsOutOfOrder += 1
            }
        }
        lastSequenceNumber = packet.header.sequenceNumber
        lock.unlock()

        // Dispatch to handler
        onPacketReceived?(packet)
    }

    // MARK: - Statistics

    public struct Stats: Sendable {
        public let packetsReceived: UInt64
        public let bytesReceived: UInt64
        public let packetsLost: UInt64
        public let packetsOutOfOrder: UInt64
        public let lossRate: Double

        public var lossRatePercent: String {
            String(format: "%.2f%%", lossRate * 100)
        }
    }

    public var stats: Stats {
        lock.lock()
        defer { lock.unlock() }
        let total = packetsReceived + packetsLost
        let lossRate = total > 0 ? Double(packetsLost) / Double(total) : 0
        return Stats(
            packetsReceived: packetsReceived,
            bytesReceived: bytesReceived,
            packetsLost: packetsLost,
            packetsOutOfOrder: packetsOutOfOrder,
            lossRate: lossRate
        )
    }

    /// Reset statistics counters.
    public func resetStats() {
        lock.lock()
        packetsReceived = 0
        bytesReceived = 0
        packetsLost = 0
        packetsOutOfOrder = 0
        lastSequenceNumber = 0
        lock.unlock()
    }
}

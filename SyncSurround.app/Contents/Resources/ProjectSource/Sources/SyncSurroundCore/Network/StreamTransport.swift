import Foundation
import Network
import os

// MARK: - Stream Transport Layer

/// High-level transport layer that coordinates audio streaming between host and clients.
///
/// On the host side: reads from the capture ring buffer, timestamps, packetizes,
/// and sends to all clients via UDPSender.
///
/// On the client side: receives packets via UDPReceiver and feeds them into the JitterBuffer.
public final class StreamTransport: @unchecked Sendable {

    // MARK: - Mode

    public enum Mode: Sendable {
        case host
        case client
    }

    // MARK: - Properties

    private let mode: Mode
    private let sender: UDPSender
    private let receiver: UDPReceiver
    private let clockSync: ClockSyncEngine
    private let jitterBuffer: JitterBuffer
    private let logger = Logger(subsystem: "com.syncsurround", category: "StreamTransport")

    private var sendTimer: DispatchSourceTimer?
    private var config: SessionConfig
    private let queue: DispatchQueue
    private var isStreaming = false
    private let lock = NSLock()

    /// Callback when audio data is ready for playback (client mode).
    public var onAudioReady: ((Data, UInt64) -> Void)?

    /// Callback for transport events.
    public var onEvent: ((TransportEvent) -> Void)?

    // MARK: - Transport Events

    public enum TransportEvent: Sendable {
        case streamStarted
        case streamStopped
        case clientConnected(UUID)
        case clientDisconnected(UUID)
        case packetLoss(expected: UInt32, received: UInt32)
        case qualityChange(CodecMode)
        case error(String)
    }

    // MARK: - Init

    public init(
        mode: Mode,
        config: SessionConfig = .default,
        clockSync: ClockSyncEngine,
        jitterBuffer: JitterBuffer = JitterBuffer()
    ) {
        self.mode = mode
        self.config = config
        self.clockSync = clockSync
        self.jitterBuffer = jitterBuffer
        self.sender = UDPSender()
        self.receiver = UDPReceiver()
        self.queue = DispatchQueue(
            label: "com.syncsurround.transport",
            qos: .userInteractive
        )

        setupReceiverCallbacks()
    }

    // MARK: - Host API

    /// Add a client endpoint to stream to (host mode).
    public func addClient(id: UUID, host: String, port: UInt16) {
        guard mode == .host else { return }
        sender.addClient(id: id, host: host, port: port)
        onEvent?(.clientConnected(id))
    }

    /// Remove a client from the stream (host mode).
    public func removeClient(id: UUID) {
        guard mode == .host else { return }
        sender.removeClient(id: id)
        onEvent?(.clientDisconnected(id))
    }

    /// Feed audio data from the capture engine to all clients (host mode).
    ///
    /// - Parameters:
    ///   - pcmData: Raw PCM audio data.
    ///   - frameCount: Number of audio frames in the buffer.
    ///   - channelAssignments: Optional per-client surround channel routing.
    public func sendAudio(
        pcmData: Data,
        frameCount: Int,
        channelAssignments: [UUID: Set<SurroundChannel>]? = nil
    ) {
        guard mode == .host, isStreaming else { return }

        // Calculate presentation time: current sync time + lead time
        let leadTimeNs = UInt64((config.jitterBufferMs + 5.0) * 1_000_000)
        let presentationTime = clockSync.syncTimeNs + leadTimeNs

        var flags: PacketFlags = []
        if config.codecMode == .opus {
            flags.insert(.opusEncoded)
        }

        sender.sendToAll(
            audioData: pcmData,
            presentationTime: presentationTime,
            config: config.audioConfig,
            flags: flags,
            channelAssignments: channelAssignments
        )
    }

    // MARK: - Client API

    /// Connect to the host audio stream (client mode).
    public func connectToHost(host: String, port: UInt16) {
        guard mode == .client else { return }
        receiver.connect(host: host, port: port)
    }

    /// Start listening for audio on a port (client mode, for host-initiated connections).
    public func startListening(port: UInt16) throws {
        guard mode == .client else { return }
        try receiver.start(port: port)
    }

    /// Extract audio data from the jitter buffer for playback (client mode).
    ///
    /// - Parameter currentTimeNs: Current synchronized clock time.
    /// - Returns: Audio data to play, or nil if no data is ready.
    public func extractAudio(currentTimeNs: UInt64) -> (data: Data, presentationTime: UInt64)? {
        guard mode == .client else { return nil }

        if let packet = jitterBuffer.extract(currentTimeNs: currentTimeNs) {
            return (packet.audioData, packet.presentationTime)
        }
        return nil
    }

    // MARK: - Lifecycle

    /// Start streaming.
    public func start() {
        lock.lock()
        isStreaming = true
        lock.unlock()

        sender.start()
        onEvent?(.streamStarted)
        logger.info("Stream transport started in \(String(describing: self.mode)) mode")
    }

    /// Stop streaming.
    public func stop() {
        lock.lock()
        isStreaming = false
        lock.unlock()

        sender.stop()
        receiver.stop()
        sendTimer?.cancel()
        sendTimer = nil
        jitterBuffer.reset()
        onEvent?(.streamStopped)
        logger.info("Stream transport stopped")
    }

    // MARK: - Configuration

    /// Update the session configuration (e.g., switch codec mode).
    public func updateConfig(_ newConfig: SessionConfig) {
        lock.lock()
        config = newConfig
        lock.unlock()
    }

    // MARK: - Statistics

    /// Current receiver statistics (client mode).
    public var receiverStats: UDPReceiver.Stats {
        receiver.stats
    }

    /// Number of connected clients (host mode).
    public var clientCount: Int {
        sender.clientCount
    }

    /// Current jitter buffer state.
    public var bufferLevel: Double {
        jitterBuffer.bufferLevel
    }

    public var bufferPacketCount: Int {
        jitterBuffer.count
    }

    // MARK: - Private

    private func setupReceiverCallbacks() {
        receiver.onPacketReceived = { [weak self] packet in
            self?.handleReceivedPacket(packet)
        }

        receiver.onPacketLoss = { [weak self] expected, received in
            self?.onEvent?(.packetLoss(expected: expected, received: received))
        }

        receiver.onError = { [weak self] error in
            self?.onEvent?(.error(error.localizedDescription))
        }
    }

    private func handleReceivedPacket(_ packet: AudioPacket) {
        let bufferedPacket = JitterBuffer.BufferedPacket(
            presentationTime: packet.header.presentationTime,
            sequenceNumber: packet.header.sequenceNumber,
            audioData: packet.payload,
            channels: packet.header.channels,
            receivedAt: machAbsoluteTimeNs()
        )

        jitterBuffer.insert(bufferedPacket)
    }
}

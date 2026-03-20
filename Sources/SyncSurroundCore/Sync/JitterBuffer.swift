import Foundation

// MARK: - Adaptive Jitter Buffer

/// Priority-queue based jitter buffer that absorbs network timing variations.
///
/// Audio packets are inserted keyed by presentation timestamp and extracted
/// in order when their playback time arrives. The buffer dynamically adjusts
/// its target depth based on observed network conditions.
public final class JitterBuffer: @unchecked Sendable {

    // MARK: - Configuration

    public struct Config {
        public var minDepthMs: Double = 5.0
        public var defaultDepthMs: Double = 15.0
        public var maxDepthMs: Double = 50.0
        public var adaptationIncreaseMs: Double = 1.0   // per underrun
        public var adaptationDecreaseMs: Double = 0.1    // per stable second
        public var stableThresholdSeconds: Double = 1.0

        public init() {}
    }

    // MARK: - Buffered Packet

    public struct BufferedPacket: Comparable {
        public let presentationTime: UInt64   // nanoseconds (synchronized clock)
        public let sequenceNumber: UInt32
        public let audioData: Data
        public let channels: UInt8
        public let receivedAt: UInt64

        public static func < (lhs: BufferedPacket, rhs: BufferedPacket) -> Bool {
            lhs.presentationTime < rhs.presentationTime
        }

        public static func == (lhs: BufferedPacket, rhs: BufferedPacket) -> Bool {
            lhs.sequenceNumber == rhs.sequenceNumber
        }

        public init(
            presentationTime: UInt64,
            sequenceNumber: UInt32,
            audioData: Data,
            channels: UInt8,
            receivedAt: UInt64
        ) {
            self.presentationTime = presentationTime
            self.sequenceNumber = sequenceNumber
            self.audioData = audioData
            self.channels = channels
            self.receivedAt = receivedAt
        }
    }

    // MARK: - State

    private var packets: [BufferedPacket] = []
    private var config: Config
    private var targetDepthMs: Double
    private var lastStableTime: UInt64 = 0
    private let lock = NSLock()

    // Statistics
    private(set) public var totalInserted: Int = 0
    private(set) public var totalExtracted: Int = 0
    private(set) public var totalDroppedLate: Int = 0
    private(set) public var totalUnderruns: Int = 0

    // MARK: - Init

    public init(config: Config = Config()) {
        self.config = config
        self.targetDepthMs = config.defaultDepthMs
        packets.reserveCapacity(64)
    }

    // MARK: - Insert

    /// Insert a packet into the jitter buffer, maintaining sorted order by presentation time.
    public func insert(_ packet: BufferedPacket) {
        lock.lock()
        defer { lock.unlock() }

        // Binary search for insertion position to maintain sorted order
        let idx = packets.binarySearchInsertionIndex(for: packet)
        packets.insert(packet, at: idx)
        totalInserted += 1

        // SECURITY: Enforce max buffer size AND memory limit
        let maxPackets = 256
        let maxMemoryBytes = 50 * 1024 * 1024  // 50 MB hard limit
        while packets.count > maxPackets {
            packets.removeFirst()
            totalDroppedLate += 1
        }
        // Drop oldest packets if memory usage exceeds limit
        var totalBytes = packets.reduce(0) { $0 + $1.audioData.count }
        while totalBytes > maxMemoryBytes, !packets.isEmpty {
            totalBytes -= packets.first!.audioData.count
            packets.removeFirst()
            totalDroppedLate += 1
        }
    }

    // MARK: - Extract

    /// Extract the next packet if its presentation time has arrived or passed.
    ///
    /// - Parameter currentTimeNs: The current synchronized clock time in nanoseconds.
    /// - Returns: The packet to play, or nil if no packet is due yet.
    public func extract(currentTimeNs: UInt64) -> BufferedPacket? {
        lock.lock()
        defer { lock.unlock() }

        guard let first = packets.first else {
            totalUnderruns += 1
            adaptIncrease()
            return nil
        }

        let targetDepthNs = UInt64(targetDepthMs * 1_000_000)

        // Packet is due if currentTime >= presentationTime - targetDepth
        // (we play with a delay of targetDepth relative to the timestamp)
        if currentTimeNs + targetDepthNs >= first.presentationTime + targetDepthNs {
            // Check if packet is too late (arrived after its playback window)
            let lateness = currentTimeNs > first.presentationTime
                ? currentTimeNs - first.presentationTime
                : 0
            let maxLatenessNs = UInt64(config.maxDepthMs * 1_000_000)

            if lateness > maxLatenessNs {
                // Packet is too late, drop it
                packets.removeFirst()
                totalDroppedLate += 1
                return extract(currentTimeNs: currentTimeNs)  // Try next
            }

            let packet = packets.removeFirst()
            totalExtracted += 1
            adaptDecrease(currentTimeNs: currentTimeNs)
            return packet
        }

        return nil
    }

    // MARK: - Peek

    /// Look at the next packet without removing it.
    public func peek() -> BufferedPacket? {
        lock.lock()
        defer { lock.unlock() }
        return packets.first
    }

    // MARK: - Buffer State

    /// Current number of buffered packets.
    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return packets.count
    }

    /// Current target buffer depth in milliseconds.
    public var currentTargetDepthMs: Double {
        lock.lock()
        defer { lock.unlock() }
        return targetDepthMs
    }

    /// Estimated buffer level as a fraction of target depth (0.0–1.0+).
    public var bufferLevel: Double {
        lock.lock()
        defer { lock.unlock() }
        guard let first = packets.first, let last = packets.last else { return 0 }
        let spanNs = Double(last.presentationTime - first.presentationTime)
        let targetNs = targetDepthMs * 1_000_000
        return spanNs / targetNs
    }

    /// Clear all buffered packets.
    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        packets.removeAll(keepingCapacity: true)
        targetDepthMs = config.defaultDepthMs
        lastStableTime = 0
    }

    // MARK: - Adaptive Depth

    private func adaptIncrease() {
        targetDepthMs = min(
            targetDepthMs + config.adaptationIncreaseMs,
            config.maxDepthMs
        )
    }

    private func adaptDecrease(currentTimeNs: UInt64) {
        let stableThresholdNs = UInt64(config.stableThresholdSeconds * 1_000_000_000)
        if lastStableTime == 0 {
            lastStableTime = currentTimeNs
            return
        }
        if currentTimeNs - lastStableTime >= stableThresholdNs {
            targetDepthMs = max(
                targetDepthMs - config.adaptationDecreaseMs,
                config.minDepthMs
            )
            lastStableTime = currentTimeNs
        }
    }
}

// MARK: - Array Binary Search Extension

extension Array where Element: Comparable {
    /// Find the insertion index to maintain sorted order.
    func binarySearchInsertionIndex(for element: Element) -> Int {
        var low = startIndex
        var high = endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if self[mid] < element {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

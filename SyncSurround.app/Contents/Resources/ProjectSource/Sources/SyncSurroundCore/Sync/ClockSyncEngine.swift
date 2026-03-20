import Foundation
import os

// MARK: - Clock Sync Engine

/// NTP-style clock synchronization engine that maintains a synchronized
/// time reference between host and clients.
///
/// The engine measures round-trip time, estimates one-way delay, and
/// calculates clock offset using the standard NTP four-timestamp algorithm.
/// It applies exponential moving average filtering and outlier rejection
/// to produce a stable, accurate offset estimate.
public final class ClockSyncEngine: @unchecked Sendable {

    // MARK: - Configuration

    public struct Config: Sendable {
        /// Interval between sync exchanges in seconds.
        public var syncIntervalSeconds: Double = 2.0
        /// Number of samples for the exponential moving average.
        public var emaSamples: Int = 8
        /// Outlier rejection threshold (number of standard deviations).
        public var outlierSigmaThreshold: Double = 2.0
        /// Number of recent offsets to keep for drift estimation.
        public var driftWindowSize: Int = 30
        /// Minimum samples before drift estimation begins.
        public var minDriftSamples: Int = 5
        /// Maximum acceptable offset correction per step (ns).
        public var maxCorrectionStepNs: Int64 = 500_000  // 0.5ms

        public init() {}
    }

    // MARK: - Sync Sample

    /// A single NTP-style four-timestamp exchange result.
    public struct SyncSample: Sendable {
        public let t1: UInt64  // Client send time
        public let t2: UInt64  // Host receive time
        public let t3: UInt64  // Host send time
        public let t4: UInt64  // Client receive time

        /// Round-trip time in nanoseconds.
        public var rttNs: Int64 {
            Int64(t4 - t1) - Int64(t3 - t2)
        }

        /// Estimated clock offset in nanoseconds (positive = client ahead).
        public var offsetNs: Int64 {
            (Int64(t2 - t1) + Int64(t3 - t4)) / 2
        }

        /// One-way delay estimate in nanoseconds.
        public var oneWayDelayNs: Int64 {
            rttNs / 2
        }
    }

    // MARK: - State

    public enum State: Sendable, Equatable {
        case idle
        case syncing
        case synchronized(offsetNs: Int64, rttMs: Double)
        case lost
    }

    // MARK: - Properties

    private let config: Config
    private let logger = Logger(subsystem: "com.syncsurround", category: "ClockSync")

    private var samples: [SyncSample] = []
    private var offsets: [(timestamp: UInt64, offsetNs: Int64)] = []
    private var currentOffsetNs: Int64 = 0
    private var currentRttNs: Int64 = 0
    private var driftRatePpm: Double = 0.0
    private var variance: Double = 0.0
    private var _state: State = .idle
    private let lock = NSLock()

    /// Callback invoked when sync state changes.
    public var onStateChanged: ((State) -> Void)?

    /// Callback invoked when a new offset is calculated.
    public var onOffsetUpdated: ((Int64, Double) -> Void)?  // (offsetNs, rttMs)

    // MARK: - Init

    public init(config: Config = Config()) {
        self.config = config
    }

    // MARK: - Public API

    /// Current synchronization state.
    public var state: State {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    /// Current estimated clock offset in nanoseconds.
    public var offsetNs: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return currentOffsetNs
    }

    /// Current estimated clock offset in milliseconds.
    public var offsetMs: Double {
        Double(offsetNs) / 1_000_000.0
    }

    /// Current round-trip time in milliseconds.
    public var rttMs: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(currentRttNs) / 1_000_000.0
    }

    /// Current estimated drift rate in parts per million.
    public var driftPpm: Double {
        lock.lock()
        defer { lock.unlock() }
        return driftRatePpm
    }

    /// Convert a local timestamp to the synchronized (host) clock.
    public func toSyncTime(_ localTimeNs: UInt64) -> UInt64 {
        let offset = offsetNs
        if offset >= 0 {
            return localTimeNs &- UInt64(offset)
        } else {
            return localTimeNs &+ UInt64(-offset)
        }
    }

    /// Convert a synchronized timestamp to local time.
    public func toLocalTime(_ syncTimeNs: UInt64) -> UInt64 {
        let offset = offsetNs
        if offset >= 0 {
            return syncTimeNs &+ UInt64(offset)
        } else {
            return syncTimeNs &- UInt64(-offset)
        }
    }

    /// Get the current time on the synchronized clock.
    public var syncTimeNs: UInt64 {
        toSyncTime(Self.machAbsoluteTimeNs())
    }

    // MARK: - Processing Samples

    /// Process a completed sync exchange (4 timestamps).
    /// Call this on the client after receiving a SyncResponse from the host.
    public func processSample(_ sample: SyncSample) {
        lock.lock()
        defer { lock.unlock() }

        // Reject negative RTT (invalid measurement)
        guard sample.rttNs > 0 else {
            logger.warning("Rejected sample with negative RTT: \(sample.rttNs)ns")
            return
        }

        samples.append(sample)

        // Keep a sliding window
        if samples.count > config.driftWindowSize * 2 {
            samples.removeFirst(samples.count - config.driftWindowSize * 2)
        }

        // Outlier rejection: skip if offset deviates more than N sigma from mean
        if samples.count > config.minDriftSamples {
            let mean = samples.map { Double($0.offsetNs) }.reduce(0, +) / Double(samples.count)
            let varianceCalc = samples.map { pow(Double($0.offsetNs) - mean, 2) }
                .reduce(0, +) / Double(samples.count)
            let sigma = sqrt(varianceCalc)
            variance = varianceCalc

            let deviation = abs(Double(sample.offsetNs) - mean)
            if sigma > 0 && deviation > config.outlierSigmaThreshold * sigma {
                logger.debug("Rejected outlier: offset=\(sample.offsetNs)ns, mean=\(mean)ns, sigma=\(sigma)ns")
                return
            }
        }

        // Update offset using exponential moving average
        let alpha = 2.0 / Double(config.emaSamples + 1)
        let newOffset = Int64(Double(currentOffsetNs) * (1.0 - alpha) + Double(sample.offsetNs) * alpha)
        currentOffsetNs = newOffset
        currentRttNs = sample.rttNs

        // Store for drift estimation
        offsets.append((timestamp: sample.t4, offsetNs: newOffset))
        if offsets.count > config.driftWindowSize {
            offsets.removeFirst(offsets.count - config.driftWindowSize)
        }

        // Estimate drift rate via linear regression
        updateDriftEstimate()

        // Update state
        let rtt = Double(sample.rttNs) / 1_000_000.0
        let newState: State = .synchronized(offsetNs: newOffset, rttMs: rtt)
        let stateChanged = _state != newState
        _state = newState

        lock.unlock()

        // Fire callbacks outside lock
        if stateChanged {
            onStateChanged?(newState)
        }
        onOffsetUpdated?(newOffset, rtt)

        lock.lock()  // Re-acquire for defer unlock
    }

    /// Mark sync as lost (e.g., no response within timeout).
    public func markLost() {
        lock.lock()
        let stateChanged = _state != .lost
        _state = .lost
        lock.unlock()

        if stateChanged {
            onStateChanged?(.lost)
        }
    }

    /// Reset all sync state.
    public func reset() {
        lock.lock()
        samples.removeAll()
        offsets.removeAll()
        currentOffsetNs = 0
        currentRttNs = 0
        driftRatePpm = 0
        variance = 0
        _state = .idle
        lock.unlock()

        onStateChanged?(.idle)
    }

    // MARK: - Drift Estimation

    /// Estimate clock drift rate using linear regression on offset history.
    private func updateDriftEstimate() {
        guard offsets.count >= config.minDriftSamples else { return }

        // Linear regression: offset = a + b * time
        let n = Double(offsets.count)
        let t0 = offsets[0].timestamp

        var sumX: Double = 0
        var sumY: Double = 0
        var sumXY: Double = 0
        var sumX2: Double = 0

        for sample in offsets {
            let x = Double(sample.timestamp - t0) / 1_000_000_000.0  // seconds
            let y = Double(sample.offsetNs)
            sumX += x
            sumY += y
            sumXY += x * y
            sumX2 += x * x
        }

        let denominator = n * sumX2 - sumX * sumX
        guard abs(denominator) > 1e-10 else { return }

        let slope = (n * sumXY - sumX * sumY) / denominator  // ns per second

        // Convert to ppm: drift_ns_per_second / 1000 = ppm
        driftRatePpm = slope / 1000.0
    }

    // MARK: - Mach Time Utilities

    /// Get current mach_absolute_time converted to nanoseconds.
    public static func machAbsoluteTimeNs() -> UInt64 {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let machTime = mach_absolute_time()
        return machTime * UInt64(timebase.numer) / UInt64(timebase.denom)
    }
}

/// Free function wrapper for convenience.
public func machAbsoluteTimeNs() -> UInt64 {
    ClockSyncEngine.machAbsoluteTimeNs()
}

// MARK: - Sync Packet Structures

/// Sync request sent from client to host.
public struct SyncRequest: Sendable, Codable {
    public let clientId: UUID
    public let t1: UInt64  // Client send timestamp (ns)
    public let sequenceNumber: UInt32

    public init(clientId: UUID, t1: UInt64, sequenceNumber: UInt32) {
        self.clientId = clientId
        self.t1 = t1
        self.sequenceNumber = sequenceNumber
    }
}

/// Sync response sent from host back to client.
public struct SyncResponse: Sendable, Codable {
    public let clientId: UUID
    public let t1: UInt64  // Original client send timestamp
    public let t2: UInt64  // Host receive timestamp
    public let t3: UInt64  // Host send timestamp
    public let sequenceNumber: UInt32

    public init(clientId: UUID, t1: UInt64, t2: UInt64, t3: UInt64, sequenceNumber: UInt32) {
        self.clientId = clientId
        self.t1 = t1
        self.t2 = t2
        self.t3 = t3
        self.sequenceNumber = sequenceNumber
    }
}

// MARK: - Drift Compensator

/// Applies gradual drift corrections to avoid audible glitches.
public final class DriftCompensator: @unchecked Sendable {
    /// Correction applied as a sample rate adjustment in ppm.
    private var correctionPpm: Double = 0.0
    /// Target offset to converge to.
    private var targetCorrectionNs: Int64 = 0
    /// Duration over which to apply correction (nanoseconds).
    private let correctionDurationNs: UInt64 = 500_000_000  // 500ms
    private var correctionStartTime: UInt64 = 0
    private var correctionActive: Bool = false

    private let lock = NSLock()

    /// Threshold above which correction is applied (nanoseconds).
    public let thresholdNs: Int64 = 500_000  // 0.5ms

    public init() {}

    /// Update drift correction based on current clock sync offset.
    /// Returns the sample rate adjustment in ppm to apply to playback.
    public func update(currentOffsetNs: Int64, driftPpm: Double, currentTimeNs: UInt64) -> Double {
        lock.lock()
        defer { lock.unlock() }

        // Always apply drift rate compensation
        correctionPpm = -driftPpm

        // Check if we need a step correction
        if abs(currentOffsetNs) > thresholdNs && !correctionActive {
            targetCorrectionNs = -currentOffsetNs
            correctionStartTime = currentTimeNs
            correctionActive = true
        }

        // Apply gradual step correction
        if correctionActive {
            let elapsed = currentTimeNs - correctionStartTime
            if elapsed >= correctionDurationNs {
                correctionActive = false
            } else {
                let progress = Double(elapsed) / Double(correctionDurationNs)
                let remaining = 1.0 - progress
                // Additional ppm to converge within the correction window
                let stepPpm = Double(targetCorrectionNs) / Double(correctionDurationNs) * 1_000_000.0 * remaining
                correctionPpm += stepPpm
            }
        }

        // Clamp to safe range (-100 to +100 ppm)
        return max(-100, min(100, correctionPpm))
    }

    public func reset() {
        lock.lock()
        correctionPpm = 0
        correctionActive = false
        lock.unlock()
    }
}

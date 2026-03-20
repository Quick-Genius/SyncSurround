import Foundation
import os

// MARK: - Surround Channel Router

/// Routes audio channels from a multi-channel source to individual devices
/// based on their spatial assignment in the surround configuration.
///
/// Given a full surround audio buffer (e.g., 5.1 or 7.1 interleaved),
/// the router extracts only the channels assigned to each client device,
/// reducing bandwidth and client-side processing.
public final class SurroundRouter: @unchecked Sendable {

    // MARK: - Properties

    private var assignments: [UUID: ChannelAssignment] = [:]
    private var layout: SurroundLayout = .stereo
    private let lock = NSLock()
    private let logger = Logger(subsystem: "com.syncsurround", category: "SurroundRouter")

    /// Callback when assignments change.
    public var onAssignmentsChanged: (([UUID: ChannelAssignment]) -> Void)?

    // MARK: - Init

    public init(layout: SurroundLayout = .stereo) {
        self.layout = layout
    }

    // MARK: - Configuration

    /// Set the surround layout (2.0, 4.0, 5.1, 7.1).
    public func setLayout(_ newLayout: SurroundLayout) {
        lock.lock()
        layout = newLayout
        lock.unlock()
        logger.info("Surround layout set to \(newLayout.displayName)")
    }

    /// Get the current layout.
    public var currentLayout: SurroundLayout {
        lock.lock()
        defer { lock.unlock() }
        return layout
    }

    /// Assign channels to a device.
    public func assignChannels(
        _ channels: Set<SurroundChannel>,
        to deviceId: UUID,
        position: SpatialPosition? = nil
    ) {
        lock.lock()
        let pos = position ?? (channels.first.map { SpatialPosition.defaultPosition(for: $0) } ?? SpatialPosition(x: 0.5, y: 0.5))
        assignments[deviceId] = ChannelAssignment(
            deviceId: deviceId,
            channels: channels,
            position: pos
        )
        let currentAssignments = assignments
        lock.unlock()

        onAssignmentsChanged?(currentAssignments)
        logger.info("Assigned channels \(channels.map(\.rawValue)) to device \(deviceId)")
    }

    /// Remove channel assignment for a device.
    public func removeAssignment(for deviceId: UUID) {
        lock.lock()
        assignments.removeValue(forKey: deviceId)
        let currentAssignments = assignments
        lock.unlock()

        onAssignmentsChanged?(currentAssignments)
    }

    /// Get the current channel assignment map.
    public var currentAssignments: [UUID: ChannelAssignment] {
        lock.lock()
        defer { lock.unlock() }
        return assignments
    }

    /// Get channel assignment for a specific device.
    public func assignment(for deviceId: UUID) -> ChannelAssignment? {
        lock.lock()
        defer { lock.unlock() }
        return assignments[deviceId]
    }

    // MARK: - Auto-Assignment

    /// Automatically assign channels to devices in order.
    /// Uses the current layout to determine available channels.
    public func autoAssign(deviceIds: [UUID]) {
        lock.lock()
        let channels = layout.channels
        assignments.removeAll()

        for (index, deviceId) in deviceIds.enumerated() {
            if index < channels.count {
                let channel = channels[index]
                assignments[deviceId] = ChannelAssignment(
                    deviceId: deviceId,
                    channels: [channel],
                    position: SpatialPosition.defaultPosition(for: channel)
                )
            } else {
                // More devices than channels: assign all channels (full mix)
                assignments[deviceId] = ChannelAssignment(
                    deviceId: deviceId,
                    channels: Set(channels),
                    position: SpatialPosition(x: 0.5, y: 0.5)
                )
            }
        }

        let currentAssignments = assignments
        lock.unlock()

        onAssignmentsChanged?(currentAssignments)
        logger.info("Auto-assigned \(deviceIds.count) devices to \(channels.count) channels")
    }

    // MARK: - Channel Extraction

    /// Extract the channels assigned to a specific device from an interleaved audio buffer.
    ///
    /// - Parameters:
    ///   - sourceData: Interleaved multi-channel PCM audio data (Float32).
    ///   - sourceChannels: Number of channels in the source data.
    ///   - frameCount: Number of audio frames.
    ///   - deviceId: Target device to extract channels for.
    /// - Returns: Interleaved audio data containing only the assigned channels, or nil.
    public func extractChannels(
        from sourceData: Data,
        sourceChannels: Int,
        frameCount: Int,
        for deviceId: UUID
    ) -> Data? {
        lock.lock()
        guard let assignment = assignments[deviceId] else {
            lock.unlock()
            return nil
        }
        lock.unlock()

        let assignedChannels = assignment.channels.sorted { $0.channelIndex < $1.channelIndex }
        let outputChannelCount = assignedChannels.count

        guard outputChannelCount > 0 else { return nil }

        // If all channels are assigned, return the source data as-is
        if outputChannelCount == sourceChannels {
            return sourceData
        }

        let bytesPerSample = MemoryLayout<Float>.size
        let outputSize = frameCount * outputChannelCount * bytesPerSample

        var outputData = Data(count: outputSize)

        sourceData.withUnsafeBytes { srcBytes in
            let srcPtr = srcBytes.bindMemory(to: Float.self)

            outputData.withUnsafeMutableBytes { destBytes in
                let destPtr = destBytes.bindMemory(to: Float.self)

                for frame in 0..<frameCount {
                    for (outCh, channel) in assignedChannels.enumerated() {
                        let srcIndex = frame * sourceChannels + channel.channelIndex
                        let destIndex = frame * outputChannelCount + outCh

                        if srcIndex < srcPtr.count && destIndex < destPtr.count {
                            destPtr[destIndex] = srcPtr[srcIndex] * assignment.volume
                        }
                    }
                }
            }
        }

        return outputData
    }

    /// Generate a stereo downmix from multi-channel audio.
    /// Used when a device doesn't have a specific channel assignment.
    public func stereoDownmix(
        from sourceData: Data,
        sourceChannels: Int,
        frameCount: Int,
        layout: SurroundLayout
    ) -> Data? {
        guard sourceChannels >= 2 else { return sourceData }

        let bytesPerSample = MemoryLayout<Float>.size
        let outputSize = frameCount * 2 * bytesPerSample
        var outputData = Data(count: outputSize)

        sourceData.withUnsafeBytes { srcBytes in
            let srcPtr = srcBytes.bindMemory(to: Float.self)

            outputData.withUnsafeMutableBytes { destBytes in
                let destPtr = destBytes.bindMemory(to: Float.self)

                for frame in 0..<frameCount {
                    let baseIdx = frame * sourceChannels

                    // Standard ITU-R BS.775 downmix coefficients
                    var left: Float = 0
                    var right: Float = 0

                    if sourceChannels >= 2 {
                        left += srcPtr[baseIdx + 0]      // FL
                        right += srcPtr[baseIdx + 1]     // FR
                    }
                    if sourceChannels >= 3 {
                        let center = srcPtr[baseIdx + 2] * 0.707  // C at -3dB
                        left += center
                        right += center
                    }
                    if sourceChannels >= 4 {
                        // LFE at -10dB (optional, usually filtered)
                        let lfe = srcPtr[baseIdx + 3] * 0.316
                        left += lfe
                        right += lfe
                    }
                    if sourceChannels >= 6 {
                        left += srcPtr[baseIdx + 4] * 0.707   // RL at -3dB
                        right += srcPtr[baseIdx + 5] * 0.707  // RR at -3dB
                    }

                    // Clamp to prevent clipping
                    destPtr[frame * 2] = max(-1.0, min(1.0, left))
                    destPtr[frame * 2 + 1] = max(-1.0, min(1.0, right))
                }
            }
        }

        return outputData
    }

    // MARK: - Channel Mask Helpers

    /// Get the combined channel bitmask for a device.
    public func channelMask(for deviceId: UUID) -> UInt8 {
        lock.lock()
        defer { lock.unlock() }
        guard let assignment = assignments[deviceId] else { return 0xFF }
        return assignment.channels.reduce(0) { $0 | $1.bitmask }
    }

    /// Get a map of device IDs to their channel sets (for use by UDPSender).
    public var channelAssignmentMap: [UUID: Set<SurroundChannel>] {
        lock.lock()
        defer { lock.unlock() }
        return assignments.mapValues { $0.channels }
    }
}

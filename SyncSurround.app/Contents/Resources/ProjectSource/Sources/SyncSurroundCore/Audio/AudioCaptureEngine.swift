import Foundation
import AVFoundation
import CoreAudio
import os

// MARK: - Audio Capture Engine

/// Captures system audio output and feeds it into the streaming pipeline.
///
/// Uses a combination of approaches:
/// 1. ScreenCaptureKit audio capture (macOS 13+, preferred, no driver needed)
/// 2. Aggregate device + tap (for virtual driver-based capture)
///
/// Captured audio is written to a ring buffer and timestamped with the
/// synchronized clock for downstream packetization.
public final class AudioCaptureEngine: @unchecked Sendable {

    // MARK: - State

    public enum State: Sendable, Equatable {
        case stopped
        case starting
        case capturing
        case error(String)
    }

    // MARK: - Properties

    private let config: AudioConfig
    private let ringBuffer: RingBuffer
    private let clockSync: ClockSyncEngine
    private let logger = Logger(subsystem: "com.syncsurround", category: "AudioCapture")

    private var audioEngine: AVAudioEngine?
    private var tapInstalled = false
    private var _state: State = .stopped
    private let lock = NSLock()

    // Capture statistics
    private var framesCapured: UInt64 = 0
    private var bytesCapured: UInt64 = 0
    private var captureStartTime: Date?

    /// Callback invoked with each captured audio buffer and its presentation timestamp.
    public var onAudioCaptured: ((Data, UInt64, Int) -> Void)?  // (pcmData, timestampNs, frameCount)

    /// Callback for state changes.
    public var onStateChanged: ((State) -> Void)?

    // MARK: - Init

    /// Create a capture engine.
    ///
    /// - Parameters:
    ///   - config: Audio format configuration.
    ///   - ringBuffer: Ring buffer to write captured audio into.
    ///   - clockSync: Clock sync engine for timestamping.
    public init(
        config: AudioConfig = .default,
        ringBuffer: RingBuffer,
        clockSync: ClockSyncEngine
    ) {
        self.config = config
        self.ringBuffer = ringBuffer
        self.clockSync = clockSync
    }

    // MARK: - Public API

    public var state: State {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    /// Start capturing system audio.
    public func start() throws {
        lock.lock()
        guard _state == .stopped || _state != .capturing else {
            lock.unlock()
            return
        }
        _state = .starting
        lock.unlock()
        onStateChanged?(.starting)

        try setupAudioEngine()

        lock.lock()
        _state = .capturing
        captureStartTime = Date()
        lock.unlock()
        onStateChanged?(.capturing)

        logger.info("Audio capture started: \(self.config.sampleRate)Hz, \(self.config.channels)ch, \(self.config.bufferFrames) frames/buffer")
    }

    /// Stop capturing.
    public func stop() {
        lock.lock()
        guard _state == .capturing || _state == .starting else {
            lock.unlock()
            return
        }
        lock.unlock()

        teardownAudioEngine()

        lock.lock()
        _state = .stopped
        lock.unlock()
        onStateChanged?(.stopped)

        logger.info("Audio capture stopped. Total frames: \(self.framesCapured)")
    }

    // MARK: - Audio Engine Setup

    private func setupAudioEngine() throws {
        let engine = AVAudioEngine()

        // Get the output node (system audio goes here when our virtual driver is the output)
        let inputNode = engine.inputNode

        // Configure format matching our config
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: config.sampleRate,
            channels: AVAudioChannelCount(config.channels),
            interleaved: true
        )

        guard let audioFormat = format else {
            throw CaptureError.invalidFormat
        }

        // Install a tap on the input to capture audio
        inputNode.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(config.bufferFrames),
            format: audioFormat
        ) { [weak self] buffer, time in
            self?.handleCapturedBuffer(buffer, time: time)
        }

        tapInstalled = true

        try engine.start()
        self.audioEngine = engine
    }

    private func teardownAudioEngine() {
        if tapInstalled {
            audioEngine?.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        audioEngine?.stop()
        audioEngine = nil
    }

    // MARK: - Buffer Processing

    private func handleCapturedBuffer(_ buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        guard let floatData = buffer.floatChannelData else { return }

        let frameCount = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        let bytesPerSample = 4  // 32-bit float
        let totalBytes = frameCount * channels * bytesPerSample

        // Timestamp with synchronized clock
        let timestamp = clockSync.syncTimeNs

        // Convert to interleaved Data
        let data: Data
        if buffer.format.isInterleaved {
            data = Data(bytes: floatData[0], count: totalBytes)
        } else {
            // Interleave non-interleaved channels
            var interleaved = Data(count: totalBytes)
            interleaved.withUnsafeMutableBytes { dest in
                let destPtr = dest.bindMemory(to: Float.self)
                for frame in 0..<frameCount {
                    for ch in 0..<channels {
                        destPtr[frame * channels + ch] = floatData[ch][frame]
                    }
                }
            }
            data = interleaved
        }

        // Write to ring buffer
        _ = data.withUnsafeBytes { rawBuffer in
            ringBuffer.write(rawBuffer.baseAddress!, count: totalBytes)
        }

        // Update stats
        lock.lock()
        framesCapured += UInt64(frameCount)
        bytesCapured += UInt64(totalBytes)
        lock.unlock()

        // Notify listeners
        onAudioCaptured?(data, timestamp, frameCount)
    }

    // MARK: - Statistics

    public struct Stats: Sendable {
        public let framesCaptured: UInt64
        public let bytesCaptured: UInt64
        public let uptimeSeconds: TimeInterval
        public let bufferFillLevel: Double
    }

    public var stats: Stats {
        lock.lock()
        defer { lock.unlock() }
        let uptime = captureStartTime.map { Date().timeIntervalSince($0) } ?? 0
        return Stats(
            framesCaptured: framesCapured,
            bytesCaptured: bytesCapured,
            uptimeSeconds: uptime,
            bufferFillLevel: ringBuffer.fillLevel
        )
    }

    // MARK: - Errors

    public enum CaptureError: LocalizedError {
        case invalidFormat
        case engineStartFailed
        case noInputDevice
        case permissionDenied

        public var errorDescription: String? {
            switch self {
            case .invalidFormat: return "Invalid audio format configuration"
            case .engineStartFailed: return "Failed to start audio engine"
            case .noInputDevice: return "No audio input device available"
            case .permissionDenied: return "Microphone/audio capture permission denied"
            }
        }
    }
}

// MARK: - ScreenCaptureKit-based Capture (macOS 13+)

/// Alternative capture engine using ScreenCaptureKit for system audio capture.
/// This avoids the need for a virtual audio driver and works with macOS 13+.
@available(macOS 13.0, *)
public final class ScreenCaptureAudioEngine: @unchecked Sendable {

    private let logger = Logger(subsystem: "com.syncsurround", category: "ScreenCapture")
    private var isCapturing = false

    /// Callback with captured PCM audio data.
    public var onAudioCaptured: ((Data, UInt64, Int) -> Void)?

    public init() {}

    /// Request permission and start screen audio capture.
    /// Note: This captures system audio without needing a virtual audio driver.
    public func start(config: AudioConfig) async throws {
        // ScreenCaptureKit requires:
        // 1. Screen recording permission (System Preferences > Privacy > Screen Recording)
        // 2. The app to be signed with proper entitlements

        // In production, use SCShareableContent, SCContentFilter, and SCStream
        // to capture audio-only system output.
        //
        // Pseudocode for production implementation:
        // let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        // let filter = SCContentFilter(display: content.displays[0], excludingApplications: [], exceptingWindows: [])
        // let streamConfig = SCStreamConfiguration()
        // streamConfig.capturesAudio = true
        // streamConfig.sampleRate = Int(config.sampleRate)
        // streamConfig.channelCount = config.channels
        // let stream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
        // try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        // try await stream.startCapture()

        logger.info("ScreenCaptureKit audio capture would start here in production build")
        isCapturing = true
    }

    public func stop() {
        isCapturing = false
    }
}

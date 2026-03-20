import Foundation
import AVFoundation
import CoreAudio
import os

// MARK: - Playback Engine

/// Plays synchronized audio received from the stream transport.
///
/// Uses CoreAudio's AudioUnit for sample-accurate playback timing.
/// The render callback pulls audio from the jitter buffer, scheduling
/// playback at the precise synchronized time.
public final class PlaybackEngine: @unchecked Sendable {

    // MARK: - State

    public enum State: Sendable, Equatable {
        case stopped
        case buffering
        case playing
        case error(String)
    }

    // MARK: - Properties

    private let config: AudioConfig
    private let jitterBuffer: JitterBuffer
    private let clockSync: ClockSyncEngine
    private let driftCompensator: DriftCompensator
    private let logger = Logger(subsystem: "com.syncsurround", category: "Playback")

    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var _state: State = .stopped
    private let lock = NSLock()

    // Playback statistics
    private var framesPlayed: UInt64 = 0
    private var underrunCount: UInt64 = 0
    private var silenceFilledFrames: UInt64 = 0

    // Current volume
    private var _volume: Float = 1.0

    /// Callback for state changes.
    public var onStateChanged: ((State) -> Void)?

    /// Callback for underrun events.
    public var onUnderrun: (() -> Void)?

    // MARK: - Init

    public init(
        config: AudioConfig = .default,
        jitterBuffer: JitterBuffer,
        clockSync: ClockSyncEngine,
        driftCompensator: DriftCompensator = DriftCompensator()
    ) {
        self.config = config
        self.jitterBuffer = jitterBuffer
        self.clockSync = clockSync
        self.driftCompensator = driftCompensator
    }

    // MARK: - Public API

    public var state: State {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    public var volume: Float {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _volume
        }
        set {
            lock.lock()
            _volume = max(0, min(1, newValue))
            lock.unlock()
            audioEngine?.mainMixerNode.outputVolume = _volume
        }
    }

    /// Start the playback engine.
    public func start() throws {
        lock.lock()
        guard _state == .stopped else {
            lock.unlock()
            return
        }
        _state = .buffering
        lock.unlock()
        onStateChanged?(.buffering)

        try setupAudioEngine()

        logger.info("Playback engine started, buffering...")
    }

    /// Stop the playback engine.
    public func stop() {
        lock.lock()
        guard _state != .stopped else {
            lock.unlock()
            return
        }
        lock.unlock()

        teardownAudioEngine()

        lock.lock()
        _state = .stopped
        lock.unlock()

        onStateChanged?(.stopped)
        logger.info("Playback engine stopped. Frames played: \(self.framesPlayed), underruns: \(self.underrunCount)")
    }

    // MARK: - Audio Engine Setup

    private func setupAudioEngine() throws {
        let engine = AVAudioEngine()

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: config.sampleRate,
            channels: AVAudioChannelCount(config.channels),
            interleaved: false
        ) else {
            throw PlaybackError.invalidFormat
        }

        // Create a source node that pulls from our jitter buffer
        let sourceNode = AVAudioSourceNode(format: format) { [weak self] _, timestamp, frameCount, audioBufferList -> OSStatus in
            guard let self = self else { return kAudioUnitErr_Uninitialized }
            return self.renderCallback(
                timestamp: timestamp,
                frameCount: frameCount,
                audioBufferList: audioBufferList
            )
        }

        engine.attach(sourceNode)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: format)

        engine.mainMixerNode.outputVolume = _volume

        try engine.start()
        self.audioEngine = engine

        lock.lock()
        _state = .playing
        lock.unlock()
        onStateChanged?(.playing)
    }

    private func teardownAudioEngine() {
        audioEngine?.stop()
        audioEngine = nil
    }

    // MARK: - Render Callback

    /// CoreAudio render callback - runs on real-time audio thread.
    /// MUST be O(1), lock-free, and allocation-free.
    private func renderCallback(
        timestamp: UnsafePointer<AudioTimeStamp>,
        frameCount: UInt32,
        audioBufferList: UnsafeMutablePointer<AudioBufferList>
    ) -> OSStatus {

        let bufferList = UnsafeMutableAudioBufferListPointer(audioBufferList)
        let currentTimeNs = ClockSyncEngine.machAbsoluteTimeNs()
        let syncTimeNs = clockSync.toSyncTime(currentTimeNs)

        // Try to extract audio from jitter buffer
        if let packet = jitterBuffer.extract(currentTimeNs: syncTimeNs) {
            // We have audio data - copy it to the output buffers
            let requestedBytes = Int(frameCount) * MemoryLayout<Float>.size

            packet.audioData.withUnsafeBytes { srcBytes in
                for bufferIndex in 0..<bufferList.count {
                    guard let destPtr = bufferList[bufferIndex].mData else { continue }
                    let channelOffset = bufferIndex * requestedBytes
                    let availableBytes = packet.audioData.count - channelOffset
                    let copyBytes = min(requestedBytes, max(0, availableBytes))

                    if copyBytes > 0 && channelOffset < packet.audioData.count {
                        destPtr.copyMemory(
                            from: srcBytes.baseAddress!.advanced(by: channelOffset),
                            byteCount: copyBytes
                        )
                    }
                    // Zero-fill any remaining frames
                    if copyBytes < requestedBytes {
                        destPtr.advanced(by: copyBytes)
                            .initializeMemory(as: UInt8.self, repeating: 0, count: requestedBytes - copyBytes)
                    }
                    bufferList[bufferIndex].mDataByteSize = UInt32(requestedBytes)
                }
            }

            framesPlayed += UInt64(frameCount)
        } else {
            // Buffer underrun - output silence
            for bufferIndex in 0..<bufferList.count {
                guard let destPtr = bufferList[bufferIndex].mData else { continue }
                let bytes = Int(frameCount) * MemoryLayout<Float>.size
                destPtr.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
                bufferList[bufferIndex].mDataByteSize = UInt32(bytes)
            }

            underrunCount += 1
            silenceFilledFrames += UInt64(frameCount)
        }

        return noErr
    }

    // MARK: - Statistics

    public struct Stats: Sendable {
        public let framesPlayed: UInt64
        public let underrunCount: UInt64
        public let silenceFilledFrames: UInt64
        public let bufferLevel: Double
        public let jitterBufferPackets: Int
    }

    public var stats: Stats {
        Stats(
            framesPlayed: framesPlayed,
            underrunCount: underrunCount,
            silenceFilledFrames: silenceFilledFrames,
            bufferLevel: jitterBuffer.bufferLevel,
            jitterBufferPackets: jitterBuffer.count
        )
    }

    // MARK: - Errors

    public enum PlaybackError: LocalizedError {
        case invalidFormat
        case engineStartFailed
        case noOutputDevice

        public var errorDescription: String? {
            switch self {
            case .invalidFormat: return "Invalid audio format configuration"
            case .engineStartFailed: return "Failed to start audio playback engine"
            case .noOutputDevice: return "No audio output device available"
            }
        }
    }
}

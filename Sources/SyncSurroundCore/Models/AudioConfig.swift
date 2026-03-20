import Foundation

// MARK: - Audio Configuration

/// Core audio format configuration used throughout the pipeline.
public struct AudioConfig: Sendable, Codable, Equatable {
    public let sampleRate: Double
    public let channels: Int
    public let bitsPerSample: Int
    public let bufferFrames: Int

    /// Bytes per single audio frame (all channels).
    public var bytesPerFrame: Int {
        (bitsPerSample / 8) * channels
    }

    /// Duration of one buffer in seconds.
    public var bufferDuration: TimeInterval {
        Double(bufferFrames) / sampleRate
    }

    /// Duration of one buffer in milliseconds.
    public var bufferDurationMs: Double {
        bufferDuration * 1000.0
    }

    /// Default high-quality configuration: 48kHz, stereo, 32-bit float, 256 frames.
    public static let `default` = AudioConfig(
        sampleRate: 48000,
        channels: 2,
        bitsPerSample: 32,
        bufferFrames: 256
    )

    /// Configuration for surround sound (7.1).
    public static let surround71 = AudioConfig(
        sampleRate: 48000,
        channels: 8,
        bitsPerSample: 32,
        bufferFrames: 256
    )

    public init(sampleRate: Double, channels: Int, bitsPerSample: Int, bufferFrames: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitsPerSample = bitsPerSample
        self.bufferFrames = bufferFrames
    }
}

// MARK: - Codec Mode

/// Codec selection for stream transport.
public enum CodecMode: String, Sendable, Codable, CaseIterable {
    case rawPCM = "pcm"
    case opus = "opus"

    public var displayName: String {
        switch self {
        case .rawPCM: return "Raw PCM (Lossless)"
        case .opus: return "Opus (Compressed)"
        }
    }

    /// Approximate encoding latency in milliseconds.
    public var encodingLatencyMs: Double {
        switch self {
        case .rawPCM: return 0
        case .opus: return 2.5
        }
    }
}

// MARK: - Stream Quality

/// Predefined quality profiles.
public enum StreamQuality: String, Sendable, Codable, CaseIterable {
    case low
    case medium
    case high
    case lossless

    public var opusBitrate: Int {
        switch self {
        case .low: return 64_000
        case .medium: return 128_000
        case .high: return 256_000
        case .lossless: return 510_000
        }
    }

    public var recommendedCodec: CodecMode {
        switch self {
        case .lossless: return .rawPCM
        default: return .opus
        }
    }

    public var displayName: String {
        switch self {
        case .low: return "Low (64 kbps)"
        case .medium: return "Medium (128 kbps)"
        case .high: return "High (256 kbps)"
        case .lossless: return "Lossless (PCM)"
        }
    }
}

// MARK: - Session Configuration

/// Full session configuration negotiated during handshake.
public struct SessionConfig: Sendable, Codable {
    public let audioConfig: AudioConfig
    public let codecMode: CodecMode
    public let quality: StreamQuality
    public let jitterBufferMs: Double
    public let fecEnabled: Bool
    public let fecDataPackets: Int
    public let fecParityPackets: Int

    public static let `default` = SessionConfig(
        audioConfig: .default,
        codecMode: .rawPCM,
        quality: .lossless,
        jitterBufferMs: 15.0,
        fecEnabled: true,
        fecDataPackets: 4,
        fecParityPackets: 1
    )

    public init(
        audioConfig: AudioConfig,
        codecMode: CodecMode,
        quality: StreamQuality,
        jitterBufferMs: Double,
        fecEnabled: Bool,
        fecDataPackets: Int,
        fecParityPackets: Int
    ) {
        self.audioConfig = audioConfig
        self.codecMode = codecMode
        self.quality = quality
        self.jitterBufferMs = jitterBufferMs
        self.fecEnabled = fecEnabled
        self.fecDataPackets = fecDataPackets
        self.fecParityPackets = fecParityPackets
    }
}

import Foundation

// MARK: - Surround Channel

/// Standard surround sound channel identifiers.
public enum SurroundChannel: String, Sendable, Codable, CaseIterable, Hashable {
    case frontLeft = "FL"
    case frontRight = "FR"
    case center = "C"
    case lfe = "LFE"
    case rearLeft = "RL"
    case rearRight = "RR"
    case sideLeft = "SL"
    case sideRight = "SR"

    public var displayName: String {
        switch self {
        case .frontLeft: return "Front Left"
        case .frontRight: return "Front Right"
        case .center: return "Center"
        case .lfe: return "Subwoofer (LFE)"
        case .rearLeft: return "Rear Left"
        case .rearRight: return "Rear Right"
        case .sideLeft: return "Side Left"
        case .sideRight: return "Side Right"
        }
    }

    /// Bitmask value for this channel (used in packet headers).
    public var bitmask: UInt8 {
        switch self {
        case .frontLeft:  return 0x01
        case .frontRight: return 0x02
        case .center:     return 0x04
        case .lfe:        return 0x08
        case .rearLeft:   return 0x10
        case .rearRight:  return 0x20
        case .sideLeft:   return 0x40
        case .sideRight:  return 0x80
        }
    }

    /// Source channel index in a standard interleaved layout.
    public var channelIndex: Int {
        switch self {
        case .frontLeft:  return 0
        case .frontRight: return 1
        case .center:     return 2
        case .lfe:        return 3
        case .rearLeft:   return 4
        case .rearRight:  return 5
        case .sideLeft:   return 6
        case .sideRight:  return 7
        }
    }
}

// MARK: - Surround Layout

/// Predefined surround sound configurations.
public enum SurroundLayout: String, Sendable, Codable, CaseIterable {
    case stereo     // 2.0
    case quad       // 4.0
    case surround51 // 5.1
    case surround71 // 7.1

    public var channels: [SurroundChannel] {
        switch self {
        case .stereo:
            return [.frontLeft, .frontRight]
        case .quad:
            return [.frontLeft, .frontRight, .rearLeft, .rearRight]
        case .surround51:
            return [.frontLeft, .frontRight, .center, .lfe, .rearLeft, .rearRight]
        case .surround71:
            return SurroundChannel.allCases
        }
    }

    public var channelCount: Int {
        channels.count
    }

    public var displayName: String {
        switch self {
        case .stereo: return "Stereo (2.0)"
        case .quad: return "Quadraphonic (4.0)"
        case .surround51: return "Surround (5.1)"
        case .surround71: return "Surround (7.1)"
        }
    }

    /// Compute the combined channel bitmask for the layout.
    public var channelMask: UInt8 {
        channels.reduce(0) { $0 | $1.bitmask }
    }
}

// MARK: - Spatial Position

/// 2D position for spatial UI layout (normalized 0.0–1.0).
public struct SpatialPosition: Sendable, Codable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// Default positions for each surround channel in a room layout.
    public static func defaultPosition(for channel: SurroundChannel) -> SpatialPosition {
        switch channel {
        case .frontLeft:  return SpatialPosition(x: 0.25, y: 0.15)
        case .frontRight: return SpatialPosition(x: 0.75, y: 0.15)
        case .center:     return SpatialPosition(x: 0.50, y: 0.10)
        case .lfe:        return SpatialPosition(x: 0.50, y: 0.30)
        case .rearLeft:   return SpatialPosition(x: 0.20, y: 0.85)
        case .rearRight:  return SpatialPosition(x: 0.80, y: 0.85)
        case .sideLeft:   return SpatialPosition(x: 0.10, y: 0.50)
        case .sideRight:  return SpatialPosition(x: 0.90, y: 0.50)
        }
    }
}

// MARK: - Channel Assignment

/// Maps a device to its assigned surround channel(s) and position.
public struct ChannelAssignment: Sendable, Codable, Identifiable {
    public var id: UUID { deviceId }
    public let deviceId: UUID
    public var channels: Set<SurroundChannel>
    public var position: SpatialPosition
    public var volume: Float

    public init(
        deviceId: UUID,
        channels: Set<SurroundChannel>,
        position: SpatialPosition,
        volume: Float = 1.0
    ) {
        self.deviceId = deviceId
        self.channels = channels
        self.position = position
        self.volume = volume
    }
}

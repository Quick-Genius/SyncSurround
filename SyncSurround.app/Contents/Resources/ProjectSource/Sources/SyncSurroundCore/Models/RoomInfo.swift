import Foundation

// MARK: - Room Info

/// Represents a SyncSurround streaming room.
public struct RoomInfo: Identifiable, Sendable, Codable {
    public let id: UUID
    public let name: String
    public let roomCode: String
    public let hostName: String
    public let hostAddress: String
    public let port: UInt16
    public var connectedDevices: Int
    public let maxDevices: Int
    public let protocolVersion: Int
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        roomCode: String = RoomInfo.generateRoomCode(),
        hostName: String,
        hostAddress: String = "",
        port: UInt16 = 0,
        connectedDevices: Int = 0,
        maxDevices: Int = 8,
        protocolVersion: Int = 1,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.roomCode = roomCode
        self.hostName = hostName
        self.hostAddress = hostAddress
        self.port = port
        self.connectedDevices = connectedDevices
        self.maxDevices = maxDevices
        self.protocolVersion = protocolVersion
        self.createdAt = createdAt
    }

    /// Generate a cryptographically secure room code with high entropy.
    public static func generateRoomCode() -> String {
        SessionSecurity.generateSecureRoomCode()
    }

    /// Generate a fun room name.
    public static func generateRoomName() -> String {
        let adjectives = [
            "Cosmic", "Vibrant", "Electric", "Golden", "Crystal",
            "Sonic", "Stellar", "Radiant", "Thunder", "Velvet"
        ]
        let nouns = [
            "Stage", "Studio", "Arena", "Lounge", "Theater",
            "Chamber", "Hall", "Dome", "Wave", "Pulse"
        ]
        let adj = adjectives.randomElement() ?? "Sync"
        let noun = nouns.randomElement() ?? "Room"
        return "\(adj) \(noun)"
    }
}

// MARK: - Control Messages

/// Messages sent over the TCP control channel between host and clients.
public enum ControlMessage: Sendable {
    case joinRequest(JoinRequest)
    case joinResponse(JoinResponse)
    case streamStart(StreamStartCommand)
    case streamStop
    case heartbeat(HeartbeatMessage)
    case channelAssignment(ChannelAssignmentMessage)
    case volumeChange(VolumeChangeMessage)
    case configUpdate(SessionConfig)
    case disconnect(DisconnectMessage)

    // Explicit coding for enum with associated values
    enum CodingKeys: String, CodingKey {
        case type, payload
    }

    enum MessageType: String, Codable {
        case joinRequest, joinResponse, streamStart, streamStop
        case heartbeat, channelAssignment, volumeChange
        case configUpdate, disconnect
    }
}

// MARK: - Control Message Payloads

public struct JoinRequest: Sendable, Codable {
    public let deviceInfo: DeviceInfo
    public let capabilities: DeviceCapabilities
    public let roomCode: String

    public init(deviceInfo: DeviceInfo, capabilities: DeviceCapabilities, roomCode: String) {
        self.deviceInfo = deviceInfo
        self.capabilities = capabilities
        self.roomCode = roomCode
    }
}

public struct JoinResponse: Sendable, Codable {
    public let accepted: Bool
    public let clientId: UUID?
    public let sessionConfig: SessionConfig?
    public let reason: String?

    public init(accepted: Bool, clientId: UUID?, sessionConfig: SessionConfig?, reason: String? = nil) {
        self.accepted = accepted
        self.clientId = clientId
        self.sessionConfig = sessionConfig
        self.reason = reason
    }
}

public struct StreamStartCommand: Sendable, Codable {
    public let audioPort: UInt16
    public let syncPort: UInt16
    public let startTimestamp: UInt64

    public init(audioPort: UInt16, syncPort: UInt16, startTimestamp: UInt64) {
        self.audioPort = audioPort
        self.syncPort = syncPort
        self.startTimestamp = startTimestamp
    }
}

public struct HeartbeatMessage: Sendable, Codable {
    public let timestamp: UInt64
    public let syncOffset: Double
    public let bufferLevel: Double

    public init(timestamp: UInt64, syncOffset: Double, bufferLevel: Double) {
        self.timestamp = timestamp
        self.syncOffset = syncOffset
        self.bufferLevel = bufferLevel
    }
}

public struct ChannelAssignmentMessage: Sendable, Codable {
    public let deviceId: UUID
    public let channels: Set<SurroundChannel>

    public init(deviceId: UUID, channels: Set<SurroundChannel>) {
        self.deviceId = deviceId
        self.channels = channels
    }
}

public struct VolumeChangeMessage: Sendable, Codable {
    public let deviceId: UUID?  // nil = master volume
    public let volume: Float

    public init(deviceId: UUID?, volume: Float) {
        self.deviceId = deviceId
        self.volume = volume
    }
}

public struct DisconnectMessage: Sendable, Codable {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }
}

import Foundation

// MARK: - Device Info

/// Represents a connected device in the SyncSurround network.
public struct DeviceInfo: Identifiable, Sendable, Codable, Equatable {
    public let id: UUID
    public let name: String
    public let modelName: String
    public var role: DeviceRole
    public var connectionState: ConnectionState
    public var assignedChannels: Set<SurroundChannel>
    public var syncOffsetMs: Double
    public var networkLatencyMs: Double
    public var volume: Float
    public let joinedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        modelName: String = "",
        role: DeviceRole = .client,
        connectionState: ConnectionState = .connecting,
        assignedChannels: Set<SurroundChannel> = [],
        syncOffsetMs: Double = 0,
        networkLatencyMs: Double = 0,
        volume: Float = 1.0,
        joinedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.modelName = modelName
        self.role = role
        self.connectionState = connectionState
        self.assignedChannels = assignedChannels
        self.syncOffsetMs = syncOffsetMs
        self.networkLatencyMs = networkLatencyMs
        self.volume = volume
        self.joinedAt = joinedAt
    }
}

// MARK: - Device Role

public enum DeviceRole: String, Sendable, Codable {
    case host
    case client

    public var displayName: String {
        switch self {
        case .host: return "Host (Source)"
        case .client: return "Client (Speaker)"
        }
    }
}

// MARK: - Connection State

public enum ConnectionState: String, Sendable, Codable, Equatable {
    case connecting
    case syncing
    case synchronized
    case streaming
    case disconnected
    case error

    public var displayName: String {
        switch self {
        case .connecting: return "Connecting..."
        case .syncing: return "Syncing Clock..."
        case .synchronized: return "Synchronized"
        case .streaming: return "Streaming"
        case .disconnected: return "Disconnected"
        case .error: return "Error"
        }
    }

    public var isActive: Bool {
        switch self {
        case .synchronized, .streaming: return true
        default: return false
        }
    }
}

// MARK: - Device Capabilities

/// Capabilities reported by a device during handshake.
public struct DeviceCapabilities: Sendable, Codable {
    public let supportedSampleRates: [Double]
    public let maxChannels: Int
    public let supportsOpus: Bool
    public let protocolVersion: Int

    public static let current = DeviceCapabilities(
        supportedSampleRates: [44100, 48000, 96000],
        maxChannels: 8,
        supportsOpus: true,
        protocolVersion: 1
    )

    public init(
        supportedSampleRates: [Double],
        maxChannels: Int,
        supportsOpus: Bool,
        protocolVersion: Int
    ) {
        self.supportedSampleRates = supportedSampleRates
        self.maxChannels = maxChannels
        self.supportsOpus = supportsOpus
        self.protocolVersion = protocolVersion
    }
}

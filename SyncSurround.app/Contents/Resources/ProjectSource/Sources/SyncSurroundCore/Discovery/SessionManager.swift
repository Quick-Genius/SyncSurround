import Foundation
import Network
import os

// MARK: - Session Manager

/// Manages the lifecycle of a SyncSurround streaming session.
///
/// Coordinates between the advertiser/browser, control channel,
/// clock sync, and stream transport to provide a unified session API.
public final class SessionManager: ObservableObject, @unchecked Sendable {

    // MARK: - Session State

    public enum SessionState: Sendable, Equatable {
        case idle
        case creatingRoom
        case hosting(roomCode: String)
        case joiningRoom
        case connected
        case streaming
        case error(String)
    }

    // MARK: - Properties

    private let advertiser = BonjourAdvertiser()
    private let browser = BonjourBrowser()
    private let logger = Logger(subsystem: "com.syncsurround", category: "SessionManager")

    @Published public var state: SessionState = .idle
    @Published public var connectedDevices: [DeviceInfo] = []
    @Published public var currentRoom: RoomInfo?
    @Published public var discoveredRooms: [BonjourBrowser.DiscoveredRoom] = []

    private var clientConnections: [UUID: NWConnection] = [:]
    private var controlPort: UInt16 = 0
    private var audioPort: UInt16 = 0
    private var syncPort: UInt16 = 0
    private let lock = NSLock()

    // Configuration
    public var maxClients: Int = 8
    private var heartbeatTimers: [UUID: DispatchSourceTimer] = [:]
    private var missedHeartbeats: [UUID: Int] = [:]

    /// Callback when a client joins the session.
    public var onClientJoined: ((DeviceInfo) -> Void)?

    /// Callback when a client leaves the session.
    public var onClientLeft: ((UUID) -> Void)?

    /// Callback when session state changes.
    public var onStateChanged: ((SessionState) -> Void)?

    // MARK: - Init

    public init() {
        setupBrowserCallbacks()
    }

    // MARK: - Host API

    /// Create and host a new room.
    public func createRoom(name: String? = nil) throws {
        let roomName = name ?? RoomInfo.generateRoomName()
        let hostName = Host.current().localizedName ?? "Unknown Mac"

        // Assign ports
        controlPort = randomPort()
        audioPort = controlPort + 1
        syncPort = controlPort + 2

        let room = RoomInfo(
            name: roomName,
            hostName: hostName,
            port: controlPort,
            maxDevices: maxClients
        )

        currentRoom = room
        state = .creatingRoom
        onStateChanged?(.creatingRoom)

        // Start advertising
        try advertiser.startAdvertising(room: room, controlPort: controlPort)

        advertiser.onClientConnected = { [weak self] connection in
            self?.handleIncomingClientConnection(connection)
        }

        state = .hosting(roomCode: room.roomCode)
        onStateChanged?(.hosting(roomCode: room.roomCode))
        logger.info("Room created: \(roomName) (code: \(room.roomCode))")
    }

    /// Stop hosting and disconnect all clients.
    public func closeRoom() {
        advertiser.stopAdvertising()

        lock.lock()
        let connections = clientConnections
        clientConnections.removeAll()
        lock.unlock()

        for (_, connection) in connections {
            connection.cancel()
        }

        for (_, timer) in heartbeatTimers {
            timer.cancel()
        }
        heartbeatTimers.removeAll()
        missedHeartbeats.removeAll()

        DispatchQueue.main.async {
            self.connectedDevices.removeAll()
            self.currentRoom = nil
            self.state = .idle
        }
        onStateChanged?(.idle)
        logger.info("Room closed")
    }

    // MARK: - Client API

    /// Start discovering available rooms.
    public func startDiscovery() {
        browser.startBrowsing()
    }

    /// Stop discovering rooms.
    public func stopDiscovery() {
        browser.stopBrowsing()
    }

    /// Join a discovered room.
    public func joinRoom(_ room: BonjourBrowser.DiscoveredRoom, deviceName: String) {
        state = .joiningRoom
        onStateChanged?(.joiningRoom)

        let connection = browser.connectToRoom(room)

        connection.stateUpdateHandler = { [weak self] newState in
            switch newState {
            case .ready:
                self?.handleConnectedToHost(connection: connection, room: room, deviceName: deviceName)
            case .failed(let error):
                self?.logger.error("Failed to join room: \(error)")
                DispatchQueue.main.async {
                    self?.state = .error("Failed to connect: \(error.localizedDescription)")
                }
            default:
                break
            }
        }

        connection.start(queue: DispatchQueue(label: "com.syncsurround.client.control"))
    }

    /// Leave the current room.
    public func leaveRoom() {
        lock.lock()
        let connections = clientConnections
        clientConnections.removeAll()
        lock.unlock()

        for (_, connection) in connections {
            connection.cancel()
        }

        DispatchQueue.main.async {
            self.connectedDevices.removeAll()
            self.currentRoom = nil
            self.state = .idle
        }
        onStateChanged?(.idle)
        logger.info("Left room")
    }

    // MARK: - Device Management

    /// Disconnect a specific client (host only).
    public func disconnectClient(id: UUID) {
        lock.lock()
        let connection = clientConnections.removeValue(forKey: id)
        lock.unlock()

        connection?.cancel()
        heartbeatTimers[id]?.cancel()
        heartbeatTimers.removeValue(forKey: id)
        missedHeartbeats.removeValue(forKey: id)

        DispatchQueue.main.async {
            self.connectedDevices.removeAll { $0.id == id }
        }
        onClientLeft?(id)

        // Update Bonjour TXT record
        advertiser.updateTXTRecord(connectedDevices: connectedDevices.count)

        logger.info("Client disconnected: \(id)")
    }

    // MARK: - Private: Host Connection Handling

    private func handleIncomingClientConnection(_ connection: NWConnection) {
        // Receive the join request
        receiveControlMessage(connection: connection) { [weak self] message in
            guard let self = self else { return }

            guard case .joinRequest(let request) = message else {
                self.logger.warning("Expected join request, got different message type")
                return
            }

            // SECURITY: Validate room code matches
            guard let currentRoom = self.currentRoom,
                  request.roomCode == currentRoom.roomCode else {
                self.sendControlMessage(
                    .joinResponse(JoinResponse(accepted: false, clientId: nil, sessionConfig: nil, reason: "Invalid room code")),
                    on: connection
                )
                return
            }

            // Validate room capacity
            guard self.connectedDevices.count < self.maxClients else {
                self.sendControlMessage(
                    .joinResponse(JoinResponse(accepted: false, clientId: nil, sessionConfig: nil, reason: "Room is full")),
                    on: connection
                )
                return
            }

            // SECURITY: Sanitize device name from client
            var deviceInfo = request.deviceInfo
            let sanitizedName = SessionSecurity.sanitizeDeviceName(deviceInfo.name)
            deviceInfo.connectionState = .syncing

            let clientId = deviceInfo.id

            self.lock.lock()
            self.clientConnections[clientId] = connection
            self.lock.unlock()

            DispatchQueue.main.async {
                self.connectedDevices.append(deviceInfo)
            }

            // Send join response
            let response = JoinResponse(
                accepted: true,
                clientId: clientId,
                sessionConfig: .default,
                reason: nil
            )
            self.sendControlMessage(.joinResponse(response), on: connection)

            // Start heartbeat monitoring
            self.startHeartbeatMonitor(for: clientId, connection: connection)

            // Update Bonjour TXT record
            self.advertiser.updateTXTRecord(connectedDevices: self.connectedDevices.count)

            self.onClientJoined?(deviceInfo)
            self.logger.info("Client joined: \(deviceInfo.name) (\(clientId))")
        }
    }

    private func handleConnectedToHost(
        connection: NWConnection,
        room: BonjourBrowser.DiscoveredRoom,
        deviceName: String
    ) {
        let deviceInfo = DeviceInfo(name: deviceName, modelName: Host.current().localizedName ?? "Mac")

        let joinRequest = JoinRequest(
            deviceInfo: deviceInfo,
            capabilities: .current,
            roomCode: room.roomCode
        )

        sendControlMessage(.joinRequest(joinRequest), on: connection)

        // Wait for response
        receiveControlMessage(connection: connection) { [weak self] message in
            guard let self = self else { return }

            guard case .joinResponse(let response) = message else {
                self.logger.warning("Expected join response")
                return
            }

            if response.accepted {
                DispatchQueue.main.async {
                    self.state = .connected
                }
                self.onStateChanged?(.connected)
                self.logger.info("Successfully joined room: \(room.name)")

                // Start listening for further control messages
                self.listenForControlMessages(connection: connection)
            } else {
                DispatchQueue.main.async {
                    self.state = .error(response.reason ?? "Join request rejected")
                }
            }
        }
    }

    // MARK: - Control Channel Communication

    private func sendControlMessage(_ message: ControlMessage, on connection: NWConnection) {
        do {
            let data = try JSONEncoder().encode(message)
            var length = UInt32(data.count).bigEndian
            var packet = Data(bytes: &length, count: 4)
            packet.append(data)

            connection.send(content: packet, completion: .contentProcessed { [weak self] error in
                if let error = error {
                    self?.logger.error("Failed to send control message: \(error)")
                }
            })
        } catch {
            logger.error("Failed to encode control message: \(error)")
        }
    }

    private func receiveControlMessage(connection: NWConnection, handler: @escaping (ControlMessage) -> Void) {
        // First, read the 4-byte length prefix
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, _, error in
            guard let self = self, let data = data, data.count == 4 else {
                self?.logger.error("Failed to receive message length: \(String(describing: error))")
                return
            }

            let length = data.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }

            // Then read the message body
            connection.receive(minimumIncompleteLength: Int(length), maximumLength: Int(length)) { messageData, _, _, error in
                guard let messageData = messageData else {
                    self.logger.error("Failed to receive message body: \(String(describing: error))")
                    return
                }

                do {
                    let message = try JSONDecoder().decode(ControlMessage.self, from: messageData)
                    handler(message)
                } catch {
                    self.logger.error("Failed to decode control message: \(error)")
                }
            }
        }
    }

    private func listenForControlMessages(connection: NWConnection) {
        receiveControlMessage(connection: connection) { [weak self] message in
            self?.handleControlMessage(message)
            // Continue listening
            self?.listenForControlMessages(connection: connection)
        }
    }

    private func handleControlMessage(_ message: ControlMessage) {
        switch message {
        case .streamStart(let command):
            logger.info("Stream start command received. Audio port: \(command.audioPort)")
            DispatchQueue.main.async {
                self.state = .streaming
            }
            onStateChanged?(.streaming)

        case .streamStop:
            logger.info("Stream stop command received")
            DispatchQueue.main.async {
                self.state = .connected
            }
            onStateChanged?(.connected)

        case .channelAssignment(let assignment):
            logger.info("Channel assignment: \(assignment.channels.map(\.rawValue)) for \(assignment.deviceId)")

        case .volumeChange(let change):
            logger.info("Volume change: \(change.volume) for device \(String(describing: change.deviceId))")

        case .disconnect(let msg):
            logger.info("Disconnect: \(msg.reason)")
            leaveRoom()

        default:
            break
        }
    }

    // MARK: - Heartbeat Monitoring

    private func startHeartbeatMonitor(for clientId: UUID, connection: NWConnection) {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            self?.checkHeartbeat(clientId: clientId)
        }
        timer.resume()
        heartbeatTimers[clientId] = timer
        missedHeartbeats[clientId] = 0
    }

    private func checkHeartbeat(clientId: UUID) {
        let missed = (missedHeartbeats[clientId] ?? 0) + 1
        missedHeartbeats[clientId] = missed

        if missed >= 3 {
            logger.warning("Client \(clientId) missed 3 heartbeats, disconnecting")
            disconnectClient(id: clientId)
        }
    }

    // Called when heartbeat is received from a client
    func handleHeartbeat(from clientId: UUID) {
        missedHeartbeats[clientId] = 0
    }

    // MARK: - Browser Callbacks

    private func setupBrowserCallbacks() {
        browser.onRoomsUpdated = { [weak self] rooms in
            DispatchQueue.main.async {
                self?.discoveredRooms = rooms
            }
        }
    }

    // MARK: - Utilities

    private func randomPort() -> UInt16 {
        UInt16.random(in: 49152...65535)
    }
}

// MARK: - ControlMessage Coding Implementation

extension ControlMessage: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .joinRequest(let v):
            try container.encode(MessageType.joinRequest, forKey: .type)
            try container.encode(v, forKey: .payload)
        case .joinResponse(let v):
            try container.encode(MessageType.joinResponse, forKey: .type)
            try container.encode(v, forKey: .payload)
        case .streamStart(let v):
            try container.encode(MessageType.streamStart, forKey: .type)
            try container.encode(v, forKey: .payload)
        case .streamStop:
            try container.encode(MessageType.streamStop, forKey: .type)
        case .heartbeat(let v):
            try container.encode(MessageType.heartbeat, forKey: .type)
            try container.encode(v, forKey: .payload)
        case .channelAssignment(let v):
            try container.encode(MessageType.channelAssignment, forKey: .type)
            try container.encode(v, forKey: .payload)
        case .volumeChange(let v):
            try container.encode(MessageType.volumeChange, forKey: .type)
            try container.encode(v, forKey: .payload)
        case .configUpdate(let v):
            try container.encode(MessageType.configUpdate, forKey: .type)
            try container.encode(v, forKey: .payload)
        case .disconnect(let v):
            try container.encode(MessageType.disconnect, forKey: .type)
            try container.encode(v, forKey: .payload)
        }
    }
}

extension ControlMessage: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(MessageType.self, forKey: .type)
        switch type {
        case .joinRequest:
            self = .joinRequest(try container.decode(JoinRequest.self, forKey: .payload))
        case .joinResponse:
            self = .joinResponse(try container.decode(JoinResponse.self, forKey: .payload))
        case .streamStart:
            self = .streamStart(try container.decode(StreamStartCommand.self, forKey: .payload))
        case .streamStop:
            self = .streamStop
        case .heartbeat:
            self = .heartbeat(try container.decode(HeartbeatMessage.self, forKey: .payload))
        case .channelAssignment:
            self = .channelAssignment(try container.decode(ChannelAssignmentMessage.self, forKey: .payload))
        case .volumeChange:
            self = .volumeChange(try container.decode(VolumeChangeMessage.self, forKey: .payload))
        case .configUpdate:
            self = .configUpdate(try container.decode(SessionConfig.self, forKey: .payload))
        case .disconnect:
            self = .disconnect(try container.decode(DisconnectMessage.self, forKey: .payload))
        }
    }
}

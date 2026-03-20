import Foundation
import Network
import os

// MARK: - Bonjour Service Browser

/// Discovers SyncSurround rooms on the local network using Bonjour/mDNS.
///
/// Automatically browses for `_syncsurround._tcp` services and resolves
/// their TXT records to extract room metadata.
public final class BonjourBrowser: @unchecked Sendable {

    // MARK: - Discovered Room

    public struct DiscoveredRoom: Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let roomCode: String
        public let hostName: String
        public let connectedDevices: Int
        public let maxDevices: Int
        public let protocolVersion: Int
        public let endpoint: NWEndpoint

        public var isFull: Bool {
            connectedDevices >= maxDevices
        }
    }

    // MARK: - Properties

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.syncsurround.bonjour.browser")
    private let logger = Logger(subsystem: "com.syncsurround", category: "BonjourBrowser")
    private var _isBrowsing = false
    private var discoveredRooms: [NWEndpoint: DiscoveredRoom] = [:]
    private let lock = NSLock()

    /// Callback when the room list changes.
    public var onRoomsUpdated: (([DiscoveredRoom]) -> Void)?

    /// Callback for a specific room found event.
    public var onRoomFound: ((DiscoveredRoom) -> Void)?

    /// Callback for a room lost event.
    public var onRoomLost: ((UUID) -> Void)?

    // MARK: - Init

    public init() {}

    // MARK: - Public API

    public var isBrowsing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isBrowsing
    }

    /// Get the current list of discovered rooms.
    public var rooms: [DiscoveredRoom] {
        lock.lock()
        defer { lock.unlock() }
        return Array(discoveredRooms.values)
    }

    /// Start browsing for SyncSurround rooms.
    public func startBrowsing() {
        lock.lock()
        guard !_isBrowsing else {
            lock.unlock()
            return
        }
        lock.unlock()

        let params = NWParameters()
        params.includePeerToPeer = true

        let descriptor = NWBrowser.Descriptor.bonjour(
            type: BonjourAdvertiser.serviceType,
            domain: nil
        )

        let browser = NWBrowser(for: descriptor, using: params)

        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.logger.info("Bonjour browsing started")
                self?.lock.lock()
                self?._isBrowsing = true
                self?.lock.unlock()
            case .failed(let error):
                self?.logger.error("Bonjour browsing failed: \(error)")
                self?.lock.lock()
                self?._isBrowsing = false
                self?.lock.unlock()
            case .cancelled:
                self?.lock.lock()
                self?._isBrowsing = false
                self?.lock.unlock()
            default:
                break
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, changes in
            self?.handleBrowseResults(results: results, changes: changes)
        }

        browser.start(queue: queue)
        self.browser = browser
    }

    /// Stop browsing.
    public func stopBrowsing() {
        browser?.cancel()
        browser = nil

        lock.lock()
        _isBrowsing = false
        discoveredRooms.removeAll()
        lock.unlock()

        logger.info("Bonjour browsing stopped")
    }

    // MARK: - Connection

    /// Create a TCP connection to a discovered room's control channel.
    public func connectToRoom(_ room: DiscoveredRoom) -> NWConnection {
        let params = NWParameters.tcp
        params.includePeerToPeer = true

        let connection = NWConnection(to: room.endpoint, using: params)
        return connection
    }

    // MARK: - Private

    private func handleBrowseResults(
        results: Set<NWBrowser.Result>,
        changes: Set<NWBrowser.Result.Change>
    ) {
        for change in changes {
            switch change {
            case .added(let result):
                if let room = parseResult(result) {
                    lock.lock()
                    discoveredRooms[result.endpoint] = room
                    lock.unlock()
                    onRoomFound?(room)
                    logger.info("Room found: \(room.name) (\(room.roomCode))")
                }

            case .removed(let result):
                lock.lock()
                if let room = discoveredRooms.removeValue(forKey: result.endpoint) {
                    lock.unlock()
                    onRoomLost?(room.id)
                    logger.info("Room lost: \(room.name)")
                } else {
                    lock.unlock()
                }

            case .changed(old: _, new: let result, flags: _):
                if let room = parseResult(result) {
                    lock.lock()
                    discoveredRooms[result.endpoint] = room
                    lock.unlock()
                }

            case .identical:
                break

            @unknown default:
                break
            }
        }

        lock.lock()
        let rooms = Array(discoveredRooms.values)
        lock.unlock()
        onRoomsUpdated?(rooms)
    }

    private func parseResult(_ result: NWBrowser.Result) -> DiscoveredRoom? {
        guard case .service(let name, _, _, _) = result.endpoint else {
            return nil
        }

        // Extract TXT record metadata
        var roomId = UUID()
        var roomCode = ""
        var hostName = name
        var devices = 0
        var maxDevices = 8
        var version = 1

        if case .bonjour(let txtRecord) = result.metadata {
            if let id = txtRecord["roomId"], let uuid = UUID(uuidString: id) {
                roomId = uuid
            }
            if let code = txtRecord["roomCode"] {
                roomCode = code
            }
            if let host = txtRecord["hostName"] {
                hostName = host
            }
            if let d = txtRecord["devices"], let n = Int(d) {
                devices = n
            }
            if let m = txtRecord["maxDevices"], let n = Int(m) {
                maxDevices = n
            }
            if let v = txtRecord["version"], let n = Int(v) {
                version = n
            }
        }

        return DiscoveredRoom(
            id: roomId,
            name: name,
            roomCode: roomCode,
            hostName: hostName,
            connectedDevices: devices,
            maxDevices: maxDevices,
            protocolVersion: version,
            endpoint: result.endpoint
        )
    }
}

// MARK: - NWTXTRecord Extension

extension NWTXTRecord {
    subscript(key: String) -> String? {
        get {
            guard let entry = self.getEntry(for: key) else { return nil }
            if case .string(let value) = entry {
                return value
            }
            return nil
        }
        set {
            if let value = newValue {
                self.setEntry(.string(value), for: key)
            } else {
                self.removeEntry(key: key)
            }
        }
    }
}

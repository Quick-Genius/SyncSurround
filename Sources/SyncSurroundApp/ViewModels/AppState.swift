import Foundation
import SwiftUI
import Combine
import SyncSurroundCore

// MARK: - App Views

enum AppView: Hashable {
    case home
    case hostDashboard
    case joinRoom
    case spatialConfig
    case settings
}

// MARK: - App State

/// Central application state that coordinates all subsystems.
@MainActor
final class AppState: ObservableObject {

    // MARK: - Published State

    @Published var currentView: AppView = .home
    @Published var isHostMode: Bool = false
    @Published var isStreaming: Bool = false
    @Published var masterVolume: Float = 1.0
    @Published var errorMessage: String?

    // MARK: - Core Subsystems

    let sessionManager = SessionManager()
    let clockSync = ClockSyncEngine()
    let surroundRouter = SurroundRouter()
    let jitterBuffer = JitterBuffer()
    let driftCompensator = DriftCompensator()
    let updateChecker = SecureUpdateChecker()
    let sessionSecurity = SessionSecurity()

    // These are initialized lazily since they depend on other components
    private(set) var ringBuffer: RingBuffer!
    private(set) var captureEngine: AudioCaptureEngine!
    private(set) var playbackEngine: PlaybackEngine!
    private(set) var streamTransport: StreamTransport!

    // MARK: - Configuration

    var sessionConfig: SessionConfig = .default

    // MARK: - Init

    init() {}

    // MARK: - Initialization

    func initialize() {
        // Create ring buffer (16384 samples * 8 channels * 4 bytes = 512KB)
        ringBuffer = RingBuffer(capacity: 16384 * 8 * 4)

        // Create audio engines
        captureEngine = AudioCaptureEngine(
            config: .default,
            ringBuffer: ringBuffer,
            clockSync: clockSync
        )

        playbackEngine = PlaybackEngine(
            config: .default,
            jitterBuffer: jitterBuffer,
            clockSync: clockSync,
            driftCompensator: driftCompensator
        )

        // Setup callbacks
        setupCallbacks()
    }

    // MARK: - Host Mode

    func startHosting(roomName: String? = nil) {
        do {
            isHostMode = true
            try sessionManager.createRoom(name: roomName)

            // Initialize stream transport in host mode
            streamTransport = StreamTransport(
                mode: .host,
                config: sessionConfig,
                clockSync: clockSync,
                jitterBuffer: jitterBuffer
            )

            // Wire up audio capture to stream transport
            captureEngine.onAudioCaptured = { [weak self] data, timestamp, frameCount in
                guard let self = self else { return }
                self.streamTransport.sendAudio(
                    pcmData: data,
                    frameCount: frameCount,
                    channelAssignments: self.surroundRouter.channelAssignmentMap
                )
            }
        } catch {
            errorMessage = "Failed to create room: \(error.localizedDescription)"
        }
    }

    func startStreaming() {
        guard isHostMode else { return }

        do {
            try captureEngine.start()
            streamTransport.start()
            isStreaming = true
        } catch {
            errorMessage = "Failed to start streaming: \(error.localizedDescription)"
        }
    }

    func stopStreaming() {
        captureEngine.stop()
        streamTransport?.stop()
        isStreaming = false
    }

    func stopHosting() {
        stopStreaming()
        sessionManager.closeRoom()
        isHostMode = false
    }

    // MARK: - Client Mode

    func joinRoom(_ room: BonjourBrowser.DiscoveredRoom, deviceName: String) {
        isHostMode = false

        // Initialize stream transport in client mode
        streamTransport = StreamTransport(
            mode: .client,
            config: sessionConfig,
            clockSync: clockSync,
            jitterBuffer: jitterBuffer
        )

        sessionManager.joinRoom(room, deviceName: deviceName)
    }

    func startPlayback() {
        do {
            try playbackEngine.start()
        } catch {
            errorMessage = "Failed to start playback: \(error.localizedDescription)"
        }
    }

    func stopPlayback() {
        playbackEngine.stop()
    }

    func leaveRoom() {
        stopPlayback()
        streamTransport?.stop()
        sessionManager.leaveRoom()
    }

    // MARK: - Volume Control

    func setMasterVolume(_ volume: Float) {
        masterVolume = volume
        playbackEngine?.volume = volume
    }

    // MARK: - Callbacks

    private func setupCallbacks() {
        sessionManager.onClientJoined = { [weak self] device in
            guard let self = self, let transport = self.streamTransport else { return }
            // Add client to stream transport
            // In production, the client's audio port comes from the handshake
            let audioPort = UInt16(49200 + self.sessionManager.connectedDevices.count)
            transport.addClient(id: device.id, host: "placeholder", port: audioPort)
        }

        sessionManager.onClientLeft = { [weak self] deviceId in
            self?.streamTransport?.removeClient(id: deviceId)
            self?.surroundRouter.removeAssignment(for: deviceId)
        }

        clockSync.onStateChanged = { [weak self] state in
            // Update UI based on sync state
            if case .synchronized(let offset, let rtt) = state {
                DispatchQueue.main.async {
                    // Could update device info here
                    _ = offset
                    _ = rtt
                }
            }
        }
    }
}

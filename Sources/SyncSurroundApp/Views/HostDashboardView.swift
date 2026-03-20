import SwiftUI
import SyncSurroundCore

// MARK: - Room Name History

/// Persists previously used room names using UserDefaults.
final class RoomNameHistory: ObservableObject {
    private static let key = "com.syncsurround.roomNameHistory"
    private static let maxEntries = 10

    @Published var names: [String] = []

    init() {
        names = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
    }

    func add(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Remove duplicate if it already exists, then prepend
        names.removeAll { $0 == trimmed }
        names.insert(trimmed, at: 0)

        // Keep only the most recent entries
        if names.count > Self.maxEntries {
            names = Array(names.prefix(Self.maxEntries))
        }

        UserDefaults.standard.set(names, forKey: Self.key)
    }

    func remove(_ name: String) {
        names.removeAll { $0 == name }
        UserDefaults.standard.set(names, forKey: Self.key)
    }
}

// MARK: - Host Dashboard View

struct HostDashboardView: View {
    @ObservedObject var appState: AppState
    @StateObject private var nameHistory = RoomNameHistory()
    @State private var roomName: String = ""
    @State private var masterVolume: Float = 1.0
    @State private var isStreaming = false
    @State private var showSuggestions = false

    var isHosting: Bool {
        if case .hosting = appState.sessionManager.state { return true }
        if case .streaming = appState.sessionManager.state { return true }
        return false
    }

    /// Filter suggestions based on current text input.
    private var filteredSuggestions: [String] {
        if roomName.isEmpty {
            return nameHistory.names
        }
        return nameHistory.names.filter {
            $0.localizedCaseInsensitiveContains(roomName)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Room Creation / Status
                roomSection

                if isHosting {
                    // Connected Devices
                    devicesSection

                    // Stream Controls
                    controlsSection

                    // Statistics
                    statsSection
                }
            }
            .padding(24)
        }
        .navigationTitle("Host Room")
        .toolbar {
            if isHosting {
                ToolbarItem(placement: .primaryAction) {
                    Button("Close Room", role: .destructive) {
                        appState.sessionManager.closeRoom()
                    }
                }
            }
        }
    }

    // MARK: - Room Section

    private var roomSection: some View {
        GroupBox {
            if isHosting, let room = appState.sessionManager.currentRoom {
                VStack(spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(room.name)
                                .font(.title2)
                                .fontWeight(.semibold)

                            Text("Room Code")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        // Room code display
                        HStack(spacing: 4) {
                            ForEach(Array(room.roomCode.enumerated()), id: \.offset) { _, char in
                                Text(String(char))
                                    .font(.title.monospaced())
                                    .fontWeight(.bold)
                                    .frame(width: 36, height: 44)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(Color.blue.opacity(0.1))
                                    )
                            }
                        }
                    }

                    HStack {
                        Label(
                            "\(appState.sessionManager.connectedDevices.count) / \(room.maxDevices) devices",
                            systemImage: "laptopcomputer"
                        )
                        .foregroundStyle(.secondary)

                        Spacer()

                        Circle()
                            .fill(.green)
                            .frame(width: 8, height: 8)
                        Text("Broadcasting")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    // Room name input
                    TextField("Room Name (optional)", text: $roomName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { createRoom() }

                    // Previous room name suggestions
                    if !filteredSuggestions.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Recent names")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(filteredSuggestions, id: \.self) { name in
                                        Button {
                                            roomName = name
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: "clock.arrow.circlepath")
                                                    .font(.caption2)
                                                Text(name)
                                                    .font(.caption)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(
                                                Capsule()
                                                    .fill(Color.blue.opacity(0.1))
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    Button {
                        createRoom()
                    } label: {
                        Label("Create Room", systemImage: "plus.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        } label: {
            Label("Room", systemImage: "wifi.circle.fill")
        }
    }

    // MARK: - Devices Section

    private var devicesSection: some View {
        GroupBox {
            if appState.sessionManager.connectedDevices.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text("Waiting for devices to connect...")
                        .foregroundStyle(.secondary)
                    Text("Share the room code with other devices")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                VStack(spacing: 8) {
                    ForEach(appState.sessionManager.connectedDevices) { device in
                        DeviceRow(device: device) {
                            appState.sessionManager.disconnectClient(id: device.id)
                        }
                    }
                }
            }
        } label: {
            Label("Connected Devices (\(appState.sessionManager.connectedDevices.count))",
                  systemImage: "hifispeaker.2.fill")
        }
    }

    // MARK: - Controls Section

    private var controlsSection: some View {
        GroupBox {
            VStack(spacing: 16) {
                // Master Volume
                HStack {
                    Image(systemName: masterVolume > 0 ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .foregroundStyle(.blue)
                        .frame(width: 24)

                    Slider(value: $masterVolume, in: 0...1)

                    Text("\(Int(masterVolume * 100))%")
                        .monospacedDigit()
                        .frame(width: 44)
                }

                Divider()

                // Stream Toggle
                HStack {
                    VStack(alignment: .leading) {
                        Text(isStreaming ? "Streaming" : "Stream Paused")
                            .font(.headline)
                        Text(isStreaming ? "Audio is being sent to all connected devices" : "Press play to start streaming")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        isStreaming.toggle()
                    } label: {
                        Image(systemName: isStreaming ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isStreaming ? .orange : .green)
                }
            }
        } label: {
            Label("Controls", systemImage: "slider.horizontal.3")
        }
    }

    // MARK: - Stats Section

    private var statsSection: some View {
        GroupBox {
            LazyVGrid(columns: [
                GridItem(.flexible()),
                GridItem(.flexible()),
                GridItem(.flexible()),
                GridItem(.flexible()),
            ], spacing: 12) {
                StatCard(title: "Latency", value: "< 5 ms", icon: "clock.fill")
                StatCard(title: "Packets/s", value: "187", icon: "arrow.up.arrow.down")
                StatCard(title: "Bandwidth", value: "3.1 Mbps", icon: "network")
                StatCard(title: "Buffer", value: "92%", icon: "chart.bar.fill")
            }
        } label: {
            Label("Statistics", systemImage: "chart.xyaxis.line")
        }
    }

    // MARK: - Actions

    private func createRoom() {
        let finalName = roomName.isEmpty ? nil : roomName
        // Save the name to history before creating
        if let name = finalName {
            nameHistory.add(name)
        }
        do {
            try appState.sessionManager.createRoom(name: finalName)
        } catch {
            // Handle error
        }
    }
}

// MARK: - Device Row

struct DeviceRow: View {
    let device: DeviceInfo
    let onDisconnect: () -> Void
    @State private var volume: Float = 1.0

    var body: some View {
        HStack(spacing: 12) {
            // Device Icon
            Image(systemName: "laptopcomputer")
                .font(.title3)
                .foregroundStyle(.blue)
                .frame(width: 32)

            // Device Info
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .fontWeight(.medium)

                HStack(spacing: 8) {
                    Text(device.connectionState.displayName)
                        .font(.caption)
                        .foregroundStyle(device.connectionState.isActive ? .green : .orange)

                    if device.syncOffsetMs != 0 {
                        Text(String(format: "%.1f ms offset", device.syncOffsetMs))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            // Channel badges
            ForEach(Array(device.assignedChannels), id: \.self) { channel in
                Text(channel.rawValue)
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.blue.opacity(0.15)))
            }

            // Volume
            Slider(value: $volume, in: 0...1)
                .frame(width: 80)

            // Disconnect
            Button {
                onDisconnect()
            } label: {
                Image(systemName: "xmark.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Stat Card

struct StatCard: View {
    let title: String
    let value: String
    let icon: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.blue)
            Text(value)
                .font(.headline)
                .monospacedDigit()
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

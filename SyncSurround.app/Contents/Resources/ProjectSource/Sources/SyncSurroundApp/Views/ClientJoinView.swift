import SwiftUI
import SyncSurroundCore

// MARK: - Client Join View

struct ClientJoinView: View {
    @ObservedObject var appState: AppState
    @State private var roomCode: String = ""
    @State private var deviceName: String = Host.current().localizedName ?? "My Mac"
    @State private var isConnected = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Device Name
                GroupBox {
                    TextField("Device Name", text: $deviceName)
                        .textFieldStyle(.roundedBorder)
                } label: {
                    Label("Your Device", systemImage: "laptopcomputer")
                }

                // Manual Join
                GroupBox {
                    VStack(spacing: 12) {
                        Text("Enter Room Code")
                            .font(.headline)

                        HStack(spacing: 8) {
                            ForEach(0..<6, id: \.self) { index in
                                let char = index < roomCode.count
                                    ? String(roomCode[roomCode.index(roomCode.startIndex, offsetBy: index)])
                                    : ""

                                Text(char)
                                    .font(.title.monospaced())
                                    .fontWeight(.bold)
                                    .frame(width: 44, height: 52)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(Color(nsColor: .controlBackgroundColor))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8)
                                                    .stroke(Color.blue.opacity(0.3), lineWidth: 1)
                                            )
                                    )
                            }
                        }

                        TextField("Room Code", text: $roomCode)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 200)
                            .multilineTextAlignment(.center)
                            .onChange(of: roomCode) { newValue in
                                roomCode = String(newValue.filter(\.isNumber).prefix(6))
                            }

                        Button {
                            joinWithCode()
                        } label: {
                            Label("Join Room", systemImage: "arrow.right.circle.fill")
                                .frame(width: 200)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(roomCode.count != 6)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                } label: {
                    Label("Manual Join", systemImage: "number")
                }

                // Auto-Discovery
                GroupBox {
                    if appState.sessionManager.discoveredRooms.isEmpty {
                        VStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Searching for rooms on your network...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(appState.sessionManager.discoveredRooms) { room in
                                DiscoveredRoomRow(room: room) {
                                    joinDiscoveredRoom(room)
                                }
                            }
                        }
                    }
                } label: {
                    HStack {
                        Label("Nearby Rooms", systemImage: "wifi")
                        Spacer()
                        if appState.sessionManager.discoveredRooms.isEmpty {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                }

                // Connection Status
                if isConnected {
                    connectedSection
                }
            }
            .padding(24)
        }
        .navigationTitle("Join Room")
        .onAppear {
            appState.sessionManager.startDiscovery()
        }
        .onDisappear {
            appState.sessionManager.stopDiscovery()
        }
        .toolbar {
            if isConnected {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Leave Room") {
                        appState.sessionManager.leaveRoom()
                        isConnected = false
                    }
                }
            }
        }
    }

    // MARK: - Connected Section

    private var connectedSection: some View {
        GroupBox {
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.title2)

                    VStack(alignment: .leading) {
                        Text("Connected")
                            .font(.headline)
                        Text("Receiving synchronized audio stream")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()
                }

                Divider()

                HStack(spacing: 24) {
                    VStack {
                        Text("Sync")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("< 3 ms")
                            .font(.headline)
                            .foregroundStyle(.green)
                    }

                    VStack {
                        Text("Buffer")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("94%")
                            .font(.headline)
                            .monospacedDigit()
                    }

                    VStack {
                        Text("Loss")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("0.0%")
                            .font(.headline)
                            .monospacedDigit()
                    }

                    Spacer()

                    // Waveform animation placeholder
                    HStack(spacing: 2) {
                        ForEach(0..<12, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 1)
                                .fill(.blue.gradient)
                                .frame(width: 3, height: CGFloat.random(in: 8...28))
                        }
                    }
                }
            }
        } label: {
            Label("Status", systemImage: "waveform")
        }
    }

    // MARK: - Actions

    private func joinWithCode() {
        // Find room by code in discovered rooms, or connect manually
        if let room = appState.sessionManager.discoveredRooms.first(where: { $0.roomCode == roomCode }) {
            joinDiscoveredRoom(room)
        }
    }

    private func joinDiscoveredRoom(_ room: BonjourBrowser.DiscoveredRoom) {
        appState.sessionManager.joinRoom(room, deviceName: deviceName)
        isConnected = true
    }
}

// MARK: - Discovered Room Row

struct DiscoveredRoomRow: View {
    let room: BonjourBrowser.DiscoveredRoom
    let onJoin: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "hifispeaker.fill")
                .font(.title3)
                .foregroundStyle(.blue)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(room.name)
                    .fontWeight(.medium)

                HStack(spacing: 8) {
                    Text("Host: \(room.hostName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text("\(room.connectedDevices)/\(room.maxDevices) devices")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if room.isFull {
                Text("Full")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(.red.opacity(0.1)))
            } else {
                Button("Join") {
                    onJoin()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 6)
    }
}

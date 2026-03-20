import SwiftUI
import SyncSurroundCore

// MARK: - Spatial Configuration View

struct SpatialConfigView: View {
    @ObservedObject var appState: AppState
    @State private var selectedLayout: SurroundLayout = .stereo
    @State private var devicePositions: [UUID: CGPoint] = [:]
    @State private var draggedDevice: UUID?

    var body: some View {
        GeometryReader { geo in
            if geo.size.width > 860 {
                // Wide: side-by-side
                HStack(spacing: 0) {
                    spatialMap
                    Divider()
                    controlPanel
                        .frame(width: 280)
                }
            } else {
                // Narrow: stacked vertically
                VStack(spacing: 0) {
                    spatialMap
                        .frame(height: geo.size.height * 0.55)
                    Divider()
                    controlPanel
                }
            }
        }
        .navigationTitle("Spatial Configuration")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Auto-Assign") {
                    autoAssign()
                }
            }
        }
    }

    // MARK: - Spatial Map

    private var spatialMap: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height) - 40
            let centerX = geo.size.width / 2
            let centerY = geo.size.height / 2

            ZStack {
                // Background room outline — square, centered
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.gray.opacity(0.3), lineWidth: 2)
                    .frame(width: side, height: side)
                    .position(x: centerX, y: centerY)

                // Room label
                Text("ROOM")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .position(x: centerX, y: centerY - side / 2 + 14)

                // Speaker position guides
                ForEach(selectedLayout.channels, id: \.self) { channel in
                    let pos = SpatialPosition.defaultPosition(for: channel)
                    let point = CGPoint(
                        x: centerX - side / 2 + pos.x * side,
                        y: centerY - side / 2 + pos.y * side
                    )
                    let iconSize = min(60, side * 0.12)

                    Circle()
                        .stroke(Color.blue.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4]))
                        .frame(width: iconSize, height: iconSize)
                        .position(point)

                    Text(channel.rawValue)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .position(x: point.x, y: point.y + iconSize / 2 + 10)
                }

                // Listener position (center)
                VStack(spacing: 4) {
                    Image(systemName: "person.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Listener")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .position(x: centerX, y: centerY)

                // Device icons (draggable)
                ForEach(appState.sessionManager.connectedDevices) { device in
                    let position = devicePositions[device.id] ?? CGPoint(
                        x: centerX + CGFloat.random(in: -50...50),
                        y: centerY + CGFloat.random(in: -50...50)
                    )

                    DeviceSpatialIcon(
                        device: device,
                        isSelected: draggedDevice == device.id
                    )
                    .position(position)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                draggedDevice = device.id
                                devicePositions[device.id] = value.location
                            }
                            .onEnded { value in
                                draggedDevice = nil
                                snapToNearestChannel(
                                    deviceId: device.id,
                                    location: value.location,
                                    mapSide: side,
                                    mapCenter: CGPoint(x: centerX, y: centerY)
                                )
                            }
                    )
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Control Panel

    private var controlPanel: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Layout Selection
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(SurroundLayout.allCases, id: \.self) { layout in
                            Button {
                                selectedLayout = layout
                                appState.surroundRouter.setLayout(layout)
                            } label: {
                                HStack {
                                    Image(systemName: selectedLayout == layout ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedLayout == layout ? .blue : .secondary)
                                    Text(layout.displayName)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } label: {
                    Label("Surround Layout", systemImage: "circle.hexagongrid")
                }

                // Channel Assignments
                GroupBox {
                    if appState.sessionManager.connectedDevices.isEmpty {
                        Text("No devices connected")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(appState.sessionManager.connectedDevices) { device in
                                ChannelAssignmentRow(
                                    device: device,
                                    availableChannels: selectedLayout.channels,
                                    onAssign: { channels in
                                        appState.surroundRouter.assignChannels(
                                            channels,
                                            to: device.id
                                        )
                                    }
                                )
                            }
                        }
                    }
                } label: {
                    Label("Channel Assignments", systemImage: "speaker.wave.3.fill")
                }

                // Info
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        InfoRow(label: "Channels", value: "\(selectedLayout.channelCount)")
                        InfoRow(label: "Devices", value: "\(appState.sessionManager.connectedDevices.count)")
                        InfoRow(label: "Unassigned", value: "\(unassignedChannelCount)")
                    }
                } label: {
                    Label("Summary", systemImage: "info.circle")
                }
            }
            .padding(12)
        }
    }

    // MARK: - Helpers

    private var unassignedChannelCount: Int {
        let assignedChannels = appState.surroundRouter.currentAssignments.values
            .flatMap(\.channels)
        let allChannels = Set(selectedLayout.channels)
        return allChannels.subtracting(assignedChannels).count
    }

    private func autoAssign() {
        let deviceIds = appState.sessionManager.connectedDevices.map(\.id)
        appState.surroundRouter.autoAssign(deviceIds: deviceIds)
    }

    private func snapToNearestChannel(
        deviceId: UUID,
        location: CGPoint,
        mapSide: CGFloat,
        mapCenter: CGPoint
    ) {
        var closestChannel: SurroundChannel?
        var closestDist: CGFloat = .infinity

        for channel in selectedLayout.channels {
            let pos = SpatialPosition.defaultPosition(for: channel)
            let point = CGPoint(
                x: mapCenter.x - mapSide / 2 + pos.x * mapSide,
                y: mapCenter.y - mapSide / 2 + pos.y * mapSide
            )
            let dist = hypot(location.x - point.x, location.y - point.y)

            if dist < closestDist && dist < 60 {
                closestDist = dist
                closestChannel = channel
            }
        }

        if let channel = closestChannel {
            let pos = SpatialPosition.defaultPosition(for: channel)
            withAnimation(.spring(response: 0.3)) {
                devicePositions[deviceId] = CGPoint(
                    x: mapCenter.x - mapSide / 2 + pos.x * mapSide,
                    y: mapCenter.y - mapSide / 2 + pos.y * mapSide
                )
            }
            appState.surroundRouter.assignChannels(
                [channel],
                to: deviceId,
                position: pos
            )
        }
    }
}

// MARK: - Device Spatial Icon

struct DeviceSpatialIcon: View {
    let device: DeviceInfo
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: "hifispeaker.fill")
                .font(.title2)
                .foregroundStyle(isSelected ? .white : .blue)
                .frame(width: 44, height: 44)
                .background(
                    Circle()
                        .fill(isSelected ? Color.blue : Color.blue.opacity(0.15))
                )
                .shadow(color: .blue.opacity(isSelected ? 0.4 : 0), radius: 8)

            Text(device.name)
                .font(.caption2)
                .fontWeight(.medium)
                .lineLimit(1)
                .frame(maxWidth: 70)
        }
    }
}

// MARK: - Channel Assignment Row

struct ChannelAssignmentRow: View {
    let device: DeviceInfo
    let availableChannels: [SurroundChannel]
    let onAssign: (Set<SurroundChannel>) -> Void
    @State private var selectedChannel: SurroundChannel?

    var body: some View {
        HStack {
            Text(device.name)
                .font(.caption)
                .lineLimit(1)

            Spacer()

            Picker("", selection: $selectedChannel) {
                Text("None").tag(Optional<SurroundChannel>.none)
                ForEach(availableChannels, id: \.self) { channel in
                    Text(channel.displayName).tag(Optional(channel))
                }
            }
            .pickerStyle(.menu)
            .frame(width: 100)
            .onChange(of: selectedChannel) { channel in
                if let channel {
                    onAssign([channel])
                }
            }
        }
    }
}

// MARK: - Info Row

struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .font(.caption)
    }
}

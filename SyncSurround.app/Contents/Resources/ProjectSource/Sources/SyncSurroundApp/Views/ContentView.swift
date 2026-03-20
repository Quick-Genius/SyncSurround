import SwiftUI
import SyncSurroundCore

// MARK: - Main Content View

struct ContentView: View {
    @StateObject private var appState = AppState()

    var body: some View {
        NavigationSplitView {
            SidebarView(appState: appState)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            switch appState.currentView {
            case .home:
                HomeView(appState: appState)
            case .hostDashboard:
                HostDashboardView(appState: appState)
            case .joinRoom:
                ClientJoinView(appState: appState)
            case .spatialConfig:
                SpatialConfigView(appState: appState)
            case .settings:
                SettingsView(appState: appState)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .onAppear {
            appState.initialize()
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        List(selection: $appState.currentView) {
            Section("SyncSurround") {
                NavigationLink(value: AppView.home) {
                    Label("Home", systemImage: "house.fill")
                }
            }

            Section("Session") {
                NavigationLink(value: AppView.hostDashboard) {
                    Label("Host Room", systemImage: "speaker.wave.3.fill")
                }
                NavigationLink(value: AppView.joinRoom) {
                    Label("Join Room", systemImage: "antenna.radiowaves.left.and.right")
                }
            }

            Section("Configuration") {
                NavigationLink(value: AppView.spatialConfig) {
                    Label("Spatial Layout", systemImage: "circle.hexagongrid.fill")
                }
            }

            Section {
                NavigationLink(value: AppView.settings) {
                    Label("Settings", systemImage: "gearshape.fill")
                }
            }
        }
        .listStyle(.sidebar)
    }
}

// MARK: - Home View

struct HomeView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(spacing: 32) {
            Spacer()

            // Logo / Title
            VStack(spacing: 12) {
                Image(systemName: "hifispeaker.2.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.blue.gradient)

                Text("SyncSurround")
                    .font(.largeTitle)
                    .fontWeight(.bold)

                Text("Transform your devices into a synchronized speaker system")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            // Quick Actions
            HStack(spacing: 24) {
                ActionCard(
                    title: "Create Room",
                    subtitle: "Host audio from this device",
                    icon: "speaker.wave.3.fill",
                    color: .blue
                ) {
                    appState.currentView = .hostDashboard
                }

                ActionCard(
                    title: "Join Room",
                    subtitle: "Connect as a speaker",
                    icon: "antenna.radiowaves.left.and.right",
                    color: .green
                ) {
                    appState.currentView = .joinRoom
                }
            }
            .padding(.horizontal, 40)

            // Status Bar
            if appState.sessionManager.state != .idle {
                SessionStatusBar(appState: appState)
                    .padding(.horizontal, 40)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

// MARK: - Action Card

struct ActionCard: View {
    let title: String
    let subtitle: String
    let icon: String
    let color: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 16) {
                Image(systemName: icon)
                    .font(.system(size: 40))
                    .foregroundStyle(color.gradient)

                VStack(spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 200, height: 160)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(isHovering ? 0.15 : 0.08), radius: isHovering ? 12 : 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(isHovering ? color.opacity(0.5) : Color.clear, lineWidth: 2)
            )
            .scaleEffect(isHovering ? 1.02 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.2)) {
                isHovering = hovering
            }
        }
    }
}

// MARK: - Session Status Bar

struct SessionStatusBar: View {
    @ObservedObject var appState: AppState

    var body: some View {
        HStack {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)

            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            if !appState.sessionManager.connectedDevices.isEmpty {
                Label("\(appState.sessionManager.connectedDevices.count) devices", systemImage: "laptopcomputer")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private var statusColor: Color {
        switch appState.sessionManager.state {
        case .hosting: return .green
        case .streaming: return .blue
        case .connected: return .orange
        case .error: return .red
        default: return .gray
        }
    }

    private var statusText: String {
        switch appState.sessionManager.state {
        case .idle: return "No active session"
        case .creatingRoom: return "Creating room..."
        case .hosting(let code): return "Hosting \u{2022} Code: \(code)"
        case .joiningRoom: return "Joining room..."
        case .connected: return "Connected"
        case .streaming: return "Streaming audio"
        case .error(let msg): return "Error: \(msg)"
        }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @ObservedObject var appState: AppState
    @State private var selectedCodec: CodecMode = .rawPCM
    @State private var selectedQuality: StreamQuality = .lossless
    @State private var bufferSize: Double = 15.0

    var body: some View {
        Form {
            Section("Audio") {
                Picker("Codec", selection: $selectedCodec) {
                    ForEach(CodecMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("Quality", selection: $selectedQuality) {
                    ForEach(StreamQuality.allCases, id: \.self) { quality in
                        Text(quality.displayName).tag(quality)
                    }
                }

                HStack {
                    Text("Jitter Buffer")
                    Slider(value: $bufferSize, in: 5...50, step: 1)
                    Text("\(Int(bufferSize)) ms")
                        .monospacedDigit()
                        .frame(width: 50)
                }
            }

            Section("Network") {
                LabeledContent("Local IP") {
                    Text(getLocalIP())
                        .textSelection(.enabled)
                }
            }

            Section("Updates") {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        if let update = appState.updateChecker.availableUpdate {
                            Label("Version \(update.version) available", systemImage: "arrow.down.circle.fill")
                                .foregroundStyle(.blue)
                        } else if appState.updateChecker.isChecking {
                            Label("Checking...", systemImage: "arrow.triangle.2.circlepath")
                                .foregroundStyle(.secondary)
                        } else if let date = appState.updateChecker.lastCheckDate {
                            Label("Up to date (checked \(date.formatted(.relative(presentation: .named))))",
                                  systemImage: "checkmark.circle")
                                .foregroundStyle(.green)
                        } else {
                            Label("Updates not checked yet", systemImage: "questionmark.circle")
                                .foregroundStyle(.secondary)
                        }

                        if let error = appState.updateChecker.errorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }

                    Spacer()

                    if let update = appState.updateChecker.availableUpdate {
                        Button("Install Update") {
                            Task {
                                let success = await appState.updateChecker.downloadAndInstall(update)
                                if success {
                                    // Relaunch
                                    let url = URL(fileURLWithPath: Bundle.main.bundlePath)
                                    NSWorkspace.shared.openApplication(
                                        at: url,
                                        configuration: NSWorkspace.OpenConfiguration()
                                    )
                                    NSApp.terminate(nil)
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Check for Updates") {
                            Task { await appState.updateChecker.checkForUpdates() }
                        }
                        .disabled(appState.updateChecker.isChecking)
                    }
                }

                Text("Updates are verified with Ed25519 signatures to ensure authenticity.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Section("About") {
                LabeledContent("Version") { Text("1.0.0") }
                LabeledContent("Protocol") { Text("v1 (Star Topology)") }
                LabeledContent("Platform") { Text("macOS 13+") }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }

    private func getLocalIP() -> String {
        var address = "Unknown"
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return address }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                                &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
                    address = String(cString: hostname)
                }
            }
        }
        return address
    }
}

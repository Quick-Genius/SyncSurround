import SwiftUI
import SyncSurroundCore

// MARK: - App Entry Point

@main
struct SyncSurroundApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1000, height: 700)

        // Menu bar extra for quick access
        MenuBarExtra("SyncSurround", systemImage: "hifispeaker.2.fill") {
            MenuBarView()
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Register for audio session notifications
        // Check audio permissions
        // Initialize logging
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Clean shutdown: stop streaming, disconnect clients
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false  // Keep running in menu bar
    }
}

// MARK: - Menu Bar View

struct MenuBarView: View {
    @StateObject private var menuState = MenuBarState()

    var body: some View {
        VStack(spacing: 12) {
            // Header
            HStack {
                Image(systemName: "hifispeaker.2.fill")
                    .foregroundStyle(.blue)
                Text("SyncSurround")
                    .fontWeight(.semibold)
                Spacer()
                Circle()
                    .fill(menuState.isActive ? .green : .gray)
                    .frame(width: 8, height: 8)
            }

            Divider()

            if menuState.isActive {
                // Active session info
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(menuState.isHosting ? "Hosting" : "Connected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(menuState.deviceCount) devices")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Quick volume control
                    HStack {
                        Image(systemName: "speaker.fill")
                            .font(.caption)
                        Slider(value: $menuState.volume, in: 0...1)
                        Image(systemName: "speaker.wave.3.fill")
                            .font(.caption)
                    }
                }

                Divider()

                Button(menuState.isHosting ? "Close Room" : "Leave Room") {
                    menuState.disconnect()
                }
            } else {
                Text("No active session")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Button("Open SyncSurround") {
                NSApp.activate(ignoringOtherApps: true)
                if let window = NSApp.windows.first {
                    window.makeKeyAndOrderFront(nil)
                }
            }

            Button("Quit") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding()
        .frame(width: 260)
    }
}

// MARK: - Menu Bar State

@MainActor
final class MenuBarState: ObservableObject {
    @Published var isActive = false
    @Published var isHosting = false
    @Published var deviceCount = 0
    @Published var volume: Float = 1.0

    func disconnect() {
        isActive = false
        isHosting = false
        deviceCount = 0
    }
}

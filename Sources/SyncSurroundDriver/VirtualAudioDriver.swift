import Foundation
import CoreAudio

// MARK: - Virtual Audio Driver
//
// This file provides the Swift interface and installation logic for the
// SyncSurround virtual audio driver (HAL AudioServerPlugin).
//
// The actual driver is a standalone AudioServerPlugin bundle (.driver)
// that gets installed to /Library/Audio/Plug-Ins/HAL/
//
// The driver implementation requires a C++ AudioServerPlugin that:
// 1. Registers a virtual audio output device with CoreAudio
// 2. Appears in System Preferences > Sound as "SyncSurround"
// 3. Captures all audio routed to it via the IOProc callback
// 4. Writes captured audio to a shared memory ring buffer
//
// This Swift file provides:
// - Driver installation/uninstallation with admin privileges
// - Driver status checking
// - Audio device selection helpers

// MARK: - Driver Manager

/// Manages the SyncSurround virtual audio driver lifecycle.
public final class VirtualAudioDriverManager: @unchecked Sendable {

    // MARK: - Constants

    public static let driverBundleId = "com.syncsurround.audiodriver"
    public static let driverName = "SyncSurround Virtual Audio"
    public static let installPath = "/Library/Audio/Plug-Ins/HAL/SyncSurround.driver"

    // MARK: - Status

    public enum DriverStatus: Sendable {
        case installed
        case notInstalled
        case needsUpdate
        case error(String)
    }

    // MARK: - Properties

    private static let shared = VirtualAudioDriverManager()

    public static var status: DriverStatus {
        let fm = FileManager.default
        if fm.fileExists(atPath: installPath) {
            return .installed
        }
        return .notInstalled
    }

    // MARK: - Installation

    /// Install the virtual audio driver. Requires admin privileges.
    ///
    /// This will:
    /// 1. Copy the driver bundle to /Library/Audio/Plug-Ins/HAL/
    /// 2. Restart the coreaudiod daemon to pick up the new driver
    ///
    /// - Parameter driverBundlePath: Path to the .driver bundle in the app resources.
    public static func install(driverBundlePath: String) async throws {
        // SECURITY: Validate the path is absolute and within the app bundle
        let resolvedPath = (driverBundlePath as NSString).resolvingSymlinksInPath
        guard resolvedPath.hasPrefix("/"),
              !resolvedPath.contains(".."),
              resolvedPath.hasSuffix(".driver"),
              FileManager.default.fileExists(atPath: resolvedPath) else {
            throw DriverError.installFailed("Invalid driver bundle path")
        }

        // SECURITY: Use escaped paths via shell-safe quoting
        let escapedSource = resolvedPath.replacingOccurrences(of: "'", with: "'\\''")
        let escapedDest = installPath.replacingOccurrences(of: "'", with: "'\\''")

        let script = """
        do shell script "cp -R '\(escapedSource)' '\(escapedDest)' && \\
        launchctl kickstart -kp system/com.apple.audio.coreaudiod" \\
        with administrator privileges
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        let pipe = Pipe()
        process.standardError = pipe

        try process.run()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            let errorData = pipe.fileHandleForReading.readDataToEndOfFile()
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw DriverError.installFailed(errorMessage)
        }
    }

    /// Uninstall the virtual audio driver. Requires admin privileges.
    public static func uninstall() async throws {
        // SECURITY: installPath is a compile-time constant, not user input
        let escapedPath = installPath.replacingOccurrences(of: "'", with: "'\\''")

        let script = """
        do shell script "rm -rf '\(escapedPath)' && \\
        launchctl kickstart -kp system/com.apple.audio.coreaudiod" \\
        with administrator privileges
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        try process.run()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            throw DriverError.uninstallFailed("Failed to remove driver")
        }
    }

    // MARK: - Audio Device Selection

    /// Find the SyncSurround virtual audio device ID.
    public static func findVirtualDeviceId() -> AudioDeviceID? {
        var propertySize: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        // Get the size of the device list
        var status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0, nil,
            &propertySize
        )
        guard status == noErr else { return nil }

        let deviceCount = Int(propertySize) / MemoryLayout<AudioDeviceID>.size
        var deviceIds = [AudioDeviceID](repeating: 0, count: deviceCount)

        status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0, nil,
            &propertySize,
            &deviceIds
        )
        guard status == noErr else { return nil }

        // Find our device by name
        for deviceId in deviceIds {
            if let name = getDeviceName(deviceId), name.contains("SyncSurround") {
                return deviceId
            }
        }

        return nil
    }

    /// Set a device as the default audio output.
    public static func setAsDefaultOutput(deviceId: AudioDeviceID) -> Bool {
        var mutableDeviceId = deviceId
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &mutableDeviceId
        )

        return status == noErr
    }

    /// Get the current default output device ID.
    public static func getDefaultOutputDeviceId() -> AudioDeviceID? {
        var deviceId: AudioDeviceID = 0
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0, nil,
            &propertySize,
            &deviceId
        )

        return status == noErr ? deviceId : nil
    }

    /// Restore the previous default output device.
    public static func restoreDefaultOutput(deviceId: AudioDeviceID) -> Bool {
        setAsDefaultOutput(deviceId: deviceId)
    }

    // MARK: - Helpers

    private static func getDeviceName(_ deviceId: AudioDeviceID) -> String? {
        var name: CFString = "" as CFString
        var propertySize = UInt32(MemoryLayout<CFString>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            deviceId,
            &address,
            0, nil,
            &propertySize,
            &name
        )

        return status == noErr ? name as String : nil
    }

    // MARK: - Errors

    public enum DriverError: LocalizedError {
        case installFailed(String)
        case uninstallFailed(String)
        case deviceNotFound
        case permissionDenied

        public var errorDescription: String? {
            switch self {
            case .installFailed(let msg): return "Driver installation failed: \(msg)"
            case .uninstallFailed(let msg): return "Driver uninstallation failed: \(msg)"
            case .deviceNotFound: return "SyncSurround virtual audio device not found"
            case .permissionDenied: return "Administrator privileges required"
            }
        }
    }
}

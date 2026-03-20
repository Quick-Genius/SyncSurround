import Foundation
import CryptoKit

// MARK: - Session Security

/// Provides HMAC-based authentication for control messages and audio packets.
/// Uses a shared session key derived from the room code + a random session nonce.
public final class SessionSecurity: @unchecked Sendable {

    // MARK: - Constants

    /// Maximum allowed payload size (64 KB).
    public static let maxPayloadSize: Int = 65_536

    /// Maximum allowed room name length.
    public static let maxRoomNameLength: Int = 64

    /// Maximum allowed device name length.
    public static let maxDeviceNameLength: Int = 32

    /// Room code length (alphanumeric for stronger entropy).
    public static let roomCodeLength: Int = 8

    /// HMAC tag size in bytes (SHA256 truncated to 16 bytes for packet efficiency).
    public static let hmacTagSize: Int = 16

    /// Allowed characters for room codes (alphanumeric, no ambiguous chars).
    private static let codeCharacters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    // MARK: - Properties

    /// The symmetric key used for HMAC authentication.
    private var sessionKey: SymmetricKey?

    /// Session nonce exchanged during handshake.
    private var sessionNonce: Data?

    /// Tracks highest sequence number seen per source to prevent replays.
    private var highestSeqNum: [UUID: UInt32] = [:]
    private let lock = NSLock()

    // MARK: - Init

    public init() {}

    // MARK: - Key Derivation

    /// Derive a session key from the room code and a random nonce.
    /// Called on both host and client after the join handshake.
    public func deriveSessionKey(roomCode: String, nonce: Data) {
        // Use HKDF to derive a strong key from the room code + nonce
        let inputKeyMaterial = SymmetricKey(data: Data((roomCode + "SyncSurround").utf8))
        let derivedKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKeyMaterial,
            salt: nonce,
            info: Data("SyncSurround-v1-session".utf8),
            outputByteCount: 32
        )
        lock.lock()
        self.sessionKey = derivedKey
        self.sessionNonce = nonce
        lock.unlock()
    }

    /// Generate a random session nonce (called by host).
    public static func generateNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    // MARK: - Room Code Generation (Cryptographically Secure)

    /// Generate a cryptographically secure room code with high entropy.
    public static func generateSecureRoomCode() -> String {
        var bytes = [UInt8](repeating: 0, count: roomCodeLength)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { codeCharacters[Int($0) % codeCharacters.count] })
    }

    // MARK: - HMAC Authentication

    /// Compute HMAC tag for a data payload.
    /// Returns a truncated 16-byte HMAC-SHA256 tag.
    public func computeHMAC(for data: Data) -> Data? {
        lock.lock()
        guard let key = sessionKey else {
            lock.unlock()
            return nil
        }
        lock.unlock()

        let mac = HMAC<SHA256>.authenticationCode(for: data, using: key)
        return Data(mac.prefix(Self.hmacTagSize))
    }

    /// Verify HMAC tag for a data payload.
    public func verifyHMAC(_ tag: Data, for data: Data) -> Bool {
        guard let expected = computeHMAC(for: data) else { return false }
        // Constant-time comparison to prevent timing attacks
        guard tag.count == expected.count else { return false }
        var result: UInt8 = 0
        for (a, b) in zip(tag, expected) {
            result |= a ^ b
        }
        return result == 0
    }

    // MARK: - Replay Protection

    /// Check if a sequence number is fresh (not a replay).
    /// Returns true if the packet should be accepted.
    public func checkAndUpdateSequence(sourceId: UUID, seqNum: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let highest = highestSeqNum[sourceId] ?? 0

        // Allow small window for reordering (32 packets)
        if seqNum <= highest && highest - seqNum > 32 {
            return false  // Replay or too old
        }

        if seqNum > highest {
            highestSeqNum[sourceId] = seqNum
        }
        return true
    }

    /// Reset replay tracking for a source.
    public func resetSequence(for sourceId: UUID) {
        lock.lock()
        highestSeqNum.removeValue(forKey: sourceId)
        lock.unlock()
    }

    /// Reset all security state.
    public func reset() {
        lock.lock()
        sessionKey = nil
        sessionNonce = nil
        highestSeqNum.removeAll()
        lock.unlock()
    }

    // MARK: - Input Validation

    /// Sanitize a room name: trim, limit length, remove control characters.
    public static func sanitizeRoomName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        let result = String(String.UnicodeScalarView(cleaned))
        return String(result.prefix(maxRoomNameLength))
    }

    /// Sanitize a device name.
    public static func sanitizeDeviceName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        let result = String(String.UnicodeScalarView(cleaned))
        return String(result.prefix(maxDeviceNameLength))
    }

    /// Validate audio configuration parameters are within safe bounds.
    public static func validateAudioConfig(_ config: AudioConfig) -> Bool {
        guard config.sampleRate >= 8000, config.sampleRate <= 192_000 else { return false }
        guard config.channels >= 1, config.channels <= 16 else { return false }
        guard [16, 24, 32].contains(config.bitsPerSample) else { return false }
        guard config.bufferFrames >= 64, config.bufferFrames <= 4096 else { return false }
        return true
    }

    /// Validate session configuration.
    public static func validateSessionConfig(_ config: SessionConfig) -> Bool {
        guard validateAudioConfig(config.audioConfig) else { return false }
        guard config.jitterBufferMs >= 1, config.jitterBufferMs <= 100 else { return false }
        guard config.fecDataPackets >= 1, config.fecDataPackets <= 16 else { return false }
        guard config.fecParityPackets >= 0, config.fecParityPackets <= 4 else { return false }
        return true
    }
}

// MARK: - Secure Update Checker

/// Checks for application updates from a GitHub Releases endpoint.
/// Verifies update integrity using Ed25519 signatures.
public final class SecureUpdateChecker: ObservableObject {

    // MARK: - Update Info

    public struct UpdateInfo: Sendable {
        public let version: String
        public let downloadURL: URL
        public let releaseNotes: String
        public let signature: String  // Ed25519 signature of the binary (base64)
        public let checksum: String   // SHA256 hash of the download
    }

    // MARK: - Properties

    /// The GitHub repo to check (e.g. "username/SyncSurround")
    private let githubRepo: String

    /// Ed25519 public key for verifying update signatures (base64 encoded).
    /// This key is compiled into the app and NEVER changes.
    /// The corresponding private key is kept offline by the developer.
    private let publicKeyBase64: String

    @Published public var availableUpdate: UpdateInfo?
    @Published public var isChecking: Bool = false
    @Published public var lastCheckDate: Date?
    @Published public var errorMessage: String?

    // MARK: - Init

    /// Initialize with the GitHub repo and a hardcoded Ed25519 public key.
    public init(githubRepo: String = "Quick-Genius/SyncSurround",
                publicKey: String = "") {
        self.githubRepo = githubRepo
        self.publicKeyBase64 = publicKey
    }

    // MARK: - Check for Updates

    /// Check GitHub Releases API for new versions.
    public func checkForUpdates() async {
        await MainActor.run { isChecking = true; errorMessage = nil }

        defer {
            Task { @MainActor in isChecking = false }
        }

        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let urlString = "https://api.github.com/repos/\(githubRepo)/releases/latest"

        guard let url = URL(string: urlString) else {
            await MainActor.run { errorMessage = "Invalid update URL" }
            return
        }

        do {
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 15

            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else {
                await MainActor.run { errorMessage = "Could not reach update server" }
                return
            }

            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String,
                  let body = json["body"] as? String else {
                await MainActor.run { errorMessage = "Invalid update response" }
                return
            }

            let remoteVersion = tagName.replacingOccurrences(of: "v", with: "")

            if isNewerVersion(remoteVersion, than: currentVersion) {
                // Find the .app.zip asset
                if let assets = json["assets"] as? [[String: Any]],
                   let appAsset = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".app.zip") == true }),
                   let downloadUrl = appAsset["browser_download_url"] as? String,
                   let assetUrl = URL(string: downloadUrl) {

                    // Extract signature and checksum from release body
                    let sig = extractField("SIGNATURE", from: body) ?? ""
                    let checksum = extractField("SHA256", from: body) ?? ""

                    let update = UpdateInfo(
                        version: remoteVersion,
                        downloadURL: assetUrl,
                        releaseNotes: body,
                        signature: sig,
                        checksum: checksum
                    )

                    await MainActor.run {
                        self.availableUpdate = update
                        self.lastCheckDate = Date()
                    }
                }
            } else {
                await MainActor.run {
                    self.availableUpdate = nil
                    self.lastCheckDate = Date()
                }
            }
        } catch {
            await MainActor.run { errorMessage = "Update check failed: \(error.localizedDescription)" }
        }
    }

    // MARK: - Verify & Install

    /// Download, verify signature, and install an update.
    public func downloadAndInstall(_ update: UpdateInfo) async -> Bool {
        do {
            // Download to temp location
            let (tempURL, _) = try await URLSession.shared.download(from: update.downloadURL)

            // Verify SHA256 checksum
            let fileData = try Data(contentsOf: tempURL)
            let hash = SHA256.hash(data: fileData)
            let computedChecksum = hash.map { String(format: "%02x", $0) }.joined()

            guard computedChecksum == update.checksum else {
                await MainActor.run { errorMessage = "Checksum mismatch — update may be tampered with" }
                return false
            }

            // Verify Ed25519 signature
            guard verifySignature(update.signature, for: fileData) else {
                await MainActor.run { errorMessage = "Signature verification failed — update is not authentic" }
                return false
            }

            // Signature valid — proceed with installation
            // Unzip and replace the current app bundle
            let appPath = Bundle.main.bundlePath
            let backupPath = appPath + ".backup"
            let fm = FileManager.default

            // Backup current app
            try? fm.removeItem(atPath: backupPath)
            try fm.copyItem(atPath: appPath, toPath: backupPath)

            // Unzip update to temp dir
            let unzipDir = tempURL.deletingLastPathComponent().appendingPathComponent("SyncSurround_update")
            try? fm.removeItem(at: unzipDir)
            try fm.createDirectory(at: unzipDir, withIntermediateDirectories: true)

            let unzipProcess = Process()
            unzipProcess.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzipProcess.arguments = ["-o", tempURL.path, "-d", unzipDir.path]
            try unzipProcess.run()
            unzipProcess.waitUntilExit()

            guard unzipProcess.terminationStatus == 0 else {
                await MainActor.run { errorMessage = "Failed to unzip update" }
                // Restore backup
                try? fm.removeItem(atPath: appPath)
                try? fm.moveItem(atPath: backupPath, toPath: appPath)
                return false
            }

            // Find the .app in the unzipped content
            let contents = try fm.contentsOfDirectory(at: unzipDir, includingPropertiesForKeys: nil)
            guard let newApp = contents.first(where: { $0.pathExtension == "app" }) else {
                await MainActor.run { errorMessage = "No .app found in update archive" }
                return false
            }

            // Replace
            try fm.removeItem(atPath: appPath)
            try fm.moveItem(at: newApp, toPath: URL(fileURLWithPath: appPath))

            // Clean up
            try? fm.removeItem(atPath: backupPath)
            try? fm.removeItem(at: unzipDir)
            try? fm.removeItem(at: tempURL)

            return true
        } catch {
            await MainActor.run { errorMessage = "Update failed: \(error.localizedDescription)" }
            return false
        }
    }

    // MARK: - Helpers

    private func verifySignature(_ signatureBase64: String, for data: Data) -> Bool {
        guard !publicKeyBase64.isEmpty,
              let keyData = Data(base64Encoded: publicKeyBase64),
              let sigData = Data(base64Encoded: signatureBase64) else {
            return false
        }

        do {
            let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: keyData)
            return publicKey.isValidSignature(sigData, for: data)
        } catch {
            return false
        }
    }

    private func isNewerVersion(_ remote: String, than current: String) -> Bool {
        let r = remote.split(separator: ".").compactMap { Int($0) }
        let c = current.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(r.count, c.count) {
            let rv = i < r.count ? r[i] : 0
            let cv = i < c.count ? c[i] : 0
            if rv > cv { return true }
            if rv < cv { return false }
        }
        return false
    }

    private func extractField(_ name: String, from body: String) -> String? {
        // Looks for patterns like "SIGNATURE: abc123..." or "SHA256: abc123..."
        let pattern = "\(name):\\s*`?([a-zA-Z0-9+/=]+)`?"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              let range = Range(match.range(at: 1), in: body) else {
            return nil
        }
        return String(body[range])
    }
}

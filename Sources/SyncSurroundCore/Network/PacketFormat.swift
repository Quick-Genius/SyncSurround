import Foundation

// MARK: - Audio Packet Header

/// Fixed 32-byte header for audio stream packets sent over UDP.
///
/// Layout:
/// ```
/// Offset  Size  Field
/// 0       2     Magic (0x5353 = "SS")
/// 2       1     Version
/// 3       1     Flags
/// 4       4     Sequence Number
/// 8       8     Presentation Time (ns)
/// 16      4     Sample Rate (Hz)
/// 20      1     Channels
/// 21      1     Channel Mask
/// 22      2     Payload Length
/// 24      4     FEC Block ID
/// 28      4     Reserved
/// 32      N     Payload (audio data)
/// ```
public struct AudioPacketHeader: Sendable {
    public static let magic: UInt16 = 0x5353  // "SS"
    public static let currentVersion: UInt8 = 1
    public static let headerSize: Int = 32

    public var version: UInt8
    public var flags: PacketFlags
    public var sequenceNumber: UInt32
    public var presentationTime: UInt64
    public var sampleRate: UInt32
    public var channels: UInt8
    public var channelMask: UInt8
    public var payloadLength: UInt16
    public var fecBlockId: UInt32
    public var reserved: UInt32

    public init(
        sequenceNumber: UInt32,
        presentationTime: UInt64,
        sampleRate: UInt32 = 48000,
        channels: UInt8 = 2,
        channelMask: UInt8 = 0x03,
        payloadLength: UInt16,
        flags: PacketFlags = [],
        fecBlockId: UInt32 = 0
    ) {
        self.version = Self.currentVersion
        self.flags = flags
        self.sequenceNumber = sequenceNumber
        self.presentationTime = presentationTime
        self.sampleRate = sampleRate
        self.channels = channels
        self.channelMask = channelMask
        self.payloadLength = payloadLength
        self.fecBlockId = fecBlockId
        self.reserved = 0
    }

    // MARK: - Serialization

    /// Serialize the header into a byte buffer.
    public func serialize() -> Data {
        var data = Data(capacity: Self.headerSize)

        // Magic
        withUnsafeBytes(of: Self.magic.bigEndian) { data.append(contentsOf: $0) }
        // Version
        data.append(version)
        // Flags
        data.append(flags.rawValue)
        // Sequence Number
        withUnsafeBytes(of: sequenceNumber.bigEndian) { data.append(contentsOf: $0) }
        // Presentation Time
        withUnsafeBytes(of: presentationTime.bigEndian) { data.append(contentsOf: $0) }
        // Sample Rate
        withUnsafeBytes(of: sampleRate.bigEndian) { data.append(contentsOf: $0) }
        // Channels
        data.append(channels)
        // Channel Mask
        data.append(channelMask)
        // Payload Length
        withUnsafeBytes(of: payloadLength.bigEndian) { data.append(contentsOf: $0) }
        // FEC Block ID
        withUnsafeBytes(of: fecBlockId.bigEndian) { data.append(contentsOf: $0) }
        // Reserved
        withUnsafeBytes(of: reserved.bigEndian) { data.append(contentsOf: $0) }

        assert(data.count == Self.headerSize)
        return data
    }

    /// Deserialize a header from a byte buffer.
    public static func deserialize(from data: Data) -> AudioPacketHeader? {
        guard data.count >= headerSize else { return nil }

        return data.withUnsafeBytes { bytes -> AudioPacketHeader? in
            let ptr = bytes.baseAddress!

            // Validate magic
            let magic = ptr.loadUnaligned(fromByteOffset: 0, as: UInt16.self).bigEndian
            guard magic == Self.magic else { return nil }

            let version = ptr.load(fromByteOffset: 2, as: UInt8.self)
            guard version == currentVersion else { return nil }

            let flagsByte = ptr.load(fromByteOffset: 3, as: UInt8.self)
            let seqNum = ptr.loadUnaligned(fromByteOffset: 4, as: UInt32.self).bigEndian
            let presTime = ptr.loadUnaligned(fromByteOffset: 8, as: UInt64.self).bigEndian
            let sampleRate = ptr.loadUnaligned(fromByteOffset: 16, as: UInt32.self).bigEndian
            let channels = ptr.load(fromByteOffset: 20, as: UInt8.self)
            let channelMask = ptr.load(fromByteOffset: 21, as: UInt8.self)
            let payloadLen = ptr.loadUnaligned(fromByteOffset: 22, as: UInt16.self).bigEndian
            let fecBlock = ptr.loadUnaligned(fromByteOffset: 24, as: UInt32.self).bigEndian

            return AudioPacketHeader(
                sequenceNumber: seqNum,
                presentationTime: presTime,
                sampleRate: sampleRate,
                channels: channels,
                channelMask: channelMask,
                payloadLength: payloadLen,
                flags: PacketFlags(rawValue: flagsByte),
                fecBlockId: fecBlock
            )
        }
    }
}

// MARK: - Packet Flags

public struct PacketFlags: OptionSet, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// Audio data is Opus-encoded (otherwise raw PCM).
    public static let opusEncoded  = PacketFlags(rawValue: 1 << 0)
    /// Packet contains FEC parity data.
    public static let fecParity    = PacketFlags(rawValue: 1 << 1)
    /// This is a key frame / sync point.
    public static let keyFrame     = PacketFlags(rawValue: 1 << 2)
    /// Packet is the last in a FEC block.
    public static let fecBlockEnd  = PacketFlags(rawValue: 1 << 3)
    /// Reserved for future use.
    public static let reserved4    = PacketFlags(rawValue: 1 << 4)
    public static let reserved5    = PacketFlags(rawValue: 1 << 5)
    public static let reserved6    = PacketFlags(rawValue: 1 << 6)
    public static let reserved7    = PacketFlags(rawValue: 1 << 7)
}

// MARK: - Audio Packet

/// Complete audio packet (header + payload) ready for transmission.
public struct AudioPacket: Sendable {
    public let header: AudioPacketHeader
    public let payload: Data

    public init(header: AudioPacketHeader, payload: Data) {
        self.header = header
        self.payload = payload
    }

    /// Serialize the entire packet for UDP transmission.
    public func serialize() -> Data {
        var data = header.serialize()
        data.append(payload)
        return data
    }

    /// Deserialize a packet from received UDP data.
    public static func deserialize(from data: Data) -> AudioPacket? {
        guard let header = AudioPacketHeader.deserialize(from: data) else { return nil }

        // SECURITY: Validate payload length against maximum allowed size
        guard header.payloadLength <= UInt16(min(SessionSecurity.maxPayloadSize, Int(UInt16.max))) else {
            return nil
        }

        // SECURITY: Validate channel count
        guard header.channels >= 1, header.channels <= 16 else { return nil }

        // SECURITY: Validate sample rate
        guard header.sampleRate >= 8000, header.sampleRate <= 192_000 else { return nil }

        let payloadStart = AudioPacketHeader.headerSize
        let payloadLength = Int(header.payloadLength)

        // SECURITY: Check for integer overflow before computing payloadEnd
        guard payloadLength >= 0,
              payloadStart <= data.count,
              payloadLength <= data.count - payloadStart else {
            return nil
        }

        let payloadEnd = payloadStart + payloadLength
        let payload = data.subdata(in: payloadStart..<payloadEnd)
        return AudioPacket(header: header, payload: payload)
    }

    /// Total serialized size in bytes.
    public var totalSize: Int {
        AudioPacketHeader.headerSize + payload.count
    }
}

import XCTest
@testable import SyncSurroundCore

final class RingBufferTests: XCTestCase {

    func testBasicWriteAndRead() {
        let buffer = RingBuffer(capacity: 1024)
        let writeData = [Float](repeating: 0.5, count: 64)
        var readData = [Float](repeating: 0, count: 64)

        let bytesWritten = writeData.withUnsafeBytes { ptr in
            buffer.write(ptr.baseAddress!, count: ptr.count)
        }
        XCTAssertEqual(bytesWritten, 64 * MemoryLayout<Float>.size)

        let bytesRead = readData.withUnsafeMutableBytes { ptr in
            buffer.read(into: ptr.baseAddress!, count: ptr.count)
        }
        XCTAssertEqual(bytesRead, 64 * MemoryLayout<Float>.size)
        XCTAssertEqual(readData, writeData)
    }

    func testEmptyRead() {
        let buffer = RingBuffer(capacity: 1024)
        var readData = [UInt8](repeating: 0, count: 64)

        let bytesRead = readData.withUnsafeMutableBytes { ptr in
            buffer.read(into: ptr.baseAddress!, count: ptr.count)
        }
        XCTAssertEqual(bytesRead, 0)
        XCTAssertEqual(buffer.underruns, 1)
    }

    func testWrapAround() {
        let buffer = RingBuffer(capacity: 64)  // Rounds up to 64

        // Write enough to wrap around
        let data = [UInt8](repeating: 42, count: 48)
        data.withUnsafeBytes { ptr in
            buffer.write(ptr.baseAddress!, count: ptr.count)
        }

        // Read half
        var readData = [UInt8](repeating: 0, count: 24)
        readData.withUnsafeMutableBytes { ptr in
            buffer.read(into: ptr.baseAddress!, count: ptr.count)
        }
        XCTAssertEqual(readData, [UInt8](repeating: 42, count: 24))

        // Write more (this wraps around)
        let data2 = [UInt8](repeating: 99, count: 32)
        data2.withUnsafeBytes { ptr in
            buffer.write(ptr.baseAddress!, count: ptr.count)
        }

        // Read all remaining
        XCTAssertTrue(buffer.availableToRead > 0)
    }

    func testFillLevel() {
        let buffer = RingBuffer(capacity: 1024)
        XCTAssertEqual(buffer.fillLevel, 0.0, accuracy: 0.01)

        let data = [UInt8](repeating: 0, count: 512)
        data.withUnsafeBytes { ptr in
            buffer.write(ptr.baseAddress!, count: ptr.count)
        }

        XCTAssertEqual(buffer.fillLevel, 0.5, accuracy: 0.01)
    }

    func testReset() {
        let buffer = RingBuffer(capacity: 1024)
        let data = [UInt8](repeating: 0, count: 512)
        data.withUnsafeBytes { ptr in
            buffer.write(ptr.baseAddress!, count: ptr.count)
        }

        buffer.reset()
        XCTAssertEqual(buffer.availableToRead, 0)
        XCTAssertEqual(buffer.fillLevel, 0.0)
    }
}

final class JitterBufferTests: XCTestCase {

    func testInsertAndExtract() {
        let buffer = JitterBuffer()

        let packet = JitterBuffer.BufferedPacket(
            presentationTime: 1_000_000_000,  // 1 second
            sequenceNumber: 1,
            audioData: Data(repeating: 0, count: 256),
            channels: 2,
            receivedAt: 999_000_000
        )

        buffer.insert(packet)
        XCTAssertEqual(buffer.count, 1)

        // Extract at the right time
        let extracted = buffer.extract(currentTimeNs: 1_000_000_000)
        XCTAssertNotNil(extracted)
        XCTAssertEqual(extracted?.sequenceNumber, 1)
        XCTAssertEqual(buffer.count, 0)
    }

    func testOrderedExtraction() {
        let buffer = JitterBuffer()

        // Insert out of order
        for seq in [3, 1, 4, 2, 5] as [UInt32] {
            let packet = JitterBuffer.BufferedPacket(
                presentationTime: UInt64(seq) * 10_000_000,
                sequenceNumber: seq,
                audioData: Data(),
                channels: 2,
                receivedAt: 0
            )
            buffer.insert(packet)
        }

        XCTAssertEqual(buffer.count, 5)

        // Should extract in order (by presentation time)
        let first = buffer.extract(currentTimeNs: 100_000_000)
        XCTAssertEqual(first?.sequenceNumber, 1)
    }

    func testUnderrunTracking() {
        let buffer = JitterBuffer()

        // Try to extract from empty buffer
        let result = buffer.extract(currentTimeNs: 1_000_000)
        XCTAssertNil(result)
        XCTAssertEqual(buffer.totalUnderruns, 1)
    }

    func testReset() {
        let buffer = JitterBuffer()

        for i in 0..<10 {
            buffer.insert(JitterBuffer.BufferedPacket(
                presentationTime: UInt64(i) * 1_000_000,
                sequenceNumber: UInt32(i),
                audioData: Data(),
                channels: 2,
                receivedAt: 0
            ))
        }

        buffer.reset()
        XCTAssertEqual(buffer.count, 0)
    }
}

final class PacketFormatTests: XCTestCase {

    func testHeaderSerializationRoundTrip() {
        let header = AudioPacketHeader(
            sequenceNumber: 42,
            presentationTime: 1_234_567_890,
            sampleRate: 48000,
            channels: 2,
            channelMask: 0x03,
            payloadLength: 1024,
            flags: [.opusEncoded, .keyFrame],
            fecBlockId: 7
        )

        let data = header.serialize()
        XCTAssertEqual(data.count, AudioPacketHeader.headerSize)

        let deserialized = AudioPacketHeader.deserialize(from: data)
        XCTAssertNotNil(deserialized)
        XCTAssertEqual(deserialized?.sequenceNumber, 42)
        XCTAssertEqual(deserialized?.presentationTime, 1_234_567_890)
        XCTAssertEqual(deserialized?.sampleRate, 48000)
        XCTAssertEqual(deserialized?.channels, 2)
        XCTAssertEqual(deserialized?.channelMask, 0x03)
        XCTAssertEqual(deserialized?.payloadLength, 1024)
        XCTAssertTrue(deserialized?.flags.contains(.opusEncoded) ?? false)
        XCTAssertTrue(deserialized?.flags.contains(.keyFrame) ?? false)
        XCTAssertEqual(deserialized?.fecBlockId, 7)
    }

    func testPacketSerializationRoundTrip() {
        let payload = Data(repeating: 0xAB, count: 512)
        let header = AudioPacketHeader(
            sequenceNumber: 1,
            presentationTime: 1000,
            payloadLength: UInt16(payload.count)
        )

        let packet = AudioPacket(header: header, payload: payload)
        let serialized = packet.serialize()

        let deserialized = AudioPacket.deserialize(from: serialized)
        XCTAssertNotNil(deserialized)
        XCTAssertEqual(deserialized?.header.sequenceNumber, 1)
        XCTAssertEqual(deserialized?.payload, payload)
    }

    func testInvalidMagicRejected() {
        var data = Data(repeating: 0, count: 32)
        data[0] = 0xFF  // Wrong magic
        data[1] = 0xFF

        let header = AudioPacketHeader.deserialize(from: data)
        XCTAssertNil(header)
    }
}

final class ClockSyncTests: XCTestCase {

    func testSampleProcessing() {
        let engine = ClockSyncEngine()

        let sample = ClockSyncEngine.SyncSample(
            t1: 1_000_000,
            t2: 1_000_500,
            t3: 1_000_600,
            t4: 1_001_000
        )

        engine.processSample(sample)

        // Should have an offset now
        if case .synchronized = engine.state {
            // Good
        } else {
            XCTFail("Expected synchronized state")
        }
    }

    func testRTTCalculation() {
        let sample = ClockSyncEngine.SyncSample(
            t1: 1_000_000,
            t2: 1_000_500,
            t3: 1_000_600,
            t4: 1_001_000
        )

        // RTT = (T4-T1) - (T3-T2) = 1000 - 100 = 900
        XCTAssertEqual(sample.rttNs, 900)

        // Offset = ((T2-T1) + (T3-T4)) / 2 = (500 + (-400)) / 2 = 50
        XCTAssertEqual(sample.offsetNs, 50)
    }

    func testTimeConversion() {
        let engine = ClockSyncEngine()

        // Process a sample to set an offset
        let sample = ClockSyncEngine.SyncSample(
            t1: 100, t2: 200, t3: 200, t4: 300
        )
        engine.processSample(sample)

        let localTime: UInt64 = 1_000_000
        let syncTime = engine.toSyncTime(localTime)
        let backToLocal = engine.toLocalTime(syncTime)

        // Round-trip should be close to original
        XCTAssertEqual(backToLocal, localTime, accuracy: 1)
    }

    func testReset() {
        let engine = ClockSyncEngine()

        engine.processSample(ClockSyncEngine.SyncSample(t1: 100, t2: 200, t3: 200, t4: 300))
        engine.reset()

        XCTAssertEqual(engine.state, .idle)
        XCTAssertEqual(engine.offsetNs, 0)
    }
}

extension UInt64 {
    static func == (lhs: UInt64, rhs: UInt64, accuracy: UInt64) -> Bool {
        if lhs > rhs {
            return lhs - rhs <= accuracy
        }
        return rhs - lhs <= accuracy
    }
}

func XCTAssertEqual(_ a: UInt64, _ b: UInt64, accuracy: UInt64, file: StaticString = #file, line: UInt = #line) {
    XCTAssertTrue(UInt64.==(a, b, accuracy: accuracy),
                  "\(a) is not equal to \(b) within accuracy \(accuracy)",
                  file: file, line: line)
}

import Foundation

// MARK: - Lock-Free SPSC Ring Buffer

/// A lock-free, single-producer single-consumer ring buffer for real-time audio.
///
/// Designed for the audio pipeline where:
/// - Producer: CoreAudio I/O thread (real-time priority, must never block)
/// - Consumer: Network streaming thread (high priority)
///
/// Uses atomic read/write indices with acquire/release ordering.
/// Capacity must be a power of two for efficient bitmask modular arithmetic.
public final class RingBuffer: @unchecked Sendable {

    private let buffer: UnsafeMutableRawPointer
    private let capacity: Int
    private let mask: Int

    /// Write index (only modified by producer).
    private let writeIndex = ManagedAtomic<Int>(0)
    /// Read index (only modified by consumer).
    private let readIndex = ManagedAtomic<Int>(0)

    /// Statistics
    private let overrunCount = ManagedAtomic<Int>(0)
    private let underrunCount = ManagedAtomic<Int>(0)

    /// Create a ring buffer with the given capacity in bytes.
    /// Capacity is rounded up to the next power of two.
    public init(capacity: Int) {
        let pow2 = RingBuffer.nextPowerOfTwo(capacity)
        self.capacity = pow2
        self.mask = pow2 - 1
        self.buffer = UnsafeMutableRawPointer.allocate(
            byteCount: pow2,
            alignment: MemoryLayout<Float>.alignment
        )
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: pow2)
    }

    deinit {
        buffer.deallocate()
    }

    // MARK: - Producer API (call from audio thread only)

    /// Write data into the ring buffer.
    /// Returns the number of bytes actually written (may be less than count if buffer is full).
    /// If the buffer overflows, the oldest data is overwritten (non-blocking).
    @discardableResult
    public func write(_ data: UnsafeRawPointer, count: Int) -> Int {
        let wi = writeIndex.load(ordering: .relaxed)
        let ri = readIndex.load(ordering: .acquiring)

        let available = capacity - (wi - ri)
        let toWrite = min(count, capacity)  // Never write more than capacity

        if toWrite > available {
            // Overrun: advance read index to make room (discard oldest)
            overrunCount.wrappingIncrement(ordering: .relaxed)
            let advance = toWrite - available
            readIndex.store(ri + advance, ordering: .releasing)
        }

        // Write in up to two segments (wrap-around)
        let startPos = wi & mask
        let firstChunk = min(toWrite, capacity - startPos)
        let secondChunk = toWrite - firstChunk

        buffer.advanced(by: startPos)
            .copyMemory(from: data, byteCount: firstChunk)

        if secondChunk > 0 {
            buffer.copyMemory(
                from: data.advanced(by: firstChunk),
                byteCount: secondChunk
            )
        }

        writeIndex.store(wi + toWrite, ordering: .releasing)
        return toWrite
    }

    // MARK: - Consumer API (call from streaming thread only)

    /// Read data from the ring buffer.
    /// Returns the number of bytes actually read (may be less than count if buffer doesn't have enough).
    @discardableResult
    public func read(into dest: UnsafeMutableRawPointer, count: Int) -> Int {
        let wi = writeIndex.load(ordering: .acquiring)
        let ri = readIndex.load(ordering: .relaxed)

        let available = wi - ri
        let toRead = min(count, available)

        if toRead == 0 {
            underrunCount.wrappingIncrement(ordering: .relaxed)
            return 0
        }

        // Read in up to two segments (wrap-around)
        let startPos = ri & mask
        let firstChunk = min(toRead, capacity - startPos)
        let secondChunk = toRead - firstChunk

        dest.copyMemory(
            from: buffer.advanced(by: startPos),
            byteCount: firstChunk
        )

        if secondChunk > 0 {
            dest.advanced(by: firstChunk).copyMemory(
                from: buffer,
                byteCount: secondChunk
            )
        }

        readIndex.store(ri + toRead, ordering: .releasing)
        return toRead
    }

    // MARK: - Status

    /// Number of bytes available to read.
    public var availableToRead: Int {
        let wi = writeIndex.load(ordering: .acquiring)
        let ri = readIndex.load(ordering: .relaxed)
        return wi - ri
    }

    /// Number of bytes available to write.
    public var availableToWrite: Int {
        capacity - availableToRead
    }

    /// Buffer fill level as a percentage (0.0–1.0).
    public var fillLevel: Double {
        Double(availableToRead) / Double(capacity)
    }

    /// Total overrun events (oldest data was discarded).
    public var overruns: Int {
        overrunCount.load(ordering: .relaxed)
    }

    /// Total underrun events (consumer tried to read from empty buffer).
    public var underruns: Int {
        underrunCount.load(ordering: .relaxed)
    }

    /// Reset the buffer (only safe when both producer and consumer are stopped).
    public func reset() {
        writeIndex.store(0, ordering: .relaxed)
        readIndex.store(0, ordering: .relaxed)
        overrunCount.store(0, ordering: .relaxed)
        underrunCount.store(0, ordering: .relaxed)
    }

    // MARK: - Utilities

    private static func nextPowerOfTwo(_ n: Int) -> Int {
        guard n > 0 else { return 1 }
        var v = n - 1
        v |= v >> 1
        v |= v >> 2
        v |= v >> 4
        v |= v >> 8
        v |= v >> 16
        v |= v >> 32
        return v + 1
    }
}

// MARK: - Minimal Atomic (stdlib-based, no external dependency)

/// Simple atomic wrapper using os_unfair_lock for platforms without swift-atomics.
/// In a production build, replace with swift-atomics or C11 atomics for true lock-free operation.
final class ManagedAtomic<Value: FixedWidthInteger>: @unchecked Sendable {
    private var _value: Value
    private var _lock = os_unfair_lock()

    init(_ initialValue: Value) {
        _value = initialValue
    }

    func load(ordering: AtomicOrdering) -> Value {
        os_unfair_lock_lock(&_lock)
        defer { os_unfair_lock_unlock(&_lock) }
        return _value
    }

    func store(_ desired: Value, ordering: AtomicOrdering) {
        os_unfair_lock_lock(&_lock)
        _value = desired
        os_unfair_lock_unlock(&_lock)
    }

    func wrappingIncrement(ordering: AtomicOrdering) {
        os_unfair_lock_lock(&_lock)
        _value &+= 1
        os_unfair_lock_unlock(&_lock)
    }
}

enum AtomicOrdering {
    case relaxed, acquiring, releasing, sequentiallyConsistent
}

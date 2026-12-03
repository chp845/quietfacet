// Single producer and single consumer. The indices also support an mmap-backed ring.
import Synchronization

public final class StereoFIFO: @unchecked Sendable {
    private static let readOffset = 64
    private static let samplesOffset = 128
    private let capacity: Int
    private let storage: UnsafeMutableRawPointer
    private let ownsStorage: Bool
    private let samples: UnsafeMutablePointer<Float>
    private let written: UnsafeMutablePointer<Atomic<Int>>
    private let read: UnsafeMutablePointer<Atomic<Int>>

    public convenience init(capacity: Int = 8192) {
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Self.byteCount(capacity), alignment: 64)
        self.init(capacity: capacity, storage: storage, initialize: true, ownsStorage: true)
    }

    static func byteCount(_ capacity: Int) -> Int {
        samplesOffset + capacity * 2 * MemoryLayout<Float>.stride
    }

    init(capacity: Int, storage: UnsafeMutableRawPointer, initialize: Bool, ownsStorage: Bool = false) {
        self.capacity = capacity
        self.storage = storage
        self.ownsStorage = ownsStorage
        written = storage.assumingMemoryBound(to: Atomic<Int>.self)
        read = storage.advanced(by: Self.readOffset).assumingMemoryBound(to: Atomic<Int>.self)
        samples = storage.advanced(by: Self.samplesOffset).assumingMemoryBound(to: Float.self)
        if initialize {
            written.initialize(to: Atomic(0))
            read.initialize(to: Atomic(0))
            samples.initialize(repeating: 0, count: capacity * 2)
        }
    }

    deinit {
        if ownsStorage {
            written.deinitialize(count: 1)
            read.deinitialize(count: 1)
            storage.deallocate()
        }
    }

    public func push(_ source: UnsafePointer<Float>, frames: Int, gain: Float = 1) {
        let start = written.pointee.load(ordering: .relaxed)
        let available = capacity - (start - read.pointee.load(ordering: .acquiring))
        let count = min(frames, available)
        for frame in 0..<count {
            let index = ((start + frame) % capacity) * 2
            samples[index] = source[frame * 2] * gain
            samples[index + 1] = source[frame * 2 + 1] * gain
        }
        written.pointee.store(start + count, ordering: .releasing)
    }

    public func pop(_ target: UnsafeMutablePointer<Float>, frames: Int) {
        var start = read.pointee.load(ordering: .relaxed)
        let end = written.pointee.load(ordering: .acquiring)
        // Catch up if the consumer was stopped for a while.
        if end - start > capacity / 2 { start = end - capacity / 4 }
        let count = min(frames, end - start)
        for frame in 0..<count {
            let index = ((start + frame) % capacity) * 2
            target[frame * 2] = samples[index]
            target[frame * 2 + 1] = samples[index + 1]
        }
        if count < frames {
            target.advanced(by: count * 2).update(repeating: 0, count: (frames - count) * 2)
        }
        read.pointee.store(start + count, ordering: .releasing)
    }
}

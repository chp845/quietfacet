import Darwin
import XPC

public final class SharedDisplayAudioBuffer: @unchecked Sendable {
    private static let capacity = 8192
    private static let byteCount = StereoFIFO.byteCount(capacity)
    private static let pageSize = Int(getpagesize())
    private static let mappedLength = ((byteCount + pageSize - 1) / pageSize) * pageSize
    private let mapping: UnsafeMutableRawPointer
    private let ring: StereoFIFO

    public static func create() throws -> SharedDisplayAudioBuffer {
        let address = mmap(nil, mappedLength, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0)
        guard let address, address != MAP_FAILED else {
            throw DisplayAudioError.sharedBuffer("Allocating audio buffer", errno)
        }
        return SharedDisplayAudioBuffer(mapping: address, initialize: true)
    }

    public static func attach(_ sharedMemory: xpc_object_t) throws -> SharedDisplayAudioBuffer {
        guard xpc_get_type(sharedMemory) == XPC_TYPE_SHMEM else {
            throw DisplayAudioError.sharedBuffer("Checking the shared audio buffer", EINVAL)
        }
        var address: UnsafeMutableRawPointer?
        let length = xpc_shmem_map(sharedMemory, &address)
        guard let address, length == mappedLength else {
            if let address, length > 0 { munmap(address, length) }
            throw DisplayAudioError.sharedBuffer("Mapping the shared audio buffer", EINVAL)
        }
        return SharedDisplayAudioBuffer(mapping: address, initialize: false)
    }

    private init(mapping: UnsafeMutableRawPointer, initialize: Bool) {
        self.mapping = mapping
        ring = StereoFIFO(capacity: Self.capacity, storage: mapping, initialize: initialize)
    }

    public func makeHandle() -> xpc_object_t { xpc_shmem_create(mapping, Self.mappedLength) }

    func pop(_ samples: UnsafeMutablePointer<Float>, frames: Int) {
        ring.pop(samples, frames: frames)
    }

    public func push(_ samples: UnsafePointer<Float>, frames: Int, gain: Float = 1) {
        ring.push(samples, frames: frames, gain: gain)
    }

    deinit { munmap(mapping, Self.mappedLength) }
}

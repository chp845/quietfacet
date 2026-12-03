import CoreGraphics
import Foundation
import IOKit

package struct BacklightLevel: Equatable, Sendable {
    package let value: UInt16
    package let maximum: UInt16

    package var fraction: Double { Double(value) / Double(maximum) }

    package func value(at fraction: Double) -> UInt16 {
        guard fraction.isFinite else { return value }
        return UInt16((min(1, max(0, fraction)) * Double(maximum)).rounded())
    }

    package init?(reply: [UInt8], code: UInt8 = 0x10) {
        guard reply.count >= 11, reply[0...4].elementsEqual([0x6e, 0x88, 0x02, 0, code]),
              reply.prefix(10).reduce(UInt8(0x50), ^) == reply[10] else { return nil }
        maximum = UInt16(reply[6]) << 8 | UInt16(reply[7])
        value = UInt16(reply[8]) << 8 | UInt16(reply[9])
        guard maximum > 0, value <= maximum else { return nil }
    }

    fileprivate init(normalized: Double) {
        maximum = 10_000
        value = UInt16((normalized * Double(maximum)).rounded())
    }
}

package struct ExternalBacklight: Sendable {
    package let id: CGDirectDisplayID
    package let identity: String
    package let level: BacklightLevel
}

package actor DDCBacklight {
    private struct Identity: Equatable {
        let vendor: UInt32
        let product: UInt32
        let serial: UInt32

        init(display: CGDirectDisplayID) {
            vendor = CGDisplayVendorNumber(display)
            product = CGDisplayModelNumber(display)
            serial = CGDisplaySerialNumber(display)
        }

        init?(edid: [UInt8]) {
            guard edid.count == 128, edid.prefix(8).elementsEqual([0, 255, 255, 255, 255, 255, 255, 0]),
                  edid.reduce(UInt8.zero, &+) == 0 else { return nil }
            vendor = UInt32(edid[8]) << 8 | UInt32(edid[9])
            product = UInt32(edid[11]) << 8 | UInt32(edid[10])
            serial = UInt32(edid[15]) << 24 | UInt32(edid[14]) << 16 | UInt32(edid[13]) << 8 | UInt32(edid[12])
        }
    }

    private struct Connection {
        let registryID: UInt64
        let identity: Identity
        let service: CFTypeRef
        let address: UInt32
    }

    private enum Failure: Error { case unavailable, readback }

    private let api = AVService()
    private let native = NativeBacklight()
    private var connections: [CGDirectDisplayID: Connection] = [:]
    private var builtInDisplays: [CGDirectDisplayID: PhysicalDisplay] = [:]
    private var mirrorTargets: Set<CGDirectDisplayID> = []

    package init() {}

    package func scan(_ displays: [CGDirectDisplayID], mirrorTargets: Set<CGDirectDisplayID> = []) -> [ExternalBacklight] {
        connections.removeAll()
        builtInDisplays.removeAll()
        self.mirrorTargets = mirrorTargets
        guard !displays.isEmpty, !Task.isCancelled else { return [] }
        let builtIn = displays.compactMap { id -> ExternalBacklight? in
            guard CGDisplayIsBuiltin(id) != 0, CGDisplayIsInMirrorSet(id) == 0,
                  let identity = PhysicalDisplay.unique(id, among: displays), let level = native?.read(id) else { return nil }
            builtInDisplays[id] = identity
            return ExternalBacklight(id: id, identity: identity.storageKey, level: level)
        }
        guard let api else { return builtIn }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"),
                                           &iterator) == KERN_SUCCESS else { return builtIn }
        defer { IOObjectRelease(iterator) }

        var endpoints: [Connection] = []
        while case let proxy = IOIteratorNext(iterator), proxy != IO_OBJECT_NULL {
            defer { IOObjectRelease(proxy) }
            guard (IORegistryEntryCreateCFProperty(proxy, "Location" as CFString, nil, 0)?
                .takeRetainedValue() as? String) == "External",
                  let service = api.create(nil, proxy)?.takeRetainedValue() else { continue }
            var edid = [UInt8](repeating: 0, count: 128)
            guard api.receive(into: &edid, from: service, address: 0x50, offset: 0) == KERN_SUCCESS,
                  let identity = Identity(edid: edid), identity.serial != 0 else { continue }
            var registryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(proxy, &registryID) == KERN_SUCCESS else { continue }
            endpoints.append(Connection(registryID: registryID, identity: identity, service: service,
                                        address: Self.ddcAddress(proxy)))
        }
        return builtIn + displays.compactMap { id in
            guard !Task.isCancelled, CGDisplayIsBuiltin(id) == 0 else { return nil }
            let identity = Identity(display: id)
            let matches = endpoints.filter { $0.identity == identity }
            guard matches.count == 1, let endpoint = matches.first,
                  displays.filter({ Identity(display: $0) == identity }).count == 1,
                  stillConnected(id, endpoint) else { return nil }
            connections[id] = endpoint
            guard let level = read(endpoint, code: 0x10) else { return nil }
            return result(id, endpoint, level)
        }
    }

    package func readLevels(brightness ids: [CGDirectDisplayID], volume volumeIDs: [CGDirectDisplayID],
                            mirrorTargets: Set<CGDirectDisplayID>) -> (brightness: [ExternalBacklight], volume: [ExternalBacklight]) {
        self.mirrorTargets = mirrorTargets
        let brightness = ids.compactMap { id -> ExternalBacklight? in
            if let identity = builtInDisplays[id], PhysicalDisplay(id) == identity, let level = native?.read(id) {
                return ExternalBacklight(id: id, identity: identity.storageKey, level: level)
            }
            guard let endpoint = connections[id], stillConnected(id, endpoint),
                  let level = read(endpoint, code: 0x10) else { return nil }
            return result(id, endpoint, level)
        }
        let volume = volumeIDs.compactMap { id -> ExternalBacklight? in
            guard let endpoint = connections[id], stillConnected(id, endpoint),
                  let level = read(endpoint, code: 0x62) else { return nil }
            return result(id, endpoint, level)
        }
        return (brightness, volume)
    }

    package func change(_ id: CGDirectDisplayID, to fraction: Double? = nil,
                        step: Double = 0) throws -> ExternalBacklight {
        if let identity = builtInDisplays[id] {
            guard !Task.isCancelled, PhysicalDisplay(id) == identity, CGDisplayIsInMirrorSet(id) == 0,
                  let native, let current = native.read(id) else { throw Failure.unavailable }
            let requested = current.value(at: fraction ?? current.fraction + step)
            if requested == current.value { return ExternalBacklight(id: id, identity: identity.storageKey, level: current) }
            let value = Double(requested) / Double(current.maximum)
            guard native.write(id, value), let confirmed = native.read(id),
                  abs(confirmed.fraction - value) < 0.02 else { throw Failure.readback }
            return ExternalBacklight(id: id, identity: identity.storageKey, level: confirmed)
        }
        return try change(id, code: 0x10, to: fraction, step: step)
    }

    package func volumes() -> [ExternalBacklight] {
        connections.compactMap { id, endpoint in
            guard stillConnected(id, endpoint), let level = read(endpoint, code: 0x62) else { return nil }
            return result(id, endpoint, level)
        }
    }

    package func changeVolume(_ id: CGDirectDisplayID, to fraction: Double) throws -> ExternalBacklight {
        try change(id, code: 0x62, to: fraction, step: 0)
    }

    private func change(_ id: CGDirectDisplayID, code: UInt8, to fraction: Double?,
                        step: Double) throws -> ExternalBacklight {
        guard let api, let endpoint = connections[id], stillConnected(id, endpoint),
              let previous = read(endpoint, code: code), !Task.isCancelled else { throw Failure.unavailable }
        let requested = previous.value(at: fraction ?? previous.fraction + step)
        if requested == previous.value { return result(id, endpoint, previous) }
        guard stillConnected(id, endpoint) else { throw Failure.unavailable }
        let payload: [UInt8] = [0x84, 0x03, code, UInt8(requested >> 8), UInt8(truncatingIfNeeded: requested)]
        guard api.send(payload, to: endpoint) else { throw Failure.unavailable }
        Thread.sleep(forTimeInterval: 0.08)
        for _ in 0..<2 {
            if let observed = read(endpoint, code: code), observed.value == requested, stillConnected(id, endpoint) {
                return result(id, endpoint, observed)
            }
        }
        throw Failure.readback
    }

    private func read(_ endpoint: Connection, code: UInt8) -> BacklightLevel? {
        guard let api else { return nil }
        for _ in 0..<2 {
            guard !Task.isCancelled, api.send([0x82, 0x01, code], to: endpoint) else { return nil }
            Thread.sleep(forTimeInterval: 0.05)
            var reply = [UInt8](repeating: 0, count: 12)
            if api.receive(into: &reply, from: endpoint.service, address: endpoint.address, offset: 0x51) == KERN_SUCCESS,
               let level = BacklightLevel(reply: reply, code: code) {
                return level
            }
        }
        return nil
    }

    private func result(_ id: CGDirectDisplayID, _ endpoint: Connection, _ level: BacklightLevel) -> ExternalBacklight {
        let identity = endpoint.identity
        return ExternalBacklight(id: id, identity: "\(identity.vendor)-\(identity.product)-\(identity.serial)", level: level)
    }

    private func stillConnected(_ id: CGDirectDisplayID, _ endpoint: Connection) -> Bool {
        guard (CGDisplayIsActive(id) != 0 && CGDisplayIsInMirrorSet(id) == 0)
                || (mirrorTargets.contains(id) && CGDisplayIsOnline(id) != 0),
              Identity(display: id) == endpoint.identity else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(endpoint.registryID))
        guard service != IO_OBJECT_NULL else { return false }
        IOObjectRelease(service)
        return true
    }

    private static func ddcAddress(_ proxy: io_service_t) -> UInt32 {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(proxy, kIOServicePlane, &parent) == KERN_SUCCESS else { return 0x37 }
        defer { IOObjectRelease(parent) }
        let provider = IORegistryEntryCreateCFProperty(parent, "EPICProviderClass" as CFString, nil, 0)?
            .takeRetainedValue() as? String
        return provider == "AppleDCPMCDP29XX" ? 0xb7 : 0x37
    }

    // IOAVService is exported by IOKit on Apple silicon without public declarations.
    private final class AVService {
        typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
        typealias Read = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
        typealias Write = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeRawPointer, UInt32) -> IOReturn

        private let library: UnsafeMutableRawPointer
        let create: Create
        private let read: Read
        private let write: Write

        init?() {
            guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW | RTLD_LOCAL)
            else { return nil }
            guard let create = dlsym(library, "IOAVServiceCreateWithService"),
                  let read = dlsym(library, "IOAVServiceReadI2C"),
                  let write = dlsym(library, "IOAVServiceWriteI2C") else {
                dlclose(library)
                return nil
            }
            self.library = library
            self.create = unsafeBitCast(create, to: Create.self)
            self.read = unsafeBitCast(read, to: Read.self)
            self.write = unsafeBitCast(write, to: Write.self)
        }

        deinit { dlclose(library) }

        func receive(into buffer: inout [UInt8], from service: CFTypeRef,
                     address: UInt32, offset: UInt32) -> IOReturn {
            buffer.withUnsafeMutableBytes { read(service, address, offset, $0.baseAddress!, UInt32($0.count)) }
        }

        func send(_ payload: [UInt8], to endpoint: Connection) -> Bool {
            let bytes = payload + [payload.reduce(UInt8(0x6e ^ 0x51), ^)]
            return bytes.withUnsafeBytes {
                write(endpoint.service, endpoint.address, 0x51, $0.baseAddress!, UInt32($0.count)) == KERN_SUCCESS
            }
        }
    }

    private final class NativeBacklight {
        private typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
        private typealias Set = @convention(c) (UInt32, Float) -> Int32
        private let library: UnsafeMutableRawPointer
        private let get: Get
        private let set: Set

        init?() {
            guard let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                                       RTLD_NOW | RTLD_LOCAL) else { return nil }
            guard let read = dlsym(library, "DisplayServicesGetBrightness"),
                  let write = dlsym(library, "DisplayServicesSetBrightness") else {
                dlclose(library)
                return nil
            }
            self.library = library
            get = unsafeBitCast(read, to: Get.self)
            set = unsafeBitCast(write, to: Set.self)
        }

        deinit { dlclose(library) }

        func read(_ display: CGDirectDisplayID) -> BacklightLevel? {
            var level: Float = 0
            guard get(display, &level) == 0, level.isFinite, (0...1).contains(level) else { return nil }
            return BacklightLevel(normalized: Double(level))
        }

        func write(_ display: CGDirectDisplayID, _ value: Double) -> Bool { set(display, Float(value)) == 0 }
    }
}

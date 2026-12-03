import CoreGraphics
import Foundation
import IOKit

package struct IORegistryDisplayDriver: DisplayDriver {
    private let macModel = systemString("hw.model")
    private let macOSBuild = systemString("kern.osversion")

    package init() {}

    package func connectedDisplays() -> [DriverDisplay] {
        guard let macModel, let macOSBuild else { return [] }
        let displays = Self.onlineDisplays()
        let devices = registryDisplays()
        var identified: [DriverDisplay] = []

        for screen in displays {
            let matches = devices.filter { $0.matches(screen) }
            guard matches.count == 1, let device = matches.first,
                  displays.filter({ device.matches($0) }).count == 1 else {
                continue
            }

            let profile = DisplayProfile(
                macModel: macModel, macOSBuild: macOSBuild,
                connection: screen.builtIn ? .builtIn : .external,
                vendor: screen.vendor, product: screen.product, driver: device.driver,
                port: device.port, transport: device.transport
            )
            identified.append(DriverDisplay(
                id: DisplayIdentity(profile: profile, serial: screen.serial),
                displayID: screen.id,
                registryID: device.id,
                name: device.name ?? "",
                properties: device.properties
            ))
        }
        return identified
    }

    package func write(
        _ value: Bool, feature: DisplayFeature, to display: DriverDisplay, expecting previous: Bool
    ) throws {
        guard let matched = connectedDisplays().first(where: {
            $0.id == display.id && $0.registryID == display.registryID
        }) else {
            throw DisplayDriverError.changedDevice
        }
        guard let registryValue = matched.value(for: feature), registryValue == previous else {
            throw DisplayDriverError.cannotRead
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(display.registryID))
        guard service != IO_OBJECT_NULL else { throw DisplayDriverError.changedDevice }
        defer { IOObjectRelease(service) }

        let device = RegistryDisplay(service)
        let profile = display.id.profile
        guard device.id == display.registryID, device.driver == profile.driver,
              device.port == profile.port, device.transport == profile.transport,
              device.matches(OnlineDisplay(
                id: display.displayID ?? 0,
                builtIn: profile.connection == .builtIn, vendor: profile.vendor,
                product: profile.product, serial: display.id.serial
              )) else {
            throw DisplayDriverError.changedDevice
        }
        guard readBoolean(service, key: feature.rawValue) == previous else {
            throw DisplayDriverError.cannotRead
        }

        let result = IORegistryEntrySetCFProperty(service, feature.rawValue as CFString,
                                                   value ? kCFBooleanTrue : kCFBooleanFalse)
        guard result == KERN_SUCCESS else { throw DisplayDriverError.writeRejected(result) }
        guard readBoolean(service, key: feature.rawValue) == value else {
            throw DisplayDriverError.readbackMismatch
        }
        guard connectedDisplays().contains(where: {
            $0.id == display.id && $0.registryID == display.registryID && $0.value(for: feature) == value
        }) else {
            throw DisplayDriverError.changedDevice
        }
    }

    private static func onlineDisplays() -> [OnlineDisplay] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in
            OnlineDisplay(
                id: id,
                builtIn: CGDisplayIsBuiltin(id) != 0,
                vendor: CGDisplayVendorNumber(id),
                product: CGDisplayModelNumber(id),
                serial: CGDisplaySerialNumber(id)
            )
        }
    }

    private func registryDisplays() -> [RegistryDisplay] {
        var iterator: io_iterator_t = IO_OBJECT_NULL
        let result = IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferAP"), &iterator
        )
        guard result == KERN_SUCCESS, iterator != IO_OBJECT_NULL else { return [] }
        defer { IOObjectRelease(iterator) }

        var displays: [RegistryDisplay] = []
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            let display = RegistryDisplay(service)
            IOObjectRelease(service)
            if display.id != 0, !display.driver.isEmpty {
                displays.append(display)
            }
        }
        return displays
    }
}

private struct OnlineDisplay {
    let id: CGDirectDisplayID
    let builtIn: Bool
    let vendor: UInt32
    let product: UInt32
    let serial: UInt32
}

private struct RegistryDisplay {
    let id: UInt64
    let driver: String
    let external: Bool?
    let primary: Bool?
    let port: UInt32?
    let transport: String?
    let vendor: UInt32?
    let product: UInt32?
    let serial: UInt32?
    let name: String?
    let properties: [DisplayFeature: Bool]

    init(_ service: io_service_t) {
        var entryID: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS {
            id = entryID
        } else {
            id = 0
        }

        driver = readProperty(service, key: "IOClass") as? String ?? ""
        external = readBoolean(service, key: "external")
        primary = readBoolean(service, key: "primary")
        let attributes = readProperty(service, key: "DisplayAttributes") as? [String: Any]
        let productAttributes = attributes?["ProductAttributes"] as? [String: Any]
        port = uint32(attributes?["PortID"])
        if let name = readProperty(service, key: "Transport") as? String {
            transport = name
        } else if attributes?["HasHDMILegacyEDID"] as? Bool == true {
            transport = "HDMI"
        } else {
            transport = nil
        }
        vendor = uint32(productAttributes?["LegacyManufacturerID"])
        product = uint32(productAttributes?["ProductID"])
        serial = uint32(productAttributes?["SerialNumber"])
        name = productAttributes?["ProductName"] as? String

        var values: [DisplayFeature: Bool] = [:]
        for feature in DisplayFeature.allCases {
            values[feature] = readBoolean(service, key: feature.rawValue)
        }
        properties = values
    }

    func matches(_ screen: OnlineDisplay) -> Bool {
        if screen.builtIn {
            guard external != true, external == false || primary == true || vendor != nil else { return false }
            return (vendor == nil || vendor == screen.vendor)
                && (product == nil || product == screen.product)
                && (screen.serial == 0 || serial == nil || serial == screen.serial)
        }
        return external == true && screen.serial != 0
            && vendor == screen.vendor && product == screen.product && serial == screen.serial
    }
}

private func readProperty(_ service: io_service_t, key: String) -> CFTypeRef? {
    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
}

private func readBoolean(_ service: io_service_t, key: String) -> Bool? {
    guard let property = readProperty(service, key: key),
          CFGetTypeID(property) == CFBooleanGetTypeID() else {
        return nil
    }
    return property as? Bool
}

private func uint32(_ value: Any?) -> UInt32? {
    guard let number = value as? NSNumber else { return nil }
    return UInt32(exactly: number.int64Value)
}

private func systemString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
    var bytes = [UInt8](repeating: 0, count: size)
    guard bytes.withUnsafeMutableBytes({ sysctlbyname(name, $0.baseAddress, &size, nil, 0) }) == 0 else {
        return nil
    }
    return String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
}

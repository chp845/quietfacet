import CoreGraphics
import Darwin
import Foundation
import IOKit

@MainActor
package final class DisplayConnectionTiming {
    private typealias CopyInfo = @convention(c) (UInt32) -> Unmanaged<CFDictionary>?
    private let library: UnsafeMutableRawPointer
    private let copyInfo: CopyInfo

    package init?() {
        guard ProcessInfo.processInfo.operatingSystemVersionString.contains("26B131"),
              let handle = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_NOW | RTLD_LOCAL)
        else { return nil }
        guard let symbol = dlsym(handle, "CoreDisplay_DisplayCreateInfoDictionary") else {
            dlclose(handle)
            return nil
        }
        library = handle
        copyInfo = unsafeBitCast(symbol, to: CopyInfo.self)
    }

    isolated deinit { dlclose(library) }

    package func rate(on display: CGDirectDisplayID, includingMirrorTarget: Bool = false) -> Double? {
        connectionPath(on: display, includingMirrorTarget: includingMirrorTarget).flatMap { rate(at: $0) }
    }

    package func connectionPath(on display: CGDirectDisplayID, includingMirrorTarget: Bool = false) -> String? {
        guard CGDisplayIsActive(display) != 0 || (includingMirrorTarget && CGDisplayIsOnline(display) != 0),
              let info = copyInfo(display)?.takeRetainedValue() as? [String: Any],
              let path = info["IODisplayLocation"] as? String, path.hasPrefix("IOService:") else { return nil }
        return path
    }

    package func rate(at path: String) -> Double? {
        let service = IORegistryEntryCopyFromPath(kIOMainPortDefault, path as CFString)
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard let id = property("DPTimingModeId", of: service) as? NSNumber,
              let modes = property("TimingElements", of: service) as? [[String: Any]] else { return nil }
        return Self.rate(for: id.uint32Value, in: modes)
    }

    package static func rate(for id: UInt32, in modes: [[String: Any]]) -> Double? {
        let matches = modes.filter { ($0["ID"] as? NSNumber)?.uint32Value == id }
        guard matches.count == 1,
              let timing = matches[0]["VerticalAttributes"] as? [String: Any],
              let ticks = timing["PreciseSyncRate"] as? NSNumber else { return nil }
        let rate = ticks.doubleValue / 65_536
        guard rate.isFinite, (1...1000).contains(rate) else { return nil }
        return rate
    }

    private func property(_ name: String, of service: io_service_t) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(service, name as CFString, nil, 0)?.takeRetainedValue()
    }
}

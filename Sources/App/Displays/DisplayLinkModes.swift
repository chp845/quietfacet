import CoreGraphics
import Darwin
import Foundation

package struct DisplayLinkFormat: Hashable, Codable, Sendable {
    package let depth: UInt32
    package let range: UInt32
    package let hdr: UInt32
    package let encoding: UInt32

    package var isHDR: Bool { hdr != 0 }

    package var encodingName: String {
        switch encoding {
        case 0: "RGB"
        case 1: "YCbCr 4:4:4"
        case 2: "YCbCr 4:2:2"
        case 3: "YCbCr 3"
        default: "—"
        }
    }
}

package struct DisplayLinkSnapshot: Codable, Sendable {
    package let current: DisplayLinkFormat
    package let formats: [DisplayLinkFormat]
    package let supportsSystemHDR: Bool

    package var hasForcedHDR: Bool { !supportsSystemHDR && formats.contains(where: \.isHDR) }

    package func selectableFormats(allowForcedHDR: Bool) -> [DisplayLinkFormat] {
        formats.filter { !$0.isHDR || supportsSystemHDR || allowForcedHDR || $0 == current }
    }
}

/// The link-format ABI is checked on the supported Apple silicon WindowServer build.
@MainActor
package final class DisplayLinkModes {
    private typealias Current = @convention(c) (UInt32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias Count = @convention(c) (UInt32, Int32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias Descriptions = @convention(c) (UInt32, Int32, UnsafeMutableRawPointer,
                                                     UnsafeMutablePointer<Int32>, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias ConfigureFormat = @convention(c) (CGDisplayConfigRef, UInt32, UInt64, UInt64) -> Int32
    private typealias SupportsHDR = @convention(c) (UInt32) -> Bool

    private let library: UnsafeMutableRawPointer
    private let currentIndex: Current
    private let count: Count
    private let describe: Descriptions
    private let configureFormat: ConfigureFormat
    private let supportsHDR: SupportsHDR

    package init?() {
        // The interfaces have no public headers or stability guarantee.
        guard ProcessInfo.processInfo.operatingSystemVersionString.contains("26B131"),
              let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW | RTLD_LOCAL)
        else { return nil }
        guard let index = dlsym(handle, "SLSGetCurrentDisplayMode"),
              let count = dlsym(handle, "SLSGetDisplayOutputModeCount"),
              let describe = dlsym(handle, "SLSGetDisplayOutputModeLinkDescriptions"),
              let configure = dlsym(handle, "SLSConfigureDisplayOutputMode"),
              let supports = dlsym(handle, "SLSDisplaySupportsHDRMode") else {
            dlclose(handle)
            return nil
        }
        library = handle
        currentIndex = unsafeBitCast(index, to: Current.self)
        self.count = unsafeBitCast(count, to: Count.self)
        self.describe = unsafeBitCast(describe, to: Descriptions.self)
        configureFormat = unsafeBitCast(configure, to: ConfigureFormat.self)
        supportsHDR = unsafeBitCast(supports, to: SupportsHDR.self)
    }

    isolated deinit { dlclose(library) }

    package func snapshot(_ display: CGDirectDisplayID, includingMirrorTarget: Bool = false) -> DisplayLinkSnapshot? {
        let standalone = CGDisplayIsActive(display) != 0 && CGDisplayIsInMirrorSet(display) == 0
        let mirrorTarget = includingMirrorTarget && CGDisplayIsOnline(display) != 0 && CGDisplayMirrorsDisplay(display) != 0
        guard CGDisplayIsBuiltin(display) == 0, standalone || mirrorTarget else { return nil }
        var mode: Int32 = 0
        var capacity: Int32 = 0
        guard currentIndex(display, &mode) == 0, count(display, mode, &capacity) == 0,
              (1...64).contains(capacity) else { return nil }
        var records = [UInt32](repeating: 0, count: Int(capacity) * 4)
        var active: UInt32 = 0
        let status = records.withUnsafeMutableBytes { buffer in
            describe(display, mode, buffer.baseAddress!, &capacity, &active)
        }
        guard status == 0, capacity > 0, Int(capacity) <= records.count / 4, active < UInt32(capacity) else {
            return nil
        }
        let choices = (0..<Int(capacity)).map { index in
            let offset = index * 4
            return DisplayLinkFormat(depth: records[offset], range: records[offset + 1],
                                     hdr: records[offset + 2], encoding: records[offset + 3])
        }
        guard choices.allSatisfy({ [6, 8, 10, 12, 16].contains($0.depth) && $0.range <= 1 && $0.encoding <= 3 }) else {
            return nil
        }
        return DisplayLinkSnapshot(current: choices[Int(active)], formats: choices, supportsSystemHDR: supportsHDR(display))
    }

    package func set(_ format: DisplayLinkFormat, on display: CGDirectDisplayID, includingMirrorTarget: Bool = false) -> Bool {
        guard let before = snapshot(display, includingMirrorTarget: includingMirrorTarget),
              before.formats.contains(format) else { return false }
        if before.current == format { return true }
        let first = UInt64(format.depth) | UInt64(format.range) << 32
        let second = UInt64(format.hdr) | UInt64(format.encoding) << 32
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else { return false }
        guard configureFormat(configuration, display, first, second) == 0 else {
            CGCancelDisplayConfiguration(configuration)
            return false
        }
        return CGCompleteDisplayConfiguration(configuration, .forSession) == .success
            && snapshot(display, includingMirrorTarget: includingMirrorTarget)?.current == format
    }
}

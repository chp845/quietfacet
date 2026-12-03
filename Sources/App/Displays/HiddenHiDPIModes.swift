import CoreGraphics
import Darwin
import Foundation

/// Native scaled modes verified in WindowServer's catalog for specific displays.
final class HiddenHiDPIModes {
    private typealias Count = @convention(c) (UInt32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias Describe = @convention(c) (UInt32, Int32, UnsafeMutableRawPointer, Int32) -> Int32
    private typealias Configure = @convention(c) (CGDisplayConfigRef, UInt32, Int32) -> Int32

    enum Profile {
        case lenovoA570
        case dellP2419H

        init?(vendor: UInt32, model: UInt32) {
            switch (vendor, model) {
            case (0x30ae, 0xe499): self = .lenovoA570
            case (0x10ac, 0xd0da): self = .dellP2419H
            default: return nil
            }
        }

        func accepts(width: Int, height: Int, rate: UInt32) -> Bool {
            switch self {
            case .lenovoA570:
                return width == 2560 && height == 1440 && (rate == 60 || rate == 100)
            case .dellP2419H:
                guard rate == 50 || rate == 60 else { return false }
                switch (width, height) {
                case (1024, 768), (1280, 720), (1280, 960), (1344, 756), (1344, 1008), (1600, 900), (1920, 1080):
                    return true
                default:
                    return false
                }
            }
        }
    }

    private static let recordSize = 0xD4
    private let display: CGDirectDisplayID
    private let library: UnsafeMutableRawPointer
    private let configureMode: Configure
    private let modeIDs: [DisplayModeValue: Int32]

    var modes: Dictionary<DisplayModeValue, Int32>.Keys { modeIDs.keys }

    init?(on display: CGDirectDisplayID) {
        guard ProcessInfo.processInfo.operatingSystemVersionString.contains("26B131"),
              CGDisplayIsActive(display) != 0, CGDisplayIsInMirrorSet(display) == 0,
              let profile = Profile(vendor: CGDisplayVendorNumber(display), model: CGDisplayModelNumber(display)),
              let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
        else { return nil }

        guard let countSymbol = dlsym(library, "SLSGetNumberOfDisplayModes"),
              let describeSymbol = dlsym(library, "SLSGetDisplayModeDescriptionOfLength"),
              let configureSymbol = dlsym(library, "SLSConfigureDisplayMode") else {
            dlclose(library)
            return nil
        }

        let countModes = unsafeBitCast(countSymbol, to: Count.self)
        let describeMode = unsafeBitCast(describeSymbol, to: Describe.self)
        var count: Int32 = 0
        guard countModes(display, &count) == 0, (1...512).contains(count) else {
            dlclose(library)
            return nil
        }

        var found: [DisplayModeValue: Int32] = [:]
        for index in 0..<count {
            var words = [UInt32](repeating: 0, count: Self.recordSize / MemoryLayout<UInt32>.size)
            let result = words.withUnsafeMutableBytes { bytes in
                describeMode(display, index, bytes.baseAddress!, Int32(Self.recordSize))
            }
            if result == 0, let mode = Self.decode(words, index: index, profile: profile) {
                found[mode] = index
            }
        }

        self.display = display
        self.library = library
        self.configureMode = unsafeBitCast(configureSymbol, to: Configure.self)
        self.modeIDs = found
    }

    deinit { dlclose(library) }

    func configure(_ mode: DisplayModeValue, in configuration: CGDisplayConfigRef) -> Bool {
        guard let index = modeIDs[mode] else { return false }
        return configureMode(configuration, display, index) == 0
    }

    static func decode(_ words: [UInt32], index: Int32, profile: Profile) -> DisplayModeValue? {
        // These are the locally verified 0xD4 mode-record fields. The flags
        // distinguish the synthesized mode omitted by Core Graphics.
        guard words.count == recordSize / MemoryLayout<UInt32>.size,
              index >= 0, words[0] == UInt32(index), words[1] == 0x00200001,
              Float(bitPattern: words[0xD0 / 4]) == 2 else { return nil }
        let width = Int(words[2])
        let height = Int(words[3])
        let rate = words[0xBC / 4] >> 16
        guard profile.accepts(width: width, height: height, rate: rate) else { return nil }
        return DisplayModeValue(width: width, height: height, pixelWidth: width * 2,
                                pixelHeight: height * 2, refreshRate: Double(rate))
    }
}

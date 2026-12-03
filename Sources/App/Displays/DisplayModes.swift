import ColorSync
import CoreGraphics
import Foundation

package struct PhysicalDisplay: Hashable, Codable, Sendable {
    private let vendor: UInt32
    private let model: UInt32
    private let serial: UInt32
    private let builtIn: Bool
    private let uuid: String

    package init?(_ display: CGDirectDisplayID, includingMirrorTarget: Bool = false) {
        guard CGDisplayIsActive(display) != 0 || (includingMirrorTarget && CGDisplayIsOnline(display) != 0),
              let id = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        vendor = CGDisplayVendorNumber(display)
        model = CGDisplayModelNumber(display)
        serial = CGDisplaySerialNumber(display)
        builtIn = CGDisplayIsBuiltin(display) != 0
        uuid = CFUUIDCreateString(nil, id) as String
        guard builtIn || (vendor != 0 && model != 0 && serial != 0) else { return nil }
    }

    package var storageKey: String {
        builtIn ? "built-in-\(uuid)" : "\(vendor)-\(model)-\(serial)"
    }
    package var connectionKey: String { uuid }

    package static func unique(_ display: CGDirectDisplayID, among online: [CGDirectDisplayID]) -> Self? {
        guard let identity = Self(display), online.filter({
            Self($0)?.storageKey == identity.storageKey
        }).count == 1 else { return nil }
        return identity
    }
}

package struct DisplayModeValue: Hashable, Codable, Sendable {
    package let width: Int
    package let height: Int
    package let pixelWidth: Int
    package let pixelHeight: Int
    package let refreshRate: Double

    package init(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refreshRate: Double) {
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate.isFinite && refreshRate > 0 ? refreshRate : 0
    }

    package init(_ mode: CGDisplayMode) {
        self.init(width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth,
                  pixelHeight: mode.pixelHeight, refreshRate: mode.refreshRate)
    }

    package var hiDPI: Bool { pixelWidth == 2 * width && pixelHeight == 2 * height }
    package var size: String { "\(width) × \(height)" }

    package func matchesDesktop(of other: Self) -> Bool {
        width == other.width && height == other.height
    }

    package func matchesRendering(of other: Self) -> Bool {
        matchesDesktop(of: other) && pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight
    }
}

package enum DisplayModes {
    private static func systemModes(_ display: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        return ((CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]) ?? [])
            .filter { $0.isUsableForDesktopGUI() }
    }

    package static func current(_ display: CGDirectDisplayID) -> DisplayModeValue? {
        CGDisplayCopyDisplayMode(display).map(DisplayModeValue.init)
    }

    package static func systemMode(_ mode: DisplayModeValue, on display: CGDirectDisplayID) -> CGDisplayMode? {
        systemModes(display).first { DisplayModeValue($0) == mode }
    }

    package static func available(_ display: CGDirectDisplayID) -> [DisplayModeValue] {
        var values = Set(systemModes(display).map(DisplayModeValue.init))
        if let hidden = HiddenHiDPIModes(on: display) { values.formUnion(hidden.modes) }
        if let active = current(display) { values.insert(active) }
        return values.sorted {
            ($0.width, $0.height, $0.pixelWidth, $0.pixelHeight, $0.refreshRate)
                < ($1.width, $1.height, $1.pixelWidth, $1.pixelHeight, $1.refreshRate)
        }
    }

    package static func hiDPIPartner(of active: DisplayModeValue, in modes: [DisplayModeValue]) -> DisplayModeValue? {
        modes.first { $0.matchesDesktop(of: active) && $0.refreshRate == active.refreshRate && $0.hiDPI != active.hiDPI }
    }

    package static func resolutionChoices(for active: DisplayModeValue, in modes: [DisplayModeValue],
                                          prefersHiDPI: Bool) -> [DisplayModeValue] {
        Dictionary(grouping: modes, by: \.size).values.compactMap { choices in
            if choices.contains(active) { return active }
            return preferredMode(in: choices, comparedTo: active, prefersHiDPI: prefersHiDPI)
        }.sorted { ($0.width, $0.height) < ($1.width, $1.height) }
    }

    package static func refreshRateChoices(for active: DisplayModeValue, in modes: [DisplayModeValue],
                                           prefersHiDPI: Bool, includesOtherResolutions: Bool = false) -> [DisplayModeValue] {
        let groups = Dictionary(grouping: modes, by: \.refreshRate)
        return groups.values.compactMap { choices in
            let sameSize = choices.filter { $0.matchesDesktop(of: active) }
            if let preferred = preferredMode(in: sameSize, comparedTo: active, prefersHiDPI: prefersHiDPI) {
                return preferred
            }
            guard includesOtherResolutions, let rate = choices.first?.refreshRate, rate > 0 else { return nil }
            func rank(_ mode: DisplayModeValue) -> (Int, Int, Int, Int, Int, Int) {
                let distance = abs(mode.width - active.width) + abs(mode.height - active.height)
                return (mode.hiDPI == prefersHiDPI ? 0 : 1, distance, -mode.width, -mode.height,
                        -mode.pixelWidth, -mode.pixelHeight)
            }
            return choices.min { rank($0) < rank($1) }
        }.sorted { $0.refreshRate < $1.refreshRate }
    }

    private static func preferredMode(in modes: [DisplayModeValue], comparedTo active: DisplayModeValue,
                                      prefersHiDPI: Bool) -> DisplayModeValue? {
        modes.min {
            let first = ($0.refreshRate == active.refreshRate ? 0 : 1, $0.hiDPI == prefersHiDPI ? 0 : 1,
                         abs($0.refreshRate - active.refreshRate), $0 == active ? 0 : 1)
            let second = ($1.refreshRate == active.refreshRate ? 0 : 1, $1.hiDPI == prefersHiDPI ? 0 : 1,
                          abs($1.refreshRate - active.refreshRate), $1 == active ? 0 : 1)
            return first < second
        }
    }

    package static func offers(_ mode: DisplayModeValue, on display: CGDirectDisplayID) -> Bool {
        systemModes(display).contains { DisplayModeValue($0) == mode }
            || HiddenHiDPIModes(on: display)?.modes.contains(mode) == true
    }

    package static func switchTo(_ value: DisplayModeValue, on display: CGDirectDisplayID) -> Bool {
        guard CGDisplayIsActive(display) != 0, CGDisplayIsInMirrorSet(display) == 0 else { return false }
        let current = CGDisplayCopyDisplayMode(display)
        if current.map(DisplayModeValue.init) == value { return true }
        if let mode = systemModes(display).first(where: { DisplayModeValue($0) == value }) {
            return configure(mode, on: display)
        }
        guard let hidden = HiddenHiDPIModes(on: display), hidden.modes.contains(value) else { return false }
        return commit(value, on: display) { hidden.configure(value, in: $0) }
    }

    package static func restore(_ mode: CGDisplayMode, on display: CGDirectDisplayID) -> Bool {
        guard CGDisplayIsActive(display) != 0, CGDisplayIsInMirrorSet(display) == 0 else { return false }
        return current(display) == DisplayModeValue(mode) || configure(mode, on: display)
    }

    private static func configure(_ mode: CGDisplayMode, on display: CGDirectDisplayID) -> Bool {
        commit(DisplayModeValue(mode), on: display) {
            CGConfigureDisplayWithDisplayMode($0, display, mode, nil) == .success
        }
    }

    private static func commit(_ mode: DisplayModeValue, on display: CGDirectDisplayID,
                               configure: (CGDisplayConfigRef) -> Bool) -> Bool {
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else { return false }
        guard configure(configuration) else {
            CGCancelDisplayConfiguration(configuration)
            return false
        }
        return CGCompleteDisplayConfiguration(configuration, .forSession) == .success
            && current(display) == mode
    }
}

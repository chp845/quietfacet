import CoreGraphics
import DisplayControl
import Foundation

struct DellMirrorColor: Codable {
    enum Request: Codable {
        case read
        case linkFormat(DisplayLinkFormat)
        case profile(DisplayICCSelection)
    }

    let link: DisplayLinkSnapshot?
    let profile: DisplayICCDevice?

    @MainActor
    static func perform(_ request: Request, target: CGDirectDisplayID, source: CGDirectDisplayID,
                        width: Int, height: Int) -> Self? {
        guard ProcessInfo.processInfo.operatingSystemVersionString.contains("26B131"),
              CGDisplayVendorNumber(target) == 0x10ac, CGDisplayModelNumber(target) == 0xd0da,
              let identity = PhysicalDisplay(target, includingMirrorTarget: true),
              let timing = DisplayConnectionTiming(),
              let path = timing.connectionPath(on: target, includingMirrorTarget: true) else { return nil }

        func preservesMode() -> Bool {
            guard PhysicalDisplay(target, includingMirrorTarget: true) == identity,
                  DellHiDPIMirror.verifyMirror(target: target, source: source, width: width, height: height),
                  let rate = timing.rate(at: path) else { return false }
            return abs(rate - 75) < 0.005
        }

        guard preservesMode() else { return nil }
        let link = DisplayLinkModes()
        let originalProfile = DisplayICCProfiles.current(target)?.selection
        func restoreProfile(_ selection: DisplayICCSelection) -> Bool {
            DisplayICCProfiles.current(target)?.selection == selection
                || DisplayICCProfiles.set(selection, on: target, includingMirrorTarget: true)
        }

        switch request {
        case .read:
            break
        case .linkFormat(let format):
            guard let link, let original = link.snapshot(target, includingMirrorTarget: true)?.current else { return nil }
            guard link.set(format, on: target, includingMirrorTarget: true), preservesMode(),
                  originalProfile.map(restoreProfile) ?? true, preservesMode() else {
                _ = link.set(original, on: target, includingMirrorTarget: true)
                if let originalProfile { _ = restoreProfile(originalProfile) }
                return nil
            }
        case .profile(let selection):
            guard let originalProfile else { return nil }
            guard restoreProfile(selection), preservesMode() else {
                _ = restoreProfile(originalProfile)
                return nil
            }
        }
        return Self(link: link?.snapshot(target, includingMirrorTarget: true), profile: DisplayICCProfiles.current(target))
    }
}

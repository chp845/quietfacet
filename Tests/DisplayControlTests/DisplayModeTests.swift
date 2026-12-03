import Foundation
import Testing
@testable import DisplayControl

private func mode(scale: Int, refresh: Double) -> DisplayModeValue {
    DisplayModeValue(width: 1920, height: 1080, pixelWidth: 1920 * scale,
                     pixelHeight: 1080 * scale, refreshRate: refresh)
}

@Test func hiDPITogglePreservesLogicalSizeAndExactRefreshRate() {
    let current = mode(scale: 2, refresh: 59.95)
    let exact = mode(scale: 1, refresh: 59.95)
    let nominal = mode(scale: 1, refresh: 60)
    #expect(DisplayModes.hiDPIPartner(of: current, in: [nominal, exact]) == exact)
    #expect(DisplayModes.hiDPIPartner(of: current, in: [nominal]) == nil)
    #expect(!current.matchesRendering(of: exact))
    #expect(current.matchesDesktop(of: exact))
}

@Test func savedDisplayModesPreserveAFractionalOrSystemManagedRate() throws {
    let profiles = [mode(scale: 2, refresh: 59.95), mode(scale: 2, refresh: 0)]
    let data = try JSONEncoder().encode(profiles)
    let restored = try JSONDecoder().decode([DisplayModeValue].self, from: data)
    #expect(restored == profiles)
    #expect(mode(scale: 1, refresh: .nan).refreshRate == 0)
}

@Test func resolutionChoicesUseHiDPIPreferenceAcrossSizes() {
    let current = mode(scale: 1, refresh: 60)
    let standard = DisplayModeValue(width: 1600, height: 900, pixelWidth: 1600, pixelHeight: 900, refreshRate: 60)
    let scaled = DisplayModeValue(width: 1600, height: 900, pixelWidth: 3200, pixelHeight: 1800, refreshRate: 60)
    let fallback = DisplayModeValue(width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720, refreshRate: 60)
    let modes = [current, mode(scale: 2, refresh: 60), standard, scaled, fallback]
    #expect(DisplayModes.resolutionChoices(for: current, in: modes, prefersHiDPI: true) == [fallback, scaled, current])
    #expect(DisplayModes.resolutionChoices(for: current, in: modes, prefersHiDPI: false) == [fallback, standard, current])
    #expect(DisplayModes.resolutionChoices(for: fallback, in: modes, prefersHiDPI: true) == [fallback, scaled, mode(scale: 2, refresh: 60)])
}

@Test func refreshChoicesSelectRenderingWithoutMergingFractionalRates() {
    let active = mode(scale: 1, refresh: 60)
    let fractional = mode(scale: 1, refresh: 59.95)
    let nominal = mode(scale: 2, refresh: 60)
    let modes = [nominal, active, fractional]
    #expect(DisplayModes.refreshRateChoices(for: active, in: modes, prefersHiDPI: true) == [fractional, nominal])
    #expect(DisplayModes.refreshRateChoices(for: active, in: modes, prefersHiDPI: false) == [fractional, active])
}

@Test func externalRefreshChoicesShowRatesAvailableAtOtherResolutions() {
    let active = mode(scale: 2, refresh: 60)
    let scaled = DisplayModeValue(width: 1280, height: 1024, pixelWidth: 2560, pixelHeight: 2048, refreshRate: 75)
    let standard = DisplayModeValue(width: 1280, height: 1024, pixelWidth: 1280, pixelHeight: 1024, refreshRate: 75)
    let smaller = DisplayModeValue(width: 1024, height: 768, pixelWidth: 2048, pixelHeight: 1536, refreshRate: 75)
    let other60 = DisplayModeValue(width: 1280, height: 1024, pixelWidth: 2560, pixelHeight: 2048, refreshRate: 60)
    let modes = [smaller, other60, standard, scaled, active]
    #expect(DisplayModes.refreshRateChoices(for: active, in: modes, prefersHiDPI: true) == [active])
    #expect(DisplayModes.refreshRateChoices(for: active, in: modes,
                                           prefersHiDPI: true, includesOtherResolutions: true) == [active, scaled])
    #expect(DisplayModes.refreshRateChoices(for: active, in: modes,
                                           prefersHiDPI: false, includesOtherResolutions: true) == [active, standard])
    let fullHD75 = mode(scale: 2, refresh: 75)
    #expect(DisplayModes.refreshRateChoices(for: active, in: modes + [fullHD75],
                                           prefersHiDPI: true, includesOtherResolutions: true) == [active, fullHD75])
    #expect(DisplayModes.resolutionChoices(for: scaled, in: modes + [fullHD75],
                                           prefersHiDPI: true).last == fullHD75)
}

@Test func choosingResolutionPreservesRefreshWhenHiDPIIsOnlyAvailableAtADifferentRate() {
    let current = mode(scale: 1, refresh: 75)
    let standard = DisplayModeValue(width: 1024, height: 768, pixelWidth: 1024, pixelHeight: 768, refreshRate: 75)
    let scaled = DisplayModeValue(width: 1024, height: 768, pixelWidth: 2048, pixelHeight: 1536, refreshRate: 60)
    let modes = [current, standard, scaled]
    #expect(DisplayModes.resolutionChoices(for: current, in: modes, prefersHiDPI: true) == [standard, current])
    #expect(DisplayModes.refreshRateChoices(for: standard, in: modes, prefersHiDPI: true) == [scaled, standard])
}

@MainActor
@Test func connectionRefreshDecodesOnlyTheUniqueActiveTiming() {
    let timing = ["ID": 59, "VerticalAttributes": ["PreciseSyncRate": 3_928_919]] as [String: Any]
    let other = ["ID": 60, "VerticalAttributes": ["PreciseSyncRate": 3_932_160]] as [String: Any]
    let rate = DisplayConnectionTiming.rate(for: 59, in: [timing, other])
    #expect(rate.map { abs($0 - 59.95055) < 0.002 } == true)
    #expect(DisplayConnectionTiming.rate(for: 59, in: [timing, timing]) == nil)
    #expect(DisplayConnectionTiming.rate(for: 7, in: [timing, other]) == nil)
}

@Test func hiddenHiDPIRecognizerAcceptsOnlyTheVerifiedModeRecord() {
    var words = [UInt32](repeating: 0, count: 0xD4 / 4)
    words[0] = 48
    words[1] = 0x00200001
    words[2] = 2560
    words[3] = 1440
    words[0xBC / 4] = 100 << 16
    words[0xD0 / 4] = Float(2).bitPattern
    let mode = HiddenHiDPIModes.decode(words, index: 48, profile: .lenovoA570)
    #expect(mode == DisplayModeValue(width: 2560, height: 1440, pixelWidth: 5120,
                                    pixelHeight: 2880, refreshRate: 100))
    #expect(HiddenHiDPIModes.decode(words, index: 49, profile: .lenovoA570) == nil)
    #expect(HiddenHiDPIModes.decode(Array(words.prefix(4)), index: 48, profile: .lenovoA570) == nil)
    words[0xBC / 4] = 120 << 16
    #expect(HiddenHiDPIModes.decode(words, index: 48, profile: .lenovoA570) == nil)
    words[0xBC / 4] = 60 << 16
    #expect(HiddenHiDPIModes.decode(words, index: 48, profile: .lenovoA570)?.refreshRate == 60)
    words[1] = 1
    #expect(HiddenHiDPIModes.decode(words, index: 48, profile: .lenovoA570) == nil)
}

@Test func dellP2419HDecodesItsVerifiedHiddenHiDPIModes() throws {
    let profile = try #require(HiddenHiDPIModes.Profile(vendor: 0x10ac, model: 0xd0da))
    var words = [UInt32](repeating: 0, count: 0xD4 / 4)
    words[0] = 48
    words[1] = 0x00200001
    words[2] = 1920
    words[3] = 1080
    words[0xBC / 4] = 60 << 16
    words[0xD0 / 4] = Float(2).bitPattern
    let decoded = HiddenHiDPIModes.decode(words, index: 48, profile: profile)
    #expect(decoded == mode(scale: 2, refresh: 60))
    #expect(HiddenHiDPIModes.decode(words, index: 48, profile: .lenovoA570) == nil)
    #expect(HiddenHiDPIModes.Profile(vendor: 0x10ac, model: 0xffff) == nil)
    for rate: UInt32 in [50, 60] {
        words[0xBC / 4] = rate << 16
        for (width, height): (UInt32, UInt32) in [(1024, 768), (1280, 720), (1280, 960), (1344, 756), (1344, 1008), (1600, 900), (1920, 1080)] {
            words[2] = width
            words[3] = height
            let value = HiddenHiDPIModes.decode(words, index: 48, profile: profile)
            #expect(value?.pixelWidth == Int(width) * 2)
            #expect(value?.pixelHeight == Int(height) * 2)
            #expect(value?.refreshRate == Double(rate))
        }
    }
    for rate: UInt32 in [75, 100] {
        words[0xBC / 4] = rate << 16
        #expect(HiddenHiDPIModes.decode(words, index: 48, profile: profile) == nil)
    }
    words[2] = 1600
    words[3] = 1200
    words[0xBC / 4] = 60 << 16
    #expect(HiddenHiDPIModes.decode(words, index: 48, profile: profile) == nil)
}

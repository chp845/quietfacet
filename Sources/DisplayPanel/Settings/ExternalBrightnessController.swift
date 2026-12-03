import AppKit
import DisplayControl
import IOKit

@MainActor
final class ExternalBrightnessController {
    private struct Adjustment {
        let id: CGDirectDisplayID
        var level: Double?
        var step: Double = 0
        var fromKeyboard = false
        var restore = false
    }

    private static let enabledKey = "QuietFacet.ExternalBrightness.KeysEnabled"
    private static let levelsKey = "QuietFacet.ExternalBrightness.SavedLevels"
    private static let volumesKey = "QuietFacet.DisplayVolume.SavedLevels"
    private static let combinationKey = "QuietFacet.DisplayBrightness.Combination"
    private static let dimKey = "QuietFacet.DisplayBrightness.Dimming"
    private static let originalLevelsKey = "QuietFacet.DisplayBrightness.OriginalLevels"
    private static let originalVolumesKey = "QuietFacet.DisplayVolume.OriginalLevels"
    private static let minimumHardwareFraction = 0.2

    private let backlight = DDCBacklight()
    private let keys: DisplayBrightnessKeys
    private let volumeKeys: DisplayBrightnessKeys
    private let defaults: UserDefaults
    private var displays: [CGDirectDisplayID: ExternalBacklight] = [:]
    private var volumeLevels: [CGDirectDisplayID: ExternalBacklight] = [:]
    private var volumeWrite: Task<Void, Never>?
    private var requestedVolume: (id: CGDirectDisplayID, fraction: Double)?
    private var queuedVolume: (id: CGDirectDisplayID, fraction: Double, fromKeyboard: Bool, restore: Bool)?
    private var activeVolumeTarget: CGDirectDisplayID?
    private var physicalIdentities: [CGDirectDisplayID: String] = [:]
    private var dimming: [CGDirectDisplayID: Double] = [:]
    private var scan: Task<Void, Never>?
    private var poll: Task<Void, Never>?
    private var write: Task<Void, Never>?
    private var requestedBrightness: (id: CGDirectDisplayID, fraction: Double)?
    private var queued: Adjustment?
    private var timer: Timer?
    private var lastKeyTarget: CGDirectDisplayID?
    private var nextKeyboardCheck = Date.distantPast
    private var lastLevelRead = Date.distantPast
    private var lastAudioPoll = Date.distantPast
    private var brightnessRevision = 0
    private var volumeRevision = 0
    private(set) var enabled: Bool
    private(set) var keysActive = false
    private(set) var failed = false
    var onChange: (() -> Void)?
    var onPending: ((CGDirectDisplayID, Double) -> Void)?
    var onApplied: ((CGDirectDisplayID, Double, Double, Bool) -> Void)?
    var onReset: (() -> Void)?
    var shouldRestore: ((CGDirectDisplayID) -> Bool)?
    var hardwareVolumeTarget: (() -> CGDirectDisplayID?)?
    var onVolumeFeedback: ((CGDirectDisplayID, Double) -> Void)?
    var preferredKeyTarget: (() -> CGDirectDisplayID?)?
    var ownedMirrorTarget: (() -> CGDirectDisplayID?)?
    var connectedDisplays: (() -> [CGDirectDisplayID])?
    var physicalScreen: ((CGDirectDisplayID) -> CGDirectDisplayID)?
    var onPoll: (() -> Void)?
    var displayControlsVisible: (() -> Bool)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        keys = DisplayBrightnessKeys(defaults: defaults)
        volumeKeys = DisplayBrightnessKeys(defaults: defaults, control: .volume)
        enabled = defaults.bool(forKey: Self.enabledKey)
        keys.onStep = { [weak self] step in self?.adjust(step: step) }
        volumeKeys.onStep = { [weak self] step in self?.adjustVolume(step: step) }
    }

    private var screens: [(NSScreen, CGDirectDisplayID)] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            return (screen, number.uint32Value)
        }
    }

    private var keyTarget: CGDirectDisplayID? {
        if let id = preferredKeyTarget?(), CGDisplayIsBuiltin(id) == 0, physicalIdentities[id] != nil { return id }
        let screens = screens
        let id: CGDirectDisplayID?
        if screens.count == 1 {
            id = screens.first?.1
        } else {
            let pointer = NSEvent.mouseLocation
            id = screens.first { $0.0.frame.contains(pointer) }?.1
        }
        return id.map { physicalScreen?($0) ?? $0 }.flatMap {
            CGDisplayIsBuiltin($0) == 0 && physicalIdentities[$0] != nil ? $0 : nil
        }
    }

    func brightness(on id: CGDirectDisplayID) -> Double? {
        let requested = requestedBrightness?.id == id ? requestedBrightness?.fraction : nil
        guard let level = requested ?? confirmedBrightness(on: id) else { return nil }
        guard let queued, queued.id == id else { return level }
        return min(1, max(0, queued.level ?? level + queued.step))
    }

    private func confirmedBrightness(on id: CGDirectDisplayID) -> Double? {
        guard physicalIdentities[id] != nil else { return nil }
        let software = dimming[id] ?? 1
        guard let hardware = displays[id]?.level.fraction else { return software }
        guard combined(on: id) else { return hardware }
        let threshold = Self.minimumHardwareFraction
        return software < 1 ? threshold * software : threshold + (1 - threshold) * hardware
    }

    func hasHardware(on id: CGDirectDisplayID) -> Bool { displays[id] != nil }

    func combined(on id: CGDirectDisplayID) -> Bool {
        guard CGDisplayIsBuiltin(id) == 0, let key = physicalIdentities[id] else { return false }
        return (defaults.dictionary(forKey: Self.combinationKey)?[key] as? Bool) == true
    }

    func setCombined(_ enabled: Bool, on id: CGDirectDisplayID) {
        guard CGDisplayIsBuiltin(id) == 0, let key = physicalIdentities[id], displays[id] != nil else { return }
        var saved = defaults.dictionary(forKey: Self.combinationKey) as? [String: Bool] ?? [:]
        saved[key] = enabled
        defaults.set(saved, forKey: Self.combinationKey)
        if !enabled {
            dimming[id] = nil
            setPreference(1, identity: key, key: Self.dimKey)
            publish(id, fromKeyboard: false)
        }
        onChange?()
    }
    func volume(on id: CGDirectDisplayID) -> Double? {
        if queuedVolume?.id == id { return queuedVolume?.fraction }
        if requestedVolume?.id == id { return requestedVolume?.fraction }
        return volumeLevels[id]?.level.fraction
    }

    func start() {
        keys.recover()
        volumeKeys.recover()
        refresh(restore: true)
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        if !enabled, queued?.level == nil { queued = nil }
        if enabled, displays.isEmpty {
            refresh(restore: false)
            return
        }
        updateTimer()
        nextKeyboardCheck = .distantPast
        updateKeys()
        onChange?()
    }

    func refresh(restore: Bool) {
        let previousShading = dimming
        suspend()
        failed = false
        let mirrors = mirrorTargets
        let ids = connectedDisplays?() ?? Array(Set(screens.map { physicalScreen?($0.1) ?? $0.1 }))
        let identities = Dictionary(uniqueKeysWithValues: ids.compactMap { id -> (CGDirectDisplayID, String)? in
            let identity = mirrors.contains(id) ? PhysicalDisplay(id, includingMirrorTarget: true)
                : PhysicalDisplay.unique(id, among: ids)
            guard let identity else { return nil }
            return (id, identity.storageKey)
        })
        let saved = restore ? defaults.dictionary(forKey: Self.levelsKey) as? [String: Double] ?? [:] : [:]
        scan = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let observed = await backlight.scan(ids, mirrorTargets: mirrors)
            guard !Task.isCancelled else { return }
            var updated: [CGDirectDisplayID: ExternalBacklight] = [:]
            for display in observed {
                updated[display.id] = display
                guard CGDisplayIsBuiltin(display.id) == 0, shouldRestore?(display.id) != false,
                      let fraction = saved[display.identity], fraction.isFinite,
                      display.level.value(at: fraction) != display.level.value else { continue }
                do { updated[display.id] = try await backlight.change(display.id, to: fraction) }
                catch { failed = true }
                guard !Task.isCancelled else { return }
            }
            displays = updated
            physicalIdentities = identities.filter { CGDisplayIsBuiltin($0.key) == 0 || updated[$0.key] != nil }
            let savedDimming = defaults.dictionary(forKey: Self.dimKey) as? [String: Double] ?? [:]
            for (id, key) in physicalIdentities where CGDisplayIsBuiltin(id) == 0 && (displays[id] == nil || combined(on: id)) {
                let dim = previousShading[id] ?? (restore && shouldRestore?(id) != false ? savedDimming[key] : nil)
                if let dim, dim.isFinite, (0..<1).contains(dim) {
                    dimming[id] = dim
                    publish(id, fromKeyboard: false)
                }
            }
            updateTimer()
            updateKeys()
            onChange?()
            let savedVolumes = restore ? defaults.dictionary(forKey: Self.volumesKey) as? [String: Double] ?? [:] : [:]
            for observed in await backlight.volumes() {
                guard !Task.isCancelled else { return }
                if shouldRestore?(observed.id) != false, let saved = savedVolumes[observed.identity],
                   saved.isFinite, saved != observed.level.fraction {
                    let confirmed = try? await backlight.changeVolume(observed.id, to: saved)
                    guard !Task.isCancelled else { return }
                    volumeLevels[observed.id] = confirmed ?? observed
                } else {
                    volumeLevels[observed.id] = observed
                }
            }
            guard !Task.isCancelled else { return }
            scan = nil
            updateVolumeKeys()
            onChange?()
        }
    }

    func setLevel(_ level: Double, on id: CGDirectDisplayID) {
        guard level.isFinite, physicalIdentities[id] != nil else { return }
        queued = Adjustment(id: id, level: level)
        apply()
        onChange?()
    }

    func setVolume(_ fraction: Double, on id: CGDirectDisplayID, restore: Bool = false) {
        enqueueVolume(fraction, on: id, fromKeyboard: false, restore: restore)
    }

    func updateVolumeKeys() {
        let target = hardwareVolumeTarget?().flatMap { volumeLevels[$0] == nil ? nil : $0 }
        if target == nil {
            if activeVolumeTarget != nil { volumeKeys.stop() }
            activeVolumeTarget = nil
        } else if volumeKeys.start() {
            activeVolumeTarget = target
        }
    }

    private func adjustVolume(step: Double) {
        guard let id = activeVolumeTarget, hardwareVolumeTarget?() == id, let actual = volume(on: id) else { return }
        let base = queuedVolume?.id == id ? queuedVolume?.fraction
            : requestedVolume?.id == id ? requestedVolume?.fraction : nil
        let fraction = min(1, max(0, (base ?? actual) + step))
        onVolumeFeedback?(id, fraction)
        enqueueVolume(fraction, on: id, fromKeyboard: true, restore: false)
    }

    private func enqueueVolume(_ fraction: Double, on id: CGDirectDisplayID, fromKeyboard: Bool, restore: Bool) {
        guard fraction.isFinite, volumeLevels[id] != nil else { return }
        queuedVolume = (id, min(1, max(0, fraction)), fromKeyboard, restore)
        applyVolume()
        onChange?()
    }

    private func applyVolume() {
        guard volumeWrite == nil, let request = queuedVolume else { return }
        queuedVolume = nil
        let id = request.id
        guard let baseline = volumeLevels[id] else { return }
        if !request.restore {
            rememberOriginal(baseline.level.fraction, identity: baseline.identity, key: Self.originalVolumesKey)
        }
        requestedVolume = (id, request.fraction)
        volumeRevision &+= 1
        volumeWrite = Task {
            do {
                let confirmed = try await backlight.changeVolume(id, to: request.fraction)
                guard !Task.isCancelled else { return }
                volumeLevels[id] = confirmed
                setPreference(confirmed.level.fraction, identity: confirmed.identity, key: Self.volumesKey)
                if request.restore { setPreference(nil, identity: confirmed.identity, key: Self.originalVolumesKey) }
                if request.fromKeyboard && queuedVolume == nil {
                    onVolumeFeedback?(id, confirmed.level.fraction)
                }
            } catch {
                guard !Task.isCancelled else { return }
                volumeLevels.removeValue(forKey: id)
                updateVolumeKeys()
            }
            requestedVolume = nil
            volumeWrite = nil
            onChange?()
            applyVolume()
        }
    }

    func canRestore(on id: CGDirectDisplayID) -> Bool {
        guard let key = physicalIdentities[id] else { return false }
        return preference(identity: key, key: Self.originalLevelsKey) != nil
            || preference(identity: key, key: Self.originalVolumesKey) != nil
    }

    func restore(on id: CGDirectDisplayID) {
        guard let key = physicalIdentities[id] else { return }
        if let original = preference(identity: key, key: Self.originalLevelsKey) {
            queued = Adjustment(id: id, level: original, restore: true)
            apply()
        }
        if let original = preference(identity: key, key: Self.originalVolumesKey) {
            setVolume(original, on: id, restore: true)
        }
    }

    func suspend() {
        scan?.cancel()
        scan = nil
        poll?.cancel()
        poll = nil
        write?.cancel()
        write = nil
        requestedBrightness = nil
        volumeWrite?.cancel()
        volumeWrite = nil
        requestedVolume = nil
        queuedVolume = nil
        activeVolumeTarget = nil
        volumeKeys.stop()
        queued = nil
        displays.removeAll()
        volumeLevels.removeAll()
        physicalIdentities.removeAll()
        dimming.removeAll()
        onReset?()
        keys.stop()
        keysActive = false
        lastKeyTarget = nil
        nextKeyboardCheck = .distantPast
        lastLevelRead = .distantPast
        lastAudioPoll = .distantPast
        timer?.invalidate()
        timer = nil
        onChange?()
    }

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        let multipleScreens = NSScreen.screens.count > 1
        let timer = Timer(timeInterval: multipleScreens ? 0.25 : 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, multipleScreens || Date() >= self.nextKeyboardCheck { self.updateKeys() }
                self?.readLevels()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private var mirrorTargets: Set<CGDirectDisplayID> {
        if let target = ownedMirrorTarget?() { return [target] }
        return []
    }

    func refreshKeyTarget() { updateKeys() }

    func repositionShading() {
        for id in dimming.keys { publish(id, fromKeyboard: false) }
    }

    func canRecoverBlackout(on id: CGDirectDisplayID) -> Bool {
        keysActive && lastKeyTarget == id
    }

    private func readLevels() {
        let now = Date()
        guard scan == nil, poll == nil, write == nil, volumeWrite == nil else { return }
        if now.timeIntervalSince(lastAudioPoll) >= 0.95 {
            lastAudioPoll = now
            onPoll?()
        }
        let interactive = displayControlsVisible?() == true || activeVolumeTarget != nil
        guard now.timeIntervalSince(lastLevelRead) >= (interactive ? 0.95 : 8) else { return }
        lastLevelRead = now
        guard !displays.isEmpty || !volumeLevels.isEmpty else { return }
        let ids = Array(displays.keys)
        let volumes = Array(volumeLevels.keys)
        let mirrors = mirrorTargets
        let brightnessRevision = brightnessRevision
        let volumeRevision = volumeRevision
        poll = Task {
            let observed = await backlight.readLevels(brightness: ids, volume: volumes, mirrorTargets: mirrors)
            guard !Task.isCancelled else { return }
            poll = nil
            var changed = false
            for display in observed.brightness where self.brightnessRevision == brightnessRevision
                && write == nil && displays[display.id]?.level != display.level {
                displays[display.id] = display
                if CGDisplayIsBuiltin(display.id) == 0 {
                    setPreference(display.level.fraction, identity: display.identity, key: Self.levelsKey)
                }
                publish(display.id, fromKeyboard: false)
                changed = true
            }
            for display in observed.volume where self.volumeRevision == volumeRevision
                && volumeWrite == nil && volumeLevels[display.id]?.level != display.level {
                volumeLevels[display.id] = display
                setPreference(display.level.fraction, identity: display.identity, key: Self.volumesKey)
                changed = true
            }
            if changed { onChange?() }
        }
    }

    private func updateKeys() {
        let target = enabled ? keyTarget : nil
        let now = Date()
        guard target != lastKeyTarget || now >= nextKeyboardCheck else { return }
        let oldTarget = lastKeyTarget
        let changedTarget = target != oldTarget
        lastKeyTarget = target
        nextKeyboardCheck = now.addingTimeInterval(2)
        let wasActive = keysActive
        if target != nil {
            keysActive = keys.start(includeFunctionKeys: usesClamshellFunctionKeys)
        }
        else if wasActive || changedTarget { keys.stop(); keysActive = false }
        if changedTarget || wasActive != keysActive {
            if let oldTarget, oldTarget != target { publish(oldTarget, fromKeyboard: false) }
            if let target { publish(target, fromKeyboard: false) }
            onChange?()
        }
    }

    private var usesClamshellFunctionKeys: Bool {
        guard !defaults.bool(forKey: "com.apple.keyboard.fnState"),
              !screens.contains(where: { CGDisplayIsBuiltin($0.1) != 0 }) else { return false }
        let power = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard power != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(power) }
        return IORegistryEntryCreateCFProperty(power, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool == true
    }

    private func adjust(step: Double) {
        guard enabled, let target = keyTarget else { return }
        var adjustment = queued?.id == target ? queued ?? Adjustment(id: target) : Adjustment(id: target)
        if let level = adjustment.level { adjustment.level = min(1, max(0, level + step)) }
        else { adjustment.step = min(1, max(-1, adjustment.step + step)) }
        adjustment.fromKeyboard = true
        queued = adjustment
        if let desired = brightness(on: target), hasHardware(on: target) {
            onPending?(target, desired)
        }
        apply()
        onChange?()
    }

    private func apply() {
        guard write == nil, let adjustment = queued else { return }
        queued = nil
        let id = adjustment.id
        guard let current = confirmedBrightness(on: id), let identity = physicalIdentities[id],
              PhysicalDisplay(id, includingMirrorTarget: mirrorTargets.contains(id))?.storageKey == identity else { return }
        let desired = min(1, max(0, adjustment.level ?? current + adjustment.step))
        let threshold = Self.minimumHardwareFraction
        let hardware = displays[id] != nil
        let usesCombination = hardware && combined(on: id)
        let desiredHardware = usesCombination && !adjustment.restore ? max(0, (desired - threshold) / (1 - threshold)) : desired
        let desiredSoftware = hardware ? (usesCombination && !adjustment.restore ? min(1, desired / threshold) : 1) : desired
        requestedBrightness = (id, desired)
        brightnessRevision &+= 1
        if !adjustment.restore {
            rememberOriginal(displays[id]?.level.fraction ?? (dimming[id] ?? 1), identity: identity, key: Self.originalLevelsKey)
        }
        write = Task {
            do {
                let hardwareStep = adjustment.level == nil && !usesCombination ? adjustment.step : 0
                let result = hardware ? try await backlight.change(
                    id, to: hardwareStep == 0 ? desiredHardware : nil, step: hardwareStep
                ) : nil
                guard !Task.isCancelled else { return }
                if let result {
                    displays[id] = result
                    setPreference(result.level.fraction, identity: result.identity, key: Self.levelsKey)
                }
                dimming[id] = desiredSoftware
                setPreference(desiredSoftware, identity: identity, key: Self.dimKey)
                if adjustment.restore { setPreference(nil, identity: identity, key: Self.originalLevelsKey) }
                failed = false
                publish(id, fromKeyboard: adjustment.fromKeyboard && queued?.id != id)
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                keys.stop()
                keysActive = false
                displays.removeValue(forKey: id)
            }
            requestedBrightness = nil
            write = nil
            onChange?()
            apply()
        }
    }

    private func publish(_ id: CGDirectDisplayID, fromKeyboard: Bool) {
        if let level = confirmedBrightness(on: id) { onApplied?(id, level, 1 - (dimming[id] ?? 1), fromKeyboard) }
    }

    private func preference(identity: String, key: String) -> Double? {
        defaults.dictionary(forKey: key)?[identity] as? Double
    }

    private func setPreference(_ value: Double?, identity: String, key: String) {
        var values = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        values[identity] = value
        defaults.set(values, forKey: key)
    }

    private func rememberOriginal(_ value: Double, identity: String, key: String) {
        if preference(identity: identity, key: key) == nil { setPreference(value, identity: identity, key: key) }
    }
}

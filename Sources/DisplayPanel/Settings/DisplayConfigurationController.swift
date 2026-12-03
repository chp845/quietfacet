import AppKit
import DisplayControl
import QuartzCore

@MainActor
final class DisplayConfigurationController: NSObject {
    struct Device {
        let id: CGDirectDisplayID
        let name: String
        let isBuiltIn: Bool
        let identity: PhysicalDisplay?
        let rate: Double?
    }

    struct Settings: Codable {
        var mode: DisplayModeValue?
        var prefersHiDPI: Bool?
        var connectionKey: String?
        var format: DisplayLinkFormat?
        var profile: DisplayICCSelection?
        var softwareVolume: Double?
        var allowForcedHDR = false
        var automaticRestore = true
    }

    private struct Preview: Codable {
        let identity: PhysicalDisplay
        let originalMode: DisplayModeValue
        let originalFormat: DisplayLinkFormat?
        let mode: DisplayModeValue?
        let format: DisplayLinkFormat?
        let prefersHiDPI: Bool?
    }

    enum Status { case ready, unavailable, failed, awaitingConfirmation }

    private let store: UserDefaults
    private let previewURL: URL
    private let link = DisplayLinkModes()
    private let connectionTiming = DisplayConnectionTiming()
    private let hiDPIMirror: DellHiDPIMirror
    private var configurations: [String: Settings]
    private var originals: [String: Settings]
    private var preview: Preview?
    private var previewOriginalMode: CGDisplayMode?
    private var recovery: [String: Preview]
    private var previewTimeout: Task<Void, Never>?
    private var restoreTask: Task<Void, Never>?
    private var profileLoadTask: Task<Void, Never>?
    private(set) var detailsVisible = false
    private(set) var profilesLoaded = false
    private var profilesNeedReload = false
    private var pendingRestore: Set<PhysicalDisplay> = []
    private var online: Set<PhysicalDisplay> = []
    private var sampler: CADisplayLink?
    private var sampledDisplay: CGDirectDisplayID?
    private var frameRates: [Double] = []
    private var lastSampleUpdate = Date.distantPast
    private var selectedConnectionRate: Double?
    private(set) var estimatedRate: Double?
    private(set) var devices: [Device] = []
    private(set) var selectedID: CGDirectDisplayID?
    private(set) var activeMode: DisplayModeValue?
    private(set) var availableModes: [DisplayModeValue] = []
    private(set) var currentICC: DisplayICCDevice?
    private var profiles: [DisplayICCProfile] = []
    private(set) var currentLink: DisplayLinkSnapshot?
    private(set) var status: Status = .ready
    var onChange: (() -> Void)?
    var onEstimate: (() -> Void)?
    var onProfilesChange: (() -> Void)?
    var canWrite = false

    private static let savedKey = "QuietFacet.DisplayConfigurations"
    private static let originalsKey = "QuietFacet.DisplayConfigurationOriginals"

    init(store: UserDefaults = .standard,
         previewURL: URL = DisplayStorage.directory.appending(path: "UnconfirmedDisplayMode.json"),
         virtualDisplayExecutable: URL? = Bundle.main.executableURL) {
        self.store = store
        self.previewURL = previewURL
        hiDPIMirror = DellHiDPIMirror(executable: virtualDisplayExecutable)
        configurations = Self.load([String: Settings].self, from: store, key: Self.savedKey) ?? [:]
        originals = Self.load([String: Settings].self, from: store, key: Self.originalsKey) ?? [:]
        recovery = (try? Data(contentsOf: previewURL))
            .flatMap { try? JSONDecoder().decode([String: Preview].self, from: $0) } ?? [:]
        super.init()
    }

    var selected: Device? { devices.first { $0.id == selectedID } }
    var currentRate: Double? {
        guard let mode = activeMode, mode.refreshRate > 0 else { return nil }
        return selectedConnectionRate ?? mode.refreshRate
    }
    var settings: Settings { selected?.identity.flatMap { configurations[$0.storageKey] } ?? Settings() }
    var ownedMirrorTarget: CGDirectDisplayID? { hiDPIMirror.targetID }

    var selectableProfiles: [DisplayICCProfile] {
        guard case let .profile(url)? = currentICC?.selection, !DisplayICCProfiles.isVirtualDisplayProfile(url) else {
            return profiles
        }
        if let index = profiles.firstIndex(where: { $0.url == url || $0.equivalentURLs.contains(url) }) {
            guard profiles[index].url != url else { return profiles }
            var current = profiles
            current[index] = DisplayICCProfile(name: profiles[index].name, url: url)
            return current
        }
        let active = DisplayICCProfile(name: url.deletingPathExtension().lastPathComponent, url: url)
        return [active] + profiles
    }

    func presentationScreen(for display: CGDirectDisplayID) -> CGDirectDisplayID {
        hiDPIMirror.owns(display) ? hiDPIMirror.sourceID ?? display : display
    }

    func physicalScreen(for display: CGDirectDisplayID) -> CGDirectDisplayID {
        display == hiDPIMirror.sourceID ? hiDPIMirror.targetID ?? display : display
    }
    var canChangeMode: Bool {
        guard canWrite, let selected, selected.identity != nil else { return false }
        return CGDisplayIsInMirrorSet(selected.id) == 0 || hiDPIMirror.owns(selected.id)
    }
    var showsHiDPIControl: Bool { selected?.isBuiltIn == false }
    var prefersHiDPI: Bool {
        guard showsHiDPIControl else { return activeMode?.hiDPI ?? false }
        if let preview, preview.identity == selected?.identity, let preference = preview.prefersHiDPI { return preference }
        let saved = settings
        return saved.prefersHiDPI ?? saved.mode?.hiDPI ?? activeMode?.hiDPI ?? false
    }
    var resolutionChoices: [DisplayModeValue] {
        guard let activeMode else { return [] }
        return DisplayModes.resolutionChoices(for: activeMode, in: availableModes, prefersHiDPI: prefersHiDPI)
    }
    var refreshRateChoices: [DisplayModeValue] {
        guard let activeMode else { return [] }
        return DisplayModes.refreshRateChoices(for: activeMode, in: availableModes, prefersHiDPI: prefersHiDPI,
                                               includesOtherResolutions: showsHiDPIControl)
    }

    func scaledOutput(for mode: DisplayModeValue) -> DisplayModeValue? {
        selectedID.flatMap { hiDPIMirror.scaledOutput(for: mode, on: $0) }
    }
    var canRestore: Bool { selected?.identity.flatMap { originals[$0.storageKey] } != nil }
    var awaitingConfirmation: Bool { status == .awaitingConfirmation }
    var canToggleForcedHDR: Bool {
        guard canChangeMode, !awaitingConfirmation, let currentLink else { return false }
        return settings.allowForcedHDR || currentLink.hasForcedHDR
    }

    func refresh(wake: Bool = false) {
        if !hiDPIMirror.verify() {
            _ = hiDPIMirror.stop(restoreOriginal: false)
        }
        hiDPIMirror.refreshNativeReadback()
        var displayScreens = NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, String)? in
            guard let id = Self.displayID(screen), id != hiDPIMirror.sourceID else { return nil }
            return (id, screen.localizedName)
        }
        if let target = hiDPIMirror.targetID, hiDPIMirror.owns(target), !displayScreens.contains(where: { $0.0 == target }) {
            displayScreens.append((target, devices.first(where: { $0.id == target })?.name ?? "DELL P2419H"))
        }
        let ids = displayScreens.map(\.0)
        devices = displayScreens.map { id, name in
            let ownedMirror = hiDPIMirror.owns(id)
            let mode = mode(on: id)
            let rate = mode.flatMap { value in
                value.refreshRate > 0 ? (connectionTiming?.rate(on: id, includingMirrorTarget: ownedMirror) ?? value.refreshRate) : nil
            }
            return Device(id: id, name: name, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                          identity: ownedMirror ? PhysicalDisplay(id, includingMirrorTarget: true)
                              : PhysicalDisplay.unique(id, among: ids), rate: rate)
        }
        if !ids.contains(selectedID ?? 0) { selectedID = ids.first }
        let current = Set(devices.compactMap(\.identity))
        pendingRestore.formIntersection(current)
        pendingRestore.formUnion(wake ? current : current.subtracting(online))
        online = current
        readSelected()
        scheduleRestore()
    }

    private func scheduleRestore() {
        guard canWrite, !pendingRestore.isEmpty, preview == nil, restoreTask == nil else { return }
        restoreTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            restoreTask = nil
            guard preview == nil else { return }
            let arrivals = pendingRestore
            pendingRestore.removeAll()
            for device in devices where device.identity.map(arrivals.contains) == true {
                guard let identity = device.identity, recoverPendingPreview(for: identity, on: device.id) else { continue }
                applySaved(to: device)
            }
            readSelected()
        }
    }

    func select(_ id: CGDirectDisplayID) {
        guard selectedID != id, devices.contains(where: { $0.id == id }), !awaitingConfirmation else { return }
        stopSampling()
        selectedID = id
        status = .ready
        readSelected()
    }

    func select(on screen: NSScreen?) {
        guard let screen, let id = Self.displayID(screen) else { return }
        select(physicalScreen(for: id))
    }

    func setDetailsVisible(_ visible: Bool) {
        guard detailsVisible != visible else { return }
        detailsVisible = visible
        if visible {
            readSelected()
        } else {
            availableModes = []
            currentICC = nil
            currentLink = nil
            profileLoadTask?.cancel()
            profileLoadTask = nil
            profiles = []
            profilesLoaded = false
            profilesNeedReload = false
        }
    }

    func loadProfiles(reload: Bool = false) {
        guard detailsVisible else { return }
        if reload { profilesNeedReload = true }
        guard profileLoadTask == nil, !profilesLoaded || profilesNeedReload else { return }
        profilesNeedReload = false
        let scan = Task.detached(priority: .utility) { DisplayICCProfiles.installed() }
        profileLoadTask = Task { [weak self] in
            let installed = await scan.value
            guard !Task.isCancelled, let self else { return }
            profileLoadTask = nil
            profiles = installed
            profilesLoaded = true
            onProfilesChange?()
            if profilesNeedReload { loadProfiles() }
        }
    }

    func previewMode(_ mode: DisplayModeValue) { beginPreview(mode: mode, format: nil) }
    func previewFormat(_ format: DisplayLinkFormat) { beginPreview(mode: nil, format: format) }

    func setPrefersHiDPI(_ enabled: Bool) {
        guard canWrite, preview == nil, let device = selected, !device.isBuiltIn, let identity = device.identity,
              ownsDevice(device.id, identity: identity), canChangeMode,
              let activeMode, mode(on: device.id) == activeMode else {
            readSelected()
            return
        }
        if activeMode.hiDPI != enabled, let partner = DisplayModes.hiDPIPartner(of: activeMode, in: availableModes) {
            beginPreview(mode: partner, format: nil, prefersHiDPI: enabled)
        } else {
            updateSettings(device) { $0.prefersHiDPI = enabled }
            onChange?()
        }
    }

    func finishPreview(keep: Bool) {
        previewTimeout?.cancel()
        previewTimeout = nil
        guard let transaction = preview else { return }
        preview = nil
        defer { scheduleRestore() }
        let originalMode = previewOriginalMode
        previewOriginalMode = nil
        guard canWrite, let device = devices.first(where: { $0.identity == transaction.identity }),
              ownsDevice(device.id, identity: transaction.identity) else {
            status = .unavailable
            onChange?()
            return
        }
        if keep,
           transaction.mode.map({ mode(on: device.id) == $0 }) ?? true,
           !hiDPIMirror.owns(device.id) || hiDPIMirror.verify(),
           transaction.format.map({ linkSnapshot(on: device.id)?.current == $0 }) ?? true {
            updateOriginal(device) { value in
                if value.mode == nil { value.mode = transaction.originalMode }
                if value.format == nil { value.format = transaction.originalFormat }
            }
            updateSettings(device) { value in
                if !device.isBuiltIn {
                    value.prefersHiDPI = transaction.prefersHiDPI ?? value.prefersHiDPI
                        ?? value.mode?.hiDPI ?? transaction.originalMode.hiDPI
                }
                value.mode = mode(on: device.id)
                value.connectionKey = device.identity?.connectionKey
                value.format = linkSnapshot(on: device.id)?.current ?? value.format
            }
            status = removeRecovery(for: transaction.identity) ? .ready : .failed
        } else {
            if rollback(transaction, on: device.id, originalMode: originalMode) {
                status = removeRecovery(for: transaction.identity) ? .ready : .failed
            } else {
                status = .failed
            }
        }
        readSelected()
    }

    func setProfile(_ profile: DisplayICCSelection) {
        guard canWrite, !awaitingConfirmation, let device = selected, let identity = device.identity,
              ownsDevice(device.id, identity: identity), canChangeMode,
              let original = profileSnapshot(on: device.id) else {
            return
        }
        if profile == original.selection {
            // An explicit choice also updates what will be restored on reconnect.
            if settings.profile != profile { updateSettings(device) { $0.profile = profile } }
            status = .ready
            readSelected()
            return
        }
        updateOriginal(device) { if $0.profile == nil { $0.profile = original.selection } }
        if applyProfile(profile, on: device.id) {
            updateSettings(device) { $0.profile = profile }
            status = .ready
        } else {
            _ = applyProfile(original.selection, on: device.id)
            status = .failed
        }
        readSelected()
    }

    func setAutomaticRestore(_ enabled: Bool) {
        guard canWrite, let selected else { return }
        updateSettings(selected) { $0.automaticRestore = enabled }
        onChange?()
    }

    func saveSoftwareVolume(_ value: Double, previous: Double, for device: Device) {
        guard canWrite, let identity = device.identity, ownsDevice(device.id, identity: identity) else { return }
        updateOriginal(device) { if $0.softwareVolume == nil { $0.softwareVolume = previous } }
        updateSettings(device) { $0.softwareVolume = value }
    }

    func automaticRestore(on id: CGDirectDisplayID) -> Bool {
        guard let identity = devices.first(where: { $0.id == id })?.identity else { return false }
        return configurations[identity.storageKey]?.automaticRestore ?? true
    }

    func savedSoftwareVolume(for device: Device) -> Double? {
        guard let identity = device.identity, let saved = configurations[identity.storageKey],
              saved.automaticRestore else { return nil }
        return saved.softwareVolume
    }

    func setAllowForcedHDR(_ enabled: Bool) {
        guard canToggleForcedHDR, let selected, let identity = selected.identity,
              ownsDevice(selected.id, identity: identity), let snapshot = currentLink,
              !enabled || snapshot.hasForcedHDR else { return }
        if !enabled, snapshot.current.isHDR, !snapshot.supportsSystemHDR {
            let prior = selected.identity.flatMap { originals[$0.storageKey]?.format }
            let ordinary = prior.flatMap { snapshot.formats.contains($0) && !$0.isHDR ? $0 : nil }
                ?? snapshot.formats.first(where: { !$0.isHDR })
            guard let ordinary,
                  applyLinkFormat(ordinary, on: selected.id) else {
                status = .failed
                onChange?()
                return
            }
            updateSettings(selected) { $0.format = ordinary }
        }
        updateSettings(selected) { $0.allowForcedHDR = enabled }
        readSelected()
    }

    func restore(restoreSoftwareVolume: (Double) -> Bool) {
        guard canWrite, !awaitingConfirmation, let device = selected, let identity = device.identity,
              ownsDevice(device.id, identity: identity) else { return }
        updateSettings(device) { $0.automaticRestore = false }
        guard let saved = originals[identity.storageKey] else { return }
        let mode = saved.mode.map { switchMode($0, on: device.id) } ?? true
        let format = saved.format.map { applyLinkFormat($0, on: device.id) } ?? true
        let profile = saved.profile.map { applyProfile($0, on: device.id) } ?? true
        let audio = saved.softwareVolume.map(restoreSoftwareVolume) ?? true
        if mode && format && profile && audio {
            originals.removeValue(forKey: identity.storageKey)
            _ = save(originals, key: Self.originalsKey)
            status = .ready
        } else {
            status = .failed
        }
        readSelected()
    }

    func setSampling(_ visible: Bool) {
        guard visible, let id = selectedID, let activeMode, activeMode.refreshRate == 0,
              let screen = NSScreen.screens.first(where: { Self.displayID($0) == id }) else {
            stopSampling()
            return
        }
        guard sampledDisplay != id else { return }
        stopSampling()
        let link = screen.displayLink(target: self, selector: #selector(sample(_:)))
        link.add(to: .main, forMode: .common)
        sampledDisplay = id
        sampler = link
    }

    func stop() {
        restoreTask?.cancel()
        restoreTask = nil
        pendingRestore.removeAll()
        stopSampling()
        if preview != nil { finishPreview(keep: false) }
        hiDPIMirror.stop()
    }

    private func beginPreview(mode: DisplayModeValue?, format: DisplayLinkFormat?, prefersHiDPI: Bool? = nil) {
        guard canWrite, preview == nil, let device = selected, let identity = device.identity,
              ownsDevice(device.id, identity: identity), canChangeMode else {
            status = .unavailable
            onChange?()
            return
        }
        if recovery[recoveryKey(identity)] != nil {
            guard recoverPendingPreview(for: identity, on: device.id) else {
                onChange?()
                return
            }
            availableModes = hiDPIMirror.available(device.id)
        }
        guard ownsDevice(device.id, identity: identity), canChangeMode,
              let originalMode = self.mode(on: device.id),
              mode == nil || hiDPIMirror.owns(device.id) || DisplayModes.offers(originalMode, on: device.id) else {
            status = .unavailable
            onChange?()
            return
        }
        let ownedMirror = hiDPIMirror.owns(device.id)
        let originalLink = linkSnapshot(on: device.id)
        guard mode.map({ availableModes.contains($0) && $0 != originalMode }) ?? true,
              format.map({ candidate in
                  originalLink?.formats.contains(candidate) == true && candidate != originalLink?.current
                      && (!candidate.isHDR || originalLink?.supportsSystemHDR == true || settings.allowForcedHDR)
              }) ?? true else { return }
        let transaction = Preview(identity: identity, originalMode: originalMode, originalFormat: originalLink?.current,
                                  mode: mode, format: format, prefersHiDPI: prefersHiDPI)
        let key = recoveryKey(identity)
        recovery[key] = transaction
        guard saveRecovery() else {
            recovery.removeValue(forKey: key)
            status = .failed
            onChange?()
            return
        }
        preview = transaction
        let rawMode = mode == nil || ownedMirror ? nil : CGDisplayCopyDisplayMode(device.id)
        previewOriginalMode = rawMode.map(DisplayModeValue.init) == originalMode ? rawMode : nil
        status = .awaitingConfirmation
        previewTimeout = Task {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            finishPreview(keep: false)
        }
        let changedMode = mode.map { switchMode($0, on: device.id) } ?? true
        let changedFormat = format.map { applyLinkFormat($0, on: device.id) } ?? true
        guard changedMode && changedFormat else {
            finishPreview(keep: false)
            status = .failed
            onChange?()
            return
        }
        if mode != nil, let prior = originalLink?.current, let current = linkSnapshot(on: device.id),
           prior != current.current, current.formats.contains(prior) {
            _ = applyLinkFormat(prior, on: device.id)
        }
        readSelected()
    }

    private func rollback(_ transaction: Preview, on id: CGDirectDisplayID,
                          originalMode: CGDisplayMode? = nil) -> Bool {
        guard ownsDevice(id, identity: transaction.identity),
              CGDisplayIsInMirrorSet(id) == 0 || hiDPIMirror.owns(id) else { return false }
        let mode = self.mode(on: id) == transaction.originalMode
            || switchMode(transaction.originalMode, on: id, rawMode: originalMode)
        let format = transaction.originalFormat.map { applyLinkFormat($0, on: id) } ?? true
        return mode && format
    }

    private func recoverPendingPreview(for identity: PhysicalDisplay, on id: CGDirectDisplayID) -> Bool {
        guard let transaction = recovery[recoveryKey(identity)] else { return true }
        guard rollback(transaction, on: id), removeRecovery(for: identity) else {
            status = .failed
            return false
        }
        status = .ready
        return true
    }

    private func applySaved(to device: Device) {
        guard let identity = device.identity, let saved = configurations[identity.storageKey], saved.automaticRestore else {
            return
        }
        let previous = mode(on: device.id)
        let previousLink = linkSnapshot(on: device.id)
        let automaticFormat = saved.format.map { !$0.isHDR || previousLink?.supportsSystemHDR == true } ?? true
        let restorableMode = saved.mode.flatMap { savedMode -> DisplayModeValue? in
            guard automaticFormat, !device.isBuiltIn || saved.connectionKey == identity.connectionKey else { return nil }
            let available = hiDPIMirror.available(device.id)
            if device.isBuiltIn, let previous, previous.hiDPI != savedMode.hiDPI {
                return DisplayModes.hiDPIPartner(of: savedMode, in: available)
            }
            return available.contains(savedMode) ? savedMode : nil
        }
        if let mode = restorableMode {
            let changed = previous == mode || switchMode(mode, on: device.id)
            let restored = changed && (saved.format.map { format in
                if (hiDPIMirror.owns(device.id) || saved.connectionKey != identity.connectionKey),
                   linkSnapshot(on: device.id)?.formats.contains(format) != true {
                    return true
                }
                return applyLinkFormat(format, on: device.id)
            } ?? true)
            if !restored {
                if let previous { _ = switchMode(previous, on: device.id) }
                if let previousFormat = previousLink?.current { _ = applyLinkFormat(previousFormat, on: device.id) }
                status = .unavailable
            }
        } else if saved.mode != nil {
            status = .unavailable
        }
        if let profile = saved.profile, !applyProfile(profile, on: device.id) { status = .unavailable }
    }

    private func switchMode(_ requested: DisplayModeValue, on id: CGDirectDisplayID,
                            rawMode: CGDisplayMode? = nil) -> Bool {
        let previous = mode(on: id)
        let companions = devices.compactMap { device -> (CGDirectDisplayID, PhysicalDisplay, DisplayModeValue, CGDisplayMode?)? in
            guard device.id != id, let identity = device.identity, ownsDevice(device.id, identity: identity),
                  let value = mode(on: device.id) else { return nil }
            let raw = hiDPIMirror.owns(device.id) ? nil : CGDisplayCopyDisplayMode(device.id)
            return (device.id, identity, value, raw)
        }
        let changed = (!hiDPIMirror.owns(id) && rawMode.map { DisplayModes.restore($0, on: id) } == true)
            || hiDPIMirror.switchTo(requested, on: id)
        func restoreCompanions() -> Bool {
            var intact = true
            for (other, identity, value, raw) in companions where ownsDevice(other, identity: identity) && mode(on: other) != value {
                let restored = raw.map { DisplayModes.restore($0, on: other) } ?? hiDPIMirror.switchTo(value, on: other)
                intact = intact && restored
            }
            return intact
        }
        let companionsIntact = restoreCompanions()
        if changed && companionsIntact && mode(on: id) == requested { return true }
        if let previous, mode(on: id) != previous { _ = hiDPIMirror.switchTo(previous, on: id) }
        _ = restoreCompanions()
        return false
    }

    private func readSelected() {
        let ownedMirror = selectedID.map { hiDPIMirror.owns($0) } == true
        activeMode = selectedID.flatMap { mode(on: $0) }
        selectedConnectionRate = (activeMode?.refreshRate ?? 0) > 0
            ? selectedID.flatMap { connectionTiming?.rate(on: $0, includingMirrorTarget: ownedMirror) } : nil
        if detailsVisible {
            availableModes = selectedID.map { hiDPIMirror.available($0) } ?? []
            if ownedMirror, let selectedID {
                let color = hiDPIMirror.color(.read, on: selectedID)
                currentICC = color?.profile
                currentLink = color?.link
            } else {
                currentICC = selectedID.flatMap(DisplayICCProfiles.current)
                currentLink = selectedID.flatMap { link?.snapshot($0) }
            }
        }
        onChange?()
    }

    private func linkSnapshot(on id: CGDirectDisplayID) -> DisplayLinkSnapshot? {
        hiDPIMirror.owns(id) ? hiDPIMirror.color(.read, on: id)?.link : link?.snapshot(id)
    }

    private func applyLinkFormat(_ format: DisplayLinkFormat, on id: CGDirectDisplayID) -> Bool {
        if hiDPIMirror.owns(id) { return hiDPIMirror.color(.linkFormat(format), on: id)?.link?.current == format }
        return link?.set(format, on: id) == true
    }

    private func profileSnapshot(on id: CGDirectDisplayID) -> DisplayICCDevice? {
        hiDPIMirror.owns(id) ? hiDPIMirror.color(.read, on: id)?.profile : DisplayICCProfiles.current(id)
    }

    private func applyProfile(_ profile: DisplayICCSelection, on id: CGDirectDisplayID) -> Bool {
        if hiDPIMirror.owns(id) { return hiDPIMirror.color(.profile(profile), on: id)?.profile?.selection == profile }
        return DisplayICCProfiles.set(profile, on: id)
    }

    private func mode(on id: CGDirectDisplayID) -> DisplayModeValue? {
        hiDPIMirror.owns(id) ? hiDPIMirror.current(id) : hiDPIMirror.currentNative(id)
    }

    private func ownsDevice(_ id: CGDirectDisplayID, identity: PhysicalDisplay) -> Bool {
        PhysicalDisplay(id, includingMirrorTarget: hiDPIMirror.owns(id)) == identity
    }

    private func stopSampling() {
        sampler?.invalidate()
        sampler = nil
        sampledDisplay = nil
        frameRates.removeAll()
        estimatedRate = nil
        lastSampleUpdate = .distantPast
    }

    @objc private func sample(_ link: CADisplayLink) {
        let duration = link.targetTimestamp - link.timestamp
        guard duration.isFinite, (0.001...1).contains(duration) else { return }
        frameRates.append(1 / duration)
        let now = Date()
        guard frameRates.count >= 8, now.timeIntervalSince(lastSampleUpdate) >= 0.8 else { return }
        let values = frameRates.sorted()
        estimatedRate = values[values.count / 2]
        frameRates.removeAll(keepingCapacity: true)
        lastSampleUpdate = now
        onEstimate?()
    }

    private func updateSettings(_ device: Device, _ change: (inout Settings) -> Void) {
        guard let key = device.identity?.storageKey else { return }
        change(&configurations[key, default: Settings()])
        _ = save(configurations, key: Self.savedKey)
    }

    private func updateOriginal(_ device: Device, _ change: (inout Settings) -> Void) {
        guard let key = device.identity?.storageKey else { return }
        change(&originals[key, default: Settings()])
        _ = save(originals, key: Self.originalsKey)
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func load<T: Decodable>(_ type: T.Type, from store: UserDefaults, key: String) -> T? {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func save<T: Encodable>(_ value: T?, key: String) -> Bool {
        guard let value else { store.removeObject(forKey: key); return true }
        guard let data = try? JSONEncoder().encode(value) else { return false }
        store.set(data, forKey: key)
        return true
    }

    private func recoveryKey(_ identity: PhysicalDisplay) -> String {
        "\(identity.storageKey)/\(identity.connectionKey)"
    }

    private func removeRecovery(for identity: PhysicalDisplay) -> Bool {
        let key = recoveryKey(identity)
        let original = recovery.removeValue(forKey: key)
        if saveRecovery() { return true }
        recovery[key] = original
        return false
    }

    private func saveRecovery() -> Bool {
        do {
            if !recovery.isEmpty {
                try FileManager.default.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(recovery).write(to: previewURL, options: .atomic)
            } else if FileManager.default.fileExists(atPath: previewURL.path) {
                try FileManager.default.removeItem(at: previewURL)
            }
            return true
        } catch {
            return false
        }
    }
}

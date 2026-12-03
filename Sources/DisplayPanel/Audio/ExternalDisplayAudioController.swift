import AppKit
import AudioTransport
import CoreAudio
import os

@MainActor
final class ExternalDisplayAudioController {
    enum State: Equatable {
        case off, componentRequired, starting, waitingForDisplay
        case chooseDisplay, standby, ready, active, failed
    }

    private enum Key {
        static let enabled = "QuietFacet.ExternalDisplayAudio.enabled"
        static let display = "QuietFacet.ExternalDisplayAudio.displayUID"
        static let selectOutput = "QuietFacet.ExternalDisplayAudio.selectOutput"
    }

    private let logger = Logger(subsystem: "local.quietfacet.QuietFacet", category: "ExternalDisplayAudio")
    private let defaults: UserDefaults
    private let audio = DisplayAudioSystem()
    private let selectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyPlugInList, kAudioHardwarePropertyServiceRestarted,
    ]
    private let verification = CommandLine.arguments.contains("--verify-external-audio")
    private var listener: AudioObjectPropertyListenerBlock?
    private var observedStreams: Set<AudioObjectID> = []
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var observedVolumeControl: AudioObjectID?
    var onVolumeChange: (() -> Void)?
    private var pending: Task<Void, Never>?
    private var meter: Timer?
    private var relay: DisplayAudioRelay?
    private var previousOutput: String?
    private var previousEffects: String?
    private var hasSession = false
    private var announcedPlugin: AudioObjectID?
    private var publicationRetries = 0
    private var displayRetries = 0
    private var lastFallback: String?
    private var selectOutput: Bool
    private var isSleeping = false
    private var activeVirtualID: AudioObjectID?
    private(set) var displayName: String?
    private(set) var virtualOutputName: String?
    var hasLegacyOutputName: Bool {
        virtualOutputName.map { $0 != ExternalAudioConfiguration.virtualOutputName } ?? false
    }
    private var volumeDisplayName: String?
    private var hasStarted = false

    func softwareVolume(for displayName: String) -> Double? {
        softwareVolumeControl(for: displayName).flatMap(readSoftwareVolume)
    }

    private func observeVolume() {
        let control = virtualVolumeControl()
        guard control != observedVolumeControl else { return }
        removeVolumeObserver()
        guard let control else { return }
        let callback: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.onVolumeChange?() }
        }
        var address = DisplayAudioSystem.address(kAudioLevelControlPropertyScalarValue)
        guard AudioObjectAddPropertyListenerBlock(control, &address, .main, callback) == noErr else { return }
        observedVolumeControl = control
        volumeListener = callback
    }

    private func removeVolumeObserver() {
        if let observedVolumeControl, let volumeListener {
            var address = DisplayAudioSystem.address(kAudioLevelControlPropertyScalarValue)
            AudioObjectRemovePropertyListenerBlock(observedVolumeControl, &address, .main, volumeListener)
        }
        observedVolumeControl = nil
        volumeListener = nil
    }

    @discardableResult
    func setSoftwareVolume(_ value: Double, for displayName: String) -> Bool {
        guard value.isFinite, let control = softwareVolumeControl(for: displayName) else { return false }
        var scalar = Float32(min(1, max(0, value)))
        var address = DisplayAudioSystem.address(kAudioLevelControlPropertyScalarValue)
        let requested = scalar
        return AudioObjectSetPropertyData(control, &address, 0, nil, 4, &scalar) == noErr
            && readSoftwareVolume(control).map { abs($0 - Double(requested)) < 0.01 } == true
    }

    private func readSoftwareVolume(_ control: AudioObjectID) -> Double? {
        var address = DisplayAudioSystem.address(kAudioLevelControlPropertyScalarValue)
        var value: Float32 = 0
        var size: UInt32 = 4
        guard AudioObjectGetPropertyData(control, &address, 0, nil, &size, &value) == noErr,
              value.isFinite, (0...1).contains(value) else { return nil }
        return Double(value)
    }

    private func softwareVolumeControl(for displayName: String) -> AudioObjectID? {
        guard displayName == volumeDisplayName else { return nil }
        return virtualVolumeControl()
    }

    private func virtualVolumeControl() -> AudioObjectID? {
        guard enabled, let activeVirtualID else { return nil }
        var address = DisplayAudioSystem.address(kAudioObjectPropertyControlList)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(activeVirtualID, &address, 0, nil, &bytes) == noErr,
              (4...128).contains(bytes), bytes % 4 == 0 else { return nil }
        var controls = [AudioObjectID](repeating: 0, count: Int(bytes / 4))
        let status = controls.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(activeVirtualID, &address, 0, nil, &bytes, $0.baseAddress!)
        }
        guard status == noErr else { return nil }
        return controls.first {
            var kind = DisplayAudioSystem.address(kAudioObjectPropertyClass)
            var classID: AudioClassID = 0
            var size: UInt32 = 4
            return AudioObjectGetPropertyData($0, &kind, 0, nil, &size, &classID) == noErr
                && classID == kAudioVolumeControlClassID
        }
    }

    var onChange: (() -> Void)?
    private(set) var enabled: Bool
    private(set) var state: State = .off {
        didSet {
            guard oldValue != state else { return }
            logger.notice("State: \(String(describing: self.state), privacy: .public)")
            onChange?()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Key.enabled)
        selectOutput = defaults.object(forKey: Key.selectOutput) as? Bool ?? true
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.displayRetries = 0
                self?.scheduleRefresh()
            }
        }
        self.listener = listener
        for selector in selectors {
            var address = DisplayAudioSystem.address(selector)
            let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                              &address, .main, listener)
            if status != noErr {
                logger.error("Could not observe Core Audio selector \(selector): \(status)")
            }
        }
        refresh()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Key.enabled)
        pending?.cancel()
        if value {
            setSelectionIntent(true)
            lastFallback = nil
            displayRetries = 0
        }
        refresh()
        onChange?()
    }

    private func observeStreamFormats(_ streams: Set<AudioObjectID>) {
        guard let listener else { return }
        var address = DisplayAudioSystem.address(kAudioStreamPropertyVirtualFormat)
        for id in observedStreams.subtracting(streams) {
            AudioObjectRemovePropertyListenerBlock(id, &address, .main, listener)
            observedStreams.remove(id)
        }
        for id in streams.subtracting(observedStreams) {
            if AudioObjectAddPropertyListenerBlock(id, &address, .main, listener) == noErr {
                observedStreams.insert(id)
            }
        }
    }

    func refresh() {
        guard hasStarted else { return }
        guard enabled else {
            observeStreamFormats([])
            relinquish()
            hasSession = false
            previousOutput = nil
            previousEffects = nil
            lastFallback = nil
            state = .off
            return
        }
        guard !isSleeping else { return }
        guard let plugin = audio.plugin, audio.supportsTransfer(plugin) else {
            relinquish()
            state = .componentRequired
            return
        }

        let devices = audio.devices
        let displays = devices.filter(audio.hasDisplayTransport)
        observeStreamFormats(Set(displays.flatMap { (try? $0.streams.map(\.id)) ?? [] }))
        let candidates = displays.filter(DisplayAudioRelay.supports)
        let targetUID = defaults.string(forKey: Key.display)
        let candidateUIDs = candidates.compactMap { try? $0.uid }
        let selectedUID = ExternalAudioConfiguration.targetUID(candidates: candidateUIDs, systemOutput: audio.outputUID, saved: targetUID)
        guard let uid = selectedUID, let display = audio.device(uid, in: candidates) else {
            if relay != nil || announcedPlugin != nil {
                relinquish(preferPhysicalOutput: true)
                lastFallback = audio.outputUID
                logger.notice("Display disconnected; fallback: \(self.lastFallback ?? "none", privacy: .public)")
            }
            state = candidateUIDs.count > 1 ? .chooseDisplay : .waitingForDisplay
            // DisplayPort can enumerate before its audio stream format is available.
            if !displays.isEmpty && candidates.isEmpty && displayRetries < 15 {
                displayRetries += 1
                scheduleRefresh()
            }
            return
        }

        displayRetries = 0
        if !hasSession {
            hasSession = true
            previousOutput = audio.outputUID
            previousEffects = audio.effectsUID
        }

        let name = try? display.name
        let oldName = displayName
        let oldVolumeName = volumeDisplayName
        displayName = name
        volumeDisplayName = candidates.contains(where: { $0.id != display.id && (try? $0.name) == name }) ? nil : name
        let listedVirtualID = audio.device(DisplayAudioSystem.virtualUID, in: devices)?.id
        if let relay, relay.display == display.id, announcedPlugin == plugin.id,
           let activeVirtualID, listedVirtualID == activeVirtualID {
            let selected = audio.outputUID == DisplayAudioSystem.virtualUID
            setSelectionIntent(selected)
            state = selected ? .active : .ready
            observeVolume()
            if displayName != oldName || volumeDisplayName != oldVolumeName { onChange?() }
            return
        }

        if let relay, relay.display != display.id || announcedPlugin != plugin.id || activeVirtualID != nil {
            if state == .active, candidates.contains(where: { $0.id == relay.display }), audio.outputUID == uid {
                setSelectionIntent(false)
            }
            relinquish()
            lastFallback = audio.outputUID
            state = .starting
            scheduleRefresh()
            return
        }

        do {
            if relay == nil {
                let buffer = try SharedDisplayAudioBuffer.create()
                audio.allowIdleSleep()
                relay = try DisplayAudioRelay(display: display, buffer: buffer, measurePeak: verification)
                let token = try DisplayAudioChannel.offer(buffer)
                try audio.attach(token, using: plugin)
                announcedPlugin = plugin.id
                publicationRetries = 0
            }
            guard let virtual = audio.device(DisplayAudioSystem.virtualUID, in: audio.devices) else {
                if publicationRetries < 12 {
                    publicationRetries += 1
                    state = .starting
                    scheduleRefresh()
                } else {
                    relinquish()
                    logger.error("The HAL component did not enumerate its virtual output.")
                    state = .failed
                }
                return
            }
            let current = audio.outputUID
            activeVirtualID = virtual.id
            virtualOutputName = try? virtual.name
            if targetUID != uid { defaults.set(uid, forKey: Key.display) }
            observeVolume()
            if selectOutput {
                if let lastFallback, let current,
                   current != lastFallback && current != uid && current != DisplayAudioSystem.virtualUID {
                    setSelectionIntent(false)
                } else {
                    try audio.setOutput(virtual)
                }
            }
            lastFallback = nil
            state = audio.outputUID == DisplayAudioSystem.virtualUID ? .active : .ready
            logger.notice("Relay started for \(uid, privacy: .public).")
            startMeter()
        } catch {
            relinquish()
            logger.error("Could not start the external display audio route: \(error.localizedDescription, privacy: .public)")
            state = .failed
        }
    }

    func willSleep() {
        guard enabled, hasStarted else { return }
        isSleeping = true
        pending?.cancel()
        relinquish(preferPhysicalOutput: true)
        lastFallback = audio.outputUID
        state = .standby
        logger.notice("Will sleep; fallback: \(self.lastFallback ?? "none", privacy: .public)")
    }

    func didWake() {
        guard hasStarted else { return }
        isSleeping = false
        guard enabled else { return }
        displayRetries = 0
        logger.notice("Did wake; checking external audio devices.")
        scheduleRefresh()
    }

    func stop() {
        guard hasStarted else { return }
        hasStarted = false
        pending?.cancel()
        observeStreamFormats([])
        relinquish()
        if let listener {
            for selector in selectors {
                var address = DisplayAudioSystem.address(selector)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
            }
        }
        listener = nil
    }

    private func setSelectionIntent(_ value: Bool) {
        guard value != selectOutput else { return }
        selectOutput = value
        defaults.set(value, forKey: Key.selectOutput)
    }

    private func scheduleRefresh() {
        guard hasStarted, !isSleeping, enabled else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func startMeter() {
        guard verification else { return }
        meter?.invalidate()
        meter = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let relay = self.relay else { return }
                let peak = relay.samplePeak()
                if peak > 0.0001 { self.logger.notice("DisplayPort peak: \(peak, privacy: .public)") }
            }
        }
    }

    private func relinquish(preferPhysicalOutput: Bool = false) {
        removeVolumeObserver()
        meter?.invalidate()
        meter = nil
        let devices = audio.devices
        let virtual = DisplayAudioSystem.virtualUID
        let usable = devices.filter {
            (try? $0.uid) != virtual && (try? $0.outputStreamConfiguration.isEmpty) == false
        }
        let displays = usable.filter { audio.hasDisplayTransport($0) && DisplayAudioRelay.supports($0) }
        let fallback = displays.first(where: { $0.id == relay?.display })
            ?? audio.device(defaults.string(forKey: Key.display), in: displays)
            ?? (displays.count == 1 ? displays.first : nil) ?? usable.first {
            (try? $0.transportType) == kAudioDeviceTransportTypeBuiltIn
        } ?? usable.first {
            (try? $0.transportType) != kAudioDeviceTransportTypeVirtual
        }
        func restoredOutput(_ previous: String?) -> AudioHardwareDevice? {
            let previous = audio.device(previous, in: usable)
            return preferPhysicalOutput ? fallback ?? previous : previous ?? fallback
        }
        if audio.outputUID == virtual, let output = restoredOutput(previousOutput) {
            try? audio.setOutput(output)
        }
        if audio.effectsUID == virtual, let output = restoredOutput(previousEffects) {
            audio.setEffects(output)
        }
        relay?.stop()
        relay = nil
        activeVirtualID = nil
        displayName = nil
        virtualOutputName = nil
        volumeDisplayName = nil
        if announcedPlugin != nil || audio.device(virtual, in: devices) != nil, let plugin = audio.plugin {
            do { try audio.withdraw(using: plugin) }
            catch { logger.error("Could not withdraw virtual output: \(error.localizedDescription, privacy: .public)") }
        }
        announcedPlugin = nil
    }
}

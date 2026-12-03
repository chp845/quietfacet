// Throwaway relay. It reads only the probe's loopback and writes only to the test display.
import AppKit
import AVFoundation
import CoreAudio
import os

private let probeUID = "local.quietfacet.audio-probe.device"
private let displayUID = "30AE99E4-0000-0000-341F-0104A53C2278"
private let logger = Logger(subsystem: "local.quietfacet.audio-probe", category: "DisplayPort")

private struct RelayFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func devices() throws -> (loopback: AudioHardwareDevice, display: AudioHardwareDevice) {
    let list = try AudioHardwareSystem.shared.devices
    guard let loopback = list.first(where: { (try? $0.uid) == probeUID }) else {
        throw RelayFailure("QuietFacet's HAL audio probe is not loaded.")
    }
    guard let display = list.first(where: { (try? $0.uid) == displayUID }) else {
        throw RelayFailure("The test display LEN-A570-B-C is unavailable.")
    }
    return (loopback, display)
}

@MainActor
private final class ProbeApp: NSObject, NSApplicationDelegate {
    private var relay: ProbeLoopbackRelay?
    private var item: NSStatusItem?
    private var timer: Timer?
    private var previousOutputUID: String?
    private var previousEffectsOutputUID: String?
    private var meter: NSMenuItem?
    private let system = AudioHardwareSystem.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { _ = try devices() } catch { showFailure(error); return }
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            Task { @MainActor in
                guard granted else {
                    self.showFailure(RelayFailure("Microphone permission is needed to read the probe's virtual loopback input."))
                    return
                }
                self.start()
            }
        }
    }

    private func start() {
        do {
            let (loopback, display) = try devices()
            previousOutputUID = try system.defaultOutputDevice?.uid
            previousEffectsOutputUID = try system.defaultSoundEffectsDevice?.uid
            relay = try ProbeLoopbackRelay(loopback: loopback, display: display)
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            status.button?.title = "QF Audio"
            let menu = NSMenu()
            let meter = menu.addItem(withTitle: "LEN-A570-B-C · Peak 0.000", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "Quit Audio Probe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            status.menu = menu
            self.item = status
            self.meter = meter
            timer = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshMeter() }
            }
            logger.notice("Routing virtual loopback to LEN-A570-B-C.")
        } catch { showFailure(error) }
    }

    private func refreshMeter() {
        guard let relay else { return }
        let peak = relay.samplePeak()
        meter?.title = String(format: "LEN-A570-B-C · Peak %.3f", peak)
        if CommandLine.arguments.contains("--meter") {
            logger.notice("DisplayPort peak: \(peak, privacy: .public)")
        }
        guard (try? devices()) == nil else { return }
        restoreOutput()
        relay.stop()
        showFailure(RelayFailure("The probe output or LEN-A570-B-C was disconnected."))
    }

    private func restoreOutput() {
        let available = (try? system.devices) ?? []
        let fallback = available.first { (try? $0.uid) == displayUID }
            ?? available.first { (try? $0.transportType) == kAudioDeviceTransportTypeBuiltIn
                && (try? $0.outputStreamConfiguration.isEmpty) == false }
        func originalOrFallback(_ previousUID: String?) -> AudioHardwareDevice? {
            guard let previousUID, previousUID != probeUID else { return fallback }
            return available.first { (try? $0.uid) == previousUID } ?? fallback
        }
        if let active = try? system.defaultOutputDevice, (try? active.uid) == probeUID,
           let output = originalOrFallback(previousOutputUID) {
            try? system.setDefaultOutputDevice(output)
        }
        if let active = try? system.defaultSoundEffectsDevice, (try? active.uid) == probeUID,
           let output = originalOrFallback(previousEffectsOutputUID) {
            try? system.setDefaultSoundEffectsDevice(output)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        if let relay {
            restoreOutput()
            relay.stop()
        }
    }

    private func showFailure(_ error: Error) {
        logger.error("\(error.localizedDescription, privacy: .public)")
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "QuietFacet Audio Probe"
        alert.informativeText = error.localizedDescription
        alert.runModal()
        NSApp.terminate(nil)
    }
}

@main
private enum Main {
    static func main() {
        switch CommandLine.arguments.dropFirst().first {
        case "--quit":
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "local.quietfacet.audio-probe.relay")
                where app.processIdentifier != getpid() {
                if !app.terminate() {
                    exit(EXIT_FAILURE)
                }
            }
            return
        case "--status":
            let system = AudioHardwareSystem.shared
            print("Default media output:", (try? system.defaultOutputDevice?.name) ?? "(none)")
            print("Default system sounds:", (try? system.defaultSoundEffectsDevice?.name) ?? "(none)")
            do {
                let (loopback, display) = try devices()
                print("Virtual:", try loopback.name, "→ physical:", try display.name)
                for (label, selector) in [("Volume", kAudioDevicePropertyVolumeScalar), ("Mute", kAudioDevicePropertyMute)] {
                    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeOutput,
                                                            mElement: kAudioObjectPropertyElementMain)
                    var size: UInt32 = 4
                    var bits: UInt32 = 0
                    var writable = DarwinBoolean(false)
                    try checkAudio(AudioObjectIsPropertySettable(loopback.id, &address, &writable), "Querying \(label)")
                    try checkAudio(AudioObjectGetPropertyData(loopback.id, &address, 0, nil, &size, &bits), "Reading \(label)")
                    let value = label == "Volume" ? String(Float(bitPattern: bits)) : String(bits != 0)
                    print("\(label): \(value) (writable: \(writable.boolValue))")
                }
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(EXIT_FAILURE)
            }
            return
        default:
            break
        }
        let app = NSApplication.shared
        let delegate = ProbeApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

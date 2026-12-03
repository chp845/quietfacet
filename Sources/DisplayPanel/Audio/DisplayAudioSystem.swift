import AudioTransport
import AudioToolbox
import CoreAudio
import Foundation

@MainActor
struct DisplayAudioSystem {
    static let virtualUID = ExternalAudioConfiguration.deviceUID
    private let hardware = AudioHardwareSystem.shared

    var devices: [AudioHardwareDevice] { (try? hardware.devices) ?? [] }
    var outputUID: String? { try? hardware.defaultOutputDevice?.uid }
    var effectsUID: String? { try? hardware.defaultSoundEffectsDevice?.uid }

    func isPhysicalOutput(for name: String) -> Bool {
        guard let output = try? hardware.defaultOutputDevice else { return false }
        return isPhysicalOutput(output, for: name)
    }

    private func isPhysicalOutput(_ output: AudioHardwareDevice, for name: String) -> Bool {
        func matches(_ device: AudioHardwareDevice) -> Bool {
            hasDisplayTransport(device) && (try? device.name) == name
        }
        guard matches(output), let listed = try? hardware.devices,
              listed.contains(where: { $0.id == output.id }) else { return false }
        return !listed.contains { $0.id != output.id && matches($0) }
    }

    func volume(for name: String, builtIn: Bool) -> Double? {
        guard let id = volumeDevice(for: name, builtIn: builtIn) else { return nil }
        return readVolume(id)
    }

    func setVolume(_ value: Double, for name: String, builtIn: Bool) -> Bool {
        guard let id = volumeDevice(for: name, builtIn: builtIn) else { return false }
        return writeVolume(value, on: id)
    }

    var outputVolume: Double? {
        guard let id = try? hardware.defaultOutputDevice?.id, volumeIsWritable(on: id) else { return nil }
        return readVolume(id)
    }

    func setOutputVolume(_ value: Double) -> Bool {
        guard let id = try? hardware.defaultOutputDevice?.id, volumeIsWritable(on: id) else { return false }
        return writeVolume(value, on: id)
    }

    private func writeVolume(_ value: Double, on id: AudioObjectID) -> Bool {
        guard value.isFinite else { return false }
        let requested = Float32(min(1, max(0, value)))
        var scalar = requested
        var address = volumeAddress
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar) == noErr
            && readVolume(id).map { abs($0 - Double(requested)) < 0.01 } == true
    }

    private var volumeAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    private func volumeDevice(for name: String, builtIn: Bool) -> AudioObjectID? {
        guard let output = try? hardware.defaultOutputDevice else { return nil }
        if builtIn {
            guard (try? output.transportType) == kAudioDeviceTransportTypeBuiltIn else { return nil }
            var source = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                                    mScope: kAudioDevicePropertyScopeOutput,
                                                    mElement: kAudioObjectPropertyElementMain)
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(output.id, &source, 0, nil, &size, &value) == noErr,
               value == 0x6864706e { return nil } // 'hdpn': headphone jack
        } else if !isPhysicalOutput(output, for: name) {
            return nil
        }
        return volumeIsWritable(on: output.id) ? output.id : nil
    }

    private func volumeIsWritable(on id: AudioObjectID) -> Bool {
        var address = volumeAddress
        var writable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &address, &writable) == noErr && writable.boolValue
    }

    private func readVolume(_ id: AudioObjectID) -> Double? {
        var address = volumeAddress
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              value.isFinite, (0...1).contains(value) else { return nil }
        return Double(value)
    }

    var plugin: AudioHardwarePlugin? {
        (try? hardware.plugins)?.first { (try? $0.bundleID) == ExternalAudioConfiguration.driverBundleID }
    }

    func hasDisplayTransport(_ device: AudioHardwareDevice) -> Bool {
        let transport = try? device.transportType
        return transport == kAudioDeviceTransportTypeDisplayPort || transport == kAudioDeviceTransportTypeHDMI
    }

    func device(_ uid: String?, in devices: [AudioHardwareDevice]) -> AudioHardwareDevice? {
        guard let uid else { return nil }
        return devices.first { (try? $0.uid) == uid }
    }

    func setOutput(_ device: AudioHardwareDevice) throws {
        try hardware.setDefaultOutputDevice(device)
    }

    func setEffects(_ device: AudioHardwareDevice) {
        try? hardware.setDefaultSoundEffectsDevice(device)
    }

    func supportsTransfer(_ plugin: AudioHardwarePlugin) -> Bool {
        var address = Self.address(ExternalAudioConfiguration.transferSelector)
        return AudioObjectHasProperty(plugin.id, &address)
    }

    func attach(_ token: String, using plugin: AudioHardwarePlugin) throws {
        try configure(token as CFString, selector: ExternalAudioConfiguration.transferSelector, using: plugin)
    }

    func withdraw(using plugin: AudioHardwarePlugin) throws {
        let selector = supportsTransfer(plugin) ? ExternalAudioConfiguration.transferSelector : 0x71666176 // v1 'qfav'
        try configure(kCFBooleanFalse, selector: selector, using: plugin)
    }

    private func configure(_ command: CFTypeRef, selector: AudioObjectPropertySelector,
                           using plugin: AudioHardwarePlugin) throws {
        var address = Self.address(selector)
        var value = Unmanaged.passUnretained(command)
        let status = withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(plugin.id, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CFTypeRef>>.size), $0)
        }
        try checkAudio(status, "Configuring the external display audio component")
    }

    func allowIdleSleep() {
        var address = Self.address(kAudioHardwarePropertySleepingIsAllowed)
        var value: UInt32 = 1
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                   UInt32(MemoryLayout<UInt32>.size), &value)
    }

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}

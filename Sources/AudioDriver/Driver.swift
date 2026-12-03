// HAL driver for the external-display stereo loopback device.
import CoreAudio
import CoreAudio.AudioServerPlugIn
import Foundation
import Synchronization

private let pluginID = AudioObjectID(kAudioObjectPlugInObject)
private let deviceID: AudioObjectID = 2
private let inputID: AudioObjectID = 3
private let outputID: AudioObjectID = 4
private let volumeID: AudioObjectID = 5
private let muteID: AudioObjectID = 6
#if AUDIO_PROBE
private let driverBundleID = "local.quietfacet.audio-probe.driver"
private let deviceUID = "local.quietfacet.audio-probe.device"
private let publicationSelector: UInt32 = 0x71666176 // 'qfav'
private let exposesInput = true
private let fifo = StereoFIFO()
private let published = Atomic<Bool>(true)
#else
private let driverBundleID = ExternalAudioConfiguration.driverBundleID
private let deviceUID = ExternalAudioConfiguration.deviceUID
private let published = Atomic<Bool>(false)
private let publicationSelector = ExternalAudioConfiguration.transferSelector
private let exposesInput = false
private let transfer = DriverAudioTransfer(visibility: setPublished)
#endif
private let publicationInfo = AudioServerPlugInCustomPropertyInfo(
    mSelector: publicationSelector,
    mPropertyDataType: kAudioServerPlugInCustomPropertyDataTypeCFPropertyList,
    mQualifierDataType: kAudioServerPlugInCustomPropertyDataTypeNone
)

private let sampleRate: Float64 = 48_000
private let clockPeriod: UInt32 = 512
private let streamFormat = AudioStreamBasicDescription(
    mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
    mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 8,
    mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32,
    mReserved: 0
)
private let rateRange = AudioValueRange(mMinimum: sampleRate, mMaximum: sampleRate)
private let volumeRange = AudioValueRange(mMinimum: -96, mMaximum: 0)
private let volume = Atomic<Float>(0.35)
private let muted = Atomic<Bool>(false)
private let clients = Atomic<UInt32>(0)
private let startTime = Atomic<UInt64>(0)
private let timeSeed = Atomic<UInt64>(0)
private let references = Atomic<UInt32>(1)
nonisolated(unsafe) private var host: AudioServerPlugInHostRef?
nonisolated(unsafe) private var ticksPerFrame: Double = 0

private enum Property {
    case uint(UInt32), rate(Float64), float(Float32)
    case text(String), flag(Bool), ids([UInt32]), range(AudioValueRange), custom(AudioServerPlugInCustomPropertyInfo)
    case format(AudioStreamBasicDescription), formatRange(AudioStreamRangedDescription)

    var size: UInt32 {
        switch self {
        case .uint, .float: 4
        case .rate: 8
        case .text, .flag: UInt32(MemoryLayout<CFTypeRef?>.size)
        case .custom: UInt32(MemoryLayout<AudioServerPlugInCustomPropertyInfo>.size)
        case .ids(let ids): UInt32(ids.count * MemoryLayout<UInt32>.size)
        case .range: UInt32(MemoryLayout<AudioValueRange>.size)
        case .format: UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        case .formatRange: UInt32(MemoryLayout<AudioStreamRangedDescription>.size)
        }
    }

    func write(to out: UnsafeMutableRawPointer, capacity: UInt32) -> UInt32? {
        if case .ids(let ids) = self {
            let count = min(ids.count, Int(capacity) / MemoryLayout<UInt32>.size)
            ids.withUnsafeBufferPointer { values in
                if count > 0, let source = values.baseAddress {
                    out.assumingMemoryBound(to: UInt32.self).update(from: source, count: count)
                }
            }
            return UInt32(count * MemoryLayout<UInt32>.size)
        }
        guard capacity >= size else { return nil }
        switch self {
        case .uint(let value): out.storeBytes(of: value, as: UInt32.self)
        case .rate(let value): out.storeBytes(of: value, as: Float64.self)
        case .float(let value): out.storeBytes(of: value, as: Float32.self)
        case .text(let value):
            out.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee = .passRetained(value as CFString)
        case .flag(let value):
            out.assumingMemoryBound(to: Unmanaged<CFBoolean>.self).pointee = .passRetained(value ? kCFBooleanTrue : kCFBooleanFalse)
        case .custom(let value): out.storeBytes(of: value, as: AudioServerPlugInCustomPropertyInfo.self)
        case .range(let value): out.storeBytes(of: value, as: AudioValueRange.self)
        case .format(let value): out.storeBytes(of: value, as: AudioStreamBasicDescription.self)
        case .formatRange(let value): out.storeBytes(of: value, as: AudioStreamRangedDescription.self)
        case .ids: break
        }
        return size
    }
}

private func volumeDB(_ scalar: Float) -> Float {
    scalar <= 0 ? -96 : max(-96, 40 * log10(scalar))
}

private func volumeScalar(_ db: Float) -> Float {
    db <= -96 ? 0 : min(1, pow(10, db / 40))
}

private func property(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Property? {
    let selector = address.mSelector
    let scope = address.mScope
    let input = scope == kAudioObjectPropertyScopeInput
    let output = scope == kAudioObjectPropertyScopeOutput
    let outputControls = [volumeID, muteID]

    switch object {
    case pluginID:
        switch selector {
        case kAudioObjectPropertyBaseClass: return .uint(kAudioObjectClassID)
        case kAudioObjectPropertyClass: return .uint(kAudioPlugInClassID)
        case kAudioObjectPropertyOwner: return .uint(kAudioObjectUnknown)
        case kAudioObjectPropertyManufacturer: return .text("QuietFacet")
        case kAudioObjectPropertyOwnedObjects, kAudioPlugInPropertyDeviceList:
            return .ids(published.load(ordering: .relaxed) ? [deviceID] : [])
        case kAudioPlugInPropertyBundleID: return .text(driverBundleID)
        case kAudioObjectPropertyCustomPropertyInfoList: return .custom(publicationInfo)
        case publicationSelector: return .flag(published.load(ordering: .relaxed))
        case kAudioPlugInPropertyResourceBundle: return .text("")
        case kAudioPlugInPropertyTranslateUIDToDevice: return .uint(kAudioObjectUnknown)
        case kAudioPlugInPropertyBoxList, kAudioPlugInPropertyClockDeviceList: return .ids([])
        default: return nil
        }
    case deviceID:
        switch selector {
        case kAudioObjectPropertyBaseClass: return .uint(kAudioObjectClassID)
        case kAudioObjectPropertyClass: return .uint(kAudioDeviceClassID)
        case kAudioObjectPropertyOwner: return .uint(pluginID)
        case kAudioObjectPropertyName: return .text(ExternalAudioConfiguration.virtualOutputName)
        case kAudioObjectPropertyManufacturer: return .text("QuietFacet")
        case kAudioDevicePropertyDeviceUID, kAudioDevicePropertyModelUID: return .text(deviceUID)
        case kAudioDevicePropertyTransportType: return .uint(kAudioDeviceTransportTypeVirtual)
        case kAudioObjectPropertyOwnedObjects:
            if input { return .ids(exposesInput ? [inputID] : []) }
            if output { return .ids([outputID] + outputControls) }
            return .ids((exposesInput ? [inputID, outputID] : [outputID]) + outputControls)
        case kAudioDevicePropertyRelatedDevices: return .ids([deviceID])
        case kAudioDevicePropertyClockDomain: return .uint(0)
        case kAudioDevicePropertyDeviceIsAlive: return .uint(1)
        case kAudioDevicePropertyDeviceIsRunning: return .uint(clients.load(ordering: .relaxed) == 0 ? 0 : 1)
        case kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            return .uint(input ? 0 : 1)
        case kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset: return .uint(0)
        case kAudioDevicePropertyStreams:
            if input { return .ids(exposesInput ? [inputID] : []) }
            if output { return .ids([outputID]) }
            return .ids(exposesInput ? [inputID, outputID] : [outputID])
        case kAudioObjectPropertyControlList: return .ids(input ? [] : outputControls)
        case kAudioDevicePropertyNominalSampleRate: return .rate(sampleRate)
        case kAudioDevicePropertyAvailableNominalSampleRates: return .range(rateRange)
        case kAudioDevicePropertyIsHidden: return .uint(0)
        case kAudioDevicePropertyPreferredChannelsForStereo: return input && !exposesInput ? nil : .ids([1, 2])
        case kAudioDevicePropertyZeroTimeStampPeriod: return .uint(clockPeriod)
        default: return nil
        }
    case inputID, outputID:
        guard object == outputID || exposesInput else { return nil }
        switch selector {
        case kAudioObjectPropertyBaseClass: return .uint(kAudioObjectClassID)
        case kAudioObjectPropertyClass: return .uint(kAudioStreamClassID)
        case kAudioObjectPropertyOwner: return .uint(deviceID)
        case kAudioObjectPropertyOwnedObjects: return .ids([])
        case kAudioStreamPropertyIsActive: return .uint(1)
        case kAudioStreamPropertyDirection: return .uint(object == inputID ? 1 : 0)
        case kAudioStreamPropertyTerminalType:
            return .uint(object == inputID ? kAudioStreamTerminalTypeLine : kAudioStreamTerminalTypeSpeaker)
        case kAudioStreamPropertyStartingChannel: return .uint(1)
        case kAudioStreamPropertyLatency: return .uint(0)
        case kAudioStreamPropertyVirtualFormat, kAudioStreamPropertyPhysicalFormat: return .format(streamFormat)
        case kAudioStreamPropertyAvailableVirtualFormats, kAudioStreamPropertyAvailablePhysicalFormats:
            return .formatRange(AudioStreamRangedDescription(mFormat: streamFormat, mSampleRateRange: rateRange))
        default: return nil
        }
    case volumeID, muteID:
        switch selector {
        case kAudioObjectPropertyBaseClass:
            return .uint(object == volumeID ? kAudioLevelControlClassID : kAudioBooleanControlClassID)
        case kAudioObjectPropertyClass:
            return .uint(object == volumeID ? kAudioVolumeControlClassID : kAudioMuteControlClassID)
        case kAudioObjectPropertyOwner: return .uint(deviceID)
        case kAudioObjectPropertyOwnedObjects: return .ids([])
        case kAudioControlPropertyScope: return .uint(kAudioObjectPropertyScopeOutput)
        case kAudioControlPropertyElement: return .uint(kAudioObjectPropertyElementMain)
        case kAudioLevelControlPropertyScalarValue where object == volumeID:
            return .float(volume.load(ordering: .relaxed))
        case kAudioLevelControlPropertyDecibelValue where object == volumeID:
            return .float(volumeDB(volume.load(ordering: .relaxed)))
        case kAudioLevelControlPropertyDecibelRange where object == volumeID: return .range(volumeRange)
        case kAudioLevelControlPropertyConvertScalarToDecibels, kAudioLevelControlPropertyConvertDecibelsToScalar:
            return object == volumeID ? .float(0) : nil
        case kAudioBooleanControlPropertyValue where object == muteID:
            return .uint(muted.load(ordering: .relaxed) ? 1 : 0)
        default: return nil
        }
    default: return nil
    }
}

private func writable(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
    switch (object, selector) {
    case (pluginID, publicationSelector), (volumeID, kAudioLevelControlPropertyScalarValue), (volumeID, kAudioLevelControlPropertyDecibelValue),
         (muteID, kAudioBooleanControlPropertyValue):
        return true
    default: return false
    }
}

private func notify(_ object: AudioObjectID, _ selectors: [AudioObjectPropertySelector]) {
    guard let host else { return }
    let addresses = selectors.map {
        AudioObjectPropertyAddress(mSelector: $0, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
    addresses.withUnsafeBufferPointer {
        _ = host.pointee.PropertiesChanged(host, object, UInt32($0.count), $0.baseAddress!)
    }
}

private func setPublished(_ next: Bool) {
    if published.exchange(next, ordering: .relaxed) != next {
        DispatchQueue.main.async {
            notify(pluginID, [kAudioPlugInPropertyDeviceList, kAudioObjectPropertyOwnedObjects, publicationSelector])
        }
    }
}

nonisolated(unsafe) private let driverType = CFUUIDCreateFromString(nil, "443ABAB8-E7B3-491A-B985-BEB9187030DB" as CFString)
nonisolated(unsafe) private let interfaceType = CFUUIDCreateFromString(nil, "EEA5773D-CC43-49F1-8E00-8F96E7D23B17" as CFString)
nonisolated(unsafe) private let unknownType = CFUUIDCreateFromString(nil, "00000000-0000-0000-C000-000000000046" as CFString)

nonisolated(unsafe) private let driverRef: AudioServerPlugInDriverRef = {
    let interface = UnsafeMutablePointer<AudioServerPlugInDriverInterface>.allocate(capacity: 1)
    interface.initialize(to: AudioServerPlugInDriverInterface(
        _reserved: nil,
        QueryInterface: { driver, bytes, out in
            guard let driver, let out else { return HRESULT(bitPattern: 0x80004003) }
            let requested = CFUUIDCreateFromUUIDBytes(nil, bytes)
            guard CFEqual(requested, interfaceType) || CFEqual(requested, unknownType) else {
                out.pointee = nil
                return HRESULT(bitPattern: 0x80004002)
            }
            out.pointee = driver
            _ = references.wrappingAdd(1, ordering: .relaxed)
            return 0
        },
        AddRef: { _ in references.wrappingAdd(1, ordering: .relaxed).newValue },
        Release: { _ in references.wrappingSubtract(1, ordering: .relaxed).newValue },
        Initialize: { _, value in
            host = value
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            ticksPerFrame = 1e9 * Double(timebase.denom) / Double(timebase.numer) / sampleRate
            startTime.store(mach_absolute_time(), ordering: .relaxed)
            #if AUDIO_PROBE
            _ = fifo
            #else
            _ = transfer
            #endif
            return noErr
        },
        CreateDevice: { _, _, _, _ in kAudioHardwareUnsupportedOperationError },
        DestroyDevice: { _, _ in kAudioHardwareUnsupportedOperationError },
        AddDeviceClient: { _, object, _ in object == deviceID ? noErr : kAudioHardwareBadObjectError },
        RemoveDeviceClient: { _, object, _ in object == deviceID ? noErr : kAudioHardwareBadObjectError },
        PerformDeviceConfigurationChange: { _, _, _, _ in kAudioHardwareUnsupportedOperationError },
        AbortDeviceConfigurationChange: { _, _, _, _ in noErr },
        HasProperty: { _, object, _, address in DarwinBoolean(property(object, address.pointee) != nil) },
        IsPropertySettable: { _, object, _, address, result in
            guard property(object, address.pointee) != nil else { return kAudioHardwareUnknownPropertyError }
            result.pointee = DarwinBoolean(writable(object, address.pointee.mSelector))
            return noErr
        },
        GetPropertyDataSize: { _, object, _, address, _, _, size in
            guard let value = property(object, address.pointee) else { return kAudioHardwareUnknownPropertyError }
            size.pointee = value.size
            return noErr
        },
        GetPropertyData: { _, object, _, address, qualifierSize, qualifier, capacity, size, data in
            guard var value = property(object, address.pointee) else { return kAudioHardwareUnknownPropertyError }
            switch address.pointee.mSelector {
            case kAudioPlugInPropertyTranslateUIDToDevice:
                if qualifierSize == MemoryLayout<CFString?>.size, let qualifier,
                   let uid = qualifier.assumingMemoryBound(to: CFString?.self).pointee, uid as String == deviceUID,
                   published.load(ordering: .relaxed) {
                    value = .uint(deviceID)
                }
            case kAudioLevelControlPropertyConvertScalarToDecibels, kAudioLevelControlPropertyConvertDecibelsToScalar:
                guard capacity >= MemoryLayout<Float>.size else { return kAudioHardwareBadPropertySizeError }
                let argument = data.load(as: Float.self)
                let toDB = address.pointee.mSelector == kAudioLevelControlPropertyConvertScalarToDecibels
                value = .float(toDB ? volumeDB(argument) : volumeScalar(argument))
            default: break
            }
            guard let written = value.write(to: data, capacity: capacity) else { return kAudioHardwareBadPropertySizeError }
            size.pointee = written
            return noErr
        },
        SetPropertyData: { _, object, pid, address, _, _, size, data in
            let selector = address.pointee.mSelector
            guard writable(object, selector) else { return kAudioHardwareIllegalOperationError }
            if (object, selector) == (pluginID, publicationSelector) {
                guard size == MemoryLayout<CFTypeRef?>.size,
                      let command = data.assumingMemoryBound(to: CFTypeRef?.self).pointee else {
                    return kAudioHardwareBadPropertySizeError
                }
                #if AUDIO_PROBE
                guard CFGetTypeID(command) == CFBooleanGetTypeID() else { return kAudioHardwareIllegalOperationError }
                setPublished(CFEqual(command, kCFBooleanTrue))
                return noErr
                #else
                return transfer.configure(command, from: pid)
                #endif
            }
            guard size == 4 else { return kAudioHardwareBadPropertySizeError }
            if object == muteID {
                muted.store(data.load(as: UInt32.self) != 0, ordering: .relaxed)
                notify(muteID, [kAudioBooleanControlPropertyValue])
            } else {
                let raw = data.load(as: Float.self)
                guard raw.isFinite else { return kAudioHardwareIllegalOperationError }
                let scalar = selector == kAudioLevelControlPropertyDecibelValue ? volumeScalar(raw) : min(1, max(0, raw))
                volume.store(scalar, ordering: .relaxed)
                notify(volumeID, [kAudioLevelControlPropertyScalarValue, kAudioLevelControlPropertyDecibelValue])
            }
            return noErr
        },
        StartIO: { _, _, _ in
            if clients.wrappingAdd(1, ordering: .relaxed).oldValue == 0 {
                startTime.store(mach_absolute_time(), ordering: .relaxed)
                _ = timeSeed.wrappingAdd(1, ordering: .relaxed)
            }
            return noErr
        },
        StopIO: { _, _, _ in
            _ = clients.wrappingSubtract(1, ordering: .relaxed)
            return noErr
        },
        GetZeroTimeStamp: { _, _, _, sample, time, seed in
            let start = startTime.load(ordering: .relaxed)
            let now = mach_absolute_time()
            let secondsInPeriods = Double(now >= start ? now - start : 0) / (ticksPerFrame * Double(clockPeriod))
            let frames = floor(secondsInPeriods) * Double(clockPeriod)
            sample.pointee = frames
            time.pointee = start + UInt64(frames * ticksPerFrame)
            seed.pointee = timeSeed.load(ordering: .relaxed)
            return noErr
        },
        WillDoIOOperation: { _, _, _, operation, willDo, inPlace in
            willDo.pointee = DarwinBoolean(operation == AudioServerPlugInIOOperation.writeMix.rawValue ||
                                         (exposesInput && operation == AudioServerPlugInIOOperation.readInput.rawValue))
            inPlace.pointee = DarwinBoolean(true)
            return noErr
        },
        BeginIOOperation: { _, _, _, _, _, _ in noErr },
        DoIOOperation: { _, _, stream, _, operation, frames, _, main, _ in
            guard let samples = main?.assumingMemoryBound(to: Float.self) else { return noErr }
            if operation == AudioServerPlugInIOOperation.writeMix.rawValue, stream == outputID {
                let scalar = volume.load(ordering: .relaxed)
                let gain: Float = muted.load(ordering: .relaxed) ? 0 : scalar * scalar
                #if AUDIO_PROBE
                fifo.push(samples, frames: Int(frames), gain: gain)
                #else
                transfer.push(samples, frames: Int(frames), gain: gain)
                #endif
            }
            #if AUDIO_PROBE
            if operation == AudioServerPlugInIOOperation.readInput.rawValue, stream == inputID {
                fifo.pop(samples, frames: Int(frames))
            }
            #endif
            return noErr
        },
        EndIOOperation: { _, _, _, _, _, _ in noErr }
    ))
    let ref = AudioServerPlugInDriverRef.allocate(capacity: 1)
    ref.initialize(to: interface)
    return ref
}()

@_cdecl("QuietFacetAudioFactory")
public func quietFacetAudioFactory(_ allocator: CFAllocator?, _ requestedType: CFUUID?) -> UnsafeMutableRawPointer? {
    guard let requestedType, CFEqual(requestedType, driverType) else { return nil }
    return UnsafeMutableRawPointer(driverRef)
}

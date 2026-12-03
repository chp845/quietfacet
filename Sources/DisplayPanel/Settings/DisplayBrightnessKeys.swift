import AppKit
import Carbon
import Foundation
import IOKit.hid
import IOKit.hidsystem

enum BrightnessKeyDirection: UInt32 {
    case dim = 1
    case brighten

    var step: Double { self == .dim ? -0.0625 : 0.0625 }

    var usages: [UInt64] {
        let consumer = self == .dim ? kHIDUsage_Csmr_DisplayBrightnessDecrement : kHIDUsage_Csmr_DisplayBrightnessIncrement
        let page = UInt64(kHIDPage_Consumer) << 32
        // Apple vendor keyboard and top-case usages also send brightness events.
        return self == .dim
            ? [page | UInt64(consumer), 0xFF_0000_0005, 0xFF01_0000_0021]
            : [page | UInt64(consumer), 0xFF_0000_0004, 0xFF01_0000_0020]
    }
}

@MainActor
final class DisplayBrightnessKeys {
    private typealias Mapping = [String: UInt64]
    enum Control {
        case brightness, volume

        var signature: OSType { self == .brightness ? 0x5146_4252 : 0x5146_564C }
        var recoveryKey: String {
            self == .brightness ? "QuietFacet.BrightnessKeyMappings" : "QuietFacet.VolumeKeyMappings"
        }

        func usages(_ direction: BrightnessKeyDirection) -> [UInt64] {
            if self == .brightness { return direction.usages }
            let usage = direction == .dim ? kHIDUsage_Csmr_VolumeDecrement : kHIDUsage_Csmr_VolumeIncrement
            return [UInt64(kHIDPage_Consumer) << 32 | UInt64(usage)]
        }
    }
    private static let mapKey = kIOHIDUserKeyUsageMapKey as CFString
    private static let sourceKey = kIOHIDKeyboardModifierMappingSrcKey
    private static let destinationKey = kIOHIDKeyboardModifierMappingDstKey
    private static let candidates = [
        (kVK_F16, UInt64(0x70000006B)), (kVK_F17, 0x70000006C), (kVK_F18, 0x70000006D),
        (kVK_F19, 0x70000006E), (kVK_F20, 0x70000006F),
        (kVK_F13, 0x700000068), (kVK_F14, 0x700000069), (kVK_F15, 0x70000006A),
    ]

    private let client = IOHIDEventSystemClientCreateSimpleClient(nil)
    private let defaults: UserDefaults
    private let control: Control
    private var recoveryKey: String { control.recoveryKey }
    private var refs: [EventHotKeyRef] = []
    private var functionKeyRefs: [EventHotKeyRef] = []
    private static let functionKeyCodes = [UInt16(kVK_F1), UInt16(kVK_F2)]
    private var localMonitor: Any?
    private var keyCodes: [UInt16] = []
    private var mapping: [Mapping] = []
    private var installed: [String: [Mapping]] = [:]
    private var handler: EventHandlerRef?
    private var repeating: Timer?
    private var held: UInt32?
    var onStep: ((Double) -> Void)?

    init(defaults: UserDefaults = .standard, control: Control = .brightness) {
        self.defaults = defaults
        self.control = control
    }

    private var keyboards: [IOHIDServiceClient] {
        let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
        return services.filter { IOHIDServiceClientConformsTo($0, 1, 6) != 0 }
    }

    func recover() {
        installed = defaults.object(forKey: recoveryKey) as? [String: [Mapping]] ?? [:]
        removeMappings()
    }

    func start(includeFunctionKeys: Bool = false) -> Bool {
        if refs.isEmpty, !registerKeys() { return false }
        if includeFunctionKeys {
            if functionKeyRefs.isEmpty { registerFunctionKeys() }
        } else {
            unregisterFunctionKeys()
        }
        var active = !functionKeyRefs.isEmpty
        for service in keyboards {
            guard let id = id(of: service), let current = read(service) else { continue }
            let owned = installed[id] ?? []
            if !owned.isEmpty, owned.allSatisfy(current.contains) {
                active = true
                continue
            }
            let sources = Set(control.usages(.dim) + control.usages(.brighten))
            let destinations = Set(mapping.compactMap { $0[Self.destinationKey] })
            guard !current.contains(where: {
                sources.contains($0[Self.sourceKey] ?? 0) || destinations.contains($0[Self.destinationKey] ?? 0)
            }) else { continue }
            installed[id] = mapping
            persist()
            if !IOHIDServiceClientSetProperty(service, Self.mapKey, (current + mapping) as CFArray)
                || read(service).map({ observed in mapping.allSatisfy(observed.contains) }) != true {
                removeMappings(for: service, id: id)
            } else {
                active = true
            }
        }
        if !active { stop() }
        return active
    }

    func stop() {
        stopRepeating()
        removeMappings()
        unregisterFunctionKeys()
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        keyCodes.removeAll()
        mapping.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func registerFunctionKeys() {
        for (index, code) in Self.functionKeyCodes.enumerated() {
            var ref: EventHotKeyRef?
            let key = EventHotKeyID(signature: control.signature, id: UInt32(index + 1))
            guard RegisterEventHotKey(UInt32(code), 0, key, GetApplicationEventTarget(),
                                      OptionBits(kEventHotKeyExclusive), &ref) == noErr, let ref else {
                unregisterFunctionKeys()
                return
            }
            functionKeyRefs.append(ref)
        }
    }

    private func unregisterFunctionKeys() {
        if !functionKeyRefs.isEmpty { stopRepeating() }
        for ref in functionKeyRefs { UnregisterEventHotKey(ref) }
        functionKeyRefs.removeAll()
    }

    private func registerKeys() -> Bool {
        var kinds = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            return MainActor.assumeIsolated {
                let owner = Unmanaged<DisplayBrightnessKeys>.fromOpaque(context).takeUnretainedValue()
                guard key.signature == owner.control.signature else { return OSStatus(eventNotHandledErr) }
                owner.receive(key.id, released: GetEventKind(event) == kEventHotKeyReleased)
                return noErr
            }
        }, kinds.count, &kinds, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }

        let occupied = Set(keyboards.flatMap { read($0) ?? [] }.compactMap { $0[Self.destinationKey] })
        var destinations: [UInt64] = []
        for (code, usage) in Self.candidates where !occupied.contains(usage) {
            var ref: EventHotKeyRef?
            let id = UInt32(refs.count + 1)
            if RegisterEventHotKey(UInt32(code), 0, EventHotKeyID(signature: control.signature, id: id),
                                   GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref) == noErr,
               let ref {
                refs.append(ref)
                keyCodes.append(UInt16(code))
                destinations.append(usage)
            }
            if refs.count == 2 { break }
        }
        guard destinations.count == 2 else {
            stop()
            return false
        }
        mapping = control.usages(.dim).map { [Self.sourceKey: $0, Self.destinationKey: destinations[0]] }
            + control.usages(.brighten).map { [Self.sourceKey: $0, Self.destinationKey: destinations[1]] }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self,
                  event.modifierFlags.intersection([.control, .option, .shift, .command]).isEmpty else { return event }
            let functionKey = functionKeyRefs.isEmpty ? nil : Self.functionKeyCodes.firstIndex(of: event.keyCode)
            guard let index = keyCodes.firstIndex(of: event.keyCode) ?? functionKey else { return event }
            if event.type == .keyUp || !event.isARepeat { receive(UInt32(index + 1), released: event.type == .keyUp) }
            return nil
        }
        return true
    }

    private func receive(_ id: UInt32, released: Bool) {
        if released {
            if held == id { stopRepeating() }
            return
        }
        guard held != id, let direction = BrightnessKeyDirection(rawValue: id) else { return }
        stopRepeating()
        held = id
        let step = direction.step
        onStep?(step)
        let start = Timer(timeInterval: 0.33, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.held == id else { return }
                self.onStep?(step)
                let timer = Timer(timeInterval: 0.13, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onStep?(step) }
                }
                self.repeating = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        repeating = start
        RunLoop.main.add(start, forMode: .common)
    }

    private func stopRepeating() {
        repeating?.invalidate()
        repeating = nil
        held = nil
    }

    private func id(of service: IOHIDServiceClient) -> String? {
        (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.stringValue
    }

    private func read(_ service: IOHIDServiceClient) -> [Mapping]? {
        guard let current = IOHIDServiceClientCopyProperty(service, Self.mapKey) else { return [] }
        return current as? [Mapping]
    }

    private func removeMappings() {
        let online = Set(keyboards.compactMap { id(of: $0) })
        installed = installed.filter { online.contains($0.key) }
        for service in keyboards {
            if let id = id(of: service) { removeMappings(for: service, id: id) }
        }
        persist()
    }

    private func removeMappings(for service: IOHIDServiceClient, id: String) {
        guard let owned = installed[id], let current = read(service) else { return }
        let retained = current.filter { !owned.contains($0) }
        if retained.count == current.count || (
            IOHIDServiceClientSetProperty(service, Self.mapKey, retained as CFArray)
                && read(service).map { observed in !owned.contains(where: observed.contains) } == true
        ) {
            installed.removeValue(forKey: id)
            persist()
        }
    }

    private func persist() { defaults.set(installed, forKey: recoveryKey) }
}

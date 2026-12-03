import CoreGraphics
import Darwin
import DisplayControl
import Foundation

@MainActor
final class DellHiDPIMirror {
    private struct Source {
        let process: Process
        let input: FileHandle
        let id: CGDirectDisplayID
    }

    private struct Session {
        let target: CGDirectDisplayID
        let identity: PhysicalDisplay
        let original: CGDisplayMode
        let timingPath: String
        let nativeModes: [DisplayModeValue]
        let source: Source
        let mode: DisplayModeValue
    }

    private let executable: URL?
    private let timing = DisplayConnectionTiming()
    private var session: Session?
    private var nativeReadback: (display: CGDirectDisplayID, identity: PhysicalDisplay, mode: DisplayModeValue)?

    init(executable: URL? = Bundle.main.executableURL) { self.executable = executable }

    var sourceID: CGDirectDisplayID? { session?.source.id }
    var targetID: CGDirectDisplayID? { session?.target }

    func owns(_ display: CGDirectDisplayID) -> Bool {
        guard let session, session.target == display, session.source.process.isRunning,
              PhysicalDisplay(display, includingMirrorTarget: true) == session.identity else { return false }
        return true
    }

    func current(_ display: CGDirectDisplayID) -> DisplayModeValue? {
        guard let session, owns(display),
              let rate = timing?.rate(at: session.timingPath),
              abs(rate - session.mode.refreshRate) < 0.005 else { return nil }
        return session.mode
    }

    func currentNative(_ display: CGDirectDisplayID) -> DisplayModeValue? {
        if let nativeReadback, nativeReadback.display == display,
           PhysicalDisplay(display, includingMirrorTarget: true) == nativeReadback.identity {
            return nativeReadback.mode
        }
        return DisplayModes.current(display)
    }

    func refreshNativeReadback() {
        guard let nativeReadback else { return }
        let id = nativeReadback.display
        guard !owns(id), PhysicalDisplay(id, includingMirrorTarget: true) == nativeReadback.identity else {
            self.nativeReadback = nil
            return
        }
        let output = Pipe()
        guard runWorker(["--quietfacet-dell-native-mode", String(id)], output: output),
              let data = try? output.fileHandleForReading.readToEnd(),
              let mode = try? JSONDecoder().decode(DisplayModeValue.self, from: data) else {
            self.nativeReadback = nil
            return
        }
        self.nativeReadback = mode == DisplayModes.current(id) ? nil : (id, nativeReadback.identity, mode)
    }

    func verify() -> Bool {
        guard let session else { return true }
        guard current(session.target) != nil else { return false }
        return runWorker("--quietfacet-virtual-hidpi-check", target: session.target, source: session.source.id,
                         parameters: [String(session.mode.width), String(session.mode.height)])
    }

    func color(_ request: DellMirrorColor.Request, on display: CGDirectDisplayID) -> DellMirrorColor? {
        guard let session, current(display) != nil,
              let payload = try? JSONEncoder().encode(request) else { return nil }
        let output = Pipe()
        guard runWorker(["--quietfacet-virtual-hidpi-color", String(display), String(session.source.id),
                         String(session.mode.width), String(session.mode.height), payload.base64EncodedString()], output: output),
              let data = try? output.fileHandleForReading.readToEnd() else { return nil }
        return try? JSONDecoder().decode(DellMirrorColor.self, from: data)
    }

    func available(_ display: CGDirectDisplayID) -> [DisplayModeValue] {
        let native = nativeModes(on: display)
        guard supports(display) else { return native }
        let desktopModes = native.filter { $0.hiDPI || ($0.refreshRate == 75
            && $0.pixelWidth == $0.width && $0.pixelHeight == $0.height) }
        let mirrored = Set(desktopModes.map { mode in
            return DisplayModeValue(width: mode.width, height: mode.height, pixelWidth: mode.width * 2,
                                    pixelHeight: mode.height * 2, refreshRate: 75)
        }).subtracting(native).filter { Self.mirrorOutput(for: $0, in: native) != nil }
        return native + mirrored.sorted { ($0.width, $0.height) < ($1.width, $1.height) }
    }

    func scaledOutput(for mode: DisplayModeValue, on display: CGDirectDisplayID) -> DisplayModeValue? {
        guard supports(display) else { return nil }
        let native = nativeModes(on: display)
        guard !native.contains(mode), let output = Self.mirrorOutput(for: mode, in: native),
              !output.matchesDesktop(of: mode) else { return nil }
        return output
    }

    private func nativeModes(on display: CGDirectDisplayID) -> [DisplayModeValue] {
        owns(display) ? session?.nativeModes ?? [] : DisplayModes.available(display)
    }

    func switchTo(_ mode: DisplayModeValue, on display: CGDirectDisplayID) -> Bool {
        let previous = session.flatMap { $0.target == display ? $0 : nil }
        if previous != nil, current(display) == mode { return true }
        let detached = previous == nil || stop(restoreOriginal: false)
        let hasCachedMode = nativeReadback?.display == display
        if previous == nil && !hasCachedMode && DisplayModes.switchTo(mode, on: display) { return true }
        let identity = PhysicalDisplay(display, includingMirrorTarget: previous != nil)
        let native = previous?.nativeModes ?? DisplayModes.available(display)
        if supports(display), let identity, previous.map({ $0.identity == identity }) ?? true, native.contains(mode),
           runWorker(["--quietfacet-dell-native-mode", String(display)] + modeArguments(mode)) {
            // The fresh worker verifies the physical mode even while this WindowServer client still sees the old mirror.
            nativeReadback = (display, identity, mode)
            return true
        }
        guard detached, let output = Self.mirrorOutput(for: mode, in: native), supports(display),
              previous != nil || CGDisplayIsInMirrorSet(display) == 0,
              let executable, let identity,
              let timingPath = previous?.timingPath ?? timing?.connectionPath(on: display),
              let original = previous?.original ?? CGDisplayCopyDisplayMode(display) else { return false }
        guard !native.contains(mode),
              let source = startSource(for: mode, executable: executable) else { return false }
        let originalValue = DisplayModeValue(original)
        var succeeded = false
        defer {
            if !succeeded {
                _ = restoreTarget(display, from: source.id, original: originalValue)
                try? source.input.close()
            }
        }
        guard runWorker("--quietfacet-virtual-hidpi-mirror", target: display, source: source.id,
                        parameters: [String(mode.width), String(mode.height)],
                        timeout: output.matchesDesktop(of: mode) ? 4 : 6) else { return false }
        if nativeReadback?.display == display { nativeReadback = nil }
        session = Session(target: display, identity: identity, original: original, timingPath: timingPath, nativeModes: native,
                          source: source, mode: mode)
        succeeded = Self.waitFor { current(display) == mode }
        if !succeeded { session = nil }
        return succeeded
    }

    @discardableResult
    func stop(restoreOriginal: Bool = true) -> Bool {
        guard let session else { return true }
        let target = session.target
        let sameDevice = PhysicalDisplay(target, includingMirrorTarget: true) == session.identity
        self.session = nil
        func restore() -> Bool {
            if restoreOriginal { return restoreTarget(target, from: session.source.id, original: DisplayModeValue(session.original)) }
            return runWorker("--quietfacet-virtual-hidpi-detach", target: target, source: session.source.id, parameters: [])
        }
        let restored: Bool
        if !sameDevice {
            restored = true
        } else {
            restored = restore()
        }
        try? session.source.input.close()
        if !Self.waitFor(timeout: 0.75, { !session.source.process.isRunning }) {
            session.source.process.terminate()
        }
        return restored || (PhysicalDisplay(target, includingMirrorTarget: true) == session.identity && restore())
    }

    private func supports(_ display: CGDirectDisplayID) -> Bool {
        (session == nil || owns(display)) && executable != nil && timing != nil
            && ProcessInfo.processInfo.operatingSystemVersionString.contains("26B131")
            && CGDisplayVendorNumber(display) == 0x10ac && CGDisplayModelNumber(display) == 0xd0da
    }

    private static func supportsDesktopSize(width: Int, height: Int) -> Bool {
        (640...1920).contains(width) && (480...1080).contains(height)
    }

    private static let scaled75Output = DisplayModeValue(width: 1280, height: 1024, pixelWidth: 1280,
                                                         pixelHeight: 1024, refreshRate: 75)

    private static func mirrorOutput(for mode: DisplayModeValue, in native: [DisplayModeValue]) -> DisplayModeValue? {
        guard supportsDesktopSize(width: mode.width, height: mode.height),
              mode.hiDPI, mode.refreshRate == 75 else { return nil }
        let sameSize = DisplayModeValue(width: mode.width, height: mode.height, pixelWidth: mode.width,
                                        pixelHeight: mode.height, refreshRate: mode.refreshRate)
        if native.contains(sameSize) { return sameSize }
        guard native.contains(where: { $0.matchesRendering(of: mode) }), native.contains(scaled75Output) else { return nil }
        return scaled75Output
    }

    private func restoreTarget(_ target: CGDirectDisplayID, from source: CGDirectDisplayID,
                               original: DisplayModeValue) -> Bool {
        runWorker("--quietfacet-virtual-hidpi-stop", target: target, source: source,
                  parameters: modeArguments(original))
    }

    private func runWorker(_ action: String, target: CGDirectDisplayID, source: CGDirectDisplayID,
                           parameters: [String], timeout: TimeInterval = 4) -> Bool {
        runWorker([action, String(target), String(source)] + parameters, timeout: timeout)
    }

    private func modeArguments(_ mode: DisplayModeValue) -> [String] {
        [String(mode.width), String(mode.height), String(mode.pixelWidth),
         String(mode.pixelHeight), String(mode.refreshRate)]
    }

    private func runWorker(_ arguments: [String], output: Pipe? = nil, timeout: TimeInterval = 4) -> Bool {
        guard let executable else { return false }
        let worker = Process()
        worker.executableURL = executable
        worker.arguments = arguments
        if let output { worker.standardOutput = output }
        do { try worker.run() } catch { return false }
        guard Self.waitFor(timeout: timeout, { !worker.isRunning }) else {
            worker.terminate()
            return false
        }
        return worker.terminationStatus == 0
    }

    static func verifyMirror(target: CGDirectDisplayID, source: CGDirectDisplayID, width: Int, height: Int) -> Bool {
        guard CGDisplayMirrorsDisplay(target) == source, CGDisplayVendorNumber(source) == 0x5171,
              let mode = DisplayModes.current(source), mode.width == width, mode.height == height,
              mode.hiDPI, mode.refreshRate == 75 else { return false }
        return true
    }

    static func restoreTarget(_ target: CGDirectDisplayID, from source: CGDirectDisplayID,
                              original: DisplayModeValue) -> Bool {
        detachTarget(target, from: source) && DisplayModes.switchTo(original, on: target)
    }

    static func detachTarget(_ target: CGDirectDisplayID, from source: CGDirectDisplayID) -> Bool {
        guard CGDisplayVendorNumber(target) == 0x10ac, CGDisplayModelNumber(target) == 0xd0da,
              CGDisplayMirrorsDisplay(target) == source || CGDisplayIsInMirrorSet(target) == 0,
              unmirror(target, from: source) else { return false }
        return waitFor { CGDisplayIsInMirrorSet(target) == 0 && CGDisplayIsActive(target) != 0 }
    }

    static func configureMirror(target: CGDirectDisplayID, source: CGDirectDisplayID, width: Int, height: Int) -> Bool {
        guard supportsDesktopSize(width: width, height: height),
              ProcessInfo.processInfo.operatingSystemVersionString.contains("26B131"),
              CGDisplayVendorNumber(target) == 0x10ac, CGDisplayModelNumber(target) == 0xd0da,
              CGDisplayIsInMirrorSet(target) == 0, let timing = DisplayConnectionTiming(),
              let path = timing.connectionPath(on: target), let original = CGDisplayCopyDisplayMode(target) else { return false }
        let desired = DisplayModeValue(width: width, height: height, pixelWidth: width * 2, pixelHeight: height * 2, refreshRate: 75)
        // A fresh WindowServer client can see a source that was created after the app opened.
        guard waitFor({ DisplayModes.current(source) == desired }), CGDisplayVendorNumber(source) == 0x5171,
              let standard = mirrorOutput(for: desired, in: DisplayModes.available(target)),
              let initialOutput = DisplayModes.systemMode(standard, on: target) else { return false }
        var succeeded = false
        defer {
            if !succeeded {
                _ = unmirror(target, from: source)
                _ = DisplayModes.restore(original, on: target)
            }
        }
        guard configure({ CGConfigureDisplayWithDisplayMode($0, target, initialOutput, nil) }),
              configure({ CGConfigureDisplayMirrorOfDisplay($0, target, source) }),
              waitFor({ CGDisplayMirrorsDisplay(target) == source }) else { return false }
        let scaled = !desired.matchesDesktop(of: standard)
        func applyPhysicalOutput() -> Bool {
            guard let output = DisplayModes.systemMode(standard, on: target),
                  configure({ CGConfigureDisplayWithDisplayMode($0, target, output, nil) }) else { return false }
            return waitFor(timeout: scaled ? 0.8 : 1.5, confirmsPhysicalOutput)
        }
        func confirmsPhysicalOutput() -> Bool {
            guard DisplayModes.current(source) == desired, CGDisplayMirrorsDisplay(target) == source,
                  let rate = timing.rate(at: path) else { return false }
            return abs(rate - standard.refreshRate) < 0.005
        }
        if scaled {
            // WindowServer reselects the target timing after a differently sized source joins the mirror.
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        succeeded = applyPhysicalOutput() || (scaled && verifyMirror(target: target, source: source, width: width, height: height)
                                               && applyPhysicalOutput())
        return succeeded
    }

    private func startSource(for mode: DisplayModeValue, executable: URL) -> Source? {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["--quietfacet-virtual-hidpi-host", String(mode.width), String(mode.height)]
        process.standardInput = input
        process.standardOutput = output
        do { try process.run() } catch { return nil }
        let reader = output.fileHandleForReading
        defer { try? reader.close() }
        var pfd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var id: CGDirectDisplayID = 0
        let length = MemoryLayout<CGDirectDisplayID>.size
        guard poll(&pfd, 1, 1_500) == 1, (pfd.revents & Int16(POLLIN)) != 0,
              read(reader.fileDescriptor, &id, length) == length, id != 0 else {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            return nil
        }
        return Source(process: process, input: input.fileHandleForWriting, id: id)
    }

    private static func configure(_ stage: (CGDisplayConfigRef) -> CGError) -> Bool {
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else { return false }
        guard stage(configuration) == .success else {
            CGCancelDisplayConfiguration(configuration)
            return false
        }
        return CGCompleteDisplayConfiguration(configuration, .forSession) == .success
    }

    private static func unmirror(_ target: CGDirectDisplayID, from source: CGDirectDisplayID) -> Bool {
        guard CGDisplayMirrorsDisplay(target) == source else { return true }
        return configure { CGConfigureDisplayMirrorOfDisplay($0, target, kCGNullDirectDisplay) }
    }

    private static func waitFor(timeout: Double = 1.5, _ predicate: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !predicate() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return true
    }
}

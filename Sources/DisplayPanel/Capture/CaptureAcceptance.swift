import AppKit

struct LiveCaptureFrame {
    let raw: CGImage
    let output: CGImage
    let selection: CGRect
    let windowID: CGWindowID?
}

struct LiveCaptureCheck {
    let id = UUID()
    let displayID: CGDirectDisplayID
    let point: CGPoint
    let region: CGRect
    let windowID: CGWindowID
    let finish: (Result<LiveCaptureFrame, Error>) -> Void
    var selectionPresented: (() -> Void)? = nil
}

@MainActor
enum LiveCaptureFixture {
    static func find(in app: NSRunningApplication) async throws -> (
        display: CaptureDisplay, point: CGPoint, region: CGRect, windowID: CGWindowID
    ) {
        for _ in 0..<35 {
            try await Task.sleep(for: .milliseconds(140))
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            for entry in windows {
                guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier,
                      (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                      let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                      let rect = entry[kCGWindowBounds as String] as? [String: Any],
                      let box = CGRect(dictionaryRepresentation: rect as CFDictionary) else { continue }
                let center = CGPoint(x: box.midX, y: box.midY)
                guard let display = CaptureDisplay.all.first(where: { CGDisplayBounds($0.id).contains(center) }) else { continue }
                let global = CGDisplayBounds(display.id)
                let local = CGPoint(x: center.x - global.minX, y: global.maxY - center.y)
                let region = CGRect(x: local.x - 140, y: local.y - 75, width: 280, height: 150)
                    .intersection(display.bounds)
                if region.width > 30, region.height > 30 {
                    return (display, local, region, id)
                }
            }
        }
        throw LiveCaptureError.fixture
    }
}

enum LiveCaptureError: LocalizedError {
    case permission, noPreviousRegion, selection, fixture, timeout

    var errorDescription: String? {
        switch self {
        case .permission: "Screen Recording access is unavailable."
        case .noPreviousRegion: "The live test did not establish a previous region."
        case .selection: "The fixture or region could not be selected."
        case .fixture: "The test window could not be found on the selected display."
        case .timeout: "The live capture did not return a frame in time."
        }
    }
}

private struct CaptureObservation: Codable {
    let mode: String
    let rawWidth: Int?
    let rawHeight: Int?
    let outputWidth: Int?
    let outputHeight: Int?
    let elapsed: Double
    let checks: [String: Bool]
    let issue: String?
}

private struct LiveCaptureReport: Codable {
    let state: String
    let screenRecording: Bool
    let observations: [CaptureObservation]
}

private struct CaptureStressReport: Codable {
    let state: String
    let screenRecording: Bool
    let completedFrames: Int
    let width: Int?
    let height: Int?
    let beforeBytes: UInt64?
    let sampledPeakBytes: UInt64?
    let osPeakBytes: UInt64?
    let settledBytes: UInt64?
    let issue: String?
}

@MainActor
final class CaptureAcceptanceDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var status: NSTextField?
    private var start: NSButton?
    private var active = false
    private var observations: [CaptureObservation] = []
    private var fixtureApp: NSRunningApplication?
    private let coordinator = CaptureCoordinator()
    private var frame: Result<LiveCaptureFrame, Error>?
    private let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    private let stress = Bundle.main.bundleIdentifier == "local.quietfacet.QuietFacet.CaptureStressAcceptance"
    private var completedStress = false
    private let automatic = CommandLine.arguments.contains("--start-acceptance")

    private static let modes: [CaptureMode] = [.region, .previous, .window, .screen, .fixed, .delayed]

    func applicationDidFinishLaunching(_ notification: Notification) {
        let message = NSTextField(wrappingLabelWithString: "")
        message.preferredMaxLayoutWidth = 480
        status = message
        let grant = NSButton(title: local("请求屏幕录制权限", "Request Screen Recording Access"),
                             target: self, action: #selector(requestAccess))
        let settings = NSButton(title: local("打开系统设置", "Open System Settings"),
                                target: self, action: #selector(openSettings))
        let test = NSButton(title: local("开始验收", "Run Verification"), target: self, action: #selector(run))
        start = test
        let buttons = NSStackView(views: [grant, settings, test])
        buttons.spacing = 10
        let stack = NSStackView(views: [message, buttons])
        stack.orientation = .vertical
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 18, bottom: 20, right: 18)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 150),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = stress
            ? local("QuietFacet 连续截图验收", "QuietFacet Capture Stress Verification")
            : local("QuietFacet 截图验收", "QuietFacet Capture Verification")
        window.contentView = stack
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate()
        refreshPermission()
        if automatic && CGPreflightScreenCaptureAccess() {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                run()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !active }
    func applicationDidBecomeActive(_ notification: Notification) { refreshPermission() }
    func applicationWillTerminate(_ notification: Notification) { fixtureApp?.terminate() }

    private func refreshPermission() {
        guard !active, !completedStress, observations.isEmpty else { return }
        let allowed = CGPreflightScreenCaptureAccess()
        start?.isEnabled = allowed
        status?.stringValue = allowed
            ? local("已获得屏幕录制权限。验收只记录尺寸和检查结果，不保存屏幕图像。",
                    "Access is available. Verification records sizes and checks without saving screen images.")
            : local("请授权此应用录制屏幕。若系统提示退出并重新打开，请按系统提示操作。",
                    "Allow this verification app to capture the screen. Reopen it if macOS requires a restart.")
        let state = allowed ? "ready" : "permission_required"
        if stress {
            reportStress(state, frames: 0)
        } else {
            writeReport(state)
        }
    }

    @objc private func requestAccess() {
        _ = CGRequestScreenCaptureAccess()
        refreshPermission()
    }

    @objc private func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func run() {
        guard !active, CGPreflightScreenCaptureAccess() else { refreshPermission(); return }
        active = true
        if stress {
            start?.isEnabled = false
            status?.stringValue = local("正在连续读取 20 帧，请暂时保持测试窗口可见。",
                                        "Capturing 20 frames. Keep the test window visible.")
            reportStress("running", frames: 0)
            Task { await runStressChecks() }
            return
        }
        observations = []
        start?.isEnabled = false
        status?.stringValue = local("正在验收六种模式。请暂时保持测试窗口可见。", "Checking six modes. Keep the test window visible.")
        writeReport("running")
        Task { await runChecks() }
    }

    private func runChecks() async {
        defer {
            fixtureApp?.terminate()
            fixtureApp = nil
            active = false
            start?.isEnabled = true
            if automatic { NSApp.terminate(nil) }
            else { window?.orderFront(nil) }
        }
        do {
            let location = try await openFixture()
            var prior: LiveCaptureFrame?
            var full: LiveCaptureFrame?
            var preferences = AppPreferences()
            preferences.width = 400
            preferences.height = 300
            preferences.delay = 3
            for mode in Self.modes {
                let began = ProcessInfo.processInfo.systemUptime
                frame = nil
                coordinator.start(mode, preferences: preferences, verification: LiveCaptureCheck(
                    displayID: location.display.id, point: location.point, region: location.region,
                    windowID: location.windowID, finish: { [weak self] in self?.frame = $0 }
                ))
                while frame == nil && ProcessInfo.processInfo.systemUptime - began < 18 {
                    try await Task.sleep(for: .milliseconds(60))
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                let current = frame ?? .failure(LiveCaptureError.timeout)
                frame = nil
                coordinator.cancel()
                switch current {
                case .success(let image):
                    let checks = verify(image, mode: mode, screen: location.display,
                                        windowID: location.windowID, previous: prior, full: full, elapsed: elapsed)
                    observations.append(CaptureObservation(mode: mode.rawValue,
                        rawWidth: image.raw.width, rawHeight: image.raw.height,
                        outputWidth: image.output.width, outputHeight: image.output.height,
                        elapsed: elapsed, checks: checks, issue: nil))
                    if mode == .region { prior = image }
                    if mode == .screen { full = image }
                    if mode == .previous { prior = nil }
                    if mode == .delayed { full = nil }
                case .failure(let error):
                    observations.append(CaptureObservation(mode: mode.rawValue, rawWidth: nil, rawHeight: nil,
                        outputWidth: nil, outputHeight: nil, elapsed: elapsed, checks: [:], issue: error.localizedDescription))
                }
                writeReport("running")
            }
            let passes = observations.filter { $0.issue == nil && $0.checks.values.allSatisfy { $0 } }.count
            status?.stringValue = local("完成 \(passes)/6 种模式的实际取帧验收。", "Verified live frames for \(passes)/6 modes.")
            writeReport(passes == 6 ? "passed" : "partial")
        } catch {
            status?.stringValue = error.localizedDescription
            observations.append(CaptureObservation(mode: "fixture", rawWidth: nil, rawHeight: nil,
                outputWidth: nil, outputHeight: nil, elapsed: 0, checks: [:], issue: error.localizedDescription))
            writeReport("failed")
        }
    }

    private func runStressChecks() async {
        var frames = 0
        var size: (Int, Int)?
        var before: UInt64?
        var peak: UInt64?
        var issue: String?
        defer {
            fixtureApp?.terminate()
            fixtureApp = nil
            active = false
            completedStress = true
            start?.isEnabled = true
            if automatic { NSApp.terminate(nil) }
            else { window?.orderFront(nil) }
        }
        do {
            let location = try await openFixture()
            before = PhysicalMemory.currentFootprint()
            for _ in 0..<20 {
                let began = ProcessInfo.processInfo.systemUptime
                frame = nil
                coordinator.start(.screen, preferences: AppPreferences(), verification: LiveCaptureCheck(
                    displayID: location.display.id, point: location.point, region: location.region,
                    windowID: location.windowID, finish: { [weak self] in self?.frame = $0 }
                ))
                while frame == nil && ProcessInfo.processInfo.systemUptime - began < 18 {
                    try await Task.sleep(for: .milliseconds(40))
                }
                let current = frame ?? .failure(LiveCaptureError.timeout)
                frame = nil
                coordinator.cancel()
                let image = try current.get()
                let dimensions = (image.output.width, image.output.height)
                guard dimensions == (image.raw.width, image.raw.height), Self.hasFixtureColors(image.output),
                      size.map({ $0 == dimensions }) ?? true else {
                    throw ScreenCaptureError.invalidFrame
                }
                size = dimensions
                if let memory = PhysicalMemory.currentFootprint() {
                    peak = max(peak ?? 0, memory)
                }
                frames += 1
            }
        } catch { issue = error.localizedDescription }
        frame = nil
        coordinator.cancel()
        try? await Task.sleep(for: .seconds(3))
        let memory = PhysicalMemory.snapshot()
        reportStress(frames == 20 ? "passed" : "partial", frames: frames, size: size, before: before,
                     peak: peak, osPeak: memory?.osPeak, after: memory?.current, issue: issue)
        status?.stringValue = local("完成 \(frames)/20 次真实取帧。", "Captured \(frames)/20 live frames.")
    }

    private func reportStress(_ state: String, frames: Int, size: (Int, Int)? = nil, before: UInt64? = nil,
                              peak: UInt64? = nil, osPeak: UInt64? = nil, after: UInt64? = nil, issue: String? = nil) {
        writeMetadata(CaptureStressReport(state: state, screenRecording: CGPreflightScreenCaptureAccess(),
            completedFrames: frames, width: size?.0, height: size?.1, beforeBytes: before, sampledPeakBytes: peak,
            osPeakBytes: osPeak, settledBytes: after, issue: issue))
    }

    private func openFixture() async throws -> (display: CaptureDisplay, point: CGPoint, region: CGRect, windowID: CGWindowID) {
        guard let fixture = Bundle.main.object(forInfoDictionaryKey: "QuietFacetCaptureFixturePath") as? String else {
            throw LiveCaptureError.fixture
        }
        let opts = NSWorkspace.OpenConfiguration()
        opts.activates = true
        opts.createsNewApplicationInstance = true
        let app = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: fixture), configuration: opts)
        fixtureApp = app
        return try await LiveCaptureFixture.find(in: app)
    }

    private func verify(_ frame: LiveCaptureFrame, mode: CaptureMode, screen: CaptureDisplay,
                        windowID: CGWindowID, previous: LiveCaptureFrame?, full: LiveCaptureFrame?,
                        elapsed: Double) -> [String: Bool] {
        var checks = [
            "nonempty": frame.output.width > 0 && frame.output.height > 0,
            "fixture_colors": Self.hasFixtureColors(frame.output),
        ]
        let sameSize = frame.output.width == frame.raw.width && frame.output.height == frame.raw.height
        switch mode {
        case .region:
            checks["cropped_to_region"] = frame.output.width < frame.raw.width && frame.output.height < frame.raw.height
            let scaleX = CGFloat(frame.raw.width) / screen.bounds.width
            let scaleY = CGFloat(frame.raw.height) / screen.bounds.height
            checks["region_pixel_dimensions"] = abs(CGFloat(frame.output.width) - frame.selection.width * scaleX) <= 1 &&
                abs(CGFloat(frame.output.height) - frame.selection.height * scaleY) <= 1
        case .previous:
            checks["matches_previous_region"] = previous.map { other in
                frame.selection == other.selection && frame.output.width == other.output.width && frame.output.height == other.output.height
            } ?? false
        case .window:
            checks["fixture_window_id"] = frame.windowID == windowID
            checks["full_window_frame"] = sameSize
        case .screen: checks["full_display_frame"] = sameSize
        case .fixed: checks["preset_400_by_300"] = frame.output.width == 400 && frame.output.height == 300
        case .delayed:
            checks["waited_for_countdown"] = elapsed >= 3
            checks["full_display_frame"] = sameSize && full.map {
                frame.output.width == $0.output.width && frame.output.height == $0.output.height
            } == true
        }
        return checks
    }

    static func hasFixtureColors(_ image: CGImage) -> Bool {
        let length = 48
        guard let context = CGContext(data: nil, width: length, height: length, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: length, height: length))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        var red = 0
        var blue = 0
        for y in 0..<length {
            for x in 0..<length {
                let p = y * context.bytesPerRow + x * 4
                if data[p] > 200 && data[p + 1] < 90 && data[p + 2] < 90 { red += 1 }
                if data[p] < 90 && data[p + 1] < 125 && data[p + 2] > 190 { blue += 1 }
            }
        }
        return red >= 3 && blue >= 3
    }

    private func writeReport(_ state: String) {
        writeMetadata(LiveCaptureReport(state: state, screenRecording: CGPreflightScreenCaptureAccess(), observations: observations))
    }

    private func writeMetadata<T: Encodable>(_ report: T) {
        guard let path = Bundle.main.object(forInfoDictionaryKey: "QuietFacetCaptureReportPath") as? String else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(report).write(to: URL(fileURLWithPath: path), options: [.atomic])
        } catch {
            status?.stringValue = error.localizedDescription
        }
    }

    private func local(_ zh: String, _ en: String) -> String { chinese ? zh : en }
}

@MainActor
final class CaptureFixtureDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = Bundle.main.bundleIdentifier == "local.quietfacet.QuietFacet.CrossAppFixture"
            ? "QuietFacet · 按 ⌃⇧W 验收 / Press Control–Shift–W"
            : "QuietFacet Capture Test Pattern"
        window.isReleasedWhenClosed = false
        window.contentView = CapturePatternView()
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate()
    }
}

private final class CapturePatternView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        CGRect(x: 0, y: 0, width: bounds.midX, height: bounds.height).fill()
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        CGRect(x: bounds.midX, y: 0, width: bounds.width - bounds.midX, height: bounds.height).fill()
    }
}

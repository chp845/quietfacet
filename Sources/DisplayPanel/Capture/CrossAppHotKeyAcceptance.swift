import AppKit

@MainActor
final class CrossAppHotKeyAcceptance {
    static let bundleIdentifier = "local.quietfacet.QuietFacet.CrossAppAcceptance"

    private struct Report: Codable {
        let state: String
        let shortcutRegistered: Bool
        let menuHidden: Bool
        let fixtureFrontmost: Bool
        let rawWidth: Int?
        let rawHeight: Int?
        let outputWidth: Int?
        let outputHeight: Int?
        let matchingPixels: Bool?
        let issue: String?
    }

    private let capture: CaptureCoordinator
    private let preferences: () -> AppPreferences
    private let menuHidden: () -> Bool
    private let hideMenu: () -> Void
    private let shortcutRegistered: Bool
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 168),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let message = NSTextField(wrappingLabelWithString: "")
    private var fixture: NSRunningApplication?
    private var check: LiveCaptureCheck?
    private var preparing = false
    private var captureTimeout: Task<Void, Never>?

    init(capture: CaptureCoordinator, preferences: @escaping () -> AppPreferences,
         menuHidden: @escaping () -> Bool, hideMenu: @escaping () -> Void, shortcutRegistered: Bool) {
        self.capture = capture
        self.preferences = preferences
        self.menuHidden = menuHidden
        self.hideMenu = hideMenu
        self.shortcutRegistered = shortcutRegistered
    }

    func show() {
        let authorize = SettingsButton(title: "请求屏幕录制权限", target: nil, action: nil)
            .connect { _ in _ = CGRequestScreenCaptureAccess() }
        let settings = SettingsButton(title: "打开屏幕录制设置", target: nil, action: nil).connect { _ in
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        }
        let start = SettingsButton(title: "开始验收", target: nil, action: nil).connect { [weak self] _ in
            Task { await self?.arm() }
        }
        let quit = SettingsButton(title: "退出验收", target: nil, action: nil)
            .connect { _ in NSApp.terminate(nil) }
        let buttons = NSStackView(views: [authorize, settings, start, quit])
        let stack = NSStackView(views: [message, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 18, bottom: 17, right: 18)
        stack.spacing = 16
        message.preferredMaxLayoutWidth = 460
        panel.title = "QuietFacet 跨应用截图验收"
        panel.isReleasedWhenClosed = false
        panel.contentView = stack
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        refreshStatus()
    }

    func refreshStatus() {
        guard !preparing, fixture == nil else { return }
        if !shortcutRegistered {
            message.stringValue = "⌃⇧W 被其他程序占用，请退出占用它的程序后重新打开验收。"
            write("shortcut_unavailable")
        } else if CGPreflightScreenCaptureAccess() {
            message.stringValue = "点「开始验收」后会自动隐藏图标，打开独立的红蓝测试窗口。请在测试窗口前台按 ⌃⇧W。"
            write("ready")
        } else {
            message.stringValue = "请为此验收应用启用屏幕录制权限，然后点「开始验收」。验收只记录测试图尺寸和比对结果。"
            write("permission_required")
        }
    }

    private func arm() async {
        guard !preparing, fixture == nil, shortcutRegistered, CGPreflightScreenCaptureAccess() else {
            refreshStatus()
            return
        }
        preparing = true
        defer { preparing = false }
        do {
            hideMenu()
            try await Task.sleep(for: .milliseconds(180))
            guard menuHidden() else {
                write("failed", issue: "The native menu action did not hide both entries.")
                return
            }
            guard let path = Bundle.main.object(forInfoDictionaryKey: "QuietFacetCaptureFixturePath") as? String else {
                throw LiveCaptureError.fixture
            }
            panel.orderOut(nil)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = true
            let running = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration)
            fixture = running
            let target = try await LiveCaptureFixture.find(in: running)
            check = LiveCaptureCheck(displayID: target.display.id, point: target.point, region: target.region,
                                     windowID: target.windowID, finish: { [weak self] result in
                self?.finish(result, expectedWindow: target.windowID)
            })
            write("waiting_for_hotkey")
        } catch {
            stop()
            message.stringValue = error.localizedDescription
            panel.makeKeyAndOrderFront(nil)
            write("failed", issue: error.localizedDescription)
        }
    }

    func keyPressed(_ mode: CaptureMode) {
        guard mode == .window, let check, let fixture,
              fixture.processIdentifier != getpid(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier,
              menuHidden() else { return }
        self.check = nil
        write("capturing", foreground: true)
        capture.start(mode, preferences: preferences(), verification: check)
        captureTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            self?.finish(.failure(LiveCaptureError.timeout), expectedWindow: check.windowID)
        }
    }

    private func finish(_ result: Result<LiveCaptureFrame, Error>, expectedWindow: CGWindowID) {
        switch result {
        case let .success(frame):
            let matches = frame.windowID == expectedWindow
                && frame.raw.width == frame.output.width && frame.raw.height == frame.output.height
                && CaptureAcceptanceDelegate.hasFixtureColors(frame.output)
            write(matches ? "passed" : "failed", foreground: true, frame: frame, matches: matches)
        case let .failure(error):
            write("failed", foreground: true, issue: error.localizedDescription)
        }
        stop()
        Task { @MainActor in NSApp.terminate(nil) }
    }

    func stop() {
        captureTimeout?.cancel()
        captureTimeout = nil
        check = nil
        fixture?.terminate()
        fixture = nil
    }

    private func write(_ state: String, foreground: Bool = false, frame: LiveCaptureFrame? = nil,
                       matches: Bool? = nil, issue: String? = nil) {
        guard let output = Bundle.main.object(forInfoDictionaryKey: "QuietFacetCaptureReportPath") as? String else { return }
        let report = Report(state: state, shortcutRegistered: shortcutRegistered, menuHidden: menuHidden(),
                            fixtureFrontmost: foreground, rawWidth: frame?.raw.width, rawHeight: frame?.raw.height,
                            outputWidth: frame?.output.width, outputHeight: frame?.output.height,
                            matchingPixels: matches, issue: issue)
        if let data = try? JSONEncoder().encode(report) {
            try? data.write(to: URL(fileURLWithPath: output), options: .atomic)
        }
    }
}

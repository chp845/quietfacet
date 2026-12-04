import AppKit
import FinderGroupChannel
import UniformTypeIdentifiers

struct RememberedRegion: Codable {
    let display: CGDirectDisplayID
    let bounds: CGSize
    let scale: CGFloat
    let region: CGRect
}

struct CaptureVersion: Equatable {
    private(set) var session = UUID()
    private var revision = 0

    mutating func reset() { self = Self() }
    mutating func change() { revision &+= 1 }
}

@MainActor
final class CaptureCoordinator {
    private let service: any ScreenCapturing
    private let screenRecordingAllowed: () -> Bool
    private var panels: [CapturePanel] = []
    private var editor: CaptureEditor?
    private var imageTask: Task<Void, Never>?
    private var ocrTask: Task<Void, Never>?
    private var resultPanel: CapturePanel?
    private var version = CaptureVersion()
    private var sessionID: UUID { version.session }
    private var preferences = AppPreferences()
    private var rememberedCandidate: RememberedRegion?
    private var editorTarget: (capture: CaptureTarget, area: CGRect)?
    private var scrollSession: ScrollCaptureSession?
    private var originalScrollSelection: CGRect?
    private var pinned: [UUID: CapturePanel] = [:]
    private var modal = false
    private var verification: LiveCaptureCheck?
    private var verifiedRegion: RememberedRegion?

    init(service: any ScreenCapturing = AppleScreenCapture(),
         screenRecordingAllowed: @escaping () -> Bool = CGPreflightScreenCaptureAccess) {
        self.service = service
        self.screenRecordingAllowed = screenRecordingAllowed
    }

    func start(_ mode: CaptureMode, preferences: AppPreferences, visibleStatusMenu: CGWindowID? = nil,
               verification: LiveCaptureCheck? = nil) {
        guard !modal, resultPanel == nil else { return }
        cancel()
        self.verification = verification
        self.preferences = preferences
        guard screenRecordingAllowed() else {
            if let verification { verification.finish(.failure(LiveCaptureError.permission)) }
            else { permissionAlert() }
            return
        }
        let target = verification.flatMap { check in CaptureDisplay.all.first { $0.id == check.displayID } }
        guard let display = verification == nil ? CaptureDisplay.underPointer : target else {
            verification?.finish(.failure(ScreenCaptureError.missingTarget))
            return
        }
        switch mode {
        case .region, .fixed: prepareSelection(mode, startingOn: display, visibleStatusMenu: visibleStatusMenu)
        case .window: showSelection(mode, displays: CaptureDisplay.all)
        case .screen: acquire(display: display, area: display.bounds, window: nil, rememberRegion: false)
        case .previous:
            let previous = verification != nil ? verifiedRegion :
                UserDefaults.standard.data(forKey: "QuietFacet.Region").flatMap {
                    try? JSONDecoder().decode(RememberedRegion.self, from: $0)
                }
            if let old = previous, let match = CaptureDisplay.all.first(where: { $0.id == old.display && $0.bounds.size == old.bounds &&
                   $0.pixelsPerPoint == old.scale && $0.bounds.contains(old.region) }) {
                acquire(display: match, area: old.region, window: nil, rememberRegion: true)
            } else if let verification {
                verification.finish(.failure(LiveCaptureError.noPreviousRegion))
            } else {
                prepareSelection(.region, startingOn: display, visibleStatusMenu: visibleStatusMenu,
                                 note: language.text("上次选区已失效。请拖动选择新区域。",
                                                     "The previous region is unavailable. Drag to select a new one."))
            }
        case .delayed: countdown(display)
        }
    }

    func displaysChanged() {
        if !panels.isEmpty && !modal { cancel() }
    }

    func cancel() {
        scrollSession?.stop()
        scrollSession = nil
        editorTarget = nil
        originalScrollSelection = nil
        imageTask?.cancel()
        imageTask = nil
        dismissOCR()
        version.reset()
        editor = nil
        rememberedCandidate = nil
        verification = nil
        closePanels()
    }

    private var language: InterfaceLanguage { preferences.language }

    private func permissionAlert() {
        let alert = NSAlert()
        alert.messageText = language.text("需要屏幕录制权限", "Screen Recording Access Required")
        alert.informativeText = language.text(
            "在系统设置的「隐私与安全性」中允许 QuietFacet 录制屏幕，然后重试截图。",
            "Allow QuietFacet to capture the screen under Privacy & Security in System Settings, then retry."
        )
        alert.addButton(withTitle: language.text("请求权限", "Request Access"))
        alert.addButton(withTitle: language.text("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: language.text("取消", "Cancel"))
        modal = true
        let choice = alert.runModal()
        modal = false
        if choice == .alertFirstButtonReturn {
            _ = CGRequestScreenCaptureAccess()
        } else if choice == .alertSecondButtonReturn,
                  let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func prepareSelection(_ mode: CaptureMode, startingOn initialDisplay: CaptureDisplay,
                                  visibleStatusMenu: CGWindowID?, note: String? = nil) {
        let displays = [initialDisplay] + CaptureDisplay.all.filter { $0.id != initialDisplay.id }
        let id = sessionID
        imageTask = Task { [weak self] in
            guard let self else { return }
            do {
                // Freeze the desktop while the originating app's transient menus are still visible.
                var frames: [CGDirectDisplayID: CGImage] = [:]
                for display in displays {
                    try Task.checkCancellation()
                    let target = CaptureTarget(display: display.id, window: nil, includedOwnWindow: visibleStatusMenu)
                    frames[display.id] = try await service.capture(target)
                }
                guard !Task.isCancelled, id == sessionID else { return }
                let currentDisplays = CaptureDisplay.all
                guard currentDisplays.count == displays.count,
                      displays.allSatisfy(currentDisplays.contains) else {
                    throw ScreenCaptureError.missingTarget
                }
                showSelection(mode, displays: displays, frames: frames, note: note)
            } catch {
                guard !Task.isCancelled, id == sessionID else { return }
                if let verification { verification.finish(.failure(error)) }
                else { showError(language.text("截图失败", "Capture Failed"), error: error) }
                cancel()
            }
        }
    }

    private func showSelection(_ mode: CaptureMode, displays: [CaptureDisplay],
                               frames: [CGDirectDisplayID: CGImage] = [:], note: String? = nil) {
        let pointerDisplay = CaptureDisplay.underPointer?.id
        for display in displays {
            let fixed = CGSize(width: CGFloat(preferences.width) / display.pixelsPerPoint,
                               height: CGFloat(preferences.height) / display.pixelsPerPoint)
            let help = note ?? (mode == .region
                ? language.text("拖动选择区域 · Esc 取消", "Drag to select a region · Esc to cancel")
                : language.text("点击确认 · Esc 取消", "Click to confirm · Esc to cancel"))
            let frame = frames[display.id]
            let view = CaptureSelectionView(display: display, mode: mode, fixedSize: fixed, help: help,
                                            hintColor: preferences.captureHintColor, frozenFrame: frame) { [weak self] area, window in
                if mode == .window && window == nil { return }
                self?.acquire(display: display, area: area, window: window,
                              rememberRegion: mode != .window, fixed: mode == .fixed, frozenFrame: frame)
            }
            let panel = CapturePanel.overlay(frame: display.frame, view: view) { [weak self] in self?.cancel() }
            panels.append(panel)
            panel.orderFrontRegardless()
            if display.id == pointerDisplay {
                panel.makeKey()
                panel.makeFirstResponder(view)
            }
            if let check = verification, display.id == check.displayID {
                DispatchQueue.main.async { [weak self, weak view] in
                    guard self?.verification?.id == check.id, let view else { return }
                    check.selectionPresented?()
                    if !view.confirmVerification(point: check.point, region: check.region,
                                                 windowID: check.windowID) {
                        check.finish(.failure(LiveCaptureError.selection))
                    }
                }
            }
        }
    }

    private func countdown(_ display: CaptureDisplay) {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 34, weight: .semibold)
        label.alignment = .center
        label.setAccessibilityLabel(language.text("剩余秒数", "Seconds Remaining"))
        let title = NSTextField(labelWithString: language.text("延时全屏", "Timed Capture"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let cancelButton = NSButton(title: language.text("取消", "Cancel"), target: self, action: #selector(cancelCountdown))
        cancelButton.keyEquivalent = "\u{1b}"
        let stack = NSStackView(views: [title, label, cancelButton])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 20, bottom: 14, right: 20)
        let glass = NSGlassEffectView()
        glass.cornerRadius = 20
        glass.effectIsInteractive = true
        glass.contentView = stack
        let frame = CGRect(x: display.frame.midX - 96, y: display.frame.maxY - 180, width: 192, height: 129)
        let panel = CapturePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.cancel = { [weak self] in self?.cancel() }
        panel.contentView = glass
        panels.append(panel)
        panel.makeKeyAndOrderFront(nil)
        let id = sessionID
        imageTask = Task { [weak self] in
            guard let self else { return }
            for remaining in stride(from: max(1, preferences.delay), through: 1, by: -1) {
                label.stringValue = String(remaining)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard id == sessionID, let current = CaptureDisplay.all.first(where: { $0.id == display.id }) else { return }
            acquire(display: current, area: current.bounds, window: nil, rememberRegion: false)
        }
    }

    @objc private func cancelCountdown() { cancel() }

    private func acquire(display: CaptureDisplay, area: CGRect, window: CGWindowID?,
                         rememberRegion: Bool, fixed: Bool = false, frozenFrame: CGImage? = nil) {
        closePanels()
        imageTask?.cancel()
        let id = sessionID
        imageTask = Task { [weak self] in
            guard let self else { return }
            do {
                let target = CaptureTarget(display: display.id, window: window)
                let image: CGImage
                if let frozenFrame {
                    image = frozenFrame
                } else {
                    image = try await service.capture(target)
                }
                guard !Task.isCancelled, id == sessionID, CaptureDisplay.all.contains(where: { $0.id == display.id }) else { return }
                let frame: CGRect
                if window == nil {
                    frame = display.bounds
                } else {
                    let size = CGSize(width: min(display.bounds.width, CGFloat(image.width) / display.pixelsPerPoint),
                                      height: min(display.bounds.height, CGFloat(image.height) / display.pixelsPerPoint))
                    frame = CGRect(x: (display.bounds.width - size.width) / 2,
                                   y: (display.bounds.height - size.height) / 2, width: size.width, height: size.height)
                }
                let selection: CGRect
                if fixed {
                    let scaleX = CGFloat(image.width) / frame.width
                    let scaleY = CGFloat(image.height) / frame.height
                    let width = min(CGFloat(preferences.width), CGFloat(image.width))
                    let height = min(CGFloat(preferences.height), CGFloat(image.height))
                    let x = min(max(0, (area.minX * scaleX).rounded()), CGFloat(image.width) - width)
                    let y = min(max(0, (area.minY * scaleY).rounded()), CGFloat(image.height) - height)
                    selection = CGRect(x: x / scaleX, y: y / scaleY, width: width / scaleX, height: height / scaleY)
                } else {
                    selection = window == nil ? area.intersection(frame) : frame
                }
                guard selection.width >= 1, selection.height >= 1 else { throw ScreenCaptureError.invalidFrame }
                if rememberRegion {
                    rememberedCandidate = RememberedRegion(display: display.id, bounds: display.bounds.size,
                                                          scale: display.pixelsPerPoint, region: selection)
                }
                let rendered = CaptureRender(image: image, frame: frame, selection: selection)
                if let verification {
                    let output = try ImageRenderer.render(rendered)
                    verification.finish(.success(LiveCaptureFrame(raw: image, output: output, selection: selection,
                                                                   windowID: window)))
                    if let candidate = rememberedCandidate {
                        verifiedRegion = candidate
                    }
                    cancel()
                } else if preferences.afterCapture == .copy {
                    try CaptureOutput.copyImage(ImageRenderer.render(rendered))
                    finishOutput(region: selection)
                } else {
                    editorTarget = (target, area)
                    openEditor(rendered, on: display)
                    if preferences.afterCapture == .save { action(.save) }
                }
            } catch {
                guard !Task.isCancelled, id == sessionID else { return }
                if let verification { verification.finish(.failure(error)) }
                else { showError(language.text("截图失败", "Capture Failed"), error: error) }
                cancel()
            }
        }
    }

    private func openEditor(_ source: CaptureRender, on display: CaptureDisplay) {
        let view = CaptureEditor(source: source, canvas: display.bounds, language: language,
                                 allowsScrolling: editorTarget != nil, onChange: { [weak self] in
            self?.version.change()
            self?.dismissOCR()
        }, onAction: { [weak self] in self?.action($0) })
        editor = view
        let panel = CapturePanel.overlay(frame: display.frame, view: view) { [weak self] in self?.cancel() }
        panels.append(panel)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
    }

    private func action(_ action: EditorAction) {
        if action == .cancel { cancel(); return }
        guard !modal, let editor else { return }
        if action == .ocr, resultPanel != nil { return }
        do {
            if action == .scroll {
                try beginScrolling(editor.source)
                return
            }
            let image = try ImageRenderer.render(editor.source)
            switch action {
            case .copy:
                try CaptureOutput.copyImage(image)
                finishOutput(region: editor.source.selection)
            case .save: saveMenu(image, selection: editor.source.selection)
            case .pin:
                pin(image)
                finishOutput(region: editor.source.selection)
            case .ocr: recognize(image)
            case .cancel, .scroll: break
            }
        } catch {
            showError(language.text("无法完成截图操作", "Capture Output Failed"), error: error)
        }
    }

    private func beginScrolling(_ source: CaptureRender) throws {
        guard scrollSession == nil, let editorTarget,
              let display = CaptureDisplay.all.first(where: { $0.id == editorTarget.capture.display }) else { return }
        let viewport = try ScrollCaptureViewport(target: editorTarget.capture, captureArea: editorTarget.area, editor: source)
        let session = try ScrollCaptureSession(viewport: viewport, display: display, first: source.image,
                                               service: service, language: language) { [weak self] result in
            self?.completeScrolling(result, original: source, display: display)
        }
        dismissOCR()
        version.change()
        scrollSession = session
        panels.last?.orderOut(nil)
        session.start()
    }

    private func completeScrolling(_ result: Result<CGImage, Error>?, original: CaptureRender, display: CaptureDisplay) {
        scrollSession?.stop()
        scrollSession = nil
        switch result {
        case let .success(image):
            closePanels()
            editorTarget = nil
            originalScrollSelection = original.selection
            openEditor(scrollingPreview(image, original: original, on: display), on: display)
        case .none, .failure:
            panels.last?.makeKeyAndOrderFront(nil)
            panels.last?.makeFirstResponder(editor)
            if case let .failure(error) = result {
                showError(language.text("无法合成长截图", "Could Not Stitch Scrolling Capture"), error: error)
            }
        }
    }

    private func scrollingPreview(_ image: CGImage, original: CaptureRender, on display: CaptureDisplay) -> CaptureRender {
        let bounds = display.bounds
        let fit = min(1 / display.pixelsPerPoint, (bounds.width - 44) / CGFloat(image.width),
                      (bounds.height - 126) / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
        let frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                           width: size.width, height: size.height)
        var source = CaptureRender(image: image, frame: frame, selection: frame)
        source.radius = original.radius * original.scaleX * fit
        source.shadow = original.shadow
        source.marks = original.marks.filter {
            let spread = max(1, $0.width)
            return $0.box.insetBy(dx: -spread, dy: -spread).intersects(original.selection)
        }.map { mark in
            var mark = mark
            mark.width *= original.scaleX * fit
            mark.points = mark.points.map {
                CGPoint(x: frame.minX + ($0.x - original.selection.minX) * original.scaleX * fit,
                        y: frame.maxY - (original.selection.maxY - $0.y) * original.scaleY * fit)
            }
            return mark
        }
        return source
    }

    private func saveMenu(_ image: CGImage, selection: CGRect) {
        guard let editor, let parent = editor.window else { return }
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.png]
        dialog.prompt = language.text("保存", "Save")
        dialog.nameFieldLabel = language.text("存储为：", "Save As:")
        dialog.nameFieldStringValue = "QuietFacet-\(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash))).png"
        modal = true
        let id = sessionID
        Task {
            defer { modal = false }
            guard id == sessionID else { return }
            let result = await dialog.beginSheetModal(for: parent)
            guard id == sessionID else { return }
            guard result == .OK, let url = dialog.url else {
                parent.makeKeyAndOrderFront(nil)
                parent.makeFirstResponder(editor)
                return
            }
            do {
                try await Task.detached { try CaptureOutput.writeImage(image, to: url) }.value
                if id == sessionID { finishOutput(region: selection) }
            } catch {
                if id == sessionID {
                    showError(language.text("保存 PNG 失败", "Could Not Save PNG"), error: error)
                }
            }
        }
    }

    private func recognize(_ image: CGImage) {
        guard let parent = editor?.window else { return }
        let panel = CapturePanel(contentRect: CGRect(x: 0, y: 0, width: 535, height: 343),
                                 styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = parent.level
        panel.collectionBehavior = parent.collectionBehavior
        panel.title = language.text("文字识别", "Recognized Text")
        panel.cancel = { [weak self] in self?.dismissOCR() }
        let bounds = parent.screen?.visibleFrame ?? parent.frame
        panel.setFrameOrigin(CGPoint(x: bounds.midX - panel.frame.width / 2,
                                     y: bounds.midY - panel.frame.height / 2))
        resultPanel = panel
        updateOCRPanel(panel, text: nil)
        parent.addChildWindow(panel, ordered: .above)
        panel.orderFrontRegardless()
        panel.makeKey()

        let expected = version
        ocrTask = Task { [weak self, weak panel] in
            guard let self, let panel else { return }
            do {
                let text = try await TextRecognizing.recognize(image)
                guard !Task.isCancelled, expected == version else { return }
                updateOCRPanel(panel, text: text)
            } catch {
                guard !Task.isCancelled, expected == version else { return }
                updateOCRPanel(panel, text: nil, failed: true)
            }
            ocrTask = nil
        }
    }

    private func updateOCRPanel(_ panel: CapturePanel, text: String?, failed: Bool = false) {
        let scroll = NSTextView.scrollableTextView()
        let document = scroll.documentView as? NSTextView
        document?.string = text ?? ""
        document?.isEditable = false
        let canCopy = text?.isEmpty == false
        let heading = NSTextField(labelWithString: language.text("OCR 文字识别", "Recognized Text"))
        heading.font = .systemFont(ofSize: 21, weight: .semibold)
        let message: String
        if failed {
            message = language.text("识别失败。返回编辑后可重试。", "Recognition failed. Return to editing to try again.")
        } else if text == nil {
            message = language.text("正在识别文字…", "Recognizing text…")
        } else if canCopy {
            message = language.text("选择文字后可复制选中内容，或复制全部。", "Select text to copy it, or copy everything.")
        } else {
            message = language.text("未识别到文字", "No Text Recognized")
        }
        let feedback = NSTextField(labelWithString: message)
        feedback.textColor = .secondaryLabelColor
        let copy = NSButton(title: language.text("复制全部", "Copy All"), target: self, action: #selector(copyOCR(_:)))
        copy.bezelStyle = .push
        copy.keyEquivalent = "\r"
        copy.isEnabled = canCopy
        let selection = SettingsButton(title: language.text("复制选中", "Copy Selection"), target: nil, action: nil)
            .connect { [weak view = scroll.documentView as? NSTextView] _ in
                guard let view, view.selectedRange().length > 0,
                      let range = Range(view.selectedRange(), in: view.string) else { NSSound.beep(); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(view.string[range]), forType: .string)
            }
        selection.isEnabled = canCopy
        let close = NSButton(title: language.text("返回编辑", "Return to Editing"), target: self, action: #selector(closeOCR))
        let actions = NSStackView(views: [NSView(), close, selection, copy])
        let stack = NSStackView(views: [heading, feedback, scroll, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        scroll.borderType = .bezelBorder
        if let document = scroll.documentView as? NSTextView {
            document.font = .systemFont(ofSize: 14)
            document.textContainerInset = NSSize(width: 10, height: 10)
        }
        let surface = SettingsSurface()
        surface.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 17),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 21),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -21),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            actions.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        panel.contentView = surface
        panel.makeFirstResponder(canCopy ? document : nil)
    }

    @objc private func copyOCR(_ sender: NSButton) {
        guard let value = resultPanel?.contentView?.descendants(of: NSTextView.self).first?.string,
              !value.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    @objc private func closeOCR() {
        dismissOCR()
        editor?.window?.makeKey()
        editor?.window?.makeFirstResponder(editor)
    }

    private func dismissOCR() {
        ocrTask?.cancel()
        ocrTask = nil
        if let panel = resultPanel {
            panel.parent?.removeChildWindow(panel)
            panel.close()
        }
        resultPanel = nil
    }

    private func pin(_ image: CGImage) {
        let display = CaptureDisplay.underPointer
        let scale = min(1, 620 / CGFloat(image.width), 420 / CGFloat(image.height))
        let size = CGSize(width: max(120, CGFloat(image.width) * scale), height: max(90, CGFloat(image.height) * scale))
        let panel = CapturePanel(contentRect: CGRect(x: display?.frame.midX ?? 200, y: display?.frame.midY ?? 200,
                                                     width: size.width, height: size.height),
                                 styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.title = language.text("置顶贴图", "Pinned Capture")
        let view = NSImageView(image: NSImage(cgImage: image, size: .zero))
        view.imageScaling = .scaleProportionallyUpOrDown
        panel.contentView = view
        let id = UUID()
        let close = PinCloser { [weak self] in self?.pinned.removeValue(forKey: id) }
        panel.delegate = close
        pinned[id] = panel
        objc_setAssociatedObject(panel, Unmanaged.passUnretained(panel).toOpaque(), close, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        panel.cancel = { [weak panel] in panel?.close() }
        panel.orderFrontRegardless()
    }

    private func finishOutput(region: CGRect) {
        if let saved = rememberedCandidate, let data = try? JSONEncoder().encode(RememberedRegion(
            display: saved.display, bounds: saved.bounds, scale: saved.scale, region: originalScrollSelection ?? region)) {
            UserDefaults.standard.set(data, forKey: "QuietFacet.Region")
        }
        cancel()
    }

    private func closePanels() {
        for panel in panels { panel.close() }
        panels.removeAll()
    }

    private func showError(_ title: String, error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        if let panel = panels.last {
            alert.beginSheetModal(for: panel)
        } else {
            alert.runModal()
        }
    }
}

private final class PinCloser: NSObject, NSWindowDelegate {
    private let onClose: () -> Void
    init(onClose: @escaping () -> Void) { self.onClose = onClose }
    func windowWillClose(_ notification: Notification) { onClose() }
}

import AppKit
import FinderGroupChannel

struct ScrollCaptureViewport: Sendable {
    let target: CaptureTarget
    let pixels: CGRect
    let screenArea: CGRect

    init(target: CaptureTarget, captureArea: CGRect, editor: CaptureRender) throws {
        let selection = editor.selection.intersection(editor.frame)
        let x0 = ((selection.minX - editor.frame.minX) * editor.scaleX).rounded()
        let x1 = ((selection.maxX - editor.frame.minX) * editor.scaleX).rounded()
        let y0 = ((editor.frame.maxY - selection.maxY) * editor.scaleY).rounded()
        let y1 = ((editor.frame.maxY - selection.minY) * editor.scaleY).rounded()
        guard !selection.isEmpty, x1 - x0 >= 32, y1 - y0 >= 48 else { throw ScrollStitchError.invalidViewport }
        pixels = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        var target = target
        if target.window == nil {
            target.displayRegion = CGRect(x: x0 / editor.scaleX, y: y0 / editor.scaleY,
                                          width: (x1 - x0) / editor.scaleX, height: (y1 - y0) / editor.scaleY)
            screenArea = selection
        } else {
            screenArea = selection.offsetBy(dx: captureArea.minX - editor.frame.minX,
                                            dy: captureArea.minY - editor.frame.minY)
        }
        self.target = target
    }

    func crop(_ image: CGImage) throws -> CGImage {
        guard CGRect(x: 0, y: 0, width: image.width, height: image.height).contains(pixels),
              let result = image.cropping(to: pixels) else { throw ScrollStitchError.invalidViewport }
        return result
    }
}

@MainActor
final class ScrollCaptureSession {
    private let viewport: ScrollCaptureViewport
    private let display: CaptureDisplay
    private let service: any ScreenCapturing
    private let stitcher: ScrollStitcher
    private let language: InterfaceLanguage
    private let onFinish: (Result<CGImage, Error>?) -> Void
    private var outline: CapturePanel?
    private var panel: CapturePanel?
    private var sampling: Task<Void, Never>?
    private var finishing: Task<Void, Never>?
    private var liveFrames: ScrollFrames.Images.Continuation?
    private var done = false
    private let status = NSTextField(labelWithString: "")
    private let dimensions = NSTextField(labelWithString: "")

    init(viewport: ScrollCaptureViewport, display: CaptureDisplay, first: CGImage, service: any ScreenCapturing,
         language: InterfaceLanguage, onFinish: @escaping (Result<CGImage, Error>?) -> Void) throws {
        self.viewport = viewport
        self.display = display
        self.service = service
        self.language = language
        self.onFinish = onFinish
        stitcher = try ScrollStitcher(first: try viewport.crop(first))
        dimensions.stringValue = "\(Int(viewport.pixels.width)) × \(Int(viewport.pixels.height)) px"
    }

    func start() {
        let border = CapturePanel.overlay(frame: display.frame, view: ScrollCaptureBorder(region: viewport.screenArea)) {}
        border.ignoresMouseEvents = true
        border.hidesOnDeactivate = false
        outline = border
        border.orderFrontRegardless()

        let finish = SettingsButton(title: language.text("完成", "Done"), target: nil, action: nil)
            .connect { [weak self] _ in self?.finish() }
        finish.bezelStyle = .push
        finish.keyEquivalent = "\r"
        let cancel = SettingsButton(title: language.text("取消", "Cancel"), target: nil, action: nil)
            .connect { [weak self] _ in self?.cancel() }
        cancel.keyEquivalent = "\u{1b}"
        dimensions.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        status.font = .systemFont(ofSize: 12)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = NSTextField(labelWithString: language.text("滚动长截图", "Scrolling Capture"))
        header.font = .systemFont(ofSize: 14, weight: .semibold)
        let text = NSStackView(views: [header, status])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        let controls = NSStackView(views: [text, NSView(), dimensions, cancel, finish])
        controls.alignment = .centerY
        controls.spacing = 8
        controls.edgeInsets = NSEdgeInsets(top: 9, left: 13, bottom: 9, right: 12)
        let glass = NSGlassEffectView()
        glass.contentView = controls
        glass.cornerRadius = 16
        glass.effectIsInteractive = true
        status.stringValue = language.text("正在准备取帧…", "Preparing scrolling capture…")
        let size = CGSize(width: min(display.frame.width - 24, language.isChinese ? 427 : 500), height: 61)
        let area = viewport.screenArea
        let availableAbove = display.bounds.maxY - area.maxY
        let y = area.minY >= size.height + 15 ? area.minY - size.height - 9
            : (availableAbove >= size.height + 15 ? area.maxY + 9 : display.bounds.minY + 14)
        let origin = CGPoint(x: min(max(12, area.midX - size.width / 2), display.bounds.maxX - size.width - 12),
                             y: y)
        let panel = CapturePanel(contentRect: CGRect(origin: origin, size: size)
            .offsetBy(dx: display.frame.minX, dy: display.frame.minY),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isMovableByWindowBackground = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = glass
        panel.cancel = { [weak self] in self?.cancel() }
        self.panel = panel
        panel.orderFrontRegardless()
        sampling = Task { await self.sample() }
    }

    func stop() {
        done = true
        liveFrames?.finish()
        sampling?.cancel()
        finishing?.cancel()
        panel?.close()
        outline?.close()
        panel = nil
        outline = nil
    }

    private func sample() async {
        do {
            let source = try await service.startScrollFrames(viewport.target)
            liveFrames = source.continuation
            await appendFrames(source.images)
            source.continuation.finish()
            await source.stop()
            liveFrames = nil
        } catch {
            reportCaptureInterruption()
        }
    }

    private func appendFrames(_ images: ScrollFrames.Images) async {
        do {
            var firstFrame = true
            var needsOverlap = false
            for try await frame in images {
                guard !Task.isCancelled else { return }
                let image = viewport.target.window == nil ? frame : try viewport.crop(frame)
                if firstFrame {
                    firstFrame = false
                    status.stringValue = language.text("在选区内向下滚动。", "Scroll down inside the selection.")
                }
                switch try await stitcher.append(image) {
                case .unchanged:
                    if needsOverlap {
                        needsOverlap = false
                        status.stringValue = language.text("已回到重叠处，可以继续向下滚动。", "Overlap restored. Keep scrolling down.")
                    }
                case .appended:
                    needsOverlap = false
                    dimensions.stringValue = "\(image.width) × \(await stitcher.height) px"
                    status.stringValue = language.text("继续向下滚动，或点「完成」。", "Keep scrolling down, or click Done.")
                case .needsOverlap:
                    if !needsOverlap {
                        needsOverlap = true
                        status.stringValue = language.text("请滚回与已截内容重叠的位置。", "Scroll back to a part that overlaps the capture.")
                    }
                case .reachedLimit:
                    status.stringValue = language.text("已达长度上限，可以点「完成」。", "Length limit reached. Click Done to keep the capture.")
                    return
                }
            }
        } catch {
            reportCaptureInterruption()
        }
    }

    private func reportCaptureInterruption() {
        guard !Task.isCancelled else { return }
        status.stringValue = language.text("取帧中断。点「完成」保留已拼接内容。", "Capture interrupted. Click Done to keep the stitched image.")
    }

    private func finish() {
        guard !done else { return }
        done = true
        if let liveFrames { liveFrames.finish() }
        else { sampling?.cancel() }
        finishing = Task {
            await sampling?.value
            guard !Task.isCancelled else { return }
            let result: Result<CGImage, Error>
            do { result = .success(try await stitcher.finish()) } catch { result = .failure(error) }
            if !Task.isCancelled { onFinish(result) }
        }
    }

    private func cancel() {
        stop()
        onFinish(nil)
    }
}

private final class ScrollCaptureBorder: NSView {
    private let region: CGRect

    init(region: CGRect) {
        self.region = region
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setStroke()
        let path = NSBezierPath(rect: region.intersection(bounds).insetBy(dx: 1, dy: 1))
        path.lineWidth = 2
        path.stroke()
    }
}

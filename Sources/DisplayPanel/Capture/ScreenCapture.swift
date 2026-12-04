import AppKit
import FinderGroupChannel
import ScreenCaptureKit
import VideoToolbox

struct CaptureTarget: Sendable {
    let display: CGDirectDisplayID
    let window: CGWindowID?
    var displayRegion: CGRect? = nil
    var includedOwnWindow: CGWindowID? = nil
}

protocol ScreenCapturing: Sendable {
    func capture(_ target: CaptureTarget) async throws -> CGImage
    @MainActor func startScrollFrames(_ target: CaptureTarget) async throws -> ScrollFrames
}

struct ScrollFrames: Sendable {
    typealias Images = AsyncThrowingStream<CGImage, Error>

    let images: Images
    let continuation: Images.Continuation
    let stop: @MainActor @Sendable () async -> Void

    static func pendingFrameCapacity(width: Int, height: Int) -> Int {
        // Keep three queued frames when their BGRA pixels fit in 64 MiB.
        // Keep at least two for bursts of fast scrolling on larger displays.
        let pixelsForThreeFrames = (64 * 1024 * 1024) / (4 * 3)
        return width <= pixelsForThreeFrames / max(height, 1) ? 3 : 2
    }
}

extension ScreenCapturing {
    @MainActor
    func startScrollFrames(_ target: CaptureTarget) async throws -> ScrollFrames {
        let (images, continuation) = ScrollFrames.Images.makeStream(bufferingPolicy: .bufferingNewest(3))
        let producer = Task.detached {
            do {
                while !Task.isCancelled {
                    let image = try await capture(target)
                    if case .terminated = continuation.yield(image) { return }
                    try await Task.sleep(for: .milliseconds(33))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        return ScrollFrames(images: images, continuation: continuation, stop: {
            producer.cancel()
            await producer.value
        })
    }
}

enum ScreenCaptureError: Error {
    case missingTarget, invalidFrame, pasteboard, cannotEncode
}

struct AppleScreenCapture: ScreenCapturing {
    func capture(_ target: CaptureTarget) async throws -> CGImage {
        let (filter, configuration) = try await captureSettings(for: target)
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    @MainActor func startScrollFrames(_ target: CaptureTarget) async throws -> ScrollFrames {
        let (filter, configuration) = try await captureSettings(for: target)
        try Task.checkCancellation()
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 5
        let capacity = ScrollFrames.pendingFrameCapacity(width: configuration.width, height: configuration.height)
        let (images, continuation) = ScrollFrames.Images.makeStream(bufferingPolicy: .bufferingNewest(capacity))
        let output = ScrollStreamOutput(continuation: continuation)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        let sampleQueue = DispatchQueue(label: "QuietFacet.ScrollCapture")
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
        do {
            try await stream.startCapture()
        } catch {
            try? stream.removeStreamOutput(output, type: .screen)
            throw error
        }
        return ScrollFrames(images: images, continuation: continuation, stop: {
            try? await stream.stopCapture()
            try? stream.removeStreamOutput(output, type: .screen)
            await withCheckedContinuation { completed in
                sampleQueue.async { completed.resume() }
            }
        })
    }

    private func captureSettings(for target: CaptureTarget) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == target.display }) else {
            throw ScreenCaptureError.missingTarget
        }
        let configuration = SCStreamConfiguration()
        configuration.showsCursor = false
        configuration.capturesAudio = false
        let filter: SCContentFilter
        if let id = target.window {
            guard let window = content.windows.first(where: { $0.windowID == id }),
                  window.owningApplication?.processID != getpid() else {
                throw ScreenCaptureError.missingTarget
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            configuration.ignoreShadowsSingleWindow = true
        } else {
            let own = content.applications.filter { $0.processID == getpid() }
            let exceptions: [SCWindow]
            if let id = target.includedOwnWindow, !own.isEmpty,
               let window = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == getpid() }) {
                exceptions = [window]
            } else {
                exceptions = []
            }
            filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: exceptions)
        }
        let scale = CGFloat(filter.pointPixelScale)
        let sourceSize: CGSize
        if let region = target.displayRegion, target.window == nil {
            configuration.sourceRect = region
            sourceSize = region.size
        } else {
            sourceSize = filter.contentRect.size
        }
        configuration.width = Int((sourceSize.width * scale).rounded())
        configuration.height = Int((sourceSize.height * scale).rounded())
        guard configuration.width > 0, configuration.height > 0 else { throw ScreenCaptureError.invalidFrame }
        return (filter, configuration)
    }
}

private final class ScrollStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    private let continuation: ScrollFrames.Images.Continuation

    init(continuation: ScrollFrames.Images.Continuation) { self.continuation = continuation }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int,
              status == SCFrameStatus.complete.rawValue || status == SCFrameStatus.started.rawValue,
              let buffer = sample.imageBuffer else { return }
        var image: CGImage?
        if VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image {
            continuation.yield(image)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        continuation.finish(throwing: error)
    }
}

struct CaptureDisplay: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let pixelsPerPoint: CGFloat

    @MainActor
    static var all: [Self] {
        NSScreen.screens.compactMap { screen in
            guard let value = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return Self(id: value.uint32Value, frame: screen.frame, pixelsPerPoint: screen.backingScaleFactor)
        }
    }

    @MainActor
    static var underPointer: Self? {
        let pointer = NSEvent.mouseLocation
        let displays = all
        return displays.first(where: { $0.frame.contains(pointer) }) ?? displays.first
    }

    var bounds: CGRect { CGRect(origin: .zero, size: frame.size) }

    func window(at point: CGPoint) -> (id: CGWindowID, frame: CGRect)? {
        let global = CGDisplayBounds(id)
        let quartz = CGPoint(x: global.minX + point.x, y: global.minY + frame.height - point.y)
        let items = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for item in items {
            guard let number = item[kCGWindowNumber as String] as? NSNumber,
                  let owner = item[kCGWindowOwnerPID as String] as? NSNumber, owner.int32Value != getpid(),
                  (item[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0 > 0,
                  let raw = item[kCGWindowBounds as String] as? [String: Any],
                  let window = CGRect(dictionaryRepresentation: raw as CFDictionary), window.contains(quartz) else { continue }
            let local = CGRect(x: window.minX - global.minX, y: frame.height - (window.maxY - global.minY),
                               width: window.width, height: window.height)
            return (number.uint32Value, local.intersection(bounds))
        }
        return nil
    }
}

final class CapturePanel: NSPanel {
    var cancel: (() -> Void)?
    nonisolated override var canBecomeKey: Bool { true }
    nonisolated override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { cancel?() }

    static func overlay(frame: CGRect, view: NSView, cancellation: @escaping () -> Void) -> CapturePanel {
        let panel = CapturePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.acceptsMouseMovedEvents = true
        panel.contentView = view
        panel.cancel = cancellation
        return panel
    }
}

final class CaptureSelectionView: NSView {
    private let display: CaptureDisplay
    private let mode: CaptureMode
    private let fixedSize: CGSize
    private let help: String
    private let hintColor: CaptureHintColor?
    private let frozenFrame: CGImage?
    private let onSelect: (CGRect, CGWindowID?) -> Void
    private var anchor: CGPoint?
    private var selection: CGRect = .null
    private var targetWindow: CGWindowID?
    private var tracking: NSTrackingArea?

    init(display: CaptureDisplay, mode: CaptureMode, fixedSize: CGSize, help: String, hintColor: CaptureHintColor?,
         frozenFrame: CGImage? = nil, onSelect: @escaping (CGRect, CGWindowID?) -> Void) {
        self.display = display
        self.mode = mode
        self.fixedSize = fixedSize
        self.help = help
        self.hintColor = hintColor
        self.frozenFrame = frozenFrame
        self.onSelect = onSelect
        super.init(frame: display.bounds)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { updateHover(at: point(event)) }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let location = point(event)
        if mode == .region {
            anchor = location
            selection = .null
        } else {
            updateHover(at: location)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        selection = captureRect(anchor, point(event)).intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        anchor = nil
        guard !selection.isNull, selection.width >= 2, selection.height >= 2 else { return }
        onSelect(selection, targetWindow)
    }

    func confirmVerification(point: CGPoint, region: CGRect, windowID: CGWindowID?) -> Bool {
        if mode == .region {
            selection = region.intersection(bounds)
        } else {
            updateHover(at: point)
        }
        guard !selection.isNull, selection.width >= 2, selection.height >= 2,
              mode != .window || (windowID != nil && windowID == targetWindow) else { return false }
        onSelect(selection, targetWindow)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, !selection.isNull, selection.width >= 2, selection.height >= 2 {
            onSelect(selection, targetWindow)
        } else {
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let frozenFrame {
            NSGraphicsContext.current?.cgContext.draw(frozenFrame, in: bounds)
        }
        let path = NSBezierPath(rect: bounds)
        if !selection.isNull { path.appendRect(selection) }
        path.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.42).setFill()
        path.fill()
        if !selection.isNull {
            NSColor.controlAccentColor.setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: 1, dy: 1))
            border.lineWidth = 2
            border.stroke()
            let w = Int((selection.width * display.pixelsPerPoint).rounded())
            let h = Int((selection.height * display.pixelsPerPoint).rounded())
            drawCaptureLabel("\(w) × \(h)", at: CGPoint(x: selection.minX + 5, y: min(selection.maxY + 6, bounds.maxY - 29)))
        }
        drawCaptureLabel(help, at: CGPoint(x: 18, y: 18), foreground: hintColor?.color ?? .white,
                         background: hintColor?.prefersLightBackground == true ? .white : .black)
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private func updateHover(at point: CGPoint) {
        switch mode {
        case .window:
            let hit = display.window(at: point)
            targetWindow = hit?.id
            selection = hit?.frame ?? .null
        case .fixed:
            let width = min(bounds.width, fixedSize.width)
            let height = min(bounds.height, fixedSize.height)
            selection = CGRect(x: min(max(0, point.x - width / 2), bounds.width - width),
                               y: min(max(0, point.y - height / 2), bounds.height - height),
                               width: width, height: height)
        default: return
        }
        needsDisplay = true
    }
}

func captureRect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
}

@MainActor
func drawCaptureLabel(_ value: String, at point: CGPoint, foreground: NSColor = .white,
                      background backgroundColor: NSColor = NSColor.black.withAlphaComponent(0.75)) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
        .foregroundColor: foreground,
    ]
    let size = (value as NSString).size(withAttributes: attributes)
    let background = CGRect(origin: point, size: CGSize(width: size.width + 16, height: size.height + 10))
    backgroundColor.setFill()
    NSBezierPath(roundedRect: background, xRadius: 7, yRadius: 7).fill()
    (value as NSString).draw(at: CGPoint(x: point.x + 8, y: point.y + 5), withAttributes: attributes)
}

import AppKit
import FinderGroupChannel
import ScreenCaptureKit

@MainActor
extension DisplayPanelDelegate {
    func saveWindowPreview(_ window: NSWindow?, named name: String, to directory: URL) async {
        guard let window else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        do {
            let content = try await SCShareableContent.currentProcess
            guard let ownWindow = content.windows.first(where: {
                $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == getpid()
            }) else {
                savePreview(window.contentView?.superview, named: name, to: directory)
                return
            }
            let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
            let configuration = SCStreamConfiguration()
            configuration.ignoreShadowsSingleWindow = true
            configuration.showsCursor = false
            configuration.width = Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded())
            configuration.height = Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded())
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            let bitmap = NSBitmapImageRep(cgImage: image)
            try bitmap.representation(using: .png, properties: [:])?
                .write(to: directory.appending(path: name + ".png"), options: .atomic)
        } catch {
            NSLog("QuietFacet window preview failed: %@", error.localizedDescription)
            savePreview(window.contentView?.superview, named: name, to: directory)
        }
    }

    func savePreview(_ view: NSView?, named name: String, to directory: URL) {
        guard let view else { return }
        view.layoutSubtreeIfNeeded()
        guard !view.bounds.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: directory.appending(path: name + ".png"), options: .atomic)
    }

    func saveCapturePreview(to directory: URL) {
        let bounds = CGRect(x: 0, y: 0, width: 940, height: 570)
        guard let context = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(NSColor(srgbRed: 0.72, green: 0.80, blue: 0.89, alpha: 1).cgColor)
        context.fill(bounds)
        context.setFillColor(NSColor(srgbRed: 0.49, green: 0.65, blue: 0.78, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: bounds.width, height: 206))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 170, y: 149, width: 487, height: 288))
        guard let image = context.makeImage() else { return }
        let selection = CGRect(x: 132, y: 119, width: 574, height: 356)
        let marks = [
            CaptureMark(tool: .text, points: [CGPoint(x: 222, y: 352)], color: .labelColor,
                        width: 11, text: "QuietFacet"),
            CaptureMark(tool: .line, points: [CGPoint(x: 219, y: 325), CGPoint(x: 612, y: 325)], color: .systemBlue, width: 2),
            CaptureMark(tool: .rectangle, points: [CGPoint(x: 218, y: 205), CGPoint(x: 431, y: 286)], color: .systemOrange, width: 3),
        ]
        let source = CaptureRender(image: image, frame: bounds, selection: selection, marks: marks)
        let editor = CaptureEditor(source: source, canvas: bounds, language: preferences.language, onChange: {}) { _ in }
        let sample = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        sample.contentView = editor
        savePreview(editor, named: "capture-editor", to: directory)
    }
}

extension NSView {
    func descendants<View: NSView>(of type: View.Type) -> [View] {
        subviews.flatMap { child in
            (child as? View).map { [$0] } ?? child.descendants(of: type)
        }
    }
}

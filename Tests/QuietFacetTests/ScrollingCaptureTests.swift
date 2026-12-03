import AppKit
import CoreGraphics
import Testing
@testable import DisplayPanel

@Test func scrollingCaptureBuffersFewerFramesFor4K() {
    #expect(ScrollFrames.pendingFrameCapacity(width: 1920, height: 1080) == 3)
    #expect(ScrollFrames.pendingFrameCapacity(width: 3840, height: 2160) == 2)
}

@Test func scrollingCaptureStitchesRowsOnceInTheOriginalOrder() async throws {
    let document = try scrollingDocument(height: 280)
    let first = try viewport(of: document, start: 0)
    let second = try viewport(of: document, start: 31)
    let third = try viewport(of: document, start: 78)
    let stitcher = try ScrollStitcher(first: first)

    #expect(try await stitcher.append(first) == .unchanged)
    #expect(try await stitcher.append(second) == .appended)
    #expect(try await stitcher.append(third) == .appended)
    #expect(try await stitcher.append(second) == .needsOverlap)
    let image = try await stitcher.finish()
    #expect(try await stitcher.finish() === image)
    #expect(image.width == document.width)
    #expect(image.height == 198)
    for row in [0, 30, 79, 119, 120, 150, 151, 197] {
        #expect(try firstPixel(image, row) == firstPixel(document, row))
    }
}

@Test func scrollingCapturePreservesProgressAfterUnmatchedFrames() async throws {
    let document = try scrollingDocument(height: 320)
    let stitcher = try ScrollStitcher(first: viewport(of: document, start: 0))
    #expect(try await stitcher.append(viewport(of: document, start: 170)) == .needsOverlap)
    #expect(await stitcher.height == 120)
    #expect(try await stitcher.append(viewport(of: document, start: 33)) == .appended)
    #expect(await stitcher.height == 153)
}

@Test func scrollingCaptureKeepsShortDistinctOverlapDuringFastScroll() async throws {
    let document = try scrollingDocument(height: 320)
    let stitcher = try ScrollStitcher(first: viewport(of: document, start: 0))
    #expect(try await stitcher.append(viewport(of: document, start: 98)) == .appended)
    #expect(try await stitcher.append(viewport(of: document, start: 193)) == .appended)
    let result = try await stitcher.finish()
    #expect(result.height == 313)
    for row in [119, 120, 217, 218, 312] where row < result.height {
        #expect(try firstPixel(result, row) == firstPixel(document, row))
    }
}

@Test func scrollingViewportUsesTopLeftPixelsAndAppKitWindowPlacement() throws {
    let image = try scrollingDocument(width: 240, height: 280)
    let frame = CGRect(x: 100, y: 90, width: 120, height: 140)
    let selected = CGRect(x: 110, y: 110, width: 80, height: 105)
    let source = CaptureRender(image: image, frame: frame, selection: selected)
    let windowArea = CGRect(x: 30, y: 40, width: 120, height: 140)
    let window = try ScrollCaptureViewport(target: CaptureTarget(display: 1, window: 2),
                                           captureArea: windowArea, editor: source)
    #expect(window.pixels == CGRect(x: 20, y: 30, width: 160, height: 210))
    #expect(window.screenArea == CGRect(x: 40, y: 60, width: 80, height: 105))
    #expect(window.target.displayRegion == nil)
    #expect(try window.crop(image).width == 160)

    let display = try ScrollCaptureViewport(target: CaptureTarget(display: 1, window: nil),
                                            captureArea: frame, editor: source)
    #expect(display.target.displayRegion == CGRect(x: 10, y: 15, width: 80, height: 105))
}

@Test @MainActor func captureToolbarHasIconOnlyCopyAndScrollingAction() throws {
    let image = try scrollingDocument(width: 240, height: 280)
    let canvas = CGRect(x: 0, y: 0, width: 860, height: 600)
    let selection = CGRect(x: 150, y: 150, width: 240, height: 280)
    let source = CaptureRender(image: image, frame: selection, selection: selection)
    var received: EditorAction?
    let editor = CaptureEditor(source: source, canvas: canvas, language: .english, onChange: {}) { received = $0 }
    let buttons = editor.descendants(of: NSButton.self)
    let copy = try #require(buttons.first { $0.toolTip == "Copy & Finish (⌘C)" })
    let scroll = try #require(buttons.first { $0.toolTip == "Scrolling Capture" })
    #expect(copy.title.isEmpty)
    #expect(copy.imagePosition == .imageOnly)
    #expect(copy.image != nil)
    #expect(copy.keyEquivalent == "\r")
    copy.performClick(nil)
    #expect(received == .copy)
    scroll.performClick(nil)
    #expect(received == .scroll)
}

private func scrollingDocument(width: Int = 80, height: Int) throws -> CGImage {
    let data = Data((0..<height).flatMap { row -> [UInt8] in
        let n = UInt32(truncatingIfNeeded: row) &* 2_654_435_761
        let pixel: [UInt8] = [
            UInt8(truncatingIfNeeded: n >> 24), UInt8(truncatingIfNeeded: n >> 16),
            UInt8(truncatingIfNeeded: n >> 8), 255,
        ]
        return (0..<width).flatMap { _ in pixel }
    })
    let provider = try #require(CGDataProvider(data: data as CFData))
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let info = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
    return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: width * 4, space: space, bitmapInfo: info,
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

private func viewport(of image: CGImage, start: Int) throws -> CGImage {
    try #require(image.cropping(to: CGRect(x: 0, y: start, width: image.width, height: 120)))
}

private func firstPixel(_ image: CGImage, _ row: Int) throws -> [UInt8] {
    let data = try #require(image.dataProvider?.data)
    let start = try #require(CFDataGetBytePtr(data))
    return Array(UnsafeBufferPointer(start: start.advanced(by: image.bytesPerRow * row), count: 3))
}

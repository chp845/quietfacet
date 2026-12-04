import AppKit
import Testing
@testable import DisplayPanel

@Test(arguments: [nil, CGWindowID(42)] as [CGWindowID?])
@MainActor func selectingARegionPreservesTheFrameFromBeforeTheOverlay(statusMenu: CGWindowID?) async throws {
    _ = NSApplication.shared
    let display = try #require(CaptureDisplay.underPointer)
    let point = CGPoint(x: display.bounds.midX, y: display.bounds.midY)
    let region = CGRect(x: point.x - 20, y: point.y - 20, width: 40, height: 40)
    let service = MenuCaptureFixture(statusMenu: statusMenu)
    let coordinator = CaptureCoordinator(service: service, screenRecordingAllowed: { true })
    defer { coordinator.cancel() }

    for mode in [CaptureMode.region, .fixed] {
        service.menuVisible = true
        service.menuVisibleAtCapture.removeAll()
        let (results, continuation) = AsyncThrowingStream<LiveCaptureFrame, Error>.makeStream()
        let check = LiveCaptureCheck(displayID: display.id, point: point, region: region, windowID: 0,
                                     finish: { result in
            switch result {
            case let .success(frame):
                continuation.yield(frame)
                continuation.finish()
            case let .failure(error):
                continuation.finish(throwing: error)
            }
        }, selectionPresented: { service.menuVisible = false })
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            continuation.finish(throwing: LiveCaptureError.timeout)
        }
        defer { timeout.cancel() }
        coordinator.start(mode, preferences: AppPreferences(), visibleStatusMenu: statusMenu, verification: check)
        var iterator = results.makeAsyncIterator()
        let result = try await iterator.next()
        let frame = try #require(result)
        let pixels = try #require(frame.output.dataProvider?.data)
        let color = try #require(CFDataGetBytePtr(pixels))
        #expect(service.menuVisibleAtCapture[display.id] == [true])
        #expect(color[0] > color[2])
    }
}

@MainActor
private final class MenuCaptureFixture: ScreenCapturing {
    private let statusMenu: CGWindowID?
    var menuVisible = true
    var menuVisibleAtCapture: [CGDirectDisplayID: [Bool]] = [:]

    init(statusMenu: CGWindowID?) { self.statusMenu = statusMenu }

    func capture(_ target: CaptureTarget) async throws -> CGImage {
        let includesMenu = menuVisible && target.includedOwnWindow == statusMenu
        menuVisibleAtCapture[target.display, default: []].append(includesMenu)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: includesMenu ? 1 : 0, green: 0, blue: includesMenu ? 0 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        return try #require(context.makeImage())
    }
}

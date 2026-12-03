import AppKit
import Carbon
import FinderGroupChannel
import ImageIO
import Testing
@testable import DisplayPanel

@Test func defaultCaptureModesUseDistinctShortcuts() {
    let defaults = AppPreferences()
    #expect(defaults.shortcuts.count == 6)
    #expect(Set(defaults.shortcuts.values.map(\.code)).count == 6)
    #expect(defaults.menuCaptures == [.region, .window, .screen])
}

@Test func preferencesRoundTripDisabledShortcutsAndMenuChoices() throws {
    var original = AppPreferences()
    original.shortcuts[.region] = nil
    original.menuCaptures = []
    original.statusIcon = false
    original.finder.files.swapAt(0, 1)
    let restored = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(original))
    #expect(restored.shortcuts[.region] == nil)
    #expect(restored.shortcuts[.window]?.label == "⌃⇧W")
    #expect(restored.menuCaptures.isEmpty)
    #expect(!restored.statusIcon)
    #expect(restored.finder.files[0].type == .rtf)
}

@Test func captureHintColorRoundTripsAndUsesAReadableBackground() throws {
    var original = AppPreferences()
    original.statusIcon = false
    let legacy = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(AppPreferences.self, from: legacy)
    #expect(decoded.captureHintColor == nil)
    #expect(!decoded.statusIcon)

    let custom = try #require(CaptureHintColor(NSColor(srgbRed: 0.2, green: 0.05, blue: 0.1, alpha: 1)))
    original.captureHintColor = custom
    let restored = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(original))
    #expect(restored.captureHintColor == custom)
    #expect(custom.prefersLightBackground)
    #expect(CaptureHintColor(.white)?.prefersLightBackground == false)
}

@Test func onlyLoginEventsAndExplicitBackgroundArgumentsHideInitialSettings() {
    let open = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
                                     targetDescriptor: nil, returnID: -1, transactionID: 0)
    #expect(!LoginItemLaunch.startsInBackground(arguments: [], event: open))
    #expect(LoginItemLaunch.startsInBackground(arguments: ["--background"], event: nil))
    let loginKey = AEKeyword(keyAELaunchedAsLogInItem)
    open.setParam(NSAppleEventDescriptor(boolean: true), forKeyword: loginKey)
    #expect(LoginItemLaunch.startsInBackground(arguments: [], event: open))

    let legacy = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
                                       targetDescriptor: nil, returnID: -1, transactionID: 0)
    legacy.setParam(NSAppleEventDescriptor(enumCode: loginKey), forKeyword: AEKeyword(keyAEPropData))
    #expect(LoginItemLaunch.startsInBackground(arguments: [], event: legacy))
}

@Test func finderTargetDistinguishesSelectionAndContainer() throws {
    let folder = URL(fileURLWithPath: "/tmp/a '目录", isDirectory: true)
    let file = folder.appending(path: "quoted 文件.txt")
    let container = try #require(FinderTarget(container: folder, selection: nil, selectionIsDirectory: false))
    #expect(container.creationDirectory == folder)
    let selection = try #require(FinderTarget(container: folder, selection: file, selectionIsDirectory: false))
    #expect(selection.path == file)
    #expect(selection.creationDirectory == nil)
    #expect(selection.terminalDirectory.path == folder.path)
    let child = folder.appending(path: "子目录", directoryHint: .isDirectory)
    let directory = try #require(FinderTarget(container: folder, selection: child, selectionIsDirectory: true))
    #expect(directory.creationDirectory == child)
}

@Test func finderMenuItemsDefaultOnAndSaveIndependently() throws {
    var preferences = FinderPreferences()
    let legacy = try JSONEncoder().encode(preferences)
    let restoredLegacy = try JSONDecoder().decode(FinderPreferences.self, from: legacy)
    #expect(FinderMenuEntry.allCases.allSatisfy(restoredLegacy.shows))

    preferences.setVisibility(false, for: .copyPath)
    preferences.setVisibility(false, for: .newFile)
    preferences.setVisibility(true, for: .copyPath)
    let restored = try JSONDecoder().decode(FinderPreferences.self, from: JSONEncoder().encode(preferences))
    #expect(restored.shows(.copyPath))
    #expect(restored.shows(.openTerminal))
    #expect(!restored.shows(.newFile))
}

@Test func desktopMenuRoutingDoesNotAuthorizeTheVolumeRoot() throws {
    let preferences = FinderPreferences()
    let root = URL(filePath: "/", directoryHint: .isDirectory)
    let desktop = try #require(preferences.monitoredDirectories.first { $0.lastPathComponent == "Desktop" })
    #expect(preferences.observationDirectories.contains(root))
    #expect(preferences.permitsMenu(at: desktop))
    #expect(!preferences.permitsMenu(at: root))
    #expect(!preferences.permitsMenu(at: desktop.deletingLastPathComponent().appending(path: "Desktop-Other")))
}

@Test func fileCreationIsExclusiveEvenWhenConcurrent() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "QuietFacetTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let attempts = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
        for _ in 0..<4 {
            group.addTask { (try? FileCreator.create(name: "混合 文字", type: .json, in: directory)) != nil }
        }
        var outcomes: [Bool] = []
        for await result in group { outcomes.append(result) }
        return outcomes
    }
    #expect(attempts.filter { $0 }.count == 1)
    let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(files == ["混合 文字.json"])
    let contents = try Data(contentsOf: directory.appending(path: "混合 文字.json"))
    #expect(String(decoding: contents, as: UTF8.self) == "{}\n")
    #expect(throws: FileCreationError.self) { try FileCreator.create(name: "../invalid", type: .txt, in: directory) }
    #expect(throws: FileCreationError.self) { try FileCreator.create(name: "missing", type: .wps, in: directory) }
}

@Test func fileCreationValidatesNamesAndPreservesMatchingExtensions() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "QuietFacetTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }

    for name in ["", " \n ", ".", "..", "folder/name", "name:other", "name\0other",
                 String(repeating: "文", count: 81)] {
        #expect(throws: FileCreationError.self) { try FileCreator.create(name: name, type: .txt, in: directory) }
    }
    #expect(throws: FileCreationError.self) { try FileCreator.create(name: "缺少模板", type: .wps, in: directory) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

    let existingExtension = try FileCreator.create(name: " 文件.JSON ", type: .json, in: directory)
    #expect(existingExtension.lastPathComponent == "文件.JSON")
    let maximumName = String(repeating: "文", count: 80)
    let addedExtension = try FileCreator.create(name: maximumName, type: .txt, in: directory)
    #expect(addedExtension.lastPathComponent == maximumName + ".txt")
}

@Test func automaticFileCreationUsesAvailableNamesWithoutOverwriting() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "QuietFacetTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }

    let first = try FileCreator.createUntitled(type: .txt, in: directory, language: .chinese)
    #expect(first.lastPathComponent == "未命名.txt")
    let original = Data("existing".utf8)
    try original.write(to: first)
    let names = try await withThrowingTaskGroup(of: String.self) { group in
        for _ in 0..<3 {
            group.addTask {
                try FileCreator.createUntitled(type: .txt, in: directory, language: .chinese).lastPathComponent
            }
        }
        var results: Set<String> = []
        for try await name in group { results.insert(name) }
        return results
    }
    #expect(names == ["未命名 2.txt", "未命名 3.txt", "未命名 4.txt"])
    #expect(try Data(contentsOf: first) == original)
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) == names.union(["未命名.txt"]))
}

@Test @MainActor func rendererCropsBackingPixelsAndKeepsRoundedCornersTransparent() throws {
    let image = try solidImage(width: 80, height: 64)
    let frame = CGRect(x: 0, y: 0, width: 40, height: 32)
    let selection = CGRect(x: 8, y: 7, width: 20, height: 16)
    let render = CaptureRender(image: image, frame: frame, selection: selection, radius: 5)
    let result = try ImageRenderer.render(render)
    #expect(result.width == 40)
    #expect(result.height == 32)
    let bytes = try #require(result.dataProvider?.data)
    #expect(CFDataGetBytePtr(bytes)[3] == 0)
    let png = try CaptureOutput.data(for: result)
    #expect(png.starts(with: [137, 80, 78, 71]))
    let format = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    #expect(CGImageSourceGetCount(format) == 1)
}

@Test @MainActor func rendererHandlesAllAnnotationKindsAndShadow() throws {
    let image = try solidImage(width: 120, height: 120)
    let frame = CGRect(x: 0, y: 0, width: 120, height: 120)
    let marks = MarkTool.allCases.filter { $0 != .select }.map {
        CaptureMark(tool: $0, points: [CGPoint(x: 26, y: 30), CGPoint(x: 62, y: 75)],
                    color: .systemRed, width: 3, text: "2")
    }
    let render = CaptureRender(image: image, frame: frame, selection: frame, marks: marks, radius: 6, shadow: true)
    let result = try ImageRenderer.render(render)
    #expect(result.width > image.width)
    #expect(result.height > image.height)
}

@Test @MainActor func visionRecognizesLocalEnglishAndChineseText() async throws {
    let context = try #require(CGContext(data: nil, width: 760, height: 190, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 760, height: 190))
    let old = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    ("QuietFacet Screen Capture" as NSString).draw(at: CGPoint(x: 20, y: 103), withAttributes: [
        .font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black,
    ])
    ("截图文字识别" as NSString).draw(at: CGPoint(x: 20, y: 33), withAttributes: [
        .font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black,
    ])
    NSGraphicsContext.current = old
    let image = try #require(context.makeImage())
    let result = try await TextRecognizing.recognize(image)
    #expect(result.localizedCaseInsensitiveContains("quietfacet"))
    #expect(result.contains("文字") || result.contains("截图"))
}

private func solidImage(width: Int, height: Int) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.5, green: 0.6, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

@Test @MainActor func nativePasteboardStoresTheRenderedPNG() throws {
    let image = try solidImage(width: 16, height: 16)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try CaptureOutput.copyImage(image, on: board)
    let png = try #require(board.data(forType: .png))
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    #expect(CGImageSourceGetCount(source) == 1)
}

@Test @MainActor func registrarRetainsPreviousBindingOnConflict() throws {
    let registrar = ShortcutRegistrar()
    defer { registrar.stop() }
    let first = KeyChord(code: 79, modifiers: 0x1900, key: "F18")
    let second = KeyChord(code: 80, modifiers: 0x1900, key: "F19")
    try registrar.replace(.region, with: first)
    try registrar.replace(.window, with: second)
    #expect(throws: (any Error).self) { try registrar.replace(.region, with: second) }
    #expect(throws: (any Error).self) { try registrar.replace(.screen, with: first) }
    try registrar.replace(.region, with: nil)
    try registrar.replace(.screen, with: first)
}

@Test func finderRequestsAreClaimedOnceAcrossConcurrentConsumers() async throws {
    let container = FileManager.default.temporaryDirectory.appending(path: "QuietFacetInbox-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let producer = FinderSnapshotStore(container: container)
    let request = FinderActionRequest(action: .create, directory: container, type: .txt)
    let wake = try producer.enqueue(request)
    #expect(wake.scheme == FinderSnapshotStore.urlScheme)
    #expect(wake.host == "request")
    #expect(wake.path == "/" + request.requestID.uuidString)
    let results = await withTaskGroup(of: UUID?.self, returning: [UUID].self) { consumers in
        for _ in 0..<8 {
            consumers.addTask {
                try? FinderSnapshotStore(container: container).claim(request.requestID).requestID
            }
        }
        var values: [UUID] = []
        for await id in consumers {
            if let id { values.append(id) }
        }
        return values
    }
    #expect(results == [request.requestID])
    let queue = container.appending(path: "Finder/Requests")
    #expect(try FileManager.default.contentsOfDirectory(atPath: queue.path).isEmpty)
}

@Test func finderChannelRejectsAnExpiredOrMalformedRequest() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: "QuietFacetInbox-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let store = FinderSnapshotStore(container: container)
    let old = FinderActionRequest(action: .terminal, directory: container, createdAt: .now.addingTimeInterval(-360))
    _ = try store.enqueue(old)
    #expect(throws: FinderGroupError.self) { try store.claim(old.requestID) }
    let malformed = FinderActionRequest(action: .create, directory: container)
    _ = try store.enqueue(malformed)
    #expect(throws: FinderGroupError.self) { try store.claim(malformed.requestID) }
    let queue = container.appending(path: "Finder/Requests")
    #expect(try FileManager.default.contentsOfDirectory(atPath: queue.path).isEmpty)
}

@Test func heldShortcutFiresOnceAndRecordingSuppressesTheChord() {
    var gate = ShortcutPressGate()
    let deliveries = [
        gate.deliver(11, released: false, recording: false),
        gate.deliver(11, released: false, recording: false),
        gate.deliver(11, released: true, recording: false),
        gate.deliver(11, released: false, recording: false),
        gate.deliver(22, released: false, recording: true),
        gate.deliver(22, released: false, recording: false),
        gate.deliver(22, released: true, recording: false),
        gate.deliver(22, released: false, recording: false),
    ]
    #expect(deliveries == [true, false, false, true, false, false, false, true])
}

@Test func terminalLaunchArgumentsTreatDirectoryAsDataAndFallBackFromTabs() throws {
    let folder = URL(fileURLWithPath: "/tmp/QuietFacet 空格 ' \" % + # &", isDirectory: true)
    let kitty = try TerminalLaunchPlan.make(choice: .kitty, folder: folder, preferTab: true, hasWindow: true,
                                            acceptsFolder: false, registeredSchemes: [])
    #expect(kitty.delivery == .newInstance(arguments: ["--directory", folder.path]))
    #expect(kitty.disposition == .requestedWindow)
    let ghostty = try TerminalLaunchPlan.make(choice: .ghostty, folder: folder, preferTab: false, hasWindow: false,
                                              acceptsFolder: false, registeredSchemes: [])
    #expect(ghostty.delivery == .newInstance(arguments: ["--working-directory=" + folder.path]))
    for hasWindow in [false, true] {
        let warp = try TerminalLaunchPlan.make(choice: .warp, folder: folder, preferTab: true, hasWindow: hasWindow,
                                               acceptsFolder: false, registeredSchemes: ["warp"])
        guard case .openURL(let url) = warp.delivery else { Issue.record("Missing Warp URL"); return }
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == folder.path)
        #expect(url.path == (hasWindow ? "/new_tab" : "/new_window"))
        #expect(warp.disposition == (hasWindow ? .requestedTab : .requestedWindow))
    }
    #expect(throws: FileCreationError.self) {
        try TerminalLaunchPlan.make(choice: .prompt, folder: folder, preferTab: true, hasWindow: true,
                                    acceptsFolder: false, registeredSchemes: [])
    }
}

@Test func fileCreatorRejectsReadOnlyAndMissingDirectoriesWithoutLeavingFiles() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: "QuietFacetPermission-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: base) }
    let missing = base.appending(path: "missing")
    #expect(throws: FileCreationError.self) {
        try FileCreator.create(name: "example", type: .txt, in: missing)
    }
    let readOnly = base.appending(path: "readonly")
    try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnly.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnly.path) }
    if geteuid() != 0 {
        #expect(throws: (any Error).self) {
            try FileCreator.create(name: "blocked", type: .txt, in: readOnly)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: readOnly.path).isEmpty)
    }
    let created = try FileCreator.create(name: " υπάρχον.TXT ", type: .txt, in: base)
    #expect(created.lastPathComponent == "υπάρχον.TXT")
}

@Test @MainActor func undoRestoresOnlyEditsInReverseOrder() throws {
    let image = try solidImage(width: 100, height: 100)
    let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
    var render = CaptureRender(image: image, frame: bounds, selection: bounds)
    var history = CaptureEditHistory()
    history.record(render)
    render.marks = [CaptureMark(tool: .mosaic, points: [CGPoint(x: 2, y: 3), CGPoint(x: 59, y: 64)],
                                color: .black, width: 8, text: "")]
    history.record(render)
    render.selection = CGRect(x: 12, y: 15, width: 42, height: 60)
    render.radius = 6
    render.shadow = true
    let first = history.restore(into: &render)
    #expect(first)
    #expect(render.selection == bounds)
    #expect(render.marks.count == 1)
    #expect(render.radius == 0 && !render.shadow)
    let second = history.restore(into: &render)
    #expect(second)
    #expect(render.marks.isEmpty && history.isEmpty)
    #expect(render.image === image)
}

@Test func captureResultVersionsInvalidateAfterEditOrSessionReplacement() {
    var version = CaptureVersion()
    let first = version
    version.change()
    #expect(version != first)
    #expect(version.session == first.session)
    let edited = version
    version.reset()
    #expect(version != edited)
    #expect(version.session != edited.session)
}

private struct OCRFixtureCapture: ScreenCapturing {
    let image: CGImage
    func capture(_ target: CaptureTarget) async throws -> CGImage { image }
}

@MainActor
@Test func screenshotOCRKeepsOneVisiblePanelFromClickToResult() async throws {
    let app = NSApplication.shared
    let bounds = CGRect(x: 0, y: 0, width: 820, height: 180)
    let image = NSImage(size: bounds.size, flipped: false) { rect in
        NSColor.white.setFill()
        rect.fill()
        ("QuietFacet OCR" as NSString).draw(at: CGPoint(x: 30, y: 60), withAttributes: [
            .font: NSFont.systemFont(ofSize: 52), .foregroundColor: NSColor.black,
        ])
        return true
    }
    var rect = bounds
    let rendered = try #require(image.cgImage(forProposedRect: &rect, context: nil, hints: nil))
    let capture = CaptureCoordinator(service: OCRFixtureCapture(image: rendered), screenRecordingAllowed: { true })
    defer { capture.cancel() }
    var preferences = AppPreferences()
    preferences.language = .english
    capture.start(.screen, preferences: preferences)
    for _ in 0..<100 where !app.windows.contains(where: { $0.contentView is CaptureEditor }) {
        try await Task.sleep(for: .milliseconds(20))
    }
    let editor = try #require(app.windows.first { $0.contentView is CaptureEditor })
    let ocr = try #require(editor.contentView?.descendants(of: NSButton.self).first { $0.toolTip == "Recognize Text" })
    let clipboard = NSPasteboard.general.changeCount
    #expect(app.sendAction(try #require(ocr.action), to: ocr.target, from: ocr))
    let panel = try #require(editor.childWindows?.first)
    #expect(panel.isVisible)
    #expect(panel.contentView?.descendants(of: NSTextField.self).contains { $0.stringValue == "Recognizing text…" } == true)
    _ = app.sendAction(try #require(ocr.action), to: ocr.target, from: ocr)
    #expect(editor.childWindows?.first === panel)
    for _ in 0..<125 {
        if panel.contentView?.descendants(of: NSTextView.self).first?.string.isEmpty == false { break }
        try await Task.sleep(for: .milliseconds(40))
    }
    #expect(panel.contentView?.descendants(of: NSTextView.self).first?.string.contains("QuietFacet OCR") == true)
    #expect(NSPasteboard.general.changeCount == clipboard)
    let close = try #require(panel.contentView?.descendants(of: NSButton.self).first { $0.title == "Return to Editing" })
    _ = app.sendAction(try #require(close.action), to: close.target, from: close)
    #expect(!panel.isVisible && editor.isVisible && editor.childWindows?.isEmpty != false)
}

@MainActor
@Test func displayChoicesStayExpandedDuringRefreshAndUseTheLatestAction() throws {
    let choice = DisplayChoiceRow()
    choice.configure(title: "Refresh Rate", ui: DisplayPanelDelegate())
    choice.updateOptions(["60 Hz", "100 Hz"], selected: 1, enabled: true) { _ in }
    let button = try #require(choice.descendants(of: NSButton.self).first { $0.title == "100 Hz" })
    button.performClick(nil)
    let table = try #require(choice.descendants(of: NSTableView.self).first)
    #expect(!table.isHiddenOrHasHiddenAncestor)
    #expect(table.numberOfRows == 2)
    #expect(table.selectedRow == 1)
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    var selected: Int?
    choice.updateOptions(["60 Hz", "100 Hz"], selected: 1, enabled: true) { selected = $0 }
    #expect(!table.isHiddenOrHasHiddenAncestor)
    #expect(table.selectedRow == 0)
    let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                              timestamp: 0, windowNumber: 0, context: nil, characters: "\r",
                                              charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    table.keyDown(with: enter)
    #expect(selected == 0)
    #expect(table.enclosingScrollView?.isHidden == true)
    choice.updateOptions([], selected: nil, enabled: true) { _ in }
    #expect(button.title == "—")
    #expect(!button.isEnabled)
}

@MainActor
@Test func displayConfigurationDecodesLegacyModesAndKeepsHiDPIPreferenceSeparate() throws {
    let legacy = Data("""
        {"mode":{"width":1920,"height":1080,"pixelWidth":1920,"pixelHeight":1080,"refreshRate":60},
         "allowForcedHDR":false,"automaticRestore":true}
        """.utf8)
    var settings = try JSONDecoder().decode(DisplayConfigurationController.Settings.self, from: legacy)
    #expect(settings.prefersHiDPI == nil)
    settings.prefersHiDPI = true
    let data = try JSONEncoder().encode(settings)
    let saved = try JSONDecoder().decode(DisplayConfigurationController.Settings.self, from: data)
    #expect(saved.prefersHiDPI == true)
    #expect(saved.mode?.hiDPI == false)
}

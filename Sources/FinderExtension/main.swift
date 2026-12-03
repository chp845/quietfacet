import AppKit
import FinderGroupChannel
import FinderSync
import OSLog
import UniformTypeIdentifiers

@objc(QuietFacetFinderController)
final class QuietFacetFinderController: FIFinderSync {
    private let log = Logger(subsystem: "local.quietfacet.QuietFacet.finder", category: "FinderSync")
    private let snapshotLock = NSLock()
    private let directoryLock = NSLock()
    private var snapshot: FinderSettingsSnapshot?
    private var registeredDirectories: Set<URL>?
    private let store = try? FinderSnapshotStore(bundle: Bundle(for: QuietFacetFinderController.self))
    private let acceptancePath = Bundle(for: QuietFacetFinderController.self)
        .object(forInfoDictionaryKey: "QuietFacetFinderAcceptancePath") as? String
    private var fallback: FinderPreferences {
        var defaults = FinderPreferences()
        defaults.externalVolumes = false
        return defaults
    }

    override init() {
        super.init()
        updateConfiguration()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(settingsChanged(_:)),
            name: .init("local.quietfacet.finder-settings"), object: nil, suspensionBehavior: .coalesce
        )
        for event in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(volumeChanged(_:)), name: event, object: nil
            )
        }
        log.notice("QuietFacet Finder extension initialized")
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func settingsChanged(_ notification: Notification) { updateConfiguration() }

    @objc private func volumeChanged(_ notification: Notification) {
        if synchronizeConfiguration()?.preferences.externalVolumes == true { updateConfiguration() }
    }

    override func beginObservingDirectory(at url: URL) {
        log.notice("QuietFacet observed a configured Finder directory")
    }

    private func updateConfiguration() {
        let preferences = synchronizeConfiguration()?.preferences ?? fallback
        let urls = preferences.observationDirectories
        directoryLock.withLock {
            guard registeredDirectories != urls else { return }
            FIFinderSyncController.default().directoryURLs = urls
            registeredDirectories = urls
            log.notice("QuietFacet registered \(urls.count, privacy: .public) Finder directories")
        }
    }

    private func synchronizeConfiguration() -> FinderSettingsSnapshot? {
        snapshotLock.withLock {
            if let replacement = try? store?.read() { snapshot = replacement }
            return snapshot
        }
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        log.notice("Finder requested menu kind \(menuKind.rawValue, privacy: .public)")
        guard menuKind == .contextualMenuForContainer || menuKind == .contextualMenuForItems else { return nil }
        let snapshot = synchronizeConfiguration()
        let settings = snapshot?.preferences ?? fallback
        let language = snapshot?.language ?? .system
        guard settings.enabled else {
            log.notice("Skipped Finder menu because it is disabled in QuietFacet settings")
            return nil
        }

        let controller = FIFinderSyncController.default()
        let container = controller.targetedURL()
        let items = menuKind == .contextualMenuForItems ? controller.selectedItemURLs() ?? [] : []
        guard items.count <= 1 else {
            log.notice("Skipped Finder menu for multiple selected items")
            return nil
        }
        let selection = items.first ?? (menuKind == .contextualMenuForItems ? container : nil)
        guard let path = selection ?? container, settings.permitsMenu(at: path) else {
            log.notice("Skipped Finder menu outside the configured folders")
            return nil
        }
        let directory = selection?.hasDirectoryPath == true ||
            (try? selection?.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        guard let target = FinderTarget(container: container, selection: selection,
                                        selectionIsDirectory: directory) else {
            log.notice("Skipped Finder menu because Finder provided no usable file URL")
            return nil
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let canDispatch = snapshot != nil
        let terminalTitle = language.text("在 \(settings.terminal.title) 中打开", "Open in \(settings.terminal.title)")
        if canDispatch, settings.shows(.openTerminal) {
            let item = item(menu, name: terminalTitle, action: #selector(openTerminal))
            item.isEnabled = snapshot?.terminalReady ?? (settings.terminal == .terminal)
            if !settings.hideMainIcons {
                if !settings.terminalSymbol,
                   let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: settings.terminal.bundleIdentifier) {
                    item.image = NSWorkspace.shared.icon(forFile: app.path)
                } else {
                    item.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: terminalTitle)
                }
            }
        }
        let isAcceptanceItem = target.path.standardizedFileURL.path == acceptancePath
        let copyTitle = isAcceptanceItem ? language.text("QuietFacet · 拷贝路径", "QuietFacet · Copy Path")
                                        : language.text("拷贝路径", "Copy Path")
        if settings.shows(.copyPath) {
            let copy = item(menu, name: copyTitle, action: #selector(copyPath))
            if !settings.hideMainIcons { copy.image = finderCopyPathIcon() }
        }

        if settings.shows(.newFile), target.creationDirectory != nil, let snapshot {
            let templates = settings.files.filter { $0.enabled && snapshot.availableTemplates.contains($0.type) }
            if !templates.isEmpty {
                let name = language.text("新建文件", "New File")
                let parent = NSMenuItem(title: name, action: nil, keyEquivalent: "")
                if !settings.hideMainIcons { parent.image = finderNewFileIcon() }
                let sub = NSMenu(title: name)
                if settings.windowEntry {
                    let title = language.text("通过窗口新建…", "New File Dialog…")
                    let direct = item(menu, name: title, action: #selector(createWithDialog))
                    let nested = item(sub, name: title, action: #selector(createWithDialog))
                    if !settings.hideMainIcons { direct.image = NSImage(systemSymbolName: "rectangle.badge.plus", accessibilityDescription: title) }
                    if !settings.hideSubmenuIcons { nested.image = NSImage(systemSymbolName: "rectangle.badge.plus", accessibilityDescription: title) }
                }
                for entry in templates {
                    let action = creationAction(for: entry.type)
                    let nested = item(sub, name: entry.title(language), action: action)
                    if !settings.hideSubmenuIcons { nested.image = icon(entry.type) }
                    if entry.topLevel {
                        let direct = item(menu, name: entry.title(language), action: action)
                        if !settings.hideMainIcons { direct.image = icon(entry.type) }
                    }
                }
                parent.submenu = sub
                menu.addItem(parent)
            }
        }
        guard !menu.items.isEmpty else { return nil }
        if isAcceptanceItem { log.notice("QuietFacet returned Finder acceptance menu") }
        else { log.notice("QuietFacet returned Finder context menu") }
        return menu
    }

    private func icon(_ type: FileTemplate) -> NSImage {
        let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: type.rawValue) ?? .data)
        let copy = icon.copy() as? NSImage ?? icon
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }

    private func item(_ menu: NSMenu, name: String, action: Selector) -> NSMenuItem {
        let item = menu.addItem(withTitle: name, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    // Finder supplies the target again when invoking a menu action.
    private func actionTarget(for entry: FinderMenuEntry) -> URL? {
        let settings = synchronizeConfiguration()?.preferences ?? fallback
        guard settings.enabled, settings.shows(entry),
              let url = FIFinderSyncController.default().targetedURL(), settings.permitsMenu(at: url) else {
            log.error("Finder action has no file target")
            return nil
        }
        return url
    }

    @objc private func copyPath() {
        guard let url = actionTarget(for: .copyPath) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(url.path, forType: .string), board.string(forType: .string) == url.path else {
            log.error("Could not write Finder path to the pasteboard")
            return
        }
        if url.standardizedFileURL.path == acceptancePath { log.notice("QuietFacet copied Finder acceptance path") }
        else { log.notice("QuietFacet copied Finder path") }
    }

    @objc private func openTerminal() {
        guard let target = actionTarget(for: .openTerminal) else { return }
        let directory = target.hasDirectoryPath || (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        submit(FinderActionRequest(action: .terminal, directory: directory ? target : target.deletingLastPathComponent()))
    }

    @objc private func createWithDialog() { createFile(nil) }
    @objc private func createText() { createFile(.txt) }
    @objc private func createRichText() { createFile(.rtf) }
    @objc private func createJSON() { createFile(.json) }
    @objc private func createMarkdown() { createFile(.md) }
    @objc private func createHTML() { createFile(.html) }
    @objc private func createWord() { createFile(.docx) }
    @objc private func createExcel() { createFile(.xlsx) }
    @objc private func createPowerPoint() { createFile(.pptx) }
    @objc private func createPages() { createFile(.pages) }
    @objc private func createNumbers() { createFile(.numbers) }
    @objc private func createKeynote() { createFile(.key) }
    @objc private func createWPSDocument() { createFile(.wps) }
    @objc private func createWPSSpreadsheet() { createFile(.et) }
    @objc private func createWPSPresentation() { createFile(.dps) }

    private func creationAction(for type: FileTemplate) -> Selector {
        switch type {
        case .txt: #selector(createText)
        case .rtf: #selector(createRichText)
        case .json: #selector(createJSON)
        case .md: #selector(createMarkdown)
        case .html: #selector(createHTML)
        case .docx: #selector(createWord)
        case .xlsx: #selector(createExcel)
        case .pptx: #selector(createPowerPoint)
        case .pages: #selector(createPages)
        case .numbers: #selector(createNumbers)
        case .key: #selector(createKeynote)
        case .wps: #selector(createWPSDocument)
        case .et: #selector(createWPSSpreadsheet)
        case .dps: #selector(createWPSPresentation)
        }
    }

    private func createFile(_ type: FileTemplate?) {
        guard let target = actionTarget(for: .newFile) else { return }
        submit(FinderActionRequest(action: type == nil ? .createWindow : .create, directory: target, type: type))
    }

    private func submit(_ request: FinderActionRequest) {
        guard let store else {
            log.error("Finder request store is unavailable")
            return
        }
        do {
            let url = try store.enqueue(request)
            log.notice("Queued Finder action \(request.action.rawValue, privacy: .public)")
            wake(url)
        } catch { log.error("Could not publish Finder request") }
    }

    private func wake(_ url: URL) {
        let container = Bundle(for: QuietFacetFinderController.self).bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        NSWorkspace.shared.open([url], withApplicationAt: container, configuration: .init()) { [log] _, error in
            if error != nil { log.error("Could not open QuietFacet from Finder") }
        }
    }
}

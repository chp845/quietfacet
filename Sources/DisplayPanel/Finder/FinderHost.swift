import AppKit
import FinderGroupChannel
import OSLog

enum FileCreationError: Error { case invalidName, unavailableTemplate, invalidDirectory, unsupportedTerminal }

enum FileCreator {
    private static var templateDirectory: URL? {
        Bundle.main.resourceURL?.appending(path: "FileTemplates", directoryHint: .isDirectory)
    }

    static var availableTemplates: Set<FileTemplate> {
        let inline: Set<FileTemplate> = [.txt, .rtf, .json, .md, .html]
        guard let directory = templateDirectory else { return inline }
        return inline.union(FileTemplate.allCases.filter {
            FileManager.default.fileExists(atPath: directory.appending(path: "blank." + $0.rawValue).path)
        })
    }

    static func create(name: String, type: FileTemplate, in directory: URL) throws -> URL {
        var validated = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !validated.isEmpty, validated != ".", validated != "..", validated.utf8.count <= 240,
              !validated.contains("/"), !validated.contains(":"), !validated.contains("\0") else {
            throw FileCreationError.invalidName
        }
        if validated.pathExtension.lowercased() != type.rawValue { validated += "." + type.rawValue }
        let destination = directory.appending(path: validated)
        return try withPreparedTemplate(type, in: directory) { temporary in
            try publish(temporary, to: destination)
            return destination
        }
    }

    static func createUntitled(type: FileTemplate, in directory: URL, language: InterfaceLanguage) throws -> URL {
        let base = language.text("未命名", "Untitled")
        return try withPreparedTemplate(type, in: directory) { temporary in
            for index in 1...Int.max {
                let name = index == 1 ? base : "\(base) \(index)"
                let destination = directory.appending(path: name).appendingPathExtension(type.rawValue)
                do {
                    try publish(temporary, to: destination)
                    return destination
                } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
                    continue
                }
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EEXIST))
        }
    }

    private static func withPreparedTemplate(_ type: FileTemplate, in directory: URL,
                                             perform: (URL) throws -> URL) throws -> URL {
        try verifyDirectory(directory)
        let temporary = directory.appending(path: ".quietfacet-" + UUID().uuidString)
        let contents: Data
        switch type {
        case .txt, .md: contents = Data()
        case .rtf: contents = Data("{\\rtf1\\ansi\\deff0 {\\fonttbl {\\f0 Helvetica;}}\\f0\\fs24 }\n".utf8)
        case .json: contents = Data("{}\n".utf8)
        case .html:
            contents = Data("<!doctype html>\n<html lang=\"en\"><meta charset=\"utf-8\"><title>Untitled</title><body></body></html>\n".utf8)
        default:
            guard let url = templateDirectory?.appending(path: "blank." + type.rawValue),
                  FileManager.default.fileExists(atPath: url.path) else { throw FileCreationError.unavailableTemplate }
            contents = try Data(contentsOf: url)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try contents.write(to: temporary, options: .withoutOverwriting)
        return try perform(temporary)
    }

    private static func publish(_ temporary: URL, to destination: URL) throws {
        let status = temporary.withUnsafeFileSystemRepresentation { source in
            destination.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else { return Int32(EINVAL) }
                return link(source, target) == 0 ? Int32(0) : errno
            }
        }
        guard status == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(status)) }
    }

    static func verifyDirectory(_ directory: URL) throws {
        var valid = ObjCBool(false)
        guard directory.isFileURL, directory.path.hasPrefix("/"),
              FileManager.default.fileExists(atPath: directory.path, isDirectory: &valid), valid.boolValue else {
            throw FileCreationError.invalidDirectory
        }
    }
}

@MainActor
final class FinderHost {
    private let log = Logger(subsystem: "local.quietfacet.QuietFacet.finder", category: "Host")
    private var failure = false
    private var requestsInProgress: Set<UUID> = []

    func publish(_ preferences: AppPreferences) {
        guard let store = try? FinderSnapshotStore(bundle: .main) else { failure = true; return }
        do {
            try store.publish(FinderSettingsSnapshot(language: preferences.language, preferences: preferences.finder,
                                                   availableTemplates: FileCreator.availableTemplates,
                                                   terminalReady: TerminalLauncher.readiness(preferences.finder.terminal) == .ready))
            failure = false
            DistributedNotificationCenter.default().post(name: .init("local.quietfacet.finder-settings"), object: nil)
        } catch {
            failure = true
        }
    }

    func status(_ preferences: AppPreferences) -> String {
        if failure {
            return preferences.language.text(
                "访达共享配置不可用。请检查安装并重新加载访达配置。",
                "Finder settings could not be shared. Check the installation and reload Finder settings."
            )
        }
        return preferences.language.text("配置已共享。由系统决定右键菜单位置。", "Settings are shared. Finder controls menu placement.")
    }

    func receive(_ url: URL, preferences: AppPreferences) {
        guard url.scheme == FinderSnapshotStore.urlScheme, url.host == "request",
              url.query == nil, url.fragment == nil, url.user == nil,
              let id = UUID(uuidString: url.lastPathComponent),
              url.path == "/" + id.uuidString, requestsInProgress.insert(id).inserted else { return }
        defer { requestsInProgress.remove(id) }
        do {
            let request = try FinderSnapshotStore(bundle: .main).claim(id)
            guard preferences.finder.enabled else { return }
            let resolved = request.directory.resolvingSymlinksInPath().standardizedFileURL
            guard preferences.finder.permitsMenu(at: resolved) else { throw FileCreationError.invalidDirectory }
            log.notice("Received Finder action \(request.action.rawValue, privacy: .public)")
            switch request.action {
            case .create, .createWindow:
                guard preferences.finder.shows(.newFile) else { return }
                let access = FinderDirectoryGrants.openScope(for: resolved,
                                                             authorizedFolders: preferences.finder.localDirectories)
                defer { access?.stopAccessingSecurityScopedResource() }
                if let type = request.type {
                    guard enabledTemplates(preferences).contains(where: { $0.type == type }) else {
                        throw FileCreationError.unavailableTemplate
                    }
                    let file = try FileCreator.createUntitled(type: type, in: resolved, language: preferences.language)
                    finishCreation(file, type: type, preferences: preferences)
                } else {
                    try FileCreator.verifyDirectory(resolved)
                    createWithDialog(in: resolved, preferences: preferences)
                }
            case .terminal:
                guard preferences.finder.shows(.openTerminal) else { return }
                Task {
                    let access = FinderDirectoryGrants.openScope(for: resolved,
                                                                 authorizedFolders: preferences.finder.localDirectories)
                    defer { access?.stopAccessingSecurityScopedResource() }
                    do {
                        let result = try await TerminalLauncher.open(resolved, using: preferences.finder.terminal,
                                                                     preferTab: preferences.finder.terminalTab)
                        log.notice("Opened Terminal for Finder action")
                        if preferences.finder.terminalTab && result != .requestedTab {
                            let detail = result == .requestedWindow
                                ? preferences.language.text("未找到可用的标签页窗口，已请求新窗口。",
                                                            "No suitable tab window was available. A window was requested.")
                                : preferences.language.text("已按终端的默认方式打开目录。",
                                                            "The folder was opened using the terminal's default behavior.")
                            report(preferences.language.text("已打开目录", "Folder Opened"), detail: detail)
                        }
                    } catch {
                        report(preferences.language.text("无法打开终端", "Could Not Open Terminal"),
                               detail: errorDetail(error, language: preferences.language))
                    }
                }
            }
        } catch {
            report(preferences.language.text("访达操作失败", "Finder Action Failed"),
                   detail: errorDetail(error, language: preferences.language))
        }
    }

    private func enabledTemplates(_ preferences: AppPreferences) -> [FinderTemplatePreference] {
        let available = FileCreator.availableTemplates
        return preferences.finder.files.filter { $0.enabled && available.contains($0.type) }
    }

    private func createWithDialog(in directory: URL, preferences: AppPreferences) {
        let language = preferences.language
        let choices = enabledTemplates(preferences)
        guard !choices.isEmpty else {
            report(language.text("没有可用模板", "No Template Available"), detail: "")
            return
        }
        let name = NSTextField(string: language.text("未命名", "Untitled"))
        let picker = NSPopUpButton()
        picker.addItems(withTitles: choices.map { $0.title(language) + " (." + $0.type.rawValue + ")" })
        let elements: [NSView] = [picker, name]
        let accessory = NSStackView(views: elements)
        accessory.orientation = .vertical
        accessory.spacing = 9
        accessory.frame = CGRect(x: 0, y: 0, width: 295, height: 58)
        for view in elements { view.widthAnchor.constraint(equalToConstant: 285).isActive = true }

        let alert = NSAlert()
        alert.messageText = language.text("新建文件", "New File")
        alert.informativeText = directory.path
        alert.accessoryView = accessory
        alert.addButton(withTitle: language.text("新建", "Create"))
        alert.addButton(withTitle: language.text("取消", "Cancel"))
        alert.window.initialFirstResponder = name

        NSApp.activate()
        while alert.runModal() == .alertFirstButtonReturn {
            let chosen = choices[max(0, picker.indexOfSelectedItem)].type
            do {
                let file = try FileCreator.create(name: name.stringValue, type: chosen, in: directory)
                finishCreation(file, type: chosen, preferences: preferences)
                return
            } catch {
                report(language.text("新建失败", "Could Not Create File"), detail: errorDetail(error, language: language))
            }
        }
    }

    private func finishCreation(_ file: URL, type: FileTemplate, preferences: AppPreferences) {
        log.notice("Created Finder file with template \(type.rawValue, privacy: .public)")
        if preferences.finder.playSound { NSSound(named: "Pop")?.play() }
        if preferences.finder.openAfterCreation && !NSWorkspace.shared.open(file) {
            let language = preferences.language
            report(language.text("文件已创建", "File Created"),
                   detail: language.text("无法打开默认应用。", "The default application could not open it."))
        }
    }

    private func errorDetail(_ error: Error, language: InterfaceLanguage) -> String {
        switch error {
        case FileCreationError.invalidName: language.text("请输入有效文件名。", "Enter a valid filename.")
        case FileCreationError.invalidDirectory: language.text("目标目录已失效或不在授权范围。", "The folder is unavailable or outside the allowed scope.")
        case FileCreationError.unavailableTemplate: language.text("此格式的模板不可用。", "The template is unavailable.")
        case FileCreationError.unsupportedTerminal: language.text("所选终端的工作目录适配尚未通过验证。", "Working-directory support has not been verified for that terminal.")
        default: error.localizedDescription
        }
    }

    private func report(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate()
        alert.runModal()
    }
}

@MainActor
func templateIcon(_ type: FileTemplate, language: InterfaceLanguage) -> NSImage {
    let symbol: String = switch type {
    case .txt: "doc.plaintext"
    case .rtf: "doc.richtext"
    case .json: "curlybraces"
    case .md: "textformat"
    case .html: "globe"
    case .docx, .pages, .wps: "doc.text"
    case .xlsx, .numbers, .et: "tablecells"
    case .pptx, .key, .dps: "play.rectangle"
    }
    return NSImage(systemSymbolName: symbol, accessibilityDescription: type.title(language))
        ?? NSImage(systemSymbolName: "doc", accessibilityDescription: type.title(language)) ?? NSImage()
}

private extension String {
    var pathExtension: String { (self as NSString).pathExtension }
}

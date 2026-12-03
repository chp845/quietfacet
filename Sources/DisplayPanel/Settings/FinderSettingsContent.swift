import AppKit
import FinderGroupChannel
import FinderSync

extension DisplayPanelDelegate {
    func finderSettings() -> NSStackView {
        let stack = form()
        stack.addArrangedSubview(heading(text("右键菜单", "Context Menu"), compact: true))
        let preview = FinderMenuPreview(language: preferences.language, configuration: { [weak self] in
            self?.preferences.finder ?? FinderPreferences()
        })
        let enableTitle = text("启用访达菜单", "Enable Finder Menu")
        let enabled = toggle(enableTitle, value: preferences.finder.enabled) { [weak self, weak preview] value in
            self?.preferences.finder.enabled = value
            preview?.refreshAvailability()
        }
        let menuItems: [(FinderMenuEntry, String)] = [
            (.copyPath, text("拷贝路径", "Copy Path")),
            (.openTerminal, text("在 \(preferences.finder.terminal.title) 中打开",
                                 "Open in \(preferences.finder.terminal.title)")),
            (.newFile, text("新建文件", "New File")),
        ]
        let entryRows = menuItems.map { entry, title in
            let control = toggle(title, value: preferences.finder.shows(entry)) { [weak self, weak preview] value in
                self?.preferences.finder.setVisibility(value, for: entry)
                preview?.refreshAvailability()
            }
            return row(title, control)
        }
        let terminal = SettingsButton(title: text("终端设置…", "Terminal Settings…"), target: nil, action: nil)
            .connect { [weak self] _ in self?.showTerminalSettings() }
        let preferencesButton = SettingsButton(title: text("访达偏好设置…", "Finder Preferences…"), target: nil, action: nil)
            .connect { [weak self] _ in self?.showFinderPreferences() }
        let manage = SettingsButton(title: text("管理访达扩展…", "Manage Finder Extensions…"), target: nil, action: nil)
            .connect { _ in FIFinderSyncController.showExtensionManagementInterface() }
        appendWide(settingsGroup([
            row(enableTitle, enabled, detail: displayStatus()),
            row(text("系统访达扩展", "Finder Extension"), manage,
                detail: text("在 macOS 中启用 QuietFacet Finder 后，前往桌面或访达目录打开右键菜单。",
                             "Enable QuietFacet Finder in macOS, then open the context menu on the Desktop or in a Finder folder.")),
        ] + entryRows + [
            preview,
            horizontal([NSView(), terminal, preferencesButton]),
        ]), to: stack)

        stack.addArrangedSubview(heading(text("文件模板", "File Templates"), compact: true))
        let available = FileCreator.availableTemplates
        let table = TemplateSettingsTable(
            entries: preferences.finder.files, language: preferences.language, available: available
        ) { [weak self] entries in
            self?.preferences.finder.files = entries
            self?.persistSettings()
        }
        let windowTitle = text("通过窗口新建", "New File with Dialog")
        let viaWindow = toggle(windowTitle, value: preferences.finder.windowEntry) { [weak self] in
            self?.preferences.finder.windowEntry = $0
        }
        appendWide(settingsGroup([row(windowTitle, viaWindow), table]), to: stack)
        appendWide(helperText(text("点击名称修改。拖动或用箭头调整顺序。",
                                   "Click a name to edit it. Drag rows or use the arrows to reorder.")), to: stack)
        return stack
    }

    private func showTerminalSettings() {
        let status = helperText(terminalStatus())
        let picker = popup(TerminalChoice.allCases.map(\.title),
                           index: TerminalChoice.allCases.firstIndex(of: preferences.finder.terminal) ?? 0) { [weak self, weak status] index in
            guard let self else { return }
            preferences.finder.terminal = TerminalChoice.allCases[index]
            persistSettings(rebuild: true)
            status?.stringValue = terminalStatus()
        }
        let tabs = toggle(text("作为标签页打开", "Open as Tab"), value: preferences.finder.terminalTab) { [weak self] in
            self?.preferences.finder.terminalTab = $0
        }
        let icon = popup([text("应用图标", "Application Icon"), text("终端符号", "Terminal Symbol")],
                         index: preferences.finder.terminalSymbol ? 1 : 0) { [weak self] index in
            self?.preferences.finder.terminalSymbol = index == 1
            self?.persistSettings()
        }
        let group = settingsGroup([
            row(text("默认终端", "Default Terminal"), picker),
            row(text("作为标签页打开", "Open as Tab"), tabs,
                detail: text("在终端支持且已有窗口时使用新标签页。",
                             "Use a new tab when the terminal supports it and has an open window.")),
            row(text("右键菜单图标样式", "Context Menu Icon"), icon),
        ])
        let stack = form()
        appendWide(group, to: stack)
        appendWide(status, to: stack)
        presentSettingsSheet(title: text("终端设置", "Terminal Settings"), content: stack)
    }

    private func terminalStatus() -> String {
        switch TerminalLauncher.readiness(preferences.finder.terminal) {
        case .ready: text("所选终端可从指定目录打开。", "The selected terminal can open the requested folder.")
        case .missing: text("所选终端尚未安装。", "The selected terminal is not installed.")
        case .unverified: text("所选终端版本待真机验收。", "The installed terminal version awaits verification.")
        }
    }

    private func showFinderPreferences() {
        let stack = form()
        let toggles: [(String, String, WritableKeyPath<FinderPreferences, Bool>)] = [
            ("隐藏一级菜单图标", "Hide Main Menu Icons", \.hideMainIcons),
            ("隐藏子菜单图标", "Hide Submenu Icons", \.hideSubmenuIcons),
            ("新建完成后打开文件", "Open Created Files", \.openAfterCreation),
            ("启用音效", "Play Confirmation Sound", \.playSound),
            ("显示「通过窗口新建」", "Show New File Dialog Item", \.windowEntry),
            ("外置磁盘启用右键菜单", "Enable on External Volumes", \.externalVolumes),
        ]
        let rows = toggles.map { zh, en, key in
            let title = text(zh, en)
            let control = toggle(title, value: preferences.finder[keyPath: key]) { [weak self] value in
                self?.preferences.finder[keyPath: key] = value
            }
            return row(title, control)
        }
        appendWide(settingsGroup(rows), to: stack)
        let reload = SettingsButton(title: text("重新加载访达配置", "Reload Finder Settings"), target: nil, action: nil)
            .connect { [weak self] _ in self?.persistSettings(rebuild: true) }
        let folderTitle = text("授权目录", "Authorized Folders")
        let directories = form(spacing: 7)
        let authorize = SettingsButton(title: text("添加本地目录…", "Add Local Folder…"), target: nil, action: nil)
            .connect { [weak self, weak directories] _ in
                guard let self, let directories else { return }
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                guard panel.runModal() == .OK, let url = panel.url,
                      !preferences.finder.localDirectories.contains(url) else { return }
                do {
                    try FinderDirectoryGrants.remember(url)
                    preferences.finder.localDirectories.append(url)
                    persistSettings()
                    refreshAuthorizedFolders(directories)
                } catch {
                    showPreferencesError(text("无法保存目录授权", "Could Not Save Folder Access"), error: error)
                }
            }
        refreshAuthorizedFolders(directories)
        let folderDetail = text("可按需只授权「桌面」或其他目标文件夹。",
                                "Grant access only to the Desktop or another folder you use.")
        appendWide(settingsGroup([row(folderTitle, authorize, detail: folderDetail), directories]), to: stack)
        appendWide(horizontal([reload, NSView()]), to: stack)
        presentSettingsSheet(title: text("访达偏好设置", "Finder Preferences"), content: stack)
    }

    private func refreshAuthorizedFolders(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for url in preferences.finder.localDirectories {
            let remove = SettingsButton(title: text("移除", "Remove"), target: nil, action: nil)
                .connect { [weak self, weak stack] _ in
                    guard let self, let stack else { return }
                    FinderDirectoryGrants.remove(url)
                    preferences.finder.localDirectories.removeAll { $0 == url }
                    persistSettings()
                    refreshAuthorizedFolders(stack)
                }
            appendWide(row(url.path, remove), to: stack)
        }
    }
}

@MainActor
private final class FinderMenuPreview: NSView {
    private let language: InterfaceLanguage
    private let configuration: () -> FinderPreferences
    private let feedback = NSTextField(wrappingLabelWithString: "")
    private let menuButton = SettingsButton()
    private let location = NSSegmentedControl()

    init(language: InterfaceLanguage, configuration: @escaping () -> FinderPreferences) {
        self.language = language
        self.configuration = configuration
        super.init(frame: .zero)
        let heading = NSTextField(labelWithString: language.text("示例位置", "Sample Location"))
        menuButton.title = language.text("预览菜单", "Preview Menu")
        menuButton.bezelStyle = .push
        menuButton.image = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: nil)
        menuButton.imagePosition = .imageLeading
        _ = menuButton.connect { [weak self] button in
            guard let self else { return }
            showMenu(at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        }
        location.segmentCount = 2
        location.setLabel(language.text("桌面", "Desktop"), forSegment: 0)
        location.setLabel(language.text("文稿", "Documents"), forSegment: 1)
        location.setAccessibilityLabel(heading.stringValue)
        location.selectedSegment = 0
        location.controlSize = .small
        feedback.font = .systemFont(ofSize: 11)
        feedback.textColor = .secondaryLabelColor
        feedback.isHidden = true
        let header = NSStackView(views: [heading, location, NSView(), menuButton])
        header.alignment = .centerY
        header.spacing = 8
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        let body = NSStackView(views: [header, feedback])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 4
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: leadingAnchor), body.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.topAnchor.constraint(equalTo: topAnchor), body.bottomAnchor.constraint(equalTo: bottomAnchor),
            header.widthAnchor.constraint(equalTo: body.widthAnchor),
            feedback.widthAnchor.constraint(equalTo: body.widthAnchor),
        ])
        refreshAvailability()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func refreshAvailability() {
        let settings = configuration()
        menuButton.isEnabled = settings.enabled && FinderMenuEntry.allCases.contains(where: settings.shows)
        location.isEnabled = menuButton.isEnabled
        feedback.isHidden = true
    }

    override func rightMouseDown(with event: NSEvent) {
        showMenu(at: convert(event.locationInWindow, from: nil), in: self)
    }

    private func showMenu(at point: NSPoint, in view: NSView) {
        let settings = configuration()
        guard settings.enabled else { return }
        let menu = NSMenu()
        let terminal = language.text("在 \(settings.terminal.title) 中打开", "Open in \(settings.terminal.title)")
        if settings.shows(.openTerminal) {
            menu.addItem(previewItem(terminal, image: settings.hideMainIcons ? nil :
                                      NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)))
        }
        let locationName = location.selectedSegment == 0 ? language.text("桌面", "Desktop") : language.text("文稿", "Documents")
        let copy = language.text("拷贝路径", "Copy Path")
        if settings.shows(.copyPath) {
            menu.addItem(previewItem(copy, image: settings.hideMainIcons ? nil : finderCopyPathIcon(),
                                     feedback: locationName + " / " + language.text("示例文件夹", "Sample Folder")))
        }
        if settings.shows(.newFile) { appendNewFileEntries(to: menu, settings: settings) }
        if !menu.items.isEmpty { menu.popUp(positioning: nil, at: point, in: view) }
    }

    private func appendNewFileEntries(to menu: NSMenu, settings: FinderPreferences) {
        let files = NSMenu()
        if settings.windowEntry {
            files.addItem(previewItem(language.text("通过窗口新建…", "New File with Dialog…"),
                                      image: settings.hideSubmenuIcons ? nil :
                                          NSImage(systemSymbolName: "rectangle.badge.plus", accessibilityDescription: nil)))
        }
        let available = FileCreator.availableTemplates
        for entry in settings.files where entry.enabled && available.contains(entry.type) {
            files.addItem(previewItem(entry.title(language),
                                      image: settings.hideSubmenuIcons ? nil : templateIcon(entry.type, language: language)))
            if entry.topLevel {
                menu.addItem(previewItem(entry.title(language),
                                         image: settings.hideMainIcons ? nil : templateIcon(entry.type, language: language)))
            }
        }
        if !files.items.isEmpty {
            let new = NSMenuItem()
            new.title = language.text("新建文件", "New File")
            if !settings.hideMainIcons { new.image = finderNewFileIcon() }
            new.submenu = files
            menu.addItem(new)
        }
    }

    private func previewItem(_ title: String, image: NSImage?, feedback: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(previewAction(_:)), keyEquivalent: "")
        item.image = image
        item.target = self
        item.representedObject = feedback ?? title
        return item
    }

    @objc private func previewAction(_ item: NSMenuItem) {
        guard let selection = item.representedObject as? String else { return }
        feedback.isHidden = false
        feedback.stringValue = language.text("已预览：\(selection)", "Previewed: \(selection)")
    }
}


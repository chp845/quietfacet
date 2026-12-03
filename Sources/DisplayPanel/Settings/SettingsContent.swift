import AppKit
import FinderGroupChannel

enum SettingsPage: Int, CaseIterable {
    case capture, finder, displays, general

    func title(_ language: InterfaceLanguage) -> String {
        let pair = [("截图", "Capture"), ("访达", "Finder"), ("显示", "Displays"), ("通用", "General")][rawValue]
        return language.text(pair.0, pair.1)
    }

    var icon: String { ["viewfinder", "folder", "display", "gearshape"][rawValue] }
}

final class SettingsSurface: NSView {
    var tintsTitlebar = false
    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let background = NSColor.windowBackgroundColor
        background.setFill()
        dirtyRect.fill()
        if tintsTitlebar, let tint = background.blended(withFraction: 0.09, of: .controlAccentColor) {
            let upperEdge = NSRect(x: bounds.minX, y: bounds.maxY - 155, width: bounds.width, height: 155)
            NSGradient(starting: tint, ending: background)?.draw(in: upperEdge, angle: -90)
        }
    }
}

final class SettingsScrollDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class SettingsButton: NSButton {
    var perform: ((SettingsButton) -> Void)?
    @objc private func invoke() { perform?(self) }

    func connect(_ action: @escaping (SettingsButton) -> Void) -> Self {
        perform = action
        target = self
        self.action = #selector(invoke)
        return self
    }
}

@MainActor
final class SettingsSwitch: NSSwitch {
    var perform: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        controlSize = .small
        target = self
        action = #selector(invoke)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func invoke() { perform?(state == .on) }
}

@MainActor
final class SettingsColorWell: NSColorWell {
    var perform: ((NSColor) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        colorWellStyle = .minimal
        isContinuous = false
        target = self
        action = #selector(invoke)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func invoke() { perform?(color) }
}

@MainActor
final class SettingsPopup: NSPopUpButton {
    var perform: ((Int) -> Void)?
    @objc private func invoke() { perform?(indexOfSelectedItem) }

    func connect(_ index: Int, action: @escaping (Int) -> Void) -> Self {
        if indexOfSelectedItem != index, itemArray.indices.contains(index) { selectItem(at: index) }
        perform = action
        target = self
        self.action = #selector(invoke)
        return self
    }

}

@MainActor
final class SettingsField: NSTextField {
    var perform: ((String) -> Void)?
    @objc private func invoke() { perform?(stringValue) }

    func connect(_ action: @escaping (String) -> Void) -> Self {
        perform = action
        target = self
        self.action = #selector(invoke)
        return self
    }
}

extension DisplayPanelDelegate {
    func makeSettingsController() -> NSSplitViewController {
        let sidebar = SettingsSidebar(language: preferences.language) { [weak self] page in
            guard let self, settingsPage != page else { return }
            if page == .displays { selectSettingsDisplay() }
            settingsPage = page
            reloadSettings()
        }
        settingsSidebar = sidebar
        sidebar.show(settingsPage, language: preferences.language)

        let controller = NSSplitViewController()
        controller.splitView.isVertical = true
        let navigationItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        navigationItem.minimumThickness = 166
        navigationItem.maximumThickness = 220
        navigationItem.canCollapse = false
        navigationItem.allowsFullHeightLayout = true
        controller.addSplitViewItem(navigationItem)

        let detail = NSViewController()
        let content = SettingsSurface()
        content.tintsTitlebar = true
        detail.view = content
        settingsPane = content
        fillSettingsPane()
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 535
        controller.addSplitViewItem(detailItem)
        return controller
    }

    func fillSettingsPane() {
        guard let pane = settingsPane else { return }
        loginItemSettings = nil
        managedDisplayControls = nil
        for child in pane.subviews { child.removeFromSuperview() }
        let content: NSView = switch settingsPage {
        case .general: scrolled(generalSettings())
        case .capture: scrolled(captureSettings())
        case .finder: scrolled(finderSettings())
        case .displays: scrolled(makeDisplayContent())
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            content.topAnchor.constraint(equalTo: pane.topAnchor),
            content.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
        ])
    }

    private func generalSettings() -> NSStackView {
        let stack = form()
        stack.addArrangedSubview(heading(text("外观与语言", "Appearance & Language"), compact: true))
        appendWide(settingsGroup([
            row(text("外观", "Appearance"), popup(
                [text("系统", "System"), text("浅色", "Light"), text("深色", "Dark")],
                index: AppAppearance.allCases.firstIndex(of: preferences.appearance) ?? 0
            ) { [weak self] index in
                self?.preferences.appearance = AppAppearance.allCases[index]
                self?.persistSettings()
            }),
            row(text("语言", "Language"), popup(
                [text("跟随系统", "System"), "简体中文", "English"],
                index: InterfaceLanguage.allCases.firstIndex(of: preferences.language) ?? 0
            ) { [weak self] index in
                self?.preferences.language = InterfaceLanguage.allCases[index]
                self?.persistSettings(rebuild: true)
            }),
        ]), to: stack)
        stack.addArrangedSubview(heading(text("启动与后台", "Startup & Background"), compact: true))
        let login = LoginItemSettings(language: preferences.language)
        loginItemSettings = login
        let loginRow = form(spacing: 2)
        appendWide(row(text("登录时启动", "Launch at Login"), login.control), to: loginRow)
        appendWide(horizontal([login.status, NSView(), login.approvalButton]), to: loginRow)
        let close = SettingsButton(title: text("关闭窗口", "Close Window"), target: nil, action: nil)
            .connect { $0.window?.performClose(nil) }
        appendWide(settingsGroup([loginRow, row(text("后台运行", "Run in Background"), close,
            detail: text("关闭后隐藏 Dock 图标。菜单栏显隐状态保留，全局快捷键仍可用。",
                         "Closing hides the Dock icon. Menu bar visibility is preserved and global shortcuts remain available."))]), to: stack)

        stack.addArrangedSubview(heading(text("截图行为", "Capture Behavior"), compact: true))
        appendWide(settingsGroup([
            row(text("截图后", "After Capture"), popup(
                [text("显示选区与操作工具条", "Show Editing Tools"), text("直接复制", "Copy Directly"), text("保存 PNG", "Save PNG")],
                index: CaptureOutputMode.allCases.firstIndex(of: preferences.afterCapture) ?? 0
            ) { [weak self] index in
                self?.preferences.afterCapture = CaptureOutputMode.allCases[index]
                self?.persistSettings()
            }),
            row(text("固定尺寸（像素）", "Fixed Size in Pixels"), horizontal([
                numberField(preferences.width, limits: 16...8192) { [weak self] in self?.preferences.width = $0 },
                NSTextField(labelWithString: "×"),
                numberField(preferences.height, limits: 16...8192) { [weak self] in self?.preferences.height = $0 },
            ])),
            row(text("延时全屏（秒）", "Capture Delay in Seconds"),
                numberField(preferences.delay, limits: 1...20) { [weak self] in self?.preferences.delay = $0 }),
            captureHintColorRow(),
        ]), to: stack)

        let items = form(spacing: 9)
        var toggles = CaptureMode.allCases.map { mode in
            check(mode.title(preferences.language), preferences.menuCaptures.contains(mode)) { [weak self] enabled in
                if enabled { self?.preferences.menuCaptures.insert(mode) }
                else { self?.preferences.menuCaptures.remove(mode) }
            }
        }
        toggles.append(check(text("关闭时序抖动", "Disable Temporal Dithering"), preferences.menuDithering) { [weak self] in
            self?.preferences.menuDithering = $0
        })
        toggles.append(check(text("关闭 uniformity2D（实验性）", "Disable uniformity2D (Experimental)"),
                             preferences.menuUniformity) { [weak self] in self?.preferences.menuUniformity = $0 })
        for index in stride(from: 0, to: toggles.count, by: 2) {
            let pair = Array(toggles[index..<min(index + 2, toggles.count)])
            let grid = horizontal(pair)
            grid.distribution = .fillEqually
            appendWide(grid, to: items)
        }
        stack.addArrangedSubview(heading(text("快捷菜单", "Quick Menu"), compact: true))
        let iconTitle = text("显示菜单栏图标", "Show Menu Bar Icon")
        let iconToggle = toggle(iconTitle, value: preferences.statusIcon) { [weak self] in
            self?.preferences.statusIcon = $0
        }
        generalMenuBarIconSwitch = iconToggle
        appendWide(settingsGroup([
            row(iconTitle, iconToggle, detail: text("设置窗口打开时显示图标。", "Show the icon while Settings is open.")),
            items,
        ]), to: stack)

        return stack
    }

    private func captureHintColorRow() -> NSStackView {
        let title = text("截图提示文字颜色", "Capture Hint Text Color")
        let well = SettingsColorWell()
        well.setAccessibilityLabel(title)
        well.color = preferences.captureHintColor?.color ?? .white
        well.widthAnchor.constraint(equalToConstant: 26).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let reset = SettingsButton(title: text("恢复默认", "Reset"), target: nil, action: nil).connect { [weak self, weak well] button in
            self?.preferences.captureHintColor = nil
            well?.color = .white
            button.isEnabled = false
            self?.persistSettings()
        }
        reset.isEnabled = preferences.captureHintColor != nil
        well.perform = { [weak self, weak reset] color in
            guard let value = CaptureHintColor(color) else { return }
            self?.preferences.captureHintColor = value
            reset?.isEnabled = true
            self?.persistSettings()
        }
        return row(title, horizontal([well, reset]),
                   detail: text("用于截图选区左下角的操作提示。", "Applies to the instructions at the bottom left during selection."))
    }

    private func captureSettings() -> NSStackView {
        let stack = form()
        let header = shortcutRow(heading(text("截图模式", "Capture Mode"), compact: true),
                                 heading(text("快捷键", "Shortcut"), compact: true))
        let rows = CaptureMode.allCases.map { mode in
            let key = SettingsButton(title: shortcutLabel(mode), target: nil, action: nil).connect { [weak self] button in
                self?.recordShortcut(mode, from: button)
            }
            key.bezelStyle = .push
            key.controlSize = .small
            key.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
            key.setAccessibilityLabel(mode.title(preferences.language) + " · " + key.title)
            key.widthAnchor.constraint(greaterThanOrEqualToConstant: 94).isActive = true
            let clear = SettingsButton(title: text("清除", "Clear"), target: nil, action: nil).connect { [weak self] _ in
                self?.commitShortcut(mode, chord: nil)
            }
            clear.bezelStyle = .push
            clear.controlSize = .small
            clear.isEnabled = preferences.shortcuts[mode] != nil
            let icon = NSImageView(image: NSImage(systemSymbolName: mode.icon, accessibilityDescription: nil) ?? NSImage())
            icon.contentTintColor = .secondaryLabelColor
            icon.widthAnchor.constraint(equalToConstant: 17).isActive = true
            return shortcutRow(horizontal([icon, NSTextField(labelWithString: mode.title(preferences.language))]),
                               horizontal([key, clear]))
        }
        appendWide(settingsGroup([header] + rows), to: stack)
        if let shortcutFeedback { appendWide(helperText(shortcutFeedback), to: stack) }
        return stack
    }

    private func shortcutRow(_ name: NSView, _ bindings: NSView) -> NSStackView {
        let first = horizontal([name, NSView()])
        let second = horizontal([bindings, NSView()])
        let row = horizontal([first, second])
        row.distribution = .fillEqually
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        return row
    }

    private func commitShortcut(_ mode: CaptureMode, chord: KeyChord?) {
        do {
            shortcutFeedback = nil
            try updateShortcut(mode, chord: chord)
        } catch {
            shortcutFeedback = text("快捷键不可用，已保留原快捷键。", "That shortcut is unavailable. Your previous shortcut was kept.")
            reloadSettings()
        }
    }

    private func recordShortcut(_ mode: CaptureMode, from button: NSButton) {
        guard let row = button.superview, let window = button.window else { return }
        let recorder = ShortcutInput { [weak self] chord in
            self?.endShortcutRecording()
            self?.commitShortcut(mode, chord: chord)
        }
        endShortcutRecording()
        button.title = text("按下组合键", "Press Shortcut")
        button.bezelColor = .controlAccentColor
        recorder.didEnd = { [weak self, weak button] in
            button?.title = self?.shortcutLabel(mode) ?? ""
            button?.bezelColor = nil
            self?.endShortcutRecording()
        }
        row.addSubview(recorder)
        activeShortcutRecorder = recorder
        shortcuts.recording = true
        if !window.makeFirstResponder(recorder) { recorder.didEnd?() }
    }

    func check(_ title: String, _ value: Bool, set: @escaping (Bool) -> Void) -> SettingsButton {
        let button = SettingsButton(checkboxWithTitle: title, target: nil, action: nil).connect { [weak self] in
            set($0.state == .on)
            self?.persistSettings()
        }
        button.state = value ? .on : .off
        return button
    }

    private func numberField(_ value: Int, limits: ClosedRange<Int>, setter: @escaping (Int) -> Void) -> SettingsField {
        let field = SettingsField(string: String(value)).connect { [weak self] input in
            guard let number = Int(input) else { self?.reloadSettings(); return }
            setter(min(limits.upperBound, max(limits.lowerBound, number)))
            self?.persistSettings(rebuild: true)
        }
        field.widthAnchor.constraint(equalToConstant: 57).isActive = true
        return field
    }

    func toggle(_ title: String, value: Bool, set: @escaping (Bool) -> Void) -> SettingsSwitch {
        let control = SettingsSwitch()
        control.state = value ? .on : .off
        control.setAccessibilityLabel(title)
        control.perform = { [weak self] enabled in
            set(enabled)
            self?.persistSettings()
        }
        return control
    }

    func popup(_ choices: [String], index: Int, action: @escaping (Int) -> Void) -> SettingsPopup {
        let button = SettingsPopup()
        button.addItems(withTitles: choices)
        return button.connect(index, action: action)
    }

    func row(_ title: String, _ view: NSView, detail: String? = nil) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let detail {
            let copy = form(spacing: 3)
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            copy.addArrangedSubview(label)
            appendWide(helperText(detail), to: copy)
            let result = horizontal([copy, NSView(), view])
            result.spacing = 18
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            result.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
            return result
        }
        let result = horizontal([label, NSView(), view])
        result.heightAnchor.constraint(greaterThanOrEqualToConstant: 29).isActive = true
        return result
    }

    func horizontal(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }

    func heading(_ title: String, compact: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: compact ? 14 : 23, weight: .semibold)
        return label
    }

    func helperText(_ value: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: value)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func form(spacing: CGFloat = 14) -> NSStackView {
        let view = NSStackView()
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = spacing
        return view
    }

    func appendWide(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    func settingsGroup(_ rows: [NSView]) -> NSBox {
        let content = form(spacing: 5)
        for (index, row) in rows.enumerated() {
            if index > 0 { appendWide(NSBox.separator(), to: content) }
            appendWide(row, to: content)
        }
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 12
        box.borderWidth = 0
        box.fillColor = NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(white: dark ? 1 : 0, alpha: dark ? 0.055 : 0.046)
        }
        box.contentViewMargins = NSSize(width: 13, height: 6)
        box.contentView = content
        return box
    }

    private func scrolled(_ content: NSStackView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let document = SettingsScrollDocument()
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -25),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24),
        ])
        return scroll
    }
}

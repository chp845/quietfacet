import AppKit
import DisplayControl
import UniformTypeIdentifiers

@MainActor
final class DisplayAdjustmentSlider: NSSlider {
    var adjust: ((Double) -> Void)?

    init(maximum: Double = 100) {
        super.init(frame: .zero)
        minValue = 0
        maxValue = maximum
        isContinuous = false
        target = self
        action = #selector(change)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 155).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func change() { adjust?(doubleValue) }
}

@MainActor
final class DisplayMenuAction: NSMenuItem {
    let keepsPanelOpen: Bool
    private let invoke: () -> Void

    init(_ title: String, icon: String? = nil, enabled: Bool = true, selected: Bool = false,
         keepsPanelOpen: Bool = false, invoke: @escaping () -> Void) {
        self.keepsPanelOpen = keepsPanelOpen
        self.invoke = invoke
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        if let icon { image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        isEnabled = enabled
        state = selected ? .on : .off
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { invoke() }
}

@MainActor
final class ManagedDisplayControls {
    private weak var delegate: DisplayPanelDelegate?
    private let device = DisplayChoiceRow()
    private let resolutionList = DisplayChoiceRow()
    private let resolution = DisplayAdjustmentSlider()
    private let refreshRate = DisplayChoiceRow()
    private let format = DisplayChoiceRow()
    private let profile = DisplayChoiceRow()
    private let hiDPI = SettingsSwitch()
    private let hiDPINote = NSTextField(wrappingLabelWithString: "")
    private var hiDPISection: NSStackView?
    private let combination = SettingsSwitch()
    private let forced = SettingsSwitch()
    private let automatic = SettingsSwitch()
    private let volume = DisplayAdjustmentSlider()
    private let volumeStatus = NSTextField(wrappingLabelWithString: "")
    private let liveRate = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let restore = SettingsButton()
    private let keep = SettingsButton()
    private let undo = SettingsButton()

    init(_ delegate: DisplayPanelDelegate) { self.delegate = delegate }

    func append(to stack: NSStackView) {
        guard let ui = delegate else { return }
        keep.title = ui.text("保留更改", "Keep Changes")
        _ = keep.connect { [weak ui] _ in ui?.displayConfiguration.finishPreview(keep: true) }
        undo.title = ui.text("立即还原", "Revert Now")
        _ = undo.connect { [weak ui] _ in ui?.displayConfiguration.finishPreview(keep: false) }
        let confirmation = NSStackView(views: [status, undo, keep])
        confirmation.spacing = 8
        ui.appendWide(ui.settingsGroup([choiceRow(device, title: ui.text("目标显示器", "Display"), ui: ui), confirmation]), to: stack)
    }

    private func choiceRow(_ choice: DisplayChoiceRow, title: String, ui: DisplayPanelDelegate) -> NSView {
        choice.configure(title: title, ui: ui)
        choice.willExpand = { [weak self] in
            guard let self else { return }
            for row in [device, resolutionList, refreshRate, format, profile] { row.collapse() }
        }
        return choice
    }

    func appendConfiguration(to stack: NSStackView) {
        guard let ui = delegate else { return }
        stack.addArrangedSubview(ui.heading(ui.text("显示模式与颜色", "Display Mode and Color"), compact: true))
        let add = SettingsButton(title: ui.text("导入描述文件…", "Import Profile…"), target: nil, action: nil)
            .connect { [weak ui] _ in ui?.importDisplayProfile() }
        restore.title = ui.text("恢复此显示器", "Restore This Display")
        _ = restore.connect { [weak ui] _ in ui?.restoreSelectedDisplay() }

        let rows: [(String, String, NSView)] = [
            ("分辨率", "Resolution", resolution),
            ("分辨率列表", "Resolution List", resolutionList),
            ("刷新率", "Refresh Rate", refreshRate),
            ("连接色彩模式", "Connection Color Mode", format),
            ("允许强制 HDR", "Allow Forced HDR", forced),
            ("颜色描述文件", "Color Profile", profile),
            ("自动恢复此屏配置", "Restore Settings Automatically", automatic),
        ]
        hiDPINote.font = .systemFont(ofSize: 12)
        hiDPINote.textColor = .secondaryLabelColor
        let hiDPITitle = ui.text("高分辨率（HiDPI）", "High Resolution (HiDPI)")
        hiDPI.setAccessibilityLabel(hiDPITitle)
        let hiDPISection = ui.form(spacing: 4)
        ui.appendWide(ui.row(hiDPITitle, hiDPI), to: hiDPISection)
        ui.appendWide(hiDPINote, to: hiDPISection)
        ui.appendWide(NSBox.separator(), to: hiDPISection)
        self.hiDPISection = hiDPISection
        let views: [NSView] = rows.map { zh, en, view in
            let title = ui.text(zh, en)
            view.setAccessibilityLabel(title)
            let row = (view as? DisplayChoiceRow).map { choiceRow($0, title: title, ui: ui) } ?? ui.row(title, view)
            guard view === refreshRate else { return row }
            let section = ui.form(spacing: 5)
            ui.appendWide(hiDPISection, to: section)
            ui.appendWide(row, to: section)
            return section
        }
        let actions = NSStackView(views: [add, restore])
        actions.spacing = 8
        ui.appendWide(ui.settingsGroup(views + [liveRate, actions]), to: stack)
        update()
    }

    func brightnessRows() -> [NSView] {
        guard let ui = delegate else { return [] }
        let combined = ui.text("组合亮度", "Combined Brightness")
        let volumeTitle = ui.text("音量", "Volume")
        combination.setAccessibilityLabel(combined)
        volume.setAccessibilityLabel(volumeTitle)
        device.setAccessibilityLabel(ui.text("目标显示器", "Display"))
        return [ui.row(combined, combination), ui.row(volumeTitle, volume), volumeStatus]
    }

    func update() {
        guard let ui = delegate else { return }
        let model = ui.displayConfiguration
        let pending = model.awaitingConfirmation
        let current = model.activeMode
        let settings = model.settings
        let writable = model.canChangeMode
        let id = model.selectedID
        device.updateOptions(model.devices.map { device in
            let name = ui.displayName(for: device)
            return device.rate.map { "\(name) · \(ui.rateLabel($0))" } ?? name
        }, selected: model.devices.firstIndex { $0.id == id },
                  enabled: !pending && model.devices.count > 1) { [weak model] index in
            if let device = model?.devices[safe: index] { model?.select(device.id) }
        }
        let sizes = model.resolutionChoices
        let currentSize = current.flatMap { active in sizes.firstIndex { $0.matchesDesktop(of: active) } }
        resolutionList.updateOptions(sizes.map(\.size), selected: currentSize, enabled: writable && !pending && sizes.count > 1) {
            [weak model] index in
            if let choice = sizes[safe: index] { model?.previewMode(choice) }
        }
        resolution.maxValue = Double(max(1, sizes.count - 1))
        resolution.numberOfTickMarks = sizes.count > 1 ? sizes.count : 0
        resolution.allowsTickMarkValuesOnly = sizes.count > 1
        resolution.doubleValue = Double(currentSize ?? 0)
        resolution.isEnabled = writable && !pending && sizes.count > 1
        resolution.setAccessibilityValue(current?.size ?? "")
        resolution.adjust = { [weak model] value in
            if let choice = sizes[safe: Int(value.rounded())] { model?.previewMode(choice) }
        }
        let prefersHiDPI = model.prefersHiDPI
        hiDPISection?.isHidden = !model.showsHiDPIControl
        hiDPI.state = prefersHiDPI ? .on : .off
        hiDPI.isEnabled = model.showsHiDPIControl && current != nil && writable && !pending
        let unavailable = current.flatMap { active -> String? in
            guard active.hiDPI != prefersHiDPI else { return nil }
            return prefersHiDPI
                ? ui.text("当前档位尚未启用 HiDPI。选择支持的尺寸或刷新率后会自动启用。",
                          "HiDPI is inactive at the current mode. It will turn on when you select a supported size or refresh rate.")
                : ui.text("当前档位仍使用 HiDPI。选择普通渲染可用的尺寸或刷新率后会退出。",
                          "The current mode still uses HiDPI. Select a size or refresh rate with standard rendering to turn it off.")
        }
        hiDPI.toolTip = unavailable
        hiDPINote.stringValue = unavailable ?? ""
        hiDPINote.isHidden = unavailable == nil
        hiDPI.perform = { [weak model] enabled in model?.setPrefersHiDPI(enabled) }

        let frequencies = model.refreshRateChoices
        refreshRate.updateOptions(frequencies.map { ui.rateLabel($0.refreshRate) },
                  selected: current.flatMap { active in frequencies.firstIndex { $0.refreshRate == active.refreshRate } },
                  enabled: writable && !pending && frequencies.count > 1) { [weak model] index in
            if let value = frequencies[safe: index] { model?.previewMode(value) }
        }
        let link = model.currentLink
        let formats = link?.selectableFormats(allowForcedHDR: settings.allowForcedHDR) ?? []
        format.updateOptions(formats.map { ui.formatLabel($0, forced: link?.supportsSystemHDR == false) },
                  selected: formats.firstIndex { $0 == link?.current },
                  enabled: writable && !pending && formats.count > 1) { [weak model] index in
            if let value = formats[safe: index] { model?.previewFormat(value) }
        }
        forced.state = settings.allowForcedHDR ? .on : .off
        forced.isEnabled = model.canToggleForcedHDR
        let hdrHelp = ui.forcedHDRHelp()
        forced.toolTip = hdrHelp
        forced.setAccessibilityHelp(hdrHelp)
        forced.perform = { [weak model] enabled in model?.setAllowForcedHDR(enabled) }
        automatic.state = settings.automaticRestore ? .on : .off
        automatic.isEnabled = writable && !pending
        automatic.perform = { [weak model] enabled in model?.setAutomaticRestore(enabled) }

        updateProfiles()

        updateLevels()
        restore.isEnabled = (model.canRestore || id.map { ui.externalBrightness.canRestore(on: $0) } == true) && !pending
        keep.isHidden = !pending
        undo.isHidden = !pending
        status.stringValue = switch model.status {
        case .ready: ""
        case .unavailable: ui.text("部分配置在当前连接不可用。", "Some settings are unavailable on this connection.")
        case .failed: ui.text("无法应用或恢复显示配置。", "Could not apply or restore the display configuration.")
        case .awaitingConfirmation:
            ui.text("请在 15 秒内保留显示更改。", "Keep the display change within 15 seconds.")
        }
        status.isHidden = status.stringValue.isEmpty
        updateRate()
    }

    func updateProfiles() {
        guard let ui = delegate else { return }
        let model = ui.displayConfiguration
        let factory = model.currentICC?.factoryName
        let profiles = model.selectableProfiles
        var profileTitles = [factory.map { ui.text("出厂 · \($0)", "Factory · \($0)") } ?? ui.text("出厂", "Factory")]
            + profiles.map(\.name)
        let activeProfile: Int
        if case let .profile(url)? = model.currentICC?.selection {
            activeProfile = profiles.firstIndex { $0.url == url }.map { $0 + 1 } ?? profileTitles.count
        } else {
            activeProfile = 0
        }
        let unavailableProfile = activeProfile == profileTitles.count
        if unavailableProfile { profileTitles.append(ui.text("当前描述文件不可用", "Current Profile Unavailable")) }
        let loading = !model.profilesLoaded && model.currentICC != nil
        if loading { profileTitles.append(ui.text("正在加载…", "Loading…")) }
        var disabled = Set<Int>()
        if unavailableProfile { disabled.insert(activeProfile) }
        if loading { disabled.insert(profileTitles.count - 1) }
        profile.updateOptions(profileTitles, selected: activeProfile,
                  enabled: model.currentICC != nil && model.canChangeMode && !model.awaitingConfirmation, disabled: disabled) { [weak model] index in
            if index == 0 { model?.setProfile(.factory) }
            else if let value = profiles[safe: index - 1] { model?.setProfile(.profile(value.url)) }
        }
    }

    func updateLevels() {
        guard let ui = delegate else { return }
        let id = ui.displayConfiguration.selectedID
        let pending = ui.displayConfiguration.awaitingConfirmation
        let hardware = id.map { CGDisplayIsBuiltin($0) == 0 && ui.externalBrightness.hasHardware(on: $0) } == true
        combination.state = id.map { ui.externalBrightness.combined(on: $0) } == true ? .on : .off
        combination.isEnabled = hardware && !pending
        combination.perform = { [weak ui] enabled in if let id { ui?.externalBrightness.setCombined(enabled, on: id) } }
        updateVolume()
    }

    func updateVolume() {
        guard let ui = delegate else { return }
        let pending = ui.displayConfiguration.awaitingConfirmation
        let volumeValue = ui.selectedDisplayVolume()
        volume.doubleValue = (volumeValue?.value ?? 0) * 100
        volume.isEnabled = volumeValue != nil && !pending
        volume.adjust = { [weak ui] value in ui?.setSelectedDisplayVolume(value / 100) }
        volumeStatus.stringValue = volumeValue.map {
            let percent = Int(($0.value * 100).rounded())
            return $0.hardware ? ui.text("硬件音量 · \(percent)%", "Hardware Volume · \(percent)%")
                : ui.text("软件音量 · \(percent)%", "Software Volume · \(percent)%")
        } ?? ui.text("此连接不支持读取显示器音量。", "Display volume is unavailable on this connection.")
    }

    func updateRate() {
        guard let ui = delegate else { return }
        let model = ui.displayConfiguration
        if let rate = model.currentRate {
            liveRate.stringValue = ui.currentRefreshRateLabel(rate)
        } else if let rate = model.estimatedRate {
            liveRate.stringValue = ui.text("实时估算 · \(ui.rateLabel(rate))", "Live Estimate · \(ui.rateLabel(rate))")
        } else if model.activeMode != nil {
            liveRate.stringValue = ui.text("正在识别当前刷新率…", "Reading current refresh rate…")
        } else {
            liveRate.stringValue = ui.text("无法读取当前刷新率。", "Current refresh rate is unavailable.")
        }
    }
}

extension DisplayPanelDelegate {
    func forcedHDRHelp() -> String {
        let model = displayConfiguration
        if model.selected?.isBuiltIn == true {
            return text("内建屏幕的 HDR 由 macOS 管理。", "macOS manages HDR for the built-in display.")
        }
        if model.currentLink?.hasForcedHDR == true {
            return text("开启后，在「连接色彩模式」中选择强制 HDR 档位。",
                        "After enabling, select a Forced HDR option in Connection Color Mode.")
        }
        if model.currentLink?.supportsSystemHDR == true {
            return text("此连接由 macOS 提供 HDR，可在可用时直接选择 HDR 档位。",
                        "macOS provides HDR on this connection. Select an HDR option when available.")
        }
        if model.currentLink == nil {
            return text("无法读取当前连接的色彩档位。", "The current connection’s color modes could not be read.")
        }
        return text("当前连接只提供 SDR 档位。", "The current connection exposes only SDR modes.")
    }

    func rateLabel(_ rate: Double) -> String {
        rate > 0 ? "\(rate.formatted(.number.precision(.fractionLength(0...3)))) Hz" : text("系统动态", "System-managed")
    }

    func currentRefreshRateLabel(_ rate: Double) -> String {
        let value = rateLabel(rate)
        return text("当前刷新率 · \(value)", "Current Refresh Rate · \(value)")
    }

    func formatLabel(_ format: DisplayLinkFormat, forced: Bool = false) -> String {
        let range = format.range == 1 ? text("全范围", "Full Range") : text("有限范围", "Limited Range")
        let dynamicRange = format.isHDR ? (forced ? text("强制 HDR", "Forced HDR") : "HDR") : "SDR"
        return "\(format.depth)-bit · \(dynamicRange) · \(format.encodingName) · \(range)"
    }

    func importDisplayProfile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["icc", "icm"].compactMap { UTType(filenameExtension: $0) }
        let display = displayConfiguration.selectedID
        panel.begin { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            do {
                let installed = try DisplayICCProfiles.importProfile(url)
                displayConfiguration.loadProfiles(reload: true)
                if displayConfiguration.selectedID == display { displayConfiguration.setProfile(.profile(installed)) }
            } catch {
                let alert = NSAlert(error: error)
                alert.messageText = text("无法导入颜色描述文件", "Could Not Import Color Profile")
                alert.runModal()
            }
        }
    }
}

extension DisplayPanelDelegate: NSMenuDelegate {
    func prepareQuickDisplayMenu() -> NSMenu {
        let menu = quickDisplayMenu
        let more = NSMenu()
        more.autoenablesItems = false
        let model = displayConfiguration
        quickBrightness = nil
        quickVolume = nil
        quickResolution = nil
        quickDisplayRateLabel = nil
        menu.removeAllItems()
        guard let selected = model.selected else { return more }
        let waiting = model.awaitingConfirmation
        let writable = model.canChangeMode
        if model.devices.count > 1 {
            let devices = NSMenu()
            devices.autoenablesItems = false
            for device in model.devices {
                devices.addItem(DisplayMenuAction(displayName(for: device), enabled: !waiting, selected: device.id == selected.id,
                                                  keepsPanelOpen: true) { [weak self] in
                    self?.selectFromStatusPanel(device.id)
                })
            }
            addDisplaySubmenu(devices, title: displayName(for: selected), icon: "display", to: menu)
        } else {
            let title = NSTextField(labelWithString: displayName(for: selected))
            title.font = .systemFont(ofSize: 15, weight: .semibold)
            let icon = NSImageView(image: NSImage(systemSymbolName: "display", accessibilityDescription: nil) ?? NSImage())
            icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            let header = NSStackView(views: [icon, title])
            header.alignment = .centerY
            header.spacing = 9
            header.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
            let item = NSMenuItem()
            item.view = header
            menu.addItem(item)
        }
        quickBrightness = addSlider(to: menu, title: text("亮度", "Brightness"), maximum: 100, icon: "sun.max") {
            [weak self] value in self?.externalBrightness.setLevel(value / 100, on: selected.id)
        }
        quickVolume = addSlider(to: menu, title: text("音量", "Volume"), maximum: 100, icon: "speaker.wave.2") {
            [weak self] value in self?.setSelectedDisplayVolume(value / 100)
        }
        let currentMode = model.activeMode
        let sizes = model.resolutionChoices
        quickResolution = addSlider(to: menu, title: text("分辨率", "Resolution"), maximum: 1,
                                    icon: "arrow.up.left.and.arrow.down.right") { [weak self] value in
            guard let self, displayConfiguration.selectedID == selected.id,
                  let target = displayConfiguration.resolutionChoices[safe: Int(value.rounded())] else { return }
            previewFromMenu(target, on: selected.id)
        }
        if let mode = currentMode {
            let label = NSTextField(labelWithString: model.currentRate.map(currentRefreshRateLabel)
                                    ?? text("正在识别当前刷新率…", "Reading current refresh rate…"))
            label.textColor = .secondaryLabelColor
            label.font = .menuFont(ofSize: 12)
            let rate = NSMenuItem()
            rate.view = label
            quickDisplayRateLabel = label
            more.addItem(rate)
            let modes = NSMenu()
            modes.autoenablesItems = false
            for choice in sizes {
                modes.addItem(DisplayMenuAction(choice.size, enabled: writable && !waiting,
                                                selected: choice.matchesDesktop(of: mode), keepsPanelOpen: true) {
                    [weak self] in self?.previewFromMenu(choice, on: selected.id)
                })
            }
            addDisplaySubmenu(modes, title: text("分辨率列表", "Resolution List"), icon: "rectangle.3.group", to: more)
            let refresh = NSMenu()
            refresh.autoenablesItems = false
            for candidate in model.refreshRateChoices {
                refresh.addItem(DisplayMenuAction(rateLabel(candidate.refreshRate), enabled: writable && !waiting,
                                                  selected: candidate.refreshRate == mode.refreshRate, keepsPanelOpen: true) {
                    [weak self] in self?.previewFromMenu(candidate, on: selected.id)
                })
            }
            addDisplaySubmenu(refresh, title: text("刷新率", "Refresh Rate"), icon: "speedometer", to: more)
            if model.showsHiDPIControl {
                let prefersHiDPI = model.prefersHiDPI
                let hiDPITitle = prefersHiDPI && !mode.hiDPI
                    ? text("高分辨率（HiDPI） · 暂未生效", "High Resolution (HiDPI) · Inactive")
                    : text("高分辨率（HiDPI）", "High Resolution (HiDPI)")
                more.addItem(DisplayMenuAction(hiDPITitle, icon: "sparkles",
                                               enabled: writable && !waiting, selected: prefersHiDPI) { [weak self] in
                    self?.openDisplaySettings()
                    self?.displayConfiguration.setPrefersHiDPI(!prefersHiDPI)
                })
            }
        }
        if let link = model.currentLink {
            let colors = NSMenu()
            colors.autoenablesItems = false
            let allowForced = model.settings.allowForcedHDR
            for format in link.selectableFormats(allowForcedHDR: allowForced) {
                colors.addItem(DisplayMenuAction(formatLabel(format, forced: !link.supportsSystemHDR),
                                                 enabled: writable && !waiting, selected: format == link.current,
                                                 keepsPanelOpen: true) {
                    [weak self] in
                    self?.previewDisplayFormatFromStatusMenu(format, on: selected.id)
                })
            }
            addDisplaySubmenu(colors, title: text("连接色彩模式", "Connection Color Mode"), icon: "paintpalette", to: more)
        }
        let allowForced = model.settings.allowForcedHDR
        let hdr = DisplayMenuAction(text("允许强制 HDR", "Allow Forced HDR"), icon: "sun.horizon",
                                    enabled: model.canToggleForcedHDR, selected: allowForced,
                                    keepsPanelOpen: true) { [weak self] in
            self?.setForcedHDRFromStatusMenu(!allowForced, on: selected.id)
        }
        hdr.toolTip = forcedHDRHelp()
        more.addItem(hdr)
        if model.currentICC != nil {
            let profiles = NSMenu()
            profiles.autoenablesItems = false
            profiles.delegate = self
            quickProfileMenu = profiles
            populateProfileMenu(profiles)
            addDisplaySubmenu(profiles, title: text("颜色描述文件", "Color Profile"), icon: "circle.lefthalf.filled", to: more)
        }
        updateQuickDisplayLevels()
        updateQuickModeReadback()
        model.setSampling(true)
        return more
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === quickProfileMenu else { return }
        displayConfiguration.loadProfiles()
        populateProfileMenu(menu)
    }

    func populateProfileMenu(_ menu: NSMenu) {
        let model = displayConfiguration
        menu.removeAllItems()
        guard let profile = model.currentICC else { return }
        let canChange = model.canChangeMode && !model.awaitingConfirmation
        func addChoice(_ title: String, _ selection: DisplayICCSelection) {
            let id = model.selectedID
            menu.addItem(DisplayMenuAction(title, enabled: canChange, selected: profile.selection == selection,
                                           keepsPanelOpen: true) { [weak self] in
                guard let self, self.displayConfiguration.selectedID == id else { return }
                self.displayConfiguration.setProfile(selection)
                self.updateProfileControls()
            })
        }
        addChoice(text("出厂", "Factory"), .factory)
        let profiles = model.selectableProfiles
        if case let .profile(url) = profile.selection, !profiles.contains(where: { $0.url == url }) {
            menu.addItem(DisplayMenuAction(text("当前描述文件不可用", "Current Profile Unavailable"),
                                           enabled: false, selected: true) {})
        }
        for item in profiles {
            addChoice(item.name, .profile(item.url))
        }
        if !model.profilesLoaded {
            menu.addItem(DisplayMenuAction(text("正在加载…", "Loading…"), enabled: false) {})
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === quickDisplayMenu else { return }
        let settingsVisible = managedDisplayControls != nil && settingsPage == .displays
        displayConfiguration.setSampling(settingsVisible)
        quickDisplayRateLabel = nil
        quickBrightness = nil
        quickVolume = nil
        quickResolution = nil
        quickProfileMenu = nil
        menu.removeAllItems()
    }

    func updateQuickDisplayLevels() {
        guard let id = displayConfiguration.selectedID else { return }
        let ready = !displayConfiguration.awaitingConfirmation
        quickBrightness?.update(title: text("亮度", "Brightness"), fraction: externalBrightness.brightness(on: id), canAdjust: ready)
        quickVolume?.update(title: text("音量", "Volume"), fraction: selectedDisplayVolume()?.value, canAdjust: ready)
    }

    func updateQuickModeReadback() {
        guard let quickResolution else { return }
        let model = displayConfiguration
        let sizes = model.resolutionChoices
        let index = model.activeMode.flatMap { mode in sizes.firstIndex { $0.matchesDesktop(of: mode) } }
        quickResolution.updateResolution(model.activeMode?.size ?? "—", index: index, count: sizes.count,
                                         canAdjust: model.canChangeMode && !model.awaitingConfirmation)
        if let rate = model.currentRate {
            quickDisplayRateLabel?.stringValue = currentRefreshRateLabel(rate)
        }
    }

    private func previewFromMenu(_ mode: DisplayModeValue, on id: CGDirectDisplayID) {
        previewDisplayModeFromStatusMenu(mode, on: id)
    }

    private func addDisplaySubmenu(_ submenu: NSMenu, title: String, icon: String, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        item.submenu = submenu
        item.isEnabled = !submenu.items.isEmpty
        menu.addItem(item)
    }

    @discardableResult
    private func addSlider(to menu: NSMenu, title: String, maximum: Double, icon: String,
                           action: @escaping (Double) -> Void) -> DisplayMenuSliderRow {
        let view = DisplayMenuSliderRow(title: title, maximum: maximum, icon: icon)
        view.slider.adjust = action
        let item = NSMenuItem()
        item.view = view
        menu.addItem(item)
        return view
    }
}

@MainActor
final class DisplayMenuSliderRow: NSView {
    let slider: DisplayAdjustmentSlider
    private let caption = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")

    init(title: String, maximum: Double, icon: String) {
        slider = DisplayAdjustmentSlider(maximum: maximum)
        super.init(frame: .zero)
        slider.setAccessibilityLabel(title)
        caption.stringValue = title
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        valueLabel.stringValue = "—"
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        valueLabel.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [caption, spacer, valueLabel])
        header.alignment = .centerY
        let symbol = NSImageView(image: NSImage(systemSymbolName: icon, accessibilityDescription: nil) ?? NSImage())
        symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        symbol.contentTintColor = .secondaryLabelColor
        let control = NSStackView(views: [symbol, slider])
        control.alignment = .centerY
        control.spacing = 8
        let stack = NSStackView(views: [header, control])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            control.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(title: String, fraction: Double?, canAdjust: Bool) {
        slider.isEnabled = fraction != nil && canAdjust
        if let fraction {
            let percent = Int((fraction * 100).rounded())
            slider.doubleValue = fraction * 100
            valueLabel.stringValue = "\(percent)%"
        } else {
            valueLabel.stringValue = "—"
        }
        caption.stringValue = title
    }

    func updateResolution(_ label: String, index: Int?, count: Int, canAdjust: Bool) {
        valueLabel.stringValue = label
        slider.maxValue = Double(max(1, count - 1))
        slider.numberOfTickMarks = count > 1 ? count : 0
        slider.allowsTickMarkValuesOnly = count > 1
        slider.doubleValue = Double(index ?? 0)
        slider.isEnabled = index != nil && canAdjust && count > 1
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

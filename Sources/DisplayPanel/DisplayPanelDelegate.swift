import AppKit
import DisplayControl
import FinderGroupChannel

@MainActor
final class DisplayPanelDelegate: NSObject, NSApplicationDelegate {
    private var controller: DisplayController?
    private var writeLock: DisplayWriteLock?
    private var window: NSWindow?
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private let statusPanel = StatusMenuPanel()
    weak var quickProfileMenu: NSMenu?
    var quickBrightness: DisplayMenuSliderRow?
    var quickVolume: DisplayMenuSliderRow?
    var quickResolution: DisplayMenuSliderRow?
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var choices: [DisplayFeature: NSButton] = [:]
    private var driverInfoIcons: [DisplayFeature: NSImageView] = [:]
    private var menuChoices: [DisplayFeature: NSMenuItem] = [:]
    private var restoreButton: NSButton?
    private weak var externalAudioSwitch: SettingsSwitch?
    private weak var externalAudioStatus: NSTextField?
    private weak var externalAudioAction: NSButton?
    private weak var brightnessSwitch: SettingsSwitch?
    private weak var brightnessSlider: NSSlider?
    private weak var brightnessStatus: NSTextField?
    var managedDisplayControls: ManagedDisplayControls?
    let displayConfiguration = DisplayConfigurationController()
    private(set) var quickDisplayMenu = NSMenu()
    weak var quickDisplayRateLabel: NSTextField?
    private var softwareAudioLevels: [String: Double] = [:]
    private var modeConfirmation: NSAlert?
    private var statusMenuPreview = false
    weak var settingsSidebar: SettingsSidebar?
    weak var settingsPane: NSView?
    weak var activeShortcutRecorder: ShortcutInput?
    weak var generalMenuBarIconSwitch: SettingsSwitch?
    var loginItemSettings: LoginItemSettings?
    private var startedAsLoginItem = false
    var shortcutFeedback: String?
    private var snapshot: DisplaySnapshot?
    private var busy = false
    private let lifecycleVerification = Bundle.main.bundleIdentifier == "local.quietfacet.QuietFacet.LifecycleVerification"
    var preferences = AppPreferences.load()
    let shortcuts = ShortcutRegistrar()
    let capture = CaptureCoordinator()
    let finder = FinderHost()
    let externalAudio = ExternalDisplayAudioController()
    let externalBrightness = ExternalBrightnessController()
    private let brightnessFeedback = BrightnessFeedback()
    var settingsPage = SettingsPage.capture
    private var failedShortcuts: Set<CaptureMode> = []
    private var crossAppHotKeyAcceptance: CrossAppHotKeyAcceptance?

    func applicationWillFinishLaunching(_ notification: Notification) {
        startedAsLoginItem = LoginItemLaunch.startsInBackground(
            arguments: CommandLine.arguments, event: NSAppleEventManager.shared().currentAppleEvent
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let verifyingHotKey = Bundle.main.bundleIdentifier == CrossAppHotKeyAcceptance.bundleIdentifier
        if verifyingHotKey { preferences = AppPreferences() }
        applyAppearance()
        installAppMenu()
        shortcuts.onPress = { [weak self] mode in
            guard let self else { return }
            if let crossAppHotKeyAcceptance { crossAppHotKeyAcceptance.keyPressed(mode) }
            else { startCapture(mode) }
        }
        for mode in CaptureMode.allCases {
            do { try shortcuts.replace(mode, with: preferences.shortcuts[mode]) }
            catch { failedShortcuts.insert(mode) }
        }
        if verifyingHotKey {
            showSettings()
            let verification = CrossAppHotKeyAcceptance(capture: capture, preferences: { [weak self] in
                self?.preferences ?? AppPreferences()
            }, menuHidden: { [weak self] in
                guard let self else { return false }
                return statusItem == nil && !AppPreferences.load().statusIcon && window?.isVisible == true
            }, hideMenu: { [weak self] in
                self?.hideMenuBarIcon()
            }, shortcutRegistered: !failedShortcuts.contains(.window))
            crossAppHotKeyAcceptance = verification
            verification.show()
            return
        }
        finder.publish(preferences)
        do {
            writeLock = try DisplayWriteLock(directory: DisplayStorage.directory)
            controller = try DisplayController(
                driver: IORegistryDisplayDriver(),
                support: DisplaySupport.bundled(),
                journal: RecoveryJournal(url: DisplayStorage.directory.appending(path: "DisplayRecovery.json"))
            )
            displayConfiguration.canWrite = true
            DeploymentProfileCleanup.checkInstalledCopy()
        } catch {
            let alert = NSAlert()
            alert.messageText = text("无法启动显示控制", "Could not start Display Controls")
            alert.informativeText = error.localizedDescription
            NSLog("%@", alert.informativeText)
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.capture.displaysChanged()
                self?.scheduleRefresh()
                guard let self, !self.lifecycleVerification else { return }
                let previous = Dictionary(uniqueKeysWithValues: self.displayConfiguration.devices.map { ($0.id, $0.identity) })
                self.displayConfiguration.refresh()
                let current = Dictionary(uniqueKeysWithValues: self.displayConfiguration.devices.map { ($0.id, $0.identity) })
                if self.displayConfiguration.canWrite {
                    if previous != current {
                        self.externalBrightness.refresh(restore: true)
                    } else {
                        self.externalBrightness.repositionShading()
                    }
                }
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleRefresh()
                self?.externalAudio.didWake()
                guard let self, !self.lifecycleVerification else { return }
                self.softwareAudioLevels.removeAll()
                self.displayConfiguration.refresh(wake: true)
                if self.displayConfiguration.canWrite { self.externalBrightness.refresh(restore: true) }
            }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.externalAudio.willSleep()
                self?.externalBrightness.suspend()
                self?.displayConfiguration.stop()
            }
        }
        statusPanel.onClose = { [weak self] in
            guard let self else { return }
            if statusMenuPreview {
                statusMenuPreview = false
                displayConfiguration.finishPreview(keep: false)
            }
            if managedDisplayControls == nil { displayConfiguration.setDetailsVisible(false) }
            externalBrightness.refreshKeyTarget()
        }
        if !lifecycleVerification {
            displayConfiguration.onChange = { [weak self] in self?.updateManagedDisplayControls() }
            displayConfiguration.onEstimate = { [weak self] in self?.updateRefreshEstimate() }
            displayConfiguration.onProfilesChange = { [weak self] in self?.updateProfileControls() }
            displayConfiguration.refresh()
            externalAudio.onChange = { [weak self] in
                self?.updateExternalAudioControls()
                self?.syncSoftwareVolume()
                self?.externalBrightness.updateVolumeKeys()
                self?.managedDisplayControls?.updateVolume()
                self?.updateQuickDisplayLevels()
            }
            externalAudio.onVolumeChange = { [weak self] in
                self?.syncSoftwareVolume()
                self?.managedDisplayControls?.updateVolume()
                self?.updateQuickDisplayLevels()
            }
            externalAudio.start()
            externalBrightness.onChange = { [weak self] in
                self?.updateBrightnessControls()
                self?.managedDisplayControls?.updateLevels()
                self?.updateQuickDisplayLevels()
            }
            externalBrightness.onPoll = { [weak self] in
                self?.syncSoftwareVolume()
                self?.externalBrightness.updateVolumeKeys()
                self?.managedDisplayControls?.updateVolume()
                self?.updateQuickDisplayLevels()
            }
            externalBrightness.displayControlsVisible = { [weak self] in
                guard let self else { return false }
                return statusPanel.isVisible || (settingsPage == .displays && window?.isVisible == true)
            }
            externalBrightness.preferredKeyTarget = { [weak self] in
                guard let self, statusPanel.isVisible || window?.isKeyWindow == true
                else { return nil }
                return displayConfiguration.selectedID
            }
            externalBrightness.ownedMirrorTarget = { [weak self] in self?.displayConfiguration.ownedMirrorTarget }
            externalBrightness.connectedDisplays = { [weak self] in self?.displayConfiguration.devices.map(\.id) ?? [] }
            externalBrightness.physicalScreen = { [weak self] id in self?.displayConfiguration.physicalScreen(for: id) ?? id }
            externalBrightness.hardwareVolumeTarget = { [weak self] in
                guard let self, displayConfiguration.canWrite else { return nil }
                let audio = DisplayAudioSystem()
                let matches = displayConfiguration.devices.filter {
                    externalBrightness.volume(on: $0.id) != nil && audio.isPhysicalOutput(for: $0.name)
                        && audio.volume(for: $0.name, builtIn: false) == nil
                }
                return matches.count == 1 ? matches.first?.id : nil
            }
            externalBrightness.onVolumeFeedback = { [weak self] id, fraction in
                guard let self else { return }
                brightnessFeedback.preview(displayID: displayConfiguration.presentationScreen(for: id),
                                           fraction: fraction, title: text("音量", "Volume"),
                                           icon: fraction == 0 ? "speaker.slash" : "speaker.wave.2")
            }
            externalBrightness.shouldRestore = { [weak self] id in self?.displayConfiguration.automaticRestore(on: id) == true }
            externalBrightness.onReset = { [weak self] in self?.brightnessFeedback.clear() }
            externalBrightness.onPending = { [weak self] displayID, level in
                guard let self else { return }
                brightnessFeedback.preview(displayID: displayConfiguration.presentationScreen(for: displayID), fraction: level,
                                           title: text("屏幕亮度", "Display Brightness"))
            }
            externalBrightness.onApplied = { [weak self] displayID, level, shade, fromKeyboard in
                guard let self else { return }
                brightnessFeedback.update(displayID: displayID, on: displayConfiguration.presentationScreen(for: displayID),
                                          fraction: level, dimming: shade,
                                          blacksOutAtZero: externalBrightness.canRecoverBlackout(on: displayID),
                                          showHUD: fromKeyboard,
                                          title: text("屏幕亮度", "Display Brightness"))
            }
            if displayConfiguration.canWrite { externalBrightness.start() }
        }
        if !lifecycleVerification { perform { await $0.reapply() } }
        installStatusMenu()
        if lifecycleVerification, let report = Bundle.main.object(forInfoDictionaryKey: "QuietFacetLifecycleReport") as? String {
            NSApp.setActivationPolicy(.accessory)
            Task { await verifyLifecycle(report: URL(fileURLWithPath: report)) }
        } else if startedAsLoginItem || LoginItemLaunch.startsInBackground(
            arguments: CommandLine.arguments, event: NSAppleEventManager.shared().currentAppleEvent
        ) {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showSettings()
        }
    }

    func application(_ application: NSApplication, shouldSaveSecureApplicationState coder: NSCoder) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusPanel.close()
        crossAppHotKeyAcceptance?.stop()
        capture.cancel()
        shortcuts.stop()
        externalAudio.stop()
        externalBrightness.suspend()
        displayConfiguration.stop()
        refreshTask?.cancel()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        activeShortcutRecorder?.didEnd?()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        loginItemSettings?.refresh()
        crossAppHotKeyAcceptance?.refreshStatus()
        externalAudio.refresh()
        if !lifecycleVerification { displayConfiguration.refresh() }
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, let controller else { return }
            let current = await controller.reapply()
            guard !Task.isCancelled else { return }
            snapshot = current
            updateControls()
        }
    }

    @objc func showSettings() {
        presentSettings(followWindowDisplay: true)
    }

    private func presentSettings(followWindowDisplay: Bool) {
        if window == nil {
            let size = NSSize(width: 860, height: 630)
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            window.title = settingsPage.title(preferences.language)
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .shadow
            window.minSize = NSSize(width: 760, height: 480)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.delegate = self
            window.contentViewController = makeSettingsController()
            window.setContentSize(size)
            window.center()
            self.window = window
            if followWindowDisplay && settingsPage == .displays { selectSettingsDisplay() }
            if statusItem == nil { refreshStatusMenu() }
        }

        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        if !lifecycleVerification { NSApp.activate() }
        updateControls()
        perform { await $0.snapshot() }
    }

    func selectSettingsDisplay() {
        displayConfiguration.select(on: window?.screen ?? NSScreen.screens.first {
            $0.frame.contains(NSEvent.mouseLocation)
        })
    }

    func makeDisplayContent() -> NSStackView {
        displayConfiguration.setDetailsVisible(true)
        let stack = form()
        let controls = ManagedDisplayControls(self)
        managedDisplayControls = controls
        controls.append(to: stack)
        stack.addArrangedSubview(heading(text("亮度与音量", "Brightness and Volume"), compact: true))
        let keyTitle = text("用 F1/F2 调整外接屏亮度", "Control External Brightness with F1/F2")
        let brightnessToggle = SettingsSwitch()
        brightnessToggle.setAccessibilityLabel(keyTitle)
        brightnessToggle.perform = { [weak self] enabled in
            if self?.displayConfiguration.canWrite == true { self?.externalBrightness.setEnabled(enabled) }
        }
        let sliderTitle = text("亮度", "Brightness")
        let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: self, action: #selector(setBrightness(_:)))
        slider.isContinuous = false
        slider.setAccessibilityLabel(sliderTitle)
        slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 145).isActive = true
        let brightnessLabel = helperText("")
        brightnessSwitch = brightnessToggle
        brightnessSlider = slider
        brightnessStatus = brightnessLabel
        let zeroDetail = text("启用 F1/F2 后，0% 时画面全黑。按 F2 恢复。", "With F1/F2 enabled, 0% blacks out the display. Press F2 to restore it.")
        appendWide(settingsGroup([row(keyTitle, brightnessToggle), row(sliderTitle, slider, detail: zeroDetail), brightnessLabel]
                                 + controls.brightnessRows()), to: stack)
        updateBrightnessControls()
        controls.appendConfiguration(to: stack)
        if !lifecycleVerification { displayConfiguration.loadProfiles() }

        stack.addArrangedSubview(heading(text("图像输出", "Image Output"), compact: true))
        let dither = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleDithering))
        let uniformity = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleUniformity))
        dither.setAccessibilityLabel(title(for: .dithering))
        uniformity.setAccessibilityLabel(title(for: .uniformity))
        dither.allowsMixedState = true
        uniformity.allowsMixedState = true
        choices = [.dithering: dither, .uniformity: uniformity]

        let restore = NSButton(title: text("恢复原状态", "Restore Original State"), target: self, action: #selector(restoreDisplays))
        restore.bezelStyle = .rounded
        restoreButton = restore

        appendWide(settingsGroup([
            driverRow(.dithering, control: dither),
            driverRow(.uniformity, control: uniformity, detail: text(
                "在受支持的内建屏幕上关闭边缘亮度补偿。",
                "Turns off edge brightness compensation on supported built-in displays.")),
            row(text("驱动状态", "Driver State"), restore),
        ]), to: stack)
        stack.addArrangedSubview(heading(text("音频输出", "Audio Output"), compact: true))
        let audioTitle = text("外接显示器音量控制", "External Display Volume Control")
        let audioSwitch = SettingsSwitch()
        audioSwitch.setAccessibilityLabel(audioTitle)
        audioSwitch.perform = { [weak self] enabled in self?.externalAudio.setEnabled(enabled) }
        let audioStatus = helperText("")
        let audioAction = NSButton(title: "", target: self, action: #selector(manageExternalAudio))
        audioAction.bezelStyle = .rounded
        externalAudioSwitch = audioSwitch
        externalAudioStatus = audioStatus
        externalAudioAction = audioAction
        appendWide(settingsGroup([row(audioTitle, audioSwitch), audioStatus, audioAction]), to: stack)
        updateExternalAudioControls()
        return stack
    }

    @objc private func setBrightness(_ sender: NSSlider) {
        if let id = displayConfiguration.selectedID { externalBrightness.setLevel(sender.doubleValue / 100, on: id) }
    }

    private func updateBrightnessControls() {
        let state = externalBrightness
        brightnessSwitch?.state = state.enabled ? .on : .off
        brightnessSwitch?.isEnabled = displayConfiguration.canWrite
        let selected = displayConfiguration.selected
        let level = selected.flatMap { state.brightness(on: $0.id) }
        brightnessSlider?.isEnabled = level != nil
        brightnessSlider?.doubleValue = (level ?? 0) * 100
        if let level, let selected {
            let value = Int((level * 100).rounded())
            let keys = state.keysActive ? text("F1/F2 已接管", "F1/F2 active")
                : state.enabled ? text("等待亮度键可用", "Waiting for brightness keys")
                : text("F1/F2 已关闭", "F1/F2 off")
            let source = state.combined(on: selected.id) ? text("组合亮度", "Combined Brightness")
                : state.hasHardware(on: selected.id) ? text("硬件亮度", "Hardware Brightness")
                : text("软件亮度", "Software Brightness")
            brightnessStatus?.stringValue = "\(displayName(for: selected)) · \(source) \(value)% · \(keys)"
        } else if state.failed {
            brightnessStatus?.stringValue = text("无法确认外接屏亮度。", "Could not confirm external display brightness.")
        } else {
            brightnessStatus?.stringValue = text("等待可读取硬件亮度的外接屏。", "Waiting for an external display with readable hardware brightness.")
        }
    }

    func selectedDisplayVolume() -> (value: Double, hardware: Bool)? {
        guard let device = displayConfiguration.selected else { return nil }
        if let value = systemVolume(for: device) {
            return (value, false)
        }
        let audio = DisplayAudioSystem()
        if !audio.isPhysicalOutput(for: device.name), let value = audio.outputVolume {
            return (value, false)
        }
        return externalBrightness.volume(on: device.id).map { ($0, true) }
    }

    private func systemVolume(for device: DisplayConfigurationController.Device) -> Double? {
        DisplayAudioSystem().volume(for: device.name, builtIn: device.isBuiltIn)
            ?? (externalAudio.state == .active ? externalAudio.softwareVolume(for: device.name) : nil)
    }

    private func setSystemVolume(_ value: Double, for device: DisplayConfigurationController.Device) -> Bool {
        let audio = DisplayAudioSystem()
        if audio.volume(for: device.name, builtIn: device.isBuiltIn) != nil {
            return audio.setVolume(value, for: device.name, builtIn: device.isBuiltIn)
        }
        return externalAudio.state == .active && externalAudio.setSoftwareVolume(value, for: device.name)
    }

    func setSelectedDisplayVolume(_ value: Double) {
        guard displayConfiguration.canWrite, let device = displayConfiguration.selected else { return }
        guard let current = selectedDisplayVolume() else { return }
        if current.hardware {
            externalBrightness.setVolume(value, on: device.id)
        } else {
            if systemVolume(for: device) != nil {
                guard setSystemVolume(value, for: device), let actual = systemVolume(for: device) else { return }
                if !device.isBuiltIn {
                    displayConfiguration.saveSoftwareVolume(actual, previous: current.value, for: device)
                    if let key = device.identity?.storageKey { softwareAudioLevels[key] = actual }
                }
            } else {
                guard DisplayAudioSystem().setOutputVolume(value) else { return }
            }
            managedDisplayControls?.updateVolume()
            updateQuickDisplayLevels()
        }
    }

    func restoreSelectedDisplay() {
        guard let device = displayConfiguration.selected else { return }
        displayConfiguration.restore { value in
            guard setSystemVolume(value, for: device) else { return false }
            if let key = device.identity?.storageKey { softwareAudioLevels[key] = systemVolume(for: device) ?? value }
            return true
        }
        externalBrightness.restore(on: device.id)
    }

    private func syncSoftwareVolume() {
        guard displayConfiguration.canWrite else { return }
        var observed: [String: Double] = [:]
        for device in displayConfiguration.devices where !device.isBuiltIn {
            guard let key = device.identity?.storageKey, let current = systemVolume(for: device) else { continue }
            if let previous = softwareAudioLevels[key] {
                if abs(current - previous) >= 0.005 {
                    displayConfiguration.saveSoftwareVolume(current, previous: previous, for: device)
                }
                observed[key] = current
            } else if let saved = displayConfiguration.savedSoftwareVolume(for: device), abs(current - saved) >= 0.005 {
                if setSystemVolume(saved, for: device) { observed[key] = systemVolume(for: device) ?? saved }
            } else {
                observed[key] = current
            }
        }
        softwareAudioLevels = observed
    }

    func openDisplaySettings() {
        settingsPage = .displays
        reloadSettings()
        presentSettings(followWindowDisplay: false)
    }

    func previewDisplayModeFromStatusMenu(_ mode: DisplayModeValue, on id: CGDirectDisplayID) {
        guard statusPanel.isVisible, !displayConfiguration.awaitingConfirmation,
              displayConfiguration.selectedID == id, displayConfiguration.activeMode != mode else { return }
        statusMenuPreview = true
        displayConfiguration.previewMode(mode)
        if !displayConfiguration.awaitingConfirmation { statusMenuPreview = false }
    }

    func previewDisplayFormatFromStatusMenu(_ format: DisplayLinkFormat, on id: CGDirectDisplayID) {
        guard statusPanel.isVisible, !displayConfiguration.awaitingConfirmation,
              displayConfiguration.selectedID == id, displayConfiguration.currentLink?.current != format else { return }
        statusMenuPreview = true
        displayConfiguration.previewFormat(format)
        if !displayConfiguration.awaitingConfirmation { statusMenuPreview = false }
    }

    func setForcedHDRFromStatusMenu(_ enabled: Bool, on id: CGDirectDisplayID) {
        guard statusPanel.isVisible, displayConfiguration.selectedID == id else { return }
        displayConfiguration.setAllowForcedHDR(enabled)
        statusPanel.updateMoreMenu { prepareMoreMenu() }
    }

    private func updateManagedDisplayControls() {
        updateControls()
        externalBrightness.refreshKeyTarget()
        syncSoftwareVolume()
        updateBrightnessControls()
        managedDisplayControls?.update()
        updateQuickDisplayLevels()
        updateQuickModeReadback()
        displayConfiguration.setSampling(quickDisplayRateLabel != nil || (window?.isVisible == true && settingsPage == .displays))
        updateModeConfirmation()
    }

    func updateProfileControls() {
        managedDisplayControls?.updateProfiles()
        if let menu = quickProfileMenu {
            populateProfileMenu(menu)
            statusPanel.refreshExpandedMenu(menu)
        }
    }

    private func updateModeConfirmation() {
        if statusMenuPreview {
            if displayConfiguration.awaitingConfirmation {
                statusPanel.confirmDisplayChange(title: text("保留显示更改？", "Keep Display Changes?"),
                                                message: displayChangeMessage(),
                                                keep: text("保留更改", "Keep Changes"),
                                                revert: text("还原", "Revert")) { [weak self] keep in
                    self?.displayConfiguration.finishPreview(keep: keep)
                }
            } else {
                statusMenuPreview = false
                statusPanel.close()
            }
            return
        }
        if displayConfiguration.awaitingConfirmation {
            guard modeConfirmation == nil, let window, window.isVisible, window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = text("保留显示更改？", "Keep Display Changes?")
            alert.informativeText = displayChangeMessage()
            alert.addButton(withTitle: text("保留更改", "Keep Changes"))
            alert.addButton(withTitle: text("还原", "Revert"))
            modeConfirmation = alert
            alert.beginSheetModal(for: window) { [weak self, weak alert] result in
                guard let self, let alert, self.modeConfirmation === alert else { return }
                self.modeConfirmation = nil
                self.displayConfiguration.finishPreview(keep: result == .alertFirstButtonReturn)
            }
        } else if let alert = modeConfirmation {
            modeConfirmation = nil
            if let parent = alert.window.sheetParent { parent.endSheet(alert.window) }
        }
    }

    private func displayChangeMessage() -> String {
        let timeout = text("15 秒内未确认将自动恢复原来的显示配置。",
                           "The previous display configuration will be restored after 15 seconds.")
        guard let mode = displayConfiguration.activeMode, let output = displayConfiguration.scaledOutput(for: mode)
        else { return timeout }
        return text("桌面保持 \(mode.size) HiDPI，显示器接收 \(output.size) · \(rateLabel(output.refreshRate)) 的缩放信号。\n\(timeout)",
                    "The desktop stays at \(mode.size) HiDPI. The display receives a scaled \(output.size) signal at \(rateLabel(output.refreshRate)).\n\(timeout)")
    }

    private func updateRefreshEstimate() {
        managedDisplayControls?.updateRate()
        if let rate = displayConfiguration.estimatedRate {
            quickDisplayRateLabel?.stringValue = text("实时估算 · \(rateLabel(rate))", "Live Estimate · \(rateLabel(rate))")
        }
    }

    @objc private func manageExternalAudio() {
        if externalAudio.state == .failed {
            externalAudio.refresh()
        } else if externalAudio.state == .componentRequired || externalAudio.hasLegacyOutputName {
            if let package = Bundle.main.url(forResource: "QuietFacetAudio", withExtension: "pkg") {
                NSWorkspace.shared.open(package)
            }
        }
    }

    private func updateExternalAudioControls() {
        externalAudioSwitch?.state = externalAudio.enabled ? .on : .off
        let message: String
        let action: String?
        switch externalAudio.state {
        case .off:
            message = text("使用 macOS 音量滑块和音量键调节受支持的外接显示器。",
                           "Use the macOS volume slider and keys with a supported external display.")
            action = nil
        case .componentRequired:
            message = text("请安装或更新 QuietFacet 音频组件。", "Install or update the QuietFacet audio component.")
            action = Bundle.main.url(forResource: "QuietFacetAudio", withExtension: "pkg") == nil
                ? nil : text("安装或更新音频组件…", "Install or Update Audio Component…")
        case .starting:
            message = text("正在准备外接显示器音频…", "Preparing external display audio…")
            action = nil
        case .waitingForDisplay:
            message = text("未检测到可用的显示器音频输出。请连接支持双声道 48 kHz 音频的 DisplayPort 或 HDMI 显示器。",
                           "No compatible display audio output detected. Connect a DisplayPort or HDMI display with stereo 48 kHz audio.")
            action = nil
        case .chooseDisplay:
            message = text("检测到多个显示器音频输出。请在「控制中心 → 声音」中选择要使用的显示器。",
                           "Multiple display audio outputs detected. Choose a display in Control Center → Sound.")
            action = nil
        case .standby:
            message = text("唤醒后将重新连接音频。", "Audio will reconnect after wake.")
            action = nil
        case .ready:
            let output = externalAudio.virtualOutputName ?? "QuietFacet"
            message = text("在「控制中心 → 声音」中选择「\(output)」。",
                           "Choose “\(output)” in Control Center → Sound.")
            action = externalAudio.hasLegacyOutputName ? text("更新音频组件…", "Update Audio Component…") : nil
        case .active:
            let display = externalAudio.displayName ?? text("外接显示器", "the external display")
            message = text("正在使用 QuietFacet 调节「\(display)」的音量。",
                           "QuietFacet is controlling volume for \(display).")
            action = externalAudio.hasLegacyOutputName ? text("更新音频组件…", "Update Audio Component…") : nil
        case .failed:
            message = text("无法启动显示器音频。", "Could not start display audio.")
            action = text("重试", "Retry")
        }
        externalAudioStatus?.stringValue = message
        externalAudioAction?.title = action ?? ""
        externalAudioAction?.isHidden = action == nil
    }

    private func installAppMenu() {
        let main = NSMenu()
        let app = NSMenuItem(title: "QuietFacet", action: nil, keyEquivalent: "")
        main.addItem(app)
        let submenu = NSMenu()
        let settings = submenu.addItem(withTitle: text("设置…", "Settings…"), action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        submenu.addItem(.separator())
        submenu.addItem(withTitle: text("退出", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = submenu
        NSApp.mainMenu = main
    }

    private func installStatusMenu() {
        guard preferences.statusIcon else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "crop", accessibilityDescription: text("快捷菜单", "Quick Menu"))
        let menu = NSMenu()
        menu.autoenablesItems = false
        let hasCapture = !preferences.menuCaptures.isEmpty
        let hasDisplay = preferences.menuDithering || preferences.menuUniformity
        quickDisplayMenu = NSMenu()
        quickDisplayMenu.delegate = self
        quickDisplayMenu.autoenablesItems = false
        for mode in CaptureMode.allCases where preferences.menuCaptures.contains(mode) {
            let chord = failedShortcuts.contains(mode) ? nil : preferences.shortcuts[mode]
            let menuItem = menu.addItem(withTitle: mode.title(preferences.language), action: #selector(menuCapture(_:)),
                                        keyEquivalent: chord?.key.lowercased() ?? "")
            if let chord { menuItem.keyEquivalentModifierMask = chord.menuModifiers }
            menuItem.representedObject = mode.rawValue
            menuItem.target = self
        }
        if hasCapture && hasDisplay { menu.addItem(.separator()) }
        let dither = menu.addItem(withTitle: title(for: .dithering), action: #selector(toggleDithering), keyEquivalent: "")
        let uniformity = menu.addItem(withTitle: title(for: .uniformity), action: #selector(toggleUniformity), keyEquivalent: "")
        dither.target = self
        uniformity.target = self
        menuChoices = [:]
        if preferences.menuDithering { menuChoices[.dithering] = dither } else { menu.removeItem(dither) }
        if preferences.menuUniformity { menuChoices[.uniformity] = uniformity } else { menu.removeItem(uniformity) }
        item.button?.target = self
        item.button?.action = #selector(toggleStatusPanel(_:))
        statusMenu = menu
        statusItem = item
    }

    @objc private func toggleStatusPanel(_ button: NSStatusBarButton) {
        if statusPanel.isVisible {
            statusPanel.close()
        } else if statusMenu != nil, let buttonWindow = button.window {
            var anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let statusScreen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) }
                ?? buttonWindow.screen
            var screen = statusScreen
            if let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type) {
                let pointer = NSEvent.mouseLocation
                if let clickedScreen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }),
                   pointer.y >= clickedScreen.frame.maxY - anchor.height - 8, clickedScreen != statusScreen {
                    screen = clickedScreen
                    anchor.origin = NSPoint(x: pointer.x - anchor.width / 2, y: clickedScreen.frame.maxY - anchor.height)
                }
            }
            showStatusPanel(from: button, at: anchor, on: screen)
        }
    }

    private func showStatusPanel(from button: NSStatusBarButton, at anchor: NSRect, on screen: NSScreen?) {
        if displayConfiguration.devices.isEmpty { displayConfiguration.refresh() }
        displayConfiguration.select(on: screen)
        displayConfiguration.setDetailsVisible(true)
        let footer = StatusMenuPanel.Footer(
            more: prepareMoreMenu(),
            expandTitle: text("更多功能", "More Actions"),
            collapseTitle: text("收起更多功能", "Hide More Actions"),
            settingsTitle: text("打开 QuietFacet 主窗口", "Open QuietFacet"),
            openSettings: { [weak self] in self?.showSettings() }
        )
        statusPanel.show(from: button, at: anchor, root: quickDisplayMenu, footer: footer)
        externalBrightness.refreshKeyTarget()
    }

    func selectFromStatusPanel(_ id: CGDirectDisplayID) {
        guard statusPanel.isVisible, !displayConfiguration.awaitingConfirmation,
              displayConfiguration.selectedID != id else { return }
        displayConfiguration.select(id)
        statusPanel.updateMoreMenu { prepareMoreMenu() }
    }

    private func prepareMoreMenu() -> NSMenu {
        let more = prepareQuickDisplayMenu()
        if !more.items.isEmpty { more.addItem(.separator()) }
        if let statusMenu, !statusMenu.items.isEmpty {
            let tools = NSMenuItem(title: text("工具", "Tools"), action: nil, keyEquivalent: "")
            tools.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
            tools.submenu = statusMenu
            more.addItem(tools)
            more.addItem(.separator())
        }
        let hide = more.addItem(withTitle: text("隐藏菜单栏图标", "Hide Menu Bar Icon"),
                                action: #selector(hideMenuBarIcon), keyEquivalent: "")
        hide.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)
        hide.target = self
        let quit = more.addItem(withTitle: text("退出", "Quit"),
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        quit.target = NSApp
        return more
    }

    @objc private func hideMenuBarIcon() {
        // Let AppKit finish dismissing the menu before removing its status item.
        DispatchQueue.main.async { [weak self] in
            guard let self, preferences.statusIcon else { return }
            preferences.statusIcon = false
            persistSettings()
        }
    }

    @objc private func toggleDithering() { toggle(.dithering) }
    @objc private func toggleUniformity() { toggle(.uniformity) }

    @objc private func restoreDisplays() {
        guard let selectedDriverDisplay else { return }
        perform { await $0.restore(on: selectedDriverDisplay.identity) }
    }

    private func toggle(_ feature: DisplayFeature) {
        guard let selectedDriverDisplay else { return }
        let enabled = driverControlState(for: feature).value != .on
        perform { await $0.set(feature, enabled: enabled, on: selectedDriverDisplay.identity) }
    }

    private func perform(_ action: @escaping (DisplayController) async -> DisplaySnapshot) {
        guard let controller, !busy else { return }
        busy = true
        updateControls()
        Task {
            snapshot = await action(controller)
            busy = false
            updateControls()
        }
    }

    private func driverRow(_ feature: DisplayFeature, control: NSButton, detail: String? = nil) -> NSStackView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(true)
        icon.isHidden = true
        driverInfoIcons[feature] = icon
        return row(title(for: feature), horizontal([icon, control]), detail: detail)
    }

    private var selectedDriverDisplay: DisplayStatus? {
        guard let id = displayConfiguration.selectedID else { return nil }
        return snapshot?.displays.first { $0.displayID == id }
    }

    private func driverControlState(for feature: DisplayFeature) -> (value: NSControl.StateValue, available: Bool) {
        switch selectedDriverDisplay?.states[feature] {
        case let .observed(driverEnabled, managed): (!driverEnabled && managed ? .on : .off, true)
        case .failed: (.mixed, true)
        case .unsupported, nil: (.off, false)
        }
    }

    private func updateControls() {
        syncMenuBarIconControls()
        for feature in DisplayFeature.allCases {
            let state = driverControlState(for: feature)
            choices[feature]?.state = state.value
            menuChoices[feature]?.state = state.value
            choices[feature]?.isEnabled = state.available && !busy
            menuChoices[feature]?.isEnabled = state.available && !busy
            let explanation = driverExplanation(for: feature)
            let icon = driverInfoIcons[feature]
            icon?.toolTip = explanation
            icon?.setAccessibilityLabel(explanation)
            icon?.isHidden = explanation == nil
            menuChoices[feature]?.toolTip = explanation
            menuChoices[feature]?.image = explanation.flatMap { _ in
                NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
            }
        }
        restoreButton?.isEnabled = selectedDriverDisplay?.canRestore == true && !busy
        restoreButton?.toolTip = snapshot?.unavailableRecovery == true
            ? text("部分恢复记录对应的显示器当前不可用。", "Some recovery records refer to unavailable displays.")
            : nil
    }

    private func driverExplanation(for feature: DisplayFeature) -> String? {
        guard let snapshot else {
            return controller == nil ? text("当前无法读取显示设备。", "Display information is unavailable.") : nil
        }
        if snapshot.displays.isEmpty {
            return text("未找到可识别的在线显示器。", "No identifiable online displays.")
        }
        guard let selected = displayConfiguration.selected else { return nil }
        guard let display = snapshot.displays.first(where: { $0.displayID == selected.id }) else {
            return text("无法读取当前显示器的驱动设置。", "The current display’s driver settings are unavailable.")
        }
        let reason: String
        switch display.states[feature] {
        case .unsupported(.builtInOnly):
            reason = text("仅支持内建屏幕。", "Available only for built-in displays.")
        case .unsupported(.propertyUnavailable):
            reason = text("当前驱动未提供可读取的设置。", "The current driver does not expose a readable setting.")
        case .unsupported(.unverifiedConfiguration):
            reason = text("当前机型、系统版本和显示连接组合尚未验证。",
                          "This Mac, macOS version, and display connection combination has not been verified.")
        case .failed:
            reason = text("驱动操作失败。", "The driver operation failed.")
        case .observed, nil:
            return nil
        }
        return "\(displayName(for: selected)) · \(reason)"
    }

    private func title(for feature: DisplayFeature) -> String {
        switch feature {
        case .dithering: text("关闭时序抖动", "Disable Temporal Dithering")
        case .uniformity: text("关闭 uniformity2D（实验性）", "Disable uniformity2D (Experimental)")
        }
    }

    func text(_ zh: String, _ en: String) -> String { preferences.language.text(zh, en) }

    private var builtInDisplayName: String { text("内建屏幕", "Built-in Display") }

    func displayName(for device: DisplayConfigurationController.Device) -> String {
        device.isBuiltIn ? builtInDisplayName : device.name
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme == FinderSnapshotStore.urlScheme && url.host == "settings" {
                settingsPage = .finder
                reloadSettings()
                showSettings()
            } else {
                finder.receive(url, preferences: preferences)
            }
        }
    }

    func persistSettings(rebuild: Bool = false) {
        do { try preferences.save() } catch { NSSound.beep() }
        finder.publish(preferences)
        applyAppearance()
        refreshStatusMenu()
        if rebuild {
            installAppMenu()
            reloadSettings()
        }
    }

    func reloadSettings() {
        guard let window else { return }
        endShortcutRecording()
        choices.removeAll()
        driverInfoIcons.removeAll()
        restoreButton = nil
        loginItemSettings = nil
        window.title = settingsPage.title(preferences.language)
        settingsSidebar?.show(settingsPage, language: preferences.language)
        fillSettingsPane()
        if !statusPanel.isVisible && settingsPage != .displays {
            displayConfiguration.setDetailsVisible(false)
        }
        updateControls()
        updateManagedDisplayControls()
    }

    private func syncMenuBarIconControls() {
        let iconState: NSControl.StateValue = preferences.statusIcon ? .on : .off
        generalMenuBarIconSwitch?.state = iconState
    }

    func endShortcutRecording() {
        guard let recorder = activeShortcutRecorder else { return }
        activeShortcutRecorder = nil
        shortcuts.recording = false
        recorder.removeFromSuperview()
    }

    func presentSettingsSheet(title: String, content: NSStackView) {
        guard let window, window.attachedSheet == nil else { return }
        let close = SettingsButton(title: text("完成", "Done"), target: nil, action: nil)
            .connect { [weak window] button in
                if let sheet = button.window { window?.endSheet(sheet) }
            }
        close.keyEquivalent = "\r"
        let body = form()
        body.addArrangedSubview(heading(title))
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let document = SettingsScrollDocument()
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -4),
            content.topAnchor.constraint(equalTo: document.topAnchor),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        scroll.heightAnchor.constraint(equalToConstant: min(390, max(170, content.fittingSize.height))).isActive = true
        appendWide(scroll, to: body)
        appendWide(horizontal([NSView(), close]), to: body)
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: body.fittingSize.height + 36),
                             styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = title
        sheet.titleVisibility = .hidden
        let surface = SettingsSurface()
        sheet.contentView = surface
        body.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 22),
            body.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -22),
            body.topAnchor.constraint(equalTo: surface.topAnchor, constant: 20),
            body.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -16),
        ])
        window.beginSheet(sheet)
    }

    func displayStatus() -> String { finder.status(preferences) }

    func updateShortcut(_ mode: CaptureMode, chord: KeyChord?) throws {
        try shortcuts.replace(mode, with: chord)
        failedShortcuts.remove(mode)
        preferences.shortcuts[mode] = chord
        persistSettings(rebuild: true)
    }

    func shortcutLabel(_ mode: CaptureMode) -> String {
        if failedShortcuts.contains(mode) { return text("快捷键冲突", "Unavailable") }
        return preferences.shortcuts[mode]?.label ?? text("未设置", "Unassigned")
    }

    func showPreferencesError(_ message: String, error: Error) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    private func applyAppearance() {
        NSApp.appearance = switch preferences.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    private func refreshStatusMenu() {
        statusPanel.close()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        statusMenu = nil
        menuChoices.removeAll()
        installStatusMenu()
        updateControls()
    }

    private func startCapture(_ mode: CaptureMode) {
        capture.start(mode, preferences: preferences, visibleStatusMenu: statusPanel.visibleWindowID)
    }

    @objc private func menuCapture(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let mode = CaptureMode(rawValue: value) else { return }
        startCapture(mode)
    }
}

private extension DisplayPanelDelegate {
    struct LifecycleSample: Codable {
        let phase: String
        let settingsVisible: Bool
        let statusItemPresent: Bool
        let activationPolicy: String
        let physicalFootprint: UInt64?
    }

    func verifyHiDPIControlVisibility() -> Bool {
        let previousPage = settingsPage
        let previousDisplay = displayConfiguration.selectedID
        defer {
            if let previousDisplay { displayConfiguration.select(previousDisplay) }
            settingsPage = previousPage
            reloadSettings()
        }
        openDisplaySettings()
        let title = text("高分辨率（HiDPI）", "High Resolution (HiDPI)")
        let devices = displayConfiguration.devices
        return devices.allSatisfy { device in
            displayConfiguration.select(device.id)
            managedDisplayControls?.update()
            let wantsControl = CGDisplayIsBuiltin(device.id) == 0
            let settingsControl = window?.contentView?.descendants(of: SettingsSwitch.self).first {
                $0.accessibilityLabel() == title
            }
            let visibleInSettings = settingsControl?.isHiddenOrHasHiddenAncestor == false
            guard showStatusPanelSelecting(device) else { return false }
            let content = statusPanel.verificationWindow?.contentView
            content?.descendants(of: SettingsButton.self).first {
                $0.identifier == StatusMenuPanel.moreControl
            }?.performClick(nil)
            let menuVisible = statusPanel.isVisible
            let visibleInMenu = content?.descendants(of: SettingsButton.self).contains {
                $0.title.hasPrefix(title)
            } == true
            statusPanel.close()
            return menuVisible && visibleInSettings == wantsControl
                && visibleInMenu == (wantsControl && displayConfiguration.activeMode != nil)
        }
    }

    private func showStatusPanelSelecting(_ device: DisplayConfigurationController.Device) -> Bool {
        statusItem?.button?.performClick(nil)
        guard statusPanel.isVisible else { return false }
        if let selected = displayConfiguration.selected, selected.id != device.id {
            func button(titled title: String) -> SettingsButton? {
                statusPanel.verificationWindow?.contentView?.descendants(of: SettingsButton.self).first { $0.title == title }
            }
            button(titled: displayName(for: selected))?.performClick(nil)
            button(titled: displayName(for: device))?.performClick(nil)
        }
        return statusPanel.isVisible && displayConfiguration.selectedID == device.id
    }

    private func verifyDisplayEntryScreens() async -> Bool {
        guard let window, let button = statusItem?.button else { return false }
        let previousFrame = window.frame
        let previousPage = settingsPage
        defer {
            window.setFrame(previousFrame, display: false)
            settingsSidebar?.show(previousPage, language: preferences.language)
        }
        let model = displayConfiguration
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            let id = model.physicalScreen(for: number.uint32Value)
            guard let device = model.devices.first(where: { $0.id == id }) else { return false }
            let other = model.devices.first { $0.id != id }
            if let other { model.select(other.id) }
            let anchor = NSRect(x: screen.frame.midX, y: screen.frame.maxY - 30, width: 30, height: 26)
            showStatusPanel(from: button, at: anchor, on: screen)
            let menuFollowsScreen = statusPanel.isVisible && model.selectedID == id
                && statusPanel.verificationWindow?.screen == screen
                && (model.devices.count == 1 || quickDisplayMenu.items.first?.title == displayName(for: device))
            statusPanel.close()
            guard menuFollowsScreen else { return false }
            let area = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2))
            settingsSidebar?.show(.capture, language: preferences.language)
            try? await Task.sleep(for: .milliseconds(100))
            if let other { model.select(other.id) }
            settingsSidebar?.show(.displays, language: preferences.language)
            guard settingsPage == .displays, model.selectedID == id else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    func verifyStatusMenuResolutionPreview() -> Bool {
        guard window == nil, displayConfiguration.canWrite,
              let device = displayConfiguration.devices.first(where: { !$0.isBuiltIn && $0.identity != nil }) else { return false }
        displayConfiguration.select(device.id)
        guard showStatusPanelSelecting(device) else { return false }
        defer { statusPanel.close() }
        guard let original = displayConfiguration.activeMode,
              let target = displayConfiguration.resolutionChoices.last(where: {
                  !$0.matchesDesktop(of: original) && $0.refreshRate == original.refreshRate && $0.hiDPI == original.hiDPI
              }),
              let index = displayConfiguration.resolutionChoices.firstIndex(of: target) else { return false }
        let onChange = displayConfiguration.onChange
        displayConfiguration.onChange = { [weak self] in self?.updateModeConfirmation() }
        defer { displayConfiguration.onChange = onChange }
        func menuButton(_ title: String) -> SettingsButton? {
            statusPanel.verificationWindow?.contentView?.descendants(of: SettingsButton.self).first { $0.title == title }
        }
        func previewIsInMenu() -> Bool {
            window == nil && statusPanel.isVisible && displayConfiguration.awaitingConfirmation
                && displayConfiguration.activeMode == target && menuButton(text("还原", "Revert")) != nil
        }
        guard let slider = quickResolution?.slider, slider.isEnabled else { return false }
        slider.doubleValue = Double(index)
        slider.sendAction(slider.action, to: slider.target)
        guard previewIsInMenu() else { return false }
        menuButton(text("还原", "Revert"))?.performClick(nil)
        guard !statusPanel.isVisible, displayConfiguration.activeMode == original else { return false }

        guard showStatusPanelSelecting(device) else { return false }
        statusPanel.verificationWindow?.contentView?.descendants(of: SettingsButton.self).first {
            $0.identifier == StatusMenuPanel.moreControl
        }?.performClick(nil)
        menuButton(text("分辨率列表", "Resolution List"))?.performClick(nil)
        menuButton(target.size)?.performClick(nil)
        guard previewIsInMenu() else { return false }
        statusPanel.close()
        return window == nil && !displayConfiguration.awaitingConfirmation && displayConfiguration.activeMode == original
    }

    func verifyLifecycle(report: URL) async {
        let previousApp = NSWorkspace.shared.frontmostApplication
        let visual = CommandLine.arguments.contains("--visual")
        let initial = sampleLifecycle("beforeOpening")
        let detailsDeferredAtLaunch = !displayConfiguration.detailsVisible
        let panelDeferredAtLaunch = statusPanel.verificationWindow == nil
        let backgroundMenuFollowsPreference = initial.statusItemPresent == preferences.statusIcon
        preferences = AppPreferences()
        refreshStatusMenu()
        showSettings()
        if visual { NSApp.activate() }
        try? await Task.sleep(for: .milliseconds(350))
        let opened = sampleLifecycle("settingsOpen")

        let previews = report.deletingLastPathComponent().appending(path: "previews", directoryHint: .isDirectory)
        if visual { try? FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true) }
        statusItem?.button?.performClick(nil)
        let detailsLoadedForMenu = displayConfiguration.detailsVisible
        let sliders = statusPanel.verificationWindow?.contentView?.descendants(of: DisplayAdjustmentSlider.self)
            .compactMap { $0.accessibilityLabel() }
        let displayMenuVisible = statusPanel.isVisible
            && statusPanel.verificationWindow?.collectionBehavior.contains(.fullScreenAuxiliary) == true
        let displaySlidersFirst = displayConfiguration.selected == nil || sliders == [
            text("亮度", "Brightness"), text("音量", "Volume"), text("分辨率", "Resolution"),
        ]
        func footerButton(_ id: NSUserInterfaceItemIdentifier) -> SettingsButton? {
            statusPanel.verificationWindow?.contentView?.descendants(of: SettingsButton.self).first { $0.identifier == id }
        }
        func menuContains(_ title: String) -> Bool {
            statusPanel.verificationWindow?.contentView?.descendants(of: SettingsButton.self).contains { $0.title == title } == true
        }
        let settingsInFooter = footerButton(StatusMenuPanel.settingsControl) != nil
            && statusMenu?.items.contains { $0.action == #selector(showSettings) } == false
        let toolsTitle = text("工具", "Tools")
        let modesTitle = text("分辨率列表", "Resolution List")
        let hideTitle = text("隐藏菜单栏图标", "Hide Menu Bar Icon")
        let quitTitle = text("退出", "Quit")
        let moreWasCollapsed = !menuContains(toolsTitle) && !menuContains(modesTitle)
            && !menuContains(hideTitle) && !menuContains(quitTitle)
            && footerButton(StatusMenuPanel.moreControl)?.state == .off
        if visual {
            try? await Task.sleep(for: .milliseconds(175))
            await saveWindowPreview(statusPanel.verificationWindow, named: "display-menu", to: previews)
        }
        footerButton(StatusMenuPanel.moreControl)?.performClick(nil)
        let moreRevealsControls = menuContains(toolsTitle) && menuContains(hideTitle) && menuContains(quitTitle)
            && (displayConfiguration.activeMode == nil || menuContains(modesTitle))
            && footerButton(StatusMenuPanel.moreControl)?.state == .on
        if visual {
            try? await Task.sleep(for: .milliseconds(175))
            await saveWindowPreview(statusPanel.verificationWindow, named: "display-menu-expanded", to: previews)
        }
        footerButton(StatusMenuPanel.moreControl)?.performClick(nil)
        let moreHidesControls = !menuContains(toolsTitle) && !menuContains(modesTitle)
            && footerButton(StatusMenuPanel.moreControl)?.state == .off
        footerButton(StatusMenuPanel.moreControl)?.performClick(nil)
        statusPanel.close()
        let panelReleasedOnClose = statusPanel.verificationWindow == nil && quickDisplayMenu.items.isEmpty
        let detailsReleasedOnClose = !displayConfiguration.detailsVisible && displayConfiguration.availableModes.isEmpty
        let inlineShortcutRecording = verifyInlineShortcutRecording()
        let experimentalMenuItem = statusMenu?.items.contains {
            $0.title == title(for: .uniformity)
        } == true
        let sidebarStructure = window?.contentViewController is NSSplitViewController
            && settingsSidebar?.pageCount == 4 && settingsSidebar?.selectedPage == .capture
        let glassChrome = settingsSidebar?.navigationGlass?.superview != nil
            && window?.titlebarAppearsTransparent == true
        settingsSidebar?.show(.finder, language: preferences.language)
        let sidebarUpdatesTitle = settingsPage == .finder && window?.title == SettingsPage.finder.title(preferences.language)
        settingsSidebar?.show(.capture, language: preferences.language)
        let settingsWindowHasNoMenuButton = window != nil && window?.toolbar == nil
        preferences.appearance = .light
        applyAppearance()
        var pages: [LifecycleSample] = []
        for page in SettingsPage.allCases {
            settingsPage = page
            reloadSettings()
            window?.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(90))
            pages.append(sampleLifecycle("page:\(page)"))
            if visual { await saveWindowPreview(window, named: "\(page)-light", to: previews) }
        }
        let general = window?.contentView?.descendants(of: SettingsSwitch.self) ?? []
        let launchAndColorSettings = general.contains { $0.accessibilityLabel() == text("登录时启动", "Launch at Login") }
            && window?.contentView?.descendants(of: SettingsColorWell.self).count == 1
        let externalOnlyHiDPI = verifyHiDPIControlVisibility()
        let displayEntryScreens = await verifyDisplayEntryScreens()
        if visual {
            settingsPage = .finder
            reloadSettings()
            let finderButtons = window?.contentView?.descendants(of: SettingsButton.self) ?? []
            for (zh, en, name) in [
                ("终端设置…", "Terminal Settings…", "terminal-settings"),
                ("访达偏好设置…", "Finder Preferences…", "finder-preferences"),
            ] {
                finderButtons.first { $0.title == text(zh, en) }?.performClick(nil)
                try? await Task.sleep(for: .milliseconds(280))
                if let sheet = window?.attachedSheet {
                    savePreview(sheet.contentView, named: name, to: previews)
                    window?.endSheet(sheet)
                    try? await Task.sleep(for: .milliseconds(280))
                }
            }
            saveCapturePreview(to: previews)
            preferences.language = .english
            reloadSettings()
            window?.setContentSize(NSSize(width: 760, height: 480))
            try? await Task.sleep(for: .milliseconds(205))
            await saveWindowPreview(window, named: "finder-english", to: previews)
            preferences.language = .system
            reloadSettings()
            window?.setContentSize(NSSize(width: 860, height: 630))
            preferences.appearance = .dark
            applyAppearance()
            try? await Task.sleep(for: .milliseconds(205))
            await saveWindowPreview(window, named: "finder-dark", to: previews)
        }

        preferences.menuCaptures = []
        preferences.menuDithering = false
        preferences.menuUniformity = false
        refreshStatusMenu()
        let fallbackItems = statusMenu?.items.isEmpty == true
        settingsPage = .general
        reloadSettings()
        statusItem?.button?.performClick(nil)
        statusPanel.verificationWindow?.contentView?.descendants(of: SettingsButton.self).first {
            $0.identifier == StatusMenuPanel.moreControl
        }?.performClick(nil)
        let hide = statusPanel.verificationWindow?.contentView?.descendants(of: SettingsButton.self).first {
            $0.title == hideTitle
        }
        hide?.performClick(nil)
        try? await Task.sleep(for: .milliseconds(60))
        let hiddenByPreference = statusItem == nil && window?.isVisible == true
        let hideFromMenu = hide != nil && hiddenByPreference
            && !AppPreferences.load().statusIcon && generalMenuBarIconSwitch?.state == .off

        generalMenuBarIconSwitch?.performClick(nil)
        let restoreMenuIcon = statusItem != nil && AppPreferences.load().statusIcon

        preferences.appearance = .dark
        applyAppearance()
        let darkAppearance = NSApp.appearance?.name == .darkAqua
        preferences.appearance = .light
        applyAppearance()
        let lightAppearance = NSApp.appearance?.name == .aqua
        preferences.appearance = .system
        applyAppearance()
        let systemAppearance = NSApp.appearance == nil

        let retainedStatusItem = statusItem
        window?.performClose(nil)
        try? await Task.sleep(for: .seconds(3))
        let closed = sampleLifecycle("closed")
        let sameStatusItem = retainedStatusItem != nil && retainedStatusItem === statusItem
        let menuResolutionPreview = CommandLine.arguments.contains("--menu-preview") ? verifyStatusMenuResolutionPreview() : nil
        statusItem?.button?.performClick(nil)
        let moreResetsOnOpen = statusPanel.isVisible && !menuContains(toolsTitle)
            && footerButton(StatusMenuPanel.moreControl)?.state == .off
        let gear = footerButton(StatusMenuPanel.settingsControl)
        gear?.performClick(nil)
        let reopensFromStatusMenu = gear != nil && !statusPanel.isVisible && window?.isVisible == true
            && retainedStatusItem === statusItem
        window?.performClose(nil)
        _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        try? await Task.sleep(for: .milliseconds(250))
        let reopened = sampleLifecycle("reopened")
        var checks = [
            "startsHidden": !initial.settingsVisible && initial.activationPolicy == "accessory",
            "backgroundMenuFollowsPreference": backgroundMenuFollowsPreference,
            "menuPanelOnDemand": panelDeferredAtLaunch && panelReleasedOnClose,
            "displayDetailsOnDemand": detailsDeferredAtLaunch && detailsLoadedForMenu && detailsReleasedOnClose,
            "opensSettings": opened.settingsVisible && opened.statusItemPresent && opened.activationPolicy == "regular",
            "fallbackItems": fallbackItems, "hiddenByPreference": hiddenByPreference,
            "hideFromMenu": hideFromMenu, "restoreMenuIcon": restoreMenuIcon,
            "appearanceModes": darkAppearance && lightAppearance && systemAppearance,
            "nativeSidebar": sidebarStructure && sidebarUpdatesTitle,
            "settingsWindowHasNoMenuButton": settingsWindowHasNoMenuButton,
            "glassChrome": glassChrome,
            "settingsInFooter": settingsInFooter,
            "displayMenuVisible": displayMenuVisible,
            "displaySlidersFirst": displaySlidersFirst,
            "displayMenuExpands": moreWasCollapsed && moreRevealsControls && moreHidesControls && moreResetsOnOpen,
            "externalOnlyHiDPI": externalOnlyHiDPI,
            "displayEntryScreens": displayEntryScreens,
            "launchAndColorSettings": launchAndColorSettings,
            "experimentalMenuItem": experimentalMenuItem,
            "inlineShortcutRecording": inlineShortcutRecording,
            "closesToBackground": !closed.settingsVisible && closed.statusItemPresent && closed.activationPolicy == "accessory" && sameStatusItem,
            "reopensFromStatusMenu": reopensFromStatusMenu,
            "reopenDelegate": reopened.settingsVisible && reopened.statusItemPresent && reopened.activationPolicy == "regular",
        ]
        if let menuResolutionPreview { checks["menuResolutionPreview"] = menuResolutionPreview }
        if CommandLine.arguments.contains("--login-item") {
            checks["loginItemRoundTrip"] = LoginItemSettings.verifyRegistrationRoundTrip()
        }
        let outcome = LifecycleOutcome(stages: [initial, opened] + pages + [closed, reopened], checks: checks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(outcome).write(to: report, options: .atomic)
        } catch {
            NSLog("Lifecycle report could not be written: %@", error.localizedDescription)
        }
        window?.close()
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
           previousApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp?.activate()
        }
        NSApp.terminate(nil)
    }

    struct LifecycleOutcome: Codable {
        let stages: [LifecycleSample]
        let checks: [String: Bool]
    }

    private func verifyInlineShortcutRecording() -> Bool {
        let buttons = window?.contentView?.descendants(of: SettingsButton.self) ?? []
        guard let key = buttons.first(where: { $0.title == shortcutLabel(.region) }) else { return false }
        let previous = key.title
        key.performClick(nil)
        let started = shortcuts.recording && activeShortcutRecorder != nil
        activeShortcutRecorder?.didEnd?()
        return started && !shortcuts.recording && key.title == previous
    }

    func sampleLifecycle(_ phase: String) -> LifecycleSample {
        let activation = NSApp.activationPolicy()
        let policy = activation == .regular ? "regular" : (activation == .accessory ? "accessory" : "prohibited")
        return LifecycleSample(phase: phase, settingsVisible: window?.isVisible == true, statusItemPresent: statusItem != nil,
                               activationPolicy: policy, physicalFootprint: PhysicalMemory.currentFootprint())
    }
}

extension DisplayPanelDelegate: NSWindowDelegate {
    func windowDidBecomeKey(_ notification: Notification) { externalBrightness.refreshKeyTarget() }

    func windowDidResignKey(_ notification: Notification) { externalBrightness.refreshKeyTarget() }

    func windowWillClose(_ notification: Notification) {
        if displayConfiguration.awaitingConfirmation && !statusMenuPreview {
            displayConfiguration.finishPreview(keep: false)
        }
        endShortcutRecording()
        (notification.object as? NSWindow)?.contentViewController = nil
        choices.removeAll()
        driverInfoIcons.removeAll()
        restoreButton = nil
        loginItemSettings = nil
        managedDisplayControls = nil
        window = nil
        if !statusPanel.isVisible {
            displayConfiguration.setSampling(false)
            displayConfiguration.setDetailsVisible(false)
        }
        externalBrightness.refreshKeyTarget()
        NSApp.setActivationPolicy(.accessory)
    }
}

extension NSBox {
    static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }
}

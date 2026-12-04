import AppKit

/// A non-activating status panel keeps keyboard events flowing through the
/// regular application event loop while the display controls are visible.
@MainActor
final class StatusMenuPanel {
    struct Footer {
        var more: NSMenu
        let expandTitle: String
        let collapseTitle: String
        let settingsTitle: String
        let openSettings: () -> Void
    }

    static let moreControl = NSUserInterfaceItemIdentifier("QuietFacet.StatusMenu.More")
    static let settingsControl = NSUserInterfaceItemIdentifier("QuietFacet.StatusMenu.Settings")
    var onClose: (() -> Void)?

    private var panel: NSPanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var scrollView: NSScrollView?
    private var footerView: NSView?
    private var footer: Footer?
    private var confirmationMenu: NSMenu?
    private weak var button: NSStatusBarButton?
    private var anchor = NSRect.zero
    private var openMenus: [NSMenu] = []
    private var expanded: Set<ObjectIdentifier> = []
    var isVisible: Bool { panel?.isVisible == true }
    var visibleWindowID: CGWindowID? {
        guard let panel, panel.isVisible, panel.windowNumber > 0 else { return nil }
        return CGWindowID(exactly: panel.windowNumber)
    }
    var isConfirming: Bool { confirmationMenu != nil }
    var verificationWindow: NSWindow? { panel }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        let surface = NSVisualEffectView()
        surface.material = .popover
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 16
        panel.contentView = surface
        return panel
    }

    func show(from button: NSStatusBarButton, at anchor: NSRect, root: NSMenu, footer: Footer) {
        guard panel == nil else { return }
        let panel = makePanel()
        self.panel = panel
        self.button = button
        self.anchor = anchor
        self.footer = footer
        openMenus = [root]
        expanded.removeAll()
        button.highlight(true)
        render(resetScroll: true)
        panel.orderFrontRegardless()
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: events.union(.keyDown)) { [weak self, weak panel] event in
            guard let self, let panel, self.panel === panel else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { close(); return nil }
                return event
            }
            if event.window !== panel && event.window !== self.button?.window { close() }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel, self.panel === panel else { return }
                self.close()
            }
        }
    }

    func updateMoreMenu(_ prepare: () -> NSMenu) {
        guard var footer, let root = openMenus.first else { return }
        let showMore = expanded.contains(ObjectIdentifier(footer.more))
        footer.more.removeAllItems()
        let more = prepare()
        footer.more = more
        self.footer = footer
        expanded = showMore ? [ObjectIdentifier(more)] : []
        openMenus = showMore ? [root, more] : [root]
        render()
    }

    func refreshExpandedMenu(_ menu: NSMenu) {
        guard isVisible, expanded.contains(ObjectIdentifier(menu)) else { return }
        render()
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        panel.orderOut(nil)
        button?.highlight(false)
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        for menu in openMenus.reversed() { menu.delegate?.menuDidClose?(menu) }
        openMenus.removeAll()
        expanded.removeAll()
        confirmationMenu = nil
        footer?.more.removeAllItems()
        footer = nil
        footerView = nil
        scrollView = nil
        panel.contentView = nil
        panel.close()
        onClose?()
    }

    private func perform(_ item: NSMenuItem) {
        guard item.isEnabled, let action = item.action else { return }
        if (item as? DisplayMenuAction)?.keepsPanelOpen != true { close() }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    func confirmDisplayChange(title: String, message: String, keep: String, revert: String,
                              finish: @escaping (Bool) -> Void) {
        guard isVisible else { return }
        if confirmationMenu == nil {
            let menu = NSMenu()
            let heading = NSTextField(labelWithString: title)
            heading.font = .systemFont(ofSize: 15, weight: .semibold)
            let detail = NSTextField(wrappingLabelWithString: message)
            detail.preferredMaxLayoutWidth = 280
            detail.textColor = .secondaryLabelColor
            let stack = NSStackView(views: [heading, detail])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 5
            stack.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 4, right: 6)
            let item = NSMenuItem()
            item.view = stack
            menu.addItem(item)
            menu.addItem(DisplayMenuAction(keep, icon: "checkmark", keepsPanelOpen: true) { finish(true) })
            menu.addItem(DisplayMenuAction(revert, icon: "arrow.uturn.backward", keepsPanelOpen: true) { finish(false) })
            confirmationMenu = menu
        }
        render()
    }

    private func render(resetScroll: Bool = false) {
        guard let panel, let surface = panel.contentView,
              let root = openMenus.first, let footer else { return }
        let offset = !resetScroll && !isConfirming ? scrollView?.contentView.bounds.minY ?? 0 : 0
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) }
            ?? button?.window?.screen ?? NSScreen.main
        guard let screen else { return }

        let width: CGFloat = min(326, screen.frame.width - 16)
        let footerHeight: CGFloat = isConfirming ? 0 : 45
        let document = FlippedStatusMenuView()
        let quickControlsEnd = append(confirmationMenu ?? root, to: document, width: width, startingAt: 12)
        let isExpanded = !isConfirming && expanded.contains(ObjectIdentifier(footer.more))
        let lastRow = isExpanded
            ? append(footer.more, to: document, width: width, startingAt: quickControlsEnd + 8) : quickControlsEnd
        let contentHeight = lastRow + 5
        document.frame = NSRect(x: 0, y: 0, width: width, height: contentHeight)
        let top = min(anchor.minY - 5, screen.frame.maxY - 5)
        let visibleHeight = min(contentHeight, max(55, top - screen.frame.minY - footerHeight - 12))
        let height = visibleHeight + footerHeight
        let origin = NSPoint(x: min(max(anchor.midX - width / 2, screen.frame.minX + 8), screen.frame.maxX - width - 8),
                             y: top - height)

        scrollView?.removeFromSuperview()
        footerView?.removeFromSuperview()
        footerView = nil
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: false)
        let view = NSScrollView(frame: NSRect(x: 0, y: footerHeight, width: width, height: visibleHeight))
        view.drawsBackground = false
        view.hasVerticalScroller = contentHeight > visibleHeight
        view.autohidesScrollers = true
        view.documentView = document
        surface.addSubview(view)
        scrollView = view

        if !isConfirming {
            let bar = makeFooter(footer, isExpanded: isExpanded, width: width, height: footerHeight)
            surface.addSubview(bar)
            footerView = bar
        }
        surface.layoutSubtreeIfNeeded()
        view.contentView.scroll(to: NSPoint(x: 0, y: min(offset, max(0, contentHeight - visibleHeight))))
        view.reflectScrolledClipView(view.contentView)
        panel.displayIfNeeded()
    }

    private func makeFooter(_ footer: Footer, isExpanded: Bool, width: CGFloat, height: CGFloat) -> NSView {
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let line = NSBox(frame: NSRect(x: 14, y: height - 1, width: width - 28, height: 1))
        line.boxType = .separator
        bar.addSubview(line)

        let settings = footerButton("gearshape", title: footer.settingsTitle, id: Self.settingsControl) { [weak self] in
            self?.close()
            footer.openSettings()
        }
        settings.frame = NSRect(x: width - 85, y: 7, width: 34, height: 30)
        bar.addSubview(settings)

        let more = footerButton("ellipsis", title: isExpanded ? footer.collapseTitle : footer.expandTitle,
                                id: Self.moreControl) { [weak self] in
            self?.toggle(footer.more)
        }
        more.setButtonType(.toggle)
        more.state = isExpanded ? .on : .off
        more.frame = NSRect(x: width - 46, y: 7, width: 34, height: 30)
        bar.addSubview(more)
        return bar
    }

    private func footerButton(_ symbol: String, title: String, id: NSUserInterfaceItemIdentifier,
                              perform: @escaping () -> Void) -> NSButton {
        let button = SettingsButton()
        button.identifier = id
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.setAccessibilityLabel(title)
        button.toolTip = title
        return button.connect { _ in perform() }
    }

    private func append(_ menu: NSMenu, to document: NSView, width: CGFloat,
                        startingAt top: CGFloat, depth: Int = 0) -> CGFloat {
        var y = top
        let left = 10 + CGFloat(depth * 12)
        for item in menu.items where !item.isHidden {
            let row: NSView
            let height: CGFloat
            if let custom = item.view {
                custom.removeFromSuperview()
                height = custom is DisplayMenuSliderRow ? 44 : max(20, custom.fittingSize.height)
                let container = NSView()
                custom.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(custom)
                NSLayoutConstraint.activate([
                    custom.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                    custom.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                    custom.topAnchor.constraint(equalTo: container.topAnchor),
                    custom.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                ])
                row = container
            } else if item.isSeparatorItem {
                let line = NSBox()
                line.boxType = .separator
                row = line
                height = 1
            } else if let submenu = item.submenu {
                let isExpanded = expanded.contains(ObjectIdentifier(submenu))
                row = action(item.title, image: item.image, accessory: isExpanded ? "chevron.down" : "chevron.right",
                             enabled: item.isEnabled) { [weak self] in self?.toggle(submenu) }
                height = 29
            } else {
                row = action(item.title, image: item.image, accessory: item.state == .on ? "checkmark" : nil,
                             enabled: item.isEnabled) { [weak self, weak item] in
                    if let item { self?.perform(item) }
                }
                height = 29
            }
            row.toolTip = item.toolTip
            document.addSubview(row)
            row.frame = NSRect(x: left, y: y, width: width - left - 10, height: height)
            y += height + 4
            if let submenu = item.submenu, expanded.contains(ObjectIdentifier(submenu)) {
                y = append(submenu, to: document, width: width, startingAt: y, depth: depth + 1)
            }
        }
        return y
    }

    private func action(_ title: String, image: NSImage?, accessory: String?, enabled: Bool,
                        perform: @escaping () -> Void) -> NSButton {
        let button = SettingsButton()
        button.title = title
        button.image = image
        button.imagePosition = image == nil ? .noImage : .imageLeading
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.alignment = .left
        button.lineBreakMode = .byTruncatingTail
        button.isEnabled = enabled
        if let accessory, let image = NSImage(systemSymbolName: accessory, accessibilityDescription: nil) {
            let indicator = StatusMenuAccessory(image: image)
            indicator.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            indicator.contentTintColor = enabled ? .secondaryLabelColor : .tertiaryLabelColor
            indicator.translatesAutoresizingMaskIntoConstraints = false
            indicator.setAccessibilityElement(false)
            button.addSubview(indicator)
            NSLayoutConstraint.activate([
                indicator.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -10),
                indicator.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            ])
        }
        return button.connect { _ in perform() }
    }

    private func toggle(_ menu: NSMenu) {
        let identity = ObjectIdentifier(menu)
        if expanded.contains(identity) {
            collapse(menu)
        } else {
            menu.delegate?.menuWillOpen?(menu)
            expanded.insert(identity)
            openMenus.append(menu)
        }
        render()
    }

    private func collapse(_ menu: NSMenu) {
        guard expanded.remove(ObjectIdentifier(menu)) != nil else { return }
        for child in menu.items.compactMap(\.submenu) { collapse(child) }
        openMenus.removeAll { $0 === menu }
        menu.delegate?.menuDidClose?(menu)
    }

}

private final class FlippedStatusMenuView: NSView {
    override var isFlipped: Bool { true }
}

private final class StatusMenuAccessory: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

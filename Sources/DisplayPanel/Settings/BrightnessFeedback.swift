import AppKit

@MainActor
final class BrightnessFeedback {
    private struct HUD {
        let panel: NSPanel
        let title: NSTextField
        let percent: NSTextField
        let meter: NSView
        let meterWidth: NSLayoutConstraint
        let symbol: NSImageView
    }

    private var blackout: [CGDirectDisplayID: NSPanel] = [:]
    private var hideTask: Task<Void, Never>?
    private var hud: HUD?

    func update(displayID: CGDirectDisplayID, on screenID: CGDirectDisplayID, fraction: Double, dimming: Double,
                blacksOutAtZero: Bool,
                showHUD: Bool, title: String) {
        guard let screen = screen(for: screenID) ?? screen(for: displayID) else {
            blackout.removeValue(forKey: displayID)?.orderOut(nil)
            return
        }
        let opacity = fraction == 0 && blacksOutAtZero ? 1 : min(dimming, 0.94)
        if opacity > 0 {
            let cover = blackout[displayID] ?? makeCover()
            blackout[displayID] = cover
            cover.alphaValue = opacity
            cover.setFrame(screen.frame, display: true)
            cover.orderFrontRegardless()
        } else {
            blackout.removeValue(forKey: displayID)?.orderOut(nil)
        }
        if showHUD { show(fraction, title: title, on: screen) }
    }

    func preview(displayID: CGDirectDisplayID, fraction: Double, title: String, icon: String = "sun.max") {
        guard let screen = screen(for: displayID) else { return }
        show(fraction, title: title, on: screen, icon: icon)
    }

    private func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    func clear() {
        for cover in blackout.values { cover.orderOut(nil) }
        blackout.removeAll()
        dismissHUD()
    }

    private func show(_ fraction: Double, title: String, on screen: NSScreen, icon: String = "sun.max") {
        let hud = hud ?? makeHUD()
        self.hud = hud
        let visible = screen.visibleFrame
        let size = hud.panel.frame.size
        hud.panel.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: visible.maxY - size.height - 10))
        hud.panel.title = title
        hud.symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        hud.title.stringValue = title
        let percent = Int((fraction * 100).rounded())
        hud.percent.stringValue = "\(percent)%"
        hud.meterWidth.constant = 94 * min(1, max(0, fraction))
        hud.meter.setAccessibilityLabel(title)
        hud.meter.setAccessibilityValue(percent)
        hud.panel.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1350))
            guard !Task.isCancelled else { return }
            self?.dismissHUD()
        }
    }

    private func dismissHUD() {
        hideTask?.cancel()
        hideTask = nil
        guard let panel = hud?.panel else { return }
        hud = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    private func makeCover() -> NSPanel {
        let cover = panel(size: .zero, level: .screenSaver)
        cover.backgroundColor = .black
        return cover
    }

    private func makeHUD() -> HUD {
        let level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        let panel = panel(size: NSSize(width: 284, height: 36), level: level)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        let glass = NSGlassEffectView()
        glass.style = .clear
        glass.cornerRadius = 18
        panel.contentView = glass

        let titleLabel = NSTextField(labelWithString: "")
        let percentLabel = NSTextField(labelWithString: "")
        let meter = NSView()
        let fill = NSView()
        let symbol = NSImageView()
        symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        symbol.contentTintColor = .labelColor
        meter.setAccessibilityElement(true)
        meter.setAccessibilityRole(.progressIndicator)
        meter.wantsLayer = true
        meter.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
        meter.layer?.cornerRadius = 3
        meter.layer?.masksToBounds = true
        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor.labelColor.cgColor
        fill.layer?.cornerRadius = 3
        fill.translatesAutoresizingMaskIntoConstraints = false
        meter.addSubview(fill)
        let fillWidth = fill.widthAnchor.constraint(equalToConstant: 0)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        percentLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        percentLabel.alignment = .right
        let content = NSStackView(views: [symbol, titleLabel, meter, percentLabel])
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 10
        let inset = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        inset.addSubview(content)
        glass.contentView = inset
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: 13),
            content.trailingAnchor.constraint(equalTo: inset.trailingAnchor, constant: -13),
            content.centerYAnchor.constraint(equalTo: inset.centerYAnchor),
            symbol.widthAnchor.constraint(equalToConstant: 18),
            meter.widthAnchor.constraint(equalToConstant: 94),
            meter.heightAnchor.constraint(equalToConstant: 6),
            percentLabel.widthAnchor.constraint(equalToConstant: 34),
            fill.leadingAnchor.constraint(equalTo: meter.leadingAnchor),
            fill.topAnchor.constraint(equalTo: meter.topAnchor),
            fill.bottomAnchor.constraint(equalTo: meter.bottomAnchor),
            fillWidth,
        ])
        return HUD(panel: panel, title: titleLabel, percent: percentLabel, meter: meter, meterWidth: fillWidth, symbol: symbol)
    }

    private func panel(size: NSSize, level: NSWindow.Level) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.level = level
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.sharingType = .none
        return panel
    }
}

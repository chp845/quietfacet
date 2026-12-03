import AppKit
import FinderGroupChannel

@MainActor
final class SettingsSidebar: NSViewController, NSTableViewDelegate, NSTableViewDataSource {
    private static let column = NSUserInterfaceItemIdentifier("settings-page")
    private let list = NSTableView()
    private(set) var navigationGlass: NSGlassEffectView?
    private var language: InterfaceLanguage
    private let select: (SettingsPage) -> Void

    init(language: InterfaceLanguage, select: @escaping (SettingsPage) -> Void) {
        self.language = language
        self.select = select
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false

        list.style = .sourceList
        list.backgroundColor = .clear
        list.headerView = nil
        list.allowsEmptySelection = false
        list.usesAutomaticRowHeights = false
        list.rowHeight = 33
        list.frame.size = NSSize(width: 180, height: 140)
        list.autoresizingMask = [.width]
        list.intercellSpacing = NSSize(width: 0, height: 2)
        list.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        list.setAccessibilityLabel(language.text("设置分类", "Settings Categories"))
        let column = NSTableColumn(identifier: Self.column)
        column.resizingMask = .autoresizingMask
        list.addTableColumn(column)
        list.dataSource = self
        list.delegate = self
        scroll.documentView = list

        let surface = SidebarBackdrop()
        let glass = NSGlassEffectView()
        glass.cornerRadius = 16
        glass.tintColor = NSColor.controlAccentColor.withAlphaComponent(0.07)
        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(glass)
        surface.addSubview(scroll, positioned: .above, relativeTo: glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 9),
            glass.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -9),
            glass.topAnchor.constraint(equalTo: surface.safeAreaLayoutGuide.topAnchor, constant: 11),
            glass.heightAnchor.constraint(equalToConstant: 152),
            scroll.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 3),
            scroll.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -3),
            scroll.topAnchor.constraint(equalTo: glass.topAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: glass.bottomAnchor, constant: -6),
        ])
        navigationGlass = glass
        view = surface
    }

    var selectedPage: SettingsPage? { SettingsPage(rawValue: list.selectedRow) }
    var pageCount: Int { list.numberOfRows }

    func show(_ page: SettingsPage, language: InterfaceLanguage) {
        loadViewIfNeeded()
        if language != self.language {
            self.language = language
            list.setAccessibilityLabel(language.text("设置分类", "Settings Categories"))
            for page in SettingsPage.allCases {
                let cell = list.view(atColumn: 0, row: page.rawValue, makeIfNecessary: false) as? NSTableCellView
                cell?.textField?.stringValue = page.title(language)
            }
        }
        if selectedPage != page {
            list.selectRowIndexes(IndexSet(integer: page.rawValue), byExtendingSelection: false)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { SettingsPage.allCases.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let page = SettingsPage(rawValue: row) else { return nil }
        let label = NSTextField(labelWithString: page.title(language))
        let icon = NSImageView(image: NSImage(systemSymbolName: page.icon, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        icon.contentTintColor = .controlAccentColor

        let cell = NSTableCellView()
        cell.textField = label
        cell.imageView = icon
        for child in [icon, label] {
            child.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(child)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 7),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 19),
            icon.heightAnchor.constraint(equalToConstant: 19),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -6),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if let selectedPage { select(selectedPage) }
    }
}

private final class SidebarBackdrop: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGradient(starting: NSColor.controlAccentColor.withAlphaComponent(0.20), ending: .clear)?
            .draw(in: bounds, angle: -72)
    }
}

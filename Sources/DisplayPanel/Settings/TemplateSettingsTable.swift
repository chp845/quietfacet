import AppKit
import FinderGroupChannel

@MainActor
final class TemplateSettingsTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Column: String, CaseIterable { case icon, name, suffix, root, enabled, order }
    private static let pasteboardType = NSPasteboard.PasteboardType("local.quietfacet.template-order")
    private let table = NSTableView()
    private var entries: [FinderTemplatePreference]
    private let language: InterfaceLanguage
    private let available: Set<FileTemplate>
    private let didChange: ([FinderTemplatePreference]) -> Void

    init(entries: [FinderTemplatePreference], language: InterfaceLanguage, available: Set<FileTemplate>,
         didChange: @escaping ([FinderTemplatePreference]) -> Void) {
        self.entries = entries
        self.language = language
        self.available = available
        self.didChange = didChange
        super.init(frame: .zero)

        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.intercellSpacing = NSSize(width: 3, height: 1)
        table.rowHeight = 27
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([Self.pasteboardType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)

        let headers: [(String, String, CGFloat)] = [
            ("", "", 22), ("菜单名称", "Name", 113), ("扩展名", "Extension", 60),
            ("一级", "Main Menu", 68), ("启用", "Enabled", 52), ("排序", "Order", 56),
        ]
        for (column, header) in zip(Column.allCases, headers) {
            let item = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            item.title = language.text(header.0, header.1)
            item.width = header.2
            item.minWidth = header.2
            table.addTableColumn(item)
        }
        documentView = table
        heightAnchor.constraint(equalToConstant: 330).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: 426).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row), let id = tableColumn?.identifier,
              let column = Column(rawValue: id.rawValue) else { return nil }
        let entry = entries[row]
        switch column {
        case .icon:
            let icon = tableView.makeView(withIdentifier: id, owner: self) as? NSImageView ?? NSImageView()
            icon.identifier = id
            icon.image = templateIcon(entry.type, language: language)
            icon.imageScaling = .scaleProportionallyDown
            return icon
        case .name:
            let field = tableView.makeView(withIdentifier: id, owner: self) as? SettingsField ?? SettingsField(string: "")
            field.identifier = id
            field.isBordered = false
            field.stringValue = entry.title(language)
            return field.connect { [weak self] value in
                self?.edit(entry.type) { $0.name = value.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        case .suffix:
            let field = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
            field.identifier = id
            field.stringValue = "." + entry.type.rawValue
            return field
        case .root, .enabled:
            let button = tableView.makeView(withIdentifier: id, owner: self) as? SettingsButton
                ?? SettingsButton(checkboxWithTitle: "", target: nil, action: nil)
            button.identifier = id
            button.state = (column == .root ? entry.topLevel : entry.enabled) ? .on : .off
            button.isEnabled = available.contains(entry.type) && (column != .root || entry.enabled)
            button.setAccessibilityLabel(column == .root ? language.text("一级菜单", "Main Menu") : language.text("启用", "Enabled"))
            button.toolTip = available.contains(entry.type) ? nil :
                language.text("没有经过验证的模板", "No verified template is available")
            return button.connect { [weak self] control in
                self?.edit(entry.type) {
                    if column == .root { $0.topLevel = control.state == .on }
                    else { $0.enabled = control.state == .on }
                }
                if column == .enabled {
                    self?.refreshMainMenuAvailability(for: entry.type)
                }
            }
        case .order:
            return orderButtons(for: entry.type, row: row)
        }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard entries.indices.contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(entries[row].type.rawValue, forType: Self.pasteboardType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard (info.draggingSource as? NSTableView) === table,
              info.draggingPasteboard.string(forType: Self.pasteboardType) != nil else { return [] }
        table.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard (info.draggingSource as? NSTableView) === table, (0...entries.count).contains(row),
              let raw = info.draggingPasteboard.string(forType: Self.pasteboardType),
              let source = entries.firstIndex(where: { $0.type.rawValue == raw }) else { return false }
        let newRow = source < row ? row - 1 : row
        guard source != newRow else { return true }
        move(from: source, to: newRow)
        return true
    }

    private func move(from source: Int, to destination: Int) {
        guard entries.indices.contains(source), entries.indices.contains(destination) else { return }
        let item = entries.remove(at: source)
        entries.insert(item, at: destination)
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: destination), byExtendingSelection: false)
        table.scrollRowToVisible(destination)
        didChange(entries)
    }

    private func orderButtons(for type: FileTemplate, row: Int) -> NSStackView {
        let controls = [-1, 1].map { delta in
            let symbol = delta < 0 ? "chevron.up" : "chevron.down"
            let title = delta < 0 ? language.text("上移", "Move Up") : language.text("下移", "Move Down")
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage()
            let button = SettingsButton(image: image, target: nil, action: nil).connect { [weak self] _ in
                guard let self, let current = entries.firstIndex(where: { $0.type == type }) else { return }
                move(from: current, to: current + delta)
            }
            button.bezelStyle = .inline
            button.toolTip = title
            button.setAccessibilityLabel(title + " " + type.title(language))
            button.isEnabled = entries.indices.contains(row + delta)
            return button
        }
        let stack = NSStackView(views: controls)
        stack.spacing = 3
        return stack
    }

    private func refreshMainMenuAvailability(for type: FileTemplate) {
        guard let row = entries.firstIndex(where: { $0.type == type }),
              let column = Column.allCases.firstIndex(of: .root),
              let button = table.view(atColumn: column, row: row, makeIfNecessary: false) as? NSButton else { return }
        button.isEnabled = entries[row].enabled && available.contains(type)
    }

    private func edit(_ type: FileTemplate, apply: (inout FinderTemplatePreference) -> Void) {
        guard let index = entries.firstIndex(where: { $0.type == type }) else { return }
        apply(&entries[index])
        didChange(entries)
    }
}

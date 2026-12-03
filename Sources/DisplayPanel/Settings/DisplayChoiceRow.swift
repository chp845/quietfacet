import AppKit

/// An in-window list keeps display choices attached to their setting across screen changes.
@MainActor
final class DisplayChoiceRow: NSStackView, NSTableViewDataSource, NSTableViewDelegate {
    private let button = NSButton()
    private let label = NSButton()
    private let table = DisplayChoiceTable()
    private let scroll = NSScrollView()
    private var listHeight: NSLayoutConstraint!
    private var titles: [String] = []
    private var selected: Int?
    private var disabled: Set<Int> = []
    private var apply: ((Int) -> Void)?
    var willExpand: (() -> Void)?

    func configure(title: String, ui: DisplayPanelDelegate) {
        orientation = .vertical
        alignment = .leading
        spacing = 3
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        button.imagePosition = .imageRight
        button.setAccessibilityLabel(title)
        button.target = self
        button.action = #selector(toggle)
        label.title = title
        label.isBordered = false
        label.alignment = .left
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setAccessibilityElement(false)
        label.refusesFirstResponder = true
        label.target = self
        label.action = #selector(toggle)
        let header = ui.horizontal([label, button])
        header.distribution = .fill
        header.spacing = 0
        label.heightAnchor.constraint(greaterThanOrEqualToConstant: 29).isActive = true
        ui.appendWide(header, to: self)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("choice"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 24
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(chooseClickedRow)
        table.confirm = { [weak self] index in self?.choose(index) }
        table.cancel = { [weak self] in self?.collapse() }
        table.setAccessibilityLabel(title)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        ui.appendWide(scroll, to: self)
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 24)
        listHeight.isActive = true
        scroll.isHidden = true
    }

    func updateOptions(_ choices: [String], selected: Int?, enabled: Bool, disabled: Set<Int> = [],
                       action: @escaping (Int) -> Void) {
        let changed = titles != choices || self.disabled != disabled
        let selectionChanged = selected != self.selected
        titles = choices
        self.disabled = disabled
        self.selected = selected
        apply = action
        button.title = selected.flatMap { choices.indices.contains($0) ? choices[$0] : nil } ?? "—"
        button.setAccessibilityValue(button.title)
        button.isEnabled = enabled && !choices.isEmpty
        label.isEnabled = button.isEnabled
        if !button.isEnabled { collapse() }
        if !scroll.isHidden && (changed || selectionChanged) { refreshList() }
    }

    @objc private func toggle() {
        guard button.isEnabled else { return }
        if !scroll.isHidden { collapse(); return }
        willExpand?()
        scroll.isHidden = false
        button.state = .on
        refreshList()
        window?.contentView?.layoutSubtreeIfNeeded()
        scrollToVisible(bounds)
        window?.makeFirstResponder(table)
    }

    func collapse() {
        guard !scroll.isHidden else { return }
        if window?.firstResponder === table { window?.makeFirstResponder(button) }
        scroll.isHidden = true
        button.state = .off
    }

    private func refreshList() {
        listHeight.constant = CGFloat(min(7, titles.count)) * (table.rowHeight + table.intercellSpacing.height) + 2
        table.reloadData()
        if let selected, titles.indices.contains(selected) {
            table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            table.scrollRowToVisible(selected)
        } else { table.deselectAll(nil) }
    }

    @objc private func chooseButton(_ sender: NSButton) { choose(table.row(for: sender)) }

    @objc private func chooseClickedRow() { choose(table.clickedRow) }

    private func choose(_ index: Int) {
        guard !scroll.isHidden, titles.indices.contains(index), !disabled.contains(index) else { return }
        collapse()
        apply?(index)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { titles.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { !disabled.contains(row) }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = NSButton(title: titles[row], target: self, action: #selector(chooseButton(_:)))
        item.isBordered = false
        item.alignment = .left
        item.lineBreakMode = .byTruncatingTail
        item.isEnabled = !disabled.contains(row)
        item.refusesFirstResponder = true
        return item
    }
}

@MainActor
private final class DisplayChoiceTable: NSTableView {
    var cancel: (() -> Void)?
    var confirm: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancel?()
        case 36, 76, 49: confirm?(selectedRow)
        default: super.keyDown(with: event)
        }
    }
}

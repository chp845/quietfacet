import AppKit
import FinderGroupChannel

enum EditorAction: Int { case ocr, pin, save, cancel, copy, scroll }

struct CaptureEditHistory {
    private struct Edit {
        let marks: [CaptureMark]
        let selection: CGRect
        let radius: CGFloat
        let shadow: Bool
    }

    private var items: [Edit] = []
    var isEmpty: Bool { items.isEmpty }

    mutating func record(_ source: CaptureRender) {
        items.append(Edit(marks: source.marks, selection: source.selection,
                          radius: source.radius, shadow: source.shadow))
        if items.count > 80 { items.removeFirst() }
    }

    mutating func restore(into source: inout CaptureRender) -> Bool {
        guard let edit = items.popLast() else { return false }
        source.marks = edit.marks
        source.selection = edit.selection
        source.radius = edit.radius
        source.shadow = edit.shadow
        return true
    }
}

final class CaptureEditor: NSView {
    private enum Gesture {
        case draw(CGPoint)
        case object(Int, CGPoint, [CGPoint])
        case area(CGPoint, CGRect)
        case resize(CGPoint, CGRect)
    }

    private(set) var source: CaptureRender
    private let language: InterfaceLanguage
    private let allowsScrolling: Bool
    private let onAction: (EditorAction) -> Void
    private let onChange: () -> Void
    private var tools: NSStackView!
    private var inspector: NSStackView!
    private var drawingTools: NSStackView!
    private var outputTools: NSStackView!
    private var toolbarDivider: NSBox!
    private var toolbarGlass: NSGlassEffectView!
    private var inspectorGlass: NSGlassEffectView!
    private var buttons: [MarkTool: NSButton] = [:]
    private var undoButton: NSButton?
    private var colorWell: NSColorWell?
    private var sizeSlider: NSSlider?
    private var radiusSlider: NSSlider?
    private var shadowButton: NSSwitch?
    private var radiusValue: NSTextField?
    private var widthLabel: NSTextField?
    private var widthValue: NSTextField?
    private var markValue: SettingsField?
    private var markValueRow: NSStackView?
    private var history = CaptureEditHistory()
    private var selectedObject: Int?
    private var gesture: Gesture?
    private var draft: CaptureMark?
    private var selected = MarkTool.select
    private var color = NSColor.systemRed
    private var stroke: CGFloat = 3
    private var textValue = ""
    private var number = 1
    private var textField: NSTextField?

    init(source: CaptureRender, canvas: CGRect, language: InterfaceLanguage, allowsScrolling: Bool = true,
         onChange: @escaping () -> Void,
         onAction: @escaping (EditorAction) -> Void) {
        self.source = source
        self.language = language
        self.allowsScrolling = allowsScrolling
        self.onChange = onChange
        self.onAction = onAction
        super.init(frame: canvas)
        makeToolbar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.draw(source.image, in: source.frame)
        let mask = NSBezierPath(rect: bounds)
        mask.appendRect(source.selection)
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.44).setFill()
        mask.fill()

        if source.radius > 0 {
            let corners = NSBezierPath(rect: source.selection)
            corners.append(NSBezierPath(roundedRect: source.selection, xRadius: source.radius, yRadius: source.radius))
            corners.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.53).setFill()
            corners.fill()
        }
        var preview = source
        if let draft { preview.marks.append(draft) }
        ImageRenderer.paintMarks(preview, context: context)
        NSColor.controlAccentColor.setStroke()
        NSBezierPath(rect: source.selection).stroke()
        if let selectedObject, source.marks.indices.contains(selectedObject) {
            let target = NSBezierPath(rect: source.marks[selectedObject].box.insetBy(dx: -4, dy: -4))
            target.setLineDash([4, 3], count: 2, phase: 0)
            target.stroke()
        }
        NSColor.controlAccentColor.setFill()
        for point in handles(source.selection) {
            NSBezierPath(ovalIn: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)).fill()
        }
        drawCaptureLabel("\(Int(source.pixels.width)) × \(Int(source.pixels.height))",
                         at: CGPoint(x: min(max(6, source.selection.minX), bounds.maxX - 120),
                                     y: min(source.selection.maxY + 5, bounds.maxY - 29)))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard textField == nil else { return }
        window?.makeFirstResponder(self)
        if selected == .select {
            let nearest = handles(source.selection).first { abs($0.x - point.x) < 9 && abs($0.y - point.y) < 9 }
            if let nearest {
                remember()
                gesture = .resize(nearest, source.selection)
                return
            }
            selectedObject = source.marks.indices.reversed().first {
                source.marks[$0].box.insetBy(dx: -6, dy: -6).contains(point)
            }
            if let index = selectedObject {
                updateStyleForSelection()
                if event.clickCount == 2, [.text, .number].contains(source.marks[index].tool) {
                    editText(at: source.marks[index].points[0], existing: index)
                    return
                }
                remember()
                gesture = .object(index, point, source.marks[index].points)
            } else if source.selection.contains(point) {
                remember()
                gesture = .area(point, source.selection)
            }
            updateInspector()
            needsDisplay = true
        } else if source.selection.contains(point) {
            if selected == .text {
                editText(at: point, existing: nil)
            } else if selected == .number {
                remember()
                source.marks.append(CaptureMark(tool: selected, points: [point], color: color,
                                                width: stroke, text: String(number)))
                number += 1
                changed()
            } else {
                gesture = .draw(point)
                draft = CaptureMark(tool: selected, points: [point, point], color: color, width: stroke)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch gesture {
        case let .draw(start):
            if selected == .pen {
                draft?.points.append(point)
            } else {
                var end = point
                if selected == .ellipse, event.modifierFlags.contains(.shift) {
                    let side = min(abs(point.x - start.x), abs(point.y - start.y))
                    end = CGPoint(x: start.x + (point.x >= start.x ? side : -side),
                                  y: start.y + (point.y >= start.y ? side : -side))
                }
                draft?.points = [start, end]
            }
        case let .object(index, anchor, original):
            source.marks[index].points = original.map {
                CGPoint(x: $0.x + point.x - anchor.x, y: $0.y + point.y - anchor.y)
            }
        case let .area(anchor, initial):
            source.selection = CGRect(
                x: min(max(source.frame.minX, initial.minX + point.x - anchor.x), source.frame.maxX - initial.width),
                y: min(max(source.frame.minY, initial.minY + point.y - anchor.y), source.frame.maxY - initial.height),
                width: initial.width, height: initial.height
            )
        case let .resize(handle, initial):
            var minX = initial.minX
            var maxX = initial.maxX
            var minY = initial.minY
            var maxY = initial.maxY
            if handle.x == initial.minX { minX = max(source.frame.minX, min(point.x, maxX - 5)) }
            if handle.x == initial.maxX { maxX = min(source.frame.maxX, max(point.x, minX + 5)) }
            if handle.y == initial.minY { minY = max(source.frame.minY, min(point.y, maxY - 5)) }
            if handle.y == initial.maxY { maxY = min(source.frame.maxY, max(point.y, minY + 5)) }
            source.selection = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        case nil: return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard gesture != nil else { return }
        if let draft, draft.box.width + draft.box.height >= 2 {
            remember()
            source.marks.append(draft)
        }
        draft = nil
        gesture = nil
        changed()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36: onAction(.copy)
        case 51, 117:
            if let selectedObject, source.marks.indices.contains(selectedObject) {
                remember()
                source.marks.remove(at: selectedObject)
                self.selectedObject = nil
                changed()
            }
        case 53: onAction(.cancel)
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard textField == nil, event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z": undo()
        case "s": onAction(.save)
        case "c": onAction(.copy)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private func makeToolbar() {
        drawingTools = editorStack(orientation: .horizontal, spacing: 1)
        for tool in MarkTool.allCases {
            let button = icon(tool.icon, title: tool.title(language), action: #selector(pickTool(_:)))
            button.setButtonType(.pushOnPushOff)
            button.tag = tool.rawValue
            buttons[tool] = button
            drawingTools.addArrangedSubview(button)
        }
        let undo = icon("arrow.uturn.backward", title: language.text("撤销", "Undo"), action: #selector(undo))
        undoButton = undo
        outputTools = editorStack(orientation: .horizontal, spacing: 3)
        outputTools.addArrangedSubview(undo)
        let actions: [(String, String, String, EditorAction)] = [
            ("text.viewfinder", "OCR 文字识别", "Recognize Text", .ocr),
            ("arrow.up.arrow.down", "滚动长截图", "Scrolling Capture", .scroll),
            ("pin", "置顶贴图", "Pin Image", .pin),
            ("square.and.arrow.down", "保存 PNG", "Save PNG", .save),
            ("xmark", "取消", "Cancel", .cancel),
        ]
        for (symbol, zh, en, action) in actions {
            let button = icon(symbol, title: language.text(zh, en), action: #selector(actionButton(_:)))
            button.tag = action.rawValue
            if action == .scroll { button.isEnabled = allowsScrolling }
            outputTools.addArrangedSubview(button)
        }
        let copy = icon("checkmark", title: language.text("完成并复制（⌘C）", "Copy & Finish (⌘C)"),
                        action: #selector(actionButton(_:)))
        copy.tag = EditorAction.copy.rawValue
        copy.bezelStyle = .push
        copy.isBordered = true
        copy.bezelColor = .controlAccentColor
        copy.keyEquivalent = "\r"
        copy.title = ""
        copy.imagePosition = .imageOnly
        outputTools.addArrangedSubview(copy)

        let divider = NSBox.separator()
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 18).isActive = true
        toolbarDivider = divider
        tools = editorStack(orientation: .horizontal, spacing: 6)
        tools.addArrangedSubview(drawingTools)
        tools.addArrangedSubview(divider)
        tools.addArrangedSubview(outputTools)
        toolbarGlass = glass(containing: tools)
        makeInspector()
        updateToolbar()
    }

    private func makeInspector() {
        let title = NSTextField(labelWithString: language.text("选区与样式", "Selection & Style"))
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let radius = NSSlider(value: source.radius * source.scaleX, minValue: 0, maxValue: 48,
                              target: self, action: #selector(changeRadius(_:)))
        radius.isContinuous = false
        radius.setAccessibilityLabel(language.text("圆角半径", "Corner Radius"))
        radiusSlider = radius
        let radiusOutput = valueLabel()
        radiusValue = radiusOutput
        let shadow = NSSwitch()
        shadow.controlSize = .small
        shadow.target = self
        shadow.action = #selector(changeShadow(_:))
        shadow.setAccessibilityLabel(language.text("成片阴影", "Image Shadow"))
        shadowButton = shadow
        let well = NSColorWell()
        well.colorWellStyle = .minimal
        well.color = color
        well.target = self
        well.action = #selector(changeColor(_:))
        well.toolTip = language.text("标注颜色", "Mark Color")
        well.setAccessibilityLabel(well.toolTip)
        well.widthAnchor.constraint(equalToConstant: 24).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        colorWell = well
        let width = NSSlider(value: stroke, minValue: 1, maxValue: 16, target: self, action: #selector(changeWidth(_:)))
        width.isContinuous = false
        sizeSlider = width
        let metric = NSTextField(labelWithString: "")
        widthLabel = metric
        let amount = valueLabel()
        widthValue = amount
        let field = SettingsField(string: "").connect { [weak self] value in self?.setInspectorMarkValue(value) }
        field.placeholderString = language.text("输入文字", "Enter Text")
        markValue = field
        let fieldRow = editorStack(orientation: .vertical, spacing: 3)
        fieldRow.addArrangedSubview(field)
        field.widthAnchor.constraint(equalTo: fieldRow.widthAnchor).isActive = true
        markValueRow = fieldRow

        inspector = editorStack(orientation: .vertical, spacing: 8)
        let rows: [NSView] = [
            title, inspectorRow(NSTextField(labelWithString: language.text("圆角", "Corner Radius")), radiusOutput), radius,
            inspectorRow(NSTextField(labelWithString: language.text("成片阴影", "Image Shadow")), shadow),
            NSBox.separator(),
            inspectorRow(NSTextField(labelWithString: language.text("标注颜色", "Mark Color")), well),
            inspectorRow(metric, amount), width, fieldRow,
        ]
        for row in rows {
            inspector.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inspector.widthAnchor, constant: -20).isActive = true
        }
        inspector.widthAnchor.constraint(equalToConstant: 184).isActive = true
        inspectorGlass = glass(containing: inspector)
    }

    private func valueLabel() -> NSTextField {
        let view = NSTextField(labelWithString: "")
        view.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        view.textColor = .secondaryLabelColor
        return view
    }

    private func editorStack(orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = orientation
        stack.alignment = orientation == .horizontal ? .centerY : .leading
        stack.spacing = spacing
        return stack
    }

    private func inspectorRow(_ label: NSView, _ control: NSView) -> NSStackView {
        let row = editorStack(orientation: .horizontal, spacing: 4)
        for view in [label, NSView(), control] { row.addArrangedSubview(view) }
        return row
    }

    private func glass(containing content: NSStackView) -> NSGlassEffectView {
        let panel = NSGlassEffectView()
        panel.cornerRadius = 16
        panel.effectIsInteractive = true
        content.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        panel.contentView = content
        panel.translatesAutoresizingMaskIntoConstraints = true
        addSubview(panel)
        return panel
    }

    private func icon(_ name: String, title: String, action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: name, accessibilityDescription: title) ?? NSImage(),
                              target: self, action: action)
        button.setAccessibilityLabel(title)
        button.toolTip = title
        button.bezelStyle = .toolbar
        button.isBordered = false
        button.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        button.widthAnchor.constraint(equalToConstant: 29).isActive = true
        button.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return button
    }

    private func updateToolbar() {
        for (tool, button) in buttons {
            button.state = tool == selected ? .on : .off
            button.contentTintColor = tool == selected ? .controlAccentColor : .labelColor
        }
        undoButton?.isEnabled = !history.isEmpty
        updateInspector()

        let compact = drawingTools.fittingSize.width + outputTools.fittingSize.width + 35 > bounds.width
        toolbarDivider.isHidden = compact
        tools.orientation = compact ? .vertical : .horizontal
        tools.alignment = compact ? .leading : .centerY
        let toolbarSize = tools.fittingSize
        toolbarGlass.cornerRadius = compact ? 16 : toolbarSize.height * 0.5
        let toolbarX = min(max(8, source.selection.minX), max(8, bounds.width - toolbarSize.width - 8))
        let below = source.selection.minY - toolbarSize.height - 9
        let above = source.selection.maxY + 29
        let toolbarY = below >= 8 ? below : min(above, bounds.height - toolbarSize.height - 8)
        toolbarGlass.frame = CGRect(origin: CGPoint(x: toolbarX, y: max(8, toolbarY)), size: toolbarSize)

        let inspectorSize = inspector.fittingSize
        let right = source.selection.maxX + 10
        let left = source.selection.minX - inspectorSize.width - 10
        let maxX = max(8, bounds.width - inspectorSize.width - 8)
        let inspectorX = right <= maxX ? right : (left >= 8 ? left : maxX)
        let maxY = max(8, bounds.height - inspectorSize.height - 8)
        var inspectorY = min(max(8, source.selection.maxY - inspectorSize.height), maxY)
        let inspectorRect = CGRect(origin: CGPoint(x: inspectorX, y: inspectorY), size: inspectorSize)
        if inspectorRect.intersects(toolbarGlass.frame.insetBy(dx: -4, dy: -4)) {
            let toolbarTop = toolbarGlass.frame.maxY + 9
            inspectorY = toolbarTop <= maxY ? toolbarTop : max(8, toolbarGlass.frame.minY - inspectorSize.height - 9)
        }
        inspectorGlass.frame = CGRect(origin: CGPoint(x: inspectorX, y: inspectorY), size: inspectorSize)
    }

    private func updateInspector() {
        let object = selectedObject.map { source.marks[$0] }
        let active = object?.tool ?? selected
        let size = object?.width ?? stroke
        let metric: (String, String, String) = switch active {
        case .mosaic: ("颗粒大小", "Pixel Size", "\(Int(max(5, size * 3)))")
        case .highlight: ("压暗强度", "Dim Intensity", "\(Int(min(0.86, max(0.15, size / 16)) * 100))%")
        case .text, .number: ("字号", "Text Size", "\(Int(max(13, size * 3.5))) pt")
        default: ("粗细", "Stroke Width", "\(Int(size)) pt")
        }
        widthLabel?.stringValue = language.text(metric.0, metric.1)
        sizeSlider?.setAccessibilityLabel(widthLabel?.stringValue)
        sizeSlider?.doubleValue = size
        widthValue?.stringValue = metric.2
        colorWell?.color = object?.color ?? color
        radiusSlider?.doubleValue = source.radius * source.scaleX
        radiusValue?.stringValue = "\(Int(source.radius * source.scaleX)) px"
        shadowButton?.state = source.shadow ? .on : .off
        markValueRow?.isHidden = active != .text && active != .number
        markValue?.stringValue = object?.text ?? (active == .number ? String(number) : textValue)
        markValue?.setAccessibilityLabel(active == .number ? language.text("步骤序号", "Step Number") :
                                        language.text("标注文字", "Annotation Text"))
    }

    private func setInspectorMarkValue(_ value: String) {
        let active = selectedObject.map { source.marks[$0].tool } ?? selected
        let limited = String(value.prefix(60))
        if active == .number {
            guard let digit = Int(limited), (1...999).contains(digit) else { updateInspector(); return }
            number = digit
        } else {
            textValue = limited
        }
        if let selectedObject, source.marks[selectedObject].text != limited {
            remember()
            source.marks[selectedObject].text = limited
            if active == .number { number += 1 }
            changed()
        } else {
            updateInspector()
        }
    }

    private func handles(_ rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
         CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.midX, y: rect.maxY),
         CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.maxX, y: rect.midY)]
    }

    private func remember() {
        history.record(source)
    }

    private func changed() {
        needsDisplay = true
        updateToolbar()
        onChange()
    }

    @objc private func undo() {
        guard history.restore(into: &source) else { return }
        selectedObject = nil
        number = (source.marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? 0) + 1
        changed()
    }

    @objc private func pickTool(_ sender: NSButton) {
        selected = MarkTool(rawValue: sender.tag) ?? .select
        selectedObject = nil
        updateToolbar()
        needsDisplay = true
        window?.makeFirstResponder(self)
    }

    @objc private func actionButton(_ sender: NSButton) {
        if let action = EditorAction(rawValue: sender.tag) { onAction(action) }
    }

    private func updateStyleForSelection() {
        updateToolbar()
    }

    @objc private func changeColor(_ sender: NSColorWell) {
        color = sender.color
        if let selectedObject {
            remember()
            source.marks[selectedObject].color = color
            changed()
        }
    }

    @objc private func changeWidth(_ sender: NSSlider) {
        stroke = sender.doubleValue
        if let selectedObject {
            remember()
            source.marks[selectedObject].width = stroke
            changed()
        } else {
            updateInspector()
        }
    }

    @objc private func changeRadius(_ sender: NSSlider) {
        remember()
        source.radius = sender.doubleValue / source.scaleX
        changed()
    }

    @objc private func changeShadow(_ sender: NSSwitch) {
        remember()
        source.shadow = sender.state == .on
        changed()
    }

    private func editText(at point: CGPoint, existing: Int?) {
        let field = NSTextField(string: existing.map { source.marks[$0].text } ?? textValue)
        field.placeholderString = language.text("输入文字", "Enter text")
        field.frame = CGRect(x: min(point.x, bounds.width - 200), y: min(point.y, bounds.height - 33), width: 192, height: 26)
        field.target = self
        field.action = #selector(commitText(_:))
        field.tag = (existing ?? -1) + 1
        addSubview(field)
        textField = field
        window?.makeFirstResponder(field)
    }

    @objc private func commitText(_ sender: NSTextField) {
        let value = String(sender.stringValue.prefix(60))
        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            remember()
            if sender.tag > 0, source.marks.indices.contains(sender.tag - 1) {
                source.marks[sender.tag - 1].text = value
            } else {
                source.marks.append(CaptureMark(tool: .text, points: [sender.frame.origin], color: color,
                                                width: stroke, text: value))
            }
            if let index = (sender.tag > 0 ? Optional(sender.tag - 1) : nil), source.marks[index].tool == .number {
                number = max(number, (Int(value) ?? 0) + 1)
            }
        }
        sender.removeFromSuperview()
        textField = nil
        window?.makeFirstResponder(self)
        changed()
    }
}

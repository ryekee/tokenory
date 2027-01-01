// [INPUT]: Visible slice and total of a conversation or record query, plus its navigation callback.
// [OUTPUT]: Shared table inset and selection ink, localized range, numbered buttons, an editable current page and stable arrows.
// [POS]: The host owns the query. Page positions use the total, so successive reads never move the arrows.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

final class LedgerPagination: TopView, NSTextFieldDelegate {
    struct Page: Equatable {
        let offset: Int
        let limit: Int
        let total: Int
        let rows: Int

        var index: Int { offset / limit }
        var count: Int { max(0, total - 1) / limit + 1 }
        var needsNavigation: Bool { count > 1 && rows > 0 && offset < total }
    }

    enum PageItem: Hashable {
        case page(Int)
        case leadingEllipsis
        case trailingEllipsis

        static func make(page: Int, pageCount: Int) -> [Self] {
            guard pageCount > 7 else { return (0..<max(0, pageCount)).map(Self.page) }
            let last = pageCount - 1
            if page <= 3 {
                return (0...4).map(Self.page) + [.trailingEllipsis, .page(last)]
            }
            if page >= last - 3 {
                return [.page(0), .leadingEllipsis] + ((last - 4)...last).map(Self.page)
            }
            return [
                .page(0), .leadingEllipsis, .page(page - 1), .page(page), .page(page + 1), .trailingEllipsis, .page(last),
            ]
        }
    }

    private let range = UI.label("", 12, .regular, WorkspaceStyle.subtext)
    private let previous = UI.icon("chevron.left", L("action.previous"), {})
    private let next = UI.icon("chevron.right", L("action.next"), {})
    private let numbers = (0..<7).map { _ in ActionButton("", action: {}) }
    private let currentButton = ActionButton("", action: {})
    private let current = NSTextField(frame: .zero)
    private var fieldBox = NSRect.zero
    private let counter = UI.label("", 12, .medium, WorkspaceStyle.text)
    private var page: Page?
    private var rangeWidth: CGFloat = 0
    private var numberWidth: CGFloat = 28
    private var groupWidth: CGFloat = 0
    private let select: (Int) -> Void
    private let gap: CGFloat = 3
    private let side: CGFloat = 28
    private let inset = WorkspaceLayout.tableInset

    init(scope: String, select: @escaping (Int) -> Void) {
        self.select = select
        super.init(frame: .zero)
        isHidden = true
        identifier = .init(scope + "-pagination")
        range.identifier = .init("pagination-range")
        range.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        counter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        // An always-visible text field takes focus when the dashboard opens. Only
        // install the editor in the selected slot after the user activates it.
        currentButton.setAccessibilityIdentifier("pagination-current")
        currentButton.setAccessibilityRole(.button)
        currentButton.isBordered = false
        currentButton.hoverCornerRadius = 8
        currentButton.toolTip = L("pagination.jump")
        currentButton.setAccessibilityHelp(L("pagination.jump"))
        currentButton.invoke = { [weak self] in
            guard let self, currentButton.isEnabled, !isHidden else { return }
            currentButton.isHidden = true
            current.isHidden = false
            current.selectText(nil)
            needsDisplay = true
        }
        current.isHidden = true
        current.identifier = .init("pagination-page")
        current.isBordered = false
        current.drawsBackground = false
        current.focusRingType = .none
        current.alignment = .center
        current.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        current.textColor = WorkspaceStyle.selectedText
        current.delegate = self
        current.cell?.usesSingleLineMode = true
        current.cell?.isScrollable = true
        current.toolTip = L("pagination.jump")
        current.setAccessibilityLabel(L("pagination.jump"))
        addSubview(range)
        previous.setAccessibilityIdentifier(scope + "-action.previous")
        previous.invoke = { [weak self] in self?.move(by: -1) }
        addSubview(previous)
        for button in numbers {
            button.isBordered = false
            button.hoverCornerRadius = 8
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.invoke = { [weak self, weak button] in
                guard let button, button.isEnabled, !button.isHidden else { return }
                self?.go(to: button.tag)
            }
            addSubview(button)
        }
        addSubview(currentButton)
        addSubview(current)
        addSubview(counter)
        next.setAccessibilityIdentifier(scope + "-action.next")
        next.invoke = { [weak self] in self?.move(by: 1) }
        addSubview(next)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        let submit = command == #selector(NSResponder.insertNewline(_:))
        guard submit || command == #selector(NSResponder.cancelOperation(_:)) else { return false }
        let number = Int(textView.string.trimmingCharacters(in: .whitespacesAndNewlines))
        window?.makeFirstResponder(nil)
        closeEditor()
        if submit, current.isEnabled, let number, number > 0 { go(to: number - 1) }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { closeEditor() }

    private func closeEditor() {
        guard !current.isHidden else { return }
        current.isHidden = true
        currentButton.isHidden = false
        if let page { current.stringValue = String(page.index + 1) }
        needsDisplay = true
    }

    private func move(by delta: Int) {
        guard let page, (delta < 0 ? previous : next).isEnabled else { return }
        go(to: page.index + delta)
    }

    private func go(to index: Int) {
        guard let page, index != page.index, (0..<page.count).contains(index) else { return }
        select(index)
    }

    func update(_ value: Page?, enabled: Bool = true) {
        guard let value, value.needsNavigation else {
            closeEditor()
            page = nil
            isHidden = true
            return
        }
        if page != value {
            if let page, page.index != value.index, window?.isVisible == true, !isHiddenOrHasHiddenAncestor {
                UI.fade(self, duration: DashboardMotion.paginationDuration)
            }
            isHidden = false
            if page?.index != value.index {
                closeEditor()
                current.stringValue = String(value.index + 1)
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                currentButton.attributedTitle = NSAttributedString(string: current.stringValue, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: WorkspaceStyle.selectedText, .paragraphStyle: style,
                ])
            }
            currentButton.setAccessibilityLabel(LF("turns.page", value.index + 1, value.count))
            page = value
            let end = value.offset + min(value.rows, value.total - value.offset)
            range.stringValue = LF("record.range", value.offset + 1, end, value.total)
            let widest = LF("record.range", value.total, value.total, value.total)
            rangeWidth = ceil((widest as NSString).size(withAttributes: [.font: range.font!]).width) + 4
            let maxPage = String(value.count) as NSString
            let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            numberWidth = max(side, ceil(maxPage.size(withAttributes: [.font: font]).width) + 8)
            let items = PageItem.make(page: value.index, pageCount: value.count)
            groupWidth = side * 2 + CGFloat(items.count) * (numberWidth + gap) + gap
            for (button, item) in zip(numbers, items) {
                if case .page(let index) = item {
                    button.tag = index
                    button.title = String(index + 1)
                    button.setAccessibilityElement(true)
                    button.setAccessibilityRole(.button)
                    button.setAccessibilityIdentifier("pagination-go-\(index + 1)")
                    button.setAccessibilityLabel(LF("pagination.go_to", index + 1))
                } else {
                    button.tag = -1
                    button.title = "…"
                    button.setAccessibilityIdentifier(nil)
                    button.setAccessibilityLabel(nil)
                    button.setAccessibilityElement(false)
                }
            }
            counter.stringValue = "/ " + String(value.count)
            needsLayout = true
        }
        setEnabled(enabled)
    }

    func setEnabled(_ enabled: Bool) {
        guard let page else { return }
        if !enabled { closeEditor() }
        currentButton.isEnabled = enabled
        current.isEnabled = enabled
        previous.isEnabled = enabled && page.index > 0
        next.isEnabled = enabled && page.index + 1 < page.count
        for button in numbers { button.isEnabled = enabled && button.tag >= 0 }
    }

    func height(for width: CGFloat) -> CGFloat {
        guard page != nil else { return 0 }
        return rangeWidth + groupWidth + 2 * inset + 16 > width ? 74 : 48
    }

    override func layout() {
        super.layout()
        guard let page else { return }
        let available = max(0, bounds.width - 2 * inset)
        let stacked = height(for: bounds.width) > 48
        let compact = groupWidth > available
        let narrowWidth = side * 2 + numberWidth + counter.intrinsicContentSize.width + 3 * gap
        let width = compact ? min(available, narrowWidth) : groupWidth
        let y = bounds.height - side - 10
        let x = stacked ? floor(bounds.midX - width / 2) : bounds.width - inset - width
        range.alignment = stacked ? .center : .left
        range.frame = NSRect(x: inset - 2, y: stacked ? 8 : 15,
                             width: stacked ? available + 4 : max(0, x - inset - 10), height: 18)
        previous.frame = NSRect(x: x, y: y, width: side, height: side)
        next.frame = NSRect(x: x + width - side, y: y, width: side, height: side)
        counter.isHidden = !compact
        if compact {
            fieldBox = NSRect(x: previous.frame.maxX + gap, y: y, width: numberWidth, height: side)
            counter.frame = NSRect(x: fieldBox.maxX + gap, y: y + 5,
                                   width: max(0, next.frame.minX - fieldBox.maxX - gap), height: 18)
        }
        for (i, button) in numbers.enumerated() {
            let inRange = !compact && i < page.count
            button.isHidden = !inRange || button.tag == page.index
            if inRange {
                button.frame = NSRect(x: previous.frame.maxX + gap + CGFloat(i) * (numberWidth + gap),
                                      y: y, width: numberWidth, height: side)
                if button.tag == page.index { fieldBox = button.frame }
            }
        }
        currentButton.frame = fieldBox
        current.frame = fieldBox.insetBy(dx: 1, dy: 5)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: fieldBox, xRadius: 8, yRadius: 8)
        WorkspaceStyle.sidebarSelectionFill.setFill()
        pill.fill()
        if !current.isHidden {
            WorkspaceStyle.selection.setStroke()
            pill.lineWidth = 1.5
            pill.stroke()
        }
        WorkspaceStyle.rowHairline.setFill()
        NSRect(x: inset, y: 0, width: max(0, bounds.width - 2 * inset), height: 0.5).fill()
    }
}

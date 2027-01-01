// [INPUT]: Host-owned account snapshots, current time and the disclosure in the overview.
// [OUTPUT]: An account list aligned with sidebar navigation in the saved order that keeps the inspected service visible after a move.
// [POS]: Read snapshots only. Never fetch credentials or aggregate the ledger from a sidebar row.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

final class SubscriptionSidebar: TopView {
    var onSelect: (String, String?) -> Void = { _, _ in }
    var onManage: () -> Void = {}
    var hasReading: Bool { !rows.isEmpty }
    private final class ManageButton: ActionButton {
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    }

    private let header = ManageButton("", action: {})
    private let heading = UI.label("", 11, .semibold, WorkspaceStyle.subtext)
    private let manage = NSImageView()
    private let list = NSScrollView()
    private let document = TopView(frame: .zero)
    private var rows: [AccountRow] = []
    private var revision = -1
    private var minute = -1
    private var selected: String?
    private var revealAfterReorder = false
    private static let stride: CGFloat = 36

    override init(frame: NSRect) {
        super.init(frame: frame)
        header.isBordered = false
        header.hoverCornerRadius = 8
        header.invoke = { [weak self] in self?.onManage() }
        header.setAccessibilityIdentifier("sidebar-subscriptions")
        header.setAccessibilityLabel(L("subscription.setup.title"))
        header.toolTip = L("subscription.setup.title")
        heading.setAccessibilityElement(false)
        manage.setAccessibilityElement(false)
        manage.contentTintColor = WorkspaceStyle.subtext
        addSubview(header)
        header.addSubview(heading)
        header.addSubview(manage)
        list.drawsBackground = false
        list.automaticallyAdjustsContentInsets = false
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.scrollerStyle = .overlay
        list.documentView = document
        addSubview(list)
        updateHeader()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func updateHeader() {
        let empty = rows.isEmpty
        heading.stringValue = L(empty ? "subscription.add" : "subscription.title")
        heading.font = WorkspaceStyle.rounded(empty ? 12 : 11, empty ? .medium : .semibold)
        manage.image = NSImage(systemSymbolName: empty ? "plus.circle" : "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: empty ? 13 : 11, weight: .medium))
        list.isHidden = empty
        needsLayout = true
    }

    func update(from store: SubscriptionStore, now: Date) {
        let stamp = Int(now.timeIntervalSince1970 / 60)
        guard revision != store.menuRevision || minute != stamp else { return }
        minute = stamp
        revision = store.menuRevision
        if rows.map(\.provider) != store.selected {
            let existing = Dictionary(uniqueKeysWithValues: rows.map { ($0.provider, $0) })
            rows = store.selected.map { id in
                let row = existing[id] ?? AccountRow(provider: id)
                row.invoke = { [weak self, weak row] in self?.onSelect(id, row?.item?.lane) }
                return row
            }
            document.subviews = rows
            revealAfterReorder = selected != nil
            updateHeader()
        }
        for row in rows {
            row.update(store, now: now)
            row.selected = row.provider == selected
        }
    }

    func select(_ id: String?) {
        guard id != selected else { return }
        selected = id
        for row in rows where row.selected != (row.provider == id) {
            row.selected = row.provider == id
            if row.selected { row.scrollToVisible(row.bounds) }
        }
    }

    override func layout() {
        super.layout()
        let empty = rows.isEmpty
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: empty ? 34 : 28)
        let mid = header.bounds.midY
        let end = header.bounds.width - 27
        manage.frame = NSRect(x: empty ? 13 : end, y: mid - 8, width: 16, height: 16)
        let start = (empty ? WorkspaceLayout.sidebarLabelX(width: bounds.width) : WorkspaceLayout.group) - WorkspaceLayout.fieldInset
        heading.frame = NSRect(x: start, y: mid - 9, width: max(0, (empty ? bounds.width - 6 : end) - start), height: 18)
        guard !empty else { return }
        let documentHeight = CGFloat(rows.count) * Self.stride
        list.frame = NSRect(x: 0, y: 30, width: bounds.width, height: min(documentHeight, max(0, bounds.height - 30)))
        let width = list.contentSize.width
        document.frame.size = NSSize(width: width, height: documentHeight)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * Self.stride, width: width, height: 34)
        }
        if revealAfterReorder {
            revealAfterReorder = false
            if let inspected = rows.first(where: { $0.selected }) { inspected.scrollToVisible(inspected.bounds) }
        }
    }
}

private final class AccountRow: ActionButton {
    let provider: String
    private let logo: BrandIcon
    private let name = UI.label("", 12, .medium, WorkspaceStyle.text)
    private let value = UI.label("", 12, .medium, WorkspaceStyle.subtext)
    private let issue = DesktopLineSymbol(.alert, size: 14)
    private var dial: QuotaDial?
    private(set) var item: SubscriptionMenuItem?
    var selected = false {
        didSet {
            guard oldValue != selected else { return }
            name.font = WorkspaceStyle.rounded(12, selected ? .semibold : .medium)
            setAccessibilitySelected(selected)
            needsDisplay = true
        }
    }

    init(provider: String) {
        self.provider = provider
        logo = BrandIcon(name: provider, kind: Brand.toolSlugs[provider] == nil ? .provider : .tool, size: 15)
        super.init("", action: {})
        isBordered = false
        hoverCornerRadius = 9
        setAccessibilityIdentifier("subscription-provider-" + provider)
        name.font = WorkspaceType.compactLabel
        value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        value.alignment = .right
        value.setAccessibilityIdentifier("subscription-status-" + provider)
        issue.contentTintColor = WorkspaceStyle.warning
        for view in [logo, name, value, issue] as [NSView] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(_ store: SubscriptionStore, now: Date) {
        name.stringValue = store.name(provider)
        let current = SubscriptionMenuItem.make(store: store, now: now, provider: provider)
        let failed = store.failed.contains(provider)
        let sample = store.history[provider]?.latest
        let stale = sample.map { !$0.isFresh(at: now) || ($0.featured?.resetsAt ?? .distantFuture) <= now } ?? false
        let manual = SubscriptionAccess(provider) == .manualCostExplorer
        let local = SubscriptionAccess(provider) == .localOnly
        let fallback = failed ? "subscription.unavailable" : stale ? "subscription.stale" :
            (local ? "subscription.localOnly" : manual ? "subscription.manual" : "subscription.updating")
        let hint = current?.hint ?? name.stringValue + " · " + L(!failed && !stale && sample != nil ? "subscription.noPercentage" : fallback)
        toolTip = hint
        setAccessibilityLabel(hint)
        issue.isHidden = !failed
        value.isHidden = failed
        value.stringValue = current?.compactValue ?? current?.value ?? (manual || local || sample != nil ? "—" : "…")
        value.textColor = current?.warning == true ? WorkspaceStyle.warning : WorkspaceStyle.subtext
        value.font = DisplayNumberFont.native(size: 11)
        if item?.remaining != current?.remaining || item?.warning != current?.warning {
            dial?.removeFromSuperview()
            dial = nil
            if let remaining = current?.remaining {
                let color = current?.warning == true ? WorkspaceStyle.fastUsage : WorkspaceStyle.localUsage
                let ring = QuotaDial(remaining: remaining, tint: color, track: (remaining == 0 ? color : WorkspaceStyle.text)
                    .withAlphaComponent(remaining == 0 ? 0.65 : 0.12), thickness: 2)
                addSubview(ring)
                dial = ring
            }
        }
        item = current
        needsLayout = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if selected {
            // The current page is still Overview. Mark the expanded account
            // as an inset row without creating a second navigation accent.
            WorkspaceStyle.text.withAlphaComponent(0.055).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9).fill()
        }
    }

    override func layout() {
        super.layout()
        let start = WorkspaceLayout.sidebarLabelX(width: bounds.width) - WorkspaceLayout.fieldInset
        let side: CGFloat = dial == nil ? 16 : 13
        logo.frame = NSRect(x: 21 - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        dial?.frame = NSRect(x: 9, y: bounds.midY - 12, width: 24, height: 24)
        let width = min(ceil(value.intrinsicContentSize.width) + 5, bounds.width * 0.40)
        let end = bounds.width - 10
        value.frame = NSRect(x: end - width, y: bounds.midY - 8, width: width, height: 16)
        issue.frame.origin = NSPoint(x: end - 15, y: bounds.midY - 7)
        let split = issue.isHidden ? end - width : end - 16
        name.frame = NSRect(x: start, y: bounds.midY - 9, width: max(0, split - start - 3), height: 18)
    }
}

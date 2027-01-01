// [INPUT]: Prepared timeline, selected turn and selected bucket.
// [OUTPUT]: Speed distributions with a rounded, fixed scale for this timeline, a focus band and accessible selection.
// [POS]: Cache the static plot separately from pointer, keyboard, row and VoiceOver focus.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

final class TurnSpeedChart: TopView {
    private enum Target: Equatable, Sendable {
        case bucket(start: Date, center: Date)
        case turn(AgentTurn)

        func plotTime(in timeline: TurnSpeedTimeline) -> Date {
            if case .turn(let turn) = self { return timeline.plotTime(for: turn) }
            return time
        }

        var time: Date {
            switch self {
            case .bucket(_, let center): center
            case .turn(let turn): turn.start
            }
        }
    }

    private final class AccessibleMark: NSAccessibilityElement {
        var screenFrame: (() -> CGRect)?
        var selected: (() -> Bool)?
        var press: (() -> Bool)?

        override func accessibilityFrame() -> CGRect { screenFrame?() ?? .zero }
        override func isAccessibilitySelected() -> Bool { selected?() ?? false }
        override func accessibilityPerformPress() -> Bool { press?() ?? false }
    }

    private let data: TurnPresentation
    private let onSelect: (AgentTurn, Date?) -> Void
    private let onClearSelection: () -> Void
    private var selected: AgentTurn?
    private var selectedBucketStart: Date?
    private var hasChartSelection: Bool
    private var accessibleMarks: [AccessibleMark]?
    private let tooltip = CursorTooltip()
    private var preview: Target?
    private var dwell: Task<Void, Never>?
    private var area: NSTrackingArea?
    private var pointer = NSPoint.zero
    private var visibleTip = false
    private var plot: CGRect { CGRect(x: 42, y: 8, width: max(1, bounds.width - 58), height: max(1, bounds.height - 36)) }
    private let limit: Double
    static func axisLimit(maximum: Double) -> Double {
        guard maximum.isFinite, maximum > 10 else { return 10 }
        // Four equal intervals. Use multiples of 5 (or 50, 500, …) for larger readings.
        let step = maximum / 4
        let increment = max(1, pow(10, floor(log10(step))) / 2)
        return ceil(step / increment) * increment * 4
    }
    private var base: NSImage?
    private var playing = false
    private var link: CADisplayLink?
    private var begin = 0.0
    private var reveal = 1.0
    override var intrinsicContentSize: NSSize { .init(width: NSView.noIntrinsicMetric, height: 190) }
    override var acceptsFirstResponder: Bool { true }

    init(
        data: TurnPresentation, range: DashboardDateSpan, animateRangeChanges: Bool, selected: AgentTurn?,
        selectedBucketStart: Date?, hasChartSelection: Bool, onSelect: @escaping (AgentTurn, Date?) -> Void,
        onClearSelection: @escaping () -> Void
    ) {
        self.data = data
        self.limit = Self.axisLimit(maximum: data.speedTimeline?.maxSpeed ?? 0)
        self.selected = selected
        self.selectedBucketStart = selectedBucketStart
        self.hasChartSelection = hasChartSelection
        self.onSelect = onSelect
        self.onClearSelection = onClearSelection
        playing = animateRangeChanges
        super.init(frame: .init(x: 0, y: 0, width: 540, height: 190))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("turns.trend"))
        setAccessibilityHelp(L("turns.chart_keyboard"))
    }
    func setSelection(_ turn: AgentTurn?, bucket: Date?, pinned: Bool) {
        let selectionChanged = selected?.id != turn?.id || selectedBucketStart != bucket
        selected = turn
        selectedBucketStart = bucket
        hasChartSelection = pinned
        if selectionChanged, accessibleMarks != nil, window != nil {
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        }
        if selectionChanged { needsDisplay = true }
    }

    override func accessibilityChildren() -> [Any]? {
        if accessibleMarks == nil {
            accessibleMarks = targets.map { target in
                let mark = AccessibleMark()
                mark.setAccessibilityParent(self)
                mark.setAccessibilityRole(.button)
                mark.setAccessibilityElement(true)
                let lines = spokenLines(readoutLines(for: target), for: target)
                mark.setAccessibilityLabel(lines.first)
                mark.setAccessibilityValue(lines.dropFirst().joined(separator: ", "))
                mark.screenFrame = { [weak self] in
                    guard let self, let window, !isHiddenOrHasHiddenAncestor else { return .zero }
                    return window.convertToScreen(convert(accessibilityMarkFrame(target), to: nil))
                }
                mark.selected = { [weak self] in self?.isSelected(target) ?? false }
                mark.press = { [weak self] in
                    guard let self, window != nil, !isHiddenOrHasHiddenAncestor else { return false }
                    select(target)
                    return true
                }
                return mark
            }
        }
        return accessibleMarks
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        (accessibilityChildren() as? [AccessibleMark])?.filter { $0.isAccessibilitySelected() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            clearPreview()
            stop()
        } else if playing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            playing = false
            begin = CACurrentMediaTime()
            reveal = 0
            link = displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
    }
    private func stop() {
        link?.invalidate()
        link = nil
        reveal = 1
    }
    @objc private func tick() {
        let t = min(1, (CACurrentMediaTime() - begin) / DashboardMotion.growDuration)
        reveal = 1 - pow(1 - t, 3)
        if t >= 1 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { stop() }
        needsDisplay = true
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        base = nil
        needsDisplay = true
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        base = nil
        needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let tracking = NSTrackingArea(
            rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect], owner: self)
        addTrackingArea(tracking)
        area = tracking
    }
    private func x(_ date: Date) -> CGFloat {
        guard let d = data.speedTimeline?.domain else { return 0 }
        return plot.minX + plot.width * date.timeIntervalSince(d.lowerBound)
            / max(1, d.upperBound.timeIntervalSince(d.lowerBound))
    }
    private func date(_ x: CGFloat, _ d: ClosedRange<Date>) -> Date {
        d.lowerBound.addingTimeInterval((x - plot.minX) / plot.width * d.upperBound.timeIntervalSince(d.lowerBound))
    }
    private func y(_ value: Double) -> CGFloat { plot.maxY - value / limit * plot.height }
    private func boxFrame(_ bucket: TurnSpeedBucket, _ stats: TurnSpeedBucket.Distribution) -> CGRect {
        let width = min(24, max(1, (x(bucket.end) - x(bucket.start)) * 0.62))
        let top = y(stats.middle.upperBound)
        return CGRect(x: x(bucket.center) - width / 2, y: top, width: width,
                      height: max(2, y(stats.middle.lowerBound) - top))
    }

    private func paint(_ text: String, x: CGFloat, y: CGFloat, trailing: Bool = false) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let w = (text as NSString).size(withAttributes: [.font: font]).width
        let left = max(0, min(bounds.maxX - w, x - (trailing ? w : w / 2)))
        (text as NSString).draw(
            at: .init(x: left, y: y), withAttributes: [.font: font, .foregroundColor: WorkspaceStyle.subtext])
    }
    private func drawPlot(_ timeline: TurnSpeedTimeline) {
        guard let domain = timeline.domain else { return }
        let calendar = timeline.calendar
        let axis = Date.FormatStyle(locale: Localization.locale, calendar: calendar, timeZone: calendar.timeZone)
        let format =
            timeline.granularity == .hour
            ? axis.hour().minute()
            : (!calendar.isDate(domain.lowerBound, equalTo: domain.upperBound - 1, toGranularity: .year)
                ? axis.year(.twoDigits).month(.abbreviated).day() : axis.month(.twoDigits).day(.twoDigits))
        for tick in timeline.axisTicks {
            paint(tick.labelDate.formatted(format), x: x(tick.position), y: plot.maxY + 7)
        }
        for i in 0...4 {
            let speed = Double(i) * limit / 4
            let y = y(speed)
            let line = NSBezierPath()
            line.move(to: .init(x: plot.minX, y: y))
            line.line(to: .init(x: plot.maxX, y: y))
            line.lineWidth = 0.5
            if i != 0 { line.setLineDash([3, 4], count: 2, phase: 0) }
            WorkspaceStyle.subtext.withAlphaComponent(i == 0 ? 0.4 : 0.24).setStroke()
            line.stroke()
            paint(speed.formatted(.number.precision(.fractionLength(0...1))), x: plot.minX - 7, y: y - 6, trailing: true)
        }
        let accent = WorkspaceStyle.localUsage
        for bucket in timeline.buckets {
            let cx = x(bucket.center)
            if let stats = bucket.distribution {
                let rect = boxFrame(bucket, stats)
                let w = rect.width
                let lo = y(stats.middle.lowerBound)
                let hi = y(stats.middle.upperBound)
                accent.withAlphaComponent(0.72).setFill()
                for (a, b) in [(lo, y(stats.whiskers.lowerBound)), (y(stats.whiskers.upperBound), hi)] {
                    NSRect(x: cx - 0.5, y: a, width: 1, height: max(0, b - a)).fill()
                }
                for end in [stats.whiskers.lowerBound, stats.whiskers.upperBound] {
                    NSRect(x: cx - w * 0.22, y: y(end) - 0.5, width: w * 0.44, height: 1).fill()
                }
                accent.withAlphaComponent(0.44).setFill()
                NSBezierPath(roundedRect: rect, xRadius: min(4, w / 2), yRadius: min(4, w / 2)).fill()
                WorkspaceStyle.text.withAlphaComponent(0.88).setFill()
                NSRect(x: cx - 0.34 * w, y: y(stats.median) - 0.75, width: 0.68 * w, height: 1.5).fill()
            }
            for point in bucket.visiblePoints {
                dot(cx, y(point.speed), radius: 2.5, hollow: bucket.distribution != nil)
            }
        }
    }
    private func dot(_ cx: CGFloat, _ cy: CGFloat, radius: CGFloat, hollow: Bool) {
        let p = NSBezierPath(ovalIn: .init(x: cx - radius, y: cy - radius, width: 2 * radius, height: 2 * radius))
        (hollow ? WorkspaceStyle.surface : WorkspaceStyle.localUsage).setFill()
        p.fill()
        if hollow {
            WorkspaceStyle.localUsage.setStroke()
            p.lineWidth = 1.25
            p.stroke()
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let timeline = data.speedTimeline, !timeline.buckets.isEmpty, bounds.width > 60 else { return }
        if base?.size != bounds.size {
            let image = NSImage(size: bounds.size)
            image.lockFocusFlipped(true)
            drawPlot(timeline)
            image.unlockFocus()
            base = image
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if reveal < 1 { CGRect(x: 0, y: 0, width: bounds.width * reveal, height: bounds.height).clip() }
        let focus = preview?.time ?? selectedBucketStart ?? selected?.start
        if let focus, let bucket = timeline.bucket(at: focus) {
            let width = min(34, x(bucket.end) - x(bucket.start))
            let strip = CGRect(x: x(bucket.center) - width / 2, y: plot.minY, width: width, height: plot.height)
            WorkspaceStyle.sidebarSelectionFill.setFill()
            NSBezierPath(roundedRect: strip, xRadius: min(6, width / 2), yRadius: 6).fill()
        }
        base?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        func mark(_ turn: AgentTurn) {
            let cx = x(timeline.plotTime(for: turn))
            let cy = y(turn.speed)
            guard plot.insetBy(dx: -1, dy: -1).contains(CGPoint(x: cx, y: cy)) else { return }
            dot(cx, cy, radius: 5, hollow: true)
            dot(cx, cy, radius: 2, hollow: false)
        }
        var start = selectedBucketStart
        if case .bucket(let time, _) = preview { start = time }
        if let start, let bucket = timeline.bucket(at: start), let stats = bucket.distribution {
            WorkspaceStyle.localUsage.withAlphaComponent(0.39).setFill()
            boxFrame(bucket, stats).fill()
        }
        if let selected { mark(selected) }
        if case .turn(let turn) = preview, turn.id != selected?.id { mark(turn) }
    }
    private func target(_ p: NSPoint) -> Target? {
        guard plot.contains(p), let timeline = data.speedTimeline, let d = timeline.domain else { return nil }
        var best: AgentTurn?
        var distance: CGFloat = 8
        func consider(_ turn: AgentTurn) {
            let delta = hypot(x(timeline.plotTime(for: turn)) - p.x, y(turn.speed) - p.y)
            if delta < distance {
                distance = delta
                best = turn
            }
        }
        if let selected, selectedBucketStart == nil { consider(selected) }
        for turn in timeline.points(in: date(p.x - 8, d)..<date(p.x + 8, d)) { consider(turn) }
        if let best { return .turn(best) }
        guard let bucket = timeline.bucket(at: date(p.x, d)), bucket.distribution != nil else { return nil }
        return .bucket(start: bucket.start, center: bucket.center)
    }
    func clearPreview() {
        dwell?.cancel()
        tooltip.hide()
        if visibleTip { setAccessibilityValue(nil) }
        visibleTip = false
        preview = nil
        needsDisplay = true
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { clearPreview() }
    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        let hit = target(pointer)
        if preview == hit {
            if visibleTip, let hit { tooltip.move(to: pointer, avoiding: markFrame(hit)) }
            return
        }
        clearPreview()
        guard let hit else { return }
        preview = hit
        dwell = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            self?.show(hit)
        }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if let hit = target(convert(event.locationInWindow, from: nil)) { select(hit) } else { onClearSelection() }
    }
    private func markFrame(_ target: Target) -> NSRect {
        guard let timeline = data.speedTimeline else { return .zero }
        switch target {
        case .turn(let t): return CGRect(x: x(timeline.plotTime(for: t)) - 5, y: y(t.speed) - 5, width: 10, height: 10)
        case .bucket(let start, let center):
            let cy = y(timeline.bucket(at: start)?.distribution?.median ?? 0)
            return CGRect(x: x(center) - 12, y: cy - 7, width: 24, height: 14)
        }
    }

    private func accessibilityMarkFrame(_ target: Target) -> CGRect {
        if case .bucket(let start, _) = target,
           let bucket = data.speedTimeline?.bucket(at: start),
           let stats = bucket.distribution {
            return boxFrame(bucket, stats)
        }
        return markFrame(target)
    }

    private func spokenLines(_ lines: [String], for target: Target) -> [String] {
        guard !lines.isEmpty, case .turn(let turn) = target, turn.inferenceSpeed?.isFast == true else { return lines }
        var spoken = lines
        spoken[0] += " · " + L("fast.title")
        return spoken
    }

    private func readoutLines(for target: Target) -> [String] {
        guard let timeline = data.speedTimeline else { return [] }
        switch target {
        case .bucket(let start, _):
            guard let b = timeline.bucket(at: start), let stats = b.distribution else { return [] }
            let prefix = b.containsEstimates ? "≈" : ""
            return [
                TurnFormat.speedBucket(b, granularity: timeline.granularity), LF("turns.count", b.turns.count),
                LF(
                    "turns.chart_middle", prefix + TurnFormat.number(stats.middle.lowerBound),
                    TurnFormat.number(stats.middle.upperBound)),
                LF("turns.chart_typical", prefix + TurnFormat.number(stats.median)),
            ]
        case .turn(let t):
            return [
                clientName(t.client) + " · " + data.readingTitle(for: t),
                TurnFormat.timestamp(t.start, timeZone: timeline.calendar.timeZone),
                L("turns.speed") + "  "
                    + LF("turns.speed_value", (t.durationEstimated ? "≈" : "") + TurnFormat.number(t.speed)),
                L("turns.ttft") + "  "
                    + (t.ttftMs.map { LF("turns.seconds_value", TurnFormat.number(Double($0) / 1000)) } ?? "—"),
                L("token.reasoning") + "  " + (t.reasoningTokens?.formatted(.number.locale(Localization.locale)) ?? "—"),
            ]
        }
    }

    private func show(_ target: Target) {
        let text = readoutLines(for: target)
        guard !text.isEmpty else { return }
        let content = UI.column([], gap: 5).sized(188)
        for (i, line) in text.enumerated() {
            if i == 0, case .turn(let turn) = target, turn.inferenceSpeed?.isFast == true {
                let heading = OVBox(frame: .init(x: 0, y: 0, width: 188, height: 16))
                heading.turnTitle(line, speed: turn.inferenceSpeed, in: heading.bounds, size: 11, weight: .semibold)
                content.addWide(heading)
            } else {
                content.addWide(UI.label(line, 11, i == 0 ? .semibold : .regular))
            }
        }
        visibleTip = true
        setAccessibilityValue(spokenLines(text, for: target).joined(separator: ", "))
        tooltip.show(content, in: self, at: pointer, avoiding: markFrame(target))
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 124:
            let delta = event.keyCode == 123 ? -1 : 1
            let all = targets
            guard !all.isEmpty else { return }
            let index = preview.flatMap { all.firstIndex(of: $0) } ?? (delta > 0 ? -1 : all.count)
            let item = all[min(all.count - 1, max(0, index + delta))]
            clearPreview()
            preview = item
            let rect = markFrame(item)
            pointer = .init(x: rect.midX, y: rect.midY)
            show(item)
        case 36, 49: if let preview { select(preview) }
        case 53:
            clearPreview()
            if hasChartSelection { onClearSelection() }
        default: super.keyDown(with: event)
        }
    }
    private lazy var targets: [Target] = {
        (data.speedTimeline?.buckets ?? []).flatMap { bucket in
            let points = bucket.visiblePoints.map(Target.turn)
            let targets = bucket.distribution == nil ? points : [.bucket(start: bucket.start, center: bucket.center)] + points
            return targets.sorted { $0.time < $1.time }
        }
    }()

    private func isSelected(_ target: Target) -> Bool {
        switch target {
        case .bucket(let start, _): selectedBucketStart == start
        case .turn(let turn): selected?.id == turn.id
        }
    }

    private func select(_ target: Target) {
        switch target {
        case .bucket(let start, _):
            if let representative = data.speedTimeline?.bucket(at: start)?.distribution?.representative {
                onSelect(representative, start)
            }
        case .turn(let turn): onSelect(turn, nil)
        }
    }

}

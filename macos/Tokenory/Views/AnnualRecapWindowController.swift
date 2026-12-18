// [INPUT]: UsageStore (EngineClient + DeviceSyncStore), AnnualRecapReport, AnnualRecapPrismView, AnnualRecapCharts, and AnnualRecapPosterExporter.
// [OUTPUT]: Independent pure-AppKit dark cinema NSWindowController presenting 7 chapters across any available year, keyboard navigation, multi-Mac merge, and dual-ratio PNG export.
// [POS]: Top-level controller for the persistent Annual Recap feature.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import CoreGraphics

// MARK: - Seasonal Badge Helper (Dec 15 – Jan 15)

enum AnnualRecapBadge {
    private static let viewedYearKey = "annualRecap.lastViewedBadgeYear"

    static func featuredYear(now: Date = Date()) -> Int? {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        if m == 12 && d >= 15 { return y }
        if m == 1 && d <= 15 { return y - 1 }
        return nil
    }

    static func shouldShowDot(defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        guard let target = featuredYear(now: now) else { return false }
        return defaults.integer(forKey: viewedYearKey) < target
    }

    static func markViewed(defaults: UserDefaults = .standard, now: Date = Date()) {
        if let target = featuredYear(now: now) {
            defaults.set(target, forKey: viewedYearKey)
        }
    }
}

// MARK: - Custom Keyboard-Aware Cinema Window

private final class AnnualRecapWindow: NSWindow {
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: // Left arrow
            onPrevious?()
        case 124, 49: // Right arrow or Space
            onNext?()
        case 53: // Escape
            onEscape?()
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

// MARK: - Reusable Monolith Cell Primitives

@MainActor
private final class RecapCellView: TopView {
    private let showsGlow: Bool
    private let accent: NSColor

    init(accent: NSColor = RecapScenePalette.scene(0).accent, showsGlow: Bool = false) {
        self.accent = accent
        self.showsGlow = showsGlow
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(RecapTheme.cellBg.cgColor)
        ctx.fill(bounds)

        if showsGlow {
            let colors: [CGColor] = [
                accent.withAlphaComponent(0.18).cgColor,
                NSColor.clear.cgColor,
            ]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                let c = CGPoint(x: bounds.midX, y: bounds.height * 0.42)
                ctx.drawRadialGradient(
                    grad,
                    startCenter: c,
                    startRadius: 0,
                    endCenter: c,
                    endRadius: max(bounds.width, bounds.height) * 0.65,
                    options: []
                )
            }
        }
    }
}

@MainActor
private final class RecapMonolithGridView: TopView {
    private let columns: [NSView]
    private let weights: [CGFloat]

    init(columns: [NSView], weights: [CGFloat] = [1.05, 1.08, 1.05]) {
        self.columns = columns
        self.weights = weights
        super.init(frame: .zero)
        wantsLayer = true
        for col in columns { addSubview(col) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        RecapTheme.hairline.setFill()
        bounds.fill()
    }

    override func layout() {
        super.layout()
        guard !columns.isEmpty else { return }
        let gap: CGFloat = 1
        let totalWeight = weights.reduce(0, +)
        let usableW = max(0, bounds.width - gap * CGFloat(columns.count - 1))
        var x: CGFloat = 0
        for (i, col) in columns.enumerated() {
            let w = i == columns.count - 1
                ? max(0, bounds.width - x)
                : floor(usableW * (weights[i] / max(0.01, totalWeight)))
            col.frame = NSRect(x: x, y: 0, width: w, height: bounds.height)
            x += w + gap
        }
    }
}

@MainActor
private final class RecapColumnStackView: TopView {
    private let items: [(view: NSView, weight: CGFloat)]

    init(_ items: [(NSView, CGFloat)]) {
        self.items = items
        super.init(frame: .zero)
        wantsLayer = true
        for item in items { addSubview(item.0) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        RecapTheme.hairline.setFill()
        bounds.fill()
    }

    override func layout() {
        super.layout()
        guard !items.isEmpty else { return }
        let gap: CGFloat = 1
        let totalWeight = items.reduce(CGFloat(0)) { $0 + $1.weight }
        let usableH = max(0, bounds.height - gap * CGFloat(items.count - 1))
        var y: CGFloat = 0
        for (i, item) in items.enumerated() {
            let h = i == items.count - 1
                ? max(0, bounds.height - y)
                : floor(usableH * (item.weight / max(0.01, totalWeight)))
            item.view.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            y += h + gap
        }
    }
}

@MainActor
private final class RecapPillButton: ActionButton {
    var activeFill: NSColor? { didSet { needsDisplay = true } }
    var activeText: NSColor = RecapTheme.ink { didSet { needsDisplay = true } }
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(_ title: String, font: NSFont = .systemFont(ofSize: 12, weight: .semibold), action: @escaping () -> Void) {
        super.init(title, action: action)
        isBordered = false
        hoverBackground = false
        self.font = font
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let rr = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        if let activeFill {
            activeFill.setFill()
            rr.fill()
        } else {
            NSColor.white.withAlphaComponent(hovered ? 0.13 : 0.06).setFill()
            rr.fill()
            RecapTheme.hairlineHi.setStroke()
            rr.lineWidth = 1
            rr.stroke()
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: activeFill != nil ? activeText : RecapTheme.ink,
        ]
        let str = title as NSString
        let sz = str.size(withAttributes: attrs)
        str.draw(at: CGPoint(x: floor((bounds.width - sz.width) / 2), y: floor((bounds.height - sz.height) / 2)), withAttributes: attrs)
    }
}

// MARK: - Bottom 7-Segment Dock

@MainActor
private final class RecapDockView: TopView {
    private let prevButton: RecapPillButton
    private let nextButton: RecapPillButton
    private let positionLabel = NSTextField(labelWithString: "01 / 07")
    private var segments: [ActionButton] = []
    private var currentIndex = 0
    private var accent: NSColor = RecapScenePalette.scene(0).accent

    var onSelect: ((Int) -> Void)?

    init(onPrev: @escaping () -> Void, onNext: @escaping () -> Void) {
        prevButton = RecapPillButton("←", font: DisplayNumberFont.native(size: 13), action: onPrev)
        nextButton = RecapPillButton("→", font: DisplayNumberFont.native(size: 13), action: onNext)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(recapHex: "#0B0A0E", alpha: 0.88).cgColor
        layer?.cornerRadius = 22
        layer?.borderWidth = 1
        layer?.borderColor = RecapTheme.hairlineHi.cgColor

        addSubview(prevButton)
        addSubview(nextButton)
        positionLabel.font = DisplayNumberFont.native(size: 11.5)
        positionLabel.textColor = RecapTheme.muted
        positionLabel.alignment = .center
        addSubview(positionLabel)

        for idx in 0..<7 {
            let seg = ActionButton("") { [weak self] in self?.onSelect?(idx) }
            seg.isBordered = false
            seg.hoverBackground = false
            seg.wantsLayer = true
            seg.layer?.cornerRadius = 2.5
            seg.setAccessibilityLabel("Chapter \(idx + 1)")
            addSubview(seg)
            segments.append(seg)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func update(index: Int, accent: NSColor) {
        currentIndex = index
        self.accent = accent
        positionLabel.stringValue = String(format: "%02d / 07", index + 1)
        for (i, seg) in segments.enumerated() {
            seg.layer?.backgroundColor = (i == index ? accent : NSColor.white.withAlphaComponent(0.18)).cgColor
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        prevButton.frame = NSRect(x: 8, y: (h - 28) / 2, width: 34, height: 28)
        nextButton.frame = NSRect(x: bounds.width - 42, y: (h - 28) / 2, width: 34, height: 28)
        positionLabel.frame = NSRect(x: nextButton.frame.minX - 60, y: (h - 16) / 2, width: 54, height: 16)

        var x: CGFloat = prevButton.frame.maxX + 12
        for (i, seg) in segments.enumerated() {
            let w: CGFloat = (i == currentIndex) ? 38 : 22
            seg.frame = NSRect(x: x, y: (h - 5) / 2, width: w, height: 5)
            x += w + 5
        }
    }
}

// MARK: - Main Annual Recap Window Controller

@MainActor
final class AnnualRecapWindowController: NSWindowController, NSWindowDelegate {
    static let shared = AnnualRecapWindowController()

    private let store: UsageStore
    private var availableYears: [Int] = []
    private var selectedYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())
    private var currentChapter: Int = 0
    private var report: AnnualRecapReport?
    private var loadError: String?
    private var isLoading: Bool = false
    private var nightMode: RecapDotMatrix24hView.Mode = .tokens
    private var posterRatio: RecapPosterRatio = .landscape16x9
    private var cachedPosterImage: NSImage?
    private var cachedPosterKey: String?
    private var loadTask: Task<Void, Never>?

    // Root UI
    private var rootView: AnnualRecapRootView?
    private var languageObserver: NSObjectProtocol?

    private init(store: UsageStore = .shared) {
        self.store = store
        super.init(window: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func present(year: Int? = nil) {
        AnnualRecapBadge.markViewed()
        if window == nil {
            buildWindow()
        }
        if let year {
            selectedYear = year
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        loadRecap(requestedYear: year)
    }

    private func buildWindow() {
        let win = AnnualRecapWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = RecapFormat.text("Tokenory 年度回顾", "Tokenory Annual Recap")
        win.identifier = .init("annual-recap")
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.titlebarSeparatorStyle = .none
        win.backgroundColor = RecapTheme.outerBg
        win.appearance = NSAppearance(named: .darkAqua)
        win.isReleasedWhenClosed = false
        win.contentMinSize = NSSize(width: 960, height: 640)
        win.center()
        win.delegate = self
        win.onPrevious = { [weak self] in self?.stepChapter(-1) }
        win.onNext = { [weak self] in self?.stepChapter(1) }
        win.onEscape = { [weak self] in self?.window?.performClose(nil) }

        let root = AnnualRecapRootView(
            onSelectYear: { [weak self] yr in self?.selectYear(yr) },
            onSelectChapter: { [weak self] idx in self?.goToChapter(idx) },
            onPrev: { [weak self] in self?.stepChapter(-1) },
            onNext: { [weak self] in self?.stepChapter(1) }
        )
        win.contentView = root
        self.rootView = root
        self.window = win

        languageObserver = NotificationCenter.default.addObserver(
            forName: .init("TokenoryLanguageChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.cachedPosterImage = nil
                self?.cachedPosterKey = nil
                self?.renderCurrentState()
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        loadTask?.cancel()
        loadTask = nil
        report = nil
        loadError = nil
        cachedPosterImage = nil
        cachedPosterKey = nil
        rootView?.clearStage()
        if let obs = languageObserver {
            NotificationCenter.default.removeObserver(obs)
            languageObserver = nil
        }
        window?.contentView = nil
        rootView = nil
        window = nil
    }

    // MARK: - Navigation & Year Selection

    private func stepChapter(_ delta: Int) {
        guard report != nil else { return }
        goToChapter((currentChapter + delta + 7) % 7)
    }

    private func goToChapter(_ index: Int) {
        let clamped = max(0, min(6, index))
        guard clamped != currentChapter || rootView?.stageIsEmpty == true else { return }
        currentChapter = clamped
        renderCurrentState()
    }

    private func selectYear(_ year: Int) {
        guard year != selectedYear || report == nil else { return }
        selectedYear = year
        currentChapter = 0
        cachedPosterImage = nil
        cachedPosterKey = nil
        loadRecap(requestedYear: year)
    }

    // MARK: - Async Load Pipeline (Local Engine + Multi-Mac CloudKit Merge)

    private func loadRecap(requestedYear: Int?) {
        loadTask?.cancel()
        isLoading = true
        loadError = nil
        renderCurrentState()

        loadTask = Task { [weak self, store] in
            guard let self else { return }
            do {
                let years = try await store.engine.availableRecapYears()
                try Task.checkCancellation()

                let fallbackYear = Calendar(identifier: .gregorian).component(.year, from: Date())
                let sortedYears = years.sorted(by: >)
                let chosenYear: Int
                if let req = requestedYear, sortedYears.contains(req) {
                    chosenYear = req
                } else if let req = requestedYear, sortedYears.isEmpty {
                    chosenYear = req
                } else if let latest = sortedYears.first {
                    chosenYear = latest
                } else {
                    chosenYear = fallbackYear
                }

                self.availableYears = sortedYears.isEmpty ? [chosenYear] : sortedYears
                self.selectedYear = chosenYear
                self.rootView?.updateYears(self.availableYears, selected: chosenYear)

                let localPayload = try await store.engine.annualRecap(year: chosenYear)
                try Task.checkCancellation()

                // Concurrently fetch remote Macs if iCloud sync is enabled, and publish local payload in background
                var allPayloads: [AnnualRecapDevicePayload] = [localPayload]
                if store.cloud.enabled {
                    async let remotePayloads = store.cloud.fetchRemoteAnnualRecaps(year: chosenYear)
                    Task.detached(priority: .utility) {
                        await store.cloud.publishLocalAnnualRecap(localPayload)
                    }
                    let remotes = await remotePayloads
                    allPayloads.append(contentsOf: remotes)
                }
                try Task.checkCancellation()

                let chronicle = AnnualRecapChronicle.load(year: chosenYear)
                let merged = AnnualRecapReport.merge(payloads: allPayloads, year: chosenYear, chronicle: chronicle)

                self.report = merged
                self.isLoading = false
                self.loadError = nil
                self.cachedPosterImage = nil
                self.cachedPosterKey = nil
                self.renderCurrentState()
            } catch is CancellationError {
                return
            } catch {
                self.isLoading = false
                self.loadError = error.localizedDescription
                self.renderCurrentState()
            }
        }
    }

    // MARK: - Render Coordinator

    private func renderCurrentState() {
        guard let rootView else { return }
        let palette = RecapScenePalette.scene(currentChapter)
        rootView.setPalette(palette)
        rootView.updateYears(availableYears.isEmpty ? [selectedYear] : availableYears, selected: selectedYear)
        rootView.updateChrome(
            chapter: currentChapter,
            deviceCount: report?.deviceCount ?? 1,
            accent: palette.accent,
            showDock: report != nil && !isLoading && loadError == nil && report?.isEmpty == false
        )

        if isLoading {
            rootView.setStageContent(makeLoadingView(year: selectedYear))
            return
        }
        if let loadError {
            rootView.setStageContent(makeErrorView(message: loadError))
            return
        }
        guard let report else { return }
        if report.isEmpty {
            rootView.setStageContent(makeEmptyYearView(year: report.year))
            return
        }

        let sceneView: NSView = switch currentChapter {
        case 0: buildScene1(report: report, palette: palette)
        case 1: buildScene2(report: report, palette: palette)
        case 2: buildScene3(report: report, palette: palette)
        case 3: buildScene4(report: report, palette: palette)
        case 4: buildScene5(report: report, palette: palette)
        case 5: buildScene6(report: report, palette: palette)
        default: buildScene7(report: report, palette: palette)
        }
        rootView.setStageContent(sceneView)
    }

    // MARK: - Loading / Empty / Error States

    private func makeLoadingView(year: Int) -> NSView {
        let cell = RecapCellView(accent: RecapScenePalette.scene(0).accent, showsGlow: true)
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.startAnimation(nil)
        let title = makeLabel(RecapFormat.text("正在汇总 \(year) 年度账本…", "Building your \(year) Annual Recap…"), size: 15, weight: .semibold, color: RecapTheme.ink)
        let sub = makeLabel(RecapFormat.text("本地统计与多设备同步均在后台安全计算", "Computed privately from your local ledger"), size: 12, weight: .regular, color: RecapTheme.muted)
        let stack = NSStackView(views: [spinner, title, sub])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func makeEmptyYearView(year: Int) -> NSView {
        let cell = RecapCellView(accent: RecapScenePalette.scene(0).accent, showsGlow: true)
        let icon = RecapAppIconSpotlightView(accent: RecapScenePalette.scene(0).accent, size: 56)
        let title = makeLabel(RecapFormat.text("\(year) 年尚无用量记录", "No usage recorded for \(year)"), size: 18, weight: .bold, color: RecapTheme.ink)
        let sub = makeLabel(RecapFormat.text("切换顶部年份下拉菜单可回看其他归档年份。", "Use the year switcher above to explore another archived year."), size: 13, weight: .regular, color: RecapTheme.muted)
        let stack = NSStackView(views: [icon, title, sub])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func makeErrorView(message: String) -> NSView {
        let cell = RecapCellView(accent: RecapScenePalette.scene(0).accent, showsGlow: false)
        let title = makeLabel(RecapFormat.text("无法读取年度回顾", "Could Not Load Annual Recap"), size: 17, weight: .bold, color: RecapTheme.ink)
        let detail = makeWrappingLabel(message, size: 12.5, color: RecapTheme.muted)
        detail.alignment = .center
        let retry = RecapPillButton(RecapFormat.text("重试", "Retry")) { [weak self] in
            guard let self else { return }
            self.loadRecap(requestedYear: self.selectedYear)
        }
        retry.activeFill = RecapScenePalette.scene(0).accent
        retry.activeText = .white
        retry.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            retry.widthAnchor.constraint(equalToConstant: 96),
            retry.heightAnchor.constraint(equalToConstant: 32),
        ])
        let stack = NSStackView(views: [title, detail, retry])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
        return cell
    }

    // MARK: - Scene 1: Scale & Rhythm

    private func buildScene1(report: AnnualRecapReport, palette: RecapScenePalette) -> NSView {
        let zh = RecapFormat.isZh
        let accent = palette.accent

        // Col 1 Top: Total Tokens + Real AppIcon Spotlight
        let c1Top = RecapCellView(accent: accent, showsGlow: true)
        let dateRangeEyebrow: String = {
            if let maxD = report.dateMax {
                return zh ? "本机精确刻度 · 截至 \(RecapFormat.shortMonthDay(maxD))" : "EXACT LEDGER · THRU \(RecapFormat.shortMonthDay(maxD))"
            }
            return zh ? "本机精确刻度" : "EXACT LEDGER"
        }()
        let eyebrow1 = makeEyebrow(dateRangeEyebrow)
        let bigTok = makeMonoLabel(RecapFormat.tokens(report.totalTokens), size: 32, color: accent)
        let subTok = makeLabel(
            zh ? "活跃 \(report.activeDays) 天 · 日均 \(RecapFormat.tokens(report.dailyAvgTokens))"
               : "\(report.activeDays) active days · \(RecapFormat.tokens(report.dailyAvgTokens))/day",
            size: 12.5, weight: .regular, color: RecapTheme.muted
        )
        let exactTok = makeMonoLabel("\(RecapFormat.integer(report.totalTokens)) TOKENS", size: 10.5, color: RecapTheme.dim)
        let spotlight = RecapAppIconSpotlightView(accent: accent, size: 58)
        placeHeaderWithRightArt(in: c1Top, leftViews: [eyebrow1, bigTok, subTok, exactTok], art: spotlight, artSize: NSSize(width: 66, height: 66))

        // Col 1 Bottom: Monthly Volume Highlight Bars + 52-week Heatmap
        let c1Bot = RecapCellView(accent: accent)
        let peakMonth = report.months.max(by: { $0.tokens < $1.tokens })
        let peakMonthStr = peakMonth.map { RecapFormat.monthLabel($0.month) } ?? ""
        let mEyebrow = makeEyebrow(zh ? "12 个月爆发轨迹 · \(peakMonthStr)登顶" : "MONTHLY VOLUME · \(peakMonthStr.uppercased()) PEAK")
        let barItems = (1...12).map { m -> RecapHighlightBarsView.Item in
            let key = String(format: "%04d-%02d", report.year, m)
            let found = report.months.first(where: { $0.month == key })
            let tok = found?.tokens ?? 0
            return RecapHighlightBarsView.Item(label: "\(m)", value: Double(tok), formattedValue: RecapFormat.tokens(tok))
        }
        let barsView = RecapHighlightBarsView(items: barItems, accent: accent)
        let heatView = RecapMiniHeatmapView(year: report.year, dailyTokens: report.dailyTokens, accent: accent)
        layoutVerticalCell(in: c1Bot, top: mEyebrow, middle: barsView, bottom: heatView, bottomHeight: 54)

        // Col 2 Top: Longest Streak
        let c2Top = RecapCellView(accent: accent)
        let streakEyebrow = makeEyebrow(zh ? "最长连续活跃" : "LONGEST STREAK")
        let streakVal = makeMonoLabel(zh ? "\(report.longestStreak) 天" : "\(report.longestStreak) days", size: 24, color: RecapTheme.ink)
        let streakSpanText: String = {
            if let s = report.longestStreakStart, let e = report.longestStreakEnd {
                return "\(s) → \(e)"
            }
            return zh ? "持续交付的节奏" : "Steady shipping cadence"
        }()
        let streakSub = makeLabel(streakSpanText, size: 12, weight: .regular, color: RecapTheme.muted)
        layoutStackedCell(in: c2Top, views: [streakEyebrow, streakVal, streakSub])

        // Col 2 Middle: Center Poster
        let estNovels = max(1, Int(round(Double(report.totalOutput) / 100_000.0)))
        let estBooksK = Double(report.totalTokens) / 130_000.0 / 1000.0
        let poster = AnnualRecapCenterPosterView(
            palette: palette,
            year: report.year,
            kicker: zh ? "01 · 年度体量" : "01 · SCALE",
            title: zh ? "\(RecapFormat.tokens(report.totalTokens))次思考" : "\(RecapFormat.tokens(report.totalTokens, zh: false)) tokens deep.",
            subtitle: zh
                ? "\(report.activeDays) 个开机日，最长连跑 \(report.longestStreak) 天。约等于写出 \(estNovels) 本长篇小说。"
                : "\(report.activeDays) active days. A \(report.longestStreak)-day streak. Roughly \(estNovels) novels written."
        )

        // Col 2 Bottom: Busiest Weekday Keys
        let c2Bot = RecapCellView(accent: accent)
        let wdEyebrow = makeEyebrow(zh ? "最忙星期" : "BUSIEST WEEKDAY")
        let wdView = RecapWeekdayKeysView(weekdayTokens: report.weekdayTokens, accent: accent)
        layoutVerticalCell(in: c2Bot, top: wdEyebrow, middle: wdView, bottom: nil, bottomHeight: 0)

        // Col 3 Top: Human Scale
        let c3Top = RecapCellView(accent: accent)
        let scaleEyebrow = makeEyebrow(zh ? "体感换算" : "IN HUMAN SCALE")
        let scaleVal = makeMonoLabel(zh ? "\(estNovels) 本长篇小说" : "\(estNovels) novels", size: 22, color: RecapTheme.ink)
        let scaleSub = makeLabel(
            zh ? String(format: "吞吐上下文 ≈ %.1f 万本书", estBooksK / 10.0)
               : String(format: "Context ≈ %.0fK books", estBooksK),
            size: 12, weight: .regular, color: RecapTheme.muted
        )
        let booksArt = RecapTraitArtView(kind: .books, accent: accent, showsAura: false)
        placeHeaderWithRightArt(in: c3Top, leftViews: [scaleEyebrow, scaleVal, scaleSub], art: booksArt, artSize: NSSize(width: 44, height: 44))

        // Col 3 Middle: Top 3 Peak Days
        let c3Mid = RecapCellView(accent: accent)
        let peakEyebrow = makeEyebrow(zh ? "单日 Top 3" : "TOP 3 PEAK DAYS")
        let maxPeak = max(report.peakDays.first?.tokens ?? 1, 1)
        let peakEntries = report.peakDays.prefix(3).enumerated().map { idx, day in
            RecapRankListView.Entry(
                name: "\(RecapFormat.shortMonthDay(day.date)) · \(day.topModel ?? day.topClient ?? "")",
                valueText: RecapFormat.tokens(day.tokens),
                fraction: Double(day.tokens) / Double(maxPeak),
                dotColor: idx == 0 ? accent : NSColor.white.withAlphaComponent(0.32),
                highlightValue: idx == 0
            )
        }
        let peakList = RecapRankListView(entries: peakEntries)
        layoutVerticalCell(in: c3Mid, top: peakEyebrow, middle: peakList, bottom: nil, bottomHeight: 0)

        // Col 3 Bottom: Trait Stage
        let c3Bot = makeTraitCell(
            accent: accent,
            artKind: .infinity,
            title: zh ? "长跑型主机" : "The Daily Driver",
            subtitle: zh
                ? "连续 \(report.longestStreak) 天未曾断档，把 AI 编织进了日常工程节拍。"
                : "A \(report.longestStreak)-day streak turning AI into daily engineering muscle memory."
        )

        return RecapMonolithGridView(columns: [
            RecapColumnStackView([(c1Top, 0.34), (c1Bot, 0.66)]),
            RecapColumnStackView([(c2Top, 0.22), (poster, 0.50), (c2Bot, 0.28)]),
            RecapColumnStackView([(c3Top, 0.24), (c3Mid, 0.34), (c3Bot, 0.42)]),
        ])
    }

    // MARK: - Scene 2: The Clock & 5:00 AM

    private func buildScene2(report: AnnualRecapReport, palette: RecapScenePalette) -> NSView {
        let zh = RecapFormat.isZh
        let accent = palette.accent

        let peakHour = report.hourlyTokens.enumerated().max(by: { $0.element < $1.element })?.offset ?? 17
        let peakHumanHour = report.hourlyHumanStarts.enumerated().max(by: { $0.element < $1.element })?.offset ?? peakHour

        // Col 1 Top: Human at Keyboard Late Night (or Peak Hour fallback)
        let c1Top = RecapCellView(accent: accent, showsGlow: true)
        if let night = report.topHumanNights.first {
            let ey = makeEyebrow(zh ? "你在屏幕前盯着 · \(RecapFormat.shortMonthDay(night.date))" : "HUMAN AT KEYBOARD · \(RecapFormat.shortMonthDay(night.date))")
            let val = makeMonoLabel(RecapFormat.hourString(night.hour), size: 28, color: RecapTheme.cobaltLight)
            let sub = makeWrappingLabel(
                zh ? "亲手发起 \(night.turns) 轮主会话 · \(clientName(night.client)) · \(RecapFormat.tokens(night.tokens))。"
                   : "\(night.turns) hand-typed turns in \(clientName(night.client)) · \(RecapFormat.tokens(night.tokens)).",
                size: 12.5, color: RecapTheme.muted
            )
            layoutStackedCell(in: c1Top, views: [ey, val, sub])
        } else {
            let ey = makeEyebrow(zh ? "全天最活跃时段" : "PEAK ACTIVE HOUR")
            let val = makeMonoLabel(RecapFormat.hourString(peakHour), size: 28, color: RecapTheme.cobaltLight)
            let sub = makeWrappingLabel(
                zh ? "作息规律，深夜未留下重度加班记录。"
                   : "Clean daytime rhythm—no heavy late-night coding marathons logged.",
                size: 12.5, color: RecapTheme.muted
            )
            layoutStackedCell(in: c1Top, views: [ey, val, sub])
        }

        // Col 1 Bottom: Autonomous Solo Run (or Total Requests fallback)
        let c1Bot = RecapCellView(accent: accent)
        if let auto = report.topAutoRuns.first {
            let mins = max(1, Int(round(Double(auto.durationMs) / 60_000.0)))
            let ey = makeEyebrow(zh ? "你睡了，它还在干 · \(RecapFormat.shortMonthDay(auto.date))" : "AUTONOMOUS SOLO · \(RecapFormat.shortMonthDay(auto.date))")
            let val = makeMonoLabel("\(RecapFormat.hourString(auto.hour)) · \(mins)m", size: 26, color: RecapTheme.emerald)
            let sub = makeWrappingLabel(
                zh ? "\(auto.model ?? clientName(auto.client)) 无人值守跑了 \(mins) 分钟，完成 \(RecapFormat.integer(auto.toolCalls)) 次工具调用（\(RecapFormat.tokens(auto.tokens))）。"
                   : "\(auto.model ?? clientName(auto.client)) ran \(mins) min solo across \(RecapFormat.integer(auto.toolCalls)) tool calls (\(RecapFormat.tokens(auto.tokens))).",
                size: 12.5, color: RecapTheme.muted
            )
            layoutStackedCell(in: c1Bot, views: [ey, val, sub])
        } else {
            let ey = makeEyebrow(zh ? "深夜算力占比" : "LATE-NIGHT COMPUTE")
            let pct = report.totalTokens > 0 ? Double(report.lateNightTokens) / Double(report.totalTokens) * 100 : 0
            let val = makeMonoLabel(String(format: "%.1f%%", pct), size: 26, color: RecapTheme.emerald)
            let sub = makeWrappingLabel(
                zh ? "23:00–05:00 共消耗 \(RecapFormat.tokens(report.lateNightTokens))，其余全部在日间完成。"
                   : "\(RecapFormat.tokens(report.lateNightTokens)) between 11 PM and 5 AM.",
                size: 12.5, color: RecapTheme.muted
            )
            layoutStackedCell(in: c1Bot, views: [ey, val, sub])
        }

        // Col 2 Top: Recorded Agent Work Hours
        let c2Top = RecapCellView(accent: accent)
        let hrsEy = makeEyebrow(zh ? "Agent 累计工时" : "RECORDED AGENT TIME")
        let hrsVal = makeMonoLabel(
            report.hasAgentWorkTime ? String(format: "%.1f hrs", report.totalAgentHours) : RecapFormat.integer(report.totalRequests),
            size: 24, color: RecapTheme.ink
        )
        let hrsSubText: String = {
            if let peakDay = report.peakAgentDay {
                return zh ? "单日最高 \(RecapFormat.shortMonthDay(peakDay.date)) · \(String(format: "%.1fh", peakDay.hours))"
                          : "Peak day \(RecapFormat.shortMonthDay(peakDay.date)) · \(String(format: "%.1fh", peakDay.hours))"
            }
            return zh ? "全年累计请求次数" : "Total requests recorded"
        }()
        let hrsSub = makeLabel(hrsSubText, size: 12, weight: .regular, color: RecapTheme.muted)
        let clockArt = RecapTraitArtView(kind: .clockArc, accent: accent, showsAura: false)
        placeHeaderWithRightArt(in: c2Top, leftViews: [hrsEy, hrsVal, hrsSub], art: clockArt, artSize: NSSize(width: 44, height: 44))

        // Col 2 Middle: Center Poster
        let posterTitle = report.hasLateNightData
            ? (zh ? "\(peakHour) 点最忙，深夜还在敲" : "Peak at \(RecapFormat.hourString(peakHour)). Still up late.")
            : (zh ? "\(peakHour) 点是你的黄金主场" : "Peak flow at \(RecapFormat.hourString(peakHour)).")
        let posterSub = report.hasLateNightData
            ? (zh ? "凌晨时段仍贡献了 \(RecapFormat.tokens(report.lateNightTokens))，人歇着，终端亮着。"
                  : "\(RecapFormat.tokens(report.lateNightTokens)) burned after midnight—lid closed, terminal awake.")
            : (zh ? "全天算力集中在 \(RecapFormat.hourString(peakHour))，高效推进每一轮交付。"
                  : "Compute concentrated around \(RecapFormat.hourString(peakHour)) with crisp daily focus.")
        let poster = AnnualRecapCenterPosterView(
            palette: palette,
            year: report.year,
            kicker: zh ? "02 · 昼夜节律" : "02 · THE CLOCK",
            title: posterTitle,
            subtitle: posterSub
        )

        // Col 2 Bottom: Trait Stage
        let c2Bot = makeTraitCell(
            accent: accent,
            artKind: .moonTerminal,
            title: report.hasLateNightData ? (zh ? "守夜人" : "The Night Shift") : (zh ? "节拍掌舵者" : "The Clockwork"),
            subtitle: report.hasLateNightData
                ? (zh ? "人去睡了，终端还亮着。" : "You close the lid. The agent keeps working.")
                : (zh ? "张弛有度，把高密度产出留在清醒时刻。" : "Focused hours, sharp output, zero burnout.")
        )

        // Col 3: Full-height 24h Dot Matrix with Tokens / Human toggle
        let c3 = RecapCellView(accent: accent)
        let matrix = RecapDotMatrix24hView(
            hourlyTokens: report.hourlyTokens,
            hourlyHumanStarts: report.hourlyHumanStarts,
            accent: accent,
            mode: nightMode
        )
        let headerRow = TopView(frame: .zero)
        let matEy = makeEyebrow(zh ? "24 小时点阵图" : "24H DOT MATRIX")
        let tokBtn = RecapPillButton(zh ? "算力" : "Tokens", font: .systemFont(ofSize: 10.5, weight: .semibold)) { [weak self] in
            self?.nightMode = .tokens
            self?.renderCurrentState()
        }
        let humBtn = RecapPillButton(zh ? "人控发起" : "Human", font: .systemFont(ofSize: 10.5, weight: .semibold)) { [weak self] in
            self?.nightMode = .humanStarts
            self?.renderCurrentState()
        }
        if nightMode == .tokens {
            tokBtn.activeFill = RecapTheme.ink
            tokBtn.activeText = RecapTheme.frameBg
        } else {
            humBtn.activeFill = RecapTheme.ink
            humBtn.activeText = RecapTheme.frameBg
        }
        headerRow.addSubview(matEy)
        headerRow.addSubview(tokBtn)
        headerRow.addSubview(humBtn)
        matEy.translatesAutoresizingMaskIntoConstraints = false
        tokBtn.translatesAutoresizingMaskIntoConstraints = false
        humBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            matEy.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            matEy.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            humBtn.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            humBtn.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            humBtn.widthAnchor.constraint(equalToConstant: 64),
            humBtn.heightAnchor.constraint(equalToConstant: 22),
            tokBtn.trailingAnchor.constraint(equalTo: humBtn.leadingAnchor, constant: -4),
            tokBtn.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            tokBtn.widthAnchor.constraint(equalToConstant: 52),
            tokBtn.heightAnchor.constraint(equalToConstant: 22),
            headerRow.heightAnchor.constraint(equalToConstant: 24),
        ])

        let matNote = makeWrappingLabel(
            nightMode == .tokens
                ? (zh ? "\(RecapFormat.hourString(peakHour)) 是全天算力峰值；蓝底标出 00:00–05:59 深夜带。"
                      : "\(RecapFormat.hourString(peakHour)) leads total compute; blue band marks 00:00–05:59.")
                : (zh ? "\(RecapFormat.hourString(peakHumanHour)) 是你最常按下回车的小时；蓝底标出 00:00–05:59 深夜带。"
                      : "\(RecapFormat.hourString(peakHumanHour)) is your peak start hour; blue band marks 00:00–05:59."),
            size: 12, color: RecapTheme.muted
        )
        layoutVerticalCell(in: c3, top: headerRow, middle: matrix, bottom: matNote, bottomHeight: 38)

        return RecapMonolithGridView(columns: [
            RecapColumnStackView([(c1Top, 0.44), (c1Bot, 0.56)]),
            RecapColumnStackView([(c2Top, 0.22), (poster, 0.48), (c2Bot, 0.30)]),
            RecapColumnStackView([(c3, 1.0)]),
        ])
    }

    // MARK: - Scene 3: Arsenal & Crown

    private func buildScene3(report: AnnualRecapReport, palette: RecapScenePalette) -> NSView {
        let zh = RecapFormat.isZh
        let accent = palette.accent

        // Col 1 Top: #1 Model by Volume
        let c1Top = RecapCellView(accent: accent, showsGlow: true)
        let topModel = report.modelsByTokens.first
        let mEy = makeEyebrow(zh ? "年度用量王座" : "#1 MODEL BY VOLUME")
        let mVal = makeMonoLabel(topModel?.model ?? "—", size: 22, color: accent)
        let mSubText: String = {
            guard let top = topModel else { return zh ? "暂无模型记录" : "No models recorded" }
            let first = top.firstDate.map { RecapFormat.shortMonthDay($0) } ?? ""
            return zh
                ? "\(first.isEmpty ? "" : "\(first) 接入 · ")\(top.activeDays) 天跑出 \(RecapFormat.tokens(top.tokens))。"
                : "\(first.isEmpty ? "" : "Since \(first) · ")\(RecapFormat.tokens(top.tokens)) across \(top.activeDays)d."
        }()
        let mSub = makeWrappingLabel(mSubText, size: 12.5, color: RecapTheme.muted)
        layoutStackedCell(in: c1Top, views: [mEy, mVal, mSub])

        // Col 1 Bottom: Continuous Crown Ribbon
        let c1Bot = RecapCellView(accent: accent)
        let ribEy = makeEyebrow(zh ? "全年王座接力带" : "CONTINUOUS CROWN RIBBON")
        let ribbon = RecapCrownRibbonView(spans: report.crownSpans, totalMonths: max(1, report.months.count))
        let ribFoot = makeWrappingLabel(
            zh ? "全年共经历 \(report.crownSpans.count) 段月度模型王座更迭。"
               : "\(report.crownSpans.count) distinct monthly crown reigns across the year.",
            size: 12, color: RecapTheme.muted
        )
        layoutVerticalCell(in: c1Bot, top: ribEy, middle: ribbon, bottom: ribFoot, bottomHeight: 34)

        // Col 2 Top: Primary Workbench
        let c2Top = RecapCellView(accent: accent)
        let topClient = report.clients.first
        let clientShare = (report.totalTokens > 0 && topClient != nil)
            ? Int(round(Double(topClient!.tokens) / Double(report.totalTokens) * 100))
            : 0
        let clEy = makeEyebrow(zh ? "头号工作台" : "PRIMARY WORKBENCH")
        let clVal = makeMonoLabel("\(topClient.map { clientName($0.client) } ?? "—") \(clientShare)%", size: 22, color: RecapTheme.ink)
        let clSub = makeLabel(
            topClient.map { zh ? "活跃 \($0.activeDays) 天 · \(RecapFormat.tokens($0.tokens))" : "\($0.activeDays) active days · \(RecapFormat.tokens($0.tokens))" } ?? "",
            size: 12, weight: .regular, color: RecapTheme.muted
        )
        layoutStackedCell(in: c2Top, views: [clEy, clVal, clSub])

        // Col 2 Middle: Center Poster
        let poster = AnnualRecapCenterPosterView(
            palette: palette,
            year: report.year,
            kicker: zh ? "03 · 工具与王座" : "03 · ARSENAL",
            title: zh
                ? "\(report.clients.count) 个工作台，\(report.modelsByTokens.count) 个模型"
                : "\(report.clients.count) tools. \(report.modelsByTokens.count) models.",
            subtitle: zh
                ? "\(topModel?.model ?? "") 登顶年度用量榜首，全年见证 \(report.crownSpans.count) 次王座接力。"
                : "\(topModel?.model ?? "") led volume across \(report.crownSpans.count) crown transitions."
        )

        // Col 2 Bottom: Trait Stage
        let c2Bot = makeTraitCell(
            accent: accent,
            artKind: .switchGear,
            title: zh ? "切档快手" : "The Early Adopter",
            subtitle: zh ? "新模型刚上线，你的终端已经切好了。" : "Fresh model drops. Your config updates before lunch."
        )

        // Col 3 Top: Top Clients
        let c3Top = RecapCellView(accent: accent)
        let tcEy = makeEyebrow(zh ? "客户端排行" : "TOP CLIENTS")
        let clientEntries = report.clients.prefix(4).enumerated().map { idx, c in
            let share = report.totalTokens > 0 ? Double(c.tokens) / Double(report.totalTokens) : 0
            return RecapRankListView.Entry(
                name: clientName(c.client),
                valueText: "\(RecapFormat.tokens(c.tokens)) · \(Int(round(share * 100)))%",
                fraction: share,
                dotColor: idx == 0 ? accent : NSColor.white.withAlphaComponent(0.32),
                highlightValue: idx == 0
            )
        }
        layoutVerticalCell(in: c3Top, top: tcEy, middle: RecapRankListView(entries: clientEntries), bottom: nil, bottomHeight: 0)

        // Col 3 Bottom: Top 5 Models
        let c3Bot = RecapCellView(accent: accent)
        let tmEy = makeEyebrow(zh ? "模型用量 Top 5" : "TOP 5 MODELS")
        let maxModelTok = max(report.modelsByTokens.first?.tokens ?? 1, 1)
        let modelEntries = report.modelsByTokens.prefix(5).enumerated().map { idx, m in
            RecapRankListView.Entry(
                name: m.model,
                valueText: RecapFormat.tokens(m.tokens),
                fraction: Double(m.tokens) / Double(maxModelTok),
                dotColor: RecapTheme.modelColor(for: m.model, index: idx),
                highlightValue: idx == 0
            )
        }
        layoutVerticalCell(in: c3Bot, top: tmEy, middle: RecapRankListView(entries: modelEntries), bottom: nil, bottomHeight: 0)

        return RecapMonolithGridView(columns: [
            RecapColumnStackView([(c1Top, 0.38), (c1Bot, 0.62)]),
            RecapColumnStackView([(c2Top, 0.22), (poster, 0.48), (c2Bot, 0.30)]),
            RecapColumnStackView([(c3Top, 0.44), (c3Bot, 0.56)]),
        ])
    }

    // MARK: - Scene 4: Workflow, Effort & Subagents

    private func buildScene4(report: AnnualRecapReport, palette: RecapScenePalette) -> NSView {
        let zh = RecapFormat.isZh
        let accent = palette.accent

        // Col 1 Top: Reasoning Effort Evolution (graceful degradation if no effort data)
        let c1Top = RecapCellView(accent: accent, showsGlow: true)
        if report.hasEffortData {
            let ey = makeEyebrow(zh ? "思考强度跃迁" : "REASONING EFFORT")
            let effortBars = RecapEffortBarsView(months: report.months)
            let highTotal = (report.effortCounts["high"] ?? 0) + (report.effortCounts["xhigh"] ?? 0) + (report.effortCounts["max"] ?? 0) + (report.effortCounts["ultra"] ?? 0)
            let allEff = max(1, report.effortCounts.values.reduce(0, +))
            let pct = Int(round(Double(highTotal) / Double(allEff) * 100))
            let foot = makeLabel(
                zh ? "高档位深度思考占 \(pct)%（共 \(RecapFormat.integer(allEff)) 轮记录）"
                   : "High+ reasoning tiers made up \(pct)% of \(RecapFormat.integer(allEff)) turns",
                size: 11.5, weight: .regular, color: RecapTheme.muted
            )
            layoutVerticalCell(in: c1Top, top: ey, middle: effortBars, bottom: foot, bottomHeight: 22)
        } else {
            let ey = makeEyebrow(zh ? "推理思考规模" : "REASONING VOLUME")
            let val = makeMonoLabel(RecapFormat.tokens(report.totalReasoning), size: 26, color: accent)
            let sub = makeWrappingLabel(
                zh ? "年内累计记录推理思考 Token 总量。"
                   : "Total reasoning tokens logged across the year.",
                size: 12.5, color: RecapTheme.muted
            )
            layoutStackedCell(in: c1Top, views: [ey, val, sub])
        }

        // Col 1 Bottom: Fast / Epic Turn
        let c1Bot = RecapCellView(accent: accent)
        let fastTokens = report.speedTokens["fast"] ?? 0
        let boltArt = RecapTraitArtView(kind: .bolt, accent: accent, showsAura: false)
        if let epic = report.topAutoRuns.first {
            let mins = max(1, Int(round(Double(epic.durationMs) / 60_000.0)))
            let ey = makeEyebrow(zh ? "⚡ 单轮最高纪录" : "⚡ EPIC TURN RECORD")
            let val = makeMonoLabel(zh ? "\(RecapFormat.integer(epic.toolCalls)) 次工具" : "\(RecapFormat.integer(epic.toolCalls)) tools", size: 22, color: accent)
            let sub = makeWrappingLabel(
                zh ? "\(RecapFormat.shortMonthDay(epic.date)) · \(mins) 分钟一口气跑完。\(fastTokens > 0 ? "Fast 累计 \(RecapFormat.tokens(fastTokens))。" : "")"
                   : "\(RecapFormat.shortMonthDay(epic.date)) · \(mins)m unbroken.\(fastTokens > 0 ? " \(RecapFormat.tokens(fastTokens)) Fast tokens." : "")",
                size: 12, color: RecapTheme.muted
            )
            placeHeaderWithRightArt(in: c1Bot, leftViews: [ey, val, sub], art: boltArt, artSize: NSSize(width: 44, height: 44))
        } else {
            let ey = makeEyebrow(zh ? "⚡ 极速与工具调用" : "⚡ SPEED & TOOL CALLS")
            let val = makeMonoLabel(
                report.totalToolCalls > 0 ? RecapFormat.integer(report.totalToolCalls) : RecapFormat.tokens(fastTokens),
                size: 24, color: accent
            )
            let sub = makeLabel(
                report.totalToolCalls > 0
                    ? (zh ? "全年累计工具调用次数" : "Total tool calls executed")
                    : (zh ? "Fast 极速模式累计吞吐" : "Total Fast mode tokens"),
                size: 12, weight: .regular, color: RecapTheme.muted
            )
            placeHeaderWithRightArt(in: c1Bot, leftViews: [ey, val, sub], art: boltArt, artSize: NSSize(width: 44, height: 44))
        }

        // Col 2 Top: Turn Depth
        let c2Top = RecapCellView(accent: accent)
        let avgTools = report.totalTurns > 0 ? Double(report.totalToolCalls) / Double(report.totalTurns) : 0
        let tdEy = makeEyebrow(zh ? "单轮协作密度" : "TURN DENSITY")
        let tdVal = makeMonoLabel(
            report.totalTurns > 0 ? String(format: "%.1f", avgTools) : RecapFormat.integer(report.totalRequests),
            size: 24, color: RecapTheme.ink
        )
        let tdSub = makeLabel(
            report.totalTurns > 0
                ? (zh ? "平均每轮工具调用 · 共 \(RecapFormat.integer(report.totalTurns)) 轮" : "Avg tool calls / turn · \(RecapFormat.integer(report.totalTurns)) turns")
                : (zh ? "全年累计 API 请求" : "Total API requests"),
            size: 12, weight: .regular, color: RecapTheme.muted
        )
        layoutStackedCell(in: c2Top, views: [tdEy, tdVal, tdSub])

        // Col 2 Middle: Center Poster
        let poster = AnnualRecapCenterPosterView(
            palette: palette,
            year: report.year,
            kicker: zh ? "04 · 编排与深度" : "04 · WORKFLOW",
            title: report.hasSubagents
                ? (zh ? "拉满思考，放手派队" : "Think heavy. Delegate wide.")
                : (zh ? "深度思考，精准推进" : "Think deep. Ship clean."),
            subtitle: report.hasSubagents
                ? (zh ? "全年拉起 \(RecapFormat.integer(report.subagents.total)) 个子代理并行拆活，单轮最高调用密集推进。"
                      : "\(RecapFormat.integer(report.subagents.total)) subagents fanned out across parallel coding tasks.")
                : (zh ? "累计 \(RecapFormat.integer(report.totalRequests)) 次请求，用高密度推理稳步交付。"
                      : "\(RecapFormat.integer(report.totalRequests)) requests powering steady engineering output.")
        )

        // Col 2 Bottom: Trait Stage
        let c2Bot = makeTraitCell(
            accent: accent,
            artKind: .squadTopology,
            title: report.hasSubagents ? (zh ? "小队指挥官" : "The Orchestrator") : (zh ? "精锐工匠" : "The Craftsperson"),
            subtitle: report.hasSubagents
                ? (zh ? "一条指令下去，多个分身同时开工。" : "One prompt in. A whole crew fans out.")
                : (zh ? "每一次对话都直击要害。" : "Every turn sharp, intentional, and decisive.")
        )

        // Col 3: Subagent Fleet + Monthly Spawns (gracefully degrades if no subagents)
        let c3Top = RecapCellView(accent: accent)
        let c3Bot = RecapCellView(accent: accent)
        if report.hasSubagents {
            let subEy = makeEyebrow(zh ? "子代理军团" : "SUBAGENT FLEET")
            let subVal = makeMonoLabel(RecapFormat.integer(report.subagents.total), size: 32, color: accent)
            let subBreak = makeLabel(
                "Codex \(report.subagents.codexTotal) · Antigravity \(report.subagents.antigravityTotal) · Claude \(report.subagents.claudeTotal)",
                size: 11.5, weight: .regular, color: RecapTheme.muted
            )
            layoutStackedCell(in: c3Top, views: [subEy, subVal, subBreak])

            let spEy = makeEyebrow(zh ? "月度子代理启动趋势" : "MONTHLY SPAWNS")
            let activeSubMonths = report.months.filter { $0.totalSubagents > 0 }
            let displayMonths = activeSubMonths.isEmpty ? report.months.suffix(6) : ArraySlice(activeSubMonths.suffix(6))
            let spItems = displayMonths.map { m in
                RecapHighlightBarsView.Item(
                    label: "\(RecapFormat.monthNumber(m.month))M",
                    value: Double(m.totalSubagents),
                    formattedValue: "\(m.totalSubagents)"
                )
            }
            let spChart = RecapHighlightBarsView(items: spItems, accent: accent)
            let topNames = (Array(report.subagents.codexTopNames.keys) + Array(report.subagents.antigravityTopNames.keys))
                .prefix(4)
                .joined(separator: " · ")
            let namesLbl = makeLabel(topNames.isEmpty ? (zh ? "多代理协同记录" : "Multi-agent orchestration") : topNames, size: 11, weight: .regular, color: RecapTheme.dim)
            layoutVerticalCell(in: c3Bot, top: spEy, middle: spChart, bottom: namesLbl, bottomHeight: 20)
        } else {
            let reqEy = makeEyebrow(zh ? "Token 结构" : "TOKEN ANATOMY")
            let outVal = makeMonoLabel(RecapFormat.tokens(report.totalOutput), size: 28, color: accent)
            let outSub = makeLabel(
                zh ? "净输出 Token · 输入 \(RecapFormat.tokens(report.totalInput))"
                   : "Output tokens · Input \(RecapFormat.tokens(report.totalInput))",
                size: 12, weight: .regular, color: RecapTheme.muted
            )
            layoutStackedCell(in: c3Top, views: [reqEy, outVal, outSub])

            let moEy = makeEyebrow(zh ? "月度费用趋势" : "MONTHLY SPEND")
            let moItems = report.months.suffix(6).map { m in
                RecapHighlightBarsView.Item(
                    label: "\(RecapFormat.monthNumber(m.month))M",
                    value: m.costUsd,
                    formattedValue: RecapFormat.usd(m.costUsd)
                )
            }
            let moChart = RecapHighlightBarsView(items: moItems, accent: accent)
            layoutVerticalCell(in: c3Bot, top: moEy, middle: moChart, bottom: nil, bottomHeight: 0)
        }

        return RecapMonolithGridView(columns: [
            RecapColumnStackView([(c1Top, 0.56), (c1Bot, 0.44)]),
            RecapColumnStackView([(c2Top, 0.22), (poster, 0.48), (c2Bot, 0.30)]),
            RecapColumnStackView([(c3Top, 0.34), (c3Bot, 0.66)]),
        ])
    }

    // MARK: - Scene 5: The Ledger & Unified Cache

    private func buildScene5(report: AnnualRecapReport, palette: RecapScenePalette) -> NSView {
        let zh = RecapFormat.isZh
        let accent = palette.accent

        // Col 1: Full-height Unified Cache Ring + Frameless Deduction Bars (no receipt box!)
        let c1 = RecapCellView(accent: accent, showsGlow: true)
        let cacheEy = makeEyebrow(zh ? "Prompt Cache 命中与账单削减" : "PROMPT CACHE & COST REDUCTION")
        let cacheView = RecapCacheRingView(
            hitRate: report.cacheHitRate,
            uncachedUsd: report.uncachedEstimatedCostUsd,
            cachedUsd: report.totalCostUsd,
            savedUsd: report.cacheSavingsUsd,
            savedRate: report.cacheSavingsRate,
            totalCacheRead: report.totalCacheRead,
            hasCacheSavings: report.hasCacheSavings,
            accent: accent
        )
        layoutVerticalCell(in: c1, top: cacheEy, middle: cacheView, bottom: nil, bottomHeight: 0)

        // Col 2 Top: API-Equivalent Estimate
        let c2Top = RecapCellView(accent: accent)
        let covPct = Int(round(report.pricedCoverageRate * 100))
        let costEy = makeEyebrow(zh ? "年度 API 等价估算" : "API-EQUIVALENT ESTIMATE")
        let costVal = makeMonoLabel(RecapFormat.usd(report.totalCostUsd), size: 26, color: accent)
        let costSub = makeLabel(
            zh ? "\(covPct)% 计价覆盖 · 实际以订阅账单为准。" : "\(covPct)% priced · Actual spend follows bills.",
            size: 11.5, weight: .regular, color: RecapTheme.muted
        )
        let coinArt = RecapTraitArtView(kind: .ledgerCoin, accent: accent, showsAura: false)
        placeHeaderWithRightArt(in: c2Top, leftViews: [costEy, costVal, costSub], art: coinArt, artSize: NSSize(width: 44, height: 44))

        // Col 2 Middle: Center Poster
        let poster = AnnualRecapCenterPosterView(
            palette: palette,
            year: report.year,
            kicker: zh ? "05 · 算力账本" : "05 · THE LEDGER",
            title: report.hasCacheSavings
                ? (zh ? "等价 \(RecapFormat.usd(report.totalCostUsd))，缓存省下 \(String(format: "%.1f%%", report.cacheSavingsRate * 100))"
                      : "\(RecapFormat.usd(report.totalCostUsd)) billed. \(String(format: "%.1f%%", report.cacheSavingsRate * 100)) saved.")
                : (zh ? "等价 \(RecapFormat.usd(report.totalCostUsd)) 算力刻度"
                      : "\(RecapFormat.usd(report.totalCostUsd)) API-equivalent."),
            subtitle: report.hasCacheSavings
                ? (zh ? "若无 Prompt Cache，这张账单原本高达 \(RecapFormat.usd(report.uncachedEstimatedCostUsd))。"
                      : "Without prompt cache, the standard-rate bill would have reached \(RecapFormat.usd(report.uncachedEstimatedCostUsd)).")
                : (zh ? "上下文缓存命中率达 \(String(format: "%.1f%%", report.cacheHitRate * 100))，每一轮都在复利。"
                      : "Prompt cache hit rate reached \(String(format: "%.1f%%", report.cacheHitRate * 100)) across the year.")
        )

        // Col 2 Bottom: Trait Stage
        let c2Bot = makeTraitCell(
            accent: accent,
            artKind: .vaultShield,
            title: zh ? "缓存精算师" : "The Cache Whisperer",
            subtitle: zh
                ? "\(String(format: "%.1f%%", report.cacheHitRate * 100)) 的上下文都在复用，账单直接砍掉一截。"
                : "\(String(format: "%.1f%%", report.cacheHitRate * 100)) cache hits turning long sessions into compounding leverage."
        )

        // Col 3 Top: Top 2 Cost Spread Comparison
        let c3Top = RecapCellView(accent: accent)
        let spreadEy = makeEyebrow(zh ? "模型成本对决" : "COST SPREAD")
        let top2 = Array(report.modelsByCost.prefix(2))
        let maxTop2Cost = max(top2.first?.costUsd ?? 1, 0.01)
        let spreadEntries = top2.enumerated().map { idx, m in
            RecapRankListView.Entry(
                name: m.model,
                valueText: "\(RecapFormat.tokens(m.tokens)) · \(RecapFormat.usd(m.costUsd))",
                fraction: m.costUsd / maxTop2Cost,
                dotColor: idx == 0 ? RecapTheme.violet : accent,
                highlightValue: idx == 1
            )
        }
        layoutVerticalCell(in: c3Top, top: spreadEy, middle: RecapRankListView(entries: spreadEntries), bottom: nil, bottomHeight: 0)

        // Col 3 Bottom: Top 5 by Spend
        let c3Bot = RecapCellView(accent: accent)
        let spendEy = makeEyebrow(zh ? "等价费用 Top 5" : "TOP 5 BY SPEND")
        let maxSpend = max(report.modelsByCost.first?.costUsd ?? 1, 0.01)
        let spendEntries = report.modelsByCost.prefix(5).enumerated().map { idx, m in
            let rate = m.tokens > 0 ? m.costUsd / (Double(m.tokens) / 1_000_000.0) : 0
            return RecapRankListView.Entry(
                name: m.model,
                valueText: "\(RecapFormat.usd(m.costUsd)) · \(String(format: "$%.2f/M", rate))",
                fraction: m.costUsd / maxSpend,
                dotColor: idx == 0 ? accent : NSColor.white.withAlphaComponent(0.28),
                highlightValue: idx == 0
            )
        }
        layoutVerticalCell(in: c3Bot, top: spendEy, middle: RecapRankListView(entries: spendEntries), bottom: nil, bottomHeight: 0)

        return RecapMonolithGridView(columns: [
            RecapColumnStackView([(c1, 1.0)]),
            RecapColumnStackView([(c2Top, 0.22), (poster, 0.48), (c2Bot, 0.30)]),
            RecapColumnStackView([(c3Top, 0.34), (c3Bot, 0.66)]),
        ])
    }

    // MARK: - Scene 6: Dual-Track Chronicle Timeline

    private func buildScene6(report: AnnualRecapReport, palette: RecapScenePalette) -> NSView {
        let zh = RecapFormat.isZh
        let accent = palette.accent
        let container = RecapCellView(accent: accent)

        let header = TopView(frame: .zero)
        let kicker = makeEyebrow(zh ? "06 · \(report.year) 编年史" : "06 · \(report.year) CHRONICLE", color: accent)
        let titleText: String = {
            if let c = report.chronicle {
                return zh ? c.titleZh : c.titleEn
            }
            return zh ? "\(report.year) 你的算力里程碑" : "Your \(report.year) Milestones"
        }()
        let title = makeLabel(titleText, size: 26, weight: .bold, color: RecapTheme.ink)
        let quote = makeWrappingLabel(
            zh ? "「一个人的命运啊，当然要靠自我奋斗，但是也要考虑到历史的进程。」"
               : "“Personal craft matters—and so does the course of history.”",
            size: 12.5, color: RecapTheme.muted
        )
        let quoteBar = NSView()
        quoteBar.wantsLayer = true
        quoteBar.layer?.backgroundColor = accent.cgColor

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = RecapTheme.hairlineHi.cgColor

        for v in [kicker, title, quoteBar, quote, divider] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(v)
        }
        NSLayoutConstraint.activate([
            kicker.topAnchor.constraint(equalTo: header.topAnchor),
            kicker.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            title.topAnchor.constraint(equalTo: kicker.bottomAnchor, constant: 4),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            quote.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            quote.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -14),
            quote.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            quoteBar.trailingAnchor.constraint(equalTo: quote.leadingAnchor, constant: -10),
            quoteBar.topAnchor.constraint(equalTo: quote.topAnchor, constant: 2),
            quoteBar.bottomAnchor.constraint(equalTo: quote.bottomAnchor, constant: -2),
            quoteBar.widthAnchor.constraint(equalToConstant: 2),
            divider.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            header.heightAnchor.constraint(equalToConstant: 66),
        ])

        let timeline = RecapChronicleTimelineView(report: report, accent: accent)
        timeline.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UI.scroll(timeline)
        scroll.hasVerticalScroller = true
        timeline.heightAnchor.constraint(equalToConstant: timeline.preferredHeight).isActive = true

        header.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(header)
        container.addSubview(scroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.topAnchor, constant: 22),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -18),
        ])
        return container
    }

    // MARK: - Scene 7: Summary & Dual-Ratio Poster Export

    private func buildScene7(report: AnnualRecapReport, palette: RecapScenePalette) -> NSView {
        let zh = RecapFormat.isZh
        let accent = palette.accent

        // Left Stage: Ratio Switcher + Live Poster Preview + Export / Share Buttons
        let leftStage = TopView(frame: .zero)
        leftStage.wantsLayer = true
        leftStage.layer?.backgroundColor = RecapTheme.outerBg.cgColor

        let btn169 = RecapPillButton(zh ? "桌面横版 16:9" : "Desktop 16:9") { [weak self] in
            self?.posterRatio = .landscape16x9
            self?.renderCurrentState()
        }
        let btn916 = RecapPillButton(zh ? "手机竖版 9:16" : "iOS Story 9:16") { [weak self] in
            self?.posterRatio = .portrait9x16
            self?.renderCurrentState()
        }
        if posterRatio == .landscape16x9 {
            btn169.activeFill = RecapTheme.ink
            btn169.activeText = RecapTheme.frameBg
        } else {
            btn916.activeFill = RecapTheme.ink
            btn916.activeText = RecapTheme.frameBg
        }

        let exportBtn = RecapPillButton(zh ? "导出高清 PNG" : "Export HD PNG") { [weak self] in
            guard let self, let report = self.report else { return }
            AnnualRecapPosterExporter.savePNG(report: report, ratio: self.posterRatio, from: self.window)
        }
        exportBtn.activeFill = accent
        exportBtn.activeText = .white

        let shareBtn = RecapPillButton(zh ? "分享" : "Share") { [weak self] in
            guard let self, let report = self.report, let sender = self.window?.contentView else { return }
            AnnualRecapPosterExporter.sharePNG(report: report, ratio: self.posterRatio, relativeTo: sender)
        }
        shareBtn.invoke = { [weak self, weak shareBtn] in
            guard let self, let report = self.report, let anchor = shareBtn else { return }
            AnnualRecapPosterExporter.sharePNG(report: report, ratio: self.posterRatio, relativeTo: anchor)
        }

        let cacheKey = "\(report.year)-\(posterRatio.rawValue)-\(Localization.identifier)-\(report.totalTokens)"
        if cachedPosterKey != cacheKey || cachedPosterImage == nil {
            cachedPosterImage = AnnualRecapPosterExporter.renderImage(report: report, ratio: posterRatio)
            cachedPosterKey = cacheKey
        }
        let preview = NSImageView()
        preview.image = cachedPosterImage
        preview.imageScaling = .scaleProportionallyDown
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 10
        preview.layer?.masksToBounds = true

        for v in [btn169, btn916, shareBtn, exportBtn, preview] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            leftStage.addSubview(v)
        }
        NSLayoutConstraint.activate([
            btn169.topAnchor.constraint(equalTo: leftStage.topAnchor, constant: 18),
            btn169.leadingAnchor.constraint(equalTo: leftStage.leadingAnchor, constant: 20),
            btn169.widthAnchor.constraint(equalToConstant: 112),
            btn169.heightAnchor.constraint(equalToConstant: 28),

            btn916.topAnchor.constraint(equalTo: btn169.topAnchor),
            btn916.leadingAnchor.constraint(equalTo: btn169.trailingAnchor, constant: 8),
            btn916.widthAnchor.constraint(equalToConstant: 112),
            btn916.heightAnchor.constraint(equalToConstant: 28),

            exportBtn.topAnchor.constraint(equalTo: btn169.topAnchor),
            exportBtn.trailingAnchor.constraint(equalTo: leftStage.trailingAnchor, constant: -20),
            exportBtn.widthAnchor.constraint(equalToConstant: 118),
            exportBtn.heightAnchor.constraint(equalToConstant: 28),

            shareBtn.topAnchor.constraint(equalTo: btn169.topAnchor),
            shareBtn.trailingAnchor.constraint(equalTo: exportBtn.leadingAnchor, constant: -8),
            shareBtn.widthAnchor.constraint(equalToConstant: 68),
            shareBtn.heightAnchor.constraint(equalToConstant: 28),

            preview.topAnchor.constraint(equalTo: btn169.bottomAnchor, constant: 16),
            preview.leadingAnchor.constraint(equalTo: leftStage.leadingAnchor, constant: 20),
            preview.trailingAnchor.constraint(equalTo: leftStage.trailingAnchor, constant: -20),
            preview.bottomAnchor.constraint(equalTo: leftStage.bottomAnchor, constant: -20),
        ])

        // Right Column: Center Poster + Ultimate Persona Card
        let poster = AnnualRecapCenterPosterView(
            palette: palette,
            year: report.year,
            kicker: zh ? "07 · \(report.year) 总结" : "07 · \(report.year) SUMMARY",
            title: zh ? "你的 \(report.year) 算力名片" : "Your \(report.year) in Tokens",
            subtitle: zh
                ? "\(RecapFormat.tokens(report.totalTokens)) · \(report.activeDays) 天 · \(RecapFormat.usd(report.totalCostUsd)) 等价算力"
                : "\(RecapFormat.tokens(report.totalTokens, zh: false)) · \(report.activeDays) days · \(RecapFormat.usd(report.totalCostUsd)) equiv."
        )

        let personaCell = RecapCellView(accent: accent, showsGlow: true)
        let pEy = makeEyebrow(zh ? "\(report.year) 终极人格" : "\(report.year) PERSONA")
        let pTitle = makeLabel(zh ? report.persona.titleZh : report.persona.titleEn, size: 22, weight: .bold, color: accent)
        let pSub = makeWrappingLabel(zh ? report.persona.subtitleZh : report.persona.subtitleEn, size: 12.5, color: RecapTheme.muted)
        let iconSpot = RecapAppIconSpotlightView(accent: accent, size: 46)

        let replayBtn = RecapPillButton(zh ? "重播第 1 幕" : "Replay from 01") { [weak self] in
            self?.goToChapter(0)
        }
        let scopeText: String = {
            let range = (report.dateMin != nil && report.dateMax != nil) ? "\(report.dateMin!) – \(report.dateMax!)" : "\(report.year)"
            let devices = report.deviceCount > 1
                ? (zh ? "已合并 \(report.deviceCount) 台 Mac" : "Merged \(report.deviceCount) Macs")
                : (zh ? "本地计算" : "Computed locally")
            return zh ? "统计范围：\(range)（\(devices)）。" : "Scope: \(range) (\(devices))."
        }()
        let foot = makeWrappingLabel(scopeText, size: 11, color: RecapTheme.dim)

        for v in [pEy, pTitle, pSub, iconSpot, replayBtn, foot] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            personaCell.addSubview(v)
        }
        NSLayoutConstraint.activate([
            iconSpot.topAnchor.constraint(equalTo: personaCell.topAnchor, constant: 18),
            iconSpot.trailingAnchor.constraint(equalTo: personaCell.trailingAnchor, constant: -18),
            iconSpot.widthAnchor.constraint(equalToConstant: 54),
            iconSpot.heightAnchor.constraint(equalToConstant: 54),

            pEy.topAnchor.constraint(equalTo: personaCell.topAnchor, constant: 18),
            pEy.leadingAnchor.constraint(equalTo: personaCell.leadingAnchor, constant: 20),
            pEy.trailingAnchor.constraint(lessThanOrEqualTo: iconSpot.leadingAnchor, constant: -10),

            pTitle.topAnchor.constraint(equalTo: pEy.bottomAnchor, constant: 4),
            pTitle.leadingAnchor.constraint(equalTo: pEy.leadingAnchor),
            pTitle.trailingAnchor.constraint(lessThanOrEqualTo: iconSpot.leadingAnchor, constant: -10),

            pSub.topAnchor.constraint(equalTo: pTitle.bottomAnchor, constant: 6),
            pSub.leadingAnchor.constraint(equalTo: pEy.leadingAnchor),
            pSub.trailingAnchor.constraint(equalTo: personaCell.trailingAnchor, constant: -20),

            replayBtn.topAnchor.constraint(equalTo: pSub.bottomAnchor, constant: 14),
            replayBtn.leadingAnchor.constraint(equalTo: pEy.leadingAnchor),
            replayBtn.widthAnchor.constraint(equalToConstant: 114),
            replayBtn.heightAnchor.constraint(equalToConstant: 28),

            foot.leadingAnchor.constraint(equalTo: pEy.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: personaCell.trailingAnchor, constant: -20),
            foot.bottomAnchor.constraint(equalTo: personaCell.bottomAnchor, constant: -16),
        ])

        return RecapMonolithGridView(
            columns: [leftStage, RecapColumnStackView([(poster, 0.50), (personaCell, 0.50)])],
            weights: [1.45, 0.85]
        )
    }

    // MARK: - Cell Layout Helpers

    private func makeEyebrow(_ text: String, color: NSColor = RecapTheme.dim) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = DisplayNumberFont.native(size: 10)
        lbl.textColor = color
        lbl.lineBreakMode = .byTruncatingTail
        return lbl
    }

    private func makeMonoLabel(_ text: String, size: CGFloat, color: NSColor) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = DisplayNumberFont.native(size: size)
        lbl.textColor = color
        lbl.lineBreakMode = .byTruncatingTail
        return lbl
    }

    private func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = .systemFont(ofSize: size, weight: weight)
        lbl.textColor = color
        lbl.lineBreakMode = .byTruncatingTail
        return lbl
    }

    private func makeWrappingLabel(_ text: String, size: CGFloat, color: NSColor) -> NSTextField {
        let lbl = NSTextField(wrappingLabelWithString: text)
        lbl.font = .systemFont(ofSize: size, weight: .regular)
        lbl.textColor = color
        lbl.maximumNumberOfLines = 4
        return lbl
    }

    private func layoutStackedCell(in cell: NSView, views: [NSView]) {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: cell.bottomAnchor, constant: -14),
        ])
    }

    private func placeHeaderWithRightArt(in cell: NSView, leftViews: [NSView], art: NSView, artSize: NSSize) {
        let stack = NSStackView(views: leftViews)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        art.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        cell.addSubview(art)
        NSLayoutConstraint.activate([
            art.topAnchor.constraint(equalTo: cell.topAnchor, constant: 16),
            art.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -18),
            art.widthAnchor.constraint(equalToConstant: artSize.width),
            art.heightAnchor.constraint(equalToConstant: artSize.height),
            stack.topAnchor.constraint(equalTo: cell.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: art.leadingAnchor, constant: -10),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: cell.bottomAnchor, constant: -14),
        ])
    }

    private func layoutVerticalCell(in cell: NSView, top: NSView, middle: NSView, bottom: NSView?, bottomHeight: CGFloat) {
        top.translatesAutoresizingMaskIntoConstraints = false
        middle.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(top)
        cell.addSubview(middle)

        var constraints = [
            top.topAnchor.constraint(equalTo: cell.topAnchor, constant: 16),
            top.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            top.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -20),
            middle.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            middle.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            middle.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -20),
        ]
        if let bottom {
            bottom.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(bottom)
            constraints += [
                bottom.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
                bottom.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -20),
                bottom.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -14),
                bottom.heightAnchor.constraint(equalToConstant: bottomHeight),
                middle.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),
            ]
        } else {
            constraints.append(middle.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -14))
        }
        NSLayoutConstraint.activate(constraints)
    }

    private func makeTraitCell(accent: NSColor, artKind: RecapTraitArtView.Kind, title: String, subtitle: String) -> NSView {
        let cell = RecapCellView(accent: accent, showsGlow: true)
        let art = RecapTraitArtView(kind: artKind, accent: accent, showsAura: true)
        let ey = makeEyebrow(RecapFormat.text("性格标签", "TRAIT"))
        let titleLbl = makeLabel(title, size: 19, weight: .bold, color: accent)
        let subLbl = makeWrappingLabel(subtitle, size: 12, color: RecapTheme.muted)
        let textStack = NSStackView(views: [ey, titleLbl, subLbl])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3

        art.translatesAutoresizingMaskIntoConstraints = false
        textStack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(art)
        cell.addSubview(textStack)
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            textStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -20),
            textStack.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -14),
            art.topAnchor.constraint(equalTo: cell.topAnchor, constant: 8),
            art.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            art.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -20),
            art.bottomAnchor.constraint(equalTo: textStack.topAnchor, constant: -4),
        ])
        return cell
    }
}

// MARK: - Root Container View (Backdrop + Top Floating Chrome + Monolith Frame + Bottom Dock)

@MainActor
private final class AnnualRecapRootView: TopView {
    private let backdrop = AnnualRecapPrismBackdropView()
    private let topBar = TopView(frame: .zero)
    private let appIcon = NSImageView()
    private let brandLabel = NSTextField(labelWithString: "Tokenory")
    private let yearPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let deviceBadge = NSTextField(labelWithString: "")
    private let chapterLabel = NSTextField(labelWithString: "01 / 07")

    private let monolithShell = TopView(frame: .zero)
    private let dock: RecapDockView

    private let onSelectYear: (Int) -> Void
    private var currentStage: NSView?
    private var years: [Int] = []

    var stageIsEmpty: Bool { currentStage == nil }

    init(
        onSelectYear: @escaping (Int) -> Void,
        onSelectChapter: @escaping (Int) -> Void,
        onPrev: @escaping () -> Void,
        onNext: @escaping () -> Void
    ) {
        self.onSelectYear = onSelectYear
        self.dock = RecapDockView(onPrev: onPrev, onNext: onNext)
        super.init(frame: .zero)
        wantsLayer = true
        dock.onSelect = onSelectChapter

        addSubview(backdrop)

        // Top floating pill chrome
        topBar.wantsLayer = true
        topBar.layer?.backgroundColor = NSColor(recapHex: "#0B0A0E", alpha: 0.86).cgColor
        topBar.layer?.cornerRadius = 19
        topBar.layer?.borderWidth = 1
        topBar.layer?.borderColor = RecapTheme.hairlineHi.cgColor
        addSubview(topBar)

        appIcon.image = NSApp.applicationIconImage
        appIcon.imageScaling = .scaleProportionallyUpOrDown
        appIcon.wantsLayer = true
        appIcon.layer?.cornerRadius = 5
        appIcon.layer?.masksToBounds = true
        topBar.addSubview(appIcon)

        brandLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        brandLabel.textColor = RecapTheme.ink
        topBar.addSubview(brandLabel)

        yearPopup.isBordered = true
        yearPopup.bezelStyle = .rounded
        yearPopup.controlSize = .small
        yearPopup.font = DisplayNumberFont.native(size: 12)
        yearPopup.target = self
        yearPopup.action = #selector(yearPopupChanged(_:))
        topBar.addSubview(yearPopup)

        deviceBadge.font = DisplayNumberFont.native(size: 10.5)
        deviceBadge.textColor = RecapTheme.muted
        deviceBadge.isHidden = true
        topBar.addSubview(deviceBadge)

        chapterLabel.font = DisplayNumberFont.native(size: 11.5)
        chapterLabel.textColor = RecapTheme.muted
        chapterLabel.alignment = .right
        topBar.addSubview(chapterLabel)

        // Monolith outer frame
        monolithShell.wantsLayer = true
        monolithShell.layer?.backgroundColor = RecapTheme.frameBg.cgColor
        monolithShell.layer?.cornerRadius = 18
        monolithShell.layer?.cornerCurve = .continuous
        monolithShell.layer?.borderWidth = 1
        monolithShell.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        monolithShell.layer?.masksToBounds = true
        addSubview(monolithShell)

        addSubview(dock)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setPalette(_ palette: RecapScenePalette) {
        backdrop.setPalette(palette, animated: true)
    }

    func updateYears(_ nextYears: [Int], selected: Int) {
        if years != nextYears {
            years = nextYears
            yearPopup.removeAllItems()
            for y in nextYears {
                yearPopup.addItem(withTitle: "\(y)")
                yearPopup.lastItem?.tag = y
            }
        }
        yearPopup.selectItem(withTag: selected)
    }

    func updateChrome(chapter: Int, deviceCount: Int, accent: NSColor, showDock: Bool) {
        chapterLabel.stringValue = String(format: "%02d / 07", chapter + 1)
        if deviceCount > 1 {
            deviceBadge.stringValue = RecapFormat.text("\(deviceCount) 台 Mac", "\(deviceCount) Macs")
            deviceBadge.isHidden = false
        } else {
            deviceBadge.isHidden = true
        }
        dock.isHidden = !showDock
        dock.update(index: chapter, accent: accent)
        needsLayout = true
    }

    func setStageContent(_ view: NSView) {
        currentStage?.removeFromSuperview()
        currentStage = view
        monolithShell.addSubview(view)
        view.frame = monolithShell.bounds
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.22
            monolithShell.layer?.add(fade, forKey: "chapterFade")
        }
        needsLayout = true
    }

    func clearStage() {
        currentStage?.removeFromSuperview()
        currentStage = nil
    }

    @objc private func yearPopupChanged(_ sender: NSPopUpButton) {
        if let tag = sender.selectedItem?.tag, tag > 0 {
            onSelectYear(tag)
        }
    }

    override func layout() {
        super.layout()
        backdrop.frame = bounds

        // Top floating pill bar
        let barW: CGFloat = deviceBadge.isHidden ? 290 : 356
        let barH: CGFloat = 38
        topBar.frame = NSRect(x: floor((bounds.width - barW) / 2), y: 12, width: barW, height: barH)
        appIcon.frame = NSRect(x: 12, y: 9, width: 20, height: 20)
        brandLabel.sizeToFit()
        brandLabel.frame = NSRect(x: appIcon.frame.maxX + 8, y: 10, width: ceil(brandLabel.frame.width) + 2, height: 18)
        yearPopup.frame = NSRect(x: brandLabel.frame.maxX + 12, y: 7, width: 78, height: 24)
        if !deviceBadge.isHidden {
            deviceBadge.sizeToFit()
            deviceBadge.frame = NSRect(x: yearPopup.frame.maxX + 10, y: 11, width: ceil(deviceBadge.frame.width) + 4, height: 16)
        }
        chapterLabel.frame = NSRect(x: barW - 64, y: 11, width: 52, height: 16)

        // Bottom dock
        let dockW: CGFloat = 368
        let dockH: CGFloat = 44
        dock.frame = NSRect(x: floor((bounds.width - dockW) / 2), y: bounds.height - dockH - 14, width: dockW, height: dockH)

        // Centered Monolith Frame
        let sidePad: CGFloat = 24
        let topPad: CGFloat = 62
        let botPad: CGFloat = dock.isHidden ? 24 : 72
        let frameW = min(1220, max(600, bounds.width - sidePad * 2))
        let frameH = max(460, bounds.height - topPad - botPad)
        monolithShell.frame = NSRect(
            x: floor((bounds.width - frameW) / 2),
            y: topPad,
            width: frameW,
            height: frameH
        )
        currentStage?.frame = monolithShell.bounds
    }
}

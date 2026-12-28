// [INPUT]: Today's ledger and collection origin, cached live speeds, persisted HUD preferences, panel visibility and native pointer events.
// [OUTPUT]: Standard and Compact nonactivating counters with a compact button tray aligned to the readout with partial pricing in help and VoiceOver, rebounding metric and sound keys and optional first-press warmup for double-click navigation and a shared context menu. Compact glass abbreviates Tokens while keeping exact values for speech and synchronizing ticks to visible steps.
// [POS]: Owns the AppKit HUD surface. The controller positions the panel, Shared controls host rolling drums, split flaps, glowing cathodes or glass digits.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation
import QuartzCore

extension HUDReading {
    private init(step: Int64, target: HUDReading) {
        day = target.day
        metric = target.metric
        value = step
        partial = target.partial
    }

    // Split the difference without multiplying a potentially large ledger total.
    func glassSteps(from start: Int64, compact: Bool, locale: Locale) -> [(Int64, String)] {
        guard let value, value > start, start >= 0 else { return [] }
        let delta = value - start
        let count = min(4, delta)
        var last = HUDReading(step: start, target: self).glassText(compact: compact, locale: locale)
        var steps: [(Int64, String)] = []
        for i in 1...count {
            let step = start + delta / count * i + delta % count * i / count
            let text = HUDReading(step: step, target: self).glassText(compact: compact, locale: locale)
            if text != last {
                steps.append((step, text))
                last = text
            }
        }
        return steps
    }

    func glassText(compact: Bool, locale: Locale = Localization.locale) -> String {
        guard compact, metric == .tokens, let value else { return formatted }
        // Promote a rounded 1,000K to 1M, or 10,000万 to 1亿.
        let units = compactUsageUnits(locale: locale)
        for (higher, lower) in zip(units, units.dropFirst()) {
            let limit = Int64(higher.divisor)
            if value < limit, value >= limit - Int64(lower.divisor) / 200 {
                return "1" + higher.suffix
            }
        }
        return compactTokens(value, locale: locale)
    }
}

@MainActor
final class MechanicalHUDView: NSView {
    static let windowSize = CGSize(width: 220, height: 92)
    private static let compactSize = CGSize(width: 200, height: 52)
    private static let compactDrums = NSRect(x: 14, y: 13, width: 118, height: 26)

    static func windowSize(compact: Bool, reading: HUDReading? = nil) -> CGSize {
        guard compact else { return windowSize }
        var size = compactSize
        if let reading, let value = reading.value {
            let digits = max(6, String(value).count)
            let width = HUDDrumView.minimumCompactWidth(digits: digits, reading: reading)
            size.width += max(0, ceil(width - compactDrums.width))
        }
        return size
    }

    private static func glassFont(compact: Bool) -> NSFont {
        GlassHUDDigits.font(size: compact ? 17.5 : 19.5)
    }

    // 14 pt leading inset, 8 pt gap, 52 pt controls, 10 pt trailing inset.
    private static let glassChrome: CGFloat = 84
    static func minimumGlassWidth(for reading: HUDReading, compact: Bool) -> CGFloat {
        let width = GlassHUDDigits.width(reading.glassText(compact: compact), font: glassFont(compact: compact))
        return max(GlassHUDView.minimumWidth(compact), width + glassChrome)
    }

    private let compact: Bool
    private let store: UsageStore
    private let preferences: HUDPreferences
    private let animator: HUDAnimator
    private let audio: HUDSound
    private let canPlaySound: () -> Bool
    private let openStatistics: () -> Void
    private let onDragChanged: (() -> Void)?
    private let onDragEnded: (() -> Void)?
    private let onHoverChanged: ((Bool) -> Void)?
    private let readout: NSView
    private var drums: HUDDrumView? { readout as? HUDDrumView }
    private var flaps: RamsFlapView? { readout as? RamsFlapView }
    private var nixie: NixieReadoutView? { readout as? NixieReadoutView }
    private var soundBaseline: (reading: HUDReading, tokens: Int64)?
    private var lastCollection: TimeInterval?
    private var audibleLanding = false
    private var glassTarget: HUDReading?
    private var glassValue: Int64?
    private var glassLocale: Locale?
    private var glassSequence: Task<Void, Never>?
    private var glass: GlassHUDDigits? { readout as? GlassHUDDigits }
    private let keys: [HUDKey]
    private let tokens = HUDKey(frame: NSRect(x: 19, y: 64.75, width: 18.5, height: 13.5))
    private let cost = HUDKey(frame: NSRect(x: 40, y: 64.75, width: 18.5, height: 13.5))
    private let speaker = HUDKey(frame: NSRect(x: 189, y: 64.75, width: 14, height: 13.5))
    private var stopSoundTask: Task<Void, Never>?
    private var link: CADisplayLink?
    private var rollStart: TimeInterval = 0
    private var observationID = 0
    private var downAt: NSPoint?
    private var pressedKey: HUDKey?
    private var dragging = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(store: UsageStore, preferences: HUDPreferences,
         canPlaySound: @escaping () -> Bool,
         openStatistics: (() -> Void)? = nil, animator: HUDAnimator? = nil, audio: HUDSound = .shared,
         onDragChanged: (() -> Void)? = nil, onDragEnded: (() -> Void)? = nil,
         onHoverChanged: ((Bool) -> Void)? = nil) {
        let compact = preferences.compact
        self.compact = compact
        let theme = preferences.theme
        let size: CGSize
        switch theme {
        case .liquidGlass:
            size = GlassHUDView.size(width: GlassHUDView.minimumWidth(compact), compact: compact, pair: nil)
            let digits = GlassHUDDigits(frame: CGRect(x: 19, y: 5, width: size.width - 10 - Self.glassChrome,
                                                     height: size.height - 10))
            digits.leading = true
            digits.setAccessibilityElement(true)
            digits.setAccessibilityRole(.staticText)
            readout = digits
        case .nixie:
            size = NixieHardware.windowSize(compact: compact)
            readout = NixieReadoutView(frame: NixieHardware.bay(compact: compact), compact: compact)
        case .rams:
            size = RamsHardware.windowSize(compact: compact)
            readout = RamsFlapView(frame: RamsHardware.bay(compact: compact), compact: compact)
        case .mechanical:
            size = Self.windowSize(compact: compact)
            readout = HUDDrumView(frame: compact ? Self.compactDrums : NSRect(x: 16.5, y: 16.75, width: 187, height: 38),
                                  compact: compact)
        }
        keys = compact || theme == .nixie || theme == .liquidGlass ? [tokens, speaker] : [tokens, cost, speaker]
        self.store = store
        self.preferences = preferences
        self.canPlaySound = canPlaySound
        self.openStatistics = openStatistics ?? { openDashboard() }
        self.animator = animator ?? HUDAnimator()
        self.audio = audio
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.onHoverChanged = onHoverChanged
        super.init(frame: NSRect(origin: .zero, size: size))
        _ = HUDController.fontRegistered
        wantsLayer = true
        if let flaps {
            flaps.onFlip = { [weak self] in
                guard let self, audibleLanding, canPlaySound(), preferences.soundEnabled else { return }
                self.audio.tick(preferences: preferences)
                releaseAudio(after: 95)
            }
            RamsHardware.configure(keys, compact: compact)
        }
        if theme == .liquidGlass {
            for (i, key) in keys.enumerated() {
                key.theme = theme
                key.compact = compact
                key.frame = CGRect(x: bounds.maxX - 67 + CGFloat(i) * 28, y: bounds.midY - 12,
                                   width: 24, height: 24)
                key.autoresizingMask = [.minXMargin, .minYMargin, .maxYMargin]
            }
        }
        if theme == .nixie { NixieHardware.configure(keys, compact: compact) }
        if compact || theme != .mechanical {
            readout.autoresizingMask = theme == .liquidGlass ? [.width, .height] : [.width]
        }
        if compact && theme == .mechanical {
            for (i, key) in keys.enumerated() {
                key.frame = NSRect(x: 141 + CGFloat(i) * 24, y: 14, width: 24, height: 24)
                key.autoresizingMask = [.minXMargin]
                key.compact = true
            }
        }
        addSubview(readout)
        for key in keys {
            key.target = self
            key.action = #selector(performKey(_:))
            addSubview(key)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(settleRoll), name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(accessibilityChanged),
                              name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .init("TokenoryLanguageChanged"), object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observationID += 1
        if window != nil { refresh() }
        else {
            suspend()
            onHoverChanged?(false)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        drums?.render(animator, rebuild: true)
    }

    // Restrict observation to the small set of inputs the HUD actually displays.
    // Animating the drums must never invalidate this subscription.
    @objc func refresh() {
        guard window != nil else { return }
        observationID += 1
        let id = observationID
        let (reading, sound, audible, connected, failed) = withObservationTracking {
            let day = store.todayDay ?? LocalUsageDay(now: Date()).day
            let zone = store.todayTimeZone ?? TimeZone.autoupdatingCurrent.identifier
            let next = HUDReading(day: day + ":" + zone, metric: preferences.metric, summary: store.today?.summary)
            return (next, preferences.soundEnabled, preferences.soundEnabled && preferences.volume > 0, store.connected,
                    store.today == nil && store.todayUsageError != nil)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.observationID == id else { return }
                self.refresh()
            }
        }
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if nixie != nil || flaps != nil {
            updateUsageSound(reading, enabled: animated && audible && connected && canPlaySound())
        }
        if let glass {
            updateGlass(glass, reading: reading, animated: animated)
            if !audible { audio.stop() }
        } else if let nixie {
            let slots = NixieReadoutView.capacity(for: store.today?.summary)
            if nixie.update(reading, slots: slots, animated: animated), audibleLanding {
                self.audio.tick(preferences: preferences)
                releaseAudio(after: 65)
            }
        } else if let flaps {
            flaps.update(reading, animated: animated)
        } else if animator.reading != reading {
            animator.receive(reading, animated: animated)
            drums?.render(animator)
            if animator.isRolling { startRolling() } else { stopRolling() }
        }
        if keys.count == 2 {
            let showingTokens = reading.metric == .tokens
            let action = L(showingTokens ? "hud.cost" : "usage.tokens")
            tokens.update(showingTokens ? .tokens : .cost, selected: false, label: action)
            tokens.toolTip = action
        } else {
            tokens.update(.tokens, selected: reading.metric == .tokens, label: L("usage.tokens"))
            cost.update(.cost, selected: reading.metric == .cost, label: L("hud.cost"))
        }
        let soundAction = speaker.theme.soundKey + (sound ? ".mute" : ".unmute")
        speaker.update(.speaker, selected: sound, label: L(soundAction))
        let help: String
        if failed { help = L("usage.report_failed") }
        else if !connected { help = L("hud.disconnected") }
        else if reading.metric == .cost { help = L(reading.partial ? "hud.partial_cost" : "cost.estimate") }
        else { help = L("hud.today_help") }
        window?.title = L("hud.title")
        readout.toolTip = glass != nil && compact && reading.metric == .tokens && reading.value != nil
            ? reading.formatted + " Tokens\n" + help : help
        readout.setAccessibilityLabel(L(reading.metric == .tokens ? "hud.today_tokens" : "hud.today_cost"))
        readout.setAccessibilityValue((reading.partial ? "≈" : "") + reading.formatted)
        readout.setAccessibilityHelp(help)
        let actions = [NSAccessibilityCustomAction(name: L("action.open_stats")) { [weak self] in
            self?.openStatistics()
            return true
        }]
        readout.setAccessibilityCustomActions(actions)
    }

    private func updateUsageSound(_ reading: HUDReading, enabled: Bool) {
        guard let report = store.today else {
            resetUsageSound()
            return
        }
        let tokens = report.summary.tokens
        let previous = soundBaseline
        soundBaseline = (reading, tokens)
        guard enabled, let previous, previous.reading.day == reading.day, tokens >= previous.tokens,
              previous.tokens >= 0 else {
            audibleLanding = false
            lastCollection = nil
            audio.stop()
            return
        }
        guard tokens > previous.tokens else {
            if previous.reading != reading { audibleLanding = false }
            return
        }
        audibleLanding = report.revision == store.collectedRevision
        guard audibleLanding else {
            lastCollection = nil
            audio.stop()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let plan = HUDUsageSound(tokens: tokens - previous.tokens,
                                 speed: SpeedHUDReading(store.conversations.live).speed,
                                 elapsed: lastCollection.map { now - $0 })
        lastCollection = now
        audio.drive(plan, preferences: preferences, now: now)
    }

    private func resetUsageSound() {
        soundBaseline = nil
        lastCollection = nil
        audibleLanding = false
        audio.stop()
    }

    private func updateGlass(_ glass: GlassHUDDigits, reading: HUDReading, animated: Bool) {
        let locale = Localization.locale
        let previous = glassTarget
        let sameLocale = glassLocale == locale
        guard previous != reading || !sameLocale else { return }
        glassSequence?.cancel()
        glassSequence = nil
        glassLocale = locale
        glassTarget = reading
        let font = Self.glassFont(compact: compact)
        guard animated, sameLocale, let previous, previous.day == reading.day, previous.metric == reading.metric,
              let old = previous.value, let target = reading.value, target >= old, let start = glassValue,
              start < target else {
            glassValue = reading.value
            glass.update(reading.glassText(compact: compact, locale: locale), font: font, animated: false)
            stopRolling()
            return
        }
        let steps = reading.glassSteps(from: start, compact: compact, locale: locale)
        guard let first = steps.first else { glassValue = target; return }
        let interval = 0.42 / Double(steps.count)
        showGlassStep(first, duration: min(interval, 0.22))
        guard steps.count > 1 else { glassValue = target; return }
        glassSequence = Task { @MainActor [weak self] in
            for step in steps.dropFirst() {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                showGlassStep(step, duration: min(interval, 0.22))
            }
            self?.glassValue = target
            self?.glassSequence = nil
        }
    }

    private func showGlassStep(_ step: (Int64, String), duration: TimeInterval) {
        glassValue = step.0
        glass?.update(step.1, font: Self.glassFont(compact: compact), animated: true, duration: duration)
        if preferences.soundEnabled, preferences.volume > 0, canPlaySound() {
            audio.tick(preferences: preferences)
            releaseAudio(after: 60)
        }
    }

    private func startRolling() {
        guard link == nil else { return }
        stopSoundTask?.cancel()
        stopSoundTask = nil
        rollStart = ProcessInfo.processInfo.systemUptime
        let display = displayLink(target: self, selector: #selector(advance))
        display.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        display.add(to: .main, forMode: .common)
        link = display
    }

    @objc private func advance() {
        if animator.advance(elapsed: max(0, ProcessInfo.processInfo.systemUptime - rollStart)), canPlaySound() {
            audio.tick(preferences: preferences)
        }
        drums?.render(animator)
        guard !animator.isRolling else { return }
        link?.invalidate()
        link = nil
        // Leave enough time for the final sample before releasing the audio output.
        releaseAudio(after: 45)
    }

    private func releaseAudio(after milliseconds: Int) {
        stopSoundTask?.cancel()
        stopSoundTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
            guard let self, !animator.isRolling else { return }
            audio.stopTick()
        }
    }

    private func stopRolling() {
        link?.invalidate()
        link = nil
        stopSoundTask?.cancel()
        stopSoundTask = nil
        audio.stop()
    }

    @objc private func accessibilityChanged() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { settleRoll() }
    }

    @objc private func settleRoll() {
        glassSequence?.cancel()
        glassSequence = nil
        if let glass, let target = glassTarget {
            glassValue = target.value
            glass.update(target.glassText(compact: compact), font: Self.glassFont(compact: compact), animated: false)
        }
        if nixie != nil || flaps != nil { resetUsageSound() }
        nixie?.settle()
        flaps?.settle()
        animator.settle()
        drums?.render(animator)
        stopRolling()
    }

    func suspend() {
        observationID += 1
        settleRoll()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }

    // Keep the entire case draggable, including a drag beginning over a key.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func mouseDown(with event: NSEvent) {
        downAt = event.locationInWindow
        dragging = false
        let point = convert(event.locationInWindow, from: nil)
        pressedKey = keys.first { $0.frame.contains(point) }
        pressedKey?.highlight(true)
        if pressedKey == nil && event.clickCount == 1 && bounds.insetBy(dx: 5, dy: 5).contains(point) {
            (NSApp.delegate as? AppDelegate)?.prepareDashboardForClick()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downAt else { return }
        let point = event.locationInWindow
        guard dragging || hypot(point.x - downAt.x, point.y - downAt.y) >= 5 else { return }
        if !dragging {
            pressedKey?.highlight(false)
            pressedKey = nil
            dragging = true
        }
        onDragChanged?()
    }

    override func mouseUp(with event: NSEvent) {
        guard downAt != nil else { return }
        downAt = nil
        if dragging {
            dragging = false
            onDragEnded?()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if let key = pressedKey {
            pressedKey = nil
            key.highlight(false)
            if key.frame.contains(point) { performKey(key) }
            return
        }
        if event.clickCount == 2, bounds.insetBy(dx: 5, dy: 5).contains(point) { openStatistics() }
    }

    @objc private func performKey(_ sender: HUDKey) {
        sender.releaseKey()
        if sender === speaker {
            preferences.soundEnabled.toggle()
            audio.preview(preferences: preferences)
        } else if keys.count == 2 {
            preferences.metric = preferences.metric == .tokens ? .cost : .tokens
        } else {
            preferences.metric = sender === cost ? .cost : .tokens
        }
    }

    var keyTray: NSRect {
        guard compact else { return NSRect(x: 17, y: 62.75, width: 43.5, height: 17.5) }
        let controls = tokens.frame.union(speaker.frame)
        return NSRect(x: controls.minX + 0.5, y: readout.frame.minY,
                      width: controls.width - 1, height: readout.frame.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        if glass != nil { return }
        let shell = bounds.insetBy(dx: 5, dy: 5)
        if nixie != nil {
            NixieHardware.drawCase(shell)
            return
        }
        if flaps != nil {
            RamsHardware.drawCase(shell)
            return
        }
        let radius: CGFloat = compact ? 11 : 14
        HUDPaint.gradient(shell, radius: radius, colors: [.hud(1, 0.71, 0.35), .hud(0.97, 0.57, 0.20), .hud(0.82, 0.36, 0.08)],
                          diagonal: true, stroke: .hud(0.66, 0.33, 0.12))
        let lip = NSBezierPath(roundedRect: shell.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        NSGraphicsContext.saveGraphicsState()
        let ring = NSBezierPath(roundedRect: shell.insetBy(dx: 1, dy: 1), xRadius: radius - 1, yRadius: radius - 1)
        lip.append(ring)
        lip.windingRule = .evenOdd
        lip.addClip()
        HUDPaint.gradient(shell, radius: 0, colors: [.white.withAlphaComponent(0.65), .clear, .black.withAlphaComponent(0.2)], diagonal: true)
        NSGraphicsContext.restoreGraphicsState()
        let bevel: CGFloat = compact ? 2 : 2.5
        HUDPaint.gradient(readout.frame.insetBy(dx: -bevel, dy: -bevel), radius: compact ? 6 : 7.5,
                          colors: [.hud(0.38, 0.18, 0.07), .hud(0.70, 0.36, 0.14)], stroke: .white.withAlphaComponent(0.28))
        HUDPaint.gradient(keyTray, radius: compact ? 6 : 5.5,
                          colors: [.hud(0.56, 0.26, 0.08), .hud(0.77, 0.42, 0.17)], stroke: .black.withAlphaComponent(0.15))
        guard !compact else { return }
        for n in 0..<13 {
            let slot = NSRect(x: 152 + CGFloat(n) * 2.5, y: 69.75, width: 1, height: 3.5)
            NSColor.white.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: slot.offsetBy(dx: 0, dy: 0.5), xRadius: 0.5, yRadius: 0.5).fill()
            NSColor.hud(0.62, 0.30, 0.1).withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: slot, xRadius: 0.5, yRadius: 0.5).fill()
        }
    }
}

// [INPUT]: Shared HUD preferences, placement, audio service and system motion settings.
// [OUTPUT]: Four accessible instrument previews, regular preference rows, aligned screen presets and a two-column volume control.
// [POS]: The HUD pane reuses static readouts. No ledger fetch, playing sounds or display link is needed to compare themes.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

extension PrefSession {
    func hudCards() -> [NSView] {
        let prefs = HUDPreferences.shared
        let themes = HUDThemeChoices(prefs)
        let state = PrefRegion {
            var rows: [NSView] = [
                Pref.toggleRow("hud.odometer", value: prefs.enabled) { prefs.enabled = $0 },
                Pref.toggleRow("hud.speedometer", value: prefs.speedEnabled) { prefs.speedEnabled = $0 }
            ]
            if prefs.anyEnabled {
                rows.append(Pref.toggleRow("hud.compact", value: prefs.compact) { prefs.compact = $0 })
            }
            if prefs.enabled {
                rows.append(Pref.toggleRow("hud.odoAutoHide", value: prefs.autoHideWhenIdle) { prefs.autoHideWhenIdle = $0 })
            }
            if prefs.enabled && prefs.speedEnabled {
                let layout = Pref.dropdown("hud.pair", prefs.pairing, HUDPairing.allCases,
                                           title: { $0.label }, change: { prefs.pairing = $0 })
                rows.append(Pref.valueRow("hud.pair", layout))
            }
            rows.append(Pref.toggleRow("hud.follow_pointer", value: prefs.followPointer) { prefs.followPointer = $0 })
            let separate = prefs.speedEnabled && !prefs.grouped
            if prefs.enabled || !separate {
                rows.append(Pref.valueRow(separate ? "hud.odoPosition" : "hud.position", PrefPositions(prefs)))
            }
            if separate {
                rows.append(Pref.valueRow("hud.speedPosition", PrefPositions(prefs, speed: true)))
            }
            return Pref.options(rows)
        }
        return [
            themes, state,
            PrefRegion {
                let sound = HUDSound.shared
                let soundTitle = prefs.theme.soundKey + ".sound"
                var controls = [Pref.toggleRow(soundTitle, value: prefs.soundEnabled,
                                               issue: prefs.soundEnabled ? sound.error.map { $0 + " " + L("hud.sound.recover") } : nil) { enabled in
                    prefs.soundEnabled = enabled
                    sound.preview(preferences: prefs)
                }]
                if prefs.speedEnabled {
                    let issue = prefs.stallSoundEnabled ? sound.stallError.map { $0 + " " + L("hud.sound.recover") } : nil
                    controls.append(Pref.toggleRow("hud.stall.sound", value: prefs.stallSoundEnabled, issue: issue) { enabled in
                        prefs.stallSoundEnabled = enabled
                        if enabled { sound.playStallAlert(theme: prefs.theme, volume: prefs.volume) }
                    })
                }
                if prefs.soundEnabled || (prefs.speedEnabled && prefs.stallSoundEnabled) {
                    let volume = PrefVolume(prefs)
                    controls.append(Pref.valueRow("hud.volume", volume))
                }
                return Pref.options(controls)
            }
        ]
    }
}

/// Stable buttons keep keyboard focus while a choice changes the HUD and its sound options.
final class HUDThemeChoices: NSView {
    private let prefs: HUDPreferences
    private var buttons: [HUDThemeButton] = []
    private var compact: Bool?
    init(_ prefs: HUDPreferences) {
        self.prefs = prefs
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(L("hud.theme"))
        heightAnchor.constraint(equalToConstant: 84).isActive = true
        updateSelection()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        Pref.layoutPreviews(buttons, in: bounds)
    }

    private func updateSelection() {
        let (theme, compact) = withObservationTracking { (prefs.theme, prefs.compact) } onChange: { [weak self] in
            Task { @MainActor in self?.updateSelection() }
        }
        if self.compact != compact {
            self.compact = compact
            buttons.forEach { $0.removeFromSuperview() }
            buttons = HUDTheme.allCases.map { choice in
                HUDThemeButton(theme: choice, compact: compact) { [prefs] in
                    if prefs.theme != choice { prefs.theme = choice }
                }
            }
            buttons.forEach(addSubview)
            needsLayout = true
        }
        for button in buttons { button.selected = button.theme == theme }
    }
}

final class HUDThemeButton: PrefPreviewButton {
    let theme: HUDTheme

    init(theme: HUDTheme, compact: Bool, action: @escaping () -> Void) {
        self.theme = theme
        let sample = HUDThemeSample(theme: theme, compact: compact)
        super.init(title: theme.label, id: "settings-hud-theme-" + theme.rawValue,
                   preview: sample, size: sample.size, maxScale: 0.52, action: action)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

/// A fixed sample keeps the four readouts comparable and independent of the user's ledger.
private final class HUDThemeSample: NSView {
    let size: CGSize
    private let theme: HUDTheme
    private let compact: Bool
    override var isFlipped: Bool { true }
    private static let sample = HUDReading(day: "", metric: .tokens, summary: .init(
        tokens: 1_024_648, tokenBreakdown: .init(input: 1_024_648, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
        knownEstimatedCostUsd: nil, unpricedTokens: 1_024_648, costStatus: "unknown",
        recordCount: 1, activeDays: 1, partialDays: nil, requests: nil))

    init(theme: HUDTheme, compact: Bool) {
        self.theme = theme
        self.compact = compact
        _ = HUDController.fontRegistered
        let reading = Self.sample
        let face: NSView
        switch theme {
        case .mechanical:
            size = MechanicalHUDView.windowSize(compact: compact)
            let bay = compact ? NSRect(x: 14, y: 13, width: 118, height: 26) : .init(x: 16.5, y: 16.75, width: 187, height: 38)
            let drum = HUDDrumView(frame: bay, compact: compact)
            let animator = HUDAnimator()
            animator.receive(reading, animated: false)
            drum.render(animator)
            face = drum
        case .rams:
            size = RamsHardware.windowSize(compact: compact)
            let flaps = RamsFlapView(frame: RamsHardware.bay(compact: compact), compact: compact)
            flaps.update(reading, animated: false)
            face = flaps
        case .nixie:
            size = NixieHardware.windowSize(compact: compact)
            let tubes = NixieReadoutView(frame: NixieHardware.bay(compact: compact), compact: compact)
            _ = tubes.update(reading, slots: NixieHardware.minimumSlots, animated: false)
            face = tubes
        case .liquidGlass:
            size = GlassHUDView.size(width: GlassHUDView.minimumWidth(compact), compact: compact, pair: nil)
            let digits = GlassHUDDigits(frame: .init(x: 19, y: 5, width: size.width - 94, height: size.height - 10))
            digits.leading = true
            digits.update(reading.glassText(compact: compact), font: GlassHUDDigits.font(size: compact ? 17.5 : 19.5), animated: false)
            face = digits
        }
        super.init(frame: .init(origin: .zero, size: size))
        autoresizesSubviews = false
        setAccessibilityElement(false)
        face.setAccessibilityElement(false)
        addSubview(face)

        // Use HUD artwork only. The preview never takes focus or handles its own clicks.
        let icons: [HUDKey.Icon] = compact || theme == .nixie || theme == .liquidGlass
            ? [.tokens, .speaker] : [.tokens, .cost, .speaker]
        let keys = icons.map { _ in HUDKey(frame: .zero) }
        switch theme {
        case .rams: RamsHardware.configure(keys, compact: compact)
        case .nixie: NixieHardware.configure(keys, compact: compact)
        case .mechanical, .liquidGlass:
            for (index, key) in keys.enumerated() {
                key.theme = theme
                key.compact = compact
                if theme == .liquidGlass {
                    key.frame = .init(x: size.width - 67 + CGFloat(index) * 28, y: size.height / 2 - 12, width: 24, height: 24)
                } else if compact {
                    key.frame = .init(x: 141 + CGFloat(index) * 24, y: 14, width: 24, height: 24)
                } else {
                    key.frame = .init(x: [19, 40, 189][index], y: 64.75, width: index == 2 ? 14 : 18.5, height: 13.5)
                }
            }
        }
        for (key, icon) in zip(keys, icons) {
            let selected = icon == .speaker || (icons.count == 3 && icon == .tokens)
            key.state = selected ? .on : .off
            key.update(icon, selected: selected, label: "")
            key.setAccessibilityElement(false)
            key.isEnabled = false
            key.toolTip = nil
            addSubview(key)
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let shell = bounds.insetBy(dx: 5, dy: 5)
        switch theme {
        case .mechanical:
            HUDPaint.gradient(shell, radius: 13, colors: [.hud(1, 0.71, 0.35), .hud(0.97, 0.57, 0.20), .hud(0.82, 0.36, 0.08)],
                              diagonal: true, stroke: .hud(0.66, 0.33, 0.12))
        case .rams: RamsHardware.drawCase(shell)
        case .nixie: NixieHardware.drawCase(shell)
        case .liquidGlass:
            HUDPaint.gradient(shell, radius: 22, colors: [.hud(0.35, 0.40, 0.48), .hud(0.13, 0.15, 0.21)],
                              diagonal: true, stroke: .white.withAlphaComponent(0.6))
        }
    }
}

/// A small screen places each preset where the instrument will dock. An instrument
/// dragged to a non-preset spot keeps that exact position until a button is pressed.
final class PrefPositions: NSView {
    private let prefs: HUDPreferences
    private let speed: Bool
    private var buttons: [PrefButton] = []
    private let indicator = PrefSurface(WorkspaceStyle.selection, radius: 3)
    private let caption = Pref.text("", size: 12, weight: .medium, color: WorkspaceStyle.subtext)
    override var isFlipped: Bool { true }

    init(_ prefs: HUDPreferences, speed: Bool = false) {
        self.prefs = prefs
        self.speed = speed
        let size = CGSize(width: Pref.menuWidth, height: 66)
        super.init(frame: .init(origin: .zero, size: size))
        widthAnchor.constraint(equalToConstant: size.width).isActive = true
        heightAnchor.constraint(equalToConstant: size.height).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        let separate = prefs.speedEnabled && !prefs.grouped
        setAccessibilityLabel(L(speed ? "hud.speedPosition" : (separate ? "hud.odoPosition" : "hud.position")))
        caption.frame = NSRect(x: 10, y: 24, width: size.width - 20, height: 18)
        caption.alignment = .center
        caption.setAccessibilityElement(false)
        addSubview(caption)
        indicator.setAccessibilityElement(false)
        addSubview(indicator)
        for (index, placement) in HUDPlacement.allCases.enumerated() {
            let button = PrefButton("") { _ in
                if speed { prefs.speedAnchor = placement.anchor } else { prefs.placement = placement }
            }
            button.isBordered = false
            button.hover = true
            let step = size.width / 3
            button.frame = NSRect(x: CGFloat(index % 3) * step, y: CGFloat(index / 3) * 40, width: step, height: 26)
            button.toolTip = placement.label
            button.setAccessibilityLabel(placement.label)
            button.setAccessibilityRole(.radioButton)
            buttons.append(button)
            addSubview(button)
        }
        updateSelection()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func marker(_ anchor: HUDDockAnchor) -> CGRect {
        let area = bounds.insetBy(dx: 9, dy: 8)
        let width: CGFloat = 26, height: CGFloat = 10
        let x: CGFloat, y: CGFloat
        switch anchor.edge {
        case .top, .bottom:
            x = area.minX + (area.width - width) * anchor.along
            y = anchor.edge == .top ? area.minY : area.maxY - height
        case .left, .right:
            x = anchor.edge == .left ? area.minX : area.maxX - width
            y = area.minY + (area.height - height) * anchor.along
        }
        return .init(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let screen = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        WorkspaceStyle.text.withAlphaComponent(0.045).setFill()
        screen.fill()
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        WorkspaceStyle.text.withAlphaComponent(contrast ? 0.55 : 0.24).setStroke()
        screen.lineWidth = 1.5
        screen.stroke()
        WorkspaceStyle.text.withAlphaComponent(contrast ? 0.35 : 0.16).setFill()
        for placement in HUDPlacement.allCases {
            NSBezierPath(roundedRect: marker(placement.anchor), xRadius: 3, yRadius: 3).fill()
        }
    }

    private func updateSelection() {
        let anchor = withObservationTracking { speed ? prefs.speedAnchor : prefs.anchor } onChange: { [weak self] in
            Task { @MainActor in self?.updateSelection() }
        }
        let selected = anchor.matchingPreset()
        caption.stringValue = selected?.label ?? L("hud.position.custom")
        setAccessibilityValue(caption.stringValue)
        for (index, preset) in HUDPlacement.allCases.enumerated() {
            buttons[index].setAccessibilitySelected(preset == selected)
            buttons[index].setAccessibilityValue(preset == selected ? 1 : 0)
        }
        let frame = marker(selected?.anchor ?? anchor)
        if !indicator.frame.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                indicator.animator().frame = frame
            }
        } else { indicator.frame = frame }
    }
}

private final class PrefVolume: NSView {
    private let prefs: HUDPreferences
    private let slider = NSSlider()
    private let percentage = Pref.text("", color: .secondaryLabelColor)

    init(_ prefs: HUDPreferences) {
        self.prefs = prefs
        super.init(frame: .zero)
        slider.target = self
        slider.action = #selector(changeVolume)
        slider.minValue = 0
        slider.maxValue = 1
        // Preview a longer stall sound only once when a drag ends.
        slider.isContinuous = prefs.soundEnabled
        slider.setAccessibilityLabel(L("hud.volume"))
        percentage.alignment = .right
        percentage.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        percentage.widthAnchor.constraint(equalToConstant: 38).isActive = true
        widthAnchor.constraint(equalToConstant: Pref.wideMenuWidth).isActive = true
        let row = Pref.row([Pref.symbol("speaker.fill"), slider, Pref.symbol("speaker.wave.3.fill"), percentage])
        Pref.pin(row, in: self)
        // Begin observing after the sound card is built so dragging does not replace the slider.
        Task { @MainActor [weak self] in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        let value = withObservationTracking { prefs.volume } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        slider.doubleValue = value
        percentage.stringValue = value.formatted(.percent.precision(.fractionLength(0)))
        slider.setAccessibilityValue(percentage.stringValue)
    }

    @objc private func changeVolume() {
        let value = (slider.doubleValue * 20).rounded() / 20
        slider.doubleValue = value
        guard value != prefs.volume else { return }
        prefs.volume = value
        if prefs.soundEnabled {
            HUDSound.shared.preview(preferences: prefs)
        } else if prefs.speedEnabled && prefs.stallSoundEnabled {
            HUDSound.shared.playStallAlert(theme: prefs.theme, volume: value)
        }
    }
}

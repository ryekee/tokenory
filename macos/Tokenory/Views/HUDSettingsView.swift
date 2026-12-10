// [INPUT]: Shared HUD preferences, placement, audio service and system motion settings.
// [OUTPUT]: Native switches, a sliding preset indicator and a stepped volume control with live preview.
// [POS]: The HUD pane operates without any ledger requests.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

extension PrefSession {
    func hudCards() -> [NSView] {
        let prefs = HUDPreferences.shared
        let state = PrefRegion {
            let dismissal = Pref.dropdown("hud.dismiss.title", prefs.dismissal, HUDDismissal.allCases,
                                          title: { $0.label }, change: { prefs.dismissal = $0 })
            return Pref.column([
                Pref.toggleRow("hud.show", value: prefs.enabled) { prefs.enabled = $0 },
                Pref.toggleRow("hud.auto_hide", value: prefs.autoHideWhenIdle) { prefs.autoHideWhenIdle = $0 },
                Pref.toggleRow("hud.follow_pointer", value: prefs.followPointer) { prefs.followPointer = $0 },
                Pref.row([Pref.text(L("hud.dismiss.title")), Pref.space(), dismissal])
            ], gap: 16)
        }
        let placement = Pref.row([Pref.text(L("hud.position")), Pref.space(), PrefPositions(prefs)], top: true)
        return [
            Pref.card([state, Pref.divider(), placement], gap: 16),
            PrefRegion {
                let sound = HUDSound.shared
                var controls = [Pref.toggleRow("hud.sound", value: prefs.soundEnabled) { enabled in
                    prefs.soundEnabled = enabled
                    sound.preview(preferences: prefs)
                }]
                if prefs.soundEnabled {
                    let volume = PrefVolume(prefs)
                    controls.append(Pref.row([Pref.text(L("hud.volume")), Pref.space(), volume]))
                    if let message = sound.error { controls.append(Pref.warning(message)) }
                }
                return Pref.card(controls, gap: 16)
            }
        ]
    }
}

private final class PrefPositions: NSView {
    private let prefs: HUDPreferences
    private var buttons: [PrefButton] = []
    private let indicator = PrefSurface(WorkspaceStyle.selection.withAlphaComponent(0.25), radius: 6)
    override var isFlipped: Bool { true }

    init(_ prefs: HUDPreferences) {
        self.prefs = prefs
        super.init(frame: .zero)
        widthAnchor.constraint(equalToConstant: 300).isActive = true
        heightAnchor.constraint(equalToConstant: 62).isActive = true
        indicator.wantsLayer = true
        indicator.layer?.cornerRadius = 6
        indicator.layer?.borderWidth = 1.5
        effectiveAppearance.performAsCurrentDrawingAppearance { indicator.layer?.borderColor = WorkspaceStyle.selection.cgColor }
        addSubview(indicator)
        for (index, placement) in HUDPlacement.allCases.enumerated() {
            let button = PrefButton(placement.label) { _ in prefs.placement = placement }
            button.isBordered = false
            button.hover = true
            button.font = .systemFont(ofSize: 13)
            button.frame = NSRect(x: (index % 3) * 102, y: (index / 3) * 34, width: 96, height: 28)
            button.setAccessibilityLabel(placement.label)
            buttons.append(button)
            addSubview(button)
        }
        updateSelection()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { indicator.layer?.borderColor = WorkspaceStyle.selection.cgColor }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        for button in buttons where button.frame != indicator.frame {
            NSBezierPath(roundedRect: button.frame, xRadius: 6, yRadius: 6).fill()
        }
    }

    private func updateSelection() {
        let selected = withObservationTracking { prefs.matchedPlacement } onChange: { [weak self] in
            Task { @MainActor in self?.updateSelection() }
        }
        let animate = !indicator.frame.isEmpty && !indicator.isHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        indicator.isHidden = selected == nil
        for (index, preset) in HUDPlacement.allCases.enumerated() {
            buttons[index].setAccessibilitySelected(preset == selected)
            guard preset == selected else { continue }
            let frame = buttons[index].frame
            if animate {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    indicator.animator().frame = frame
                }
            } else { indicator.frame = frame }
        }
        needsDisplay = true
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
        slider.isContinuous = true
        slider.setAccessibilityLabel(L("hud.volume"))
        percentage.alignment = .right
        percentage.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        percentage.widthAnchor.constraint(equalToConstant: 38).isActive = true
        widthAnchor.constraint(equalToConstant: 300).isActive = true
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
        HUDSound.shared.preview(preferences: prefs)
    }
}

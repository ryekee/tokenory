// [INPUT]: HUD preferences, shared usage store, display metrics, Dock cache version and drag gestures.
// [OUTPUT]: Nonactivating instruments with one shared glass panel or independent cases with shared edge docking, Dock/menu-bar avoidance, and a pin captured when pointer following stops.
// [POS]: Main-run-loop panel, paired interaction deadlines and motion owner; a HUD never changes the app's Dock activation policy.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import CoreText
import Observation

@MainActor
final class HUDController {
    private enum Visibility { case disabled, visible, idle, snoozed }

    private enum MotionMode {
        case idle
        case dragging
        case spring(target: CGPoint, stiffness: Double, damping: Double, fadeIn: Bool)
        case retracting(start: CGPoint, end: CGPoint, startUptime: TimeInterval, onDone: @MainActor () -> Void)
        case hidden
    }

    private struct Activity: Equatable {
        let day: String?
        let zone: String?
        let tokens: TokenBreakdown
        let records: Int64
        let requests: Int64?
    }

    private struct DragSample {
        let point: CGPoint
        let time: TimeInterval
    }

    private struct EnvironmentTickState: Equatable {
        let pointer: CGPoint
        let screenCount: Int
        let screenFrame: CGRect
        let visibleFrame: CGRect
        let anchor: HUDDockAnchor
        let followPointer: Bool
        let dockCacheVersion: UInt64
    }

    static let shared = HUDController()
    private(set) var panel: NSPanel?
    private let preferences: HUDPreferences
    private let store: UsageStore
    private let idleTimeout: Duration
    private let openStatistics: (() -> Void)?
    private let reduceMotion: () -> Bool

    // Both panels use the same motion driver. When paired only the odometer
    // monitors the desktop, and the speed panel follows its frame directly.
    private weak var owner: HUDController?
    private var speedController: HUDController?
    var speedPanel: NSPanel? { speedController?.panel }
    private var isSpeed: Bool { owner != nil }
    private var attached: Bool { owner?.visibility == .visible && preferences.grouped }
    private var dockAnchor: HUDDockAnchor {
        get { isSpeed && !preferences.grouped ? preferences.speedAnchor : preferences.anchor }
        set {
            if isSpeed && !preferences.grouped { preferences.speedAnchor = newValue }
            else { preferences.anchor = newValue }
        }
    }
    private var displayPin: UInt32? {
        get { isSpeed && !preferences.grouped ? preferences.speedDisplayID : preferences.pinnedDisplayID }
        set {
            if isSpeed && !preferences.grouped { preferences.speedDisplayID = newValue }
            else { preferences.pinnedDisplayID = newValue }
        }
    }
    private var compact = false
    private var theme: HUDTheme = .mechanical
    private var speedReading = SpeedHUDReading([])
    private var cooldown = HUDCooldown()
    private var cooling = false
    private var cooldownTask: Task<Void, Never>?
    private var details: SpeedHUDDetails?
    private weak var dragOwner: HUDController?
    private var lastPair: HUDPairing?
    private var lastAttached = false
    private var pairOffset: CGPoint = .zero

    private weak var embeddedIn: GlassHUDView?
    private var glassResize: Task<Void, Never>?
    private var glassTarget: CGSize?
    private var glass: GlassHUDView? { panel?.contentView as? GlassHUDView }
    private var odometerFace: MechanicalHUDView? { glass?.odometer ?? panel?.contentView as? MechanicalHUDView }
    private var speedFace: MechanicalSpeedView? {
        embeddedIn?.speed ?? glass?.speed ?? panel?.contentView as? MechanicalSpeedView
    }
    private var mergeHost: GlassHUDView? {
        guard attached, preferences.theme == .liquidGlass else { return nil }
        return owner?.glass
    }

    private var visibility = Visibility.disabled
    private var autoHideWasEnabled = false
    private var lastActivity: Activity?
    private var visibilityTask: Task<Void, Never>?
    private var appliedAnchor: HUDDockAnchor?
    private var observing = false
    private var monitorTask: Task<Void, Never>?
    private var activeScreenFrame: CGRect?
    private var activeDisplayID: UInt32?
    private var lastRestingOrigin: CGPoint?
    private var screenObserver: NSObjectProtocol?

    private var motionGeneration = 0
    private var motionMode: MotionMode = .hidden
    private var motionPosition: CGPoint = .zero
    private var motionVelocity: CGVector = .zero
    private var motionTimer: Timer?
    private var lastFrameUptime: TimeInterval = 0
    private var isHiding = false
    private var isHoveringHUD = false

    // Drag state
    private var dragOffset: CGPoint = .zero
    private var dragSamples: [DragSample] = []

    // Pointer-follow screen switch debounce
    private var wasFollowingPointer = true
    private var pendingSwitchDisplayID: UInt32?
    private var pendingSwitchTask: Task<Void, Never>?
    private var isSwitchingScreen = false
    private var switchingTargetScreen: NSScreen?
    private var dockWasRevealed = false
    private var menuWasRevealed = false
    private var lastEnvironmentTick: EnvironmentTickState?
    private var lastDockAutoHidden = false
    private var lastMenuBarAutoHidden = false

    init(preferences: HUDPreferences = .shared, store: UsageStore = .shared,
         idleTimeout: Duration = .seconds(30), openStatistics: (() -> Void)? = nil,
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.preferences = preferences; self.store = store
        self.idleTimeout = idleTimeout
        self.openStatistics = openStatistics
        self.reduceMotion = reduceMotion
    }

    static let fontRegistered: Bool = {
        guard let url = Bundle.main.url(forResource: "SairaExtraCondensed-SemiBold", withExtension: "ttf") else { return false }
        return CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }()

    func start() {
        guard !observing else { return }
        observing = true
        wasFollowingPointer = preferences.followPointer
        _ = Self.fontRegistered
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleScreenParametersChanged() }
        }
        let speed = HUDController(preferences: preferences, store: store, reduceMotion: reduceMotion)
        speed.owner = self
        speed.observing = true
        speedController = speed
        observeHUD()
        speed.observeSpeed()
    }

    private func observeHUD() {
        guard observing else { return }
        withObservationTracking {
            if preferences.enabled, let panel, visibility == .visible {
                let sizeChanged = compact != preferences.compact || theme != preferences.theme
                let size = instrumentSize
                if sizeChanged || (glassTarget ?? panel.frame.size) != size {
                    cancelGlassResize()
                    if speedController?.visibility != .visible { glass?.unpair() }
                    if sizeChanged {
                        odometerFace?.suspend()
                        glass?.unpair()
                        panel.contentView = nil
                        installFace(panel)
                    }
                    let target = instrumentSize
                    glass?.soloWidth = glassWidth
                    panel.setContentSize(target)
                    moveToAnchor(dockAnchor, animated: false)
                    speedController?.repositionSpeed()
                }
            }
            let autoHide = preferences.autoHideWhenIdle
            let autoHideChanged = autoHideWasEnabled != autoHide
            autoHideWasEnabled = autoHide
            let hasNewUsage = autoHide && observeNewUsage()
            if !autoHide { lastActivity = nil }

            if !preferences.enabled {
                if visibility != .disabled { setVisibility(.disabled) }
            } else if visibility != .snoozed && (visibility == .disabled || autoHideChanged || hasNewUsage) {
                showHUD()
            }

            let anchor = dockAnchor
            if visibility == .visible, appliedAnchor != anchor {
                if case .dragging = motionMode {
                    appliedAnchor = anchor
                } else {
                    moveToAnchor(anchor, animated: !reduceMotion())
                }
            }

            let followPointer = preferences.followPointer
            let stoppedFollowing = wasFollowingPointer && !followPointer
            wasFollowingPointer = followPointer
            if stoppedFollowing { cancelPointerScreenSwitch() }
            if !followPointer, visibility == .visible, panel?.isVisible == true,
               stoppedFollowing || displayPin == nil,
               let currentID = activeDisplayID,
               NSScreen.screens.contains(where: { HUDDisplayMetrics.displayID(for: $0) == currentID }) {
                displayPin = currentID
            } else if followPointer, visibility == .visible {
                evaluateEnvironmentTick()
            }

            HUDSound.shared.update(preferences: preferences)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeHUD() }
        }
    }

    private func observeNewUsage() -> Bool {
        guard let summary = store.today?.summary else { return false }
        let activity = Activity(day: store.todayDay, zone: store.todayTimeZone, tokens: summary.tokenBreakdown,
                                records: summary.recordCount, requests: summary.requests)
        let previous = lastActivity
        lastActivity = activity
        if let previous, previous.day == activity.day, previous.zone == activity.zone {
            return activity != previous
        }
        return activity.records > 0 && (previous == nil || previous?.zone == activity.zone)
    }

    func dismissFromHUD() {
        let dismissal = preferences.dismissal
        guard dismissal != .ignore else { return }
        if preferences.grouped {
            if let duration = dismissal.duration {
                setVisibility(.snoozed, timeout: duration)
                speedController?.snoozeSpeed(duration)
            } else {
                preferences.toggleGroup()
                setVisibility(.disabled)
            }
            return
        }
        guard visibility == .visible, preferences.enabled else { return }
        if let duration = dismissal.duration {
            setVisibility(.snoozed, timeout: duration)
        } else {
            preferences.enabled = false
            setVisibility(.disabled)
        }
    }

    private func showHUD() {
        setVisibility(.visible, timeout: preferences.autoHideWhenIdle ? idleTimeout : nil)
    }

    private var interactingWithPair: Bool {
        isHoveringHUD || (preferences.grouped && (speedController?.isHoveringHUD == true || speedController?.details != nil))
    }

    private func scheduleIdleTimeoutIfNeeded() {
        guard !isSpeed, visibility == .visible else { return }
        visibilityTask?.cancel()
        visibilityTask = nil
        guard preferences.autoHideWhenIdle, !interactingWithPair else { return }
        if case .dragging = motionMode { return }
        let timeout = idleTimeout
        visibilityTask = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard !Task.isCancelled, let self, preferences.enabled, preferences.autoHideWhenIdle else { return }
            if case .dragging = motionMode { return }
            if interactingWithPair { return }
            setVisibility(.idle)
        }
    }

    private func setVisibility(_ next: Visibility, timeout: Duration? = nil) {
        visibilityTask?.cancel()
        visibilityTask = nil
        visibility = next
        if next == .visible {
            if panel?.isVisible != true || isHiding { show() }
        } else {
            hide()
        }
        if !isSpeed { speedController?.repositionSpeed() }
        guard let timeout else { return }
        if next == .visible {
            scheduleIdleTimeoutIfNeeded()
            return
        }
        visibilityTask = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard !Task.isCancelled, let self, preferences.enabled else { return }
            if next == .snoozed {
                showHUD()
            } else if preferences.autoHideWhenIdle {
                setVisibility(.idle)
            }
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: instrumentSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = NSUserInterfaceItemIdentifier(isSpeed ? "speed-hud" : "mechanical-hud")
        panel.title = L(isSpeed ? "hud.speedometer" : "hud.title")
        panel.level = .floating; panel.isFloatingPanel = true
        // Join desktop Spaces without opting into other apps' full-screen Spaces.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenNone]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true
        // NSPanel starts with an empty NSView; install the drum view on first show too.
        panel.contentView = nil
        panel.setContentSize(instrumentSize)
        self.panel = panel
        return panel
    }

    private var glassWidth: CGFloat {
        let summary = store.today?.summary
        return HUDMetric.allCases.reduce(GlassHUDView.minimumWidth) { width, metric in
            let reading = HUDReading(day: "", metric: metric, summary: summary)
            return max(width, MechanicalHUDView.minimumGlassWidth(for: reading, compact: false))
        }
    }

    private var instrumentSize: CGSize {
        let theme = preferences.theme
        let compact = preferences.compact
        if theme == .liquidGlass {
            return GlassHUDView.size(width: glassWidth, compact: compact, pair: isSpeed || speedController?.visibility != .visible ? nil : glass?.pairing)
        }
        if theme == .mechanical && !compact {
            return isSpeed ? MechanicalSpeedView.windowSize : MechanicalHUDView.windowSize
        }

        // Reserve the larger reading in both panels. Changing the selector must not move either case.
        let summary = store.today?.summary
        if theme == .nixie {
            return NixieHardware.windowSize(compact: compact, slots: NixieReadoutView.capacity(for: summary), speed: isSpeed)
        }
        func size(for metric: HUDMetric) -> CGSize {
            let reading = HUDReading(day: "", metric: metric, summary: summary)
            if theme == .rams {
                return RamsHardware.windowSize(compact: compact, reading: reading, speed: isSpeed)
            }
            var size = MechanicalHUDView.windowSize(compact: true, reading: reading)
            if isSpeed { size.height = MechanicalSpeedView.windowSize.height }
            return size
        }
        var panelSize = size(for: .tokens)
        panelSize.width = max(panelSize.width, size(for: .cost).width)
        return panelSize
    }

    private func installFace(_ panel: NSPanel) {
        guard panel.contentView == nil else { return }
        theme = preferences.theme
        compact = preferences.compact
        let odo = isSpeed ? nil : MechanicalHUDView(
            store: store, preferences: preferences,
            canPlaySound: { [weak panel] in panel?.isOnActiveSpace == true },
            dismiss: { [weak self] in self?.dismissFromHUD() },
            openStatistics: openStatistics,
            onDragChanged: { [weak self] in self?.handleDragChanged() },
            onDragEnded: { [weak self] in self?.handleDragEnded() },
            onHoverChanged: { [weak self] hovering in self?.handleHoverChanged(hovering) }
        )
        let speed = isSpeed ? makeSpeedFace() : nil
        if theme == .liquidGlass {
            let host = GlassHUDView(size: instrumentSize, compact: compact, odometer: odo, speed: speed)
            host.soloWidth = glassWidth
            panel.contentView = host
            panel.hasShadow = !host.surface.usesGlass
        } else {
            panel.hasShadow = true
            if let odo { panel.contentView = odo } else { panel.contentView = speed }
        }
    }

    private func show() {
        if let host = mergeHost {
            embedSpeed(in: host)
            return
        }
        let panel = ensurePanel()
        motionGeneration += 1
        pendingSwitchTask?.cancel(); pendingSwitchTask = nil; pendingSwitchDisplayID = nil
        isSwitchingScreen = false; switchingTargetScreen = nil

        let wasHidden = !panel.isVisible
        let interruptedHide = isHiding
        isHiding = false

        // Reopening during retraction can retain the face from a previous theme.
        if interruptedHide && (theme != preferences.theme || compact != preferences.compact) {
            panel.contentView = nil
        }
        installFace(panel)
        if panel.frame.size != instrumentSize { panel.setContentSize(instrumentSize) }
        if interruptedHide { odometerFace?.refresh() }
        guard let screen = (attached ? owner?.currentOrTargetScreen() : nil) ?? targetScreenForShow() else { return }
        let metrics = HUDDisplayMetrics.live(for: screen, pointer: NSEvent.mouseLocation)
        let anchor = dockAnchor
        let restingOrigin = restingPoint(anchor, metrics, panel)

        activeScreenFrame = screen.frame
        activeDisplayID = HUDDisplayMetrics.displayID(for: screen)
        appliedAnchor = anchor
        lastRestingOrigin = restingOrigin

        if reduceMotion() {
            stopMotionTimer()
            motionMode = .idle
            motionPosition = restingOrigin
            motionVelocity = .zero
            place(panel, restingOrigin)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else if interruptedHide && !wasHidden {
            // Interrupt an in-progress hide smoothly from current position!
            motionPosition = panel.frame.origin
            motionVelocity = .zero
            panel.orderFrontRegardless()
            startSpring(
                to: restingOrigin,
                stiffness: HUDMotionSpec.popStiffness,
                damping: HUDMotionSpec.popDamping,
                fadeIn: true
            )
        } else {
            // Pop out from the docked edge with a crisp slight bounce.
            let startOrigin = HUDLayoutSolver.hiddenOrigin(
                for: anchor.edge,
                restingOrigin: restingOrigin,
                in: screen.frame,
                size: panel.frame.size
            )
            motionPosition = startOrigin
            motionVelocity = .zero
            place(panel, startOrigin)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            startSpring(
                to: restingOrigin,
                stiffness: HUDMotionSpec.popStiffness,
                damping: HUDMotionSpec.popDamping,
                fadeIn: true
            )
        }

        if !attached { startMonitoringEnvironment() }
    }

    private func hide() {
        cancelGlassResize()
        monitorTask?.cancel(); monitorTask = nil
        pendingSwitchTask?.cancel(); pendingSwitchTask = nil; pendingSwitchDisplayID = nil
        isSwitchingScreen = false; switchingTargetScreen = nil
        isHoveringHUD = false
        if isSpeed {
            dragOwner = nil
            if lastAttached || attached { owner?.scheduleIdleTimeoutIfNeeded() }
            speedFace?.suspend()
            details?.close()
            cooldownTask?.cancel()
            cooldownTask = nil
            cooling = false
            if let host = embeddedIn {
                embeddedIn = nil
                owner?.collapseGlass(host)
            }
        } else if glass?.speed != nil {
            glass?.unpair()
        }
        // Immediately stop rolling animation and sound when hiding begins.
        odometerFace?.suspend()
        motionGeneration += 1
        let generation = motionGeneration

        guard let panel else {
            stopMotionTimer()
            motionMode = .hidden
            isHiding = false
            return
        }
        if reduceMotion() || !panel.isVisible {
            finishHide(panel)
            return
        }

        isHiding = true
        let screenFrame = activeScreenFrame ?? panel.screen?.frame ?? NSScreen.main?.frame ?? panel.frame
        let start = panel.frame.origin
        let end = HUDLayoutSolver.hiddenOrigin(
            for: (appliedAnchor ?? dockAnchor).edge,
            restingOrigin: lastRestingOrigin ?? start,
            in: screenFrame,
            size: panel.frame.size
        )
        startRetract(from: start, to: end) { [weak self] in
            guard let self, self.motionGeneration == generation, let panel = self.panel else { return }
            self.finishHide(panel)
        }
    }

    private func finishHide(_ panel: NSPanel) {
        stopMotionTimer()
        motionMode = .hidden
        isHiding = false
        panel.orderOut(nil)
        panel.alphaValue = 1
        // Removing the counter releases its display link, observation and pending gestures.
        panel.contentView = nil
    }

    func stop() {
        observing = false
        if !isSpeed {
            store.conversations.setSpeedDemand(false)
            speedController?.stop()
            if let other = speedController?.panel { speedController?.finishHide(other) }
            speedController = nil
        }
        setVisibility(.disabled)
        lastActivity = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }

    // MARK: - Drag & Magnetic Snap

    private func handleHoverChanged(_ hovering: Bool) {
        guard visibility == .visible else { return }
        isHoveringHUD = hovering
        if hovering {
            visibilityTask?.cancel()
            visibilityTask = nil
        } else if visibility == .visible {
            scheduleIdleTimeoutIfNeeded()
        }
    }

    private func handleDragChanged() {
        if glassResize != nil { resizeGlass(animated: false, collapsing: speedController?.visibility != .visible) }
        guard let panel, panel.isVisible, !isHiding else { return }
        let pointer = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime

        if case .dragging = motionMode {
            let nextOrigin = CGPoint(x: pointer.x - dragOffset.x, y: pointer.y - dragOffset.y)
            motionPosition = nextOrigin
            place(panel, nextOrigin)
            dragSamples.append(DragSample(point: pointer, time: now))
            while dragSamples.count > 6, let first = dragSamples.first, now - first.time > 0.09 {
                dragSamples.removeFirst()
            }
        } else {
            // Interrupt any in-progress spring or screen switch cleanly.
            stopMotionTimer()
            pendingSwitchTask?.cancel(); pendingSwitchTask = nil; pendingSwitchDisplayID = nil
            isSwitchingScreen = false; switchingTargetScreen = nil
            visibilityTask?.cancel(); visibilityTask = nil

            motionMode = .dragging
            motionVelocity = .zero
            panel.alphaValue = 1
            let currentOrigin = panel.frame.origin
            motionPosition = currentOrigin
            dragOffset = CGPoint(x: pointer.x - currentOrigin.x, y: pointer.y - currentOrigin.y)
            dragSamples = [DragSample(point: pointer, time: now)]
        }
    }

    private func handleDragEnded() {
        guard case .dragging = motionMode, let panel else { return }
        let velocity = computeDragVelocity()
        dragSamples.removeAll(keepingCapacity: true)

        let currentOrigin = panel.frame.origin
        let projectedCenter = CGPoint(
            x: currentOrigin.x + velocity.dx * HUDMotionSpec.releaseProjection + panel.frame.width / 2,
            y: currentOrigin.y + velocity.dy * HUDMotionSpec.releaseProjection + panel.frame.height / 2
        )
        guard let targetScreen = screenContainingOrNearest(to: projectedCenter) else {
            motionMode = .idle
            scheduleIdleTimeoutIfNeeded()
            return
        }

        let metrics = HUDDisplayMetrics.live(for: targetScreen, pointer: NSEvent.mouseLocation)
        let newAnchor = HUDLayoutSolver.snap(from: currentOrigin, velocity: velocity, in: metrics, size: panel.frame.size)
        let targetOrigin = HUDLayoutSolver.origin(for: newAnchor, in: metrics, size: panel.frame.size)

        activeScreenFrame = targetScreen.frame
        activeDisplayID = HUDDisplayMetrics.displayID(for: targetScreen)
        appliedAnchor = newAnchor
        lastRestingOrigin = targetOrigin
        dockAnchor = newAnchor
        if let displayID = activeDisplayID {
            displayPin = displayID
        }

        if reduceMotion() {
            motionPosition = targetOrigin
            motionVelocity = .zero
            motionMode = .idle
            place(panel, targetOrigin)
            panel.alphaValue = 1
        } else {
            let snap = HUDLayoutSolver.magneticSnapParameters(
                from: currentOrigin,
                to: targetOrigin,
                releaseVelocity: velocity
            )
            motionPosition = currentOrigin
            motionVelocity = snap.initialVelocity
            startSpring(to: targetOrigin, stiffness: snap.stiffness, damping: snap.damping, fadeIn: false)
        }
        scheduleIdleTimeoutIfNeeded()
        speedController?.repositionSpeed()
    }

    private func computeDragVelocity() -> CGVector {
        guard dragSamples.count >= 2, let first = dragSamples.first, let last = dragSamples.last else {
            return .zero
        }
        let dt = max(0.016, last.time - first.time)
        return CGVector(dx: (last.point.x - first.point.x) / dt, dy: (last.point.y - first.point.y) / dt)
    }

    // MARK: - Placement, Screen Switching & Dynamic Dodge

    private func moveToAnchor(_ anchor: HUDDockAnchor, animated: Bool, useDodgeCurve: Bool = false) {
        guard let panel, panel.isVisible, !isHiding else { return }
        guard let screen = currentOrTargetScreen() else { return }
        let metrics = HUDDisplayMetrics.live(
            for: screen,
            pointer: NSEvent.mouseLocation,
            dockWasRevealed: dockWasRevealed,
            menuWasRevealed: menuWasRevealed
        )
        let target = restingPoint(anchor, metrics, panel)

        activeScreenFrame = screen.frame
        activeDisplayID = HUDDisplayMetrics.displayID(for: screen)
        appliedAnchor = anchor
        lastRestingOrigin = target

        if !animated || reduceMotion() {
            stopMotionTimer()
            motionPosition = target
            motionVelocity = .zero
            motionMode = .idle
            place(panel, target)
            panel.alphaValue = 1
            speedController?.repositionSpeed()
        } else {
            let stiffness = useDodgeCurve ? HUDMotionSpec.dodgeStiffness : HUDMotionSpec.snapStiffness
            let damping = useDodgeCurve ? HUDMotionSpec.dodgeDamping : HUDMotionSpec.snapDamping
            if case .spring(let existingTarget, _, _, false) = motionMode,
               hypot(existingTarget.x - target.x, existingTarget.y - target.y) < 0.5 {
                return
            }
            motionPosition = panel.frame.origin
            startSpring(to: target, stiffness: stiffness, damping: damping, fadeIn: false)
        }
    }

    private func handleScreenParametersChanged() {
        speedController?.handleScreenParametersChanged()
        lastEnvironmentTick = nil
        guard visibility == .visible, let panel, panel.isVisible, !isHiding else { return }
        if case .dragging = motionMode { return }
        if isSwitchingScreen { return }
        let sameDisplayFrame = currentOrTargetScreen()?.frame == activeScreenFrame
        moveToAnchor(dockAnchor, animated: sameDisplayFrame && !reduceMotion(), useDodgeCurve: true)
    }

    private func startMonitoringEnvironment() {
        monitorTask?.cancel()
        lastEnvironmentTick = nil
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let fastPoll = self.evaluateEnvironmentTick()
                let interval: Duration = fastPoll ? .milliseconds(80) : .milliseconds(250)
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }

    /// Returns `true` when pointer is near an auto-hidden Dock or menu bar so we can sample more responsively.
    @discardableResult
    private func evaluateEnvironmentTick() -> Bool {
        guard let panel, panel.isVisible, !isHiding else { return false }
        if case .dragging = motionMode { return false }
        if glassResize != nil || attached || details != nil || (speedController?.details != nil && preferences.grouped) { return false }

        let pointer = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let dockCacheVersion = HUDDisplayMetrics.dockCacheVersion

        if !dockWasRevealed, !menuWasRevealed, pendingSwitchDisplayID == nil, !isSwitchingScreen,
           let screen = currentOrTargetScreen(),
           let previous = lastEnvironmentTick {
            let staticUnchanged = previous.screenCount == screens.count
                && previous.screenFrame == screen.frame
                && previous.visibleFrame == screen.visibleFrame
                && previous.anchor == dockAnchor
                && previous.followPointer == preferences.followPointer
                && previous.dockCacheVersion == dockCacheVersion
            if staticUnchanged && (previous.pointer == pointer || (!preferences.followPointer && !lastDockAutoHidden && !lastMenuBarAutoHidden)) {
                return false
            }
        }

        // 1. Pointer-following screen switch (with 120ms hysteresis).
        if preferences.followPointer,
           let pointerIndex = Self.activeScreenIndex(pointer: pointer, frames: screens.map(\.frame)) {
            let pointerScreen = screens[pointerIndex]
            let pointerDisplayID = HUDDisplayMetrics.displayID(for: pointerScreen)

            if pointerScreen.frame != activeScreenFrame {
                if pendingSwitchDisplayID != pointerDisplayID {
                    pendingSwitchTask?.cancel()
                    pendingSwitchDisplayID = pointerDisplayID
                    pendingSwitchTask = Task { [weak self] in
                        do { try await Task.sleep(for: HUDMotionSpec.switchDebounce) } catch { return }
                        guard !Task.isCancelled, let self else { return }
                        self.pendingSwitchDisplayID = nil
                        self.pendingSwitchTask = nil
                        guard self.preferences.followPointer, self.visibility == .visible, !self.isHiding else { return }
                        if case .dragging = self.motionMode { return }
                        let currentScreens = NSScreen.screens
                        guard let idx = Self.activeScreenIndex(pointer: NSEvent.mouseLocation, frames: currentScreens.map(\.frame)) else { return }
                        let confirmedScreen = currentScreens[idx]
                        if confirmedScreen.frame != self.activeScreenFrame {
                            self.switchToScreen(confirmedScreen)
                        }
                    }
                }
                return true
            } else {
                cancelPointerScreenSwitch()
            }
        } else {
            pendingSwitchTask?.cancel(); pendingSwitchTask = nil; pendingSwitchDisplayID = nil
        }

        // 2. Dynamic Dock / Menu Bar avoidance on the HUD's current screen.
        let canDodge: Bool = switch motionMode {
        case .idle: true
        case .spring(_, _, _, let fadeIn): !fadeIn
        default: false
        }
        guard !isSwitchingScreen, canDodge, let screen = currentOrTargetScreen() else {
            return false
        }
        let metrics = HUDDisplayMetrics.live(
            for: screen,
            pointer: pointer,
            allScreens: screens,
            dockWasRevealed: dockWasRevealed,
            menuWasRevealed: menuWasRevealed
        )
        dockWasRevealed = metrics.dockAutoHidden && metrics.dockRect != nil
        menuWasRevealed = metrics.menuBarAutoHidden && metrics.menuBarHeight > 0
        lastDockAutoHidden = metrics.dockAutoHidden
        lastMenuBarAutoHidden = metrics.menuBarAutoHidden
        lastEnvironmentTick = EnvironmentTickState(
            pointer: pointer,
            screenCount: screens.count,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            anchor: dockAnchor,
            followPointer: preferences.followPointer,
            dockCacheVersion: dockCacheVersion
        )
        let desired = HUDLayoutSolver.origin(for: dockAnchor, in: metrics, size: panel.frame.size)
        let currentTarget: CGPoint = if case .spring(let target, _, _, _) = motionMode {
            target
        } else {
            panel.frame.origin
        }
        if hypot(desired.x - currentTarget.x, desired.y - currentTarget.y) >= 1 {
            lastRestingOrigin = desired
            if reduceMotion() {
                stopMotionTimer()
                motionPosition = desired
                motionVelocity = .zero
                motionMode = .idle
                place(panel, desired)
                speedController?.repositionSpeed()
            } else {
                motionPosition = panel.frame.origin
                startSpring(
                    to: desired,
                    stiffness: HUDMotionSpec.dodgeStiffness,
                    damping: HUDMotionSpec.dodgeDamping,
                    fadeIn: false
                )
            }
        }

        // Fast-poll only when Dock or menu bar is auto-hidden AND pointer is close to that edge or currently revealed.
        let nearAutoHiddenDock = metrics.dockAutoHidden
            && screen.frame.contains(pointer)
            && (metrics.dockRect != nil
                || (pointer.y - screen.frame.minY) <= 90
                || (pointer.x - screen.frame.minX) <= 90
                || (screen.frame.maxX - pointer.x) <= 90)
        let nearAutoHiddenMenu = metrics.menuBarAutoHidden
            && screen.frame.contains(pointer)
            && (metrics.menuBarHeight > 0 || (screen.frame.maxY - pointer.y) <= 60)
        return nearAutoHiddenDock || nearAutoHiddenMenu
    }

    private func cancelPointerScreenSwitch() {
        pendingSwitchTask?.cancel(); pendingSwitchTask = nil; pendingSwitchDisplayID = nil
        guard isSwitchingScreen else { return }
        isSwitchingScreen = false
        switchingTargetScreen = nil
        guard let panel, let rest = lastRestingOrigin else { return }
        motionPosition = panel.frame.origin
        motionVelocity = .zero
        startSpring(to: rest, stiffness: HUDMotionSpec.popStiffness, damping: HUDMotionSpec.popDamping, fadeIn: true)
    }

    private func switchToScreen(_ targetScreen: NSScreen) {
        guard let panel, panel.isVisible, !isHiding else { return }
        let anchor = dockAnchor
        let metrics = HUDDisplayMetrics.live(for: targetScreen, pointer: NSEvent.mouseLocation)
        let targetOrigin = HUDLayoutSolver.origin(for: anchor, in: metrics, size: panel.frame.size)

        if reduceMotion() {
            stopMotionTimer()
            activeScreenFrame = targetScreen.frame
            activeDisplayID = HUDDisplayMetrics.displayID(for: targetScreen)
            appliedAnchor = anchor
            lastRestingOrigin = targetOrigin
            motionPosition = targetOrigin
            motionVelocity = .zero
            motionMode = .idle
            place(panel, targetOrigin)
            panel.alphaValue = 1
            speedController?.repositionSpeed()
            return
        }

        isSwitchingScreen = true
        switchingTargetScreen = targetScreen
        motionGeneration += 1
        let generation = motionGeneration

        let oldScreenFrame = activeScreenFrame ?? panel.screen?.frame ?? panel.frame
        let start = panel.frame.origin
        let retractEnd = HUDLayoutSolver.hiddenOrigin(
            for: anchor.edge,
            restingOrigin: lastRestingOrigin ?? start,
            in: oldScreenFrame,
            size: panel.frame.size
        )

        startRetract(from: start, to: retractEnd) { [weak self] in
            guard let self, self.motionGeneration == generation, let panel = self.panel, !self.isHiding else { return }
            guard self.preferences.followPointer else {
                self.cancelPointerScreenSwitch()
                return
            }
            self.isSwitchingScreen = false
            let destination = self.switchingTargetScreen ?? targetScreen
            self.switchingTargetScreen = nil

            let freshMetrics = HUDDisplayMetrics.live(for: destination, pointer: NSEvent.mouseLocation)
            let destAnchor = self.dockAnchor
            let destResting = HUDLayoutSolver.origin(for: destAnchor, in: freshMetrics, size: panel.frame.size)
            let destStart = HUDLayoutSolver.hiddenOrigin(
                for: destAnchor.edge,
                restingOrigin: destResting,
                in: destination.frame,
                size: panel.frame.size
            )

            self.activeScreenFrame = destination.frame
            self.activeDisplayID = HUDDisplayMetrics.displayID(for: destination)
            self.appliedAnchor = destAnchor
            self.lastRestingOrigin = destResting
            self.motionPosition = destStart
            self.motionVelocity = .zero
            self.place(panel, destStart)
            panel.alphaValue = 0
            self.startSpring(
                to: destResting,
                stiffness: HUDMotionSpec.popStiffness,
                damping: HUDMotionSpec.popDamping,
                fadeIn: true
            )
        }
    }

    // MARK: - Spring & Retract Motion Driver

    private func startSpring(to target: CGPoint, stiffness: Double, damping: Double, fadeIn: Bool) {
        motionMode = .spring(target: target, stiffness: stiffness, damping: damping, fadeIn: fadeIn)
        ensureMotionTimerRunning()
    }

    private func startRetract(from start: CGPoint, to end: CGPoint, onDone: @escaping @MainActor () -> Void) {
        motionPosition = start
        motionVelocity = .zero
        motionMode = .retracting(start: start, end: end, startUptime: ProcessInfo.processInfo.systemUptime, onDone: onDone)
        ensureMotionTimerRunning()
    }

    private func ensureMotionTimerRunning() {
        lastFrameUptime = ProcessInfo.processInfo.systemUptime
        guard motionTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            // The timer below is installed exclusively on the main run loop.
            MainActor.assumeIsolated { self?.stepMotionFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        motionTimer = timer
    }

    private func stopMotionTimer() {
        motionTimer?.invalidate()
        motionTimer = nil
    }

    private func stepMotionFrame() {
        guard let panel else { stopMotionTimer(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(0.001, min(0.032, now - lastFrameUptime))
        lastFrameUptime = now

        switch motionMode {
        case .spring(let target, let stiffness, let damping, let fadeIn):
            let settled = HUDLayoutSolver.stepSpring(
                position: &motionPosition,
                velocity: &motionVelocity,
                target: target,
                stiffness: stiffness,
                damping: damping,
                dt: dt
            )
            place(panel, motionPosition)
            if fadeIn {
                panel.alphaValue = min(1, panel.alphaValue + dt / HUDMotionSpec.popAlphaDuration)
            } else {
                panel.alphaValue = 1
            }
            if settled && panel.alphaValue >= 0.999 {
                place(panel, target)
                panel.alphaValue = 1
                motionMode = .idle
                stopMotionTimer()
                speedController?.repositionSpeed()
            }

        case .retracting(let start, let end, let startUptime, let onDone):
            let elapsed = now - startUptime
            let t = min(1.0, max(0.0, elapsed / HUDMotionSpec.retractDuration))
            let ease = t * t * (0.4 + 0.6 * t)
            motionPosition = CGPoint(
                x: start.x + (end.x - start.x) * ease,
                y: start.y + (end.y - start.y) * ease
            )
            place(panel, motionPosition)
            panel.alphaValue = max(0, 1.0 - pow(t, 1.8))
            if t >= 1.0 {
                panel.alphaValue = 0
                stopMotionTimer()
                motionMode = .idle
                onDone()
            }

        case .idle, .dragging, .hidden:
            stopMotionTimer()
        }
    }

    // MARK: - Display Resolution Helpers

    // Mouse location is available without Accessibility or screen-recording permissions.
    static func activeScreenIndex(pointer: CGPoint, frames: [CGRect]) -> Int? {
        frames.firstIndex(where: { $0.contains(pointer) })
    }

    private func targetScreenForShow() -> NSScreen? {
        let screens = NSScreen.screens
        if !preferences.followPointer, let pinned = displayPin,
           let matched = screens.first(where: { HUDDisplayMetrics.displayID(for: $0) == pinned }) {
            return matched
        }
        if let index = Self.activeScreenIndex(pointer: NSEvent.mouseLocation, frames: screens.map(\.frame)) {
            return screens[index]
        }
        return NSScreen.main ?? screens.first
    }

    private func currentOrTargetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        if let activeDisplayID,
           let matched = screens.first(where: { HUDDisplayMetrics.displayID(for: $0) == activeDisplayID }) {
            return matched
        }
        return targetScreenForShow()
    }

    private func screenContainingOrNearest(to point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        if let containing = screens.first(where: { $0.frame.contains(point) }) {
            return containing
        }
        return screens.min { a, b in
            let da = hypot(point.x - a.frame.midX, point.y - a.frame.midY)
            let db = hypot(point.x - b.frame.midX, point.y - b.frame.midY)
            return da < db
        } ?? NSScreen.main
    }
}

// MARK: - Paired placement and event-driven speed demand

private extension HUDController {
    func place(_ window: NSPanel, _ origin: CGPoint) {
        window.setFrameOrigin(origin)
        if let speed = speedController, speed.attached, speed.embeddedIn == nil, speed.visibility == .visible,
           let other = speed.panel {
            other.setFrameOrigin(CGPoint(x: origin.x + speed.pairOffset.x, y: origin.y + speed.pairOffset.y))
            other.alphaValue = window.alphaValue
        }
    }

    func restingPoint(_ anchor: HUDDockAnchor, _ metrics: HUDDisplayMetrics, _ panel: NSPanel) -> CGPoint {
        guard attached, let owner, let base = owner.panel else {
            return HUDLayoutSolver.origin(for: anchor, in: metrics, size: panel.frame.size)
        }
        let edge = HUDMotionSpec.edgeInset - HUDMotionSpec.casePadding
        var bounds = metrics.screenFrame.insetBy(dx: edge, dy: edge)
        bounds = bounds.intersection(metrics.visibleFrame)
        let frame = CGRect(origin: owner.lastRestingOrigin ?? base.frame.origin, size: base.frame.size)
        let point = HUDLayoutSolver.pairedSpeedOrigin(odometer: frame, speed: panel.frame.size,
                                                     anchor: anchor, mode: preferences.pairing, bounds: bounds)
        pairOffset = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        return point
    }

    // Only the odometer's window exists on screen while glass instruments are paired.
    func syncGlassPlacement() -> Bool {
        if let host = mergeHost {
            if embeddedIn !== host || host.pairing != preferences.pairing || host.speed == nil {
                embedSpeed(in: host)
                renderSpeed()
            }
            return true
        }
        if embeddedIn != nil || (visibility == .visible && panel?.isVisible != true) {
            details?.close()
            embeddedIn?.unpair()
            embeddedIn = nil
            if owner?.glass != nil { owner?.resizeGlass(animated: false) }
            show()
            renderSpeed()
        }
        return false
    }

    func embedSpeed(in host: GlassHUDView) {
        guard let owner else { return }
        if embeddedIn !== host {
            details?.close()
            monitorTask?.cancel()
            monitorTask = nil
            cancelPointerScreenSwitch()
            stopMotionTimer()
            speedFace?.suspend()
            if let panel { finishHide(panel) }
            embeddedIn?.unpair()
            embeddedIn = host
            isHoveringHUD = false
        }
        theme = .liquidGlass
        compact = preferences.compact
        lastAttached = true
        lastPair = preferences.pairing
        let inserting = host.speed == nil
        host.soloWidth = owner.glassWidth
        host.pair(host.speed ?? makeSpeedFace(), mode: preferences.pairing)
        owner.resizeGlass(animated: inserting)
    }

    func collapseGlass(_ host: GlassHUDView) {
        guard glass === host, visibility == .visible, !isHiding else {
            host.unpair()
            return
        }
        host.speed?.suspend()
        resizeGlass(animated: true, collapsing: true)
    }

    func cancelGlassResize() {
        glassResize?.cancel()
        glassResize = nil
        glassTarget = nil
    }

    func resizeGlass(animated: Bool, collapsing: Bool = false) {
        guard let host = glass, let panel, let screen = currentOrTargetScreen(),
              visibility == .visible, !isHiding else { return }
        cancelGlassResize()
        let size = GlassHUDView.size(width: glassWidth, compact: compact, pair: collapsing ? nil : host.pairing)
        let metrics = HUDDisplayMetrics.live(for: screen, pointer: NSEvent.mouseLocation)
        let origin = HUDLayoutSolver.origin(for: dockAnchor, in: metrics, size: size)
        let target = CGRect(origin: origin, size: size)
        let initial = panel.frame
        let moving = animated && !reduceMotion() && initial.size != size && panel.isVisible && panel.alphaValue > 0.99
        stopMotionTimer()
        motionMode = .idle
        motionVelocity = .zero
        motionPosition = origin
        lastRestingOrigin = origin
        panel.alphaValue = 1
        guard moving else {
            if collapsing { host.unpair() }
            panel.setFrame(target, display: true)
            return
        }
        glassTarget = size
        glassResize = Task { @MainActor [weak self, weak panel, weak host] in
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled, let self, let panel, let host {
                let t = min(1, (ProcessInfo.processInfo.systemUptime - start) / 0.38)
                let progress = 1 - (1 + 8 * t) * exp(-8 * t)
                func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * progress).rounded() }
                let frame = CGRect(x: mix(initial.minX, origin.x), y: mix(initial.minY, origin.y),
                                   width: mix(initial.width, size.width), height: mix(initial.height, size.height))
                if frame == target || t >= 1 || reduceMotion() {
                    if collapsing { host.unpair() }
                    panel.setFrame(target, display: true)
                    glassResize = nil
                    glassTarget = nil
                    return
                }
                if panel.frame != frame { panel.setFrame(frame, display: true) }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }

    func repositionSpeed() {
        guard isSpeed, visibility == .visible, !isHiding else { return }
        if case .dragging = motionMode { return }
        if syncGlassPlacement() { return }
        if lastAttached && !attached { owner?.scheduleIdleTimeoutIfNeeded() }
        let resized = panel?.frame.size != instrumentSize
        if resized { panel?.setContentSize(instrumentSize) }
        lastAttached = attached
        lastPair = preferences.pairing
        if attached {
            monitorTask?.cancel()
            monitorTask = nil
            cancelPointerScreenSwitch()
            activeDisplayID = owner?.activeDisplayID
            activeScreenFrame = owner?.activeScreenFrame
        } else if monitorTask == nil {
            if let screen = targetScreenForShow() {
                activeDisplayID = HUDDisplayMetrics.displayID(for: screen)
                activeScreenFrame = screen.frame
            }
            startMonitoringEnvironment()
        }
        moveToAnchor(dockAnchor, animated: !resized && !reduceMotion())
    }

    func observeSpeed() {
        guard observing else { return }
        let enabled = withObservationTracking {
            let enabled = preferences.speedEnabled
            if enabled {
                _ = instrumentSize
                _ = preferences.grouped
                _ = preferences.pairing
                _ = preferences.followPointer
                _ = dockAnchor
                speedReading = SpeedHUDReading(store.conversations.live)
            }
            return enabled
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSpeed() }
        }
        store.conversations.setSpeedDemand(enabled && visibility != .snoozed, details: details != nil)
        guard enabled else {
            if visibility != .disabled { setVisibility(.disabled) }
            speedReading = SpeedHUDReading([])
            return
        }
        guard visibility != .snoozed else { return }
        refreshSpeed()
    }

    func refreshSpeed() {
        if !speedReading.sessions.isEmpty {
            cooling = false
            cooldownTask?.cancel()
            cooldownTask = nil
            if visibility != .visible {
                lastAttached = attached
                lastPair = preferences.pairing
                setVisibility(.visible)
            }
        } else if visibility == .visible && !cooling {
            cooling = true
            cooldown.begin()
            scheduleCooldown()
        }
        guard visibility == .visible else { return }
        if !preferences.followPointer && (wasFollowingPointer || displayPin == nil) {
            cancelPointerScreenSwitch()
            if !attached, let activeDisplayID { displayPin = activeDisplayID }
        }
        wasFollowingPointer = preferences.followPointer
        if syncGlassPlacement() {
            renderSpeed()
            return
        }
        if let panel, theme != preferences.theme || (theme == .liquidGlass && compact != preferences.compact) {
            speedFace?.suspend()
            panel.contentView = nil
            installFace(panel)
        }
        if panel?.frame.size != instrumentSize || lastPair != preferences.pairing || lastAttached != attached || appliedAnchor != dockAnchor {
            repositionSpeed()
        }
        renderSpeed()
    }

    func renderSpeed() {
        let rows = speedReading.sessions
        speedFace?.update(
            speed: speedReading.speed, count: rows.count,
            colors: rows.prefix(5).map { WorkspaceStyle.toolColor($0.client) },
            fast: speedReading.fast, cooling: cooling)
        details?.update(speedReading)
    }

    func scheduleCooldown() {
        cooldownTask?.cancel()
        cooldownTask = nil
        guard cooling, visibility == .visible else { return }
        let now = ProcessInfo.processInfo.systemUptime
        cooldown.pause(at: now)
        guard !isHoveringHUD, details == nil, dragOwner == nil else { return }
        let remaining = cooldown.resume(at: now)
        cooldownTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard let self, cooling else { return }
            setVisibility(.idle)
        }
    }

    func snoozeSpeed(_ duration: Duration) {
        setVisibility(.snoozed)
        store.conversations.setSpeedDemand(false)
        visibilityTask = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self, observing, preferences.speedEnabled else { return }
            visibility = .idle
            store.conversations.setSpeedDemand(true)
            speedReading = SpeedHUDReading(store.conversations.live)
            refreshSpeed()
        }
    }

    func makeSpeedFace() -> MechanicalSpeedView {
        let face = MechanicalSpeedView(preferences: preferences)
        face.onClick = { [weak self] in self?.toggleDetails() }
        face.onMultiClickBegan = { [weak self] in self?.details?.close() }
        face.onDoubleClick = { [weak self] in
            self?.details?.close()
            (NSApp.delegate as? AppDelegate)?.showConversation(nil)
        }
        face.onDismiss = { [weak self] in
            guard let self, preferences.dismissal != .ignore else { return }
            if preferences.grouped { owner?.dismissFromHUD() }
            else if let duration = preferences.dismissal.duration { snoozeSpeed(duration) }
            else { preferences.speedEnabled = false }
        }
        face.onHoverChanged = { [weak self] inside in
            guard let self, visibility == .visible else { return }
            isHoveringHUD = inside
            scheduleCooldown()
            if attached { owner?.scheduleIdleTimeoutIfNeeded() }
        }
        face.onDragBegan = { [weak self] in
            guard let self else { return }
            details?.close()
            dragOwner = attached ? owner : self
            scheduleCooldown()
            dragOwner?.handleDragChanged()
        }
        face.onDragChanged = { [weak self] in self?.dragOwner?.handleDragChanged() }
        face.onDragEnded = { [weak self] in
            self?.dragOwner?.handleDragEnded()
            self?.dragOwner = nil
            self?.scheduleCooldown()
        }
        return face
    }

    func toggleDetails() {
        if let details { details.close(); return }
        guard let panel = embeddedIn?.window as? NSPanel ?? panel else { return }
        let popup = SpeedHUDDetails(anchor: panel) { [weak self] in
            guard let self else { return }
            details = nil
            if attached { owner?.scheduleIdleTimeoutIfNeeded() }
            store.conversations.setSpeedDemand(observing && preferences.speedEnabled && visibility != .snoozed)
            scheduleCooldown()
        }
        details = popup
        if attached { owner?.scheduleIdleTimeoutIfNeeded() }
        store.conversations.setSpeedDemand(true, details: true)
        scheduleCooldown()
        popup.update(speedReading)
    }
}

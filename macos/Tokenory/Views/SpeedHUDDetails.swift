// [INPUT]: Active root sessions, their confirmed children and the speed panel's screen location.
// [OUTPUT]: Logo-only tool identification and color-coded waiting durations and live breakdown in the same native glass shell as the menu.
// [POS]: The speed controller owns visibility, data demand and the paused cooldown.
import AppKit

@MainActor
final class SpeedHUDDetails {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private weak var anchor: NSPanel?
    private let panel: NSPanel
    private let scroll = NSScrollView()
    private let document = TopView(frame: .zero)
    private let width: CGFloat = 308
    private let dismissed: () -> Void
    private var outside: Any?
    private var local: Any?
    private var expanded = Set<UsageConversation.ID>()
    private var reading = SpeedHUDReading([])
    private var closed = false
    private var waitTick: Task<Void, Never>?

    init(anchor: NSPanel, dismissed: @escaping () -> Void) {
        self.anchor = anchor
        self.dismissed = dismissed
        let content = TopView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        panel = Panel(contentRect: content.bounds, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
        panel.identifier = .init("speed-hud-details")
        panel.title = L("conversation.throughput")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .fullScreenNone]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = document
        scroll.frame = content.bounds.insetBy(dx: 8, dy: 10)
        scroll.autoresizingMask = [.width, .height]
        content.addSubview(scroll)
        let surface = MenuBarSurface(content: content)
        panel.hasShadow = !surface.usesGlass
        panel.contentView = surface
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outside = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.close() }
        local = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { close(); return nil }
            } else if event.window !== self.panel && event.window !== self.anchor {
                close()
            }
            return event
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        waitTick?.cancel()
        if let local { NSEvent.removeMonitor(local) }
        if let outside { NSEvent.removeMonitor(outside) }
        local = nil
        outside = nil
        panel.orderOut(nil)
        panel.contentView = nil
        dismissed()
    }

    func update(_ next: SpeedHUDReading) {
        guard let anchor, let screen = anchor.screen, !closed else { close(); return }
        reading = next
        waitTick?.cancel()
        let now = Int64(Date.now.timeIntervalSince1970 * 1000)
        if let delay = next.waitingSince.values.map({ 60_000 - max(0, now - $0) % 60_000 }).min() {
            waitTick = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                update(SpeedHUDReading(reading.sessions))
            }
        }
        let viewport = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let oldY = scroll.contentView.bounds.minY
        let w = width - 16
        var y: CGFloat = 0
        document.subviews.forEach { $0.removeFromSuperview() }
        func text(_ value: String, _ rect: CGRect, size: CGFloat = 12, secondary: Bool = false,
                  number: Bool = false, tint: NSColor? = nil) {
            let field = UI.label(value, size, secondary ? .regular : .medium,
                                 .white.withAlphaComponent(secondary ? 0.68 : 0.96))
            if let tint { field.textColor = tint }
            if number {
                field.font = .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
                field.alignment = .right
            }
            field.lineBreakMode = .byTruncatingTail
            field.frame = rect
            if field.intrinsicContentSize.width > rect.width { field.toolTip = value }
            document.addSubview(field)
        }
        func rate(_ speed: Double?, fast: Bool = false, at top: CGFloat) -> String {
            let value = speed.map { String(format: "%.0f tok/s", $0.rounded()) } ?? L("hud.waiting")
            text(value, CGRect(x: w-99, y: top, width: 88, height: 18), number: true)
            if fast {
                let bolt = FastMark("hud.live.fast")
                bolt.frame = CGRect(x: w-109, y: top+1, width: 12, height: 14)
                document.addSubview(bolt)
            }
            return value
        }
        func action(_ label: String, height: CGFloat, handler: @escaping () -> Void) -> ActionButton {
            let button = ActionButton("", action: handler)
            button.isBordered = false
            button.frame = CGRect(x: 0, y: y, width: w, height: height)
            button.setAccessibilityLabel(label)
            document.addSubview(button)
            y += height
            return button
        }
        for session in next.sessions {
            let tool = clientName(session.client)
            let id = session.conversationID
            let icon = BrandIcon(name: session.client, kind: .tool)
            if icon.image?.isTemplate == true { icon.contentTintColor = .white.withAlphaComponent(0.96) }
            icon.frame.origin = CGPoint(x: 10, y: y+10)
            icon.setAccessibilityElement(false)
            document.addSubview(icon)
            let value: String
            if let since = next.waitingSince[id] {
                let duration = Duration.seconds(max(0, now - since) / 1000)
                value = LF("hud.stall.waiting", duration.formatted(.units(allowed: [.minutes], width: .abbreviated,
                    fractionalPart: .hide(rounded: .down)).locale(Localization.locale)))
                let color: NSColor = next.stalled[id] == nil ? .systemOrange : .systemRed
                let width = min(150, ceil((value as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)]).width) + 4)
                text(session.name, CGRect(x: 34, y: y+8, width: w-width-64, height: 18), size: 13)
                text(value, CGRect(x: w-width-11, y: y+8, width: width, height: 18), number: true, tint: color)
                if session.fast == true {
                    let bolt = FastMark("hud.live.fast")
                    bolt.frame = CGRect(x: w-width-24, y: y+9, width: 12, height: 14)
                    document.addSubview(bolt)
                }
            } else {
                text(session.name, CGRect(x: 34, y: y+8, width: w-148, height: 18), size: 13)
                value = rate(session.speed, fast: session.fast == true, at: y+8)
            }
            let button = action([tool, session.name, value].joined(separator: ", "), height: 34) { [weak self] in
                self?.close()
                openConversation(id)
            }
            button.toolTip = session.name
            guard let children = session.children, !children.isEmpty else { continue }
            let show = expanded.contains(id)
            let label = LF("hud.children", Int64(children.count))
            text(label, CGRect(x: 48, y: y+3, width: w-64, height: 18), secondary: true)
            let arrow = NSImageView(image: UI.line(show ? .chevronDown : .chevronRight, size: 11))
            arrow.contentTintColor = .secondaryLabelColor
            arrow.frame = CGRect(x: 31, y: y+5, width: 12, height: 12)
            document.addSubview(arrow)
            let disclosure = action(label, height: 24) { [weak self] in
                guard let self else { return }
                if show { expanded.remove(id) } else { expanded.insert(id) }
                update(reading)
            }
            disclosure.setAccessibilityExpanded(show)
            if show {
                for child in children {
                    let name = child.name ?? L("hud.child") + " · " + String(child.id.suffix(6))
                    text(name, CGRect(x: 48, y: y+3, width: w-161, height: 18), secondary: true)
                    _ = rate(child.speed, fast: child.fast, at: y+3)
                    y += 24
                }
            }
        }
        if next.sessions.isEmpty {
            text(L("hud.finished"), CGRect(x: 12, y: 5, width: w-24, height: 18))
            y = 28
        } else {
            let divider = NSBox(frame: CGRect(x: 10, y: y+4, width: w-20, height: 1))
            divider.boxType = .separator
            document.addSubview(divider)
            text(L("hud.liveTotal"), CGRect(x: 10, y: y+14, width: 150, height: 18), size: 13)
            _ = rate(next.speed, at: y+14)
            y += 36
        }
        document.frame = CGRect(x: 0, y: 0, width: w, height: y)
        let a = anchor.frame
        let above = viewport.maxY - a.maxY - 4
        let below = a.minY - viewport.minY - 4
        let h = min(y+20, max(above, below))
        let x = min(max(a.midX-width/2, viewport.minX), viewport.maxX-width)
        let top = above >= below ? a.maxY+4 : a.minY-4-h
        panel.setFrame(CGRect(x: round(x), y: round(top), width: width, height: h), display: true)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: min(oldY, max(0, y-h+20))))
        scroll.reflectScrolledClipView(scroll.contentView)
        if !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
    }
}

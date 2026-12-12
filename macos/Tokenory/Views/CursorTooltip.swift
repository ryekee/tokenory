// [INPUT]: A native anchor, selected mark and pointer in anchor coordinates.
// [OUTPUT]: A non-interactive readout hosted above the window content.
// [POS]: Shared dwell, compact estimate measurement and pointer placement for dashboard readouts.
import AppKit
import Observation

/// The target drives immediate focus. Grouped labels can stay visible while crossing a gap.
@MainActor @Observable
final class HoverDwell<Target: Equatable & Sendable> {
    static var standardDelay: Duration { .milliseconds(150) }
    static var calendarDelay: Duration { .milliseconds(240) }
    static var labelDelay: Duration { .milliseconds(500) }
    static var groupedLabels: HoverDwell { .init(delay: labelDelay, groupReentry: .milliseconds(400)) }

    private(set) var target: Target?
    private(set) var readoutTarget: Target?
    private let delay: Duration
    private let groupReentry: Duration?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var reentryDeadline: ContinuousClock.Instant?

    init(delay: Duration = HoverDwell.standardDelay, groupReentry: Duration? = nil) {
        self.delay = delay
        self.groupReentry = groupReentry
    }

    func update(_ next: Target?, withinGroup: Bool = false) {
        guard target != next || (next == nil && !withinGroup && readoutTarget != nil) else { return }
        pending?.cancel()
        pending = nil
        target = next

        let now = ContinuousClock.now
        if let groupReentry, readoutTarget != nil {
            if next != nil || withinGroup {
                if let next { readoutTarget = next }
                return
            }
            reentryDeadline = now + groupReentry
        }
        let canReenter = reentryDeadline.map { now < $0 } ?? false
        if let next, canReenter {
            reentryDeadline = nil
            readoutTarget = next
            return
        }
        if readoutTarget != nil { readoutTarget = nil }
        guard let next else { return }

        let deadline = now + delay
        pending = Task { [weak self] in
            do { try await Task.sleep(until: deadline) } catch { return }
            guard !Task.isCancelled, let self else { return }
            readoutTarget = next
            pending = nil
        }
    }

    func reset() {
        update(nil)
        reentryDeadline = nil
    }
}

enum CursorTooltipLayout {
    /// Uses AppKit window coordinates (positive y points up).
    static func frame(size: CGSize, pointer: CGPoint, mark: CGRect, bounds: CGRect, aboveLeading: Bool = false) -> CGRect {
        let gap: CGFloat = 9
        let area = bounds.insetBy(dx: 4, dy: 4)
        let w = min(size.width, max(0, area.width))
        let h = min(size.height, max(0, area.height))
        func clamp(_ n: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(n, low), high) }
        if aboveLeading {
            let x = clamp(mark.minX, area.minX, area.maxX - w)
            let above = mark.maxY + gap
            if above + h <= area.maxY { return CGRect(x: x, y: above, width: w, height: h) }
            let below = mark.minY - gap - h
            if below >= area.minY { return CGRect(x: x, y: below, width: w, height: h) }
        }
        let top = clamp(pointer.y + 5 - h, area.minY, area.maxY - h)
        let right = max(mark.maxX, pointer.x) + gap
        let left = min(mark.minX, pointer.x) - gap - w
        if right + w <= area.maxX { return CGRect(x: right, y: top, width: w, height: h) }
        if left >= area.minX { return CGRect(x: left, y: top, width: w, height: h) }

        let x = clamp(pointer.x - w / 2, area.minX, area.maxX - w)
        let below = min(mark.minY, pointer.y) - gap - h
        if below >= area.minY { return CGRect(x: x, y: below, width: w, height: h) }
        let above = max(mark.maxY, pointer.y) + gap
        if above + h <= area.maxY { return CGRect(x: x, y: above, width: w, height: h) }

        // A very wide mark in a small window can occupy every candidate. Protect the cursor first.
        let edges = [
            CGRect(x: area.maxX - w, y: top, width: w, height: h),
            CGRect(x: area.minX, y: top, width: w, height: h),
            CGRect(x: x, y: area.maxY - h, width: w, height: h),
            CGRect(x: x, y: area.minY, width: w, height: h),
        ]
        return edges.max { a, b in
            func clearance(_ rect: CGRect) -> CGFloat {
                max(rect.minX - pointer.x, pointer.x - rect.maxX, rect.minY - pointer.y, pointer.y - rect.maxY)
            }
            return clearance(a) < clearance(b)
        } ?? .zero
    }

    static func textWidth(_ string: String) -> CGFloat {
        ceil(
            (string as NSString).size(withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            ]).width)
    }

    static func summaryWidth(names: [String], tokens: Int64, cost: Double?, partial: Bool) -> CGFloat {
        let tokensWidth = max(textWidth("Tokens"), textWidth(tokens.formatted(.number.locale(Localization.locale))))
        let costWidth = max(textWidth("USD"), textWidth((partial ? "≈" : "") + usd(cost)))
        if names.isEmpty {
            let label = max(textWidth(L("cost.estimate")), textWidth(L("cost.known")))
            return max(146, label + max(tokensWidth, costWidth) + 10)
        }
        let name = min(160, names.map(textWidth).max() ?? 0)
        return max(160, name + tokensWidth + costWidth + 34)
    }
}

/// A sibling of the scrollable content. Hit testing always continues to the original view.
@MainActor final class CursorTooltip {
    private final class Surface: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            WorkspaceStyle.surface.setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.stroke()
        }
    }
    private weak var anchor: NSView?
    private let surface = Surface()
    private var content: NSView?
    private var idealSize = CGSize.zero
    private var aboveLeading = false

    func show(_ content: NSView, in anchor: NSView, at point: CGPoint, avoiding mark: CGRect? = nil, aboveLeading: Bool = false) {
        guard let host = anchor.window?.contentView else {
            hide()
            return
        }
        self.anchor = anchor
        self.aboveLeading = aboveLeading
        if self.content !== content {
            let fitting = content.fittingSize
            let intrinsic = content.intrinsicContentSize
            idealSize = CGSize(
                width: ceil(max(fitting.width, intrinsic.width, content.frame.width)) + 20,
                height: ceil(max(fitting.height, intrinsic.height, content.frame.height)) + 16)
            self.content?.removeFromSuperview()
            self.content = content
            surface.addSubview(content)
        }
        if surface.superview !== host {
            surface.identifier = .init("Tokenory.cursorTooltip")
            surface.setAccessibilityElement(false)
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 9
            shadow.shadowColor = .black.withAlphaComponent(0.14)
            shadow.shadowOffset = .init(width: 0, height: -2)
            surface.wantsLayer = true
            surface.shadow = shadow
            host.addSubview(surface, positioned: .above, relativeTo: nil)
        }
        move(to: point, avoiding: mark)
    }
    func move(to point: CGPoint, avoiding mark: CGRect? = nil) {
        guard let host = surface.superview, let anchor, let content, let window = anchor.window, window === host.window else {
            hide()
            return
        }
        let p = anchor.convert(point, to: nil)
        let m = mark.map { anchor.convert($0, to: nil) } ?? CGRect(origin: p, size: .zero)
        let bounds = host.convert(host.bounds, to: nil).intersection(window.contentLayoutRect)
        let frame = CursorTooltipLayout.frame(size: idealSize, pointer: p, mark: m, bounds: bounds, aboveLeading: aboveLeading)
        let origin = host.convert(frame, from: nil).origin
        surface.frame = CGRect(origin: origin, size: frame.size)
        let contentFrame = surface.bounds.insetBy(dx: 10, dy: 8)
        if content.frame != contentFrame { content.frame = contentFrame }
    }
    func hide() {
        surface.removeFromSuperview()
        content?.removeFromSuperview()
        content = nil
        anchor = nil
    }
    isolated deinit { surface.removeFromSuperview() }
}

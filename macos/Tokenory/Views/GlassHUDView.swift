// [INPUT]: Transparent instrument faces, layout and desktop accessibility settings.
// [OUTPUT]: One menu-bar glass surface for a solo or combined HUD, with a single faded divider.
// [POS]: HUDController owns the window and lifecycle. Both faces retain their original gestures.
import AppKit

@MainActor
final class GlassHUDView: NSView {
    static func minimumWidth(_ compact: Bool) -> CGFloat { compact ? 184 : 216 }
    static func extraWidth(_ compact: Bool) -> CGFloat { compact ? 160 : 176 }
    static func soloHeight(_ compact: Bool) -> CGFloat { compact ? 42 : 54 }
    static func speedHeight(_ compact: Bool) -> CGFloat { compact ? 40 : 44 }

    static func size(width: CGFloat, compact: Bool, pair: HUDPairing?) -> CGSize {
        CGSize(width: width + 10 + (pair == .sideBySide ? extraWidth(compact) : 0),
               height: soloHeight(compact) + 10 + (pair == .stacked ? speedHeight(compact) : 0))
    }

    // A floating panel can cross light and dark windows without changing appearance.
    private static let shading = MenuBarGlassFeather(startOpacity: 0.24, floorOpacity: 0.24)
    private let compact: Bool
    private(set) var surface: MenuBarSurface
    let odometer: MechanicalHUDView?
    private(set) var speed: MechanicalSpeedView?
    private(set) var pairing: HUDPairing?
    private let divider = CAGradientLayer()
    private var speedRegion = CGRect.zero
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(size: CGSize, compact: Bool, odometer: MechanicalHUDView? = nil, speed: MechanicalSpeedView? = nil) {
        self.compact = compact
        soloWidth = Self.minimumWidth(compact)
        self.odometer = odometer
        self.speed = speed
        let rect = CGRect(origin: .zero, size: size)
        surface = MenuBarSurface(content: NSView(frame: rect.insetBy(dx: 5, dy: 5)), feather: Self.shading)
        super.init(frame: rect)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        addSubview(surface)
        if let odometer { addSubview(odometer) }
        if let speed { addSubview(speed) }
        divider.zPosition = 5
        layer?.addSublayer(divider)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        arrange()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func refreshMaterial() {
        surface.removeFromSuperview()
        surface = MenuBarSurface(content: NSView(frame: bounds.insetBy(dx: 5, dy: 5)), feather: Self.shading)
        addSubview(surface, positioned: .below, relativeTo: nil)
        window?.hasShadow = !surface.usesGlass
        arrange()
    }

    func pair(_ face: MechanicalSpeedView, mode: HUDPairing) {
        if speed !== face {
            speed?.removeFromSuperview()
            speed = face
            addSubview(face)
        }
        pairing = mode
        arrange()
    }

    func unpair() {
        guard odometer != nil else { return }
        speed?.suspend()
        speed?.removeFromSuperview()
        speed = nil
        pairing = nil
        arrange()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    private func arrange() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let shell = bounds.insetBy(dx: 5, dy: 5)
        surface.frame = shell
        divider.contentsScale = window?.backingScaleFactor ?? 2
        let pixel = 1 / divider.contentsScale
        var odo = bounds
        var live = bounds
        var fraction: CGFloat = 1
        switch pairing {
        case .stacked:
            odo.size.height = Self.soloHeight(compact) + 10
            odo.origin.y = bounds.height - odo.height
            live.size.height = Self.speedHeight(compact) + 10
            live.origin.y = odo.minY - Self.speedHeight(compact)
            fraction = max(0, min(1, odo.minY / Self.speedHeight(compact)))
            speedRegion = CGRect(x: shell.minX, y: shell.minY, width: shell.width, height: odo.minY)
            divider.frame = CGRect(x: shell.minX + 9, y: speedRegion.maxY, width: shell.width - 18, height: pixel)
            divider.endPoint = CGPoint(x: 1, y: 0.5)
            divider.startPoint = CGPoint(x: 0, y: 0.5)
        case .sideBySide:
            let extraWidth = Self.extraWidth(compact)
            let offset = max(0, min(extraWidth, shell.width - soloWidth))
            odo.origin.x = offset
            odo.size.width -= offset
            live.size.width = extraWidth + 10
            live.origin.x = offset - extraWidth
            fraction = offset / extraWidth
            speedRegion = CGRect(x: shell.minX, y: shell.minY, width: offset, height: shell.height)
            divider.frame = CGRect(x: speedRegion.maxX, y: shell.minY + 7, width: pixel, height: shell.height - 14)
            divider.startPoint = CGPoint(x: 0.5, y: 0)
            divider.endPoint = CGPoint(x: 0.5, y: 1)
        default:
            speedRegion = odometer == nil ? shell : .zero
        }
        let ink = NSColor.white.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.42 : 0.22)
        divider.colors = [NSColor.clear.cgColor, ink.cgColor, ink.cgColor, NSColor.clear.cgColor]
        divider.locations = [0, 0.22, 0.78, 1]
        divider.opacity = pairing == nil ? 0 : Float(fraction)
        odometer?.frame = odo
        speed?.frame = live
        speed?.alphaValue = fraction
    }

    var soloWidth: CGFloat
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.insetBy(dx: 5, dy: 5).contains(local) else { return nil }
        if speedRegion.contains(local) { return speed }
        return odometer
    }
}

// [INPUT] Selected year, active days and the action to open chapter one.
// [OUTPUT] A bilingual cover with independent falling and changing glyphs.
// [POS] AppKit annual recap stage. Animation is scoped to visible windows.
import AppKit
import QuartzCore

final class AnnualRecapCover: NSView {
    private let yearLabel: NSTextField
    private let heading: NSTextField
    private let detail: NSTextField
    private let start: ActionButton
    private let field = CALayer()
    private let shade = CAGradientLayer()
    private var streams: [CALayer] = []
    private lazy var frames = (0..<6).map { Self.makeFrames($0) }
    private var running = false

    init(year: Int, activeDays: Int, onStart: @escaping () -> Void) {
        yearLabel = NSTextField(labelWithString: String(year))
        heading = NSTextField(labelWithString: RecapFormat.text("你的年度回顾", "Your year in AI"))
        detail = NSTextField(labelWithString: RecapFormat.text(
            "这一年，你与 AI 共度了 \(activeDays) 天",
            "\(activeDays) active \(activeDays == 1 ? "day" : "days") with AI"))
        start = ActionButton(RecapFormat.text("开启回顾  →", "Start recap  →"), action: onStart)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(recapHex: "#010A07").cgColor
        field.masksToBounds = true
        layer?.addSublayer(field)
        shade.colors = [0.76, 0.48, 0.07, 0.0].map { NSColor(recapHex: "#010A07", alpha: $0).cgColor }
        shade.locations = [0, 0.32, 0.62, 1]
        shade.startPoint = CGPoint(x: 0.5, y: 0)
        shade.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.addSublayer(shade)

        for label in [yearLabel, heading, detail] {
            label.alignment = .center
            label.textColor = .white
            addSubview(label)
        }
        yearLabel.textColor = NSColor(recapHex: "#A0FFD1")
        yearLabel.wantsLayer = true
        yearLabel.layer?.shadowColor = NSColor(recapHex: "#00ED83").cgColor
        yearLabel.layer?.shadowOpacity = 0.4
        yearLabel.layer?.shadowRadius = 18
        yearLabel.layer?.shadowOffset = .zero
        heading.font = .systemFont(ofSize: 38, weight: .bold)
        detail.textColor = NSColor(recapHex: "#C4E4D5")
        detail.font = .systemFont(ofSize: 17, weight: .medium)
        detail.isHidden = activeDays == 0
        start.isBordered = false
        start.hoverBackground = false
        start.wantsLayer = true
        start.layer?.cornerRadius = 24
        start.layer?.backgroundColor = NSColor(recapHex: "#89FFBE").cgColor
        start.attributedTitle = NSAttributedString(string: start.title, attributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .semibold), .foregroundColor: NSColor.black
        ])
        start.setAccessibilityIdentifier("recap-start")
        addSubview(start)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshMotion),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(refreshMotion),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        refreshMotion()
    }

    override func viewDidHide() { super.viewDidHide(); refreshMotion() }
    override func viewDidUnhide() { super.viewDidUnhide(); refreshMotion() }

    @objc private func refreshMotion() {
        setMotion(window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        let size = min(205, h * 0.26, w * 0.19)
        yearLabel.font = .monospacedSystemFont(ofSize: size, weight: .bold)
        func center(_ label: NSTextField, at y: CGFloat) {
            label.sizeToFit()
            label.setFrameOrigin(NSPoint(x: floor((w - label.frame.width) / 2), y: floor(y - label.frame.height / 2)))
        }
        center(yearLabel, at: h * 0.62)
        center(heading, at: h * 0.39)
        center(detail, at: h * 0.39 - 48)
        start.frame = NSRect(x: floor(w/2) - 96, y: floor(h * 0.16) - 24, width: 192, height: 48)
        guard field.bounds.size != bounds.size else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        field.frame = bounds
        shade.frame = bounds
        let count = min(112, max(1, Int(w / 15)))
        while streams.count > count * 2 { streams.removeLast().removeFromSuperlayer() }
        while streams.count < count * 2 {
            let column = CALayer()
            field.addSublayer(column)
            streams.append(column)
        }
        for (i, column) in streams.enumerated() {
            let far = i >= count
            let height = CGFloat(245 + (i * 73) % 170) * (far ? 0.78 : 1)
            column.bounds.size = CGSize(width: height / 16, height: height)
            column.position.x = (CGFloat(i % count) + (far ? 0.15 : 0.6)) * w / CGFloat(count)
            column.opacity = (far ? 0.38 : 0.9) * (0.45 + Float((i * 31) % 53) / 100)
            column.contents = frames[i % frames.count].first
        }
        setMotion(running, resize: true)
    }

    // Pre-render eight phases per strip. Rows change at different intervals.
    // The compositor reuses these images across all columns and window sizes.
    private static func makeFrames(_ seed: Int) -> [CGImage] {
        let alphabet = Array("0123456789ABCDEF{}[]<>/+*$%:;?=01アウエカキサシスセタツテトナハマミヤリルレヲ")
        let word = Array(["TOKEN", "0xFF", "INPUT", "AGENT", "CACHE", "OUTPUT"][seed])
        let font = NSFont.monospacedSystemFont(ofSize: 26, weight: .semibold)
        return (0..<8).compactMap { phase in
            guard let ctx = CGContext(data: nil, width: 44, height: 704, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            for row in 0..<19 {
                let key = seed * 103 + row * 67
                let shift = (phase + key % 5) / (1 + key % 3)
                let symbol = (phase < 2 && row < word.count && seed.isMultiple(of: 2))
                    ? word[row] : alphabet[(key + shift * 17) % alphabet.count]
                let glyph = String(symbol) as NSString
                let intensity = 1 - CGFloat(row) / 19
                let color = row == 0 ? NSColor(recapHex: "#DFFFF1")
                    : NSColor(srgbRed: 0.11, green: 1, blue: 0.59, alpha: intensity * intensity)
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                ctx.saveGState()
                if row == 0 { ctx.setShadow(offset: .zero, blur: 8, color: NSColor.systemMint.cgColor) }
                glyph.draw(at: NSPoint(x: (44 - glyph.size(withAttributes: attributes).width)/2,
                                       y: CGFloat(6 + row * 36)), withAttributes: attributes)
                ctx.restoreGState()
            }
            return ctx.makeImage()
        }
    }

    func setMotion(_ enabled: Bool, resize: Bool = false) {
        guard resize || running != enabled else { return }
        running = enabled
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (i, layer) in streams.enumerated() {
            layer.removeAllAnimations()
            let far = i >= streams.count / 2
            let start = bounds.height + layer.bounds.height / 2
            let distance = bounds.height + layer.bounds.height
            let offset = CGFloat((i * 397 + 315) % 997) / 997
            layer.position.y = start - distance * offset
            guard enabled else { continue }
            let fall = CABasicAnimation(keyPath: "position.y")
            fall.fromValue = start
            fall.toValue = start - distance
            fall.duration = distance / CGFloat((far ? 50 : 86) + (i * 41) % 91)
            fall.timeOffset = fall.duration * offset
            fall.repeatCount = .infinity
            layer.add(fall, forKey: "fall")
            let change = CAKeyframeAnimation(keyPath: "contents")
            change.values = frames[i % frames.count]
            change.calculationMode = .discrete
            change.duration = 1.0 + Double((i * 17) % 41) / 40
            change.timeOffset = change.duration * offset
            change.repeatCount = .infinity
            layer.add(change, forKey: "change")
        }
    }
}

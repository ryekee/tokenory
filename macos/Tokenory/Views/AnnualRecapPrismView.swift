// [INPUT]: Chapter index, localized title copy, year, and NSApp.applicationIconImage.
// [OUTPUT]: Pure AppKit / CoreGraphics diagonal metallic prism backdrop, bounds-clipped center chapter poster tile, AppIcon spotlight, vector trait art, and shared recap styling/formatters.
// [POS]: Visual foundation for the 7-chapter Tokenory Annual Recap window and offscreen poster exporter.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import CoreGraphics

// MARK: - Color & Theme Primitives

extension NSColor {
    convenience init(recapHex hex: String, alpha: CGFloat = 1.0) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    func recapBlended(with other: NSColor, fraction: CGFloat) -> NSColor {
        let c1 = usingColorSpace(.sRGB) ?? self
        let c2 = other.usingColorSpace(.sRGB) ?? other
        let f = max(0, min(1, fraction))
        return NSColor(
            srgbRed: c1.redComponent + (c2.redComponent - c1.redComponent) * f,
            green: c1.greenComponent + (c2.greenComponent - c1.greenComponent) * f,
            blue: c1.blueComponent + (c2.blueComponent - c1.blueComponent) * f,
            alpha: c1.alphaComponent + (c2.alphaComponent - c1.alphaComponent) * f
        )
    }
}

enum RecapTheme {
    static let outerBg = NSColor(recapHex: "#070609")
    static let frameBg = NSColor(recapHex: "#0B0A0D")
    static let cellBg = NSColor(recapHex: "#0E0D11")
    static let hairline = NSColor.white.withAlphaComponent(0.085)
    static let hairlineHi = NSColor.white.withAlphaComponent(0.16)
    static let ink = NSColor(recapHex: "#F5F5F7")
    static let muted = NSColor(recapHex: "#8E8C99")
    static let dim = NSColor(recapHex: "#575464")
    static let barMuted = NSColor(recapHex: "#232129")
    static let silver = NSColor(recapHex: "#CBD5E1")
    static let silverMuted = NSColor(recapHex: "#94A3B8")
    static let emerald = NSColor(recapHex: "#34D399")
    static let cobaltLight = NSColor(recapHex: "#60A5FA")
    static let violet = NSColor(recapHex: "#A855F7")

    static func modelColor(for name: String, index: Int = 0) -> NSColor {
        let lower = name.lowercased()
        if lower.contains("claude") || lower.contains("opus") || lower.contains("sonnet") || lower.contains("haiku") {
            return NSColor(recapHex: "#A855F7")
        }
        if lower.contains("gpt") || lower.contains("codex") || lower.contains("o1") || lower.contains("o3") || lower.contains("o4") {
            return NSColor(recapHex: "#F05A28")
        }
        if lower.contains("gemini") {
            return NSColor(recapHex: "#38BDF8")
        }
        if lower.contains("deepseek") {
            return NSColor(recapHex: "#3B82F6")
        }
        if lower.contains("grok") {
            return NSColor(recapHex: "#EC4899")
        }
        if lower.contains("qwen") || lower.contains("kimi") || lower.contains("glm") {
            return NSColor(recapHex: "#34D399")
        }
        let palette = ["#F05A28", "#A855F7", "#38BDF8", "#34D399", "#EAB308", "#EC4899", "#F97316"]
        return NSColor(recapHex: palette[abs(index) % palette.count])
    }
}

struct RecapScenePalette: Sendable, Equatable {
    let accentHex: String
    let prismHex: [String] // [p1 highlight, p2 mid, p3 deep]

    var accent: NSColor { NSColor(recapHex: accentHex) }
    var p1: NSColor { NSColor(recapHex: prismHex[0]) }
    var p2: NSColor { NSColor(recapHex: prismHex[1]) }
    var p3: NSColor { NSColor(recapHex: prismHex[2]) }

    static let all: [RecapScenePalette] = [
        // P1: Enamel Flame Orange
        RecapScenePalette(accentHex: "#F05A28", prismHex: ["#FF8A5B", "#F05A28", "#9A2312"]),
        // P2: Polar Cobalt Blue
        RecapScenePalette(accentHex: "#3B82F6", prismHex: ["#93C5FD", "#3B82F6", "#1E3A8A"]),
        // P3: Cyber Magenta
        RecapScenePalette(accentHex: "#EC4899", prismHex: ["#F9A8D4", "#EC4899", "#831843"]),
        // P4: Lava Amber Orange
        RecapScenePalette(accentHex: "#F97316", prismHex: ["#FDBA74", "#F97316", "#9A3412"]),
        // P5: Warm Metallic Gold
        RecapScenePalette(accentHex: "#EAB308", prismHex: ["#FEF08A", "#EAB308", "#854D0E"]),
        // P6: Mint Cyan
        RecapScenePalette(accentHex: "#34D399", prismHex: ["#A7F3D0", "#34D399", "#065F46"]),
        // P7: Finale Red-Orange
        RecapScenePalette(accentHex: "#F05A28", prismHex: ["#FF6B4A", "#EF4444", "#B91C1C"]),
    ]

    static func scene(_ index: Int) -> RecapScenePalette {
        guard !all.isEmpty else { return RecapScenePalette(accentHex: "#F05A28", prismHex: ["#FF8A5B", "#F05A28", "#9A2312"]) }
        let clamped = max(0, min(all.count - 1, index))
        return all[clamped]
    }
}

// MARK: - Bilingual Formatting Helpers

enum RecapFormat {
    static var isZh: Bool {
        Localization.identifier.hasPrefix("zh")
    }

    static func text(_ zh: String, _ en: String) -> String {
        isZh ? zh : en
    }

    static func tokens(_ value: Int64, zh: Bool = isZh) -> String {
        let absVal = Double(abs(value))
        let sign = value < 0 ? "-" : ""
        if zh {
            if absVal >= 1e12 { return sign + String(format: "%.2f 万亿", absVal / 1e12) }
            if absVal >= 1e8 { return sign + String(format: "%.2f 亿", absVal / 1e8) }
            if absVal >= 1e4 { return sign + String(format: "%.1f 万", absVal / 1e4) }
            return "\(value)"
        } else {
            if absVal >= 1e12 { return sign + String(format: "%.2fT", absVal / 1e12) }
            if absVal >= 1e9 { return sign + String(format: "%.2fB", absVal / 1e9) }
            if absVal >= 1e6 { return sign + String(format: "%.1fM", absVal / 1e6) }
            if absVal >= 1e3 { return sign + String(format: "%.1fK", absVal / 1e3) }
            return "\(value)"
        }
    }

    static func usd(_ value: Double, decimals: Int = 0) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.minimumFractionDigits = decimals
        formatter.maximumFractionDigits = decimals
        let formatted = formatter.string(from: NSNumber(value: value)) ?? String(format: "%.\(decimals)f", value)
        return "$" + formatted
    }

    static func integer(_ value: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func integer(_ value: Int) -> String {
        integer(Int64(value))
    }

    static func shortMonthDay(_ isoDate: String) -> String {
        let parts = isoDate.split(separator: "-")
        guard parts.count == 3 else { return isoDate }
        return "\(parts[1])/\(parts[2])"
    }

    static func monthNumber(_ ym: String) -> Int {
        let parts = ym.split(separator: "-")
        guard parts.count >= 2, let m = Int(parts[1]) else { return 0 }
        return m
    }

    static func monthLabel(_ ym: String, zh: Bool = isZh) -> String {
        let m = monthNumber(ym)
        guard m >= 1 && m <= 12 else { return ym }
        if zh { return "\(m)月" }
        let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return names[m - 1]
    }

    static func hourString(_ hour: Int) -> String {
        String(format: "%02d:00", max(0, min(23, hour)))
    }
}

// MARK: - Procedural Noise Tile Generator

enum RecapNoiseGenerator {
    static let tile: CGImage? = makeTile(size: 128)

    private static func makeTile(size: Int) -> CGImage? {
        let count = size * size
        var bytes = [UInt8](repeating: 0, count: count * 4)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in 0..<count {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let v = UInt8((seed >> 56) & 0xFF)
            let base = i * 4
            bytes[base] = v
            bytes[base + 1] = v
            bytes[base + 2] = v
            bytes[base + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    static func drawDiagonalPrism(
        in ctx: CGContext,
        rect: CGRect,
        palette: RecapScenePalette,
        period: CGFloat,
        grainAlpha: CGFloat,
        vignette: Bool
    ) {
        ctx.saveGState()
        ctx.clip(to: rect)

        // Base dark fill
        ctx.setFillColor(RecapTheme.outerBg.cgColor)
        ctx.fill(rect)

        // Rotate coordinate system to 132 degrees (matching CSS repeating-linear-gradient(132deg, ...))
        let angle = CGFloat(132.0 * Double.pi / 180.0)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let diag = hypot(rect.width, rect.height) + period * 2

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)

        let darkP3 = palette.p3.recapBlended(with: .black, fraction: 0.28)
        let colors: [CGColor] = [
            NSColor.black.withAlphaComponent(0.84).cgColor,
            NSColor.black.withAlphaComponent(0.84).cgColor,
            darkP3.cgColor,
            palette.p2.cgColor,
            palette.p1.cgColor,
            NSColor.black.withAlphaComponent(0.90).cgColor,
            NSColor.black.withAlphaComponent(0.92).cgColor,
        ]
        let locations: [CGFloat] = [0.0, 0.23, 0.24, 0.41, 0.54, 0.73, 1.0]
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) {
            let startX = -diag / 2
            let endX = diag / 2
            var x = startX
            while x < endX {
                let bandRect = CGRect(x: x, y: -diag / 2, width: period, height: diag)
                ctx.saveGState()
                ctx.clip(to: bandRect)
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: x, y: 0),
                    end: CGPoint(x: x + period, y: 0),
                    options: []
                )
                ctx.restoreGState()
                x += period
            }
        }
        ctx.restoreGState()

        if vignette {
            let vColors: [CGColor] = [
                NSColor(recapHex: "#08070B", alpha: 0.14).cgColor,
                NSColor(recapHex: "#070609", alpha: 0.74).cgColor,
            ]
            if let radial = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: vColors as CFArray, locations: [0, 1]) {
                let c = CGPoint(x: rect.minX + rect.width * 0.5, y: rect.minY + rect.height * 0.55)
                ctx.drawRadialGradient(
                    radial,
                    startCenter: c,
                    startRadius: 0,
                    endCenter: c,
                    endRadius: max(rect.width, rect.height) * 0.65,
                    options: [.drawsAfterEndLocation]
                )
            }
        }

        if grainAlpha > 0.001, let noise = tile {
            ctx.saveGState()
            ctx.setAlpha(grainAlpha)
            ctx.setBlendMode(.overlay)
            let tileRect = CGRect(x: 0, y: 0, width: 128, height: 128)
            ctx.draw(noise, in: tileRect, byTiling: true)
            ctx.restoreGState()
        }

        ctx.restoreGState()
    }
}

// MARK: - Full-Window Diagonal Prism Backdrop

@MainActor
final class AnnualRecapPrismBackdropView: NSView {
    private(set) var palette: RecapScenePalette = RecapScenePalette.scene(0)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setPalette(_ next: RecapScenePalette, animated: Bool = true) {
        guard palette != next else { return }
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.36
            transition.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.82, 0.24, 1.0)
            layer?.add(transition, forKey: "prismPalette")
        }
        palette = next
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        RecapNoiseGenerator.drawDiagonalPrism(
            in: ctx,
            rect: bounds,
            palette: palette,
            period: 235,
            grainAlpha: reduceMotion ? 0.08 : 0.15,
            vignette: true
        )
    }
}

// MARK: - Center Chapter Hero Poster Tile

@MainActor
final class AnnualRecapCenterPosterView: TopView {
    private let palette: RecapScenePalette
    private let year: Int
    private let kicker: String
    private let titleText: String
    private let subtitleText: String

    private let iconView = NSImageView()
    private let brandLabel = NSTextField(labelWithString: "Tokenory")
    private let yearTag = NSTextField(wrappingLabelWithString: "")
    private let kickerLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")

    init(palette: RecapScenePalette, year: Int, kicker: String, title: String, subtitle: String) {
        self.palette = palette
        self.year = year
        self.kicker = kicker
        self.titleText = title
        self.subtitleText = subtitle
        super.init(frame: .zero)
        wantsLayer = true
        setup()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 5
        iconView.layer?.masksToBounds = true
        addSubview(iconView)

        brandLabel.font = DisplayNumberFont.native(size: 11)
        brandLabel.textColor = NSColor.white.withAlphaComponent(0.92)
        addSubview(brandLabel)

        yearTag.stringValue = "RECAP\n[\(year)]"
        yearTag.font = DisplayNumberFont.native(size: 10.5)
        yearTag.textColor = NSColor.white.withAlphaComponent(0.86)
        yearTag.alignment = .right
        yearTag.maximumNumberOfLines = 2
        addSubview(yearTag)

        kickerLabel.stringValue = kicker
        kickerLabel.font = DisplayNumberFont.native(size: 10.5)
        kickerLabel.textColor = NSColor.white.withAlphaComponent(0.82)
        addSubview(kickerLabel)

        titleLabel.stringValue = titleText
        titleLabel.font = NSFont.systemFont(ofSize: 27, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.maximumNumberOfLines = 3
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 12
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        titleLabel.shadow = shadow
        addSubview(titleLabel)

        subtitleLabel.stringValue = subtitleText
        subtitleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        subtitleLabel.textColor = NSColor.white.withAlphaComponent(0.88)
        subtitleLabel.maximumNumberOfLines = 4
        addSubview(subtitleLabel)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        RecapNoiseGenerator.drawDiagonalPrism(
            in: ctx,
            rect: bounds,
            palette: palette,
            period: 136,
            grainAlpha: reduceMotion ? 0.12 : 0.24,
            vignette: false
        )
        // A linear gradient extends sideways across the drawing context, including
        // sibling views when AppKit renders the window into a shared bitmap.
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: bounds)
        let scrimColors: [CGColor] = [
            NSColor.black.withAlphaComponent(0.20).cgColor,
            NSColor.black.withAlphaComponent(0.64).cgColor,
        ]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: scrimColors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: bounds.height),
                options: []
            )
        }
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = 20
        let padY: CGFloat = 18
        let w = max(0, bounds.width - padX * 2)

        iconView.frame = NSRect(x: padX, y: padY, width: 20, height: 20)
        brandLabel.sizeToFit()
        brandLabel.frame = NSRect(x: iconView.frame.maxX + 7, y: padY + 2, width: 110, height: 16)

        yearTag.preferredMaxLayoutWidth = 80
        let tagSize = yearTag.fittingSize
        yearTag.frame = NSRect(x: bounds.width - padX - max(56, tagSize.width), y: padY - 1, width: max(56, tagSize.width), height: max(26, tagSize.height))

        subtitleLabel.preferredMaxLayoutWidth = w
        let subH = min(74, ceil(subtitleLabel.fittingSize.height))
        let subY = bounds.height - padY - subH
        subtitleLabel.frame = NSRect(x: padX, y: subY, width: w, height: subH)

        titleLabel.preferredMaxLayoutWidth = w
        let titleH = min(90, ceil(titleLabel.fittingSize.height))
        let titleY = subY - 8 - titleH
        titleLabel.frame = NSRect(x: padX, y: titleY, width: w, height: titleH)

        kickerLabel.frame = NSRect(x: padX, y: titleY - 18, width: w, height: 15)
    }
}

// MARK: - Real AppIcon Spotlight

@MainActor
final class RecapAppIconSpotlightView: NSView {
    private let accent: NSColor
    private let iconSize: CGFloat
    private let imageView = NSImageView()

    init(accent: NSColor, size: CGFloat = 60) {
        self.accent = accent
        self.iconSize = size
        super.init(frame: NSRect(x: 0, y: 0, width: size + 8, height: size + 8))
        wantsLayer = true
        imageView.image = NSApp.applicationIconImage
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = size * 0.23
        imageView.layer?.masksToBounds = true
        imageView.layer?.borderWidth = 1
        imageView.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        addSubview(imageView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: iconSize + 8, height: iconSize + 8)
    }

    override func layout() {
        super.layout()
        let x = floor((bounds.width - iconSize) / 2)
        let y = floor((bounds.height - iconSize) / 2)
        imageView.frame = NSRect(x: x, y: y, width: iconSize, height: iconSize)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let colors: [CGColor] = [
            accent.withAlphaComponent(0.42).cgColor,
            NSColor.clear.cgColor,
        ]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            ctx.drawRadialGradient(
                grad,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: max(bounds.width, bounds.height) * 0.62,
                options: []
            )
        }
    }
}

// MARK: - CoreGraphics Vector Trait & Cell Art

@MainActor
final class RecapTraitArtView: NSView {
    enum Kind {
        case infinity
        case moonTerminal
        case switchGear
        case squadTopology
        case vaultShield
        case clockArc
        case books
        case bolt
        case ledgerCoin
    }

    private let kind: Kind
    private let accent: NSColor
    private let showsAura: Bool

    init(kind: Kind, accent: NSColor, showsAura: Bool = true) {
        self.kind = kind
        self.accent = accent
        self.showsAura = showsAura
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cx = bounds.midX
        let cy = bounds.midY

        if showsAura {
            let auraColors: [CGColor] = [
                accent.withAlphaComponent(0.24).cgColor,
                NSColor.clear.cgColor,
            ]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: auraColors as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(
                    grad,
                    startCenter: CGPoint(x: cx, y: cy),
                    startRadius: 0,
                    endCenter: CGPoint(x: cx, y: cy),
                    endRadius: min(bounds.width, bounds.height) * 0.52,
                    options: []
                )
            }
        }

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch kind {
        case .infinity:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: cx, y: cy))
            path.addCurve(
                to: CGPoint(x: cx - 32, y: cy),
                control1: CGPoint(x: cx - 10, y: cy + 20),
                control2: CGPoint(x: cx - 32, y: cy + 16)
            )
            path.addCurve(
                to: CGPoint(x: cx, y: cy),
                control1: CGPoint(x: cx - 32, y: cy - 16),
                control2: CGPoint(x: cx - 10, y: cy - 20)
            )
            path.addCurve(
                to: CGPoint(x: cx + 32, y: cy),
                control1: CGPoint(x: cx + 10, y: cy + 20),
                control2: CGPoint(x: cx + 32, y: cy + 16)
            )
            path.addCurve(
                to: CGPoint(x: cx, y: cy),
                control1: CGPoint(x: cx + 32, y: cy - 16),
                control2: CGPoint(x: cx + 10, y: cy - 20)
            )
            ctx.addPath(path)
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(3.2)
            ctx.strokePath()

        case .moonTerminal:
            let box = CGRect(x: cx - 34, y: cy - 22, width: 68, height: 44)
            let rr = CGPath(roundedRect: box, cornerWidth: 9, cornerHeight: 9, transform: nil)
            ctx.addPath(rr)
            ctx.setFillColor(NSColor(recapHex: "#161520").cgColor)
            ctx.fillPath()
            ctx.addPath(rr)
            ctx.setStrokeColor(accent.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.6)
            ctx.strokePath()
            // Prompt chevron >_
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(2.4)
            ctx.move(to: CGPoint(x: cx - 20, y: cy + 6))
            ctx.addLine(to: CGPoint(x: cx - 12, y: cy))
            ctx.addLine(to: CGPoint(x: cx - 20, y: cy - 6))
            ctx.strokePath()
            ctx.move(to: CGPoint(x: cx - 6, y: cy - 6))
            ctx.addLine(to: CGPoint(x: cx + 8, y: cy - 6))
            ctx.strokePath()
            // Crescent moon top-right
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.88).cgColor)
            ctx.fillEllipse(in: CGRect(x: cx + 12, y: cy + 2, width: 12, height: 12))
            ctx.setFillColor(NSColor(recapHex: "#161520").cgColor)
            ctx.fillEllipse(in: CGRect(x: cx + 16, y: cy + 4, width: 10, height: 10))

        case .switchGear:
            let outerR: CGFloat = 24
            let innerR: CGFloat = 11
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(2.2)
            ctx.strokeEllipse(in: CGRect(x: cx - outerR, y: cy - outerR, width: outerR * 2, height: outerR * 2))
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
            ctx.strokeEllipse(in: CGRect(x: cx - innerR, y: cy - innerR, width: innerR * 2, height: innerR * 2))
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                let p1 = CGPoint(x: cx + cos(a) * (outerR - 2), y: cy + sin(a) * (outerR - 2))
                let p2 = CGPoint(x: cx + cos(a) * (outerR + 7), y: cy + sin(a) * (outerR + 7))
                ctx.setStrokeColor(accent.cgColor)
                ctx.setLineWidth(2.4)
                ctx.move(to: p1)
                ctx.addLine(to: p2)
                ctx.strokePath()
            }

        case .squadTopology:
            let root = CGPoint(x: cx - 28, y: cy)
            let targets = [
                CGPoint(x: cx + 26, y: cy + 22),
                CGPoint(x: cx + 30, y: cy),
                CGPoint(x: cx + 26, y: cy - 22),
            ]
            for (idx, pt) in targets.enumerated() {
                ctx.setStrokeColor(idx == 1 ? accent.cgColor : NSColor.white.withAlphaComponent(0.24).cgColor)
                ctx.setLineWidth(idx == 1 ? 2.2 : 1.6)
                ctx.move(to: root)
                ctx.addLine(to: pt)
                ctx.strokePath()
            }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: root.x - 8, y: root.y - 8, width: 16, height: 16))
            for (idx, pt) in targets.enumerated() {
                let r: CGFloat = idx == 1 ? 7.5 : 6
                ctx.setFillColor(accent.withAlphaComponent(idx == 1 ? 1.0 : 0.72).cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
            }

        case .vaultShield:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: cx, y: cy + 26))
            path.addLine(to: CGPoint(x: cx + 22, y: cy + 17))
            path.addLine(to: CGPoint(x: cx + 22, y: cy + 2))
            path.addQuadCurve(to: CGPoint(x: cx, y: cy - 26), control: CGPoint(x: cx + 22, y: cy - 16))
            path.addQuadCurve(to: CGPoint(x: cx - 22, y: cy + 2), control: CGPoint(x: cx - 22, y: cy - 16))
            path.addLine(to: CGPoint(x: cx - 22, y: cy + 17))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(NSColor(recapHex: "#18161F").cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokePath()
            // Checkmark
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(2.6)
            ctx.move(to: CGPoint(x: cx - 9, y: cy))
            ctx.addLine(to: CGPoint(x: cx - 2, y: cy - 7))
            ctx.addLine(to: CGPoint(x: cx + 10, y: cy + 8))
            ctx.strokePath()

        case .clockArc:
            let r: CGFloat = 18
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
            ctx.setLineWidth(3.0)
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(accent.cgColor)
            ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: .pi / 2, endAngle: -.pi * 0.85, clockwise: true)
            ctx.strokePath()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.8)
            ctx.move(to: CGPoint(x: cx, y: cy))
            ctx.addLine(to: CGPoint(x: cx, y: cy + 9))
            ctx.move(to: CGPoint(x: cx, y: cy))
            ctx.addLine(to: CGPoint(x: cx + 7, y: cy - 3))
            ctx.strokePath()

        case .books:
            let heights: [CGFloat] = [24, 30, 20, 28]
            let totalW: CGFloat = 34
            let startX = cx - totalW / 2
            for (i, h) in heights.enumerated() {
                let rect = CGRect(x: startX + CGFloat(i) * 9, y: cy - 15, width: 6.5, height: h)
                let rr = CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil)
                ctx.addPath(rr)
                ctx.setFillColor((i == 1 ? accent : NSColor.white.withAlphaComponent(0.22)).cgColor)
                ctx.fillPath()
            }

        case .bolt:
            let r: CGFloat = 19
            ctx.setFillColor(NSColor(recapHex: "#18161F").cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            let bolt = CGMutablePath()
            bolt.move(to: CGPoint(x: cx + 2, y: cy + 12))
            bolt.addLine(to: CGPoint(x: cx - 8, y: cy - 1))
            bolt.addLine(to: CGPoint(x: cx - 1, y: cy - 1))
            bolt.addLine(to: CGPoint(x: cx - 3, y: cy - 12))
            bolt.addLine(to: CGPoint(x: cx + 8, y: cy + 1))
            bolt.addLine(to: CGPoint(x: cx + 1, y: cy + 1))
            bolt.closeSubpath()
            ctx.addPath(bolt)
            ctx.setFillColor(accent.cgColor)
            ctx.fillPath()

        case .ledgerCoin:
            let r: CGFloat = 18
            ctx.setFillColor(NSColor(recapHex: "#19171E").cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(accent.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: DisplayNumberFont.native(size: 16),
                .foregroundColor: accent,
            ]
            let s = "$" as NSString
            let sz = s.size(withAttributes: attrs)
            s.draw(at: CGPoint(x: cx - sz.width / 2, y: cy - sz.height / 2), withAttributes: attrs)
        }

        ctx.restoreGState()
    }
}

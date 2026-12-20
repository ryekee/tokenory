// [INPUT]: Merged AnnualRecapReport slices, scene accent colors, and current localization.
// [OUTPUT]: Native micro-charts (highlight bars, 24h dot matrix, weekday keys, unified cache ring, 52-week heatmap, crown ribbon, effort bars, rank list, and personal milestones alongside a filterable vendor branch graph).
// [POS]: Native data visualization layer for the Tokenory Annual Recap window.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import CoreGraphics
import SwiftUI

// MARK: - 1. Single-Accent Highlight Bar Chart

@MainActor
final class RecapHighlightBarsView: NSView {
    struct Item: Sendable {
        let label: String
        let value: Double
        let formattedValue: String
    }

    private let items: [Item]
    private let accent: NSColor
    private var hoveredIndex: Int?
    private var trackingAreaRef: NSTrackingArea?

    init(items: [Item], accent: NSColor) {
        self.items = items
        self.accent = accent
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard !items.isEmpty else { return }
        let p = convert(event.locationInWindow, from: nil)
        let idx = Int(floor((p.x / max(1, bounds.width)) * CGFloat(items.count)))
        let next = (idx >= 0 && idx < items.count) ? idx : nil
        if next != hoveredIndex {
            hoveredIndex = next
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        guard !items.isEmpty else {
            drawEmptyMessage(RecapFormat.text("暂无月度数据", "No monthly data"), in: bounds)
            return
        }

        let maxVal = max(items.map(\.value).max() ?? 0, 1)
        let peakIndex = items.enumerated().max(by: { $0.element.value < $1.element.value })?.offset ?? 0
        let activeIndex = hoveredIndex ?? peakIndex

        let topPad: CGFloat = 22
        let bottomPad: CGFloat = 20
        let plotH = max(12, bounds.height - topPad - bottomPad)
        let count = CGFloat(items.count)
        let gap: CGFloat = count > 8 ? 5 : 8
        let barW = max(6, (bounds.width - gap * (count - 1)) / count)

        for (i, item) in items.enumerated() {
            let x = CGFloat(i) * (barW + gap)
            let ratio = CGFloat(item.value / maxVal)
            let h = item.value > 0 ? max(4, ratio * plotH) : 2
            let y = bottomPad
            let rect = CGRect(x: x, y: y, width: barW, height: h)
            let isPeak = i == peakIndex
            let isHovered = i == hoveredIndex

            let fill: NSColor
            if isPeak {
                fill = accent
            } else if isHovered {
                fill = NSColor.white.withAlphaComponent(0.32)
            } else {
                fill = RecapTheme.barMuted
            }

            if isPeak {
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 10, color: accent.withAlphaComponent(0.45).cgColor)
                let rr = CGPath(roundedRect: rect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
                ctx.addPath(rr)
                ctx.setFillColor(fill.cgColor)
                ctx.fillPath()
                ctx.restoreGState()
            } else {
                let rr = CGPath(roundedRect: rect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
                ctx.addPath(rr)
                ctx.setFillColor(fill.cgColor)
                ctx.fillPath()
            }

            // Bottom label
            let labelColor = (i == activeIndex) ? RecapTheme.ink : RecapTheme.dim
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: DisplayNumberFont.native(size: 9.5),
                .foregroundColor: labelColor,
            ]
            let lbl = item.label as NSString
            let lSize = lbl.size(withAttributes: labelAttrs)
            lbl.draw(at: CGPoint(x: x + (barW - lSize.width) / 2, y: 2), withAttributes: labelAttrs)

            // Value callout above peak or hovered bar
            if i == activeIndex && item.value > 0 {
                let valAttrs: [NSAttributedString.Key: Any] = [
                    .font: DisplayNumberFont.native(size: 10),
                    .foregroundColor: isPeak ? accent : RecapTheme.ink,
                ]
                let valStr = item.formattedValue as NSString
                let vSize = valStr.size(withAttributes: valAttrs)
                let vx = max(0, min(bounds.width - vSize.width, x + (barW - vSize.width) / 2))
                let vy = min(bounds.height - vSize.height, y + h + 4)
                valStr.draw(at: CGPoint(x: vx, y: vy), withAttributes: valAttrs)
            }
        }
    }
}

// MARK: - 2. 24×14 Dot Matrix (Tokens / Human Starts)

@MainActor
final class RecapDotMatrix24hView: NSView {
    enum Mode { case tokens, humanStarts }

    private let hourlyTokens: [Int64]
    private let hourlyHumanStarts: [Int64]
    private let accent: NSColor
    var mode: Mode = .tokens {
        didSet { needsDisplay = true }
    }

    init(hourlyTokens: [Int64], hourlyHumanStarts: [Int64], accent: NSColor, mode: Mode = .tokens) {
        self.hourlyTokens = hourlyTokens.count == 24 ? hourlyTokens : Array(repeating: 0, count: 24)
        self.hourlyHumanStarts = hourlyHumanStarts.count == 24 ? hourlyHumanStarts : Array(repeating: 0, count: 24)
        self.accent = accent
        self.mode = mode
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let values = mode == .tokens ? hourlyTokens : hourlyHumanStarts
        let maxVal = max(values.max() ?? 0, 1)
        let peakHour = values.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0

        let cols = 24
        let rows = 14
        let bottomAxisH: CGFloat = 22
        let topPad: CGFloat = 14
        let usableW = max(1, bounds.width)
        let usableH = max(1, bounds.height - bottomAxisH - topPad)

        let colStep = usableW / CGFloat(cols)
        let rowStep = usableH / CGFloat(rows)
        let dotR = max(2.0, min(colStep, rowStep) * 0.31)

        // Late-night glow band for 00:00–05:59 (columns 0..<6)
        let nightRect = CGRect(x: 0, y: bottomAxisH, width: colStep * 6, height: usableH)
        let nightGradColors: [CGColor] = [
            RecapTheme.cobaltLight.withAlphaComponent(0.14).cgColor,
            RecapTheme.cobaltLight.withAlphaComponent(0.03).cgColor,
        ]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: nightGradColors as CFArray, locations: [0, 1]) {
            ctx.saveGState()
            let rr = CGPath(roundedRect: nightRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
            ctx.addPath(rr)
            ctx.clip()
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: nightRect.minX, y: nightRect.maxY),
                end: CGPoint(x: nightRect.minX, y: nightRect.minY),
                options: []
            )
            ctx.restoreGState()
        }

        // Draw 24 × 14 dots
        for h in 0..<cols {
            let v = values[h]
            let filled = v > 0 ? max(1, Int(round(Double(v) / Double(maxVal) * Double(rows)))) : 0
            let isNight = h < 6
            let isPeak = h == peakHour && v > 0
            let cx = (CGFloat(h) + 0.5) * colStep

            for r in 0..<rows {
                let cy = bottomAxisH + (CGFloat(r) + 0.5) * rowStep
                let dotRect = CGRect(x: cx - dotR, y: cy - dotR, width: dotR * 2, height: dotR * 2)
                if r < filled {
                    if isPeak {
                        ctx.setFillColor(accent.cgColor)
                    } else if isNight {
                        ctx.setFillColor(NSColor.white.withAlphaComponent(0.92).cgColor)
                    } else {
                        ctx.setFillColor(NSColor.white.withAlphaComponent(0.84).cgColor)
                    }
                    if isNight && r == filled - 1 {
                        ctx.saveGState()
                        ctx.setShadow(offset: .zero, blur: 6, color: RecapTheme.cobaltLight.withAlphaComponent(0.75).cgColor)
                        ctx.fillEllipse(in: dotRect)
                        ctx.restoreGState()
                    } else {
                        ctx.fillEllipse(in: dotRect)
                    }
                } else {
                    ctx.setFillColor(NSColor.white.withAlphaComponent(isNight ? 0.09 : 0.055).cgColor)
                    ctx.fillEllipse(in: dotRect)
                }
            }
        }

        // Hour ticks: 00, 06, 12, 18, 23
        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: DisplayNumberFont.native(size: 9.5),
            .foregroundColor: RecapTheme.dim,
        ]
        for h in [0, 6, 12, 18, 23] {
            let s = String(format: "%02d", h) as NSString
            let sz = s.size(withAttributes: tickAttrs)
            let cx = (CGFloat(h) + 0.5) * colStep
            let tx = max(0, min(bounds.width - sz.width, cx - sz.width / 2))
            s.draw(at: CGPoint(x: tx, y: 3), withAttributes: tickAttrs)
        }
    }
}

// MARK: - 3. Weekday Mechanical Keycaps + 7 Mini Bars

@MainActor
final class RecapWeekdayKeysView: NSView {
    private let weekdayTokens: [Int64] // Monday = 0 ... Sunday = 6
    private let accent: NSColor

    init(weekdayTokens: [Int64], accent: NSColor) {
        self.weekdayTokens = weekdayTokens.count == 7 ? weekdayTokens : Array(repeating: 0, count: 7)
        self.accent = accent
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let labels = RecapFormat.isZh
            ? ["一", "二", "三", "四", "五", "六", "日"]
            : ["M", "T", "W", "T", "F", "S", "S"]

        let maxVal = max(weekdayTokens.max() ?? 0, 1)
        let peakIdx = weekdayTokens.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0

        let gap: CGFloat = 6
        let keyW = max(20, (bounds.width - gap * 6) / 7)
        let keyH: CGFloat = 34
        let keyY = bounds.height - keyH - 2
        let barAreaH = max(14, keyY - 12)

        for i in 0..<7 {
            let x = CGFloat(i) * (keyW + gap)
            let isPeak = i == peakIdx && weekdayTokens[i] > 0

            // Keycap shadow / base
            let keyRect = CGRect(x: x, y: keyY, width: keyW, height: keyH)
            let rr = CGPath(roundedRect: keyRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.addPath(rr)
            ctx.setFillColor((isPeak ? accent : NSColor(recapHex: "#18161F")).cgColor)
            ctx.fillPath()

            ctx.addPath(rr)
            ctx.setStrokeColor((isPeak ? NSColor.white.withAlphaComponent(0.35) : RecapTheme.hairlineHi).cgColor)
            ctx.setLineWidth(1)
            ctx.strokePath()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: DisplayNumberFont.native(size: 12),
                .foregroundColor: isPeak ? NSColor.white : RecapTheme.muted,
            ]
            let s = labels[i] as NSString
            let sz = s.size(withAttributes: attrs)
            s.draw(at: CGPoint(x: keyRect.midX - sz.width / 2, y: keyRect.midY - sz.height / 2), withAttributes: attrs)

            // Mini vertical bar underneath
            let ratio = CGFloat(Double(weekdayTokens[i]) / Double(maxVal))
            let bh = weekdayTokens[i] > 0 ? max(4, ratio * barAreaH) : 2
            let bw = min(14, keyW * 0.45)
            let bx = keyRect.midX - bw / 2
            let barRect = CGRect(x: bx, y: 4, width: bw, height: bh)
            let brr = CGPath(roundedRect: barRect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
            ctx.addPath(brr)
            ctx.setFillColor((isPeak ? accent : RecapTheme.barMuted).cgColor)
            ctx.fillPath()
        }
    }
}

// MARK: - 4. Unified Cache Ring + Frameless Deduction Bars (P5)

@MainActor
final class RecapCacheRingView: TopView {
    private let hitRate: Double // 0...1
    private let uncachedUsd: Double
    private let cachedUsd: Double
    private let savedUsd: Double
    private let savedRate: Double // 0...1
    private let totalCacheRead: Int64
    private let hasCacheSavings: Bool
    private let accent: NSColor

    private final class RingCanvas: NSView {
        let rate: Double
        let accent: NSColor
        init(rate: Double, accent: NSColor) {
            self.rate = max(0, min(1, rate))
            self.accent = accent
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let size = min(bounds.width, bounds.height)
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let lineW: CGFloat = 9
            let r = max(12, size / 2 - lineW)

            ctx.setLineWidth(lineW)
            ctx.setLineCap(.round)

            // Track
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.08).cgColor)
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))

            // Active arc from 12 o'clock clockwise
            let start = CGFloat.pi / 2
            let end = start - CGFloat(rate) * CGFloat.pi * 2
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 10, color: accent.withAlphaComponent(0.45).cgColor)
            ctx.setStrokeColor(accent.cgColor)
            ctx.addArc(center: center, radius: r, startAngle: start, endAngle: end, clockwise: true)
            ctx.strokePath()
            ctx.restoreGState()

            // Center readout
            let pctStr = String(format: "%.1f%%", rate * 100) as NSString
            let pctAttrs: [NSAttributedString.Key: Any] = [
                .font: DisplayNumberFont.native(size: 20),
                .foregroundColor: RecapTheme.ink,
            ]
            let pSz = pctStr.size(withAttributes: pctAttrs)
            pctStr.draw(at: CGPoint(x: center.x - pSz.width / 2, y: center.y - pSz.height * 0.25), withAttributes: pctAttrs)

            let capStr = "CACHE HIT" as NSString
            let capAttrs: [NSAttributedString.Key: Any] = [
                .font: DisplayNumberFont.native(size: 8.5),
                .foregroundColor: RecapTheme.muted,
            ]
            let cSz = capStr.size(withAttributes: capAttrs)
            capStr.draw(at: CGPoint(x: center.x - cSz.width / 2, y: center.y - pSz.height * 0.25 - cSz.height - 2), withAttributes: capAttrs)
        }
    }

    private final class DeductionBarsCanvas: NSView {
        let uncachedUsd: Double
        let cachedUsd: Double
        let savedRate: Double
        let accent: NSColor

        init(uncachedUsd: Double, cachedUsd: Double, savedRate: Double, accent: NSColor) {
            self.uncachedUsd = uncachedUsd
            self.cachedUsd = cachedUsd
            self.savedRate = max(0, min(1, savedRate))
            self.accent = accent
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let w = bounds.width

            // Top divider hairline
            ctx.setFillColor(RecapTheme.hairline.cgColor)
            ctx.fill(CGRect(x: 0, y: bounds.height - 1, width: w, height: 1))

            func drawRow(
                topY: CGFloat,
                title: String,
                value: String,
                valueColor: NSColor,
                strikethrough: Bool,
                fillFraction: CGFloat,
                highlighted: Bool
            ) {
                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .regular),
                    .foregroundColor: RecapTheme.muted,
                ]
                var valAttrs: [NSAttributedString.Key: Any] = [
                    .font: DisplayNumberFont.native(size: 13),
                    .foregroundColor: valueColor,
                ]
                if strikethrough {
                    valAttrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                let tStr = title as NSString
                let vStr = value as NSString
                let vSz = vStr.size(withAttributes: valAttrs)
                tStr.draw(at: CGPoint(x: 0, y: topY - 15), withAttributes: titleAttrs)
                vStr.draw(at: CGPoint(x: w - vSz.width, y: topY - 16), withAttributes: valAttrs)

                let trackRect = CGRect(x: 0, y: topY - 33, width: w, height: 11)
                let trackPath = CGPath(roundedRect: trackRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
                ctx.addPath(trackPath)
                ctx.setFillColor(NSColor(recapHex: "#1C1A22").cgColor)
                ctx.fillPath()

                let fw = max(6, w * max(0.04, min(1.0, fillFraction)))
                let fillRect = CGRect(x: 0, y: topY - 33, width: fw, height: 11)
                let fillPath = CGPath(roundedRect: fillRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
                if highlighted {
                    ctx.saveGState()
                    ctx.addPath(fillPath)
                    ctx.clip()
                    let colors = [accent.cgColor, NSColor(recapHex: "#FDE047").cgColor] as CFArray
                    if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                        ctx.drawLinearGradient(
                            grad,
                            start: CGPoint(x: 0, y: 0),
                            end: CGPoint(x: fw, y: 0),
                            options: []
                        )
                    }
                    ctx.restoreGState()
                } else {
                    ctx.addPath(fillPath)
                    ctx.setFillColor(NSColor.white.withAlphaComponent(0.16).cgColor)
                    ctx.fillPath()
                }
            }

            drawRow(
                topY: bounds.height - 14,
                title: RecapFormat.text("按普通输入重算原价", "Without Prompt Cache"),
                value: RecapFormat.usd(uncachedUsd),
                valueColor: RecapTheme.muted,
                strikethrough: true,
                fillFraction: 1.0,
                highlighted: false
            )
            let paidFraction = max(0.05, 1.0 - savedRate)
            drawRow(
                topY: bounds.height - 62,
                title: RecapFormat.text("按缓存费率实际估算", "With Cache Pricing"),
                value: RecapFormat.usd(cachedUsd),
                valueColor: accent,
                strikethrough: false,
                fillFraction: CGFloat(paidFraction),
                highlighted: true
            )
        }
    }

    private let ringView: RingCanvas
    private let headlineLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let barsView: DeductionBarsCanvas?
    private let noteLabel = NSTextField(wrappingLabelWithString: "")

    init(
        hitRate: Double,
        uncachedUsd: Double,
        cachedUsd: Double,
        savedUsd: Double,
        savedRate: Double,
        totalCacheRead: Int64,
        hasCacheSavings: Bool,
        accent: NSColor
    ) {
        self.hitRate = hitRate
        self.uncachedUsd = uncachedUsd
        self.cachedUsd = cachedUsd
        self.savedUsd = savedUsd
        self.savedRate = savedRate
        self.totalCacheRead = totalCacheRead
        self.hasCacheSavings = hasCacheSavings
        self.accent = accent
        self.ringView = RingCanvas(rate: hitRate, accent: accent)
        self.barsView = hasCacheSavings
            ? DeductionBarsCanvas(uncachedUsd: uncachedUsd, cachedUsd: cachedUsd, savedRate: savedRate, accent: accent)
            : nil
        super.init(frame: .zero)

        addSubview(ringView)

        if hasCacheSavings {
            headlineLabel.stringValue = String(
                format: "-%.1f%% · %@ %@",
                savedRate * 100,
                RecapFormat.text("省下", "Saved"),
                RecapFormat.usd(savedUsd)
            )
        } else {
            headlineLabel.stringValue = RecapFormat.text("上下文缓存复用", "Context Reuse")
        }
        headlineLabel.font = DisplayNumberFont.native(size: 18)
        headlineLabel.textColor = accent
        headlineLabel.alignment = .center
        addSubview(headlineLabel)

        subLabel.stringValue = "\(RecapFormat.tokens(totalCacheRead)) \(RecapFormat.text("缓存读取", "cached reads"))"
        subLabel.font = NSFont.systemFont(ofSize: 12)
        subLabel.textColor = RecapTheme.muted
        subLabel.alignment = .center
        addSubview(subLabel)

        if let barsView {
            addSubview(barsView)
        }

        noteLabel.stringValue = hasCacheSavings
            ? RecapFormat.text("基于账本历史费率快照将缓存读写按标准输入重算对比。", "Recomputed against standard input rates from saved price snapshots.")
            : RecapFormat.text("当前账本暂未记录可比对的缓存计价快照。", "No comparable cache pricing snapshot recorded yet.")
        noteLabel.font = NSFont.systemFont(ofSize: 11)
        noteLabel.textColor = RecapTheme.dim
        noteLabel.maximumNumberOfLines = 2
        addSubview(noteLabel)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        let ringSize: CGFloat = min(132, max(96, bounds.height * 0.34))
        ringView.frame = NSRect(x: floor((w - ringSize) / 2), y: 6, width: ringSize, height: ringSize)

        let headY = ringView.frame.maxY + 8
        headlineLabel.frame = NSRect(x: 0, y: headY, width: w, height: 24)
        subLabel.frame = NSRect(x: 0, y: headlineLabel.frame.maxY + 2, width: w, height: 16)

        noteLabel.preferredMaxLayoutWidth = w
        let noteH = min(32, ceil(noteLabel.fittingSize.height))
        let noteY = bounds.height - noteH
        noteLabel.frame = NSRect(x: 0, y: noteY, width: w, height: noteH)

        if let barsView {
            let barsTop = subLabel.frame.maxY + 14
            let barsH = max(84, noteY - barsTop - 8)
            barsView.frame = NSRect(x: 0, y: barsTop, width: w, height: barsH)
        }
    }
}

// MARK: - 5. 52-Week Mini Activity Heatmap Strip

@MainActor
final class RecapMiniHeatmapView: NSView {
    private let year: Int
    private let dailyTokens: [String: Int64]
    private let accent: NSColor

    init(year: Int, dailyTokens: [String: Int64], accent: NSColor) {
        self.year = year
        self.dailyTokens = dailyTokens
        self.accent = accent
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Top separator hairline
        ctx.setFillColor(RecapTheme.hairline.cgColor)
        ctx.fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let start = cal.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = cal.date(from: DateComponents(year: year, month: 12, day: 31)) else { return }

        let maxVal = max(dailyTokens.values.max() ?? 0, 1)
        let cols = 53
        let rows = 7
        let gap: CGFloat = 1.5
        let availH = max(14, bounds.height - 8)
        let cellSize = min((bounds.width - gap * CGFloat(cols - 1)) / CGFloat(cols), (availH - gap * CGFloat(rows - 1)) / CGFloat(rows))
        let actualCell = max(2.5, cellSize)

        var date = start
        var dayIndex = 0
        while date <= end {
            let comps = cal.dateComponents([.year, .month, .day], from: date)
            let key = String(format: "%04d-%02d-%02d", comps.year ?? year, comps.month ?? 1, comps.day ?? 1)
            let val = dailyTokens[key] ?? 0

            let col = dayIndex / 7
            let row = dayIndex % 7
            let x = CGFloat(col) * (actualCell + gap)
            let y = availH - CGFloat(row + 1) * actualCell - CGFloat(row) * gap

            if x + actualCell <= bounds.width + 1 {
                let rect = CGRect(x: x, y: max(0, y), width: actualCell, height: actualCell)
                let rr = CGPath(roundedRect: rect, cornerWidth: 1, cornerHeight: 1, transform: nil)
                ctx.addPath(rr)
                if val > 0 {
                    let alpha = CGFloat(0.22 + pow(Double(val) / Double(maxVal), 0.45) * 0.78)
                    ctx.setFillColor(accent.withAlphaComponent(alpha).cgColor)
                } else {
                    ctx.setFillColor(NSColor.white.withAlphaComponent(0.05).cgColor)
                }
                ctx.fillPath()
            }

            dayIndex += 1
            guard let next = cal.date(byAdding: .day, value: 1, to: date) else { break }
            date = next
        }
    }
}

// MARK: - 6. Continuous Monthly Crown Ribbon

@MainActor
final class RecapCrownRibbonView: TopView {
    private let spans: [AnnualRecapReport.CrownSpan]
    private let totalMonths: Int

    private final class RibbonTrack: NSView {
        let spans: [AnnualRecapReport.CrownSpan]
        let totalMonths: Int
        init(spans: [AnnualRecapReport.CrownSpan], totalMonths: Int) {
            self.spans = spans
            self.totalMonths = max(1, totalMonths)
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let rr = CGPath(roundedRect: bounds, cornerWidth: bounds.height / 2, cornerHeight: bounds.height / 2, transform: nil)
            ctx.addPath(rr)
            ctx.clip()
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.06).cgColor)
            ctx.fill(bounds)

            let gap: CGFloat = 2
            var x: CGFloat = 0
            for (idx, span) in spans.enumerated() {
                let frac = CGFloat(span.months.count) / CGFloat(totalMonths)
                let w = max(6, bounds.width * frac - (idx < spans.count - 1 ? gap : 0))
                let color = RecapTheme.modelColor(for: span.model, index: idx)
                ctx.setFillColor(color.cgColor)
                ctx.fill(CGRect(x: x, y: 0, width: w, height: bounds.height))
                x += w + gap
            }
        }
    }

    private let track: RibbonTrack
    private var legendViews: [NSView] = []

    init(spans: [AnnualRecapReport.CrownSpan], totalMonths: Int) {
        self.spans = spans
        self.totalMonths = max(1, totalMonths)
        self.track = RibbonTrack(spans: spans, totalMonths: max(1, totalMonths))
        super.init(frame: .zero)
        addSubview(track)

        for (idx, span) in spans.prefix(6).enumerated() {
            let item = TopView(frame: .zero)
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 2
            dot.layer?.backgroundColor = RecapTheme.modelColor(for: span.model, index: idx).cgColor
            dot.frame = NSRect(x: 0, y: 4, width: 7, height: 7)
            item.addSubview(dot)

            let firstM = RecapFormat.monthNumber(span.months.first ?? "")
            let lastM = RecapFormat.monthNumber(span.months.last ?? "")
            let range = firstM == lastM ? "\(firstM)M" : "\(firstM)–\(lastM)M"
            let label = NSTextField(labelWithString: "\(range) \(span.model)")
            label.font = DisplayNumberFont.native(size: 10.5)
            label.textColor = RecapTheme.muted
            label.lineBreakMode = .byTruncatingTail
            label.sizeToFit()
            label.frame = NSRect(x: 11, y: 0, width: min(170, ceil(label.frame.width) + 2), height: 15)
            item.addSubview(label)
            item.frame = NSRect(x: 0, y: 0, width: label.frame.maxX + 6, height: 16)
            addSubview(item)
            legendViews.append(item)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        track.frame = NSRect(x: 0, y: 2, width: bounds.width, height: 10)
        var x: CGFloat = 0
        var y: CGFloat = 22
        for view in legendViews {
            let w = min(view.frame.width, bounds.width)
            if x + w > bounds.width && x > 0 {
                x = 0
                y += 20
            }
            view.frame = NSRect(x: x, y: y, width: w, height: 16)
            x += w + 8
        }
    }
}

// MARK: - 7. Reasoning Effort Stacked Mini Bars (P4)

@MainActor
final class RecapEffortBarsView: TopView {
    private struct Row {
        let monthLabel: String
        let total: Int64
        let segments: [(key: String, count: Int64, color: NSColor)]
    }

    private let rows: [Row]

    init(months: [AnnualRecapMonth]) {
        let order = ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"]
        let colors: [String: NSColor] = [
            "low": NSColor(recapHex: "#52525B"),
            "medium": NSColor(recapHex: "#3B82F6"),
            "high": NSColor(recapHex: "#A855F7"),
            "xhigh": NSColor(recapHex: "#F97316"),
            "max": NSColor(recapHex: "#FF4081"),
            "ultra": NSColor(recapHex: "#FF4081"),
            "persistent": NSColor(recapHex: "#34D399"),
        ]
        self.rows = Array(months.compactMap { m in
            let total = m.effortCounts.values.reduce(0, +)
            guard total > 0 else { return nil }
            let segs = order.compactMap { key -> (String, Int64, NSColor)? in
                guard let c = m.effortCounts[key], c > 0 else { return nil }
                return (key, c, colors[key] ?? RecapTheme.muted)
            }
            guard !segs.isEmpty else { return nil }
            return Row(monthLabel: RecapFormat.monthLabel(m.month), total: total, segments: segs)
        }.suffix(5))
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        guard !rows.isEmpty else { return }

        let rowH: CGFloat = 18
        let gap: CGFloat = 5
        let labelW: CGFloat = 34
        let countW: CGFloat = 42
        let barX = labelW + 6
        let barW = max(20, bounds.width - labelW - countW - 14)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: DisplayNumberFont.native(size: 10.5),
            .foregroundColor: RecapTheme.muted,
        ]

        for (i, row) in rows.enumerated() {
            let y = CGFloat(i) * (rowH + gap)
            (row.monthLabel as NSString).draw(at: CGPoint(x: 0, y: y + 2), withAttributes: attrs)

            let trackRect = CGRect(x: barX, y: y + 3, width: barW, height: 12)
            let rr = CGPath(roundedRect: trackRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.saveGState()
            ctx.addPath(rr)
            ctx.clip()
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.05).cgColor)
            ctx.fill(trackRect)

            var sx = barX
            for seg in row.segments {
                let sw = barW * CGFloat(Double(seg.count) / Double(max(1, row.total)))
                ctx.setFillColor(seg.color.cgColor)
                ctx.fill(CGRect(x: sx, y: trackRect.minY, width: sw, height: trackRect.height))
                sx += sw
            }
            ctx.restoreGState()

            let cnt = RecapFormat.integer(row.total) as NSString
            let cSz = cnt.size(withAttributes: attrs)
            cnt.draw(at: CGPoint(x: bounds.width - cSz.width, y: y + 2), withAttributes: attrs)
        }
    }
}

// MARK: - 8. Reusable Rank List with Micro-Bars

@MainActor
final class RecapRankListView: TopView {
    struct Entry {
        let name: String
        let valueText: String
        let fraction: Double
        let dotColor: NSColor
        let highlightValue: Bool
    }

    private let entries: [Entry]

    init(entries: [Entry]) {
        self.entries = entries
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let h = CGFloat(entries.count) * 28
        return NSSize(width: NSView.noIntrinsicMetric, height: max(24, h))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        guard !entries.isEmpty else { return }

        let count = entries.count
        let rowSpacing: CGFloat = count > 1 ? min(32, max(24, bounds.height / CGFloat(count))) : 28

        for (i, entry) in entries.enumerated() {
            let y = CGFloat(i) * rowSpacing

            // Dot
            let dotRect = CGRect(x: 0, y: y + 5, width: 7, height: 7)
            let dotPath = CGPath(roundedRect: dotRect, cornerWidth: 2, cornerHeight: 2, transform: nil)
            ctx.addPath(dotPath)
            ctx.setFillColor(entry.dotColor.cgColor)
            ctx.fillPath()

            // Value (right-aligned)
            let valAttrs: [NSAttributedString.Key: Any] = [
                .font: DisplayNumberFont.native(size: 11),
                .foregroundColor: entry.highlightValue ? entry.dotColor : RecapTheme.muted,
            ]
            let vStr = entry.valueText as NSString
            let vSz = vStr.size(withAttributes: valAttrs)
            vStr.draw(at: CGPoint(x: bounds.width - vSz.width, y: y + 1), withAttributes: valAttrs)

            // Name (truncated to fit before value)
            let nameW = max(20, bounds.width - vSz.width - 20)
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let nameAttrs: [NSAttributedString.Key: Any] = [
                .font: DisplayNumberFont.native(size: 11.5),
                .foregroundColor: RecapTheme.ink,
                .paragraphStyle: para,
            ]
            (entry.name as NSString).draw(in: CGRect(x: 13, y: y, width: nameW, height: 16), withAttributes: nameAttrs)

            // 3.5px micro-bar track
            let trackRect = CGRect(x: 0, y: y + 19, width: bounds.width, height: 3.5)
            let trackPath = CGPath(roundedRect: trackRect, cornerWidth: 1.75, cornerHeight: 1.75, transform: nil)
            ctx.addPath(trackPath)
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.06).cgColor)
            ctx.fillPath()

            let fillW = max(4, bounds.width * CGFloat(max(0.02, min(1.0, entry.fraction))))
            let fillRect = CGRect(x: 0, y: y + 19, width: fillW, height: 3.5)
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: 1.75, cornerHeight: 1.75, transform: nil)
            ctx.addPath(fillPath)
            ctx.setFillColor(entry.dotColor.withAlphaComponent(entry.highlightValue ? 1.0 : 0.45).cgColor)
            ctx.fillPath()
        }
    }
}

// MARK: - 9. Model releases and Agent tools

@MainActor
func recapChronicleView(_ report: AnnualRecapReport, chinese: Bool) -> NSView {
    let view = NSHostingView(rootView: ChroniclePanel(report: report, chinese: chinese))
    view.sizingOptions = []
    return view
}


// Branches represent a vendor's publishing span, not product dependencies.
// Lay out only the filtered events, reusing a lane once its last event has passed.
struct ChronicleGraph {
    typealias Match = AnnualRecapReport.ChronicleMatch
    struct Branch {
        let vendor: String
        let lane: Int
        let start: Int
        let end: Int
    }

    let events: [Match]
    let branches: [Branch]
    let laneCount: Int

    init(_ events: [Match]) {
        self.events = events
        let groups = Dictionary(grouping: events.indices, by: { events[$0].node.vendor })
        var ends: [Int] = []
        var paths: [Branch] = []
        for (i, event) in events.enumerated() {
            let vendor = event.node.vendor
            guard let indices = groups[vendor], indices.first == i, let last = indices.last, last > i else { continue }
            let lane = ends.firstIndex { $0 < i } ?? ends.count
            if lane == ends.count { ends.append(last) } else { ends[lane] = last }
            paths.append(Branch(vendor: vendor, lane: lane + 1, start: i, end: last))
        }
        branches = paths
        laneCount = ends.count
    }

    static func color(_ vendor: String) -> Color {
        switch vendor {
        case "ANTHROPIC": Color(red: 1, green: 0.53, blue: 0.34)
        case "MOONSHOT AI": Color(red: 0.35, green: 0.78, blue: 1)
        case "OPENAI": .mint
        case "Z.AI": Color(red: 0.75, green: 0.57, blue: 1)
        case "MINIMAX": .pink
        case "ALIBABA": .orange
        case "GOOGLE": Color(red: 0.47, green: 0.59, blue: 1)
        case "CURSOR": Color(red: 0.94, green: 0.88, blue: 0.67)
        case "DEEPSEEK": .cyan
        default: .white
        }
    }
}

private struct ChronicleTracks: View {
    let graph: ChronicleGraph
    let index: Int
    let selectedVendor: String?
    let centerY: CGFloat

    var body: some View {
        Canvas { context, size in
            let event = graph.events[index]
            let vendor = event.node.vendor
            let step = (size.width - 18) / CGFloat(max(1, graph.laneCount))
            let trunk: CGFloat = 9
            let y = centerY
            let h = size.height
            var spine = Path()
            spine.move(to: CGPoint(x: trunk, y: index == 0 ? 4 : 0))
            spine.addLine(to: CGPoint(x: trunk, y: index == graph.events.count - 1 ? h - 4 : h))
            context.stroke(spine, with: .color(.white.opacity(0.28)), lineWidth: 1.5)
            var nodeX = trunk
            for branch in graph.branches where branch.start <= index && index <= branch.end {
                let x = trunk + CGFloat(branch.lane) * step
                let focused = selectedVendor == nil || branch.vendor == selectedVendor
                if branch.vendor == vendor { nodeX = x }
                var path = Path()
                if branch.start == index {
                    path.move(to: CGPoint(x: trunk, y: 4))
                    path.addCurve(to: CGPoint(x: x, y: y),
                                  control1: CGPoint(x: trunk, y: y - 7),
                                  control2: CGPoint(x: x, y: 5))
                } else {
                    path.move(to: CGPoint(x: x, y: 0))
                }
                if branch.end == index {
                    path.addLine(to: CGPoint(x: x, y: h - 24))
                    path.addCurve(to: CGPoint(x: trunk, y: h - 4),
                                  control1: CGPoint(x: x, y: h - 8),
                                  control2: CGPoint(x: trunk, y: h - 18))
                } else {
                    path.addLine(to: CGPoint(x: x, y: h))
                }
                context.stroke(path, with: .color(ChronicleGraph.color(branch.vendor).opacity(focused ? 0.9 : 0.2)),
                               lineWidth: branch.vendor == selectedVendor ? 2.8 : 2)
            }
            let tint = ChronicleGraph.color(vendor)
            if nodeX + 13 < size.width {
                var guide = Path()
                guide.move(to: CGPoint(x: nodeX + 10, y: y))
                guide.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(guide, with: .color(tint.opacity(selectedVendor == vendor ? 0.75 : 0.32)),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }
            func dot(_ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: nodeX - radius, y: y - radius, width: radius * 2, height: radius * 2))
            }
            context.fill(dot(6), with: .color(.black))
            context.fill(dot(4.5), with: .color(tint))
            if event.isMatched {
                context.stroke(dot(7.5), with: .color(.mint), lineWidth: 1.5)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct ChronicleLogRow: View {
    let graph: ChronicleGraph
    let index: Int
    let chinese: Bool
    @Binding var selection: String?
    let open: (URL) -> Void

    var body: some View {
        let match = graph.events[index]
        let node = match.node
        let title = chinese ? node.eraZh : node.eraEn
        let active = selection == match.id
        let selectedVendor = graph.events.first(where: { $0.id == selection })?.node.vendor
        let tint = ChronicleGraph.color(node.vendor)
        #if os(macOS)
        let width = CGFloat(graph.laneCount) * 14 + 18
        #else
        let width = CGFloat(graph.laneCount) * 8 + 18
        #endif
        HStack(alignment: .top, spacing: 4) {
            Button {
                selection = active ? nil : match.id
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(verbatim: String(node.date.suffix(5))).monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(verbatim: node.vendor).foregroundStyle(tint).fontWeight(.semibold)
                        #if os(macOS)
                        Text(node.category.title(chinese: chinese)).foregroundStyle(.secondary)
                        #endif
                        Image(systemName: active ? "chevron.up" : "chevron.down")
                            .imageScale(.small).foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    Text(verbatim: title).font(.headline)
                    if active {
                        Text(verbatim: chinese ? node.eventZh : node.eventEn)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let first = match.firstDate, let name = match.matchedModel ?? match.matchedClient.map({ clientName($0) }) {
                        Text(verbatim: chinese ? "\(first.suffix(5)) 首次使用 \(name)" : "First use of \(name) on \(first.suffix(5))")
                            .font(.caption).foregroundStyle(.mint)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
                .frame(minHeight: 60)
                .padding(.leading, width + 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(active ? (chinese ? "已展开" : "Expanded") : (chinese ? "已收起" : "Collapsed"))
            .accessibilityIdentifier("recap-event-" + node.id)
            .accessibilityHint(active ? (chinese ? "收起详情" : "Collapse details") : (chinese ? "展开详情并突出同一厂商的发布记录" : "Show details and highlight this vendor"))
            if let url = node.officialURL {
                Button { open(url) } label: {
                    Image(systemName: "arrow.up.right")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel((chinese ? "查看来源 " : "View source for ") + title)
                .accessibilityIdentifier("recap-source-" + node.id)
                .help(url.host ?? "")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(alignment: .leading) {
            ChronicleTracks(graph: graph, index: index, selectedVendor: selectedVendor, centerY: 29)
                .frame(width: width)
        }
        .background(active ? tint.opacity(0.09) : Color.clear)
    }
}

private struct ChroniclePanel: View {
    typealias Category = AnnualRecapChronicle.Category
    let report: AnnualRecapReport
    let chinese: Bool
    @State private var category: Category?
    @State private var selectedEvent: String?

    var body: some View {
        let rows = report.chronicleMatches.filter { category == nil || $0.node.category == category }
        let graph = ChronicleGraph(rows)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Text(verbatim: chinese ? "历史的进程" : "AI history")
                        .font(.system(size: 21, weight: .bold))
                    Text(verbatim: chinese ? "\(rows.count) 件大事" : "\(rows.count) events")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Picker(chinese ? "事件类型" : "Event type", selection: $category) {
                        Text(chinese ? "全部" : "All").tag(nil as Category?)
                        ForEach(Category.allCases, id: \.self) { kind in
                            Text(kind.title(chinese: chinese)).tag(Optional(kind))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 226)
                    .accessibilityIdentifier("recap-chronicle-filter")
                }
                .padding(.horizontal, 20)
                .frame(height: 64)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows.indices, id: \.self) { index in
                            ChronicleLogRow(graph: graph, index: index, chinese: chinese, selection: $selectedEvent) {
                                NSWorkspace.shared.open($0)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .id(category)
                .onChange(of: category) { _, _ in selectedEvent = nil }
            }
            if !report.personalMilestones.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    Text(chinese ? "个人的奋斗" : "My year")
                        .font(.system(size: 21, weight: .bold))
                        .padding(.horizontal, 20)
                        .frame(height: 64)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(report.personalMilestones) { item in
                                milestone(item)
                                Divider()
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                .frame(minWidth: 300, idealWidth: 350, maxWidth: 390)
                .background(Color.mint.opacity(0.045))
            }
        }
        .background(Color(nsColor: RecapTheme.cellBg))
        .environment(\.colorScheme, .dark)
    }

    private func milestone(_ item: AnnualRecapReport.PersonalMilestone) -> some View {
        let title: String = switch item.kind {
        case "firstTick": chinese ? "今年第一笔用量" : "First activity of the year"
        case "client": chinese ? "首次使用 \(clientName(item.label))" : "First use of \(clientName(item.label))"
        case "model": chinese ? "首次使用 \(item.label)" : "First use of \(item.label)"
        default: chinese ? "单日用量最高" : "Busiest day"
        }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle().fill(.mint).frame(width: 7, height: 7)
                Text(verbatim: item.date).font(.system(size: 12, design: .monospaced)).foregroundStyle(.mint)
            }
            Text(verbatim: title).font(.system(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            if item.tokens > 0 {
                let period = item.kind == "peakDay" ? (chinese ? "当天" : "That day") : (chinese ? "全年" : "Year total")
                Text(verbatim: "\(period) · \(RecapFormat.tokens(item.tokens, zh: chinese)) Tokens")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 13)
    }

}

// Years without editorial coverage keep the personal milestone timeline.
@MainActor
final class RecapChronicleTimelineView: TopView {
    private let report: AnnualRecapReport
    private let accent: NSColor
    private let rowHeight: CGFloat = 90
    private let headerHeight: CGFloat = 28

    init(report: AnnualRecapReport, accent: NSColor) {
        self.report = report
        self.accent = accent
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var preferredHeight: CGFloat {
        headerHeight + CGFloat(max(1, report.personalMilestones.count)) * rowHeight + 16
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawPersonalMilestonesFallback(in: ctx)
    }

    private func drawPersonalMilestonesFallback(in ctx: CGContext) {
        let milestones = report.personalMilestones
        guard !milestones.isEmpty else {
            drawEmptyMessage(RecapFormat.text("暂无年度里程碑记录", "No personal milestones recorded"), in: bounds)
            return
        }
        let zh = RecapFormat.isZh
        let spineX: CGFloat = 96
        let spineTop = headerHeight + 8
        let spineBottom = headerHeight + CGFloat(milestones.count) * rowHeight - 20

        let headStr = (zh ? "\(report.year) 个人里程碑时间轴" : "\(report.year) PERSONAL MILESTONES") as NSString
        headStr.draw(at: CGPoint(x: spineX + 24, y: 4), withAttributes: [
            .font: DisplayNumberFont.native(size: 10.5),
            .foregroundColor: accent,
        ])

        ctx.setFillColor(accent.withAlphaComponent(0.55).cgColor)
        ctx.fill(CGRect(x: spineX - 0.75, y: spineTop, width: 1.5, height: max(4, spineBottom - spineTop)))

        for (i, item) in milestones.enumerated() {
            let y = headerHeight + CGFloat(i) * rowHeight
            let dotCenter = CGPoint(x: spineX, y: y + 22)

            ctx.setFillColor(RecapTheme.cellBg.cgColor)
            ctx.fillEllipse(in: CGRect(x: dotCenter.x - 8, y: dotCenter.y - 8, width: 16, height: 16))
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(2.4)
            ctx.strokeEllipse(in: CGRect(x: dotCenter.x - 4.5, y: dotCenter.y - 4.5, width: 9, height: 9))

            let dateStr = item.date as NSString
            let dAttrs: [NSAttributedString.Key: Any] = [.font: DisplayNumberFont.native(size: 11), .foregroundColor: RecapTheme.silver]
            let dSz = dateStr.size(withAttributes: dAttrs)
            dateStr.draw(at: CGPoint(x: spineX - 18 - dSz.width, y: y + 15), withAttributes: dAttrs)

            let kindLabel: String = switch item.kind {
            case "firstTick": RecapFormat.text("年度首次点亮", "First Activity")
            case "client": RecapFormat.text("接入工作台", "Workbench Joined")
            case "model": RecapFormat.text("首次运行模型", "Model Adopted")
            case "peakDay": RecapFormat.text("年度峰值日", "Peak Volume Day")
            default: item.kind
            }
            (kindLabel as NSString).draw(at: CGPoint(x: spineX + 24, y: y + 8), withAttributes: [
                .font: DisplayNumberFont.native(size: 10),
                .foregroundColor: accent,
            ])
            let detail = item.tokens > 0
                ? "\(item.label) · \(RecapFormat.tokens(item.tokens))"
                : item.label
            (detail as NSString).draw(at: CGPoint(x: spineX + 24, y: y + 26), withAttributes: [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
                .foregroundColor: RecapTheme.ink,
            ])
        }
    }
}

// MARK: - Shared Empty Chart Helper

@MainActor
private func drawEmptyMessage(_ message: String, in bounds: NSRect) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12),
        .foregroundColor: RecapTheme.dim,
    ]
    let str = message as NSString
    let sz = str.size(withAttributes: attrs)
    str.draw(at: CGPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2), withAttributes: attrs)
}

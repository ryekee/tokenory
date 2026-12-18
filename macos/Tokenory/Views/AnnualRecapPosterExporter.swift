// [INPUT]: Merged AnnualRecapReport, target aspect ratio (16:9 or 9:16), and NSApp.applicationIconImage.
// [OUTPUT]: Offscreen CoreGraphics high-resolution PNG poster (1600x900 and 1080x1920), live NSImage preview, NSSavePanel export, and NSSharingServicePicker sharing.
// [POS]: Export and share engine for P7 of the Tokenory Annual Recap window.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import CoreGraphics
import UniformTypeIdentifiers

enum RecapPosterRatio: String, CaseIterable, Sendable {
    case landscape16x9 = "16:9"
    case portrait9x16 = "9:16"

    var pixelSize: CGSize {
        switch self {
        case .landscape16x9: CGSize(width: 1600, height: 900)
        case .portrait9x16: CGSize(width: 1080, height: 1920)
        }
    }

    var fileTag: String {
        switch self {
        case .landscape16x9: "desktop-16x9"
        case .portrait9x16: "story-9x16"
        }
    }
}

@MainActor
enum AnnualRecapPosterExporter {
    static func renderImage(report: AnnualRecapReport, ratio: RecapPosterRatio) -> NSImage? {
        guard let cgImage = renderCGImage(report: report, ratio: ratio) else { return nil }
        return NSImage(cgImage: cgImage, size: ratio.pixelSize)
    }

    static func renderPNGData(report: AnnualRecapReport, ratio: RecapPosterRatio) -> Data? {
        guard let cgImage = renderCGImage(report: report, ratio: ratio) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = ratio.pixelSize
        return rep.representation(using: .png, properties: [:])
    }

    static func savePNG(report: AnnualRecapReport, ratio: RecapPosterRatio, from window: NSWindow?) {
        guard let data = renderPNGData(report: report, ratio: ratio) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "tokenory-\(report.year)-recap-\(ratio.fileTag).png"
        panel.title = RecapFormat.text("导出年度总结海报", "Export Annual Recap Poster")

        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            try? data.write(to: url, options: .atomic)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }

    static func sharePNG(report: AnnualRecapReport, ratio: RecapPosterRatio, relativeTo view: NSView) {
        guard let image = renderImage(report: report, ratio: ratio) else { return }
        let picker = NSSharingServicePicker(items: [image])
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    // MARK: - CoreGraphics Offscreen Composition

    private static func renderCGImage(report: AnnualRecapReport, ratio: RecapPosterRatio) -> CGImage? {
        let size = ratio.pixelSize
        let width = Int(size.width)
        let height = Int(size.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Use flipped top-down coordinates for clean bento layout matching the web canvas reference
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let palette = RecapScenePalette.scene(6)
        let accent = palette.accent
        let zh = RecapFormat.isZh
        let isPortrait = ratio == .portrait9x16

        // 1. Diagonal metallic grain outer frame
        RecapNoiseGenerator.drawDiagonalPrism(
            in: ctx,
            rect: CGRect(origin: .zero, size: size),
            palette: palette,
            period: isPortrait ? 210 : 240,
            grainAlpha: 0.16,
            vignette: true
        )

        // 2. Inner pure black monolith container
        let pad: CGFloat = isPortrait ? 32 : 36
        let inner = CGRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2)
        let radius: CGFloat = isPortrait ? 24 : 20

        ctx.saveGState()
        let innerPath = CGPath(roundedRect: inner, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(innerPath)
        ctx.setFillColor(NSColor(recapHex: "#060608").cgColor)
        ctx.fillPath()
        ctx.addPath(innerPath)
        ctx.clip()

        let dividerColor = NSColor.white.withAlphaComponent(0.11).cgColor
        func hLine(_ x1: CGFloat, _ x2: CGFloat, _ y: CGFloat) {
            ctx.setStrokeColor(dividerColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x1, y: floor(y) + 0.5))
            ctx.addLine(to: CGPoint(x: x2, y: floor(y) + 0.5))
            ctx.strokePath()
        }
        func vLine(_ x: CGFloat, _ y1: CGFloat, _ y2: CGFloat) {
            ctx.setStrokeColor(dividerColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: floor(x) + 0.5, y: y1))
            ctx.addLine(to: CGPoint(x: floor(x) + 0.5, y: y2))
            ctx.strokePath()
        }

        // Derived poster metrics
        let yearCoveragePct = Int(round(Double(report.activeDays) / 365.0 * 100.0))
        let streakSpan: String = {
            if let s = report.longestStreakStart, let e = report.longestStreakEnd {
                return "\(RecapFormat.shortMonthDay(s)) – \(RecapFormat.shortMonthDay(e))"
            }
            return "\(report.year)"
        }()
        let topModel = report.modelsByTokens.first
        let topModelName = topModel?.model ?? "—"
        let topModelSub: String = {
            guard let top = topModel else { return RecapFormat.text("暂无记录", "NO DATA") }
            return "\(RecapFormat.tokens(top.tokens, zh: zh)) · \(top.activeDays)\(zh ? " 天" : "d")"
        }()
        let matchedChronicles = report.chronicleMatches.filter(\.isMatched).count
        let totalChronicles = report.chronicleMatches.count
        let savedPct = report.cacheSavingsRate * 100.0
        let coveragePct = Int(round(report.pricedCoverageRate * 100.0))

        if !isPortrait {
            // === 16:9 LANDSCAPE (1600 x 900) ===
            let r1H: CGFloat = 246
            let r2H: CGFloat = 336
            let r3H: CGFloat = inner.height - r1H - r2H
            let r1Y = inner.minY
            let r2Y = r1Y + r1H
            let r3Y = r2Y + r2H
            let c4W = inner.width / 4
            let c3W = inner.width / 3

            hLine(inner.minX, inner.maxX, r2Y)
            hLine(inner.minX, inner.maxX, r3Y)
            vLine(inner.minX + c4W, r1Y, r2Y)
            vLine(inner.minX + c4W * 2, r1Y, r2Y)
            vLine(inner.minX + c4W * 3, r1Y, r2Y)
            vLine(inner.minX + c4W, r2Y, r3Y)
            vLine(inner.minX + c4W * 3, r2Y, r3Y)
            vLine(inner.minX + c3W, r3Y, inner.maxY)
            vLine(inner.minX + c3W * 2, r3Y, inner.maxY)

            // Row 1
            drawMetricCell(
                in: CGRect(x: inner.minX, y: r1Y, width: c4W, height: r1H),
                label: zh ? "年度总用量" : "TOTAL TOKENS",
                tag: "TOKENS",
                tagColor: RecapTheme.dim,
                value: RecapFormat.tokens(report.totalTokens, zh: zh),
                valueColor: RecapTheme.ink,
                valueSize: 42,
                sub: zh ? "日均 \(RecapFormat.tokens(report.dailyAvgTokens, zh: true))" : "DAILY AVG \(RecapFormat.tokens(report.dailyAvgTokens, zh: false))"
            )
            drawMetricCell(
                in: CGRect(x: inner.minX + c4W, y: r1Y, width: c4W, height: r1H),
                label: zh ? "等价 API 费用" : "EQUIVALENT COST",
                tag: "USD",
                tagColor: RecapTheme.dim,
                value: RecapFormat.usd(report.totalCostUsd),
                valueColor: RecapTheme.ink,
                valueSize: 44,
                sub: zh ? "\(coveragePct)% 标准费率计价" : "\(coveragePct)% PRICED COVERAGE"
            )
            drawMetricCell(
                in: CGRect(x: inner.minX + c4W * 2, y: r1Y, width: c4W, height: r1H),
                label: zh ? "活跃天数" : "ACTIVE DAYS",
                tag: "\(report.year)",
                tagColor: RecapTheme.dim,
                value: zh ? "\(RecapFormat.integer(report.activeDays)) 天" : RecapFormat.integer(report.activeDays),
                valueColor: RecapTheme.ink,
                valueSize: 44,
                sub: zh ? "全年覆盖 \(yearCoveragePct)%" : "\(yearCoveragePct)% OF THE YEAR"
            )
            drawMetricCell(
                in: CGRect(x: inner.minX + c4W * 3, y: r1Y, width: c4W, height: r1H),
                label: zh ? "最长连击" : "LONGEST STREAK",
                tag: "STREAK",
                tagColor: accent.withAlphaComponent(0.85),
                value: zh ? "\(RecapFormat.integer(report.longestStreak)) 天" : "\(RecapFormat.integer(report.longestStreak))d",
                valueColor: accent,
                valueSize: 44,
                sub: streakSpan
            )

            // Row 2: Left Cache Hit | Center Hero | Right Top Model
            let cacheRect = CGRect(x: inner.minX, y: r2Y, width: c4W, height: r2H)
            drawMetricCell(
                in: cacheRect,
                label: zh ? "缓存命中率" : "CACHE HIT RATE",
                tag: report.hasCacheSavings ? String(format: "-%.1f%%", savedPct) : "CACHE",
                tagColor: RecapTheme.emerald,
                value: String(format: "%.1f%%", report.cacheHitRate * 100),
                valueColor: RecapTheme.emerald,
                valueSize: 46,
                sub: report.hasCacheSavings
                    ? (zh ? "缓存净省 \(RecapFormat.usd(report.cacheSavingsUsd))" : "SAVED \(RecapFormat.usd(report.cacheSavingsUsd))")
                    : "\(RecapFormat.tokens(report.totalCacheRead, zh: zh)) \(zh ? "缓存读取" : "CACHED")"
            )
            drawCacheMiniBar(in: ctx, rect: CGRect(x: cacheRect.minX + 28, y: cacheRect.maxY - 64, width: cacheRect.width - 56, height: 10), savedRate: report.hasCacheSavings ? report.cacheSavingsRate : report.cacheHitRate)

            drawHeroCenterCell(in: ctx, rect: CGRect(x: inner.minX + c4W, y: r2Y, width: c4W * 2, height: r2H), report: report, palette: palette, zh: zh, isPortrait: false)

            drawMetricCell(
                in: CGRect(x: inner.minX + c4W * 3, y: r2Y, width: c4W, height: r2H),
                label: zh ? "年度头号模型" : "TOP MODEL",
                tag: "#1",
                tagColor: accent.withAlphaComponent(0.85),
                value: topModelName,
                valueColor: RecapTheme.ink,
                valueSize: 32,
                sub: topModelSub
            )

            // Row 3: 3 equal columns (gracefully degraded if absent)
            drawRow3Cells(
                in: ctx,
                rects: [
                    CGRect(x: inner.minX, y: r3Y, width: c3W, height: r3H),
                    CGRect(x: inner.minX + c3W, y: r3Y, width: c3W, height: r3H),
                    CGRect(x: inner.minX + c3W * 2, y: r3Y, width: c3W, height: r3H),
                ],
                report: report,
                accent: accent,
                matchedChronicles: matchedChronicles,
                totalChronicles: totalChronicles,
                zh: zh
            )
        } else {
            // === 9:16 PORTRAIT (1080 x 1920) ===
            let rowH: [CGFloat] = [360, 280, 270, 290, 310, inner.height - (360 + 280 + 270 + 290 + 310)]
            var rowY: [CGFloat] = [inner.minY]
            for i in 0..<(rowH.count - 1) { rowY.append(rowY[i] + rowH[i]) }
            let halfW = inner.width / 2

            for i in 1..<rowY.count { hLine(inner.minX, inner.maxX, rowY[i]) }
            vLine(inner.minX + halfW, rowY[1], rowY[2])
            vLine(inner.minX + halfW, rowY[2], rowY[3])
            vLine(inner.minX + halfW, rowY[3], rowY[4])
            vLine(inner.minX + halfW, rowY[5], inner.maxY)

            // Row 0: Hero
            drawHeroCenterCell(in: ctx, rect: CGRect(x: inner.minX, y: rowY[0], width: inner.width, height: rowH[0]), report: report, palette: palette, zh: zh, isPortrait: true)

            // Row 1: Tokens | Cost
            drawMetricCell(
                in: CGRect(x: inner.minX, y: rowY[1], width: halfW, height: rowH[1]),
                label: zh ? "年度总用量" : "TOTAL TOKENS",
                tag: "TOKENS",
                tagColor: RecapTheme.dim,
                value: RecapFormat.tokens(report.totalTokens, zh: zh),
                valueColor: RecapTheme.ink,
                valueSize: 48,
                sub: zh ? "日均 \(RecapFormat.tokens(report.dailyAvgTokens, zh: true))" : "AVG \(RecapFormat.tokens(report.dailyAvgTokens, zh: false))/DAY"
            )
            drawMetricCell(
                in: CGRect(x: inner.minX + halfW, y: rowY[1], width: halfW, height: rowH[1]),
                label: zh ? "等价 API 费用" : "EQUIVALENT COST",
                tag: "USD",
                tagColor: RecapTheme.dim,
                value: RecapFormat.usd(report.totalCostUsd),
                valueColor: RecapTheme.ink,
                valueSize: 48,
                sub: zh ? "\(coveragePct)% 标准费率计价" : "\(coveragePct)% PRICED"
            )

            // Row 2: Active Days | Longest Streak
            drawMetricCell(
                in: CGRect(x: inner.minX, y: rowY[2], width: halfW, height: rowH[2]),
                label: zh ? "活跃天数" : "ACTIVE DAYS",
                tag: "\(report.year)",
                tagColor: RecapTheme.dim,
                value: zh ? "\(RecapFormat.integer(report.activeDays)) 天" : RecapFormat.integer(report.activeDays),
                valueColor: RecapTheme.ink,
                valueSize: 48,
                sub: zh ? "覆盖全年 \(yearCoveragePct)%" : "\(yearCoveragePct)% OF YEAR"
            )
            drawMetricCell(
                in: CGRect(x: inner.minX + halfW, y: rowY[2], width: halfW, height: rowH[2]),
                label: zh ? "最长连击" : "LONGEST STREAK",
                tag: "STREAK",
                tagColor: accent.withAlphaComponent(0.85),
                value: zh ? "\(RecapFormat.integer(report.longestStreak)) 天" : "\(RecapFormat.integer(report.longestStreak))d",
                valueColor: accent,
                valueSize: 48,
                sub: streakSpan
            )

            // Row 3: Top Model | Subagents (or Requests)
            drawMetricCell(
                in: CGRect(x: inner.minX, y: rowY[3], width: halfW, height: rowH[3]),
                label: zh ? "年度头号模型" : "TOP MODEL",
                tag: "#1",
                tagColor: accent.withAlphaComponent(0.85),
                value: topModelName,
                valueColor: RecapTheme.ink,
                valueSize: 36,
                sub: topModelSub
            )
            if report.hasSubagents {
                drawMetricCell(
                    in: CGRect(x: inner.minX + halfW, y: rowY[3], width: halfW, height: rowH[3]),
                    label: zh ? "子代理军团" : "SUBAGENTS",
                    tag: "SWARM",
                    tagColor: RecapTheme.dim,
                    value: RecapFormat.integer(report.subagents.total),
                    valueColor: RecapTheme.ink,
                    valueSize: 48,
                    sub: "Codex \(report.subagents.codexTotal) · AG \(report.subagents.antigravityTotal) · Claude \(report.subagents.claudeTotal)"
                )
            } else {
                drawMetricCell(
                    in: CGRect(x: inner.minX + halfW, y: rowY[3], width: halfW, height: rowH[3]),
                    label: zh ? "累计请求数" : "TOTAL REQUESTS",
                    tag: "CALLS",
                    tagColor: RecapTheme.dim,
                    value: RecapFormat.integer(report.totalRequests),
                    valueColor: RecapTheme.ink,
                    valueSize: 46,
                    sub: "\(report.clients.count) \(zh ? "个工作台" : "TOOLS") · \(report.modelsByTokens.count) \(zh ? "个模型" : "MODELS")"
                )
            }

            // Row 4: Full-width Cache Hit & Deduction Bar
            let pCacheRect = CGRect(x: inner.minX, y: rowY[4], width: inner.width, height: rowH[4])
            drawMetricCell(
                in: pCacheRect,
                label: zh ? "PROMPT CACHE 命中率与费用削减" : "PROMPT CACHE HIT RATE & SAVINGS",
                tag: report.hasCacheSavings ? String(format: "%@ %.1f%%", zh ? "削减" : "SLASHED", savedPct) : "CACHE",
                tagColor: RecapTheme.emerald,
                value: String(format: "%.1f%%", report.cacheHitRate * 100),
                valueColor: RecapTheme.emerald,
                valueSize: 54,
                sub: report.hasCacheSavings
                    ? "\(RecapFormat.usd(report.uncachedEstimatedCostUsd))  →  \(RecapFormat.usd(report.totalCostUsd))   ·   \(zh ? "省下" : "SAVED") \(RecapFormat.usd(report.cacheSavingsUsd))"
                    : "\(RecapFormat.tokens(report.totalCacheRead, zh: zh)) \(zh ? "缓存读取" : "CACHED READS")"
            )
            drawCacheMiniBar(in: ctx, rect: CGRect(x: pCacheRect.minX + 28, y: pCacheRect.maxY - 72, width: pCacheRect.width - 56, height: 16), savedRate: report.hasCacheSavings ? report.cacheSavingsRate : report.cacheHitRate)

            // Row 5: Late-Night (or Peak Day) | Era Waves (or Agent Hours)
            let r5Left = CGRect(x: inner.minX, y: rowY[5], width: halfW, height: rowH[5])
            let r5Right = CGRect(x: inner.minX + halfW, y: rowY[5], width: halfW, height: rowH[5])
            if let auto = report.topAutoRuns.first {
                let mins = max(1, Int(round(Double(auto.durationMs) / 60_000.0)))
                drawMetricCell(
                    in: r5Left,
                    label: zh ? "深夜无人值守" : "UNMANNED LATE NIGHT",
                    tag: RecapFormat.shortMonthDay(auto.date),
                    tagColor: accent.withAlphaComponent(0.85),
                    value: RecapFormat.hourString(auto.hour),
                    valueColor: RecapTheme.ink,
                    valueSize: 44,
                    sub: "\(RecapFormat.integer(auto.toolCalls)) \(zh ? "次工具 · \(mins) 分钟" : "TOOLS · \(mins)M")"
                )
            } else if let peak = report.peakDays.first {
                drawMetricCell(
                    in: r5Left,
                    label: zh ? "年度峰值日" : "PEAK VOLUME DAY",
                    tag: RecapFormat.shortMonthDay(peak.date),
                    tagColor: accent.withAlphaComponent(0.85),
                    value: RecapFormat.tokens(peak.tokens, zh: zh),
                    valueColor: RecapTheme.ink,
                    valueSize: 42,
                    sub: peak.topModel ?? peak.topClient ?? peak.date
                )
            } else {
                drawMetricCell(
                    in: r5Left,
                    label: zh ? "Agent 累计工时" : "AGENT WORK TIME",
                    tag: "HOURS",
                    tagColor: RecapTheme.dim,
                    value: String(format: "%.1fh", report.totalAgentHours),
                    valueColor: RecapTheme.ink,
                    valueSize: 44,
                    sub: zh ? "全年自动协作时长" : "RECORDED AGENT HOURS"
                )
            }

            if report.hasChronicle {
                drawMetricCell(
                    in: r5Right,
                    label: zh ? "跨越时代浪潮" : "MODEL ERA WAVES",
                    tag: "ERAS",
                    tagColor: RecapTheme.dim,
                    value: "\(matchedChronicles) / \(totalChronicles)",
                    valueColor: RecapTheme.ink,
                    valueSize: 46,
                    sub: zh ? "命中本年度行业关键节点" : "INDUSTRY MILESTONES TRACKED"
                )
                drawEraPills(in: ctx, rect: CGRect(x: r5Right.minX + 28, y: r5Right.maxY - 68, width: r5Right.width - 56, height: 8), total: totalChronicles, matched: matchedChronicles, accent: accent)
            } else {
                drawMetricCell(
                    in: r5Right,
                    label: zh ? "模型与工作台" : "ARSENAL BREADTH",
                    tag: "STACK",
                    tagColor: RecapTheme.dim,
                    value: "\(report.modelsByTokens.count)",
                    valueColor: RecapTheme.ink,
                    valueSize: 46,
                    sub: "\(report.clients.count) \(zh ? "个工作台" : "TOOLS") · \(report.crownSpans.count) \(zh ? "次换王" : "CROWN SPANS")"
                )
            }
        }

        ctx.restoreGState()

        // 3. Crisp 1px specular rim around inner monolith
        let rimPath = CGPath(roundedRect: inner.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(rimPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()

        return ctx.makeImage()
    }

    private static func drawHeroCenterCell(
        in ctx: CGContext,
        rect: CGRect,
        report: AnnualRecapReport,
        palette: RecapScenePalette,
        zh: Bool,
        isPortrait: Bool
    ) {
        ctx.saveGState()
        ctx.clip(to: rect)
        RecapNoiseGenerator.drawDiagonalPrism(
            in: ctx,
            rect: rect,
            palette: palette,
            period: 150,
            grainAlpha: 0.22,
            vignette: false
        )
        let scrim: [CGColor] = [
            NSColor.black.withAlphaComponent(0.18).cgColor,
            NSColor.black.withAlphaComponent(0.68).cgColor,
        ]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: scrim as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.minX, y: rect.maxY), options: [])
        }

        let pad: CGFloat = isPortrait ? 36 : 32
        // Top brand bar with real AppIcon
        let iconSize: CGFloat = isPortrait ? 44 : 38
        let iconRect = CGRect(x: rect.minX + pad, y: rect.minY + pad, width: iconSize, height: iconSize)
        if let icon = NSApp.applicationIconImage {
            ctx.saveGState()
            let rr = CGPath(roundedRect: iconRect, cornerWidth: iconSize * 0.23, cornerHeight: iconSize * 0.23, transform: nil)
            ctx.addPath(rr)
            ctx.clip()
            icon.draw(in: iconRect)
            ctx.restoreGState()
        }

        let brandStr = "Tokenory" as NSString
        brandStr.draw(at: CGPoint(x: iconRect.maxX + 12, y: iconRect.minY + (iconSize - 22) / 2), withAttributes: [
            .font: NSFont.systemFont(ofSize: isPortrait ? 20 : 18, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.94),
        ])

        let tagStr = "RECAP [\(report.year)]" as NSString
        let tagAttrs: [NSAttributedString.Key: Any] = [
            .font: DisplayNumberFont.native(size: isPortrait ? 16 : 14),
            .foregroundColor: NSColor.white.withAlphaComponent(0.86),
        ]
        let tSz = tagStr.size(withAttributes: tagAttrs)
        tagStr.draw(at: CGPoint(x: rect.maxX - pad - tSz.width, y: iconRect.minY + (iconSize - tSz.height) / 2), withAttributes: tagAttrs)

        // Bottom Persona Title & Subtitle
        let personaTitle = zh ? report.persona.titleZh : report.persona.titleEn
        let personaSub = zh ? report.persona.subtitleZh : report.persona.subtitleEn
        let scopeNote = report.deviceCount > 1
            ? (zh ? "· 已合并 \(report.deviceCount) 台 Mac 账本" : "· MERGED \(report.deviceCount) MACS")
            : (zh ? "· 本地算力账本" : "· LOCAL LEDGER")

        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: isPortrait ? 20 : 17, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.88),
        ]
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: isPortrait ? 52 : 44, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let kickerAttrs: [NSAttributedString.Key: Any] = [
            .font: DisplayNumberFont.native(size: isPortrait ? 15 : 13),
            .foregroundColor: NSColor.white.withAlphaComponent(0.80),
        ]

        let subRect = CGRect(x: rect.minX + pad, y: rect.maxY - pad - (isPortrait ? 58 : 48), width: rect.width - pad * 2, height: 54)
        (personaSub as NSString).draw(in: subRect, withAttributes: subAttrs)

        let titleY = subRect.minY - (isPortrait ? 68 : 56)
        (personaTitle as NSString).draw(at: CGPoint(x: rect.minX + pad, y: titleY), withAttributes: titleAttrs)

        let kickerText = "\(report.year) PERSONA \(scopeNote)"
        (kickerText as NSString).draw(at: CGPoint(x: rect.minX + pad, y: titleY - 24), withAttributes: kickerAttrs)

        ctx.restoreGState()
    }

    private static func drawMetricCell(
        in rect: CGRect,
        label: String,
        tag: String,
        tagColor: NSColor,
        value: String,
        valueColor: NSColor,
        valueSize: CGFloat,
        sub: String
    ) {
        let pad: CGFloat = 28

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: DisplayNumberFont.native(size: 13),
            .foregroundColor: RecapTheme.dim,
        ]
        (label as NSString).draw(at: CGPoint(x: rect.minX + pad, y: rect.minY + pad), withAttributes: labelAttrs)

        let tagAttrs: [NSAttributedString.Key: Any] = [
            .font: DisplayNumberFont.native(size: 13),
            .foregroundColor: tagColor,
        ]
        let tagStr = tag as NSString
        let tSz = tagStr.size(withAttributes: tagAttrs)
        tagStr.draw(at: CGPoint(x: rect.maxX - pad - tSz.width, y: rect.minY + pad), withAttributes: tagAttrs)

        // Value (auto-fit width if long model name)
        var fontSize = valueSize
        let maxW = rect.width - pad * 2
        while fontSize > 20 {
            let sz = (value as NSString).size(withAttributes: [.font: DisplayNumberFont.native(size: fontSize)])
            if sz.width <= maxW { break }
            fontSize -= 2
        }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let valAttrs: [NSAttributedString.Key: Any] = [
            .font: DisplayNumberFont.native(size: fontSize),
            .foregroundColor: valueColor,
            .paragraphStyle: para,
        ]
        let valY = rect.minY + rect.height * 0.42 - fontSize * 0.45
        (value as NSString).draw(in: CGRect(x: rect.minX + pad, y: valY, width: maxW, height: fontSize * 1.4), withAttributes: valAttrs)

        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: DisplayNumberFont.native(size: 13),
            .foregroundColor: RecapTheme.muted,
            .paragraphStyle: para,
        ]
        (sub as NSString).draw(in: CGRect(x: rect.minX + pad, y: rect.maxY - pad - 18, width: maxW, height: 20), withAttributes: subAttrs)
    }

    private static func drawCacheMiniBar(in ctx: CGContext, rect: CGRect, savedRate: Double) {
        let track = CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
        ctx.addPath(track)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        ctx.fillPath()

        let frac = CGFloat(max(0.06, min(1.0, savedRate)))
        let fillRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width * frac, height: rect.height)
        let fill = CGPath(roundedRect: fillRect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
        ctx.addPath(fill)
        ctx.setFillColor(RecapTheme.emerald.cgColor)
        ctx.fillPath()
    }

    private static func drawEraPills(in ctx: CGContext, rect: CGRect, total: Int, matched: Int, accent: NSColor) {
        let count = max(1, total)
        let gap: CGFloat = 6
        let pw = (rect.width - gap * CGFloat(count - 1)) / CGFloat(count)
        for i in 0..<count {
            let pr = CGRect(x: rect.minX + CGFloat(i) * (pw + gap), y: rect.minY, width: pw, height: rect.height)
            let path = CGPath(roundedRect: pr, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor((i < matched ? accent : NSColor.white.withAlphaComponent(0.12)).cgColor)
            ctx.fillPath()
        }
    }

    private static func drawRow3Cells(
        in ctx: CGContext,
        rects: [CGRect],
        report: AnnualRecapReport,
        accent: NSColor,
        matchedChronicles: Int,
        totalChronicles: Int,
        zh: Bool
    ) {
        // Cell 1: Subagents or Total Requests
        if report.hasSubagents {
            drawMetricCell(
                in: rects[0],
                label: zh ? "子代理军团" : "SUBAGENT SWARM",
                tag: "AGENTS",
                tagColor: RecapTheme.dim,
                value: RecapFormat.integer(report.subagents.total),
                valueColor: RecapTheme.ink,
                valueSize: 44,
                sub: "Codex \(report.subagents.codexTotal) · AG \(report.subagents.antigravityTotal) · Claude \(report.subagents.claudeTotal)"
            )
        } else {
            drawMetricCell(
                in: rects[0],
                label: zh ? "累计请求数" : "TOTAL REQUESTS",
                tag: "REQUESTS",
                tagColor: RecapTheme.dim,
                value: RecapFormat.integer(report.totalRequests),
                valueColor: RecapTheme.ink,
                valueSize: 44,
                sub: "\(report.clients.count) \(zh ? "个工作台" : "TOOLS") · \(report.modelsByTokens.count) \(zh ? "个模型" : "MODELS")"
            )
        }

        // Cell 2: Late-Night Unmanned Run or Peak Day
        if let auto = report.topAutoRuns.first {
            let mins = max(1, Int(round(Double(auto.durationMs) / 60_000.0)))
            drawMetricCell(
                in: rects[1],
                label: zh ? "深夜无人值守纪录" : "UNMANNED LATE-NIGHT RUN",
                tag: RecapFormat.shortMonthDay(auto.date),
                tagColor: accent.withAlphaComponent(0.85),
                value: "\(RecapFormat.hourString(auto.hour)) · \(RecapFormat.integer(auto.toolCalls))",
                valueColor: RecapTheme.ink,
                valueSize: 34,
                sub: zh ? "\(RecapFormat.integer(auto.toolCalls)) 次工具调用 · 持续 \(mins) 分钟" : "\(RecapFormat.integer(auto.toolCalls)) TOOL CALLS · \(mins)M SOLO"
            )
        } else if let peak = report.peakDays.first {
            drawMetricCell(
                in: rects[1],
                label: zh ? "年度单日峰值" : "PEAK VOLUME DAY",
                tag: RecapFormat.shortMonthDay(peak.date),
                tagColor: accent.withAlphaComponent(0.85),
                value: RecapFormat.tokens(peak.tokens, zh: zh),
                valueColor: RecapTheme.ink,
                valueSize: 40,
                sub: peak.topModel ?? peak.topClient ?? peak.date
            )
        } else {
            drawMetricCell(
                in: rects[1],
                label: zh ? "Agent 累计工时" : "AGENT WORK TIME",
                tag: "HOURS",
                tagColor: RecapTheme.dim,
                value: String(format: "%.1f hrs", report.totalAgentHours),
                valueColor: RecapTheme.ink,
                valueSize: 40,
                sub: zh ? "全年自动协作工时" : "RECORDED AGENT TIME"
            )
        }

        // Cell 3: Chronicle Waves or Arsenal Breadth
        if report.hasChronicle {
            drawMetricCell(
                in: rects[2],
                label: zh ? "跨越时代浪潮" : "MODEL ERA WAVES",
                tag: "ERAS",
                tagColor: RecapTheme.dim,
                value: "\(matchedChronicles) / \(totalChronicles)",
                valueColor: RecapTheme.ink,
                valueSize: 42,
                sub: zh ? "命中本年度行业标志节点" : "INDUSTRY MILESTONES TRACKED"
            )
            drawEraPills(in: ctx, rect: CGRect(x: rects[2].minX + 28, y: rects[2].maxY - 64, width: rects[2].width - 56, height: 8), total: totalChronicles, matched: matchedChronicles, accent: accent)
        } else {
            drawMetricCell(
                in: rects[2],
                label: zh ? "模型与工作台" : "ARSENAL BREADTH",
                tag: "STACK",
                tagColor: RecapTheme.dim,
                value: "\(report.modelsByTokens.count)",
                valueColor: RecapTheme.ink,
                valueSize: 42,
                sub: "\(report.clients.count) \(zh ? "个工作台" : "TOOLS") · \(report.crownSpans.count) \(zh ? "次换王" : "CROWN SPANS")"
            )
        }
    }
}

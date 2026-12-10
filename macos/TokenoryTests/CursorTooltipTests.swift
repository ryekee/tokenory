import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class CursorTooltipTests: XCTestCase {
    func testHoverFocusIsImmediateAndOnlyTheReadoutWaits() async throws {
        let hover = HoverDwell<Int>(delay: .milliseconds(40))
        hover.update(1)
        XCTAssertEqual(hover.target, 1)
        XCTAssertNil(hover.readoutTarget)
        hover.update(2)
        XCTAssertEqual(hover.target, 2)
        XCTAssertNil(hover.readoutTarget)

        // Repeated pointer samples for the same target must let the timer finish.
        let deadline = ContinuousClock.now + .seconds(1)
        while hover.readoutTarget == nil, ContinuousClock.now < deadline {
            hover.update(2)
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(hover.readoutTarget, 2)

        hover.update(3)
        XCTAssertEqual(hover.target, 3)
        XCTAssertNil(hover.readoutTarget)
        hover.update(nil)
        XCTAssertNil(hover.target)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(hover.readoutTarget)
    }

    func testCalendarWaitsLongerThanOtherReadouts() {
        XCTAssertGreaterThan(HoverDwell<Int>.calendarDelay, HoverDwell<Int>.standardDelay)
    }

    func testGroupedLabelsKeepTheReadoutAcrossGapsAndReenterImmediately() async throws {
        let hover = HoverDwell<Int>(delay: .milliseconds(30), groupReentry: .milliseconds(400))
        hover.update(1)
        hover.update(2)
        hover.update(nil, withinGroup: true)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(hover.readoutTarget)

        hover.update(2)
        let deadline = ContinuousClock.now + .seconds(1)
        while hover.readoutTarget == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(hover.readoutTarget, 2)
        hover.update(nil, withinGroup: true)
        XCTAssertNil(hover.target)
        XCTAssertEqual(hover.readoutTarget, 2)
        hover.update(3)
        XCTAssertEqual(hover.readoutTarget, 3)

        hover.update(nil, withinGroup: true)
        hover.update(nil)
        XCTAssertNil(hover.readoutTarget)
        hover.update(4)
        XCTAssertEqual(hover.readoutTarget, 4)

        hover.reset()
        hover.update(4)
        XCTAssertNil(hover.readoutTarget)
    }

    func testGroupedLabelRequiresDwellAfterReentryWindowExpires() async throws {
        let hover = HoverDwell<Int>(delay: .milliseconds(20), groupReentry: .milliseconds(30))
        hover.update(1)
        let deadline = ContinuousClock.now + .seconds(1)
        while hover.readoutTarget == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(hover.readoutTarget, 1)

        hover.update(nil)
        try await Task.sleep(for: .milliseconds(60))
        hover.update(2)
        XCTAssertNil(hover.readoutTarget)
    }

    func testFollowsPointerAndFlipsBesideTheSelectedMark() {
        let size = CGSize(width: 213, height: 84)
        let window = CGRect(x: 0, y: 0, width: 660, height: 440)
        for x in [24, 189, 435, 640] {
            let mark = CGRect(x: x - 18, y: 110, width: 36, height: 160)
            for y in [116, 145, 229] {
                let pointer = CGPoint(x: x, y: y)
                let card = CursorTooltipLayout.frame(size: size, pointer: pointer, mark: mark, bounds: window)
                XCTAssertTrue(window.contains(card))
                XCTAssertFalse(card.intersects(mark))
                XCTAssertFalse(card.contains(pointer))
                XCTAssertEqual(card.size, size)
                XCTAssertEqual(card.maxY, pointer.y + 5)
                if x == 640 { XCTAssertLessThan(card.maxX, mark.minX) }
                else if x == 24 { XCTAssertGreaterThan(card.minX, mark.maxX) }
            }
        }
    }

    func testWideValuePlacesReadoutVerticallyWithoutCoveringDigits() {
        let window = CGRect(x: 10, y: 15, width: 330, height: 300)
        let size = CGSize(width: 260, height: 80)
        for y in [30, 140, 250] {
            let value = CGRect(x: 56, y: y, width: 200, height: 36)
            let point = CGPoint(x: value.midX, y: value.midY)
            let card = CursorTooltipLayout.frame(size: size, pointer: point, mark: value, bounds: window)
            XCTAssertTrue(window.contains(card))
            XCTAssertFalse(card.intersects(value))
            XCTAssertFalse(card.contains(point))
        }
    }

    func testOverflowReadoutPrefersAboveTheTextLeadingEdge() {
        let window = CGRect(x: 0, y: 0, width: 400, height: 300)
        let size = CGSize(width: 160, height: 32)
        for y: CGFloat in [100, 270] {
            let mark = CGRect(x: 55, y: y, width: 92, height: 18)
            let card = CursorTooltipLayout.frame(size: size, pointer: .init(x: mark.midX, y: mark.midY),
                                                 mark: mark, bounds: window, aboveLeading: true)
            XCTAssertEqual(card.minX, mark.minX)
            XCTAssertTrue(window.contains(card))
            if y == 100 { XCTAssertGreaterThan(card.minY, mark.maxY) }
            else { XCTAssertLessThan(card.maxY, mark.minY) }
        }
    }

    private func size(_ view: NSView) -> CGSize {
        view.fittingSize
    }

    func testBucketCardKeepsExactSizeAcrossDatesPricesAndHours() {
        let tokens = TokenBreakdown(input: 100, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        let partial = UsageSummary(tokens: 735_423_210, tokenBreakdown: tokens, knownEstimatedCostUsd: 97_332.92,
                                   unpricedTokens: 134_000_000, costStatus: "partial", recordCount: 8, activeDays: 1,
                                   partialDays: 1, requests: nil)
        let priced = UsageSummary(tokens: 28, tokenBreakdown: tokens, knownEstimatedCostUsd: 0.002,
                                  unpricedTokens: 0, costStatus: "complete", recordCount: 1, activeDays: 1,
                                  partialDays: 0, requests: nil)
        let samples: [(String, UsageSummary?)] = [("November 23, 2026", partial), ("May 1, 2026", priced), ("08:00–09:00", nil)]
        for multi in [false, true] {
            func card(_ sample: (String, UsageSummary?), reserves: Bool) -> CGSize {
                let rows = multi ? [OverviewDeviceRow(id: "total", name: "Total", summary: sample.1),
                                    OverviewDeviceRow(id: "local", name: "MacBook Pro", summary: sample.1),
                                    OverviewDeviceRow(id: "remote", name: "Mac mini", summary: nil)] : []
                return size(UsageBucketReadout(title: sample.0, summary: sample.1, tokens: sample.1?.tokens ?? 0,
                           cost: sample.1?.knownEstimatedCostUsd, rows: rows, width: multi ? 255 : 152, reservesPendingLine: reserves))
            }
            let reference = card(samples[0], reserves: true)
            XCTAssertGreaterThan(reference.height, 0)
            for day in samples { XCTAssertEqual(card(day, reserves: true), reference) }
            XCTAssertLessThan(card(samples[1], reserves: false).height, reference.height)
        }
    }

    func testAnnualHistoryCardKeepsExactSizeAsActiveModelsChange() {
        let series = [
            HistoryDayReadout.Row(model: "long-model-name-with-parameters-and-version", color: .blue, value: "932.46M"),
            HistoryDayReadout.Row(model: "短名称", color: .green, value: "—"),
            HistoryDayReadout.Row(model: "GPT", color: .purple, value: "1")
        ]
        for average in [false, true] {
            func card(_ count: Int, title: String) -> CGSize {
                size(HistoryDayReadout(title: title, average: average, rows: Array(series.prefix(count)), rowCount: 3, width: 210))
            }
            let full = card(3, title: "November 23")
            XCTAssertEqual(full.width, 210, accuracy: 1)
            XCTAssertEqual(card(1, title: "May 1"), full)
            XCTAssertEqual(card(0, title: "June 30"), full)
        }
    }

    func testInsightExplanationsReserveWrappedHeightAndVerticalPadding() async throws {
        let samples = ["insight.monthly_pace", "insight.cached_input", "insight.per_request", "insight.week_rhythm", "work.title"]
        for (language, scheme, width) in [("zh-Hans", NSAppearance.Name.darkAqua, 640), ("en", .aqua, 1040)] {
            let size = CGSize(width: CGFloat(width), height: 360)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: scheme)
            let pointer = CursorTooltip()
            let anchor = TopView(frame: CGRect(origin: .zero, size: size))
            window.contentView = anchor
            window.orderBack(nil)
            let readings = samples.map { key in
                let help = key == "work.title" ? "work.basis" : key + "_help"
                var explanation = Localization.string(help, language: language)
                if key == "insight.cached_input" {
                    explanation += " " + Localization.string("insight.savings_partial_help", language: language)
                }
                return InsightReading(title: Localization.string(key, language: language), value: explanation)
            } + [InsightReading(title: "15:00", value: "123 Tokens")]
            for reading in readings {
                let readout = InsightTooltipReadout(reading: reading)
                pointer.show(readout, in: anchor, at: CGPoint(x: 100, y: 80))
                let content = try XCTUnwrap(window.contentView)
                content.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
                func tooltip(in view: NSView) -> NSView? {
                    if view.identifier?.rawValue == "Tokenory.cursorTooltip" { return view }
                    return view.subviews.lazy.compactMap { tooltip(in: $0) }.first
                }
                let host = try XCTUnwrap(tooltip(in: content))
                let contentWidth = host.frame.width - 20
                let field = try XCTUnwrap(readout.subviews.compactMap { $0 as? NSTextField }.last)
                let wrappedHeight = ceil(try XCTUnwrap(field.cell).cellSize(forBounds:
                    CGRect(x: 0, y: 0, width: contentWidth, height: 2048)).height) + field.frame.minY
                XCTAssertEqual(host.frame.height, wrappedHeight + 16, accuracy: 1, "\(language) \(reading.title)")
                XCTAssertTrue(content.bounds.contains(host.convert(host.bounds, to: content)))
                if reading.title == "15:00" { XCTAssertLessThan(contentWidth, 120) }
                let size = host.frame.size
                let origin = host.frame.origin
                for step in 1...20 {
                    pointer.move(to: CGPoint(x: 100 + Double(step) / 3, y: 80 + Double(step) / 3))
                    XCTAssertEqual(host.frame.size, size, "\(language) \(reading.title), move \(step)")
                }
                XCTAssertNotEqual(host.frame.origin, origin)
            }
        }
    }

    func testReadoutIsPaintedAboveSplitViewAndPassesMouseEventsThrough() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 420),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let mark = CGRect(x: 45, y: 45, width: 20, height: 90)
        let pointer = CursorTooltip()
        let root = TopView(frame: window.contentView!.bounds)
        let split = NSSplitView(frame: root.bounds)
        split.isVertical = true
        root.addSubview(split)
        split.addArrangedSubview(NSView(frame: CGRect(x: 0, y: 0, width: 185, height: 420)))
        let detail = NSScrollView(frame: CGRect(x: 186, y: 0, width: 574, height: 420))
        split.addArrangedSubview(detail)
        let page = TopView(frame: CGRect(x: 0, y: 0, width: 570, height: 520))
        detail.documentView = page
        let anchor = TopView(frame: CGRect(x: 18, y: 32, width: 534, height: 320))
        anchor.identifier = .init("plot-geometry")
        page.addSubview(anchor)
        window.contentView = root
        window.orderBack(nil)
        root.layoutSubtreeIfNeeded()
        let swatch = OVBox(frame: CGRect(x: 0, y: 0, width: 130, height: 34))
        swatch.surface = .magenta
        pointer.show(swatch, in: anchor, at: CGPoint(x: 55, y: 60), avoiding: mark)
        let content = try XCTUnwrap(window.contentView)
        func find(_ id: String, in view: NSView) -> NSView? {
            if view.identifier?.rawValue == id { return view }
            return view.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        var found: NSView?
        for _ in 0..<30 {
            content.layoutSubtreeIfNeeded()
            found = find("Tokenory.cursorTooltip", in: content)
            if let found, found.frame.width > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let tooltip = try XCTUnwrap(found)
        XCTAssertEqual(tooltip.frame.width, 150, accuracy: 1)
        XCTAssertEqual(tooltip.frame.height, 50, accuracy: 1)
        XCTAssertNil(tooltip.hitTest(CGPoint(x: 10, y: 10)))
        XCTAssertFalse(content.hitTest(NSPoint(x: tooltip.frame.midX, y: tooltip.frame.midY)) === tooltip)
        let plot = try XCTUnwrap(find("plot-geometry", in: content))
        let plotFrame = plot.convert(plot.bounds, to: nil)
        XCTAssertGreaterThan(plotFrame.minX, 18)
        for sample in [CGPoint(x: 55, y: 60), CGPoint(x: 63, y: 110)] {
            pointer.move(to: sample, avoiding: mark)
            let card = tooltip.convert(tooltip.bounds, to: nil)
            // Flipped hover coordinates start at the plot's top left. AppKit window y grows upward.
            XCTAssertEqual(card.minX, plotFrame.minX + mark.maxX + 9, accuracy: 1)
            XCTAssertEqual(card.maxY, plotFrame.maxY - sample.y + 5, accuracy: 1)
        }
        let frame = tooltip.convert(tooltip.bounds, to: content)
        XCTAssertTrue(content.bounds.contains(frame))

        // Checking only the card frame misses views occluded by native split panes.
        content.displayIfNeeded()
        let sample = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: frame))
        content.cacheDisplay(in: frame, to: sample)
        let color = try XCTUnwrap(sample.colorAt(x: sample.pixelsWide / 2, y: sample.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(color.redComponent, 0.85)
        // The window server can colour-manage the marker. Its green channel must
        // still be clearly separated from both red and blue.
        XCTAssertLessThan(color.greenComponent + 0.4, min(color.redComponent, color.blueComponent))
        XCTAssertGreaterThan(color.blueComponent, 0.85)
    }
}

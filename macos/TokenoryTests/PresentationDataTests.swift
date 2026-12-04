import AppKit
import CoreText
import SwiftUI
import XCTest
@testable import Tokenory

final class PresentationDataTests: XCTestCase {
    @MainActor func testOpenMenuKeepsItsFootprintAsReadingsAndErrorsChange() {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let summary = UsageSummary(tokens: 100, tokenBreakdown: .init(input: 100, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 1, unpricedTokens: 1, costStatus: "partial", recordCount: 1,
                                   activeDays: 1, partialDays: 1, requests: 1)
        func report(_ count: Int) -> LiveUsage {
            LiveUsage(revision: 1, summary: summary, clients: (0..<count).map { UsageGroup(key: "tool-\($0)", summary: summary) })
        }
        let host = NSHostingView(rootView: MenuBarView().environment(store))
        func size() -> NSSize {
            host.rootView = MenuBarView().environment(store)
            host.layoutSubtreeIfNeeded()
            return host.fittingSize
        }
        let opening = size()
        XCTAssertEqual(opening.width, 400, accuracy: 1)
        for count in [0, 1, 3, 20] {
            store.today = report(count)
            XCTAssertEqual(size().height, opening.height, accuracy: 1)
        }
        store.fail(NSError(domain: "MenuFixture", code: 1,
                           userInfo: [NSLocalizedDescriptionKey: String(repeating: "Failed to connect. ", count: 40)]))
        XCTAssertEqual(size().height, opening.height, accuracy: 1)
        store.today = nil
        XCTAssertEqual(size().height, opening.height, accuracy: 1)
    }

    @MainActor func testWarningPopoverFitsShortErrorsAndScrollsLongOrConcurrentErrors() {
        func size(_ messages: [String]) -> NSSize {
            let view = WorkspaceWarningDetails {
                VStack(spacing: 8) {
                    ForEach(messages.indices, id: \.self) { index in
                        WorkspacePanel(surface: WorkspaceStyle.warningSurface) {
                            WorkspaceErrorMessage(title: "Couldn’t refresh", detail: messages[index]) {
                                Button("Retry") {}
                            }
                        }
                    }
                }
            }
            return NSHostingView(rootView: view).fittingSize
        }
        let short = size(["Service stopped"])
        let long = size([String(repeating: "Collection timed out. ", count: 80), "Report could not be refreshed"])
        XCTAssertEqual(short.width, long.width, accuracy: 1)
        XCTAssertGreaterThan(long.height, short.height + 60)
        XCTAssertLessThanOrEqual(long.height, 336)
    }

    @MainActor func testLineControlIconsAreDistinctNativeTemplates() throws {
        var artwork = Set<Data>()
        for glyph in DesktopLineGlyph.allCases {
            let icon = try XCTUnwrap(Bundle.main.image(forResource: NSImage.Name(glyph.assetName)), glyph.rawValue)
            XCTAssertTrue(icon.isTemplate, glyph.rawValue)
            let pixels = try XCTUnwrap(icon.tiffRepresentation, glyph.rawValue)
            XCTAssertTrue(artwork.insert(pixels).inserted, "Duplicate control artwork: \(glyph.rawValue)")
        }
    }

    @MainActor func testDesktopGlyphsHaveDistinctArtworkInBothAppearances() throws {
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            appearance.performAsCurrentDrawingAppearance {
                var seen: [Data: DesktopGlyph] = [:]
                for glyph in DesktopGlyph.allCases {
                    guard let icon = Bundle.main.image(forResource: NSImage.Name(glyph.assetName)),
                          let pixels = icon.tiffRepresentation else {
                        XCTFail("Missing artwork for \(glyph) in \(appearanceName)")
                        continue
                    }
                    let duplicate = seen.updateValue(glyph, forKey: pixels)
                    XCTAssertNil(duplicate, "\(glyph) shares artwork with \(String(describing: duplicate)) in \(appearanceName)")
                }
            }
        }
    }

    @MainActor func testDisplayNumberFontLoadsBundledFaceAndChineseUnits() throws {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "MapleMono-NF-CN-SemiBold", withExtension: "ttf"))
        XCTAssertNotNil(Bundle.main.url(forResource: "MapleMono-NF-CN-OFL", withExtension: "txt"))
        let font = DashboardRollingValue.Style.displayNumber(32).drumFont
        XCTAssertEqual(font.fontName, "MapleMono-NF-CN-SemiBold")
        let fontURL = CTFontCopyAttribute(font as CTFont, kCTFontURLAttribute) as? URL
        XCTAssertEqual(fontURL?.standardizedFileURL, resource.standardizedFileURL)

        let reading = NSAttributedString(string: "7.38亿 12.89万", attributes: [.font: font])
        let runs = CTLineGetGlyphRuns(CTLineCreateWithAttributedString(reading)) as? [CTRun] ?? []
        XCTAssertFalse(runs.isEmpty)
        for run in runs {
            let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            XCTAssertEqual(CTFontCopyPostScriptName(runFont) as String, font.fontName)
        }
    }

    @MainActor func testWorkspacePaletteMatchesApprovedLightAndDarkRoles() {
        let roles: [(ColorScheme, [UInt32])] = [
            (.light, [0xF6F8FA, 0xFFFFFF, 0x231B32, 0x60566E, 0x008CE0, 0x00A677,
                      0xE10067, 0xBF8A00, 0x5260BD, 0xC31978, 0x716B80, 0x2E579E, 0x9D5200, 0xFCE7CC]),
            (.dark, [0x100E18, 0x20182C, 0xFFFFFF, 0xC5C3C8, 0x00B0FF, 0x69F0AE,
                     0xFF4081, 0xFFEA00, 0x5C6BC0, 0xF50057, 0xA19EA6, 0xFF4081, 0xFFAE58, 0x402A19])
        ]
        let filterLabel = WorkspaceStyle.lightFilterLabel.resolve(in: EnvironmentValues())
        XCTAssertEqual(filterLabel.red, 89 / 255, accuracy: 0.001)
        XCTAssertEqual(filterLabel.green, 99 / 255, accuracy: 0.001)
        XCTAssertEqual(filterLabel.blue, 110 / 255, accuracy: 0.001)
        for (scheme, expected) in roles {
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            let colors = [WorkspaceStyle.canvas(scheme), WorkspaceStyle.surface(scheme),
                          WorkspaceStyle.text, WorkspaceStyle.subtext, WorkspaceStyle.localUsage,
                          WorkspaceStyle.otherDevices(scheme), WorkspaceStyle.costColor(scheme),
                          WorkspaceStyle.fastUsage(scheme), WorkspaceStyle.cacheRead,
                          WorkspaceStyle.cacheWrite, WorkspaceStyle.reasoningTokens, WorkspaceStyle.selection,
                          WorkspaceStyle.warning, WorkspaceStyle.warningSurface]
            for (color, rgb) in zip(colors, expected) {
                let resolved = color.resolve(in: environment)
                let actual = UInt32((resolved.red * 255).rounded()) << 16
                    | UInt32((resolved.green * 255).rounded()) << 8 | UInt32((resolved.blue * 255).rounded())
                XCTAssertEqual(actual, rgb, "Color in \(scheme)")
            }
        }
    }

    func testOverviewDeviceSharesPartitionFastWithinEachSource() {
        func shares(_ total: Double, _ amount: Double, _ other: Double, _ fast: Double, _ otherFast: Double) -> [Double] {
            let pieces = OverviewShareSegments(total: total, amount: amount, other: other, fast: fast, otherFast: otherFast)
            return [pieces.localStandard, pieces.localFast, pieces.otherStandard, pieces.otherFast]
        }
        XCTAssertEqual(shares(200, 120, 50, 30, 20), [0.30, 0.05, 0.15, 0.10])
        XCTAssertEqual(shares(2, 1.25, 0.5, 0.375, 0.125), [0.25, 0.125, 0.1875, 0.0625])
        XCTAssertEqual(shares(80, 80, 0, 80, 0), [0, 1, 0, 0])
        XCTAssertEqual(shares(80, 80, 80, 80, 80), [0, 0, 0, 1])
        XCTAssertEqual(shares(80, 80, 24, 80, 24), [0, 0.7, 0, 0.3])
        XCTAssertEqual(shares(80, 80, 24, 0, 0), [0.7, 0, 0.3, 0])
        XCTAssertEqual(shares(0, 0, 0, 0, 0), [0, 0, 0, 0])
    }

    @MainActor func testInactivePanelDropdownUsesTheNativeButtonBackground() throws {
        let dropdown = WorkspaceDropdownTrigger(label: "Tool", value: "All tools", width: 126) {}
        let view = HStack(spacing: 0) {
            WorkspacePanel { dropdown }.frame(width: 200)
            dropdown.padding(18).frame(width: 200, alignment: .leading).background(Color.white)
        }
        .environment(\.colorScheme, .light)
        .environment(\.controlActiveState, .inactive)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 64),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(NSSize(width: 400, height: 64))
        window.orderBack(nil)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)

        // Sample the empty face between the title and chevron, at the same point in both buttons.
        func face(at x: Int) throws -> NSColor {
            try XCTUnwrap(bitmap.colorAt(x: x * bitmap.pixelsWide / 400, y: bitmap.pixelsHigh / 2)?
                .usingColorSpace(.sRGB))
        }
        let panel = try face(at: 115), native = try face(at: 315)
        XCTAssertEqual(panel.alphaComponent, native.alphaComponent, accuracy: 0.01)
        for (actual, expected) in [(panel.redComponent, native.redComponent),
                                   (panel.greenComponent, native.greenComponent),
                                   (panel.blueComponent, native.blueComponent)] {
            XCTAssertEqual(actual, expected, accuracy: 0.06)
        }
    }

    @MainActor func testModelHistoryFocusBrightensTheDateAndQuietsOtherMarksInBothAppearances() throws {
        let mark = Color(red: 0.20, green: 0.60, blue: 0.70)
        let plot = CGRect(x: 0, y: 10, width: 120, height: 20)
        let focus = CGRect(x: 40, y: 10, width: 40, height: 20)

        func bitmap(in scheme: ColorScheme, showsFocus: Bool) throws -> NSBitmapImageRep {
            let view = Rectangle().fill(mark)
                .overlay {
                    if showsFocus { ChartFocusShade(plot: plot, focus: focus) }
                }
                .frame(width: 120, height: 40)
                .environment(\.colorScheme, scheme)
            return NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: view).cgImage))
        }

        func color(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> NSColor {
            try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        }

        func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
            abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
        }

        for scheme: ColorScheme in [.light, .dark] {
            let normal = try bitmap(in: scheme, showsFocus: false)
            let history = try bitmap(in: scheme, showsFocus: true)
            let surface = try XCTUnwrap(NSColor(WorkspaceStyle.surface(scheme)).usingColorSpace(.sRGB))
            let rest = try color(normal, 60, 20)
            XCTAssertGreaterThan(try color(history, 60, 20).redComponent, rest.redComponent + 0.05)
            XCTAssertLessThan(distance(try color(history, 20, 20), surface), distance(rest, surface) * 0.75)
            XCTAssertLessThan(distance(try color(history, 100, 20), surface), distance(rest, surface) * 0.75)
            XCTAssertLessThan(distance(try color(history, 20, 5), rest), 0.02)
        }
    }

    @MainActor func testUsageHabitsHighlightsEvenThePeakBeforeShowingTheReadout() async throws {
        let hover = HoverDwell<Int>(delay: .seconds(30))
        defer { hover.update(nil) }
        let view = HabitsDistribution(title: "Period", values: [70, 100], labels: ["A", "B"],
                                      fullLabels: ["A", "B"], hover: hover)
            .frame(width: 160, height: 110)
            .background(WorkspaceStyle.surface(.dark))
            .environment(\.colorScheme, .dark)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 160, height: 110),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(NSSize(width: 160, height: 110))
        window.orderBack(nil)
        let content = try XCTUnwrap(window.contentView)

        func marks() throws -> (first: NSColor, peak: NSColor) {
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            func sample(_ x: Int) throws -> NSColor {
                try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            }
            return (try sample(bitmap.pixelsWide / 4), try sample(3 * bitmap.pixelsWide / 4))
        }

        let rest = try marks()
        XCTAssertGreaterThan(rest.peak.blueComponent, rest.first.blueComponent + 0.1)
        hover.update(1)
        var emphasized = try marks()
        for _ in 0..<20 where emphasized.peak.redComponent < rest.peak.redComponent + 0.08 {
            try await Task.sleep(for: .milliseconds(20))
            emphasized = try marks()
        }
        XCTAssertNil(hover.readoutTarget)
        XCTAssertGreaterThan(emphasized.peak.redComponent, rest.peak.redComponent + 0.08)
        XCTAssertLessThan(emphasized.first.blueComponent, rest.first.blueComponent - 0.04)
    }

    @MainActor func testRankingBarPaintsBothFastPortionsAtFullHeight() throws {
        let bar = OverviewShareBar(total: 200, amount: 120, other: 50, fast: 30, otherFast: 20, height: 5)
            .frame(width: 200).environment(\.colorScheme, .light)
        let view = HStack(spacing: 0) {
            bar
            Rectangle().fill(WorkspaceStyle.fastUsage(.light)).frame(width: 20, height: 5)
        }
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        XCTAssertEqual(bitmap.pixelsWide, 440)
        XCTAssertEqual(bitmap.pixelsHigh, 10)
        let fast = try XCTUnwrap(bitmap.colorAt(x: 420, y: 5)?.usingColorSpace(.sRGB))
        for y in [1, 5, 8] {
            // Pixel centers on both sides of each of the four source/mode boundaries.
            for (x, expectsFast) in [(118, false), (121, true), (138, true), (141, false),
                                     (198, false), (201, true), (226, true), (244, false)] {
                let value = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let distance = max(abs(value.redComponent - fast.redComponent),
                                   abs(value.greenComponent - fast.greenComponent),
                                   abs(value.blueComponent - fast.blueComponent))
                XCTAssertEqual(distance < 0.025, expectsFast, "pixel (\(x), \(y)): \(value), compared with \(fast)")
            }
        }
    }

    func testOverviewCountsDistinctUsedModelsAndShowsUnknownDevicePrices() {
        let used = summary(20, cost: 1), unpriced = summary(3, cost: nil), empty = summary(0, cost: nil)
        let groups = [UsageGroup(key: "shared", summary: used), UsageGroup(key: "shared", summary: used),
                      UsageGroup(key: "remote", summary: unpriced), UsageGroup(key: "unused", summary: empty)]
        let report = UsageReport(revision: 1, summary: used, daily: [], clients: [], providers: [],
                                 models: groups, details: [], hourly: nil)
        XCTAssertEqual(report.overviewModelCount, 2)
        XCTAssertEqual(OverviewDeviceRow(id: "r", name: "Mac", summary: unpriced).cost, usd(nil))
        XCTAssertEqual(OverviewDeviceRow(id: "r", name: "Mac", summary: nil).cost, usd(0))
        XCTAssertEqual(OverviewDeviceRow(id: "r", name: "Mac", summary: empty).cost, usd(0))
    }

    @MainActor
    func testFilterRanksKeysByTokensAcrossTheSelectedMacs() {
        let local = [UsageGroup(key: "local", summary: summary(20, cost: nil)),
                     UsageGroup(key: "shared", summary: summary(10, cost: nil)),
                     UsageGroup(key: "another-local", summary: summary(10, cost: nil))]
        let remote = [UsageGroup(key: "remote", summary: summary(40, cost: nil)),
                      UsageGroup(key: "shared", summary: summary(40, cost: nil)),
                      UsageGroup(key: "another-remote", summary: summary(20, cost: nil))]

        XCTAssertEqual(UsageFiltersView.rankedFilterKeys(local + remote),
                       ["shared", "remote", "another-remote", "local", "another-local"])
        XCTAssertEqual(UsageFiltersView.rankedFilterKeys(local),
                       ["local", "another-local", "shared"])
        XCTAssertEqual(UsageFiltersView.rankedFilterKeys(remote),
                       ["remote", "shared", "another-remote"])
    }

    @MainActor
    func testOverviewDeviceReadoutOrdersOtherMacsByNameThenID() {
        let rows = [OverviewDeviceRow(id: "total", name: "Total", summary: nil),
                    OverviewDeviceRow(id: "local", name: "This Mac", summary: nil),
                    OverviewDeviceRow(id: "remote:c", name: "Studio", summary: nil),
                    OverviewDeviceRow(id: "remote:a", name: "Studio", summary: nil),
                    OverviewDeviceRow(id: "remote:b", name: "Air", summary: nil)]

        XCTAssertEqual(OverviewDeviceReadout(rows: rows).rows.map(\.id),
                       ["total", "local", "remote:b", "remote:a", "remote:c"])
    }

    @MainActor
    func testStackedDeviceChartSegmentsShareOneBaseline() throws {
        let marks = DashboardChartMarks(
            bars: [.init(frame: CGRect(x: 10, y: 70, width: 14, height: 30), emphasized: true),
                   .init(frame: CGRect(x: 10, y: 25, width: 14, height: 45), emphasized: true, otherDevice: true)],
            series: [], dots: [], frameSize: CGSize(width: 120, height: 100),
            range: DashboardDateSpan(from: "2026-11-22", to: "2026-11-22"),
            animateRangeChanges: false, takeEntrance: { false },
            barColor: .systemBlue, lineColor: .systemPurple, otherDeviceColor: .systemTeal
        )
        let chart = DashboardChartMarks.PlotView()
        chart.update(marks)
        let layers = try XCTUnwrap(chart.layer?.sublayers?.first?.sublayers)
        XCTAssertEqual(layers.count, 2)
        XCTAssertEqual(layers[0].frame.maxY, layers[1].frame.minY)
        XCTAssertEqual(layers[1].frame.maxY, 75)
        XCTAssertNotEqual(layers[0].backgroundColor, layers[1].backgroundColor)
    }

    func testOdometerMovesHigherWheelsInTheCarryIntervalOnly() {
        let beforeCarry = OdometerPosition.between(from: 98, to: 102, progress: 0.125)
        let carry = OdometerPosition.between(from: 98, to: 102, progress: 0.375)
        let afterCarry = OdometerPosition.between(from: 98, to: 102, progress: 0.625)
        let places: [Int64] = [100, 10, 1]
        XCTAssertEqual(places.map { beforeCarry.digit(at: $0) }, [0, 9, 8.5])
        XCTAssertEqual(places.map { carry.digit(at: $0) }, [0.5, 9.5, 9.5])
        XCTAssertEqual(places.map { afterCarry.digit(at: $0) }, [1, 0, 0.5])

        let borrow = OdometerPosition.between(from: 102, to: 98, progress: 0.625)
        XCTAssertEqual(borrow, carry)
        XCTAssertEqual(places.map { borrow.wheel(at: $0, relativeTo: 102) }, [0.5, -0.5, -0.5])

        let largest = OdometerPosition.between(from: Int64.max - 5, to: Int64.max, progress: 0.5)
        XCTAssertEqual(largest.whole, Int64.max - 3)
        XCTAssertEqual(largest.fraction, 0.5)
        XCTAssertEqual(largest.digit(at: 1), 4.5)
    }

    func testDashboardReadoutsOnlyAnimateChangedValuesAcrossActiveDateRanges() {
        let first = DashboardDateSpan(from: "2026-11-17", to: "2026-11-17")
        let second = DashboardDateSpan(from: "2026-11-18", to: "2026-11-18")
        typealias Reading = DashboardRollingValue.Reading
        let old = Reading(text: "99", value: 99, range: first)
        XCTAssertTrue(Reading(text: "100", value: 100, range: second).animates(from: old))
        XCTAssertFalse(Reading(text: "100", value: 100, range: first).animates(from: old))
        XCTAssertFalse(Reading(text: "100", value: 100, range: nil).animates(from: old))
        XCTAssertFalse(Reading(text: "—", value: nil, range: second).animates(from: old))
        XCTAssertFalse(Reading(text: "99", value: 99.1, range: second).animates(from: old))
    }

    func testDashboardCounterCarriesCentsAndBorrowsAcrossDigitWidths() throws {
        let cents = try XCTUnwrap(DashboardOdometer(from: "$9.99", to: "$10.00"))
        XCTAssertEqual(cents.startText, "$09.99")
        XCTAssertEqual(cents.targetText, "$10.00")
        XCTAssertEqual(cents.ticks, 1)
        let half = cents.position(at: 0.5)
        let places = cents.columns.compactMap { column -> Int64? in
            if case let .wheel(place) = column { return place }
            return nil
        }
        XCTAssertEqual(places.map { half.digit(at: $0) }, [0.5, 9.5, 9.5, 9.5])

        let reverse = try XCTUnwrap(DashboardOdometer(from: "100", to: "99"))
        XCTAssertEqual(reverse.startText, "100")
        XCTAssertEqual(reverse.targetText, "099")
        XCTAssertEqual(reverse.position(at: 0.5).wheel(at: 10, relativeTo: reverse.rollStart), -0.5)
        XCTAssertEqual(reverse.position(at: 1).whole, 99)
    }

    func testDashboardCounterBoundsLargeChangesAndRequiresMatchingUnits() throws {
        let large = try XCTUnwrap(DashboardOdometer(from: "980.30万", to: "12.99万"))
        XCTAssertEqual(large.start, 98_030)
        XCTAssertEqual(large.target, 1_299)
        XCTAssertEqual(large.rollStart, 1_307)
        XCTAssertEqual(large.position(at: 1).whole, large.target)
        XCTAssertNil(DashboardOdometer(from: "9,999.99万", to: "1亿"))
    }

    func testChartOnlyGrowsOnMountWhenReturningFromEmptyAcrossRanges() {
        let populated = DashboardPlotPresence(range: DashboardDateSpan(from: "2026-11-18", to: "2026-11-18"),
                                              hasData: true)
        let empty = DashboardPlotPresence(range: DashboardDateSpan(from: "2026-11-17", to: "2026-11-17"),
                                          hasData: false)
        let transition = DashboardPlotTransition()
        XCTAssertFalse(transition.takeEntrance(populated))
        transition.commit(empty)
        transition.commit(populated)
        XCTAssertTrue(transition.takeEntrance(populated), "A renderer mounted after commit still gets the entrance.")
        XCTAssertFalse(transition.takeEntrance(populated), "Remounting the same range does not replay it.")

        let emptySameRange = DashboardPlotPresence(range: populated.range, hasData: false)
        transition.commit(emptySameRange)
        XCTAssertFalse(transition.takeEntrance(populated))

        transition.commit(empty)
        XCTAssertTrue(transition.takeEntrance(populated), "A renderer mounted before commit also gets the entrance.")
        transition.commit(populated)
        XCTAssertFalse(transition.takeEntrance(populated))
    }

    @MainActor
    func testChartRendererGrowsFromBaselineAndRevealsLineAfterEmptyRange() throws {
        let range = DashboardDateSpan(from: "2026-11-18", to: "2026-11-18")
        let emptyRange = DashboardDateSpan(from: "2026-11-17", to: "2026-11-17")
        let transition = DashboardPlotTransition()
        transition.commit(.init(range: emptyRange, hasData: false))
        let marks = DashboardChartMarks(
            bars: [.init(frame: CGRect(x: 20, y: 40, width: 12, height: 60), emphasized: true)],
            series: [[CGPoint(x: 20, y: 40), CGPoint(x: 50, y: 10)]], dots: [],
            frameSize: CGSize(width: 100, height: 100), range: range, animateRangeChanges: true,
            takeEntrance: { transition.takeEntrance(.init(range: range, hasData: true)) },
            barColor: .systemBlue, lineColor: .systemOrange
        )
        let chart = DashboardChartMarks.PlotView()
        chart.update(marks)
        let layers = try XCTUnwrap(chart.layer?.sublayers)
        let bar = try XCTUnwrap(layers.first?.sublayers?.first)
        let growth = try XCTUnwrap(bar.animation(forKey: "range") as? CABasicAnimation)
        XCTAssertEqual(growth.keyPath, "bounds.size.height")
        XCTAssertEqual(growth.fromValue as? Double, 0)
        XCTAssertEqual(growth.toValue as? Double, 60)
        XCTAssertEqual(bar.position, CGPoint(x: 20, y: 0))
        XCTAssertNotNil(layers.last?.mask?.animation(forKey: "range"))

        let remounted = DashboardChartMarks.PlotView()
        remounted.update(marks)
        XCTAssertNil(remounted.layer?.sublayers?.first?.sublayers?.first?.animation(forKey: "range"))
        XCTAssertNil(remounted.layer?.sublayers?.last?.mask)
    }

    private func summary(_ tokens: Int64, cost: Double?) -> UsageSummary {
        UsageSummary(tokens: tokens, tokenBreakdown: TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                     knownEstimatedCostUsd: cost, unpricedTokens: cost == nil ? tokens : 0,
                     costStatus: cost == nil ? "unknown" : "complete", recordCount: 1, activeDays: 1, partialDays: 0, requests: 1)
    }
    func testHourlyPlotPreservesUnknownCostsAndFutureHours() {
        let hours = HourlyUsage(buckets: [
            UsageGroup(key: "2026-11-06T00:00:00+08:00", summary: summary(100, cost: nil)),
            UsageGroup(key: "2026-11-06T01:00:00+08:00", summary: summary(200, cost: 0.5))
        ], unallocated: summary(20, cost: nil))
        let report = UsageReport(revision: 1, summary: summary(320, cost: 0.5), daily: [], clients: [], providers: [], models: [], details: [], hourly: hours)
        let now = ISO8601DateFormatter().date(from: "2026-11-05T18:20:00Z")!
        let zone = TimeZone(identifier: "Asia/Shanghai")!
        let trend = UsageTrend(report: report, filter: UsageFilter(from: "2026-11-06", to: "2026-11-06"), now: now, timeZone: zone)
        XCTAssertTrue(trend.hourly)
        XCTAssertEqual(trend.points.count, 24)
        XCTAssertEqual(trend.unallocatedTokens, 20)
        XCTAssertEqual(trend.domain.lowerBound, Localization.date("2026-11-06", timeZone: zone))
        XCTAssertEqual(trend.domain.upperBound, Localization.date("2026-11-07", timeZone: zone))
        XCTAssertNil(trend.points[0].cost)
        XCTAssertEqual(trend.points[0].tokens, 100)
        XCTAssertEqual(trend.points[1].cost, 0.5)
        XCTAssertEqual(trend.points[2].tokens, 0)
        XCTAssertEqual(trend.points[2].cost, 0)
        XCTAssertNil(trend.points[3].tokens)
        XCTAssertNil(trend.points[3].cost)
        XCTAssertTrue(trend.points[23].isFuture)
        XCTAssertGreaterThanOrEqual(trend.tokenMaximum, 200)
        XCTAssertGreaterThanOrEqual(trend.costMaximum, 0.5)
    }
    func testHourlyPlotKeepsBothRepeatedHoursOnFallBack() {
        let day = "2026-11-01"
        let zone = TimeZone(identifier: "America/New_York")!
        let hours = HourlyUsage(buckets: [
            UsageGroup(key: "2026-11-01T01:00:00-04:00", summary: summary(100, cost: 1)),
            UsageGroup(key: "2026-11-01T01:00:00-05:00", summary: summary(200, cost: 2))
        ], unallocated: summary(0, cost: 0))
        let report = UsageReport(revision: 1, summary: summary(300, cost: 3), daily: [], clients: [],
                                 providers: [], models: [], details: [], hourly: hours)
        let end = Localization.date("2026-11-02", timeZone: zone)!
        let trend = UsageTrend(report: report, filter: UsageFilter(from: day, to: day), now: end, timeZone: zone)
        XCTAssertEqual(trend.points.count, 25)
        XCTAssertEqual(trend.points[1].tokens, 100)
        XCTAssertEqual(trend.points[2].tokens, 200)
        XCTAssertEqual(trend.domain.upperBound, end)
    }
    func testCostLinesBreakAtUnknownPricesAndMissingDates() {
        let days = [
            UsageGroup(key: "2026-11-01", summary: summary(10, cost: 1)),
            UsageGroup(key: "2026-11-02", summary: summary(20, cost: nil)),
            UsageGroup(key: "2026-11-03", summary: summary(30, cost: 2)),
            UsageGroup(key: "2026-11-05", summary: summary(40, cost: 3))
        ]
        let report = UsageReport(revision: 1, summary: summary(100, cost: 6), daily: days, clients: [], providers: [], models: [], details: [], hourly: nil)
        let trend = UsageTrend(report: report, filter: UsageFilter(), now: Localization.date("2026-11-06")!)
        XCTAssertFalse(trend.hourly)
        XCTAssertNil(trend.points[1].cost)
        XCTAssertNotEqual(trend.points[0].costSegment, trend.points[2].costSegment)
        XCTAssertNotEqual(trend.points[2].costSegment, trend.points[3].costSegment)
    }
    func testSettingsPathValidationHandlesAliasesAndExistingDuplicates() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "logs")
        let link = root.appending(path: "alias")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let check = CollectionPathCheck(draft: ["codex": ["~/alias"]], saved: [:],
                                        defaults: ["codex": [target.path]], home: root.path)
        let conflict = await check.duplicateClient()
        XCTAssertEqual(conflict, "codex")
        let old = ["codex": [target.path, link.path]]
        let retained = CollectionPathCheck(draft: old.merging(["claude": ["~/other"]]) { $1 },
                                           saved: old, defaults: [:], home: root.path)
        let unchanged = await retained.duplicateClient()
        XCTAssertNil(unchanged)
    }

    func testPriceSettingsCanReadSnapshotOnlyCatalogs() async throws {
        let entry: JSONValue = .object(["provider": .string("openai"), "model": .string("a"), "rates": .object([:]),
                                        "allowFast": .bool(false), "explicitFree": .bool(false)])
        let current: JSONValue = .object(["id": .string("s1"), "snapshot": .object(["entries": .array([entry])])])
        let old = try await PriceCatalogPresentation.prepare(.object(["current": current]))
        XCTAssertEqual(old.snapshotID, "s1")
        XCTAssertEqual(old.providers.first?.groups.first?.id, "a")
        let empty = try await PriceCatalogPresentation.prepare(.object(["current": current, "catalog": .array([])]))
        XCTAssertTrue(empty.providers.isEmpty)
    }

    func testPriceGroupingIncludesProviderTiersAndSchedules() {
        let base: [String: Double?] = ["input_cost_per_token": 0.000001, "output_cost_per_token": 0.000005]
        let entries = [
            PriceCatalogEntry(provider: "openai", model: "model-a", rates: base, schedule: nil, allowFast: false, explicitFree: false),
            PriceCatalogEntry(provider: "openai", model: "model-alias", rates: base, schedule: nil, allowFast: false, explicitFree: false),
            PriceCatalogEntry(provider: "anthropic", model: "model-b", rates: base, schedule: nil, allowFast: false, explicitFree: false),
            PriceCatalogEntry(provider: "openai", model: "model-tiered", rates: base.merging(["input_cost_per_token_above_272k_tokens": 0.000002]) { _, new in new }, schedule: nil, allowFast: false, explicitFree: false),
            PriceCatalogEntry(provider: "openai", model: "model-scheduled", rates: base, schedule: "special", allowFast: false, explicitFree: false)
        ]
        let providers = PriceProviderGroup.make(entries)
        XCTAssertEqual(providers.count, 2)
        let openai = providers.first { $0.id == "openai" }!
        XCTAssertEqual(openai.groups.count, 3)
        XCTAssertEqual(openai.groups.first { $0.entries.count == 2 }?.entries.map(\.model), ["model-a", "model-alias"])
        XCTAssertEqual(providers.first { $0.id == "anthropic" }?.groups.count, 1)
    }

    func testRecordsPageItemsKeepTheirSlotCountAndSemanticIDsWhilePaging() {
        XCTAssertEqual(
            RecordsView.PageItem.make(page: 0, pageCount: 5),
            [.page(0), .page(1), .page(2), .page(3), .page(4)]
        )
        XCTAssertEqual(
            RecordsView.PageItem.make(page: 2, pageCount: 10),
            [.page(0), .page(1), .page(2), .page(3), .page(4), .trailingEllipsis, .page(9)]
        )
        XCTAssertEqual(
            RecordsView.PageItem.make(page: 4, pageCount: 10),
            [.page(0), .leadingEllipsis, .page(3), .page(4), .page(5), .trailingEllipsis, .page(9)]
        )
        XCTAssertEqual(
            RecordsView.PageItem.make(page: 7, pageCount: 10),
            [.page(0), .leadingEllipsis, .page(5), .page(6), .page(7), .page(8), .page(9)]
        )
        for count in [2, 7, 8, 10, 1_000_000] {
            for page in [0, 1, count / 2, count - 2, count - 1] {
                let items = RecordsView.PageItem.make(page: page, pageCount: count)
                XCTAssertEqual(items.count, min(count, 7))
                XCTAssertEqual(Set(items).count, items.count)
                XCTAssertTrue(items.contains(.page(page)))
            }
        }
        XCTAssertNil(DashboardMotion.animation(DashboardMotion.tab, reduceMotion: true))
        XCTAssertNotNil(DashboardMotion.animation(DashboardMotion.tab, reduceMotion: false))
    }

    @MainActor func testFilterButtonSizeIsIndependentOfCountAndScanIndicator() {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        func size(isSpeed: Bool) -> CGSize {
            let button = DashboardFilterButton(sectionKey: "test", isSpeed: isSpeed, deviceScope: nil)
            return NSHostingView(rootView: button.environment(store)).fittingSize
        }
        let initial = size(isSpeed: false)
        store.filter.client = "codex"
        XCTAssertEqual(size(isSpeed: false), initial)
        store.filter.model = "model"
        store.filter.provider = "provider"
        XCTAssertEqual(size(isSpeed: false), initial)
        store.turnClient = "codex"
        store.turnAnalytics = TurnPresentation(report: .init(revision: 1, models: [], turns: []))
        store.turnsLoading = true
        XCTAssertEqual(size(isSpeed: true), initial)
    }

    @MainActor func testRecordsFooterKeepsItsHeightNearTheWrapThreshold() {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let tokens = TokenBreakdown(input: 1, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        let summary = UsageSummary(tokens: 50_000_000, tokenBreakdown: tokens, knownEstimatedCostUsd: 0,
                                   unpricedTokens: 0, costStatus: "complete", recordCount: 50_000_000, activeDays: 1,
                                   partialDays: 0, requests: 50_000_000)
        let detail = UsageDetail(source: "test", batchId: "batch", key: "one", client: "codex", provider: "openai",
                                 model: "m", date: "2026-12-02", timezone: nil, sessionId: nil, timestampMs: nil,
                                 tokens: tokens, requests: 1, sourceCostUsd: nil, estimatedCostUsd: nil, costBasis: nil,
                                 priceSnapshotId: nil, metadata: .null)
        let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [], providers: [], models: [],
                                 details: [detail], hourly: nil)
        func height(width: CGFloat, page: Int) -> CGFloat {
            store.reportFilter = .init(offset: page * 50, limit: 50)
            let view = RecordsView(report: report, isActive: false, selectedID: nil, compactColumns: false,
                                   openDetail: { _ in }, openDatePicker: {})
            return NSHostingView(rootView: view.environment(store).frame(width: width)
                .fixedSize(horizontal: false, vertical: true)).fittingSize.height
        }
        XCTAssertGreaterThan(height(width: 500, page: 0), height(width: 1000, page: 0))
        for width: CGFloat in [500, 620, 700, 760, 1000] {
            let initial = height(width: width, page: 0)
            for page in [2, 499_999, 999_999] {
                XCTAssertEqual(height(width: width, page: page), initial, accuracy: 0.5)
            }
        }
    }
}

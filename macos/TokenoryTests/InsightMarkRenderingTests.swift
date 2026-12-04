// [INPUT]: Insight charts and revision-scoped queries hosted in a native window.
// [OUTPUT]: Verifies the insight reading position, fixed slots, chart focus and revision-scoped query behavior.
// [POS]: Protects the overview's compact insight chart against clipping and focus overlays.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import SwiftUI
import XCTest
@testable import Tokenory

@MainActor
final class InsightMarkRenderingTests: XCTestCase {
    func testOverviewRestoresVisibleInsightAfterEarlierSectionsChangeHeight() {
        func geometry(sectionY: CGFloat, viewportY: CGFloat, width: CGFloat = 800) -> OverviewInsightAnchor {
            OverviewInsightAnchor(section: CGRect(x: 22, y: sectionY, width: width - 44, height: 880),
                                  viewport: CGRect(x: 0, y: viewportY, width: width, height: 540))
        }

        let reading = geometry(sectionY: 960, viewportY: 904)
        let compact = geometry(sectionY: 908, viewportY: 904)
        XCTAssertEqual(compact.restoredOffset(from: reading), 852)
        // The scroll view may already have compensated, for example near the end of the document.
        XCTAssertNil(geometry(sectionY: 908, viewportY: 852).restoredOffset(from: reading))
        // Ordinary scrolling, resizing, and content below the fold must not set a scroll target.
        XCTAssertNil(geometry(sectionY: 960, viewportY: 924).restoredOffset(from: reading))
        XCTAssertNil(geometry(sectionY: 908, viewportY: 904, width: 600).restoredOffset(from: reading))
        XCTAssertNil(compact.restoredOffset(from: geometry(sectionY: 960, viewportY: 128)))
        // A glimpse of insights below the ranking being expanded is not the reading position.
        XCTAssertNil(compact.restoredOffset(from: geometry(sectionY: 960, viewportY: 520)))
        XCTAssertNil(compact.restoredOffset(from: geometry(sectionY: 430, viewportY: 0)))
    }

    func testInsightGridKeepsItsRowsAcrossLoadingFailureAndResults() {
        let summary = UsageSummary(tokens: 100, tokenBreakdown: .init(input: 80, output: 20, cacheRead: 0, cacheWrite: 0, reasoning: 0),
                                   knownEstimatedCostUsd: 1, unpricedTokens: 0, costStatus: "complete",
                                   recordCount: 1, activeDays: 1, partialDays: 0, requests: 2)
        let report = UsageReport(revision: 1, summary: summary, daily: [], clients: [], providers: [], models: [], details: [], hourly: nil)
        let insights = DesktopUsageInsights(report: report, filter: UsageFilter(), calendar: Localization.reportingCalendar,
                                           history: [], hourlyTokens: Array(repeating: 0, count: 24))
        let manyTools = AgentWorkReport(totalMs: 20_000, tools: (1...20).map { .init(client: "tool-\($0)", workMs: 1_000) })

        func height(wide: Bool, usage: OverviewQueryState<DesktopUsageInsights>?,
                    work: OverviewQueryState<AgentWorkReport>) -> CGFloat {
            let grid = DesktopInsightsView(wide: wide, insights: usage, work: work, deviceName: "Test Mac")
                .frame(width: wide ? 800 : 556)
                .fixedSize(horizontal: false, vertical: true)
            return NSHostingView(rootView: grid).fittingSize.height
        }

        let oneRow = height(wide: true, usage: nil, work: .loading)
        let fourRows = height(wide: true, usage: .loading, work: .loading)
        let fiveRows = height(wide: false, usage: .loading, work: .loading)
        let rowStep = fiveRows - fourRows
        XCTAssertGreaterThan(rowStep, 180)
        XCTAssertEqual(fourRows - oneRow, 3 * rowStep, accuracy: 1)
        for wide in [true, false] {
            let expected = wide ? fourRows : fiveRows
            XCTAssertEqual(height(wide: wide, usage: .loading, work: .loaded(manyTools)), expected, accuracy: 1)
            XCTAssertEqual(height(wide: wide, usage: .loaded(insights), work: .loading), expected, accuracy: 1)
            XCTAssertEqual(height(wide: wide, usage: .loaded(insights), work: .loaded(manyTools)), expected, accuracy: 1)
            XCTAssertEqual(height(wide: wide, usage: .failed("Reload", retry: {}), work: .loading), expected, accuracy: 1)
        }
    }

    func testOverviewQueryWaitsForDemandAndReplacesOldRevisions() async throws {
        var calls = 0
        var failures = 0
        var seen: [String] = []
        var retry: (() -> Void)?
        var fail = false

        func panel(_ key: String, _ version: Int, active: Bool = true) -> some View {
            OverviewQueryPanel(key: key, version: version, isActive: active) {
                calls += 1
                try await Task.sleep(for: .milliseconds(25))
                if fail {
                    failures += 1
                    throw CocoaError(.fileReadUnknown)
                }
                return "\(key)-\(version)"
            } content: { result in
                let value: String = {
                    switch result {
                    case .loading: return "loading"
                    case .failed(_, let action): retry = action; return "failed"
                    case .loaded(let text): return text
                    }
                }()
                let _ = seen.append(value)
                Text(value)
            }
        }
        func wait(for value: String, failures expectedFailures: Int = 0) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while (seen.last != value || failures < expectedFailures), .now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(seen.last, value)
            XCTAssertGreaterThanOrEqual(failures, expectedFailures)
        }

        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 160, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingController(rootView: panel("local", 1, active: false))
        window.contentViewController = host
        window.orderBack(nil)
        try await wait(for: "loading")
        XCTAssertEqual(calls, 0)

        host.rootView = panel("local", 1)
        try await wait(for: "local-1")
        host.rootView = panel("remote", 1)
        try await wait(for: "remote-1")
        host.rootView = panel("local", 1)
        try await wait(for: "local-1")
        XCTAssertEqual(calls, 2)

        seen.removeAll()
        fail = true
        host.rootView = panel("local", 2)
        try await wait(for: "failed")
        XCTAssertFalse(seen.contains("local-1"))
        host.rootView = panel("remote", 1)
        try await wait(for: "remote-1")
        XCTAssertEqual(calls, 3)
        host.rootView = panel("local", 2)
        try await wait(for: "failed", failures: 2)
        fail = false
        try XCTUnwrap(retry)()
        try await wait(for: "local-2")
        XCTAssertEqual(calls, 5)
    }

    func testHourlyEdgeBarsAndFocusedMark() throws {
        let width = 240
        let height = 56
        var values = Array(repeating: Int64(0), count: 24)
        values[0] = 45
        values[23] = 100

        func render(focused: String?) throws -> NSBitmapImageRep {
            let chart = InsightHourlyChart(values: values, peakStart: nil)
                .frame(width: CGFloat(width), height: CGFloat(height))
                .background(Color.black)
                .environment(\.colorScheme, .dark)
                .environment(\.insightFocusedMark, focused)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentViewController = NSHostingController(rootView: chart)
            window.setContentSize(NSSize(width: CGFloat(width), height: CGFloat(height)))
            window.orderBack(nil)
            let content = try XCTUnwrap(window.contentView)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            return bitmap
        }

        let normal = try render(focused: nil)
        let focused = try render(focused: "0")
        XCTAssertEqual(normal.pixelsWide, focused.pixelsWide)
        XCTAssertEqual(normal.pixelsHigh, focused.pixelsHigh)

        for (name, bitmap) in [("hourly-normal", normal), ("hourly-focus-00", focused)] {
            let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                          uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        func components(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> [CGFloat] {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        }

        var changed: [(x: Int, y: Int)] = []
        var bluePixels = Set<Int>()
        var clippedLabelPixels: [(x: Int, y: Int)] = []
        for y in 0..<normal.pixelsHigh {
            for x in 0..<normal.pixelsWide {
                let before = try components(normal, x: x, y: y)
                let after = try components(focused, x: x, y: y)
                if zip(before, after).contains(where: { abs($0 - $1) > 0.025 }) {
                    changed.append((x, y))
                    // Every changed pixel must have been part of a blue mark.
                    XCTAssertGreaterThan(before[2], before[0] + 0.003, "Focus changed background at (\(x), \(y))")
                }
                if (x == 0 || x == normal.pixelsWide - 1), y > normal.pixelsHigh * 3 / 4,
                   before[0] > 0.15, abs(before[0] - before[2]) < 0.05 {
                    clippedLabelPixels.append((x, y))
                }
                if before[2] > before[0] + 0.04 && before[2] > 0.08 {
                    bluePixels.insert(x)
                }
            }
        }
        let scale = CGFloat(normal.pixelsWide) / CGFloat(width)
        let leftEdge = try XCTUnwrap(bluePixels.min())
        let rightEdge = try XCTUnwrap(bluePixels.max())
        XCTAssertLessThan(leftEdge, Int(12 * scale), "The 00 bar is not near the start")
        XCTAssertGreaterThan(rightEdge, normal.pixelsWide - Int(12 * scale), "The 23 bar is not near the end")
        let leftColumns = bluePixels.filter { $0 < Int(12 * scale) }.count
        let rightColumns = bluePixels.filter { $0 >= normal.pixelsWide - Int(12 * scale) }.count
        XCTAssertGreaterThan(leftColumns, Int(2 * scale))
        XCTAssertEqual(leftColumns, rightColumns, accuracy: Int(scale) + 1,
                       "The edge bars must retain equal widths")
        XCTAssertTrue(clippedLabelPixels.isEmpty, "An edge label is clipped at the chart boundary: \(clippedLabelPixels)")
        XCTAssertFalse(changed.isEmpty, "Focusing hour 00 did not alter its bar")
        for point in changed {
            XCTAssertLessThan(point.x, Int(12 * scale), "Focus changed a different hour at (\(point.x), \(point.y))")
        }
    }
}

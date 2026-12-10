// [INPUT]: Sparse and grouped test turns on the same reporting day.
// [OUTPUT]: Verifies native accessibility marks, activation, selection and geometry on resize.
// [POS]: Covers the speed chart API consumed by VoiceOver without launching the statistics window.
import AppKit
import XCTest
@testable import Tokenory

final class TurnSpeedAccessibilityTests: XCTestCase {
    @MainActor
    func testSpeedChartExposesActivatableAndSelectedMarks() throws {
        let dayKey = "2026-11-18"
        let date = try XCTUnwrap(Localization.date(dayKey))
        let start = Int64(date.timeIntervalSince1970 * 1000)
        func turn(_ id: String, offset: Int64, tokens: Int64) -> AgentTurn {
            AgentTurn(id: id, sessionId: "session", turnId: id, project: "Project", model: "gpt-test",
                      effort: nil, startMs: start + offset, endMs: start + offset + 1000, durationMs: 1000,
                      ttftMs: 200, generatedTokens: tokens, reasoningTokens: nil,
                      requests: 1, toolCalls: 0, toolWaitMs: nil)
        }
        let sparse = turn("sparse", offset: 1_000, tokens: 25)
        let cluster = (1...3).map { turn("regular-\($0)", offset: 3_600_000 + Int64($0) * 1_000, tokens: 20) }
        let outlier = turn("outlier", offset: 3_605_000, tokens: 200)
        let query = TurnQuery(from: dayKey, to: dayKey)
        let report = TurnReport(revision: 1, models: ["gpt-test"], turns: [sparse] + cluster + [outlier])
        let data = TurnPresentation(report: report, query: query)
        let bucket = try XCTUnwrap(data.speedTimeline?.bucket(at: outlier.start))
        let stats = try XCTUnwrap(bucket.distribution)
        XCTAssertEqual(stats.outliers.map(\.id), [outlier.id])

        var picked: [(String, Date?)] = []
        let chart = TurnSpeedChart(data: data, range: .init(from: dayKey, to: dayKey), animateRangeChanges: false,
                                   selected: sparse, selectedBucketStart: nil, hasChartSelection: true,
                                   onSelect: { picked.append(($0.id, $1)) }, onClearSelection: {})
        let window = NSWindow(contentRect: .init(x: 100, y: 100, width: 800, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(chart)

        let marks = try XCTUnwrap(chart.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(marks.count, 3)
        XCTAssertTrue(marks.allSatisfy { $0.accessibilityRole() == .button })
        XCTAssertTrue(marks.allSatisfy { ($0.accessibilityValue() as? String)?.isEmpty == false })
        let sparseMark = marks[0]
        let bucketLabel = TurnFormat.speedBucket(bucket, granularity: .hour)
        let bucketMark = try XCTUnwrap(marks.first { $0.accessibilityLabel() == bucketLabel })
        XCTAssertTrue(sparseMark.isAccessibilitySelected())
        XCTAssertFalse(bucketMark.isAccessibilitySelected())
        XCTAssertTrue(sparseMark.accessibilityPerformPress())
        XCTAssertTrue(bucketMark.accessibilityPerformPress())
        XCTAssertEqual(picked.map { $0.0 }, [sparse.id, stats.representative.id])
        XCTAssertNil(picked.first?.1)
        XCTAssertEqual(picked.last?.1, bucket.start)

        chart.setSelection(stats.representative, bucket: bucket.start, pinned: true)
        XCTAssertFalse(sparseMark.isAccessibilitySelected())
        XCTAssertTrue(bucketMark.isAccessibilitySelected())
        XCTAssertTrue((chart.accessibilitySelectedChildren()?.first as? NSAccessibilityElement) === bucketMark)
        let initialFrame = bucketMark.accessibilityFrame()
        XCTAssertFalse(initialFrame.isEmpty)
        chart.setFrameSize(.init(width: 760, height: 190))
        XCTAssertGreaterThan(bucketMark.accessibilityFrame().midX, initialFrame.midX)

        chart.removeFromSuperview()
        XCTAssertEqual(bucketMark.accessibilityFrame(), .zero)
        XCTAssertFalse(bucketMark.accessibilityPerformPress())
    }
}

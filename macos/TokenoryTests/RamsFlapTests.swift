// [INPUT]: Deterministic integer changes and display-only costs.
// [OUTPUT]: Landing count, interrupted updates, width growth and day boundaries.
// [POS]: Native Rams odometer tests without ledger access.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class RamsFlapTests: XCTestCase {
    private func reading(_ tokens: Int64, day: String = "today", metric: HUDMetric = .tokens) -> HUDReading {
        let summary = UsageSummary(tokens: tokens, tokenBreakdown: TokenBreakdown(input: tokens, output: 0,
            cacheRead: 0, cacheWrite: 0, reasoning: 0), knownEstimatedCostUsd: 1234567890.34,
            unpricedTokens: 1, costStatus: "partial", recordCount: 1, activeDays: 1, partialDays: nil, requests: nil)
        return HUDReading(day: day, metric: metric, summary: summary)
    }

    func testForwardStepsAndLongReadings() {
        for start in 0..<10 {
            for distance in 0..<10 {
                let end = (start + distance) % 10
                let steps = RamsFlapView.steps(from: start, to: end)
                XCTAssertEqual(steps.count, min(3, distance))
                XCTAssertEqual(steps.last ?? start, end)
                XCTAssertEqual(Set(steps).count, steps.count)
            }
        }
        XCTAssertLessThanOrEqual(RamsFlapView.minimumWidth(for: reading(1), compact: true), 120)
        XCTAssertGreaterThan(RamsFlapView.minimumWidth(for: reading(.max), compact: false), 200)
        XCTAssertGreaterThan(RamsFlapView.minimumWidth(for: reading(0, metric: .cost), compact: true), 120)
    }

    func testLatestTargetReplacesPendingStepsAndSettleCancelsSound() async throws {
        let view = RamsFlapView(frame: CGRect(x: 0, y: 0, width: 200, height: 44), compact: false)
        var landings = 0
        view.onFlip = { landings += 1 }
        view.update(reading(0), animated: true)
        for value in 1...8 { view.update(reading(Int64(value)), animated: true) }
        for _ in 0..<100 where landings < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(landings, 3)
        view.update(reading(9), animated: true)
        view.settle()
        view.update(reading(100, day: "tomorrow"), animated: true)
        view.update(reading(101, day: "tomorrow"), animated: false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(landings, 3)
    }
}

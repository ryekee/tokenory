import AppKit
import XCTest
@testable import Tokenory

final class LocalizationTests: XCTestCase {
    func testCatalogLookupFallbackAndPlurals() {
        XCTAssertEqual(Localization.string("nav.overview", language: "en"), "Overview")
        XCTAssertEqual(Localization.string("nav.overview", language: "zh-Hans"), "总览")
        XCTAssertEqual(Localization.string("nav.overview", language: "fr"), "Overview")
        XCTAssertEqual(Localization.format("usage.record_count", [Int64(1)], language: "en"), "1 record")
        XCTAssertEqual(Localization.format("usage.record_count", [Int64(2)], language: "en"), "2 records")
        XCTAssertEqual(Localization.format("usage.record_count", [Int64(2)], language: "zh-Hans"), "2 条记录")
        XCTAssertEqual(Localization.format("work.session_count", [Int64(1)], language: "en"), "1 session")
        XCTAssertEqual(Localization.format("work.session_count", [Int64(2)], language: "en"), "2 sessions")
        XCTAssertEqual(Localization.format("usage.unpriced", ["2.5M"], language: "en"), "Total includes 2.5M unpriced tokens")
    }

    func testCompactRecordsDateUsesSimplifiedChineseShortFormat() {
        XCTAssertEqual(Localization.day("2026-11-20", compact: true, language: "zh-Hans"), "2026/11/20")
        XCTAssertEqual(Localization.day("2026-01-02", compact: true, language: "zh-Hans"), "2026/1/2")
        XCTAssertEqual(Localization.day("2026-11-20", compact: false, language: "zh-Hans"), "2026年11月20日")
        XCTAssertEqual(Localization.day("2026-11-20", compact: true, language: "en"), "Nov 20, 2026")
    }

    func testRecordTimeUsesTheArchiveTimeZoneAndExcludesUntimedRecords() throws {
        func record(timestamp: Int64?, date: String, zone: String?, granularity: String?) throws -> UsageDetail {
            var value: [String: Any] = [
                "source": "local", "batchId": "batch", "key": "1", "client": "codex",
                "provider": "openai", "model": "model", "date": date,
                "tokens": ["input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0],
                "metadata": granularity.map { ["granularity": $0] } ?? [:]
            ]
            value["timestampMs"] = timestamp
            value["timezone"] = zone
            return try JSONDecoder().decode(UsageDetail.self, from: JSONSerialization.data(withJSONObject: value))
        }

        let utc = TimeZone(secondsFromGMT: 0)!
        let instant: Int64 = 1_767_312_180_000 // 2026-01-02 00:03 UTC
        let archived = try record(timestamp: instant, date: "2026-01-02", zone: "Asia/Shanghai", granularity: "event")
        XCTAssertEqual(RecordTime.display(archived, fallbackTimeZone: utc), "08:03")
        XCTAssertEqual(RecordTime.display(try record(timestamp: instant, date: "2026-01-02", zone: nil, granularity: nil), fallbackTimeZone: utc), "00:03")
        XCTAssertEqual(RecordTime.display(try record(timestamp: nil, date: "2026-01-02", zone: nil, granularity: "event"), fallbackTimeZone: utc), "—")
        XCTAssertEqual(RecordTime.display(try record(timestamp: instant, date: "2026-01-02", zone: nil, granularity: "day"), fallbackTimeZone: utc), "—")
        XCTAssertEqual(RecordTime.display(try record(timestamp: instant, date: "2026-01-02", zone: nil, granularity: "sourceRecord"), fallbackTimeZone: utc), "—")
        XCTAssertEqual(RecordTime.display(try record(timestamp: instant, date: "2026-01-01", zone: nil, granularity: "event"), fallbackTimeZone: utc), "—")
    }

    @MainActor
    func testReportingDateUsesSystemMidnight() {
        let date = Localization.date("2026-11-05")!
        XCTAssertEqual(UsageStore.day(date), "2026-11-05")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        XCTAssertEqual(date, calendar.date(from: DateComponents(year: 2026, month: 11, day: 5)))
    }

    @MainActor
    func testBackgroundClockNotificationsRefreshOnMainActor() async {
        let center = NotificationCenter()
        let workspaceCenter = NotificationCenter()
        let refreshed = expectation(description: "Midnight, time zone and wake each trigger a refresh")
        refreshed.expectedFulfillmentCount = 3
        let observer = SystemClockObserver(center: center, workspaceCenter: workspaceCenter) {
            MainActor.preconditionIsolated()
            refreshed.fulfill()
        }

        DispatchQueue.global().async {
            dispatchPrecondition(condition: .notOnQueue(.main))
            center.post(name: .NSCalendarDayChanged, object: nil)
            center.post(name: .NSSystemTimeZoneDidChange, object: nil)
            workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        }
        await fulfillment(of: [refreshed], timeout: 5)
        withExtendedLifetime(observer) {}
    }
}

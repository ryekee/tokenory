// [INPUT]: Synthetic records and a worker that can pause a per-record quote.
// [OUTPUT]: Checks same-record refresh, stale rates, on-demand JSON requests and exact totals in narrow windows.
// [POS]: Native presentation regressions for the Records workspace.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class RecordRefreshAndTotalsTests: XCTestCase {
    private func record(cost: Double, basis: String, snapshot: String?) -> UsageDetail {
        UsageDetail(source: "fixture", batchId: "batch", key: "record", client: "codex", provider: "openai",
                    model: "gpt-5-codex", date: "2026-01-02", timezone: nil, sessionId: nil, timestampMs: nil,
                    tokens: .init(input: 20, output: 70, cacheRead: 0, cacheWrite: 0, reasoning: 10), requests: 1,
                    sourceCostUsd: nil, estimatedCostUsd: cost, costBasis: basis, priceSnapshotId: snapshot,
                    metadata: .null)
    }
    private func report(_ record: UsageDetail, revision: Int64, tokens: Int64 = 100) -> UsageReport {
        let summary = UsageSummary(
            tokens: tokens, tokenBreakdown: .init(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
            knownEstimatedCostUsd: record.estimatedCostUsd, unpricedTokens: 0, costStatus: "complete",
            recordCount: 1, activeDays: 1, partialDays: nil, requests: 1)
        return UsageReport(revision: revision, summary: summary, daily: [], clients: [], providers: [],
                           models: [], details: [record], hourly: nil)
    }
    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }
    private func waitFor(_ predicate: () -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            if predicate() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return predicate()
    }

    func testSameRecordRefreshKeepsInspectorAndIgnoresTheOldSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "worker.py")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys, time

        root = pathlib.Path(sys.argv[2])
        for line in sys.stdin:
            request = json.loads(line)
            operation = request["operation"]
            payload = request["payload"]
            snapshot = payload.get("priceSnapshotId", payload.get("id"))
            with (root / "requests").open("a") as log:
                print(operation, snapshot, file=log)
            if operation == "priceSnapshot":
                error = {"code": "fixture", "message": "Copy failed"}
                print(json.dumps(dict(version=1, id=request["id"], error=error)), flush=True)
                continue
            if snapshot == "old":
                (root / "waiting").touch()
                while not (root / "release").exists():
                    time.sleep(.01)
            rates = dict(matchedModel=snapshot, input=32 if payload["estimatedCostUsd"] == 4.25 else 16, output=123.4567)
            result = dict(createdAt="2026-11-18T12:00:00Z", entryCount=57, rates=rates)
            print(json.dumps(dict(version=1, id=request["id"], result=result)), flush=True)
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: root)
        let store = UsageStore(engine: engine, directory: root)
        try await engine.start()
        defer {
            try? Data().write(to: root.appending(path: "release"))
            Task { await engine.stop() }
        }
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: "appLanguage")
        defaults.set("en", forKey: "appLanguage")
        defer { defaults.set(previous, forKey: "appLanguage") }
        let original = record(cost: 1.68, basis: "Original rate", snapshot: "old")
        let workspace = RecordWorkspace(store: store, report: report(original, revision: 1), openDatePicker: {})
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 936, height: 520),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = workspace
        workspace.layoutSubtreeIfNeeded()
        workspace.select(original)
        let inspector = try XCTUnwrap(workspace.subviews.last)
        let waiting = try await waitFor {
            FileManager.default.fileExists(atPath: root.appending(path: "waiting").path)
        }
        XCTAssertTrue(waiting)

        let replacement = record(cost: 4.25, basis: "Updated rate", snapshot: "new")
        workspace.update(report: report(replacement, revision: 2), active: true)
        XCTAssertTrue(workspace.subviews.last === inspector)
        let fields = descendants(inspector).compactMap { $0 as? NSTextField }
        XCTAssertTrue(fields.contains { $0.stringValue == usd(4.25) })
        XCTAssertFalse(fields.contains { $0.stringValue == usd(1.68) })
        XCTAssertTrue(fields.contains { $0.stringValue == "Updated rate" && !$0.isHidden })

        try Data().write(to: root.appending(path: "release"))
        func shows(_ text: String) -> Bool {
            descendants(inspector).compactMap { $0 as? NSTextField }.contains { $0.stringValue == text }
        }
        let loaded = try await waitFor { shows("new") && shows(LF("record.rate_per_million", "32.00")) }
        XCTAssertTrue(loaded)
        XCTAssertFalse(shows("old"))

        workspace.update(report: report(replacement, revision: 3), active: true)
        XCTAssertTrue(shows("new"))
        let changed = record(cost: 2.125, basis: "Standard speed", snapshot: "new")
        workspace.update(report: report(changed, revision: 4), active: true)
        XCTAssertFalse(shows(LF("record.rate_per_million", "32.00")))
        let refreshed = try await waitFor { shows(LF("record.rate_per_million", "16.00")) }
        XCTAssertTrue(refreshed)
        workspace.layoutSubtreeIfNeeded()
        let rate = try XCTUnwrap(descendants(inspector).compactMap { $0 as? NSTextField }.first {
            $0.stringValue == LF("record.rate_per_million", "123.4567")
        })
        XCTAssertGreaterThanOrEqual(rate.bounds.width, rate.intrinsicContentSize.width)
        let copy = try XCTUnwrap(descendants(inspector).compactMap { $0 as? ActionButton }.first {
            $0.accessibilityIdentifier() == "record-copy-snapshot-json"
        })
        copy.invoke()
        let canRetry = try await waitFor { copy.isEnabled && copy.title == L("record.snapshot_retry_copy") }
        XCTAssertTrue(canRetry)
        await engine.stop()
        let requests = try String(contentsOf: root.appending(path: "requests"), encoding: .utf8)
        XCTAssertEqual(requests.split(separator: "\n"),
                       ["recordPricing old", "recordPricing new", "recordPricing new", "priceSnapshot new"])
    }

    func testNarrowTableFitsPreciseTokenAndCostTotals() throws {
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let total: Int64 = 2_390_000_000
        let cost = 1_123_567.89
        let data = report(record(cost: cost, basis: "", snapshot: nil), revision: 1, tokens: total)
        let list = RecordsView(store: store, report: data, isActive: false, selectedID: nil, compactColumns: false,
                               openDetail: { _ in }, openDatePicker: {})
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 516, height: 430),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = list
        for width: CGFloat in [516, 565, 940] {
            window.setContentSize(.init(width: width, height: 430))
            list.layoutSubtreeIfNeeded()
            let readings = descendants(list).compactMap { $0 as? DashboardRollingValue }
            let tokens = try XCTUnwrap(readings.first { $0.accessibilityValue() as? String == total.formatted(.number.locale(Localization.locale)) })
            let price = try XCTUnwrap(readings.first { $0.accessibilityValue() as? String == usd(cost) })
            XCTAssertGreaterThanOrEqual(tokens.frame.width, tokens.intrinsicContentSize.width)
            XCTAssertGreaterThanOrEqual(price.frame.width, price.intrinsicContentSize.width)
            XCTAssertEqual(tokens.font.pointSize, 12)
            XCTAssertLessThanOrEqual(tokens.frame.maxX, price.frame.minX)
            XCTAssertLessThanOrEqual(price.convert(price.bounds, to: list).maxX, width - 10)
        }
    }

    func testParsedCostBasisHandlesStructuredAndNoteForms() {
        let standard = ParsedCostBasis.parse(
            "https://developers.openai.com/api/docs/pricing; fixed rate; Official reference rate; speed factor 2; long context true; event usage; upstream context tiers and observed cache TTL"
        )
        XCTAssertEqual(
            standard.kind,
            .structured(
                source: "https://developers.openai.com/api/docs/pricing",
                period: "fixed rate",
                assumption: "Official reference rate",
                speedFactor: 2.0,
                longContext: true,
                aggregate: false
            )
        )

        let deepseek = ParsedCostBasis.parse(
            "https://api-docs.deepseek.com/quick_start/pricing/; off-peak (50%); Asia/Shanghai; DeepSeek V3.2; speed factor 1; long context false; aggregate at base rates; no request tier reconstruction"
        )
        XCTAssertEqual(
            deepseek.kind,
            .structured(
                source: "https://api-docs.deepseek.com/quick_start/pricing/",
                period: "off-peak (50%); Asia/Shanghai",
                assumption: "DeepSeek V3.2",
                speedFactor: 1.0,
                longContext: false,
                aggregate: true
            )
        )

        let note = ParsedCostBasis.parse("no verified price for this provider/model")
        XCTAssertEqual(note.kind, .note("no verified price for this provider/model"))
        let fractional = ParsedCostBasis.friendlyRule(period: "fixed rate", speedFactor: 1.25, longContext: false, aggregate: false)
        XCTAssertTrue(fractional.contains(LF("record.basis_speed", "1.25")))
    }
}

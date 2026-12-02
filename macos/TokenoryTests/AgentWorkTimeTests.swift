// [INPUT]: Work-time reports aggregated by the worker by tool.
// [OUTPUT]: Verify compact tool totals and display order from the worker.
// [POS]: Native contract for the Agent work-time insight.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class AgentWorkTimeTests: XCTestCase {
    func testReadsToolDistributionWithoutSessionDetails() throws {
        let data = Data("""
        {"totalMs": 12500, "tools": [
            {"client": "codex", "workMs": 7500},
            {"client": "antigravity", "workMs": 2500},
            {"client": "claude", "workMs": 2500}
        ]}
        """.utf8)
        let report = try JSONDecoder().decode(AgentWorkReport.self, from: data)
        XCTAssertEqual(report.tools, [
            .init(client: "codex", workMs: 7500),
            .init(client: "antigravity", workMs: 2500),
            .init(client: "claude", workMs: 2500)
        ])
        XCTAssertEqual(report.tools.reduce(0) { $0 + $1.workMs }, report.totalMs)
    }

    func testEmptyReportHasNoToolDistribution() throws {
        let data = Data("""
        {"totalMs": 0, "tools": []}
        """.utf8)
        let report = try JSONDecoder().decode(AgentWorkReport.self, from: data)
        XCTAssertTrue(report.tools.isEmpty)
    }
}

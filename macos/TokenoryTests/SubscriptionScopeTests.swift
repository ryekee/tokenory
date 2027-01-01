// [INPUT]: Provider IDs, quota groups, captured windows and the worker's exact IPC filters.
// [OUTPUT]: Regression checks for source isolation, weekly comparisons and modelGroup serialization.
// [POS]: Unknown names never become worker predicates or inherit an unrelated weekly allowance.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class SubscriptionScopeTests: XCTestCase {
    private let observedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func lane(_ id: String, minutes: Int, group: SubscriptionModelGroup? = nil,
                      used: Double? = 35, rolling: Bool = false) -> SubscriptionWindow {
        .init(id: id, title: "Untrusted upstream caption", usedPercent: used, windowMinutes: minutes,
              resetsAt: observedAt.addingTimeInterval(Double(minutes) * 30), isRolling: rolling, modelGroup: group)
    }

    private func reading(_ windows: SubscriptionWindow...) -> SubscriptionReading {
        .init(provider: "claude", accountKey: nil, updatedAt: observedAt, windows: windows,
              metrics: [], isEstimated: false, isStale: false)
    }

    func testSubscribedToolsExcludeOtherEndpointsAndAdminAccounts() throws {
        let codex = try XCTUnwrap(SubscriptionScope.local(for: "  CoDeX\n"))
        XCTAssertEqual(codex.clients, ["codex"])
        XCTAssertEqual(Set(codex.providers), ["openai", "openai-codex", "openai_codex"])
        XCTAssertEqual(SubscriptionScope.local(for: "claude"), .init(clients: ["claude"], providers: ["anthropic"]))
        for provider in ["openai", "claudeplatform", "claude-platform", "anthropic", "xai", "moonshot"] {
            XCTAssertNil(SubscriptionScope.local(for: provider), provider)
        }
    }

    func testSharedToolsIncludeTheirDistinctLocalClients() {
        let expected = [
            "antigravity": ["antigravity", "antigravity-cli"],
            "devin": ["devin-cli", "devin-desktop"],
            "kilo": ["kilocode", "kilo"],
            "traecn": ["trae", "trae-cli"],
            "gemini": ["gemini"], "copilot": ["copilot"], "cursor": ["cursor"], "grok": ["grok"],
            "mimo": ["micode"], "jetbrains": ["junie"], "factory": ["droid"], "qwencloud": ["qwen"],
        ]
        for (id, clients) in expected {
            XCTAssertEqual(SubscriptionScope.local(for: id), .init(clients: clients, providers: []), id)
        }
    }

    func testSpecificProductsDoNotMatchOtherPlansOrTheEntireClient() throws {
        let go = try XCTUnwrap(SubscriptionScope.local(for: "opencodego"))
        XCTAssertEqual(go, .init(clients: [], providers: ["opencode-go", "opencode_go"]))
        XCTAssertEqual(SubscriptionScope.local(for: "opencode"),
                       .init(clients: [], providers: ["opencode", "opencode-zen", "opencode_zen"]))
        XCTAssertEqual(SubscriptionScope.local(for: "nous"), .init(clients: [], providers: ["nous"]))
        let coding = try XCTUnwrap(SubscriptionScope.local(for: "alibaba"))
        let token = try XCTUnwrap(SubscriptionScope.local(for: "alibabatokenplan"))
        XCTAssertTrue(Set(coding.providers).isDisjoint(with: token.providers))
        XCTAssertTrue(token.providers.contains("alibaba_token_plan_cn"))
        XCTAssertFalse(coding.providers.contains("alibaba"))
        XCTAssertEqual(SubscriptionScope.local(for: "ollama")?.providers, ["ollama-cloud", "ollama_cloud"])
        XCTAssertEqual(SubscriptionScope.local(for: "clinepass")?.providers, ["cline-pass", "cline_pass"])
        XCTAssertEqual(SubscriptionScope.local(for: "deepseek")?.providers, ["deepseek", "deepseek-ai", "deepseek_ai"])
    }

    func testCatalogAndCLIIdentifiersResolveToTheSameFilter() throws {
        for (catalog, command) in [
            ("azureopenai", "azure-openai"), ("alibaba", "alibaba-coding-plan"),
            ("alibabatokenplan", "alibaba-token-plan"), ("qwencloud", "qwen-cloud"),
            ("opencodego", "opencode-go"), ("traecn", "trae-cn"),
        ] {
            let scope = try XCTUnwrap(SubscriptionScope.local(for: catalog))
            XCTAssertEqual(scope, SubscriptionScope.local(for: command), command)
            XCTAssertFalse(scope.clients.isEmpty && scope.providers.isEmpty)
            XCTAssertEqual(Set(scope.providers).count, scope.providers.count)
        }
    }

    func testUnknownProviderDoesNotGuessByNameOrExpandToEveryRecord() {
        for id in ["", "  ", "all", "both", "co-dex", "claude2", "acme/codex", "deepseek-proxy", "unknown"] {
            XCTAssertNil(SubscriptionScope.local(for: id), id)
        }
    }

    func testKnownModelKeysResolveOnlyForTheirProviderAndDoNotTrustLookalikeTitles() {
        let known: [(String, String, String?, SubscriptionModelGroup)] = [
            ("antigravity", "primary", "Gemini Models", .gemini),
            ("antigravity", "secondary", "Claude and GPT", .claudeGpt),
            ("claude", "claude-weekly-scoped-claude-opus-4-6", nil, .opus),
            ("claude", "claude-weekly-scoped-sonnet", nil, .sonnet),
            ("claude", "claude-weekly-scoped-fable", nil, .fable),
            ("claude", "tertiary", "Sonnet only", .sonnet),
            ("codex", "codex-spark-weekly", nil, .spark),
        ]
        for (provider, key, title, expected) in known {
            XCTAssertEqual(SubscriptionModelGroup.match(provider: provider, key: key, title: title), expected, key)
            XCTAssertNil(SubscriptionModelGroup.match(provider: "third-party", key: key, title: title), key)
        }
        for (provider, key, title) in [
            ("antigravity", "antigravity-quota-summary-gemini-4-argon-weekly", "Gemini 4 Argon weekly"),
            ("antigravity", "antigravity-quota-summary-unknown-weekly", "Gemini weekly"),
            ("codex", "codex-future", "Codex Spark Weekly"),
            ("claude", "claude-weekly-scoped-example-model", "Opus only"),
            ("claude", "claude-weekly-scoped-opus-and-sonnet", "Sonnet only"),
            ("claude", "claude-weekly-scoped-sonnet-preview", "Sonnet preview"),
            ("claude", "tertiary", "All models"),
            ("claude", "primary", "Opus"),
        ] {
            XCTAssertNil(SubscriptionModelGroup.match(provider: provider, key: key, title: title), key)
        }
    }

    func testUnknownExtraAndTertiaryWindowsNeverBorrowAWeekFromAnotherSlot() {
        let short = lane("primary", minutes: 300)
        let weekly = lane("secondary", minutes: 10_080)
        for key in ["extra:opaque", "tertiary"] {
            let unknownShort = lane(key, minutes: 300)
            let unknownWeek = lane(key, minutes: 10_080)
            XCTAssertNil(reading(unknownShort, weekly).comparisonWeek(for: unknownShort), key)
            XCTAssertNil(reading(short, unknownWeek).comparisonWeek(for: short), key)
            XCTAssertEqual(reading(unknownWeek).comparisonWeek(for: unknownWeek), unknownWeek)
            let mixed = reading(short, weekly, unknownWeek)
            XCTAssertEqual(mixed.comparisonWeek(for: short), weekly)
            XCTAssertNil(mixed.comparisonWeek(for: nil))
        }
        let other = lane("extra:one", minutes: 300)
        XCTAssertNil(reading(other, lane("extra:two", minutes: 10_080)).comparisonWeek(for: other))
    }

    func testShortWindowRequiresExactlyOneMeasuredFixedWeekForItsGroup() {
        let short = lane("extra:session", minutes: 300, group: .opus)
        let other = lane("extra:sonnet", minutes: 10_080, group: .sonnet)
        let unknown = lane("extra:hidden", minutes: 10_080, group: .opus, used: nil)
        let rolling = lane("extra:rolling", minutes: 10_080, group: .opus, rolling: true)
        let candidate = lane("extra:week", minutes: 10_080, group: .opus)
        XCTAssertNil(reading(short, other, unknown, rolling).comparisonWeek(for: short))
        XCTAssertEqual(reading(short, other, unknown, rolling, candidate).comparisonWeek(for: short), candidate)
        let duplicate = lane("tertiary", minutes: 10_080, group: .opus)
        XCTAssertNil(reading(short, candidate, duplicate).comparisonWeek(for: short))
    }

    func testIPCEncodesExactWorkerModelGroupsWithoutChangingTheSourceFilter() throws {
        let periods = SubscriptionPeriods(localAt: observedAt)
        let groups: [(String, SubscriptionModelGroup, String)] = [
            ("antigravity", .gemini, "gemini"), ("antigravity", .claudeGpt, "claudeGpt"),
            ("claude", .opus, "opus"), ("claude", .sonnet, "sonnet"), ("claude", .fable, "fable"),
            ("codex", .spark, "spark"), ("codex", .codexMain, "codexMain"),
        ]
        var queries = Set<SubscriptionUsageQuery>()
        for (provider, model, wireValue) in groups {
            let base = try XCTUnwrap(SubscriptionScope.local(for: provider))
            let scoped = base.matching(lane("extra:opaque", minutes: 10_080, group: model))
            let query = try XCTUnwrap(periods.query(for: scoped))
            let payload = try JSONValue.encode(query)
            XCTAssertEqual(payload["modelGroup"].string, wireValue)
            XCTAssertEqual(payload["clients"].array.compactMap(\.string), base.clients)
            XCTAssertEqual(payload["providers"].array.compactMap(\.string), base.providers)
            XCTAssertEqual(payload["windows"].array.count, query.windows.count)
            XCTAssertEqual(payload["windows"].array.first?["fromMs"].int, query.windows.first?.fromMs)
            XCTAssertEqual(payload["windows"].array.first?["toMs"].int, query.windows.first?.toMs)
            XCTAssertTrue(queries.insert(query).inserted, wireValue)
        }
    }

    func testUnknownModelOmitsTheIPCFieldAndCannotRetainThePreviousModelFilter() throws {
        let base = try XCTUnwrap(SubscriptionScope.local(for: "codex"))
        let spark = base.matching(lane("extra:spark", minutes: 300, group: .spark))
        let unknown = spark.matching(lane("extra:opaque", minutes: 300))
        XCTAssertEqual(unknown, base)
        XCTAssertEqual(spark.matching(nil), base)
        let query = try XCTUnwrap(SubscriptionPeriods(localAt: observedAt).query(for: unknown))
        guard case let .object(fields) = try JSONValue.encode(query) else { return XCTFail("Expected an IPC object") }
        XCTAssertEqual(Set(fields.keys), ["clients", "providers", "windows"])
        XCTAssertEqual(fields["clients"], .array([.string("codex")]))
        XCTAssertEqual(fields["providers"]?.array.compactMap(\.string), base.providers)
        let data = try JSONEncoder().encode(query)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Untrusted"))
    }
}

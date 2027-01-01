// [INPUT]: Sanitized fixtures matching CodexBar v0.88.3 CLI output for native and plugin adapters.
// [OUTPUT]: Coverage for account isolation, model groups, quota cycles, credit balances and billing metrics.
// [POS]: Regression tests at the boundary between the CLI and the local subscription history.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class SubscriptionReadingTests: XCTestCase {
    private func decode(_ input: String) throws -> [SubscriptionReading] {
        try SubscriptionDecoder.readings(Data(input.utf8))
    }

    func testInventoryDiscoversUnknownProvidersAndOnlyAdvertisedCapabilities() throws {
        let data = Data(#"""
        [
          {"provider":"codex","enabled":true,"displayName":"Codex","defaultEnabled":false,
           "authentication":{"supportsConfigAPIKey":false,"supportsConfigCookieHeader":true}},
          {"provider":"new-plugin","enabled":false,"displayName":"New Provider",
           "authentication":{"supportsConfigAPIKey":true}},
          {"provider":"openai","enabled":false,"displayName":"OpenAI"},
          {"provider":"plain","enabled":true,"displayName":"account@example.invalid"},
          {"provider":"codex","enabled":false,"displayName":"Duplicate"},
          {"provider":"--option","enabled":true},{"provider":"invalid input","enabled":true},
          {"provider":"invalid","enabled":1},null
        ]
        """#.utf8)
        let catalog = try SubscriptionDecoder.catalog(data)
        XCTAssertEqual(catalog, [
            .init(provider: "codex", displayName: "Codex", enabled: true, supportsCookie: true),
            .init(provider: "new-plugin", displayName: "New Provider", enabled: false, supportsAPIKey: true),
            .init(provider: "openai", displayName: "OpenAI API", enabled: false),
            .init(provider: "plain", displayName: "plain", enabled: true)
        ])
        let legacy = Data(#"{"provider":"plain","displayName":"plain","enabled":true}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(SubscriptionProvider.self, from: legacy), catalog.last)
        XCTAssertThrowsError(try SubscriptionDecoder.catalog(Data(#"{"error":"unavailable"}"#.utf8)))
    }

    func testOnlyCompletedCodexRateLimitResetsBecomeBoundariesWithoutCardIdentities() throws {
        let rows = try SubscriptionDecoder.readings(Data(#"""
        [{"provider":"codex","usage":{"updatedAt":"2026-12-31T08:00:00Z","codexResetCredits":{"credits":[
          {"id":"do-not-save-this","title":"private-label","status":"redeemed","reset_type":"codex_rate_limits","redeemed_at":"2026-12-30T08:09:10.125Z"},
          {"status":"redeemed","reset_type":"codex_rate_limits","redeemed_at":"2026-12-30T08:09:10.125Z"},
          {"status":"expired","reset_type":"codex_rate_limits","redeemed_at":"2026-12-30T09:00:00Z"},
          {"status":"redeeming","reset_type":"codex_rate_limits","redeem_started_at":"2026-12-30T09:00:00Z"},
          {"status":"redeemed","reset_type":"other","redeemed_at":"2026-12-30T10:00:00Z"},
          {"status":"redeemed","reset_type":"codex_rate_limits","redeemed_at":"2027-01-01T00:00:00Z"},
          {"status":"redeemed","reset_type":"codex_rate_limits","redeemed_at":"2025-01-01T00:00:00Z"}]}},
          "resetCredits":{"available":0}},
         {"provider":"claude","usage":{"updatedAt":"2026-12-31T08:00:00Z","codexResetCredits":{"credits":[
          {"status":"redeemed","reset_type":"codex_rate_limits","redeemed_at":"2026-12-30T08:09:10.125Z"}]}}}]
        """#.utf8))
        XCTAssertEqual(rows.first?.redeemedResets, [try Date("2026-12-30T08:09:10Z", strategy: .iso8601).addingTimeInterval(0.125)])
        XCTAssertNil(rows.last?.redeemedResets)
        let encoded = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
        XCTAssertFalse(encoded.contains("do-not-save-this"))
        XCTAssertFalse(encoded.contains("private-label"))
    }

    func testDurationIsIndependentOfSlotAndResetRetainsFractionalSeconds() throws {
        let result = try decode(#"""
        {"provider":"new-plugin","rateWindowLabels":{"primary":"Weekly","secondary":"Monthly","tertiary":"Review"},
         "usage":{"updatedAt":"2026-12-30T22:09:10.500+02:00","dataConfidence":"estimated",
          "primary":{"usedPercent":0,"windowMinutes":10080,"resetsAt":"2027-01-01T00:00:00.125Z"},
          "secondary":{"usedPercent":104.5,"windowMinutes":43200},
          "tertiary":{"usedPercent":40,"title":"PR review","resetsAt":"2026-12-31T12:34:56Z"},
          "extraRateWindows":[{"id":"slow","title":"Burst","window":{"usedPercent":70,"nextRegenPercent":2.5,"windowMinutes":60}}]}}
        """#)
        let row = try XCTUnwrap(result.first)
        XCTAssertNil(row.accountKey)
        XCTAssertTrue(row.isEstimated)
        XCTAssertFalse(row.isStale)
        XCTAssertEqual(row.updatedAt, try Date("2026-12-30T20:09:10Z", strategy: .iso8601).addingTimeInterval(0.5))
        XCTAssertEqual(row.windows.map(\.title), ["Weekly", "Monthly", "PR review", "Burst"])
        XCTAssertEqual(row.windows.map(\.windowMinutes), [10080, 43200, nil, 60])
        XCTAssertEqual(row.windows.map(\.usedPercent), [0, 104.5, 40, 70])
        XCTAssertEqual(row.windows.map(\.isRolling), [false, false, false, true])
        XCTAssertEqual(row.windows.first?.resetsAt, try Date("2027-01-01T00:00:00Z", strategy: .iso8601).addingTimeInterval(0.125))
        XCTAssertEqual(try JSONDecoder().decode(SubscriptionReading.self, from: JSONEncoder().encode(row)), row)
    }

    func testWindsurfDatedQuotasSupportWeeklyPaceWithoutTimingLegacyCounters() throws {
        let rows = try decode(#"""
        [{"provider":"windsurf","rateWindowLabels":{"primary":"Daily","secondary":"Weekly"},
          "usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":19,"resetsAt":"2027-01-05T12:00:00Z"},
           "secondary":{"usedPercent":85,"windowMinutes":null,"resetsAt":"2027-01-09T00:00:00Z"}}},
         {"provider":"windsurf","rateWindowLabels":{"primary":"Daily","secondary":"Weekly"},
          "usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":19,"resetDescription":"19 / 100 messages"},
           "secondary":{"usedPercent":85,"resetDescription":"85 / 100 flow actions"}}},
         {"provider":"windsurf","rateWindowLabels":{"primary":"Credits","secondary":"Weekly"},
          "usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":30,"resetsAt":"2027-01-05T12:00:00Z"},
           "secondary":{"usedPercent":60,"windowMinutes":300,"resetsAt":"2027-01-05T03:00:00Z"}}}]
        """#)
        let current = rows[0]
        XCTAssertEqual(current.windows.map(\.windowMinutes), [1_440, 10_080])
        XCTAssertEqual(current.featured?.id, "secondary")
        XCTAssertEqual(current.comparisonWeek(for: current.windows.first), current.windows.last)
        XCTAssertEqual(current.rankedRisks(at: current.updatedAt).map(\.id), ["secondary"])
        XCTAssertEqual(rows[1].windows.map(\.windowMinutes), [nil, nil])
        XCTAssertTrue(rows[1].rankedRisks(at: rows[1].updatedAt).isEmpty)
        XCTAssertEqual(rows[2].windows.map(\.windowMinutes), [nil, 300])
    }

    func testMonthlySentinelsUseTheGregorianMonthBeforeTheProviderResetInUTC() throws {
        // CodexBar's ProviderPaceCapability subtracts one calendar month from the actual reset.
        let rows = try decode(#"""
        [{"provider":"claude","usage":{"updatedAt":"2027-02-15T00:00:00Z","extraRateWindows":[
          {"id":"claude-extra-usage","title":"Extra usage","window":{"usedPercent":50,"windowMinutes":43200,
            "resetsAt":"2027-02-28T19:00:00-05:00"}}]}},
         {"provider":"copilot","usage":{"updatedAt":"2028-02-15T12:00:00Z",
          "primary":{"usedPercent":50,"resetsAt":"2028-03-01T00:00:00Z"}}},
         {"provider":"kiro","usage":{"updatedAt":"2027-03-16T12:00:00Z",
          "primary":{"usedPercent":50,"windowMinutes":43200,"resetsAt":"2027-04-01T00:00:00Z"}}}]
        """#)
        XCTAssertEqual(rows.flatMap(\.windows).map(\.windowMinutes), [28 * 1440, 29 * 1440, 31 * 1440])
        let starts = ["2027-02-01T00:00:00Z", "2028-02-01T00:00:00Z", "2027-03-01T00:00:00Z"]
        for (row, start) in zip(rows, starts) {
            let lane = try XCTUnwrap(row.windows.first)
            let interval = try XCTUnwrap(lane.interval(covering: row.updatedAt))
            XCTAssertEqual(interval.start, try Date(start, strategy: .iso8601))
            XCTAssertEqual(interval.end, lane.resetsAt)
            XCTAssertEqual(SubscriptionPace(lane, reading: row, now: row.updatedAt)?.elapsedPercent, 50)
        }
    }

    func testBedrockMonthlyBudgetUsesTheReportedLocalCalendarBoundaryOnly() throws {
        let sampled = try Date.ISO8601FormatStyle().parse("2027-03-06T12:00:00Z")
        let month = try XCTUnwrap(Calendar.current.dateInterval(of: .month, for: sampled))
        let rows = try decode(#"""
        [{"provider":"bedrock","usage":{"updatedAt":"\#(sampled.ISO8601Format())",
           "primary":{"usedPercent":85,"resetDescription":"Monthly budget","resetsAt":"\#(month.end.ISO8601Format())"},
           "providerCost":{"used":85,"limit":100,"period":"Monthly","currencyCode":"USD"}}},
         {"provider":"bedrock","usage":{"updatedAt":"\#(sampled.ISO8601Format())",
           "primary":{"usedPercent":85,"resetDescription":"Monthly budget",
                      "resetsAt":"\#(month.end.addingTimeInterval(-60).ISO8601Format())"}}},
         {"provider":"bedrock","usage":{"updatedAt":"\#(sampled.ISO8601Format())",
           "providerCost":{"used":85,"limit":0,"period":"Monthly","currencyCode":"USD"}}}]
        """#)
        XCTAssertEqual(rows[0].windows.first?.interval(covering: sampled), month)
        XCTAssertEqual(rows[0].metrics.first?.label, "subscription.metric.budget")
        XCTAssertNil(rows[1].windows.first?.windowMinutes)
        XCTAssertTrue(rows[2].windows.isEmpty)
        XCTAssertEqual(rows[2].metrics.first?.label, "subscription.metric.spend")
    }

    func testLiteralThirtyDayDurationsAndMissingResetsStayDistinctFromCalendarMonths() throws {
        let rows = try decode(#"""
        [{"provider":"codex","usage":{"updatedAt":"2027-02-15T00:00:00Z",
          "primary":{"usedPercent":20,"windowMinutes":43200,"resetsAt":"2027-03-01T00:00:00Z"}}},
         {"provider":"copilot","usage":{"updatedAt":"2027-02-15T00:00:00Z",
          "primary":{"usedPercent":20,"windowMinutes":43200,"resetsAt":"2027-03-01T00:00:00Z"},
          "secondary":{"usedPercent":25,"windowMinutes":null}}},
         {"provider":"notion","usage":{"updatedAt":"2027-02-15T00:00:00Z",
          "primary":{"title":"Standard","usedPercent":20,"windowMinutes":43200,"resetsAt":"2027-03-01T00:00:00Z"},
          "secondary":{"title":"Select","usedPercent":10,"windowMinutes":43200,"resetsAt":"2027-03-01T00:00:00Z"}}},
         {"provider":"zai","usage":{"updatedAt":"2027-02-15T00:00:00Z",
          "primary":{"usedPercent":20,"windowMinutes":43200,"resetsAt":"2027-03-01T00:00:00Z"},
          "extraRateWindows":[{"id":"zai-mcp","title":"MCP","window":{"usedPercent":30,"windowMinutes":43200,
            "resetDescription":"MCP","resetsAt":"2027-03-01T00:00:00Z"}}]}},
         {"provider":"ollama","usage":{"updatedAt":"2027-02-15T00:00:00Z",
          "primary":{"usedPercent":20,"windowMinutes":43200}}}]
        """#)
        XCTAssertEqual(rows.flatMap(\.windows).map(\.windowMinutes),
                       [43_200, 43_200, nil, 43_200, 43_200, 43_200, 40_320, 43_200])
        let undated = try XCTUnwrap(rows.last)
        XCTAssertNil(undated.windows.first?.interval(covering: undated.updatedAt))
    }

    func testAmpHourlyReplenishmentAndDailyResetHaveDifferentPacingSemantics() throws {
        // Amp Free can be the only window or accompany a paid plan. Its daily override
        // resets at 20:00 New York time, while the replenishment date means fully recovered.
        let rows = try decode(#"""
        [{"provider":"amp","usage":{"updatedAt":"2027-01-30T13:00:00Z","identity":{"loginMethod":"Amp Free"},
           "primary":{"usedPercent":25,"windowMinutes":1440,"resetsAt":"2027-01-30T19:00:00Z"}}},
         {"provider":"amp","usage":{"updatedAt":"2027-01-30T13:00:00Z","loginMethod":"Amp Free",
           "primary":{"usedPercent":75,"windowMinutes":1440,"resetDescription":"resets daily","resetsAt":"2027-01-31T01:00:00Z"}}},
         {"provider":"amp","usage":{"updatedAt":"2027-01-30T13:00:00Z","identity":{"loginMethod":"Tier I"},
           "primary":{"usedPercent":55,"windowMinutes":44640,"resetsAt":"2027-02-01T00:00:00Z"},
           "extraRateWindows":[{"id":"amp-free","title":"Amp Free","window":{"usedPercent":25,"windowMinutes":1440,
             "resetsAt":"2027-01-30T19:00:00Z"}}]}},
         {"provider":"amp","usage":{"updatedAt":"2027-01-30T13:00:00Z","identity":{"loginMethod":"Tier I"},
           "extraRateWindows":[{"id":"amp-free","title":"Amp Free","window":{"usedPercent":75,"windowMinutes":1440,
             "resetDescription":"resets daily","resetsAt":"2027-01-31T01:00:00Z"}}]}}]
        """#)
        XCTAssertEqual(rows.flatMap(\.windows).map(\.isRolling), [true, false, false, true, false])
        let hourly = try XCTUnwrap(rows.first)
        let recovering = try XCTUnwrap(hourly.windows.first)
        XCTAssertEqual(recovering.resetsAt, hourly.updatedAt.addingTimeInterval(6 * 3600))
        XCTAssertNil(SubscriptionPace(recovering, reading: hourly, now: hourly.updatedAt))
        let daily = try XCTUnwrap(rows.last)
        let fixed = try XCTUnwrap(daily.windows.first)
        let pace = try XCTUnwrap(SubscriptionPace(fixed, reading: daily, now: daily.updatedAt))
        XCTAssertEqual(pace.elapsedPercent, 50)
        XCTAssertEqual(pace.nextDayPercent, 25)
    }

    func testSyntheticUsesTheMatchingCreditRefillOnlyForItsWeeklyPool() throws {
        let rows = try decode(#"""
        [{"provider":"synthetic","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "secondary":{"usedPercent":85,"windowMinutes":10080,"resetsAt":"2027-01-09T00:00:00Z"},
           "tertiary":{"usedPercent":80,"windowMinutes":60,"resetsAt":"2027-01-05T00:30:00Z"},
           "providerCost":{"used":30.6,"limit":36,"currencyCode":"USD","period":"Weekly",
                           "resetsAt":"2027-01-09T00:00:00Z","nextRegenAmount":0.72}}},
         {"provider":"synthetic","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "secondary":{"usedPercent":2,"resetsAt":"2027-01-05T01:00:00Z"},
           "providerCost":{"used":0.7,"limit":36,"currencyCode":"USD","period":"Weekly",
                           "resetsAt":"2027-01-05T01:00:00Z","nextRegenAmount":0.72}}},
         {"provider":"synthetic","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "secondary":{"usedPercent":85,"windowMinutes":10080,"resetsAt":"2027-01-09T00:00:00Z"},
           "providerCost":{"used":1,"limit":36,"currencyCode":"USD","period":"Weekly",
                           "resetsAt":"2027-01-05T01:00:00Z","nextRegenAmount":0.72}}}]
        """#)
        XCTAssertEqual(rows[0].windows.map(\.isRolling), [true, false])
        XCTAssertEqual(rows[0].rankedRisks(at: rows[0].updatedAt).map(\.id), ["tertiary"])
        XCTAssertNil(rows[0].comparisonWeek(for: rows[0].windows.first))
        XCTAssertEqual(rows[1].windows.map(\.isRolling), [true])
        XCTAssertNil(rows[1].windows.first?.windowMinutes)
        XCTAssertEqual(rows[2].windows.map(\.isRolling), [false])
    }

    func testKimiMissingCountsAreDistinctFromAnUnusedMeasuredWeek() throws {
        let rows = try decode(#"""
        [{"provider":"kimi","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":0,"resetDescription":"0/100 requests"},
           "extraRateWindows":[{"id":"kimi-code-7d","title":"Code 7-day",
                                "window":{"usedPercent":20,"windowMinutes":10080}}]}},
         {"provider":"kimi","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":0,"windowMinutes":10080,"resetDescription":"0/100 requests"},
           "secondary":{"usedPercent":25,"resetDescription":"Rate: 25/100"}}}]
        """#)
        XCTAssertEqual(rows[0].windows.map(\.usedPercent), [20])
        XCTAssertEqual(rows[1].windows.map(\.usedPercent), [0, 25])
    }

    func testOnlyACurrentMeasuredKimiMonthlyLimitBlocksWeeklyPace() throws {
        let input = #"""
        {"provider":"kimi","usage":{"updatedAt":"2027-02-14T00:00:00Z",
         "primary":{"usedPercent":85,"windowMinutes":10080,"resetsAt":"2027-02-18T00:00:00Z"},
         "extraRateWindows":[{"id":"kimi-monthly","title":"Total usage","usageKnown":true,
             "window":{"usedPercent":100,"windowMinutes":43200,"resetsAt":"2027-03-01T00:00:00Z"}}]}}
        """#
        let current = try XCTUnwrap(decode(input).first)
        let block = try XCTUnwrap(current.blockingMonthlyQuota(at: current.updatedAt))
        XCTAssertEqual(block.windowMinutes, 28 * 1_440)
        XCTAssertEqual(current.featured, block)
        XCTAssertEqual(current.rankedRisks(at: current.updatedAt), [block])
        XCTAssertNil(SubscriptionPace(current.windows[0], reading: current, now: current.updatedAt))
        XCTAssertNil(current.blockingMonthlyQuota(at: try XCTUnwrap(block.resetsAt)))
        for (before, after) in [("2027-03-01", "2027-02-01"), ("true", "false"), ("kimi-monthly", "other"),
                                (#""usedPercent":100"#, #""usedPercent":50"#)] {
            let other = try XCTUnwrap(decode(input.replacingOccurrences(of: before, with: after)).first)
            XCTAssertNil(other.blockingMonthlyQuota(at: other.updatedAt))
            XCTAssertEqual(other.featured?.id, "primary")
            XCTAssertEqual(other.rankedRisks(at: other.updatedAt).first?.id, "primary")
        }
    }

    func testUnavailableAndMalformedReadingsStaySeparateFromMeasuredZero() throws {
        let result = try decode(#"""
        [null, {"provider":"failed","error":{"message":"private detail"}},
         {"provider":"no-data","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":null}},
         {"provider":"undated","usage":{"primary":{"usedPercent":1}},"credits":{"updatedAt":"2026-12-31T00:00:00Z"}},
         {"provider":"claude","ageSeconds":80,"usage":{"updatedAt":"2026-12-31T01:02:03Z",
           "primary":{"usedPercent":0,"windowMinutes":300,"isSyntheticPlaceholder":true},
           "secondary":{"usedPercent":0,"windowMinutes":10080},"tertiary":{"usedPercent":true},
           "extraRateWindows":[null,{"id":"unnamed"},{"id":"negative","window":{"usedPercent":-1}},
             {"id":"reset-only","usageKnown":false,"window":{"usedPercent":100,"resetsAt":"2027-01-01T00:00:00Z"}},
             {"id":"blocked","isBlockedByWeeklyLimit":true,"window":{"usedPercent":100}},
             {"id":"rolling","title":"Rolling allowance","window":{"usedPercent":65,"windowMinutes":0}},
             {"id":"rolling","title":"Duplicate","window":{"usedPercent":0}}]}}]
        """#)
        XCTAssertEqual(result.map(\.provider), ["no-data", "claude"])
        XCTAssertEqual(result.first?.windows, [])
        XCTAssertEqual(result.first?.metrics, [])
        let row = try XCTUnwrap(result.last)
        XCTAssertTrue(row.isStale)
        XCTAssertFalse(row.isEstimated)
        XCTAssertEqual(row.windows.map(\.usedPercent), [0, nil, 65])
        XCTAssertEqual(row.windows.first?.id, "secondary")
        XCTAssertEqual(row.windows.last?.isRolling, true)
        XCTAssertNil(row.windows.last?.windowMinutes)
        XCTAssertThrowsError(try decode("Not JSON"))
        XCTAssertThrowsError(try decode("{}"))
        XCTAssertEqual(try decode("[]"), [])
    }

    func testSuccessfulStatusOnlyAdaptersDoNotBecomeZeroPercentAllowances() throws {
        let rows = try decode(#"""
        [{"provider":"pi","source":"local","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":null,
             "secondary":null,"tertiary":null,"dataConfidence":"estimated"}},
         {"provider":"vertexai","usage":{"updatedAt":"2026-12-31T00:00:00Z","identity":
             {"providerID":"vertexai","loginMethod":"gcloud","accountEmail":"an@example.invalid","accountOrganization":"private-project"}}},
         {"provider":"azureopenai","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":
             {"usedPercent":0,"resetDescription":"Deployment: private-deployment · Model: private-model"}}},
         {"provider":"doubao","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":
             {"usedPercent":0,"resetDescription":"No usage data","resetsAt":"2027-01-01T00:00:00Z"}}},
         {"provider":"augment","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":0}}},
         {"provider":"cursor","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":0}}},
         {"provider":"antigravity","usage":{"updatedAt":"2026-12-31T00:00:00Z","extraRateWindows":[
             {"id":"antigravity-offline-conversations","title":"Offline · 42 conversations","usageKnown":false,"window":{"usedPercent":0}}]}},
         {"provider":"vertexai","usage":{"updatedAt":"2026-12-31T00:00:00Z"},"error":{"message":"private diagnostics"}}]
        """#)
        XCTAssertEqual(rows.map(\.provider), ["pi", "vertexai", "azureopenai", "doubao", "augment", "cursor", "antigravity"])
        XCTAssertTrue(rows.allSatisfy { $0.windows.isEmpty && $0.metrics.isEmpty })
        XCTAssertEqual(rows.compactMap(\.accountKey).count, 1)
        XCTAssertEqual(rows.filter(\.isEstimated).map(\.provider), ["pi"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("private"))
    }

    func testCountersAndMemoryAreMetricsEvenWhenReportedInRateWindowSlots() throws {
        let rows = try decode(#"""
        [{"provider":"coderabbit","usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "identity":{"accountID":"private-user","accountOrganization":"private-org"},
          "details":[{"title":"Billing","rows":[{"label":"Reviews","value":"25"},
          {"label":"Usage billing","value":"Enabled"},{"label":"Period resets","value":"tomorrow"}]}]}},
         {"provider":"llmman","usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "primary":{"usedPercent":50,"resetDescription":"2.0 GB of 4.0 GB"},
          "details":[{"title":"Daemon","rows":[{"label":"Loaded","value":"2 · 2.0 GB"},
          {"label":"Stored","value":"3 · 6.0 GB"},{"label":"Version","value":"1.1.0"}]},
          {"title":"Loaded models","rows":[{"label":"private-model","value":"1 GB"},{"label":"Total","value":"7 GB"}]}]}},
         {"provider":"groq","usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "primary":{"usedPercent":0,"windowMinutes":5,"resetDescription":"2.53 req/min"},
          "secondary":{"usedPercent":0,"windowMinutes":5,"resetDescription":"150 tok/min"},
          "tertiary":{"usedPercent":0,"windowMinutes":5,"resetDescription":"10.3 cache/min"}}},
         {"provider":"ibmbob","usage":{"updatedAt":"2026-12-31T00:00:00Z","identity":{"accountOrganization":"private-plan"},
          "primary":{"usedPercent":0,"windowMinutes":43200,"resetDescription":"8.25 Bobcoins used"},
          "details":[{"title":"Bobcoin usage","rows":[{"label":"Team","value":"8.25 Bobcoins used"}]}]}}]
        """#)
        XCTAssertTrue(rows.allSatisfy { $0.windows.isEmpty })
        XCTAssertEqual(rows.compactMap(\.accountKey).count, 1)
        XCTAssertEqual(rows.flatMap(\.metrics).map(\.value),
                       ["25", "2.0 GB of 4.0 GB", "2 · 2.0 GB", "3 · 6.0 GB",
                        "2.53 req/min", "150 tok/min", "10.3 cache/min", "8.25 Bobcoins used"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("private"))
    }

    func testOpenCodeRollingWindowAndRenewalDoNotCreateFixedQuotaOrFabricateUsage() throws {
        let rows = try decode(#"""
        [{"provider":"opencodego","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":12,"windowMinutes":300,"resetsAt":"2026-12-31T01:20:00Z"},
           "secondary":{"usedPercent":49,"windowMinutes":10080,"resetsAt":"2027-01-03T01:20:00Z"},
           "tertiary":{"usedPercent":78,"windowMinutes":43200,"resetsAt":"2027-01-22T01:20:00Z"},
           "extraRateWindows":[{"id":"renewal","title":"Renews","window":{"usedPercent":0,"resetsAt":"2027-01-22T01:20:00Z"}}],
           "providerCost":{"used":20,"limit":0,"currencyCode":"USD","period":"Zen balance"}}},
         {"provider":"opencode","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":80,"windowMinutes":43200},
           "providerCost":{"used":4,"limit":5,"currencyCode":"USD","period":"Monthly"}}}]
        """#)
        XCTAssertEqual(rows.flatMap(\.windows).map(\.isRolling), [true, false, false, false, false])
        XCTAssertEqual(rows.flatMap(\.windows).map(\.usedPercent), [12, 49, 78, nil, 80])
        XCTAssertEqual(rows.first?.windows.last?.title, "Renews")
        XCTAssertEqual(rows.first?.windows.last?.resetsAt, try Date("2027-01-22T01:20:00Z", strategy: .iso8601))
        XCTAssertEqual(rows.flatMap(\.metrics).map(\.label), ["subscription.metric.balance", "subscription.metric.budget"])
    }

    func testDocumentedRollingPlansKeepFixedMonthlyGrantsAndIndependentModelTiers() throws {
        let rows = try decode(#"""
        [{"provider":"commandcode","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":13,"windowMinutes":300},"secondary":{"usedPercent":40,"windowMinutes":10080},
           "tertiary":{"usedPercent":71,"windowMinutes":43200}}},
         {"provider":"zenmux","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":18,"windowMinutes":300},"secondary":{"usedPercent":70,"windowMinutes":10080}}},
         {"provider":"qwencloud","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "secondary":{"usedPercent":39,"windowMinutes":10080},
           "extraRateWindows":[{"id":"monthly","title":"Monthly","window":{"usedPercent":20,"windowMinutes":43200}}]}},
         {"provider":"alibabatokenplan","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":11,"windowMinutes":43200}}},
         {"provider":"t3chat","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":55,"windowMinutes":240},"secondary":{"usedPercent":24}}},
         {"provider":"helmcode","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":50,"windowMinutes":44640,"quotaLimit":500,"quotaUnit":"credits"},
           "extraRateWindows":[{"id":"helmcode-main","title":"Model quota","window":{"usedPercent":30,"windowMinutes":180}}]}}]
        """#)
        XCTAssertEqual(rows.map { $0.windows.map(\.isRolling) },
                       [[true, true, false], [true, true], [true, false], [false], [true, false], [false, true]])
    }

    func testEmptyCreditPoolsAreExcludedAndActualZeroMeasurementsSurvive() throws {
        let rows = try decode(#"""
        [{"provider":"perplexity","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":0,"resetDescription":"0/5000 credits"},
           "secondary":{"usedPercent":100,"resetDescription":"0/0 bonus · exp. Jan 1"},
           "tertiary":{"usedPercent":100,"resetDescription":"0/0 credits"},
           "extraRateWindows":[{"id":"org-credits","title":"Organization","window":{"usedPercent":100,"resetDescription":"0/0 credits"}}]}},
         {"provider":"elevenlabs","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":0,"resetDescription":"0 / 0 credits","resetsAt":"2027-01-01T00:00:00Z"},
           "extraRateWindows":[{"id":"voice-slots","title":"Voice slots","window":{"usedPercent":50,"resetDescription":"1 / 2"}}]}},
         {"provider":"openai","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":100,"resetDescription":"$0.00 available"},
           "providerCost":{"used":0,"limit":0,"balance":0,"period":"API credits","currencyCode":"USD"}}},
         {"provider":"cursor","usage":{"updatedAt":"2026-12-31T00:00:00Z","identity":{"providerID":"cursor"},
           "primary":{"usedPercent":0}}}]
        """#)
        XCTAssertEqual(rows.map { $0.windows.count }, [1, 1, 0, 1])
        XCTAssertEqual(rows.flatMap(\.windows).map(\.usedPercent), [0, 50, 0])
        XCTAssertEqual(rows.flatMap(\.metrics), [.init(label: "subscription.metric.balance", value: "$0.00")])
    }

    func testAccountAndPoolIdentitiesAreOpaqueStableAndScoped() throws {
        let common = #""updatedAt":"2026-12-31T00:00:00Z","extraRateWindows":[{"id":"private-pool-42","title":"user@example.invalid","window":{"usedPercent":15}}]"#
        let input = #"""
        [{"provider":"codex","account":"Original profile","usage":{\#(common),"identity":{"accountEmail":"USER@example.invalid","accountOrganization":"org1"}}},
         {"provider":"codex","account":"Edited profile","usage":{\#(common),"accountEmail":"user@example.invalid","accountOrganization":"org1"}},
         {"provider":"codex","usage":{\#(common),"identity":{"accountEmail":"user@example.invalid","accountOrganization":"org2"}}},
         {"provider":"claude","usage":{\#(common),"identity":{"accountEmail":"user@example.invalid","accountOrganization":"org1"}}},
         {"provider":"codex","usage":{\#(common),"identity":{"loginMethod":"Pro","accountID":"internal-private-42"}}},
         {"provider":"codex","usage":{\#(common),"identity":{"loginMethod":"Pro"}}}]
        """#
        let rows = try decode(input)
        let keys = rows.compactMap(\.accountKey)
        XCTAssertEqual(keys.count, 5)
        XCTAssertEqual(Set(keys).count, 4)
        XCTAssertEqual(keys.first, keys.dropFirst().first)
        XCTAssertTrue(keys.allSatisfy { $0.count == 64 })
        XCTAssertEqual(Set(rows.compactMap { $0.windows.first?.id }).count, 1)
        XCTAssertTrue(rows.allSatisfy { $0.windows.first?.title == nil })
        let stored = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
        for raw in ["profile", "user@", "example.invalid", "org1", "org2", "private", "Pro"] {
            XCTAssertFalse(stored.contains(raw))
        }
    }

    func testTitlesRedactLoginNamesAndDoNotTreatAnotherProvidersIdentityAsTheOwner() throws {
        let rows = try decode(#"""
        [{"provider":"sandbox","account":"A","rateWindowLabels":{"primary":"Weekly"},
          "usage":{"updatedAt":"2026-12-31T00:00:00Z","identity":{"providerID":"different","accountID":"private42","accountOrganization":"Acme Corp"},
          "primary":{"usedPercent":5,"windowMinutes":10080,"title":"Week for Acme Corp"},
          "secondary":{"usedPercent":8,"title":"Daily"},
          "extraRateWindows":[{"id":"private42","title":"Own private42 quota","window":{"usedPercent":33}}]}}]
        """#)
        let row = try XCTUnwrap(rows.first)
        XCTAssertNil(row.accountKey)
        XCTAssertEqual(row.windows.map(\.title), ["Weekly", "Daily", nil])
        let stored = String(decoding: try JSONEncoder().encode(row), as: UTF8.self)
        XCTAssertFalse(stored.contains("private42"))
        XCTAssertFalse(stored.contains("Acme"))
    }

    func testQoderUsesTheAvailableOrganizationBalanceAndPreservesExhaustedQuotas() throws {
        let rows = try decode(#"""
        [{"provider":"qoder","rateWindowLabels":{"primary":"Credits","secondary":"Balance"},
          "usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":100,"resetsAt":"2027-02-01T00:00:00Z","resetDescription":"0 / 0 credits"},
           "secondary":{"usedPercent":24,"resetDescription":"1,200 / 5,000 credits"}}},
         {"provider":"qoder","rateWindowLabels":{"primary":"Credits","secondary":"Balance"},
          "usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":100,"resetDescription":"0 / 0 额度"},
           "secondary":{"usedPercent":100}}},
         {"provider":"qoder","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":25,"resetDescription":"125.25 / 501 额度"}}}]
        """#)
        XCTAssertEqual(rows[0].windows.map(\.usedPercent), [100, 24])
        XCTAssertNotNil(rows[0].windows.first?.resetsAt)
        XCTAssertEqual(rows[0].featured?.id, "secondary")
        XCTAssertEqual(rows[0].metrics, [.init(label: "subscription.metric.budget", value: "1,200 credits / 5,000 credits")])
        XCTAssertEqual(rows[1].windows.map(\.usedPercent), [100, 100])
        XCTAssertTrue(rows[1].metrics.isEmpty)
        XCTAssertEqual(rows[2].metrics, [.init(label: "subscription.metric.budget", value: "125.25 credits / 501 credits")])
    }

    func testRaycastCreditCaptionReportsRemainingInsteadOfUsedAndKeepsUnmeteredRows() throws {
        let rows = try decode(#"""
        [{"provider":"raycast","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":32.654,"resetDescription":"336.73 / 500 credits left"}}},
         {"provider":"raycast","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "details":[{"title":"Credits","rows":[{"label":"Left","value":"0"},{"label":"Total","value":"0"}]}]}},
         {"provider":"raycast","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":32,"resetDescription":"336 / 500 credits left · private@example.invalid"}}},
         {"provider":"qoder","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "primary":{"usedPercent":45,"resetDescription":"1,2 / 1,000 private@example.invalid"}}}]
        """#)
        XCTAssertEqual(rows[0].featured?.usedPercent, 32.654)
        XCTAssertEqual(rows[0].metrics, [
            .init(label: "subscription.metric.credits", value: "336.73"),
            .init(label: "subscription.metric.allowance", value: "500 credits")
        ])
        XCTAssertTrue(rows[1].windows.isEmpty)
        XCTAssertEqual(rows[1].metrics.map(\.value), ["0", "0"])
        XCTAssertTrue(rows[2].metrics.isEmpty)
        XCTAssertTrue(rows[3].metrics.isEmpty)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("private"))
    }

    func testBalanceOnlyProvidersDoNotGainFakeQuotaOrSpend() throws {
        let rows = try decode(#"""
        [{"provider":"deepseek","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":0,"resetDescription":"¥42.08 (Paid: ¥40.00 / Granted: ¥2.08)"}}},
         {"provider":"deepseek","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":100,"resetDescription":"$0.00 — add credits at platform.deepseek.com"}}},
         {"provider":"deepseek","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":100,"resetDescription":"Balance unavailable for API calls"}}},
         {"provider":"grok","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":{"used":0,"limit":0,"balance":14.46,"currencyCode":"USD"}}},
         {"provider":"xai","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":{"used":24,"limit":0,"currencyCode":"EUR","period":"Prepaid credits"}}}]
        """#)
        XCTAssertEqual(rows.map(\.provider), ["deepseek", "deepseek", "deepseek", "grok", "xai"])
        XCTAssertTrue(rows[2].metrics.isEmpty)
        XCTAssertTrue(rows.allSatisfy { $0.windows.isEmpty })
        XCTAssertEqual(rows.flatMap(\.metrics).map(\.value), ["¥42.08", "$0.00", "$14.46", "24.00 EUR"])
        XCTAssertTrue(rows.flatMap(\.metrics).allSatisfy { $0.label == "subscription.metric.balance" })
    }

    func testOpenRouterSpendingCapDoesNotReplaceWalletBalanceOrDateCumulativeUsage() throws {
        let rows = try decode(#"""
        [{"provider":"openrouter","rateWindowLabels":{"primary":"Credits"},"usage":{
           "updatedAt":"2027-01-05T00:00:00Z","primary":{"usedPercent":25},
           "details":[{"title":"Credits","rows":[{"label":"Remaining","value":"$1.90"}]},
             {"title":"API key","rows":[
              {"label":"API key limit","value":"$20.00","secondaryValue":"Spending cap, not balance"},
              {"label":"API key remaining","value":"$15.00"},
              {"label":"API key used","value":"$51.50"},
              {"label":"Reset window","value":"weekly"}]}]}},
         {"provider":"openrouter","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "providerCost":{"used":5,"limit":0,"balance":1.9,"currencyCode":"USD","period":"This month (API key)"},
           "details":[{"title":"Credits","rows":[{"label":"Remaining","value":"$1.90"}]},
             {"title":"API key","rows":[{"label":"API key limit","value":"No limit configured"}]}]}}]
        """#)
        XCTAssertEqual(rows[0].metrics, [
            .init(label: "subscription.metric.keyLimit", value: "$20.00", period: "Weekly"),
            .init(label: "subscription.metric.keyRemaining", value: "$15.00", period: "Weekly"),
            .init(label: "subscription.metric.keyUsed", value: "$51.50"),
            .init(label: "subscription.metric.balance", value: "$1.90")
        ])
        XCTAssertEqual(rows[0].featured?.windowMinutes, 10_080)
        XCTAssertNil(rows[0].featured?.resetsAt)
        XCTAssertNil(rows[0].comparisonWeek(for: rows[0].featured))
        XCTAssertTrue(rows[0].rankedRisks(at: rows[0].updatedAt).isEmpty)
        XCTAssertTrue(rows[1].windows.isEmpty)
        XCTAssertEqual(rows[1].metrics.map(\.value), ["$1.90", "$5.00"])
    }

    func testOpenRouterRespectsExplicitDurationsAndDoesNotInventCalendarBoundaries() throws {
        for (cadence, expected) in [("daily", 1_440), ("monthly", nil)] {
            let rows = try decode(#"""
            [{"provider":"openrouter","usage":{"updatedAt":"2027-01-05T00:00:00Z","primary":{"usedPercent":20},
               "details":[{"title":"API key","rows":[{"label":"Reset window","value":"\#(cadence)"}]}]}},
             {"provider":"openrouter","usage":{"updatedAt":"2027-01-05T00:00:00Z",
               "primary":{"usedPercent":25,"windowMinutes":300},
               "details":[{"title":"API key","rows":[{"label":"Reset window","value":"\#(cadence)"}]}]}}]
            """#)
            XCTAssertEqual(rows[0].featured?.windowMinutes, expected)
            XCTAssertEqual(rows[0].featured?.title?.lowercased(), cadence)
            XCTAssertNil(rows[0].featured?.resetsAt)
            XCTAssertEqual(rows[1].featured?.windowMinutes, 300)
        }
    }

    func testOpenRouterKeyRowsOnlyAcceptTheKnownSectionAndExactAmounts() throws {
        let rows = try decode(#"""
        [{"provider":"openrouter","usage":{"updatedAt":"2027-01-05T00:00:00Z","primary":{"usedPercent":15},
          "details":[{"title":"API key","rows":[
            {"label":"API key limit","value":"Unavailable right now","secondaryValue":"private diagnostic"},
            {"label":"API key remaining","value":"$15.00 private"},
            {"label":"API key used","value":"123456789"},
            {"label":"Reset window","value":"private@example.invalid"},
            {"label":"API key","value":"$100.00"}]},
            {"title":"Account","rows":[{"label":"API key limit","value":"$30.00"}]}]}},
         {"provider":"another","usage":{"updatedAt":"2027-01-05T00:00:00Z",
           "details":[{"title":"API key","rows":[{"label":"API key limit","value":"$20.00"}]}]}}]
        """#)
        XCTAssertTrue(rows.allSatisfy { $0.metrics.isEmpty })
        XCTAssertNil(rows[0].featured?.windowMinutes)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("private"))
    }

    func testSiliconFlowKeepsTheCurrencyPrefixOnChineseWalletBalances() throws {
        let rows = try decode(#"""
        [{"provider":"siliconflow","usage":{"updatedAt":"2027-01-05T00:00:00Z","details":[
          {"title":"Balance","rows":[{"label":"Balance","value":"CN¥27.35"},
            {"label":"Purchased","value":"CN¥25.35"},{"label":"Bonus","value":"CN¥2.00"},
            {"label":"Balance","value":"CN¥27.35 private"}]}]}},
         {"provider":"siliconflow","usage":{"updatedAt":"2027-01-05T00:00:00Z","details":[
          {"title":"Balance","rows":[{"label":"Balance","value":"-$1.00"}]}]}}]
        """#)
        XCTAssertTrue(rows.allSatisfy { $0.windows.isEmpty })
        XCTAssertEqual(rows.flatMap(\.metrics).map(\.value), ["CN¥27.35", "CN¥25.35", "CN¥2.00", "-$1.00"])
    }

    func testProviderAdaptersExtractAmountsWithoutRetainingPrivateCaptions() throws {
        let rows = try decode(#"""
        [{"provider":"moonshot","usage":{"updatedAt":"2026-12-31T00:00:00Z","identity":{"loginMethod":"Balance: CN¥95.00 · ¥5.00 in deficit"}}},
         {"provider":"deepinfra","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":100,"resetDescription":"Suspended: private reason · $5.00 owed · $15.75 spent this month"}}},
         {"provider":"venice","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":0,"resetDescription":"DIEM 22.50 remaining"}}},
         {"provider":"venice","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":25,"resetDescription":"DIEM 75.00 / 100.00 epoch allocation"}}},
         {"provider":"llmproxy","usage":{"updatedAt":"2026-12-31T00:00:00Z","secondary":{"usedPercent":0,"resetDescription":"40 requests"},
          "tertiary":{"usedPercent":0,"resetDescription":"4,500 tokens"},"extraRateWindows":[{"id":"secret-host","title":"private server","window":{"usedPercent":0}}]}},
         {"provider":"hyper","usage":{"updatedAt":"2026-12-31T00:00:00Z","details":[{"rows":[{"label":"Balance","value":"8.5 HC"}]}]}},
         {"provider":"lumo","usage":{"updatedAt":"2026-12-31T00:00:00Z","details":[{"rows":[{"label":"Balance","value":"1 credit"}]}]}}]
        """#)
        XCTAssertEqual(rows.flatMap(\.windows).map(\.usedPercent), [25])
        XCTAssertEqual(rows.flatMap(\.metrics).map(\.value),
                       ["¥95.00", "−$5.00", "$15.75", "DIEM 22.50 remaining", "40 requests", "4,500 tokens", "8.5 HC", "1 credit"])
        let stored = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
        XCTAssertFalse(stored.contains("private"))
        XCTAssertFalse(stored.contains("deficit"))
    }

    func testRollingRecoveryAndBillingProgressAreNotFixedQuotaResets() throws {
        let rows = try decode(#"""
        [{"provider":"chutes","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"windowMinutes":240,"usedPercent":22,"resetsAt":"2026-12-31T02:00:00Z"}}},
         {"provider":"notion","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"windowMinutes":10080,"usedPercent":46},"secondary":{"windowMinutes":43200,"usedPercent":67}}},
         {"provider":"notion","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"title":"Auto","windowMinutes":44640,"usedPercent":33}}},
         {"provider":"zed","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":0,"resetDescription":"Unlimited"},
          "secondary":{"usedPercent":83,"resetsAt":"2027-01-05T01:02:03Z","resetDescription":"Cycle ends in 5d 1h"}}}]
        """#)
        XCTAssertEqual(rows.flatMap(\.windows).map(\.isRolling), [true, true, false, false, false])
        XCTAssertEqual(rows.flatMap(\.windows).map(\.usedPercent), [22, 46, 67, 33, nil])
        XCTAssertEqual(rows.last?.windows.first?.resetsAt, try Date("2027-01-05T01:02:03Z", strategy: .iso8601))
    }

    func testCapsAndCreditBalancesPreserveUnitsAndUnavailableReads() throws {
        let rows = try decode(#"""
        [{"provider":"openai","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":{"used":0,"limit":0,"currencyCode":"USD","period":"This month"}}},
         {"provider":"claude","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":{"used":12.25,"limit":100,"currencyCode":"USD"}}},
         {"provider":"codex","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":{"used":0,"limit":0,"currencyCode":"Credits"}},
          "credits":{"remaining":0,"balanceReadSucceeded":false,"codexCreditLimit":{"remaining":2.5},"codexMonthlyCreditsUsed":0}},
         {"provider":"codex","credits":{"updatedAt":"2026-12-31T00:00:00Z","remaining":0,"balanceReadSucceeded":false}},
         {"provider":"codex","credits":{"updatedAt":"2026-12-31T00:00:00Z","remaining":0,"balanceReadSucceeded":true,"balanceIsWorkspace":true,"codexCreditLimit":{"remaining":50}}}]
        """#)
        XCTAssertEqual(rows.map(\.provider), ["openai", "claude", "codex", "codex"])
        XCTAssertEqual(rows.flatMap(\.metrics), [
            .init(label: "subscription.metric.spend", value: "$0.00", period: "This month"),
            .init(label: "subscription.metric.budget", value: "$12.25 / $100.00"),
            .init(label: "subscription.metric.credits", value: "2.5"),
            .init(label: "subscription.metric.monthlyCredits", value: "0"),
            .init(label: "subscription.metric.credits", value: "0")
        ])
    }

    func testStandaloneCodexCapAndHiddenWorkspaceBalanceNeverBecomeZeroSpend() throws {
        let rows = try decode(#"""
        [{"provider":"codex","credits":{"updatedAt":"2026-12-31T00:00:00Z","remaining":0,
           "balanceReadSucceeded":false,"codexCreditLimit":{"title":"Monthly credit limit","used":15,"limit":50,"remaining":35}}},
         {"provider":"codex","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":
           {"used":0,"limit":0,"balance":0,"balanceIsUnavailable":true,"currencyCode":"Credits"}},
          "credits":{"remaining":0,"balanceReadSucceeded":false,"creditsAvailable":true}}]
        """#)
        XCTAssertEqual(rows.first?.metrics, [
            .init(label: "subscription.metric.budget", value: "15 credits / 50 credits", period: "Monthly credit limit"),
            .init(label: "subscription.metric.credits", value: "35")
        ])
        XCTAssertEqual(rows.last?.metrics, [])
    }

    func testCostPeriodCarriesOnlyExplicitReportingPeriodsAndDecodesOlderMetrics() throws {
        let rows = try decode(#"""
        [{"provider":"aixy","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":{"used":0.5,"currencyCode":"USD","period":"Last 7 days · attributed"}}},
         {"provider":"zed","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":{"used":1,"limit":3,"currencyCode":"USD","period":"Current billing period"}}},
         {"provider":"typesafe","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":{"used":24,"currencyCode":"USD","period":"Owner: private-42"}}},
         {"provider":"claudeplatform","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":{"used":5,"balance":5,"currencyCode":"USD","period":"Prepaid credits"},
          "details":[{"rows":[{"label":"Balance","value":"$5.00"}]}]}}]
        """#)
        XCTAssertEqual(rows.flatMap(\.metrics).map(\.period), ["Last 7 days · attributed", "Current billing period", nil, nil])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("private-42"))
        let legacy = Data(#"{"label":"subscription.metric.spend","value":"$1.00"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SubscriptionMetric.self, from: legacy).period)
    }

    func testProviderBalancesSharedBudgetAndResetCreditsKeepSeparateUnits() throws {
        let rows = try decode(#"""
        [{"provider":"cursor","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":
           {"used":12.5,"limit":30,"personalUsed":2.25,"period":"Monthly","currencyCode":"USD"}}},
         {"provider":"minimax","usage":{"updatedAt":"2026-12-31T00:00:00Z","primary":{"usedPercent":0},
           "providerCost":{"used":5.625,"limit":0,"currencyCode":"Points","period":"MiniMax points balance"}}},
         {"provider":"codex","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":
           {"used":8,"limit":10,"balance":3,"currencyCode":"Credits","period":"Monthly"}},
          "credits":{"remaining":3,"balanceReadSucceeded":true},"resetCredits":{"available":2}},
         {"provider":"factory","usage":{"updatedAt":"2026-12-31T00:00:00Z","providerCost":
           {"used":23,"limit":0,"currencyCode":"USD","period":"Extra usage balance"}}}]
        """#)
        XCTAssertTrue(rows.allSatisfy { $0.windows.isEmpty })
        XCTAssertEqual(rows.flatMap(\.metrics), [
            .init(label: "subscription.metric.budget", value: "$12.50 / $30.00", period: "Monthly"),
            .init(label: "subscription.metric.personal", value: "$2.25", period: "Monthly"),
            .init(label: "subscription.metric.balance", value: "5.625 points"),
            .init(label: "subscription.metric.balance", value: "3 credits"),
            .init(label: "subscription.metric.budget", value: "8 credits / 10 credits", period: "Monthly"),
            .init(label: "subscription.metric.resets", value: "2"),
            .init(label: "subscription.metric.balance", value: "$23.00")
        ])
    }

    func testNativeAPIHistoriesReportAggregatesWithoutRetainingPrivateModelsOrProjects() throws {
        let rows = try decode(#"""
        [{"provider":"openai","usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "providerCost":{"used":0.0021,"limit":0,"currencyCode":"USD","period":"Last 7 days"},
          "openAIAPIUsage":{"projectID":"private-project","historyDays":7,"daily":[
            {"totalTokens":100,"requests":2,"models":[{"name":"private-model"}]},
            {"totalTokens":200,"requests":3,"lineItems":[{"name":"private-project"}]}]}}},
         {"provider":"mistral","usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "mistralUsage":{"totalCost":4.5,"currency":"EUR","totalInputTokens":1234,"totalOutputTokens":40,
           "totalCachedTokens":61,"credits":{"walletAmount":10,"creditNotesAmount":2,"ongoingUsageBalance":3.5,"currency":"EUR"}}}},
         {"provider":"openai","usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "openAIAPIUsage":{"historyDays":7,"daily":[{"totalTokens":5,"requests":true},{"requests":5}]}}},
         {"provider":"mistral","usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "mistralUsage":{"totalCost":10,"currency":"XXX","totalInputTokens":9223372036854775807,
          "totalOutputTokens":40,"totalCachedTokens":1}}}]
        """#)
        XCTAssertEqual(rows.map { $0.metrics.count }, [3, 3, 0, 0])
        XCTAssertEqual(rows.flatMap(\.metrics), [
            .init(label: "subscription.metric.spend", value: "$0.0021", period: "Last 7 days"),
            .init(label: "subscription.metric.tokens", value: "300", period: "Last 7 days"),
            .init(label: "subscription.metric.requests", value: "5", period: "Last 7 days"),
            .init(label: "subscription.metric.spend", value: "4.50 EUR", period: "This month"),
            .init(label: "subscription.metric.tokens", value: "1,335", period: "This month"),
            .init(label: "subscription.metric.balance", value: "8.50 EUR")
        ])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("private"))
    }

    func testSingleDayAPIReportUsesTheBucketContainingTheObservation() throws {
        let rows = try decode(#"""
        [{"provider":"openai","usage":{"updatedAt":"2026-12-31T00:00:00Z","openAIAPIUsage":{
         "historyDays":1,"daily":[
           {"startTime":"2026-12-30T00:00:00Z","endTime":"2026-12-31T00:00:00Z","totalTokens":100,"requests":10},
           {"startTime":"2026-12-31T00:00:00Z","endTime":"2027-01-01T00:00:00Z","totalTokens":200,"requests":20},
           {"startTime":"2027-01-01T00:00:00Z","endTime":"2027-01-02T00:00:00Z","totalTokens":300,"requests":30}]}}},
         {"provider":"openai","usage":{"updatedAt":"2026-12-31T00:00:00Z","openAIAPIUsage":{
         "historyDays":1,"daily":[{"startTime":"2026-12-30T00:00:00Z","endTime":"2026-12-31T00:00:00Z",
         "totalTokens":500,"requests":100}]}}}]
        """#)
        XCTAssertEqual(rows.first?.metrics, [
            .init(label: "subscription.metric.tokens", value: "200", period: "Today"),
            .init(label: "subscription.metric.requests", value: "20", period: "Today")
        ])
        XCTAssertEqual(rows.last?.metrics, [])
    }

    func testExplicitAllowancesRetainTheirUnitsWithoutInferringSpendOrUsage() throws {
        let rows = try decode(#"""
        [{"provider":"notion","rateWindowLabels":{"primary":"Rolling","secondary":"Monthly"},
           "usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":24,"windowMinutes":360,"quotaLimit":350,"quotaUnit":"credits"},
           "secondary":{"usedPercent":57,"windowMinutes":43200,"quotaLimit":5000,"quotaUnit":"credits"}}},
         {"provider":"futureagi","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "primary":{"usedPercent":50,"quotaLimit":50,"quotaUnit":"private unit"},
           "secondary":{"usedPercent":50,"quotaLimit":10000,"quotaUnit":"Requests"}}},
         {"provider":"antigravity","usage":{"updatedAt":"2026-12-31T00:00:00Z",
           "details":[{"title":"Remaining","rows":[{"label":"credits","value":"7"}]}]}}]
        """#)
        XCTAssertEqual(rows.flatMap(\.metrics), [
            .init(label: "subscription.metric.allowance", value: "Rolling · 350 credits"),
            .init(label: "subscription.metric.allowance", value: "5,000 credits", period: "Monthly"),
            .init(label: "subscription.metric.allowance", value: "10,000 requests"),
            .init(label: "subscription.metric.credits", value: "7")
        ])
        XCTAssertEqual(rows.flatMap(\.windows).map(\.usedPercent), [24, 57, 50, 50])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("private"))
    }

    func testUserDefinedNamesThatResembleGenericUsageLabelsAreNotStored() throws {
        let rows = try decode(#"""
        [{"provider":"claude","usage":{"updatedAt":"2026-12-31T00:00:00Z","details":[
           {"title":"Workspace spend · 30d","rows":[{"label":"Team 2","value":"$5.00"}]},
           {"title":"Cost items","rows":[{"label":"Today","value":"$8.00"}]},
           {"title":"Usage summary","rows":[{"label":"Today tokens","value":"4,000"}]}]}},
         {"provider":"amp","usage":{"updatedAt":"2026-12-31T00:00:00Z","details":[
           {"title":"Credits","rows":[{"label":"Workspace Team 3","value":"$8.00"},{"label":"Individual","value":"$5.00"}]}]}},
         {"provider":"groq","usage":{"updatedAt":"2026-12-31T00:00:00Z","details":[
           {"title":"Models","rows":[{"label":"Plan 2","value":"123 tokens"}]},
           {"title":"Usage summary","rows":[{"label":"Tokens","value":"400"},{"label":"Team","value":"123456"}]}]}}]
        """#)
        XCTAssertEqual(rows.flatMap(\.metrics), [
            .init(label: "Today tokens", value: "4,000"),
            .init(label: "Individual", value: "$5.00"),
            .init(label: "Tokens", value: "400")
        ])
    }

    func testDetailOnlyProviderRetainsUsageWithoutAccountOrDiagnosticText() throws {
        let rows = try decode(#"""
        [{"provider":"future-cli","diagnostic":"private error","usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "details":[{"title":"Account 42","rows":[
            {"label":"Credits used","value":"320 / 500","secondaryValue":"workspace 42"},
            {"label":"Today","value":"$0.0234 · 123,456 tokens"},
            {"label":"Requests","value":"0"},
            {"label":"Account","value":"123456"},
            {"label":"My private workspace","value":"$12"},
            {"label":"Requests","value":"user@example.invalid"},
            {"label":"Tokens","value":"Bearer 1234"},
            {"label":"API key","value":"12345678"},
            {"label":"Remaining","value":"Unavailable"}]}]}}]
        """#)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.metrics, [
            .init(label: "Credits used", value: "320 / 500"),
            .init(label: "Today", value: "$0.0234 · 123,456 tokens"),
            .init(label: "Requests", value: "0")
        ])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(row), as: UTF8.self).contains("private"))
    }

    func testAntigravityDoesNotRepeatMirroredPoolsOrMergeDistinctEqualAllowances() throws {
        let rows = try decode(#"""
        {"provider":"antigravity","usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "primary":{"windowMinutes":10080,"usedPercent":22},"secondary":{"windowMinutes":10080,"usedPercent":22},
          "extraRateWindows":[
            {"id":"antigravity-quota-summary-3p-weekly","title":"Claude weekly","window":{"windowMinutes":10080,"usedPercent":22.25}},
            {"id":"antigravity-quota-summary-gemini-weekly","title":"Gemini weekly","window":{"windowMinutes":10080,"usedPercent":22.25}},
            {"id":"antigravity-quota-summary-gemini-5h","title":"Gemini 5-hour","window":{"windowMinutes":300,"usedPercent":15}}]}}
        """#)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.windows.map(\.title), ["Gemini weekly", "Claude weekly", "Gemini 5-hour"])
        XCTAssertEqual(row.windows.map(\.usedPercent), [22.25, 22.25, 15])
        XCTAssertEqual(Set(row.windows.map(\.id)).count, 3)
    }

    func testAntigravityResolvesFourNamedPoolsAndMatchesEachSessionToItsOwnWeek() throws {
        // The two positional windows are representatives, and can have different durations.
        let rows = try decode(#"""
        {"provider":"antigravity","rateWindowLabels":{"primary":"Gemini Models","secondary":"Claude and GPT"},
         "usage":{"updatedAt":"2027-01-02T12:00:00Z",
          "primary":{"usedPercent":70,"windowMinutes":10080,"resetsAt":"2027-01-05T12:00:00Z"},
          "secondary":{"usedPercent":82,"windowMinutes":300,"resetsAt":"2027-01-02T14:00:00Z"},
          "extraRateWindows":[
           {"id":"antigravity-quota-summary-gemini-5h","title":"Gemini 5-hour",
            "window":{"usedPercent":55,"windowMinutes":300,"resetsAt":"2027-01-02T15:00:00Z"}},
           {"id":"antigravity-quota-summary-gemini-weekly","title":"Gemini weekly",
            "window":{"usedPercent":70.2,"windowMinutes":10080,"resetsAt":"2027-01-05T12:00:00Z"}},
           {"id":"antigravity-quota-summary-3p-5h","title":"Claude/GPT 5-hour",
            "window":{"usedPercent":81.8,"windowMinutes":300,"resetsAt":"2027-01-02T14:00:00Z"}},
           {"id":"antigravity-quota-summary-3p-weekly","title":"Claude/GPT weekly",
            "window":{"usedPercent":33,"windowMinutes":10080,"resetsAt":"2027-01-06T12:00:00Z"}}]}}
        """#)
        let reading = try XCTUnwrap(rows.first)
        XCTAssertEqual(reading.windows.count, 4)
        XCTAssertEqual(Set(reading.windows.map(\.historyKey)).count, 4)
        for (group, percent, reset) in [(SubscriptionModelGroup.gemini, 70.2, "2027-01-05T12:00:00Z"),
                                       (.claudeGpt, 33, "2027-01-06T12:00:00Z")] {
            let lanes = reading.windows.filter { $0.modelGroup == group }
            XCTAssertEqual(lanes.count, 2)
            let short = try XCTUnwrap(lanes.first { $0.windowMinutes == 300 })
            let weekly = try XCTUnwrap(lanes.first { $0.windowMinutes == 10_080 })
            XCTAssertEqual(weekly.usedPercent, percent)
            XCTAssertEqual(weekly.resetsAt, try Date(reset, strategy: .iso8601))
            XCTAssertEqual(reading.comparisonWeek(for: short), weekly)
            XCTAssertEqual(reading.comparisonWeek(for: weekly), weekly)
        }
        let data = try JSONEncoder().encode(reading)
        XCTAssertEqual(try JSONDecoder().decode(SubscriptionReading.self, from: data), reading)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("antigravity-quota-summary-"))
    }

    func testAntigravityStatusLineAliasesKeepTheSessionPairedWithItsOwnWeek() throws {
        let aliases: [(String, String, SubscriptionModelGroup)] = [
            ("gemini", "session", .gemini), ("gemini", "5-hour", .gemini),
            ("3p", "five hour", .claudeGpt), ("third-party", "five-hour", .claudeGpt),
            ("claude_gpt", "5_hour", .claudeGpt)
        ]
        for (family, cadence, expected) in aliases {
            let name = expected == .gemini ? "Gemini" : "Claude/GPT"
            let slot = expected == .gemini ? "primary" : "secondary"
            let rows = try decode(#"""
            {"provider":"antigravity","source":"statusline","usage":{"updatedAt":"2027-01-05T00:00:00Z",
             "\#(slot)":{"usedPercent":75,"windowMinutes":300,"resetsAt":"2027-01-05T00:10:00Z"},
             "extraRateWindows":[
              {"id":"antigravity-quota-summary-\#(family)-\#(cadence)","title":"\#(name) 5-hour",
               "window":{"usedPercent":75,"windowMinutes":300,"resetsAt":"2027-01-05T00:10:00Z"}},
              {"id":"antigravity-quota-summary-\#(family)-weekly","title":"\#(name) weekly",
               "window":{"usedPercent":50,"windowMinutes":10080,"resetsAt":"2027-01-06T00:00:00Z"}}]}}
            """#)
            let sample = try XCTUnwrap(rows.first)
            XCTAssertEqual(sample.windows.map(\.modelGroup), [expected, expected], family)
            XCTAssertEqual(sample.comparisonWeek(for: sample.windows.first), sample.windows.last, family)
        }
    }

    func testClaudeScopedWeeksRemainSeparateFromThePlanAndGenericTertiaryLabel() throws {
        let rows = try decode(#"""
        [{"provider":"claude","rateWindowLabels":{"primary":"Session","secondary":"Weekly","tertiary":"Sonnet"},
          "usage":{"updatedAt":"2027-01-02T12:00:00Z",
           "primary":{"usedPercent":13,"windowMinutes":300,"resetsAt":"2027-01-02T14:00:00Z"},
           "secondary":{"usedPercent":41,"windowMinutes":10080,"resetsAt":"2027-01-05T00:00:00Z"},
           "tertiary":{"title":"Opus only","usedPercent":88,"windowMinutes":10080,"resetsAt":"2027-01-06T00:00:00Z"},
           "extraRateWindows":[
            {"id":"claude-weekly-scoped-claude-sonnet-4-6","title":"Sonnet 4.6 only",
             "window":{"usedPercent":18,"windowMinutes":10080,"resetsAt":"2027-01-07T00:00:00Z"}},
            {"id":"claude-weekly-scoped-fable","title":"Fable only",
             "window":{"usedPercent":62,"windowMinutes":10080,"resetsAt":"2027-01-04T00:00:00Z"}}]}},
         {"provider":"claude","rateWindowLabels":{"tertiary":"Sonnet"},"usage":{"updatedAt":"2027-01-02T12:00:00Z",
           "tertiary":{"usedPercent":50,"windowMinutes":10080,"resetsAt":"2027-01-05T00:00:00Z"}}}]
        """#)
        let sample = try XCTUnwrap(rows.first)
        XCTAssertEqual(sample.windows.map(\.modelGroup), [nil, nil, .opus, .sonnet, .fable])
        let allModels = try XCTUnwrap(sample.windows.first { $0.id == "secondary" })
        XCTAssertEqual(sample.comparisonWeek(for: sample.windows.first), allModels)
        for scoped in sample.windows.dropFirst(2) {
            XCTAssertEqual(sample.comparisonWeek(for: scoped), scoped)
        }
        let generic = try XCTUnwrap(rows.last?.windows.first)
        XCTAssertEqual(generic.title, "Sonnet")
        XCTAssertNil(generic.modelGroup)
    }

    func testCodexMainFilterAppliesOnlyWhenASeparateSparkPoolExists() throws {
        let rows = try decode(#"""
        [{"provider":"codex","usage":{"updatedAt":"2027-01-02T12:00:00Z",
           "primary":{"usedPercent":45,"windowMinutes":300,"resetsAt":"2027-01-02T13:00:00Z"},
           "secondary":{"usedPercent":51,"windowMinutes":10080,"resetsAt":"2027-01-05T00:00:00Z"},
           "extraRateWindows":[
            {"id":"codex-spark","title":"Codex Spark 5-hour",
             "window":{"usedPercent":45,"windowMinutes":300,"resetsAt":"2027-01-02T13:00:00Z"}},
            {"id":"codex-spark-weekly","title":"Codex Spark Weekly",
             "window":{"usedPercent":51,"windowMinutes":10080,"resetsAt":"2027-01-07T00:00:00Z"}}]}},
         {"provider":"codex","usage":{"updatedAt":"2027-01-02T12:00:00Z",
           "primary":{"usedPercent":45,"windowMinutes":300},
           "secondary":{"usedPercent":51,"windowMinutes":10080,"resetsAt":"2027-01-05T00:00:00Z"},
           "extraRateWindows":[{"id":"codex-future","title":"Codex Spark Weekly","window":{"usedPercent":1}}]}}]
        """#)
        let sample = try XCTUnwrap(rows.first)
        XCTAssertEqual(sample.windows.map(\.modelGroup), [.codexMain, .codexMain, .spark, .spark])
        for lane in sample.windows where lane.windowMinutes == 300 {
            let week = try XCTUnwrap(sample.comparisonWeek(for: lane))
            XCTAssertEqual(week.modelGroup, lane.modelGroup)
            let end = lane.modelGroup == .spark ? "2027-01-07T00:00:00Z" : "2027-01-05T00:00:00Z"
            XCTAssertEqual(week.resetsAt, try Date(end, strategy: .iso8601))
        }
        let unscoped = try XCTUnwrap(rows.last)
        XCTAssertEqual(unscoped.windows.map(\.modelGroup), [nil, nil, nil])
        XCTAssertEqual(unscoped.comparisonWeek(for: unscoped.windows.first)?.id, "secondary")
        XCTAssertNotEqual(sample.windows.first?.historyKey, unscoped.windows.first?.historyKey)
    }

    func testCodexKeepsGeneralAndNamedPoolsDistinctEvenWhenTheyMatch() throws {
        let rows = try decode(#"""
        {"provider":"codex","rateWindowLabels":{"primary":"Codex Spark 5-hour","secondary":"Weekly"},
         "usage":{"updatedAt":"2026-12-31T00:00:00Z",
          "primary":{"windowMinutes":300,"usedPercent":5},"secondary":{"windowMinutes":10080,"usedPercent":42},
          "extraRateWindows":[
            {"id":"codex-spark","title":"Codex Spark 5-hour","window":{"windowMinutes":300,"usedPercent":5.4}},
            {"id":"codex-spark-weekly","title":"Codex Spark Weekly","window":{"windowMinutes":10080,"usedPercent":42}},
            {"id":"codex-spark-weekly","title":"Duplicate","window":{"windowMinutes":10080,"usedPercent":42}},
            {"id":"codex-other","title":"Another model","window":{"windowMinutes":10080,"usedPercent":42}}]}}
        """#)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.windows.map(\.title), ["Codex Spark 5-hour", "Weekly", "Codex Spark Weekly", "Another model"])
        XCTAssertEqual(row.windows.map(\.usedPercent), [5.4, 42, 42, 42])
        XCTAssertEqual(row.windows.filter { $0.id == "secondary" }.count, 1)
    }
}

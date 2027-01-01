// [INPUT]: Built-in subscription IDs and login methods, without account data or network access.
// [OUTPUT]: Checks for the v0.88.3 routing keys, default order, fallback sites and unsupported combinations.
// [POS]: A site choice may only contribute the provider's fixed routing fields to a fresh configuration.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class SubscriptionRegionTests: XCTestCase {
    private typealias Login = SubscriptionRegion.Login

    private func check(_ provider: String, _ login: Login, _ hosts: [String], _ values: [String],
                       field: String = "region", file: StaticString = #filePath, line: UInt = #line) {
        let sites = SubscriptionRegion.options(for: provider, login: login)
        XCTAssertEqual(sites.map(\.host), hosts, provider, file: file, line: line)
        XCTAssertEqual(sites.map(\.fields), values.map { [field: $0] }, provider, file: file, line: line)
        XCTAssertEqual(Set(sites.map(\.title)).count, sites.count, provider, file: file, line: line)
    }

    func testKimiCodeAndMoonshotUseSeparateOriginsAndOppositeDefaults() {
        check("kimi", .apiKey, ["api.kimi.com", "api.kimi.ai"], ["china", "international"])
        for login in [Login.cookie, .browser] {
            check("kimi", login, ["www.kimi.com", "www.kimi.ai"], ["china", "international"])
        }
        check("moonshot", .apiKey, ["api.moonshot.ai", "api.moonshot.cn"], ["international", "china"])
    }

    func testSiliconFlowConfigUsesTheAPIOriginEvenForTheMainlandConsole() {
        check("siliconflow", .apiKey, ["api.siliconflow.com"], ["https://api.siliconflow.com"], field: "enterpriseHost")
        for login in [Login.cookie, .browser] {
            check("siliconflow", login, ["cloud.siliconflow.cn"], ["https://api.siliconflow.cn"], field: "enterpriseHost")
        }
    }

    func testManualTokensAndTenantSettingsUseTheirOwnProviderKeys() {
        check("stepfun", .cookie, ["platform.stepfun.com", "platform.stepfun.ai"], ["cn", "intl"], field: "stepfunRegion")
        check("helmcode", .cookie, ["cloud-api.helmcode.com", "cloud-api.nan.builders"], ["helmcode", "nanBuilders"])
        check("mimo", .apiKey, ["token-plan-cn.xiaomimimo.com", "token-plan-sgp.xiaomimimo.com"], ["cn", "sgp"])
        for login in [Login.cookie, .browser] {
            let sites = SubscriptionRegion.options(for: "mimo", login: login)
            XCTAssertEqual(sites.map(\.host), ["mimo.mi.com"])
            XCTAssertEqual(sites.map(\.fields), [[:]])
        }
    }

    func testAdditionalBalanceAndWebHostsAreDistinctFromCrossRegionRetries() {
        check("zai", .apiKey, ["api.z.ai", "open.bigmodel.cn"], ["global", "bigmodel-cn"])
        let zai = SubscriptionRegion.options(for: "zai", login: .apiKey)
        XCTAssertEqual(zai.map(\.relatedHosts), [[], ["www.bigmodel.cn"]])
        XCTAssertTrue(zai.allSatisfy { $0.fallbackHost == nil })

        check("minimax", .apiKey, ["api.minimax.io", "api.minimaxi.com"], ["global", "cn"])
        let keys = SubscriptionRegion.options(for: "minimax", login: .apiKey)
        XCTAssertEqual(keys.map(\.fallbackHost), ["api.minimaxi.com", nil])
        check("minimax", .cookie, ["platform.minimax.io", "platform.minimax.cn"], ["global", "cn"])
        let cookies = SubscriptionRegion.options(for: "minimax", login: .cookie)
        XCTAssertTrue(cookies.allSatisfy { $0.fallbackHost == nil })
        XCTAssertEqual(cookies.last?.relatedHosts, ["www.minimax.cn", "platform.minimaxi.com", "www.minimaxi.com"])
    }

    func testAlibabaCodingAndTokenPlanUseDifferentDefaultsAndQuotaHosts() {
        let international = "modelstudio.console.alibabacloud.com", mainland = "bailian.console.aliyun.com"
        let internationalRPC = "bailian-singapore-cs.alibabacloud.com", mainlandRPC = "bailian-cs.console.aliyun.com"
        check("alibaba", .apiKey, [international, mainland], ["intl", "cn"])
        XCTAssertEqual(SubscriptionRegion.options(for: "alibaba", login: .apiKey).map(\.fallbackHost), [mainland, nil])
        for login in [Login.cookie, .browser] {
            check("alibaba", login, [internationalRPC, mainlandRPC], ["intl", "cn"])
            let coding = SubscriptionRegion.options(for: "alibaba", login: login)
            XCTAssertEqual(coding.map(\.fallbackHost), [mainlandRPC, nil])
            XCTAssertEqual(coding.map(\.relatedHosts), [[international, mainland], [mainland]])

            check("alibabatokenplan", login, [mainland, international, mainlandRPC, internationalRPC],
                  ["cn", "intl", "cn-personal", "intl-personal"])
            let plans = SubscriptionRegion.options(for: "alibabatokenplan", login: login)
            XCTAssertTrue(plans.prefix(2).allSatisfy { $0.title.contains("Team") })
            XCTAssertTrue(plans.suffix(2).allSatisfy { $0.title.contains("Personal/Solo") })
            XCTAssertTrue(plans.allSatisfy { $0.fallbackHost == nil && $0.title.contains($0.host) })
        }
    }

    func testNoArbitraryHostOrUnsupportedRouteCanBeSelected() {
        for login in [Login.apiKey, .cookie, .browser] {
            for id in ["", "kimi.ai", "kimi ", "KIMI", "kimi/intl", "https://example.org", "qoder", "bedrock", "doubao"] {
                XCTAssertTrue(SubscriptionRegion.options(for: id, login: login).isEmpty, id)
            }
        }
        for (provider, login) in [("zai", Login.cookie), ("zai", .browser), ("moonshot", .browser),
                                  ("moonshot", .cookie), ("stepfun", .apiKey), ("stepfun", .browser),
                                  ("helmcode", .apiKey), ("helmcode", .browser), ("minimax", .browser),
                                  ("alibabatokenplan", .apiKey)] {
            XCTAssertTrue(SubscriptionRegion.options(for: provider, login: login).isEmpty, provider)
        }
    }
}

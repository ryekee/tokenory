// [INPUT]: A built-in provider ID and the chosen login method.
// [OUTPUT]: Fixed quota sites, possible alternate hosts and the matching CodexBarCLI v0.88.3 config fields.
// [POS]: Keep the recipient and its routing settings together. No user-supplied host or generic settings.
// [PROTOCOL]: Update this header on change, then check AGENTS.md

struct SubscriptionRegion: Hashable, Sendable {
    enum Login: Sendable { case apiKey, cookie, browser }

    let host: String
    let title: String
    let fields: [String: String]
    /// A second region the collector may try after an error on the preferred site.
    let fallbackHost: String?
    /// Other sites used by the same service for its dashboard, balance or legacy requests.
    let relatedHosts: [String]

    private init(_ host: String, _ value: String? = nil, field: String = "region",
                 plan: String? = nil, fallback: String? = nil, related: [String] = []) {
        self.host = host
        title = plan.map { "\($0) · \(host)" } ?? host
        fields = value.map { [field: $0] } ?? [:]
        fallbackHost = fallback
        relatedHosts = related
    }

    /// The collector's default comes first when supported by the selected login method.
    static func options(for provider: String, login: Login) -> [Self] {
        switch (provider, login) {
        case ("kimi", .apiKey):
            return [Self("api.kimi.com", "china"), Self("api.kimi.ai", "international")]
        case ("kimi", .cookie), ("kimi", .browser):
            return [Self("www.kimi.com", "china"), Self("www.kimi.ai", "international")]
        case ("moonshot", .apiKey):
            // CLIConfigCommand.set-api-key also binds apiKeyRegion to this selection.
            return [Self("api.moonshot.ai", "international"), Self("api.moonshot.cn", "china")]
        case ("siliconflow", .apiKey):
            // The mainland balance API was retired. Only the international site still accepts keys.
            return [Self("api.siliconflow.com", "https://api.siliconflow.com", field: "enterpriseHost")]
        case ("siliconflow", .cookie), ("siliconflow", .browser):
            // The web strategy checks the configured API origin before reading the console session.
            return [Self("cloud.siliconflow.cn", "https://api.siliconflow.cn", field: "enterpriseHost")]
        case ("zai", .apiKey):
            return [Self("api.z.ai", "global"), Self("open.bigmodel.cn", "bigmodel-cn", related: ["www.bigmodel.cn"])]
        case ("stepfun", .cookie):
            // StepFun reserves the generic region field for the manual Oasis-Token.
            return [Self("platform.stepfun.com", "cn", field: "stepfunRegion"),
                    Self("platform.stepfun.ai", "intl", field: "stepfunRegion")]
        case ("mimo", .apiKey):
            return [Self("token-plan-cn.xiaomimimo.com", "cn"), Self("token-plan-sgp.xiaomimimo.com", "sgp")]
        case ("mimo", .cookie), ("mimo", .browser):
            return [Self("mimo.mi.com")]
        case ("helmcode", .cookie):
            // The plugin only honors a tenant selection for manual cookies.
            return [Self("cloud-api.helmcode.com", "helmcode"), Self("cloud-api.nan.builders", "nanBuilders")]
        case ("minimax", .apiKey):
            return [Self("api.minimax.io", "global", fallback: "api.minimaxi.com"), Self("api.minimaxi.com", "cn")]
        case ("minimax", .cookie):
            return [Self("platform.minimax.io", "global", related: ["www.minimax.io"]),
                    Self("platform.minimax.cn", "cn", related: ["www.minimax.cn", "platform.minimaxi.com", "www.minimaxi.com"])]
        case ("alibaba", .apiKey):
            return [Self(studio, "intl", fallback: bailian), Self(bailian, "cn")]
        case ("alibaba", .cookie), ("alibaba", .browser):
            // Console cookies are also used for the regional security token before the quota RPC.
            return [Self(studioRPC, "intl", fallback: bailianRPC, related: [studio, bailian]),
                    Self(bailianRPC, "cn", related: [bailian])]
        case ("alibabatokenplan", .cookie), ("alibabatokenplan", .browser):
            return [Self(bailian, "cn", plan: "Team"), Self(studio, "intl", plan: "Team"),
                    Self(bailianRPC, "cn-personal", plan: "Personal/Solo", related: [bailian]),
                    Self(studioRPC, "intl-personal", plan: "Personal/Solo", related: [studio])]
        default:
            return []
        }
    }

    private static let studio = "modelstudio.console.alibabacloud.com"
    private static let studioRPC = "bailian-singapore-cs.alibabacloud.com"
    private static let bailian = "bailian.console.aliyun.com"
    private static let bailianRPC = "bailian-cs.console.aliyun.com"
}

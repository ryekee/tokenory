// [INPUT]: 解码引擎价格目录与生成的供应商品牌资源。
// [OUTPUT]: 在后台整理当前价格、未计价模型及按相同费率合并的展示目录。
// [POS]: 价格协议到设置页的展示模型；不计算账本金额。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

struct PriceCatalogPresentation: Sendable {
    let snapshotID: String?
    let providers: [PriceProviderGroup]
    let usedModels: Set<PriceModelIdentity>
    let missing: [JSONValue]

    @concurrent static func prepare(_ response: JSONValue) async throws -> Self {
        let current = response["current"]
        let catalog = response["catalog"]
        let source = catalog == .null ? current["snapshot"]["entries"] : catalog
        let entries = source == .null ? [] : try source.decode([PriceCatalogEntry].self)
        let used = response["usedModels"]
        return Self(snapshotID: current["id"].string, providers: PriceProviderGroup.make(entries),
                    usedModels: used == .null ? [] : try used.decode(Set<PriceModelIdentity>.self),
                    missing: response["missing"].array)
    }
}
struct PriceModelIdentity: Decodable, Hashable {
    let provider: String
    let model: String
}
struct PriceCatalogEntry: Decodable {
    let provider: String
    let model: String
    let rates: [String: Double?]
    let schedule: String?
    let allowFast: Bool
    let explicitFree: Bool
}
struct PriceRateGroup: Identifiable {
    let entries: [PriceCatalogEntry]
    var id: String { entries[0].model }
    var rates: [String: Double?] { entries[0].rates }
    func price(_ key: String) -> Double? { rates[key] ?? nil }
}
struct PriceProviderGroup: Identifiable {
    let id: String
    let groups: [PriceRateGroup]
    var title: String {
        switch id {
        case "openai": "OpenAI"
        case "anthropic": "Anthropic"
        case "deepseek": "DeepSeek"
        case "google": "Google"
        case "devin", "cognition": "Devin"
        case "mistralai": "Mistral AI"
        case "moonshot": "Moonshot AI"
        case "zhipu": "Zhipu AI"
        case "_session": L("provider.unspecified")
        case "unknown": L("provider.unknown")
        default: ProviderBrand.all[id]?.name ?? id
        }
    }
    static func make(_ entries: [PriceCatalogEntry]) -> [PriceProviderGroup] {
        Dictionary(grouping: entries, by: \.provider).map { provider, entries in
            struct RateKey: Hashable {
                let rates: [String: Double?]
                let schedule: String?
                let allowFast: Bool
                let explicitFree: Bool
            }
            let sorted = entries.sorted { $0.model.localizedStandardCompare($1.model) == .orderedAscending }
            // Include every pricing tier and flag, even when the visible headline rates match.
            let grouped = Dictionary(grouping: sorted) {
                RateKey(rates: $0.rates, schedule: $0.schedule, allowFast: $0.allowFast, explicitFree: $0.explicitFree)
            }
            let groups = grouped.values.map { PriceRateGroup(entries: $0) }.sorted {
                let left = $0.price("input_cost_per_token") ?? .infinity
                let right = $1.price("input_cost_per_token") ?? .infinity
                return left == right ? $0.id < $1.id : left < right
            }
            return PriceProviderGroup(id: provider, groups: groups)
        }.sorted {
            if $0.id == "_session" || $1.id == "_session" { return $1.id == "_session" && $0.id != "_session" }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}

struct ProviderBrand: Decodable {
    let name: String
    let icon: String
    let subscription: Bool
    let original: Bool
    static let all: [String: ProviderBrand] = {
        let url = Bundle.main.url(forResource: "ProviderCatalog", withExtension: "json")!
        return try! JSONDecoder().decode([String: ProviderBrand].self, from: Data(contentsOf: url))
    }()
}

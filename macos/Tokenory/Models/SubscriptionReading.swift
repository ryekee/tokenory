// [INPUT]: CodexBar's provider inventory and usage JSON, including partial multi-provider responses.
// [OUTPUT]: Measured windows, completed Codex reset timestamps, model groups, provider balances and limits.
// [POS]: Keep identifiers, diagnostics and non-quota placeholders out of the local subscription history.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import CryptoKit
import Foundation

struct SubscriptionProvider: Codable, Equatable, Sendable {
    let provider: String
    let displayName: String
    let enabled: Bool
    var supportsAPIKey = false
    var supportsCookie = false
    var supportsBrowserLogin = false
    var browserLoginSelected = false
    var supportsWebSource = false
}

extension SubscriptionProvider {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        provider = try values.decode(String.self, forKey: .provider)
        displayName = try values.decode(String.self, forKey: .displayName)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        supportsAPIKey = try values.decodeIfPresent(Bool.self, forKey: .supportsAPIKey) ?? false
        supportsCookie = try values.decodeIfPresent(Bool.self, forKey: .supportsCookie) ?? false
        supportsBrowserLogin = try values.decodeIfPresent(Bool.self, forKey: .supportsBrowserLogin) ?? false
        browserLoginSelected = try values.decodeIfPresent(Bool.self, forKey: .browserLoginSelected) ?? false
        supportsWebSource = try values.decodeIfPresent(Bool.self, forKey: .supportsWebSource) ?? false
    }
}

struct SubscriptionReading: Codable, Equatable, Sendable {
    let provider: String
    let accountKey: String?
    let updatedAt: Date
    var windows: [SubscriptionWindow]
    let metrics: [SubscriptionMetric]
    let isEstimated: Bool
    let isStale: Bool
    var redeemedResets: [Date]?

    func blockingMonthlyQuota(at now: Date) -> SubscriptionWindow? {
        guard provider == "kimi" else { return nil }
        return windows.first {
            $0.id == SubscriptionDecoder.kimiMonthlyID && ($0.usedPercent ?? 0) >= 100
                && ($0.resetsAt ?? .distantFuture) > now
        }
    }
}

struct SubscriptionWindow: Codable, Equatable, Sendable {
    let id: String
    let title: String?
    let usedPercent: Double?
    let windowMinutes: Int?
    let resetsAt: Date?
    let isRolling: Bool
    var modelGroup: SubscriptionModelGroup?
    var cycleStart: SubscriptionBoundary?
}

struct SubscriptionMetric: Codable, Equatable, Sendable {
    let label: String
    let value: String
    var period: String? = nil
}

enum SubscriptionDecoder {
    private typealias Row = [String: Any]
    private enum Failure: Error { case invalidResponse }
    fileprivate static let kimiMonthlyID = "extra:" + digest(["kimi-monthly"])

    static func catalog(_ data: Data) throws -> [SubscriptionProvider] {
        var seen = Set<String>()
        return try rows(data).compactMap { item in
            guard let id = providerID(item["provider"]), let enabled = flag(item["enabled"]),
                  seen.insert(id).inserted else { return nil }
            let auth = item["authentication"] as? Row
            let web = (auth?["sourceModes"] as? [String])?.contains("web") == true
            // In the pinned collector some web adapters only accept a manual token or app-specific sign-in.
            // Kimi can check a local desktop or web session without the generic cookie refresh command.
            let noImport = ["minimax", "longcat", "deepseek", "groq", "windsurf", "stepfun", "lumo", "sakana"]
            // CLIConfigCookieCommand also accepts provider environment projections. These three
            // are absent from the settings flags returned by the 0.88.3 inventory.
            let manualWeb = web && ["deepseek", "lumo", "sakana"].contains(id)
            let tokenAccount = id == "deepseek" && auth?["tokenAccounts"] is Row
            // This is metered API usage. Codex has a separate quota under the same brand.
            let name = title(item["displayName"]) ?? id
            let displayName = id == "openai" && name.caseInsensitiveCompare("OpenAI") == .orderedSame ? "OpenAI API" : name
            return .init(provider: id, displayName: displayName, enabled: enabled,
                         supportsAPIKey: tokenAccount || flag(auth?["supportsConfigAPIKey"]) == true,
                         supportsCookie: manualWeb || flag(auth?["supportsConfigCookieHeader"]) == true,
                         supportsBrowserLogin: web && !noImport.contains(id), supportsWebSource: web)
        }
    }

    static func readings(_ data: Data) throws -> [SubscriptionReading] {
        try rows(data, allowSingle: true).compactMap(reading)
    }

    private static func rows(_ data: Data, allowSingle: Bool = false) throws -> [Row] {
        // Keep a malformed provider or optional field from discarding the other accounts.
        let value = try? JSONSerialization.jsonObject(with: data)
        if let array = value as? [Any] { return array.compactMap { $0 as? Row } }
        if allowSingle, let row = value as? Row, row["provider"] != nil { return [row] }
        throw Failure.invalidResponse
    }

    private static func reading(_ row: Row) -> SubscriptionReading? {
        guard let provider = providerID(row["provider"]), row["error"] == nil || row["error"] is NSNull else { return nil }
        let usage = row["usage"] as? Row ?? [:]
        let identity = usage["identity"] as? Row ?? [:]
        let privateNames = [row["account"], identity["accountID"], usage["accountID"], identity["accountEmail"],
                            usage["accountEmail"], identity["accountOrganization"], usage["accountOrganization"]]
            .compactMap(text)
        let cost = usage["providerCost"] as? Row ?? [:]
        let credits = row["credits"] as? Row ?? [:]
        let captured = date(usage["updatedAt"])
        guard let updatedAt = captured ?? date(cost["updatedAt"]) ?? date(credits["updatedAt"]) else { return nil }

        var metrics = providerMetrics(provider: provider, cost: cost, credits: credits)
        var windows: [SubscriptionWindow] = []
        if captured != nil {
            metrics += usageTotals(provider: provider, usage: usage)
            if provider == "codex", let resetCredits = row["resetCredits"] as? Row,
               let available = number(resetCredits["available"]), available >= 0, Int(exactly: available) != nil {
                metrics.append(.init(label: "subscription.metric.resets", value: amount(available)))
            }
            // Moonshot and Manus encode the balance in a formatted login-method caption.
            // Never retain this identity field itself or copy any text following the amount.
            if ["moonshot", "manus"].contains(provider),
               let caption = text(identity["loginMethod"]) ?? text(usage["loginMethod"]),
               caption.hasPrefix("Balance: "), let value = balance(from: caption) {
                metrics.append(.init(label: "subscription.metric.balance", value: value))
            }
            windows = rateWindows(provider: provider, usage: usage, labels: row["rateWindowLabels"] as? Row ?? [:],
                                  excluding: privateNames, metrics: &metrics)
            appendDetails(usage, provider: provider, excluding: privateNames, to: &metrics)
        }
        // Pi and Vertex AI legitimately return a timestamped, quota-less observation. A failed
        // credits read with no usage timestamp must not be promoted to a successful observation.
        guard captured != nil || !metrics.isEmpty else { return nil }
        return .init(provider: provider, accountKey: accountKey(provider, row: row, usage: usage),
                     updatedAt: updatedAt, windows: windows, metrics: metrics,
                     isEstimated: text(usage["dataConfidence"]) == "estimated",
                     isStale: number(row["ageSeconds"]) != nil || text(row["source"]) == "codexbar-app",
                     redeemedResets: provider == "codex" ? completedResets(usage, at: updatedAt) : nil)
    }

    // The inventory counts available cards, which may also expire. Only a completed,
    // dated rate-limit reset establishes a boundary. Never retain the card ID or text.
    private static func completedResets(_ usage: Row, at measured: Date) -> [Date]? {
        guard let inventory = usage["codexResetCredits"] as? Row,
              let credits = inventory["credits"] as? [Any] else { return nil }
        let oldest = measured.addingTimeInterval(-12 * 604_800)
        let times = credits.compactMap { raw -> Date? in
            guard let item = raw as? Row, text(item["reset_type"]) == "codex_rate_limits",
                  text(item["status"]) == "redeemed", let time = date(item["redeemed_at"]),
                  time >= oldest, time <= measured else { return nil }
            return time
        }
        return times.isEmpty ? nil : Array(Set(times).sorted().suffix(64))
    }

    private static func appendDetails(_ usage: Row, provider: String, excluding privateNames: [String],
                                      to metrics: inout [SubscriptionMetric]) {
        for case let section as Row in usage["details"] as? [Any] ?? [] {
            // Some adapters turn user-defined workspace, team or model names into row labels.
            let sectionTitle = text(section["title"]) ?? ""
            if ["Models", "Cost items", "Workspace spend · 30d", "Bobcoin usage", "Loaded models"].contains(sectionTitle)
                || (provider == "llmman" && sectionTitle != "Daemon") { continue }
            for case let detail as Row in section["rows"] as? [Any] ?? [] {
                guard let label = metricLabel(detail["label"]), let value = amountText(detail["value"]),
                      !privateNames.contains(where: { label.caseInsensitiveCompare($0) == .orderedSame
                          || value.caseInsensitiveCompare($0) == .orderedSame }) else { continue }
                let key = label.lowercased()
                if provider == "amp" && key.hasPrefix("workspace ") { continue }
                if ["balance", "credit balance", "prepaid balance"].contains(key),
                   metrics.contains(where: { $0.label == "subscription.metric.balance" && $0.value == value }) { continue }
                if ["spend", "spent", "spent this month"].contains(key),
                   metrics.contains(where: { $0.label == "subscription.metric.spend" && $0.value == value }) { continue }
                let name = switch (provider, sectionTitle, key) {
                case ("antigravity", "Remaining", "credits"): "subscription.metric.credits"
                case ("openrouter", "Credits", "remaining"): "subscription.metric.balance"
                default: label
                }
                let metric = SubscriptionMetric(label: name, value: value)
                if !metrics.contains(metric) { metrics.append(metric) }
            }
        }
    }

    // OpenRouter exposes its key cap separately from the account wallet. Read only fixed rows
    // with the adapter's USD format. The cumulative counter can span multiple reset periods.
    private static func openRouterKeyPeriod(_ usage: Row, excluding privateNames: [String],
                                            metrics: inout [SubscriptionMetric]) -> String? {
        guard let section = (usage["details"] as? [Any])?.compactMap({ $0 as? Row })
            .first(where: { text($0["title"]) == "API key" }) else { return nil }
        let rows = (section["rows"] as? [Any] ?? []).compactMap { $0 as? Row }
        let reset = rows.first { text($0["label"]) == "Reset window" }
        let period = ["daily": "Daily", "weekly": "Weekly", "monthly": "Monthly"][text(reset?["value"]) ?? ""]
        let labels = ["API key limit": "subscription.metric.keyLimit",
                      "API key remaining": "subscription.metric.keyRemaining",
                      "API key used": "subscription.metric.keyUsed"]
        for row in rows {
            guard let label = labels[text(row["label"]) ?? ""], let value = text(row["value"]),
                  value.range(of: #"^\$[0-9]{1,20}\.[0-9]{2}$"#, options: .regularExpression) != nil,
                  !privateNames.contains(value) else { continue }
            let metric = SubscriptionMetric(label: label, value: value,
                                            period: label == "subscription.metric.keyUsed" ? nil : period)
            if !metrics.contains(metric) { metrics.append(metric) }
        }
        return period
    }

    private static func rateWindows(provider: String, usage: Row, labels: Row, excluding privateNames: [String],
                                    metrics: inout [SubscriptionMetric]) -> [SubscriptionWindow] {
        func windowTitle(_ value: Any?) -> String? {
            guard let name = title(value) else { return nil }
            let identifiesAccount = privateNames.contains {
                $0.count >= 3 ? name.localizedCaseInsensitiveContains($0) : name.caseInsensitiveCompare($0) == .orderedSame
            }
            return identifiesAccount ? nil : name
        }
        var result: [SubscriptionWindow] = []
        let login = text((usage["identity"] as? Row)?["loginMethod"]) ?? text(usage["loginMethod"])
        let keyPeriod = provider == "openrouter"
            ? openRouterKeyPeriod(usage, excluding: privateNames, metrics: &metrics) : nil
        for id in ["primary", "secondary", "tertiary"] {
            guard var item = usage[id] as? Row, flag(item["isSyntheticPlaceholder"]) != true else { continue }
            if id == "primary", let keyPeriod, item["windowMinutes"] == nil || item["windowMinutes"] is NSNull {
                item["title"] = keyPeriod
                item["windowMinutes"] = ["Daily": 1_440, "Weekly": 10_080][keyPeriod]
            }
            let name = windowTitle(item["title"]) ?? windowTitle(labels[id])
            // The installed-only Cursor and Augment probes emit one unlabelled zero with no identity.
            if (provider == "cursor" || provider == "augment"), !(usage["identity"] is Row),
               item.count == 1, number(item["usedPercent"]) == 0 { continue }
            if captionOnly(item, provider: provider, id: id, title: name, metrics: &metrics) { continue }
            if provider == "openai", id == "primary", let cost = usage["providerCost"] as? Row,
               text(cost["period"]) == "API credits", number(cost["limit"]) == 0 { continue }
            // Zed reports elapsed billing time. Kimi deliberately withholds the weekly duration
            // when only a limit is available and the adapter had to put a zero in the counter.
            let missingCount = provider == "kimi" && id == "primary" && number(item["usedPercent"]) == 0
                && number(item["windowMinutes"]) == nil
                && text(item["resetDescription"])?.range(of: #"^0/[1-9][0-9]* requests$"#,
                                                         options: .regularExpression) != nil
            let known = !(provider == "zed" && id == "secondary") && !missingCount
            let replenishes = (provider == "amp" && id == "primary" && login == "Amp Free")
                || (provider == "synthetic" && id == "secondary" && weeklyRecovery(item, usage: usage))
            if var value = window(item, provider: provider, id: id, title: name, known: known,
                                  replenishes: replenishes) {
                value.modelGroup = SubscriptionModelGroup.match(provider: provider, key: id,
                                                               title: provider == "claude" ? windowTitle(item["title"]) : name)
                result.append(value)
                if value.usedPercent != nil, provider == "qoder" || (provider == "raycast" && id == "primary"),
                   let caption = text(item["resetDescription"]) {
                    metrics += creditMeter(caption, provider: provider)
                }
                if let limit = number(item["quotaLimit"]), limit > 0,
                   let unit = text(item["quotaUnit"])?.lowercased(),
                   ["credits", "tokens", "requests", "points", "characters", "calls"].contains(unit) {
                    let period = reportingPeriod(name)
                    let context = period == nil ? name.map { $0 + " · " } ?? "" : ""
                    metrics.append(.init(label: "subscription.metric.allowance",
                                         value: context + amount(limit) + " " + unit, period: period))
                }
            }
        }

        // The proxy's extra rows are per-host counts with placeholder percentages and private host names.
        if provider == "llmproxy" { return result }
        var seen = Set<String>()
        for case let extra as Row in usage["extraRateWindows"] as? [Any] ?? [] {
            guard let key = text(extra["id"]), let item = extra["window"] as? Row else { continue }
            // OpenCode puts subscription renewal in a named window with an artificial zero.
            let renewal = (provider == "opencode" || provider == "opencodego") && key == "renewal"
            let known = !renewal && flag(extra["usageKnown"]) != false && flag(extra["isBlockedByWeeklyLimit"]) != true
            guard var value = window(item, provider: provider, id: "extra:" + digest([key]),
                                     title: windowTitle(extra["title"]) ?? windowTitle(item["title"]),
                                     known: known, replenishes: provider == "amp" && key == "amp-free"),
                  seen.insert(key).inserted else { continue }
            value.modelGroup = SubscriptionModelGroup.match(provider: provider, key: key, title: value.title)
            if let index = result.firstIndex(where: { mirrors($0, provider: provider, key: key, pool: value) }) {
                result[index] = value
            } else {
                result.append(value)
            }
        }
        if provider == "codex", result.contains(where: { $0.modelGroup == .spark }) {
            for index in result.indices where ["primary", "secondary"].contains(result[index].id) {
                result[index].modelGroup = .codexMain
            }
        }
        return result
    }

    // Qoder reports used / limit with a localized credit unit. Raycast reports remaining / limit.
    // Only the two numeric fields may enter the history, never the original caption.
    private static func creditMeter(_ caption: String, provider: String) -> [SubscriptionMetric] {
        let parts = caption.split(separator: " ", maxSplits: 3)
        func count(_ value: Substring) -> Double? {
            guard value.count <= 25,
                  value.range(of: #"^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]{1,2})?$"#,
                              options: .regularExpression) != nil else { return nil }
            return Double(value.replacingOccurrences(of: ",", with: ""))
        }
        guard parts.count == 4, parts[1] == "/", let first = count(parts[0]),
              let limit = count(parts[2]), limit > 0 else { return [] }
        if provider == "raycast" {
            guard parts[3] == "credits left" else { return [] }
            return [.init(label: "subscription.metric.credits", value: amount(first)),
                    .init(label: "subscription.metric.allowance", value: amount(limit, unit: "CREDITS"))]
        }
        guard parts[3].range(of: #"^[\p{L}\p{M}]{1,20}(?: [\p{L}\p{M}]{1,20})?$"#,
                             options: .regularExpression) != nil else { return [] }
        return [.init(label: "subscription.metric.budget",
                      value: amount(first, unit: "CREDITS") + " / " + amount(limit, unit: "CREDITS"))]
    }

    private static func mirrors(_ slot: SubscriptionWindow, provider: String, key: String,
                                pool: SubscriptionWindow) -> Bool {
        guard !slot.id.hasPrefix("extra:"), let used = slot.usedPercent, let named = pool.usedPercent,
              slot.windowMinutes == pool.windowMinutes, slot.resetsAt == pool.resetsAt,
              abs(used - named) <= 0.5 else { return false }
        let name = pool.title?.lowercased() ?? ""
        if provider == "antigravity", key.hasPrefix("antigravity-quota-summary-") {
            // Antigravity projects one named pool per family into the positional slots.
            let id = key.lowercased()
            if id.contains("gemini") { return slot.id == "primary" }
            if id.contains("3p") || id.contains("third-party") { return slot.id == "secondary" }
            if name.contains("gemini") { return slot.id == "primary" }
            if name.contains("claude") || name.contains("gpt") { return slot.id == "secondary" }
        }
        // Codex Spark is independent of the general limit even when the numbers happen to match.
        return provider == "codex" && key.hasPrefix("codex-") && name == slot.title?.lowercased()
            && (name.contains("spark") || name.contains("gpt") || name.contains("code review"))
    }

    /// Counters, wallet balances and installation checks can carry placeholder percentages.
    private static func captionOnly(_ item: Row, provider: String, id: String, title: String?,
                                    metrics: inout [SubscriptionMetric]) -> Bool {
        let caption = text(item["resetDescription"]) ?? ""
        if caption.lowercased() == "unlimited" || caption == "No usage data" { return true }
        if provider == "azureopenai", caption.hasPrefix("Deployment:") { return true }
        if provider == "llmman" {
            if let value = amountText(caption) {
                metrics.append(.init(label: "subscription.metric.memory", value: value))
            }
            return true
        }
        if provider == "groq", caption.hasSuffix("/min") {
            if let value = amountText(caption) {
                let label = ["primary": "subscription.metric.requests", "secondary": "subscription.metric.tokens",
                             "tertiary": "subscription.metric.cacheHits"][id]
                if let label { metrics.append(.init(label: label, value: value)) }
            }
            return true
        }
        if provider == "ibmbob", caption.hasSuffix("Bobcoins used") {
            if let value = amountText(caption) { metrics.append(.init(label: "Bobcoins", value: value)) }
            return true
        }
        guard number(item["windowMinutes"]) == nil, date(item["resetsAt"]) == nil else { return false }
        if provider == "minimax", caption.isEmpty, number(item["usedPercent"]) == 0,
           number(item["quotaLimit"]) == nil { return true }
        if provider == "llmproxy", id != "primary" {
            if let value = amountText(caption) {
                metrics.append(.init(label: id == "secondary" ? "subscription.metric.requests" : "subscription.metric.tokens",
                                     value: value))
            }
            return true
        }
        if provider == "deepinfra" {
            // The prefix can contain a free-form suspension reason. Only extract the wallet amount.
            if let range = caption.range(of: #"\$[0-9,.]+ (available|owed) · \$[0-9,.]+ spent this month$"#,
                                         options: .regularExpression) {
                let parts = String(caption[range]).components(separatedBy: " · ")
                let wallet = parts[0]
                if let value = balance(from: wallet) {
                    metrics.append(.init(label: "subscription.metric.balance",
                                         value: wallet.hasSuffix("owed") ? "−" + value : value))
                }
                if let spent = balance(from: parts[1]) {
                    metrics.append(.init(label: "subscription.metric.spend", value: spent, period: "This month"))
                }
            }
            return true
        }
        if provider == "venice" && caption.contains("epoch allocation") { return false }
        // Qoder's organization quota is still measured when exhausted and no counts are available.
        if provider == "qoder" && id == "secondary" { return false }
        guard provider == "deepseek" || provider == "venice"
            || (title?.lowercased() == "balance" && !caption.contains("/") && number(item["quotaLimit"]) == nil)
        else { return false }
        if let value = balance(from: caption) {
            metrics.append(.init(label: "subscription.metric.balance", value: value))
        }
        return true
    }

    // Legacy Synthetic accounts put the next weekly refill on providerCost instead of the window.
    private static func weeklyRecovery(_ item: Row, usage: Row) -> Bool {
        guard let cost = usage["providerCost"] as? Row, text(cost["period"]) == "Weekly",
              number(cost["nextRegenAmount"]) != nil, date(cost["resetsAt"]) == date(item["resetsAt"])
        else { return false }
        return number(item["windowMinutes"]).map { $0 == 10_080 } ?? true
    }

    private static func window(_ item: Row, provider: String, id: String, title: String?,
                               known: Bool, replenishes: Bool) -> SubscriptionWindow? {
        guard flag(item["isSyntheticPlaceholder"]) != true else { return nil }
        // Absent credit pools may be encoded as either 0% or 100%. The explicit denominator wins.
        if ["perplexity", "elevenlabs", "abacus", "ibmbob", "warp"].contains(provider),
           text(item["resetDescription"])?.range(of: #"/\s*0(?:[.,]0+)? (?:credits|bonus|Bobcoins)\b"#,
                                                 options: .regularExpression) != nil { return nil }
        let measured = known && flag(item["usageKnown"]) != false
        let percent = measured ? number(item["usedPercent"]) : nil
        let reset = date(item["resetsAt"])
        // Retain real overage values. A reset-only pool cannot be used to compute pace.
        guard measured ? (percent ?? -1) >= 0 : reset != nil else { return nil }
        var minutes = number(item["windowMinutes"]).flatMap(Int.init(exactly:))
        if let reset, item["windowMinutes"] == nil || item["windowMinutes"] is NSNull {
            // Windsurf's local message counters have no reset. Bedrock uses the local calendar
            // and only reports a monthly meter when a budget exists.
            if provider == "windsurf" {
                if id == "primary" && title?.lowercased() == "daily" { minutes = 1_440 }
                if id == "secondary" && title?.lowercased() == "weekly" { minutes = 10_080 }
            } else if provider == "bedrock", id == "primary", text(item["resetDescription"]) == "Monthly budget",
                      let month = Calendar.current.dateInterval(of: .month, for: reset.addingTimeInterval(-1)),
                      month.end == reset {
                minutes = Int((month.duration / 60).rounded())
            }
        }
        if let reset, calendarMonth(provider: provider, id: id, minutes: minutes, item: item) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
            if let start = calendar.date(byAdding: .month, value: -1, to: reset) {
                minutes = Int((reset.timeIntervalSince(start) / 60).rounded())
            }
        }
        let rolling = number(item["nextRegenPercent"]) != nil || flag(item["isRolling"]) == true
            || title?.localizedCaseInsensitiveContains("rolling") == true
            || (replenishes && (provider != "amp" || text(item["resetDescription"]) != "resets daily"))
            || rollingWindow(provider: provider, id: id, minutes: minutes, item: item)
        return .init(id: id, title: title, usedPercent: percent,
                     windowMinutes: minutes.flatMap { $0 > 0 ? $0 : nil }, resetsAt: reset, isRolling: rolling)
    }

    // Match the pinned provider descriptors. A 30-day duration is literal for other adapters, including Codex.
    private static func calendarMonth(provider: String, id: String, minutes: Int?, item: Row) -> Bool {
        if provider == "copilot" { return item["windowMinutes"] == nil || item["windowMinutes"] is NSNull }
        guard minutes == 43_200 else { return false }
        switch provider {
        case "kimi": return id == kimiMonthlyID
        case "zai": return text(item["resetDescription"]) == "MCP"
        case "notion": return !["Standard", "Select"].contains(text(item["title"]) ?? "")
        case "alibaba", "alibabatokenplan", "claude", "commandcode", "doubao", "kiro",
             "mimo", "ollama", "opencodego", "stepfun": return true
        default: return false
        }
    }

    // CodexBar v0.88.3 uses resetsAt for both the next recovery and a full reset. Only classify lanes
    // documented as rolling. A monthly grant alongside a rolling subscription keeps its own cadence.
    private static func rollingWindow(provider: String, id: String, minutes: Int?, item: Row) -> Bool {
        switch provider {
        case "alibabatokenplan", "qwencloud", "zenmux", "commandcode":
            return minutes == 300 || minutes == 10_080
        case "chutes", "t3chat": return minutes == 240
        case "opencode", "opencodego": return id == "primary" && minutes == 300
        case "synthetic", "factory": return minutes == 300
        case "notion": return id == "primary" && text(item["title"]) == nil
        case "helmcode": return minutes != nil && number(item["quotaLimit"]) == nil
        default: return false
        }
    }

    private static func providerMetrics(provider: String, cost: Row, credits: Row) -> [SubscriptionMetric] {
        var result: [SubscriptionMetric] = []
        let currency = text(cost["currencyCode"])?.uppercased()
        let balance = flag(cost["balanceIsUnavailable"]) == true ? nil : number(cost["balance"])
        let cap = credits["codexCreditLimit"] as? Row
        if let unit = currency, unit != "XXX", currencyCodes.contains(unit) || unit == "CREDITS" || unit == "POINTS" {
            let used = number(cost["used"])
            let limit = number(cost["limit"]) ?? 0
            let period = reportingPeriod(cost["period"])
            if let balance {
                result.append(.init(label: "subscription.metric.balance", value: amount(balance, unit: unit)))
            }
            if let used, limit > 0 {
                result.append(.init(label: "subscription.metric.budget",
                                    value: amount(used, unit: unit) + " / " + amount(limit, unit: unit), period: period))
                if let personal = number(cost["personalUsed"]) {
                    result.append(.init(label: "subscription.metric.personal", value: amount(personal, unit: unit),
                                        period: period))
                }
            } else if let used, provider != "codex", balance == nil || used != 0 {
                let kind = text(cost["period"])?.lowercased() ?? ""
                let prepaid = kind.contains("balance") || kind.contains("prepaid") || provider == "googledeveloper"
                if !prepaid || balance == nil {
                    result.append(.init(label: prepaid ? "subscription.metric.balance" : "subscription.metric.spend",
                                        value: amount(used, unit: unit), period: prepaid ? nil : period))
                }
            }
        }
        if provider == "codex", let cap, let used = number(cap["used"]), let limit = number(cap["limit"]), limit > 0,
           !result.contains(where: { $0.label == "subscription.metric.budget" }) {
            result.append(.init(label: "subscription.metric.budget",
                                value: amount(used, unit: "CREDITS") + " / " + amount(limit, unit: "CREDITS"),
                                period: reportingPeriod(cap["title"])))
        }
        let confirmed = flag(credits["balanceReadSucceeded"]) != false ? number(credits["remaining"]) : nil
        let workspace = flag(credits["balanceIsWorkspace"]) == true ? confirmed : nil
        let remaining = workspace ?? number(cap?["remaining"]) ?? confirmed
        if let remaining, !(currency == "CREDITS" && balance == remaining) {
            result.append(.init(label: "subscription.metric.credits", value: amount(remaining)))
        }
        if let used = number(credits["codexMonthlyCreditsUsed"]) {
            result.append(.init(label: "subscription.metric.monthlyCredits", value: amount(used)))
        }
        return result
    }

    // The CLI serializes OpenAI and Mistral billing histories separately from its generic details.
    // Only project complete counters. Never keep per-model, project or user identifiers.
    private static func usageTotals(provider: String, usage: Row) -> [SubscriptionMetric] {
        func total(_ fields: [Any?]) -> String? {
            var sum = 0
            for field in fields {
                guard let value = number(field).flatMap(Int.init(exactly:)), value >= 0, value <= Int.max - sum
                else { return nil }
                sum += value
            }
            return sum.formatted(.number.locale(Locale(identifier: "en_US")))
        }
        var result: [SubscriptionMetric] = []
        if provider == "openai", let api = usage["openAIAPIUsage"] as? Row,
           let days = number(api["historyDays"]).flatMap(Int.init(exactly:)), (1...366).contains(days),
           let daily = api["daily"] as? [Row], !daily.isEmpty {
            let buckets: [Row]
            if days == 1 {
                // The current UTC bucket may not be the last entry. The CLI uses [start, end).
                guard let measured = date(api["updatedAt"]) ?? date(usage["updatedAt"]) else { return [] }
                buckets = daily.filter {
                    guard let start = date($0["startTime"]), let end = date($0["endTime"]) else { return false }
                    return start <= measured && measured < end
                }
                guard !buckets.isEmpty else { return [] }
            } else {
                buckets = Array(daily.suffix(days))
            }
            let period = days == 1 ? "Today" : "Last \(days) days"
            for (field, label) in [("totalTokens", "subscription.metric.tokens"), ("requests", "subscription.metric.requests")] {
                if let value = total(buckets.map { $0[field] }) {
                    result.append(.init(label: label, value: value, period: period))
                }
            }
        }
        if provider == "mistral", let api = usage["mistralUsage"] as? Row {
            if let unit = text(api["currency"])?.uppercased(), currencyCodes.contains(unit), unit != "XXX",
               let cost = number(api["totalCost"]), cost >= 0 {
                result.append(.init(label: "subscription.metric.spend", value: amount(cost, unit: unit), period: "This month"))
            }
            if let tokens = total([api["totalInputTokens"], api["totalOutputTokens"], api["totalCachedTokens"]]) {
                result.append(.init(label: "subscription.metric.tokens", value: tokens, period: "This month"))
            }
            if let credits = api["credits"] as? Row, let unit = text(credits["currency"])?.uppercased(),
               currencyCodes.contains(unit), unit != "XXX", let wallet = number(credits["walletAmount"]),
               let notes = number(credits["creditNotesAmount"]), let used = number(credits["ongoingUsageBalance"]),
               (wallet + notes - used).isFinite {
                result.append(.init(label: "subscription.metric.balance", value: amount(max(0, wallet + notes - used), unit: unit)))
            }
        }
        return result
    }

    // Cost periods are arbitrary provider text. Only carry unambiguous intervals through to the UI.
    private static func reportingPeriod(_ raw: Any?) -> String? {
        guard let value = text(raw), value.count <= 50 else { return nil }
        let period = #"today|yesterday|daily|weekly|monthly|quarterly|yearly|annual|all time|(?:current )?billing (?:period|cycle)"#
            + #"|monthly (?:cap|credit limit)"#
            + #"|(?:this|last|current|previous) (?:day|week|month|quarter|year)|(?:last |past )?[1-9][0-9]{0,2} (?:hours?|days?|weeks?|months?)"#
            + #"|今天|昨天|本周|上周|本月|上月|本季度|今年|过去 ?[1-9][0-9]{0,2} ?天"#
        let allowed = #"(?i)^(?:"# + period + #")(?: \(partial\)| · attributed| \(UTC\)| \(API key\))?$"#
        return value.range(of: allowed, options: .regularExpression) == nil ? nil : value
    }

    private static func amount(_ value: Double, unit: String? = nil) -> String {
        let monetary = unit != nil && unit != "CREDITS" && unit != "POINTS"
        let digits = monetary ? (value != 0 && abs(value) < 0.01 ? 2...8 : 2...2) : 0...4
        let formatted = value.formatted(.number.precision(.fractionLength(digits))
            .locale(Locale(identifier: "en_US")))
        guard let unit else { return formatted }
        switch unit {
        case "USD": return "$" + formatted
        case "CREDITS": return formatted + " credits"
        case "POINTS": return formatted + " points"
        default: return formatted + " " + unit
        }
    }

    private static func balance(from description: String) -> String? {
        // DeepSeek appends either a paid/granted breakdown or a link. Only retain the leading amount.
        let raw = description.replacingOccurrences(of: #"(?i)^balance:?\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "CN¥", with: "¥").replacingOccurrences(of: "US$", with: "$")
            .components(separatedBy: " · ")[0]
        guard let prefix = raw.range(of: #"^(?:[$¥￥€£₹]|[A-Z]{3}\s*)-?[0-9][0-9,.]*(?=\s|$)"#,
                                     options: .regularExpression) else { return amountText(raw) }
        return amountText(String(raw[prefix]))
    }

    private static func accountKey(_ provider: String, row: Row, usage: Row) -> String? {
        let identity = usage["identity"] as? Row ?? [:]
        if let source = text(identity["providerID"]), source != provider { return nil }
        let owner = text(identity["accountID"]) ?? text(usage["accountID"])
        let email = (text(identity["accountEmail"]) ?? text(usage["accountEmail"]))?.lowercased()
        let org = text(identity["accountOrganization"]) ?? text(usage["accountOrganization"])
        let label = owner == nil && email == nil ? text(row["account"]) : nil
        // Organization alone can mean a plan name, an IDE name or even the next billing date.
        guard owner != nil || email != nil || label != nil else { return nil }
        return digest([provider, owner ?? "", email ?? "", org ?? "", label ?? ""])
    }

    private static func digest(_ fields: [String]) -> String {
        let bytes = fields.map { String($0.utf8.count) + ":" + $0 }.joined().utf8
        return SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    private static func providerID(_ raw: Any?) -> String? {
        guard let id = text(raw), (1...64).contains(id.utf8.count), !id.hasPrefix("-"),
              id.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
        return id
    }

    private static func number(_ raw: Any?) -> Double? {
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    private static func flag(_ raw: Any?) -> Bool? {
        guard let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    private static func date(_ raw: Any?) -> Date? {
        guard let value = text(raw) else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    private static func text(_ raw: Any?) -> String? {
        guard let value = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func title(_ raw: Any?) -> String? {
        guard let value = text(raw), value.count <= 100,
              value.range(of: #"(?i)@|://|[\p{Cc}\p{Cf}]|\b(?:bearer|secret|password|cookie|api[ -]?key|sk-|gh[pousr]_)|[\w-]{32,}"#,
                          options: .regularExpression) == nil else { return nil }
        return value
    }

    // Detail rows are free-form and can include account names, links, keys and diagnostics. Accept only
    // quantitative labels and amounts, never section titles, secondary captions or plain status messages.
    private static let currencyCodes = Set(Locale.Currency.isoCurrencies.map(\.identifier))
    private static let units: Set<Substring> = [
        "k", "m", "b", "t", "h", "d", "s", "min", "mins", "day", "days", "hour", "hours",
        "token", "tokens", "points", "units", "credit", "credits", "requests", "queries", "calls", "messages",
        "hc", "diem", "kwh", "flows", "characters", "predictions", "images", "runs", "seats", "hrs",
        "prompts", "tasks", "videos", "seconds", "minutes", "gb", "mb", "kb", "used", "of", "left",
        "req", "tok", "cache", "bobcoins", "ms",
        "remaining", "available", "free", "paid", "granted", "total", "unlimited", "万", "亿", "次", "元"
    ]
    private static let labels: Set<Substring> = units.union([
        "usage", "cost", "costs", "price", "spend", "spent", "spending", "budget", "balance", "cap", "limit",
        "quota", "allowance", "charged", "prepaid", "consumed", "consumption", "grants", "added", "input", "output",
        "pending", "debit", "purchased", "bonus", "reserved", "plan", "member", "shared", "lifetime", "window",
        "cached", "cache", "read", "write", "current", "this", "last", "next", "week", "month", "year", "today",
        "yesterday", "monthly", "weekly", "daily", "annual", "period", "billing", "cycle", "session", "extra",
        "included", "additional", "premium", "on", "demand", "overage", "personal", "team", "workspace", "pool",
        "live", "est", "estimated", "approx", "partial", "utc", "usd", "余额", "用量", "额度", "请求", "费用",
        "reviews", "loaded", "stored", "tts", "audio", "agent", "orb", "individual", "reset",
        "gpu", "time", "billable", "inference", "amount", "gross", "attributed", "above", "subscription",
        "rollover", "top", "up", "usable", "bank", "cash", "actual", "overages", "your"
    ])

    private static func metricLabel(_ value: Any?) -> String? {
        guard let label = title(value), label.count <= 60 else { return nil }
        if ["plan", "team", "member", "workspace", "model"].contains(label.lowercased()) { return nil }
        if ["account balance", "rest of organization", "avg decision", "all-time key usage",
            "key spending limit", "request quota", "billing remaining", "rate-limit remaining",
            "grok build", "grok chat", "grok imagine", "grok app builder"].contains(label.lowercased()) {
            return label
        }
        let words = label.lowercased().split { !$0.isLetter }
        guard !words.isEmpty, words.allSatisfy(labels.contains),
              label.range(of: #"[0-9]{5,}"#, options: .regularExpression) == nil else { return nil }
        return label
    }

    private static func amountText(_ value: Any?) -> String? {
        // The en_US currency formatter used by the SiliconFlow console emits CN¥ for CNY.
        guard let amount = title(value)?.replacingOccurrences(of: #"[\p{Zs}]+"#, with: " ", options: .regularExpression),
              amount.contains(where: \.isNumber),
              amount.range(of: #"^[\p{L}\p{N}\p{Sc}., '+%≈<>≤≥≃/~:·()−–-]+$"#, options: .regularExpression) != nil,
              amount.replacingOccurrences(of: "CN¥", with: "CNY ").lowercased().split(whereSeparator: { !$0.isLetter }).allSatisfy({
                  units.contains($0) || currencyCodes.contains($0.uppercased())
              }) else { return nil }
        return amount
    }
}

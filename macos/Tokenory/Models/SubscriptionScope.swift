// [INPUT]: Provider IDs from the subscription catalog and usage snapshots.
// [OUTPUT]: Explicit local tool, provider and model family filters for the selected quota window.
// [POS]: A match describes activity on this Mac, never proof of the account charged.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

/// Closed set shared with subscription_usage.rs. Never forward a service's free-form label to SQLite.
enum SubscriptionModelGroup: String, Codable, Sendable {
    case gemini, claudeGpt, opus, sonnet, fable, spark, codexMain

    static func match(provider: String, key: String, title: String?) -> Self? {
        switch (provider, key) {
        case ("antigravity", "primary") where title == "Gemini Models": return .gemini
        case ("antigravity", "secondary") where title == "Claude and GPT": return .claudeGpt
        case ("antigravity", _):
            let normalized = key.lowercased().replacingOccurrences(of: "_", with: "-")
            let cadence = ["-session", "-5h", "-5-hour", "-five hour", "-five-hour", "-weekly"]
            guard let suffix = cadence.first(where: normalized.hasSuffix) else { return nil }
            switch normalized.dropLast(suffix.count) {
            case "antigravity-quota-summary-gemini": return .gemini
            case "antigravity-quota-summary-3p", "antigravity-quota-summary-third-party",
                 "antigravity-quota-summary-claude-gpt": return .claudeGpt
            default: return nil
            }
        case ("codex", "codex-spark"), ("codex", "codex-spark-weekly"): return .spark
        case ("claude", _):
            // A generic "tertiary" label can mean different models on different Claude plans.
            let prefix = "claude-weekly-scoped-"
            let name: String
            if key.hasPrefix(prefix) { name = String(key.dropFirst(prefix.count)) }
            else if key == "tertiary", let title { name = title.lowercased() }
            else { return nil }
            let parts = name.split { !$0.isLetter }
            let families = parts.compactMap { Self(rawValue: String($0)) }.filter { [.opus, .sonnet, .fable].contains($0) }
            guard families.count == 1, parts.allSatisfy({ ["claude", "opus", "sonnet", "fable", "only"].contains($0) })
            else { return nil }
            return families.first
        default: return nil
        }
    }
}

struct SubscriptionScope: Equatable, Hashable, Sendable {
    let clients: [String]
    let providers: [String]
    var modelGroup: SubscriptionModelGroup?

    func matching(_ window: SubscriptionWindow?) -> Self {
        Self(clients: clients, providers: providers, modelGroup: window?.modelGroup)
    }

    static func local(for provider: String) -> Self? {
        let id = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch id {
        // Filter out explicit third-party endpoints (e.g. Azure in the Codex CLI).
        case "codex": return Self(clients: ["codex"], providers: ["openai", "openai-codex", "openai_codex"])
        case "claude": return Self(clients: ["claude"], providers: ["anthropic"])
        case "antigravity": return tools("antigravity", "antigravity-cli")
        case "devin": return tools("devin-cli", "devin-desktop")
        case "factory": return tools("droid")
        case "jetbrains": return tools("junie")
        case "kilo": return tools("kilocode", "kilo")
        case "mimo": return tools("micode")
        case "qwencloud", "qwen-cloud": return tools("qwen")
        case "traecn", "trae-cn": return tools("trae", "trae-cli")
        // CodexBar retains the ID "cursor" after the Grok Build rename. The
        // separate "grok" provider corresponds to logs from the xAI CLI.
        case "amp", "codebuff", "commandcode", "copilot", "cursor", "gemini",
             "grok", "kimi", "kiro", "pi", "warp", "workbuddy", "zed":
            return tools(id)

        // Shared clients can call unrelated endpoints. Select the specific
        // gateway or plan rather than every model run inside that client.
        case "opencode": return endpoints("opencode", "opencode-zen")
        case "opencodego", "opencode-go": return endpoints("opencode-go")
        case "clinepass", "cline-pass": return endpoints("cline-pass")
        case "alibaba", "alibaba-coding-plan": return endpoints("alibaba-coding-plan", "alibaba-coding-plan-cn")
        case "alibabatokenplan", "alibaba-token-plan": return endpoints("alibaba-token-plan", "alibaba-token-plan-cn")
        case "minimax": return endpoints("minimax-coding-plan", "minimax-cn-coding-plan")
        case "stepfun": return endpoints("stepfun-step-plan", "stepfun-ai-step-plan")
        case "zai": return endpoints("zai-coding-plan", "zhipuai-coding-plan")
        case "ollama": return endpoints("ollama-cloud")
        case "devpass": return endpoints("llmgateway")
        case "doubao": return endpoints("volcengine", "volcengine-coding-plan")
        case "azureopenai", "azure-openai": return endpoints("azure", "azure-ai", "azure-openai", "azure/openai")
        case "vertexai", "vertex-ai": return endpoints("google-vertex", "google-vertex-anthropic", "vertex-ai", "vertex")
        case "bedrock": return endpoints("amazon-bedrock", "bedrock")
        case "deepseek": return endpoints("deepseek", "deepseek-ai")
        case "fireworks": return endpoints("fireworks-ai", "fireworks")
        case "mistral": return endpoints("mistral", "mistralai")
        case "munito": return endpoints("munito", "munito-eu")
        case "siliconflow": return endpoints("siliconflow", "siliconflow-cn")
        case "abliteration": return endpoints("abliteration-ai")
        case "abacus", "aiand", "aixy", "chutes", "deepinfra", "groq", "huggingface",
             "hyper", "longcat", "neuralwatt", "nous", "openrouter", "perplexity",
             "poe", "sakana", "synthetic", "trustedrouter", "venice", "vercel", "zenmux":
            return endpoints(id)
        default:
            // OpenAI, Claude Platform, xAI and Moonshot API usage cannot be
            // isolated by vendor: subscribed tools also emit these vendor IDs.
            // Unknown providers likewise need an explicit choice of local tool.
            return nil
        }
    }

    private static func tools(_ ids: String...) -> Self {
        Self(clients: ids, providers: [])
    }

    private static func endpoints(_ ids: String...) -> Self {
        // Some parsers preserve the catalog spelling. Others use
        // tokens-core's canonical_provider, which maps hyphens to underscores.
        let aliases = ids.flatMap { id in
            id.contains("-") ? [id, id.replacingOccurrences(of: "-", with: "_")] : [id]
        }
        return Self(clients: [], providers: aliases)
    }
}

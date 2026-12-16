// [INPUT]: 接收工具、提供方或模型标识，读取品牌资源。
// [OUTPUT]: 提供品牌图标，并为 Kubai 控件保留动效资源名。
// [POS]: 每个图标共用一次品牌匹配结果来绘制图像和底色。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

enum BrandKind { case tool, provider, model }

enum Brand {
    static let toolSlugs: [String: String] = [
        "amp": "amp", "antigravity": "antigravity", "antigravity-cli": "antigravity",
        "claude": "claude", "cline": "cline", "codebuddy": "codebuddy", "codebuff": "codebuff",
        "codex": "openai", "commandcode": "commandcode", "copilot": "githubcopilot",
        "crush": "crush", "cursor": "cursor", "devin-cli": "devin", "devin-desktop": "devin",
        "droid": "droid", "fx": "fx", "gemini": "geminicli", "goose": "goose", "grok": "grok",
        "hermes": "hermesagent", "jcode": "jcode", "junie": "junie", "kilocode": "kilocode",
        "kimi": "kimi", "kiro": "kiro", "micode": "xiaomimimo", "mux": "mux",
        "openclaw": "openclaw", "opencode": "opencode", "opencodereview": "alibaba",
        "pi": "pi", "qwen": "qwen", "roocode": "roocode", "trae": "trae", "trae-cli": "trae", "warp": "warp",
        "workbuddy": "workbuddy", "zcode": "zai", "zed": "zed",
    ]
    // 尚无核实的品牌素材；字母图标不冒充其他项目的品牌。
    // nicepkg/kilo 与 Kilo-Org/kilocode 是不同项目。
    static let toolSymbols = ["kilo": "k.square", "reasonix": "r.square", "paseo": "p.square", "orca": "o.square"]
    static let originalSlugs: Set<String> = ["codebuff", "crush", "droid", "fx", "jcode", "mux", "warp", "zed"]
    static let providerOriginalSlugs = Set(ProviderBrand.all.values.filter(\.original).map(\.icon))
    private static let providerAliases = [
        "anthropic": "claude", "google": "gemini", "moonshot": "kimi", "zhipu": "zai", "github": "githubcopilot",
        "xiaomi": "xiaomimimo", "meta": "meta", "amazon": "aws", "microsoft": "microsoft", "apple": "apple", "devin": "devin",
        "cognition": "devin",
    ]
    private static let modelRules: [([String], String)] = [
        (["composer", "cursor"], "cursor"),
        (["claude", "anthropic", "fable", "mythos", "sonnet", "opus", "haiku"], "claude"),
        (["gpt", "codex", "openai", "o1-", "o3-", "o4-"], "openai"),
        (["gemma"], "gemma"), (["gemini"], "gemini"), (["deepseek"], "deepseek"),
        (["kimi", "moonshot", "k2p", "k2-", "k2.", "k3"], "kimi"),
        (["glm", "chatglm", "z-ai", "zai"], "zai"), (["grok", "x-ai", "xai"], "grok"),
        (["qwen"], "qwen"), (["minimax"], "minimax"), (["mimo", "xiaomi"], "provider-xiaomi"),
        (["llama"], "meta"), (["mistral", "magistral", "devstral"], "mistral"),
        (["nemotron", "nvidia"], "nvidia"), (["step-", "stepfun"], "stepfun"),
        (["hy3", "hunyuan"], "hunyuan"), (["longcat"], "longcat"),
        (["ling-", "inclusionai"], "antgroup"), (["arcee", "trinity"], "arcee"),
        (["swe-2", "devin", "cognition"], "devin"),
        (["swe-1", "windsurf"], "windsurf"), (["doubao", "ark-"], "doubao"),
        (["ernie", "wenxin", "cobuddy"], "wenxin"), (["nous", "hermes"], "nousresearch"),
        (["perplexity", "sonar"], "perplexity"), (["openrouter"], "openrouter"),
        (["fireworks"], "fireworks"), (["cloudflare"], "cloudflare"),
        (["bedrock"], "bedrock"), (["azure"], "azure"), (["aws"], "aws"),
        (["baidu"], "baidu"), (["bytedance"], "bytedance"), (["volcengine"], "volcengine"),
        (["ollama", ":mlx"], "ollama"),
    ]

    // Match the original tokens.ci ModelIcon treatment and ordered model rules.
    static func slug(_ name: String, kind: BrandKind) -> String? {
        let id = name.lowercased()
        if kind == .tool {
            return toolSlugs[id]
        }
        if kind == .provider {
            if id == "xiaomi" { return "provider-xiaomi" }
            if let slug = providerAliases[id] { return slug }
            if let brand = ProviderBrand.all[id] { return brand.icon }
        }
        if id.hasPrefix("accounts/fireworks") { return "fireworks" }
        if id.hasPrefix("@cf/") { return "cloudflare" }
        return modelRules.first { needles, _ in needles.contains { id.contains($0) } }?.1
    }

    @MainActor static func image(_ name: String, kind: BrandKind, slug: String? = nil) -> NSImage {
        if let id = slug ?? self.slug(name, kind: kind) {
            return NativeImage.asset(
                "Brand-" + id, size: 14, template: !originalSlugs.contains(id) && !providerOriginalSlugs.contains(id))
        }
        let fallback =
            kind == .tool ? (toolSymbols[name.lowercased()] ?? "app.dashed") : kind == .provider ? "building.2" : "cube"
        return NSImage(systemSymbolName: fallback, accessibilityDescription: nil) ?? NSImage()
    }
}

@MainActor enum NativeImage {
    static func asset(_ name: String, size: CGFloat, template: Bool) -> NSImage {
        guard let icon = NSImage(named: name)?.copy() as? NSImage else { return NSImage() }
        icon.size = .init(width: size, height: size)
        icon.isTemplate = template
        if name.hasPrefix("Line-") || name.hasPrefix("Duo-") { IconMotion.identify(icon, as: name) }
        return icon
    }
}

final class BrandIcon: NSImageView {
    private let side: CGFloat
    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }
    init(name: String, kind: BrandKind, size: CGFloat = 14) {
        side = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        let slug = Brand.slug(name, kind: kind)
        image = Brand.image(name, kind: kind, slug: slug)
        imageScaling = .scaleProportionallyUpOrDown
        if let slug, Brand.providerOriginalSlugs.contains(slug) {
            wantsLayer = true
            layer?.cornerRadius = 2
            layer?.backgroundColor = NSColor.white.cgColor
        }
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

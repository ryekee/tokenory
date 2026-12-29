// [INPUT]: 读取 UsageRecord、官方费率、按工具区分的模型别名和 SQLite 账本。
// [OUTPUT]: 提供价格快照、逐请求及订阅等价估算、明细有效单价、按模型归档的上下文分档和缓存净节省。别名按快照保留原始 ID 和官方定价规则，首次补价前备份。
// [POS]: 全量刷新覆盖历史模型，普通扩价仅为待计价且未匹配工具别名的模型按需加载本地价格索引。保存可追溯的计价依据。重估预览依次读取筛选后的原始记录，仅在用户确认后写入账本。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    db::{advance_revision, put_record, Database},
    pricing_aliases::AliasFeed,
    queries::Filter,
    usage::UsageRecord,
};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use tokens_core::pricing::{
    lookup::{compute_cost_breakdown, compute_cost_breakdown_for_snapshot, CostBreakdown},
    ModelPricing, PricingService,
};
const COMPACTOR_REFERENCE: &str = "GPT-6 Luna reference (user-selected)";
const AUTO_REVIEW: &str = "codex-auto-review";
const TOKENS_CI_REFERENCE: &str = "tokens.ci export reference";
const STEPFUN_FREE: &str = "stepfun/step-3.5-flash:free";
const MIMO_V2_PRO_SOURCE: &str = "https://mimo.xiaomi.com/mimo-v2-pro";

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PriceEntry {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub remote_policy: Option<crate::remote_pricing::RemotePolicy>,
    #[serde(default)]
    pub schedule: Option<String>,
    pub provider: String,
    pub model: String,
    pub matched_key: String,
    pub source: String,
    pub assumption: String,
    pub explicit_free: bool,
    pub allow_fast: bool,
    pub rates: ModelPricing,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PriceSnapshot {
    pub created_at: String,
    pub entries: Vec<PriceEntry>,
    // Older snapshots contain materialized aliases. New snapshots keep the tool
    // scope and revision, so replacing a feed never changes an archived quote.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) aliases: Option<AliasFeed>,
    // Official source and canonical model identify a rule across verified aliases.
    #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
    pub(crate) context_tiers: std::collections::BTreeMap<String,
        std::collections::BTreeMap<String, crate::remote_pricing::ContextTier>>,
}
impl PriceSnapshot {
    pub fn new(entries: Vec<PriceEntry>) -> Self {
        Self {
            created_at: chrono::Utc::now().to_rfc3339(),
            entries,
            aliases: None,
            context_tiers: Default::default(),
        }
    }
    pub(crate) fn context_tier(&self, entry: &PriceEntry) -> Option<&crate::remote_pricing::ContextTier> {
        entry.remote_policy.as_ref()?;
        self.context_tiers.get(&entry.source)?.get(&entry.matched_key)
    }
    pub fn deepseek_reference() -> Self {
        Self::new([
            ("deepseek-flash", 0.3, 1.2, 0.006),
            ("deepseek-v4-flash", 0.3, 1.2, 0.006),
            ("deepseek-v4-flash-vision-exp", 0.3, 1.2, 0.006),
            ("deepseek-v4-pro", 1.32, 3.96, 0.044),
        ].into_iter().map(|(model, input, output, cache)| PriceEntry {
            remote_policy: None,
            schedule: Some("deepseek-cn-2026-v1".into()),
            provider: "deepseek".into(), model: model.into(), matched_key: model.into(),
            source: "https://api-docs.deepseek.com/quick_start/pricing/".into(),
            assumption: "Official USD rates verified 2026-11-05; Beijing peak/off-peak schedule and 2026 public holidays; current-rate estimate, not historical billing".into(),
            explicit_free: false, allow_fast: false,
            rates: ModelPricing { input_cost_per_token: Some(input / 1e6), output_cost_per_token: Some(output / 1e6), cache_read_input_token_cost: Some(cache / 1e6), ..Default::default() },
        }).collect())
    }
    pub fn bundled_reference() -> Self {
        let mut snapshot = Self::bundled_base();
        snapshot.aliases = Some(AliasFeed::bundled().clone());
        snapshot
    }
    fn bundled_base() -> Self {
        let mut p = Self::deepseek_reference();
        // Explicit published model IDs only. Provider matching is done before pricing.
        for (model, input, output, cache) in [
            ("claude-fable-5-1", 10., 50., 0.25),
            ("claude-mythos-5-1", 10., 50., 0.25),
            ("claude-fable-5", 10., 50., 1.),
            ("claude-mythos-5", 10., 50., 1.),
            ("claude-opus-5-5", 4., 20., 0.2),
            ("claude-sonnet-5-5", 2., 10., 0.1),
            ("claude-opus-5", 5., 25., 0.5),
            ("claude-opus-4-8", 5., 25., 0.5),
            ("claude-opus-4-7", 5., 25., 0.5),
            ("claude-opus-4-6", 5., 25., 0.5),
            ("claude-opus-4-5", 5., 25., 0.5),
            ("claude-opus-4-1", 15., 75., 1.5),
            ("claude-opus-4", 15., 75., 1.5),
            ("claude-sonnet-5", 2., 10., 0.2),
            ("claude-sonnet-4-6", 3., 15., 0.3),
            ("claude-sonnet-4-5", 3., 15., 0.3),
            ("claude-sonnet-4", 3., 15., 0.3),
            ("claude-haiku-4-5", 1., 5., 0.1),
            ("claude-haiku-4-5-20251001", 1., 5., 0.1),
            ("claude-3-5-haiku-20241022", 0.8, 4., 0.08),
        ] {
            p.entries.push(PriceEntry { remote_policy: None, schedule: None, provider: "anthropic".into(), model: model.into(), matched_key: model.into(),
                source: "https://platform.claude.com/docs/en/about-claude/pricing".into(),
                assumption: "Official standard USD API rates verified 2026-11-05; current-rate estimate, not historical billing".into(),
                explicit_free: false, allow_fast: false,
                rates: ModelPricing { input_cost_per_token: Some(input/1e6), output_cost_per_token: Some(output/1e6), cache_read_input_token_cost: Some(cache/1e6), cache_creation_input_token_cost: Some(input*1.25/1e6), ..Default::default() },
            });
        }
        for (model, input, output, cache, tiered) in [
            ("gpt-6.2-astra", 8., 40., 0.4, true),
            ("gpt-6.2-sol", 2., 10., 0.1, true),
            ("gpt-6-astra", 10., 50., 1., true),
            ("gpt-6.1-sol", 2., 10., 0.1, true),
            ("gpt-6.1-terra", 1., 5., 0.05, true),
            ("gpt-6-luna", 0.1, 0.5, 0.01, true),
            ("gpt-6-sol", 2., 10., 0.2, true),
            ("gpt-5.6-sol", 4., 20., 0.4, true),
            ("gpt-5.6-terra", 2., 12., 0.2, true),
            ("gpt-5.6-luna", 0.2, 1.2, 0.02, true),
            ("gpt-5.5", 5., 30., 0.5, true),
            ("gpt-5.4", 2.5, 15., 0.25, true),
            ("gpt-5.4-mini", 0.75, 4.5, 0.075, false),
            ("gpt-5.3-codex", 1.75, 14., 0.175, false),
            ("gpt-5.2-codex", 1.75, 14., 0.175, false),
            ("gpt-5.1-codex-mini", 0.25, 2., 0.025, false),
        ] {
            p.entries.push(PriceEntry { remote_policy: None, schedule: None, provider: "openai".into(), model: model.into(), matched_key: model.into(),
                source: "https://developers.openai.com/api/docs/pricing".into(),
                assumption: if model.starts_with("gpt-6.2-") {
                    "Official USD API rates verified 2026-11-18; full-request long-context tiers; Fast 2x; Ultrafast 3x before 2027-03-01 Pacific, then 6x, based on snapshot date; cache-write retention not available; current-rate estimate, not historical billing"
                } else {
                    "Official standard USD API rates verified 2026-11-05; full-request long-context tiers; current-rate estimate, not historical billing"
                }.into(),
                explicit_free: false, allow_fast: false,
                rates: ModelPricing { input_cost_per_token: Some(input/1e6), output_cost_per_token: Some(output/1e6), cache_read_input_token_cost: Some(cache/1e6),
                    input_cost_per_token_above_272k_tokens: tiered.then_some(input*2./1e6),
                    output_cost_per_token_above_272k_tokens: tiered.then_some(output*1.5/1e6),
                    cache_read_input_token_cost_above_272k_tokens: tiered.then_some(cache*2./1e6),
                    ..Default::default() },
            });
        }
        for model in [
            "swe-2-flash",
            "swe-2-flash-medium",
            "swe-2-flash-high",
            "swe-2-flash-max",
        ] {
            p.entries.push(PriceEntry {
            remote_policy: None,
                schedule: None, provider: "devin".into(), model: model.into(),
                matched_key: "swe-2-flash".into(),
                source: "https://docs.devin.ai/desktop/models".into(),
                assumption: "Official USD list rates verified 2026-11-13; equivalent usage estimate, not quota consumption or billing; self-serve promotional free period through 2026-12-04T18:00:00Z is not applied".into(),
                explicit_free: false, allow_fast: false,
                rates: ModelPricing {
                    input_cost_per_token: Some(0.10e-6),
                    cache_read_input_token_cost: Some(0.01e-6),
                    cache_creation_input_token_cost: Some(0.125e-6),
                    output_cost_per_token: Some(0.50e-6),
                    ..Default::default()
                },
            });
        }
        p.entries.extend(Self::openclaw_references());
        p.entries.push(PriceEntry {
            remote_policy: None,
            schedule: None, provider: "devin".into(), model: "compactor".into(),
            matched_key: "gpt-6-luna".into(), source: COMPACTOR_REFERENCE.into(),
            assumption: "User-selected reference estimate (2026-11-13): Devin compactor uses GPT-6 Luna standard USD rates from https://developers.openai.com/api/docs/pricing; actual underlying model version is unconfirmed; not an actual charge".into(),
            explicit_free: false, allow_fast: false,
            rates: ModelPricing { input_cost_per_token: Some(0.10e-6), cache_read_input_token_cost: Some(0.01e-6), output_cost_per_token: Some(0.50e-6), ..Default::default() },
        });
        // A fixed standard-equivalent estimate for the approval reviewer, independent of its requested speed.
        p.entries.push(PriceEntry {
            remote_policy: None,
            schedule: None, provider: "openai".into(), model: AUTO_REVIEW.into(), matched_key: AUTO_REVIEW.into(),
            source: TOKENS_CI_REFERENCE.into(),
            assumption: "Fixed standard-equivalent USD reference from tokens.ci exports (2026-11-06), including Fast and Ultrafast; no speed multiplier; not an OpenAI tariff or charge".into(),
            explicit_free: false, allow_fast: true,
            rates: ModelPricing {
                input_cost_per_token: Some(0.25e-6),
                cache_read_input_token_cost: Some(0.03e-6),
                output_cost_per_token: Some(2e-6),
                ..Default::default()
            },
        });
        p
    }
    fn openclaw_references() -> Vec<PriceEntry> {
        let mut entries = Vec::new();
        for (model, source, input, output, cache, terms) in [
            ("mimo-v2-pro", MIMO_V2_PRO_SOURCE, 1., 3., 0.2,
             "Archived launch USD list rates; per-request input above 256K costs 2x; cache write promotion"),
            ("mimo-v2.5-pro", "https://mimo.mi.com/docs/en-US/price/pay-as-you-go", 0.435, 0.87, 0.0036,
             "Archived USD real-time API list rates effective 2026-05-27; cache write promotion"),
        ] {
            for provider in ["xiaomi", "xiaomi-tp"] {
                let basis = if provider == "xiaomi-tp" {
                    format!("{terms}; Xiaomi Token Plan usage at first-party API-equivalent rates, not subscription charges")
                } else { terms.to_string() };
                entries.push(PriceEntry {
                    remote_policy: None, schedule: None, provider: provider.into(), model: model.into(),
                    matched_key: model.into(), source: source.into(), assumption: basis,
                    explicit_free: false, allow_fast: false,
                    rates: ModelPricing {
                        input_cost_per_token: Some(input / 1e6), output_cost_per_token: Some(output / 1e6),
                        cache_read_input_token_cost: Some(cache / 1e6),
                        cache_creation_input_token_cost: Some(0.), ..Default::default()
                    },
                });
            }
        }
        entries.push(PriceEntry {
            remote_policy: None, schedule: None, provider: "openrouter".into(), model: STEPFUN_FREE.into(),
            matched_key: STEPFUN_FREE.into(), source: "https://openrouter.ai/stepfun/step-3.5-flash:free/pricing".into(),
            assumption: "OpenRouter explicitly lists this free route at zero USD".into(),
            explicit_free: true, allow_fast: false,
            rates: ModelPricing {
                input_cost_per_token: Some(0.), output_cost_per_token: Some(0.),
                cache_read_input_token_cost: Some(0.), cache_creation_input_token_cost: Some(0.),
                ..Default::default()
            },
        });
        entries
    }
    pub fn validate(&self) -> Result<()> {
        let mut seen = std::collections::HashSet::new();
        for e in &self.entries {
            ensure!(
                e.schedule.is_none()
                    || (e.schedule.as_deref() == Some("deepseek-cn-2026-v1")
                        && (e.provider == "deepseek"
                            || (matches!(e.provider.as_str(), "unknown" | "_session")
                                && e.source
                                    == "https://api-docs.deepseek.com/quick_start/pricing/"))),
                "unsupported price schedule"
            );
            ensure!(
                !e.provider.is_empty()
                    && !e.model.is_empty()
                    && !e.source.is_empty()
                    && !e.assumption.is_empty(),
                "price requires provider, model, source and assumption"
            );
            ensure!(
                seen.insert((&e.provider, &e.model)),
                "duplicate model/provider price"
            );
            let value = serde_json::to_value(&e.rates)?;
            for n in value
                .as_object()
                .context("price rates must be an object")?
                .values()
                .filter(|n| !n.is_null())
            {
                let n = n.as_f64().context("price must be a number")?;
                ensure!(
                    n.is_finite() && n >= 0.,
                    "rates must be finite and nonnegative"
                );
                ensure!(
                    !e.explicit_free || n == 0.,
                    "free price must have zero rates"
                );
            }
        }
        Ok(())
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Estimate {
    pub cost: Option<f64>,
    pub cache_savings_usd: Option<f64>,
    pub basis: String,
    pub reason: Option<String>,
}
fn normalize_route<'a>(provider: &str, model: &'a str) -> &'a str {
    if provider == "openrouter"
        && model.strip_suffix(":free").is_some_and(|base| base.trim_end() == "stepfun/step-3.5-flash")
    {
        STEPFUN_FREE
    } else {
        model
    }
}
pub fn estimate(source: &str, r: &UsageRecord, p: &PriceSnapshot) -> Estimate {
    quote(source, r, p).0
}

struct AppliedCharges<'a> {
    entry: &'a PriceEntry,
    costs: CostBreakdown,
    multiplier: f64,
}

fn official_entry(e: &PriceEntry) -> bool {
    e.model == e.matched_key && !e.explicit_free
        && crate::remote_pricing::official_source(&e.provider, &e.source)
}

fn legacy_antigravity_alias(e: &PriceEntry) -> bool {
    e.model != e.matched_key && e.assumption.contains("; Antigravity ")
}

fn quote<'a>(
    source: &str,
    r: &UsageRecord,
    p: &'a PriceSnapshot,
) -> (Estimate, Option<AppliedCharges<'a>>) {
    let unknown = |reason: &str| (Estimate {
        cost: None,
        cache_savings_usd: None,
        basis: String::new(),
        reason: Some(reason.into()),
    }, None);
    if r.metadata["modelAttributionConflicted"].as_bool() == Some(true) {
        return unknown("conflicting model identity");
    }
    let review_export = source == "tokens-ci"
        && r.client == "codex"
        && r.model == AUTO_REVIEW
        && r.provider == "unknown";
    // Keep historical exact entries eligible. A spelling of an official free route can
    // be resolved even before the next scan adds the observed spelling to the catalog.
    let lookup_model = normalize_route(&r.provider, &r.model);
    let exact = p.entries.iter().find(|e| {
        if e.source == TOKENS_CI_REFERENCE {
            return e.model == r.model
                && r.client == "codex"
                && (review_export || (source == "local" && e.provider == r.provider));
        }
        let matches_model = e.model == r.model || (e.explicit_free && e.model == lookup_model);
        if !matches_model || e.provider != r.provider {
            return false;
        }
        // The previous Gemini implementation scoped synthetic rows to Antigravity.
        if e.provider == "google" && legacy_antigravity_alias(e) {
            return matches!(r.client.as_str(), "antigravity" | "antigravity-cli");
        }
        e.source != COMPACTOR_REFERENCE || r.client == "devin-cli"
    });
    let alias = p.aliases.as_ref().and_then(|feed| {
        let target = feed.target(&r.client, &r.provider, &r.model)?;
        (!exact.is_some_and(official_entry)).then_some((feed.revision, target))
    });
    let selected = match alias {
        Some((_, target)) => p.entries.iter().find(|e| {
            e.provider == r.provider && e.model == target && official_entry(e)
        }),
        None => exact,
    };
    let Some(e) = selected else {
        return unknown("no verified price for this provider/model");
    };
    if review_export && e.source == TOKENS_CI_REFERENCE {
        if let Some(cost) = r.source_cost_usd.filter(|cost| *cost > 0.) {
            return (Estimate {
                cost: Some(cost),
                cache_savings_usd: None,
                basis: "tokens.ci exported model estimate (USD); not an OpenAI charge".into(),
                reason: None,
            }, None);
        }
    }
    let speed = r.metadata["inferenceSpeed"]["speed"].as_str();
    let official_openai = e.source == "https://developers.openai.com/api/docs/pricing";
    let remote = e.remote_policy.as_ref();
    let official_anthropic = e.source == "https://platform.claude.com/docs/en/about-claude/pricing";
    let speed_factor = match (remote, speed) {
        (Some(policy), Some("fast" | "ultrafast")) => {
            let factor = if speed == Some("fast") { policy.fast } else { policy.ultrafast };
            let Some(factor) = factor else {
                return unknown("speed-specific rate not verified");
            };
            factor
        }
        _ => match speed {
            Some("ultrafast")
                if official_openai
                    && matches!(e.matched_key.as_str(), "gpt-6.2-astra" | "gpt-6.2-sol") =>
            {
                let Ok(snapshot_time) = chrono::DateTime::parse_from_rfc3339(&p.created_at) else {
                    return unknown("Ultrafast promotion requires a valid snapshot date");
                };
                // March 1 is PST (UTC-8). Freeze the current-rate promotion in the snapshot.
                if snapshot_time.timestamp() < 1_803_888_000 { 3. } else { 6. }
            }
            Some("fast")
                if official_openai
                    && (e.matched_key.starts_with("gpt-6")
                        || e.matched_key.starts_with("gpt-5.6-")
                        || matches!(e.matched_key.as_str(), "gpt-5.3-codex" | "gpt-5.4-mini")) =>
            {
                2.
            }
            Some("fast")
                if official_anthropic
                    && matches!(
                        e.matched_key.as_str(),
                        "claude-opus-4-8" | "claude-opus-5" | "claude-opus-5-5"
                    ) =>
            {
                2.
            }
            Some("ultrafast")
                if official_openai
                    && matches!(e.matched_key.as_str(), "gpt-6-astra" | "gpt-6.1-sol") =>
            {
                6.
            }
            Some("fast" | "ultrafast") if !e.allow_fast => {
                return unknown("speed-specific rate not verified")
            }
            _ => 1.,
        },
    };
    let t = &r.tokens;
    let request_time = crate::price_coverage::request_timestamp(source, r);
    let aggregate = request_time.is_none();
    // A daily or session aggregate is not one long-context request.
    let prompt_tokens = t.input + t.cache_read + t.cache_write;
    let tier = p.context_tier(e);
    let dynamic_long = !aggregate && tier.is_some_and(|rule| prompt_tokens >= rule.from);
    let mut rates = if let Some(rule) = tier {
        if dynamic_long { rule.long.per_token() } else { rule.standard.per_token() }
    } else if aggregate {
        ModelPricing {
            input_cost_per_token: e.rates.input_cost_per_token,
            output_cost_per_token: e.rates.output_cost_per_token,
            cache_read_input_token_cost: e.rates.cache_read_input_token_cost,
            cache_creation_input_token_cost: e.rates.cache_creation_input_token_cost,
            ..Default::default()
        }
    } else {
        e.rates.clone()
    };
    let official_mimo = e.source == MIMO_V2_PRO_SOURCE;
    let mimo_long_context =
        official_mimo && !aggregate && t.input + t.cache_read + t.cache_write > 256_000;
    if mimo_long_context {
        rates.input_cost_per_token = rates.input_cost_per_token.map(|v| v * 2.);
        rates.output_cost_per_token = rates.output_cost_per_token.map(|v| v * 2.);
        rates.cache_read_input_token_cost = rates.cache_read_input_token_cost.map(|v| v * 2.);
    }
    let long_context = tier.is_none() && (official_openai || remote.is_some())
        && !aggregate
        && t.input + t.cache_read + t.cache_write > 272_000
        && rates.input_cost_per_token_above_272k_tokens.is_some();
    if long_context {
        rates.input_cost_per_token = rates.input_cost_per_token_above_272k_tokens;
        rates.output_cost_per_token = rates.output_cost_per_token_above_272k_tokens;
        rates.cache_read_input_token_cost = rates.cache_read_input_token_cost_above_272k_tokens;
        if let Some(policy) = remote {
            rates.cache_creation_input_token_cost = policy.long_cache_write;
        }
    }
    if !e.explicit_free {
        for (n, rate) in [
            (t.input, rates.input_cost_per_token),
            (t.output + t.reasoning, rates.output_cost_per_token),
            (t.cache_read, rates.cache_read_input_token_cost),
            (t.cache_write, rates.cache_creation_input_token_cost),
        ] {
            if n > 0 && rate.is_none() {
                return unknown("a populated token category has no rate");
            }
        }
    }
    let ttl = r.metadata["cacheWrite1h"]
        .as_i64()
        .unwrap_or(0)
        .clamp(0, t.cache_write);
    let surcharge = if ttl > 0 {
        let Some(input) = rates.input_cost_per_token else {
            return unknown("1h cache write requires an input rate");
        };
        ttl as f64 * (2. * input - rates.cache_creation_input_token_cost.unwrap_or(0.)).max(0.)
    } else {
        0.
    };
    let (factor, period) = if e.schedule.is_some() {
        match deepseek_factor(r, request_time) {
            Ok(value) => value,
            Err(reason) => return unknown(reason),
        }
    } else {
        (1., "fixed rate")
    };
    let charges = |t: &crate::usage::Tokens| if aggregate || official_openai || official_mimo || remote.is_some() {
        compute_cost_breakdown(
            &rates,
            t.input,
            t.output,
            t.cache_read,
            t.cache_write,
            t.reasoning,
        )
    } else {
        compute_cost_breakdown_for_snapshot(
            &rates,
            &e.matched_key,
            &e.source,
            Some(&r.provider),
            &tokens_core::TokenBreakdown {
                input: t.input,
                output: t.output,
                cache_read: t.cache_read,
                cache_write: t.cache_write,
                reasoning: t.reasoning,
            },
        )
    };
    let mut costs = charges(t);
    // Preserve the ledger's summation order, including the separate 1h write surcharge.
    let cost = (costs.total() + surcharge) * factor * speed_factor;
    if !cost.is_finite() || cost < 0. {
        return unknown("invalid calculated cost");
    }
    if cost == 0. && !e.explicit_free && t.checked_total().unwrap_or(0) > 0 {
        return unknown("zero price has no explicit free-rate confirmation");
    }
    // Replay the same request with cache reads and writes charged as ordinary input. This
    // preserves provider-specific tiers, time-dependent rates and speed modes.
    let has_cache_usage = t.cache_read > 0 || t.cache_write > 0;
    let can_price_ordinary_input = e.explicit_free || rates.input_cost_per_token.is_some();
    let cache_savings_usd = if has_cache_usage && can_price_ordinary_input {
        let mut uncached = t.clone();
        uncached.input += uncached.cache_read + uncached.cache_write;
        uncached.cache_read = 0;
        uncached.cache_write = 0;
        let difference = charges(&uncached).total() * factor * speed_factor - cost;
        difference.is_finite().then_some(difference)
    } else {
        None
    };
    let mut estimate = Estimate {
        cost: Some(cost),
        cache_savings_usd,
        basis: format!(
            "{}; {}; {}; speed factor {}; long context {}; {}",
            e.source,
            period,
            e.assumption,
            speed_factor,
            dynamic_long || long_context || mimo_long_context,
            if aggregate {
                "aggregate at base rates; no request tier reconstruction"
            } else {
                "event usage; upstream context tiers and observed cache TTL"
            }
        ),
        reason: None,
    };
    if let Some((revision, target)) = alias {
        estimate.basis.push_str(&format!(
            "; {} {} at {target} API rates (alias revision {revision})", r.client, r.model,
        ));
    }
    costs.cache_write += surcharge;
    (estimate, Some(AppliedCharges { entry: e, costs, multiplier: factor * speed_factor }))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RecordPricing<'a> {
    pub created_at: &'a str,
    pub entry_count: usize,
    pub rates: Option<EffectiveRates<'a>>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EffectiveRates<'a> {
    pub matched_model: &'a str,
    pub input: Option<f64>,
    pub output: Option<f64>,
    pub cache_read: Option<f64>,
    pub cache_write: Option<f64>,
}

impl PriceSnapshot {
    pub fn record_pricing(&self, source: &str, record: &UsageRecord) -> RecordPricing<'_> {
        RecordPricing {
            created_at: &self.created_at,
            entry_count: self.entries.len(),
            rates: self.effective_rates(source, record),
        }
    }

    fn effective_rates(&self, source: &str, record: &UsageRecord) -> Option<EffectiveRates<'_>> {
        let booked = record.estimated_cost_usd?;
        let (estimate, charges) = quote(source, record, self);
        let charges = charges?;
        // Some historical totals (e.g. allocated session charges) cannot be replayed as
        // a single request. Only show rates that reconcile with the booked estimate.
        if (estimate.cost? - booked).abs() > booked.abs() * 1e-9 {
            return None;
        }
        let per_million = |cost: f64, tokens: i64| {
            (tokens > 0).then(|| cost * charges.multiplier / tokens as f64 * 1e6)
        };
        let t = &record.tokens;
        Some(EffectiveRates {
            matched_model: &charges.entry.matched_key,
            input: per_million(charges.costs.input, t.input),
            output: per_million(charges.costs.output, t.output + t.reasoning),
            cache_read: per_million(charges.costs.cache_read, t.cache_read),
            cache_write: per_million(charges.costs.cache_write, t.cache_write),
        })
    }
}
// Calendar version is part of each immutable snapshot. Weekend makeup workdays
// remain off-peak: the provider explicitly prices every Saturday/Sunday off-peak.
fn deepseek_factor(r: &UsageRecord, timestamp: Option<i64>) -> Result<(f64, &'static str), &'static str> {
    use chrono::{Datelike, Timelike};
    let (date, hour) = if let Some(ms) = timestamp {
        let dt = chrono::DateTime::from_timestamp_millis(ms)
            .ok_or("invalid request timestamp")?
            .with_timezone(&chrono_tz::Asia::Shanghai);
        (dt.date_naive(), Some(dt.hour()))
    } else {
        if r.timezone.as_deref() != Some("Asia/Shanghai") {
            return Err("DeepSeek peak/off-peak requires request time or a verified Beijing date");
        }
        (
            crate::usage::validate_date(&r.date).map_err(|_| "invalid request date")?,
            None,
        )
    };
    let weekend = date.weekday().number_from_monday() >= 6;
    let month_day = date.month() * 100 + date.day();
    let holiday = date.year() == 2026
        && matches!(month_day, 101..=103 | 215..=223 | 404..=406 | 501..=505 | 619..=621 | 925..=927 | 1001..=1007);
    if weekend || holiday || hour.is_some_and(|h| !(9..12).contains(&h) && !(14..18).contains(&h)) {
        return Ok((0.5, "off-peak (50%); Asia/Shanghai"));
    }
    if date.year() != 2026 {
        return Err("DeepSeek public holiday calendar unavailable for this year");
    }
    if hour.is_none() {
        return Err("DeepSeek daily aggregate has no peak/off-peak split");
    }
    Ok((1., "peak; Asia/Shanghai"))
}
pub fn save_snapshot(db: &mut Database, p: PriceSnapshot) -> Result<String> {
    save_snapshot_with_feeds(db, p, &[], None)
}

pub(crate) fn save_snapshot_with_feeds(
    db: &mut Database,
    p: PriceSnapshot,
    feeds: &[(crate::remote_pricing::Channel, &crate::remote_pricing::Feed)],
    aliases: Option<&AliasFeed>,
) -> Result<String> {
    p.validate()?;
    let body = serde_json::to_string(&p)?;
    use sha2::{Digest, Sha256};
    let id = format!("{:x}", Sha256::digest(body.as_bytes()));
    let changes = crate::price_coverage::pending_assignments(&db.connection, &id, &p)?;
    if !changes.is_empty() {
        db.backup_before("price-coverage")?;
    }
    let tx = db.connection.transaction()?;
    tx.execute(
        "INSERT OR IGNORE INTO price_snapshots(id,created_at,body) VALUES (?1,?2,?3)",
        params![id, p.created_at, body],
    )?;
    tx.execute("INSERT INTO app_state(key,value) VALUES ('activePrice',?1) ON CONFLICT(key) DO UPDATE SET value=excluded.value",[&id])?;
    for (channel, feed) in feeds {
        tx.execute("INSERT INTO app_state(key,value) VALUES (?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            params![channel.key(), serde_json::to_string(feed)?])?;
    }
    if let Some(aliases) = aliases {
        tx.execute("INSERT INTO app_state(key,value) VALUES (?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            params![crate::pricing_aliases::CACHE_KEY, serde_json::to_string(aliases)?])?;
    }
    for (source, batch, record) in &changes {
        put_record(&tx, source, batch, record)?;
    }
    if !changes.is_empty() {
        advance_revision(&tx)?;
    }
    tx.commit()?;
    if changes.is_empty() {
        if let Some(cache) = &mut db.persisted_records {
            cache.prices_refreshed(&id);
        }
    }
    Ok(id)
}
pub fn load_snapshot(db: &rusqlite::Connection, id: &str) -> Result<PriceSnapshot> {
    find_snapshot(db, id)?.context("price snapshot not found")
}
pub(crate) fn find_snapshot(db: &rusqlite::Connection, id: &str) -> Result<Option<PriceSnapshot>> {
    let body: Option<String> = db.query_row(
        "SELECT body FROM price_snapshots WHERE id=?1", [id], |r| r.get(0),
    ).optional()?;
    Ok(body.map(|raw| serde_json::from_str(&raw)).transpose()?)
}
pub(crate) fn active_snapshot_id(c: &rusqlite::Connection) -> Result<Option<String>> {
    Ok(c.query_row("SELECT value FROM app_state WHERE key='activePrice'", [], |r| r.get(0))
        .optional()?)
}
pub fn active_snapshot(c: &rusqlite::Connection) -> Result<Option<(String, PriceSnapshot)>> {
    active_snapshot_id(c)?.map(|id| Ok((id.clone(), load_snapshot(c, &id)?))).transpose()
}
pub fn initialize(db: &mut Database) -> Result<()> {
    const CATALOG_PREFIX: &str = "2026-12-26-pricing-aliases-v";
    let installed: Option<String> = db
        .connection
        .query_row(
            "SELECT value FROM app_state WHERE key='officialCatalog'",
            [],
            |r| r.get(0),
        )
        .optional()?;
    // A future build can upgrade the bundled aliases while fully offline.
    let installed_seed = installed.as_deref()
        .and_then(|value| value.strip_prefix(CATALOG_PREFIX))
        .and_then(|revision| revision.parse::<u64>().ok());
    let seed_revision = AliasFeed::bundled().revision;
    if installed_seed.is_none_or(|revision| revision < seed_revision) {
        let mut current = active_snapshot(&db.connection)?
            .map(|(_, p)| p)
            .unwrap_or_else(|| PriceSnapshot::new(vec![]));
        // Apply only missing upgrades so newer downloaded base rates stay active.
        let additions = match installed.as_deref() {
            _ if installed_seed.is_some() => Vec::new(),
            Some("2026-12-26-antigravity-gemini-v1"
                | "2026-11-24-antigravity-claude-effort-v1"
                | "2026-11-23-openclaw-request-and-routes-v1") => Vec::new(),
            Some("2026-11-20-codex-review-reference-v1") => PriceSnapshot::openclaw_references(),
            _ => PriceSnapshot::bundled_base().entries,
        };
        for entry in additions {
            current
                .entries
                .retain(|e| e.provider != entry.provider || e.model != entry.model);
            current.entries.push(entry);
        }
        // Drop only the old synthesized rows from the new snapshot. A deleted
        // alias must not leak back through a global provider/model match.
        current.entries.retain(|e| !legacy_antigravity_alias(e));
        current.aliases = Some(AliasFeed::cached_or_bundled(&db.connection)?);
        current.created_at = chrono::Utc::now().to_rfc3339();
        save_snapshot(db, current)?;
        db.connection.execute("INSERT INTO app_state(key,value) VALUES ('officialCatalog',?1) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [format!("{CATALOG_PREFIX}{seed_revision}")])?;
    }
    Ok(())
}
pub fn assign(source: &str, r: &mut UsageRecord, id: &str, p: &PriceSnapshot) {
    let e = estimate(source, r, p);
    r.estimated_cost_usd = e.cost;
    r.cache_savings_usd = e.cache_savings_usd;
    r.cost_basis = Some(e.reason.unwrap_or(e.basis));
    r.price_snapshot_id = Some(id.into());
}
pub fn snapshot_from_service(db: &Database, service: &PricingService) -> Result<PriceSnapshot> {
    use crate::remote_pricing::{cached, Channel};
    let standard = cached(&db.connection, Channel::Standard)?;
    let tiers = cached(&db.connection, Channel::Tiers)?;
    let aliases = AliasFeed::cached_or_bundled(&db.connection)?;
    snapshot_with_feeds(db, service, standard.iter().chain(&tiers), &aliases)
}

pub(crate) fn snapshot_with_feeds<'a>(
    db: &Database,
    service: &PricingService,
    feeds: impl IntoIterator<Item = &'a crate::remote_pricing::Feed>,
    aliases: &AliasFeed,
) -> Result<PriceSnapshot> {
    let rows = model_usage(db, false)?;
    build_snapshot(rows, || service, feeds, aliases, None)
}

pub(crate) fn cached_service() -> PricingService {
    PricingService::load_cached_any_age()
        .unwrap_or_else(|| PricingService::new(Default::default(), Default::default()))
}

#[derive(PartialEq)]
pub(crate) struct ModelUsage {
    client: String,
    provider: String,
    model: String,
    usage: tokens_core::TokenBreakdown,
}

pub(crate) fn model_usage(db: &Database, pending: bool) -> Result<Vec<ModelUsage>> {
    // Keep client identity for pending rows: a tool-specific alias must not
    // suppress another tool's lookup for the same provider and model.
    let sql = if pending {
        "SELECT client,provider,model,sum(input),sum(output),sum(cache_read),sum(cache_write),sum(reasoning)
         FROM usage_records WHERE estimated_cost IS NULL
         GROUP BY provider,model,client ORDER BY provider,model,client"
    } else {
        "SELECT '',provider,model,sum(input),sum(output),sum(cache_read),sum(cache_write),sum(reasoning)
         FROM usage_records GROUP BY provider,model"
    };
    let mut stmt = db.connection.prepare_cached(sql)?;
    let rows = stmt.query_map([], |r| Ok(ModelUsage {
        client: r.get(0)?,
        provider: r.get(1)?,
        model: r.get(2)?,
        usage: tokens_core::TokenBreakdown {
            input: r.get(3)?,
            output: r.get(4)?,
            cache_read: r.get(5)?,
            cache_write: r.get(6)?,
            reasoning: r.get(7)?,
        },
    }))?;
    Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
}

pub(crate) fn additions<'s>(
    db: &Database,
    current: &PriceSnapshot,
    pending: &[ModelUsage],
    service: impl Fn() -> &'s PricingService,
) -> Result<PriceSnapshot> {
    use crate::remote_pricing::{cached, Channel};
    let standard = cached(&db.connection, Channel::Standard)?;
    let tiers = cached(&db.connection, Channel::Tiers)?;
    let aliases = AliasFeed::cached_or_bundled(&db.connection)?;
    let mut models = Vec::<ModelUsage>::new();
    for row in pending {
        // The quote path only accepts official prices for scoped aliases.
        if current.aliases.as_ref().is_some_and(|feed| {
            feed.target(&row.client, &row.provider, &row.model).is_some()
        }) {
            continue;
        }
        if let Some(last) = models.last_mut().filter(|m| m.provider == row.provider && m.model == row.model) {
            last.usage += &row.usage;
        } else {
            models.push(ModelUsage {
                client: String::new(),
                provider: row.provider.clone(),
                model: row.model.clone(),
                usage: row.usage.clone(),
            });
        }
    }
    build_snapshot(models, service, standard.iter().chain(&tiers), &aliases, Some(current))
}

fn build_snapshot<'a, 's>(
    rows: Vec<ModelUsage>,
    service: impl Fn() -> &'s PricingService,
    feeds: impl IntoIterator<Item = &'a crate::remote_pricing::Feed>,
    aliases: &AliasFeed,
    existing: Option<&PriceSnapshot>,
) -> Result<PriceSnapshot> {
    let mut bundled = PriceSnapshot::bundled_base();
    for feed in feeds {
        let at = chrono::DateTime::parse_from_rfc3339(&bundled.created_at)?;
        for (entry, tier) in feed.prices(at) {
            if let Some(tier) = tier {
                bundled.context_tiers.entry(entry.source.clone()).or_default().insert(entry.model.clone(), tier);
            }
            bundled.entries.retain(|old| old.provider != entry.provider || old.model != entry.model);
            bundled.entries.push(entry);
        }
    }
    let mut p = bundled.clone();
    p.aliases = Some(aliases.clone());
    for ModelUsage { provider, model, usage, .. } in rows {
        if p.entries.iter().chain(existing.into_iter().flat_map(|p| &p.entries))
            .any(|e| e.provider == provider && e.model == model)
        {
            continue;
        }
        let provider_unknown = matches!(provider.as_str(), "unknown" | "_session");
        let subscription = crate::price_catalog::subscription_provider(&provider);
        let reference_model = if subscription {
            model.rsplit('/').next().unwrap_or(&model)
        } else {
            &model
        };
        let lookup_provider = if provider_unknown || subscription {
            // 明确渠道前缀及本地部署标识不能推断为原厂调用。
            if reference_model.contains('/') || reference_model.contains(':') {
                continue;
            }
            let Some(inferred) = crate::price_coverage::reference_provider(reference_model) else {
                continue;
            };
            inferred
        } else {
            &provider
        };
        let assumption = if subscription {
            format!("Subscription plan; first-party {lookup_provider} API reference estimate, not subscription charges")
        } else if provider_unknown {
            format!("Provider unknown; first-party {lookup_provider} reference estimate only, not actual provider or billing")
        } else {
            "current cached API reference; not historical billing; speed-specific rates unverified"
                .into()
        };
        // 仅去除同一提供方命名空间；第三方网关保留独立价格。
        let bare_model = reference_model
            .strip_prefix(&format!("{lookup_provider}/"))
            .unwrap_or(reference_model);
        let bare_model = normalize_route(lookup_provider, bare_model);
        let canonical_model =
            tokens_core::pricing::aliases::resolve_alias(bare_model).unwrap_or(bare_model);
        if let Some(reference) = bundled
            .entries
            .iter()
            .find(|e| e.provider == lookup_provider && e.model == canonical_model)
            .cloned()
        {
            let mut entry = reference;
            entry.model = model.clone();
            entry.provider = provider.clone();
            if provider_unknown || subscription {
                entry.assumption = format!("{}; {}", entry.assumption, assumption);
            }
            p.entries.push(entry);
            continue;
        }
        let service = service();
        let resolved = if provider_unknown || subscription {
            ["litellm", "models.dev"]
                .into_iter()
                .filter_map(|source| {
                    service.lookup_with_source_and_provider(
                        reference_model,
                        Some(source),
                        Some(lookup_provider),
                    )
                })
                .find(|found| {
                    let root = found.matched_key.split('/').next().unwrap_or("");
                    let root = match root {
                        "moonshot" => "moonshotai",
                        "x-ai" => "xai",
                        "z-ai" => "zai",
                        other => other,
                    };
                    found.evidence.is_submission_safe() && root == lookup_provider
                })
        } else {
            service.resolve_for_usage_with_provider(&model, Some(lookup_provider), &usage)
        };
        if let Some(found) = resolved {
            // 缺少某个 token 类别费率时，只让使用该类别的记录待计价。
            if !found.evidence.is_submission_safe() {
                continue;
            }
            p.entries.push(PriceEntry {
            remote_policy: None,
                schedule: None,
                provider,
                model,
                matched_key: found.matched_key,
                source: found.source,
                assumption,
                explicit_free: false,
                allow_fast: false,
                rates: found.pricing,
            });
        }
    }
    p.validate()?;
    Ok(p)
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RepricePreview {
    pub id: String,
    pub snapshot_id: String,
    pub records: usize,
    pub before: Option<f64>,
    pub after: Option<f64>,
    pub unpriced_tokens: i64,
}
#[derive(Serialize, Deserialize)]
struct Change {
    source: String,
    batch: String,
    key: String,
    before: String,
    after: UsageRecord,
}
#[derive(Serialize, Deserialize)]
struct Stored {
    #[serde(default)]
    created_at: i64,
    view: RepricePreview,
    changes: Vec<Change>,
}
pub fn preview_reprice(db: &mut Database, filter: &Filter, id: &str) -> Result<RepricePreview> {
    let snapshot = load_snapshot(&db.connection, id)?;
    let mut changes = Vec::new();
    let mut f = filter.clone();
    f.offset = 0;
    f.limit = None;
    f.validate()?;
    let mut before: Option<f64> = None;
    let mut after: Option<f64> = None;
    let mut unpriced = 0;
    {
        // Keep the same summation order as detail pages. Read one consistent
        // cursor without rebuilding all report totals for every 500 rows.
        let mut statement = db.connection.prepare(&f.detail_sql())?;
        let mut rows = statement.query(rusqlite::params_from_iter(f.sql_parameters()))?;
        while let Some(row) = rows.next()? {
            let source: String = row.get(0)?;
            let batch = row.get(1)?;
            // Apply compares the original JSON byte-for-byte, including float spelling.
            let prior: String = row.get(2)?;
            let mut r: UsageRecord = serde_json::from_str(&prior)?;
            if let Some(c) = r.estimated_cost_usd {
                *before.get_or_insert(0.) += c;
            }
            assign(&source, &mut r, id, &snapshot);
            if let Some(c) = r.estimated_cost_usd {
                *after.get_or_insert(0.) += c;
            } else {
                unpriced += r.tokens.checked_total()?;
            }
            changes.push(Change {
                source,
                batch,
                key: r.key.clone(),
                before: prior,
                after: r,
            });
        }
    }
    let mut view = RepricePreview {
        id: String::new(),
        snapshot_id: id.into(),
        records: changes.len(),
        before,
        after,
        unpriced_tokens: unpriced,
    };
    let tx = db.connection.transaction()?;
    view.id = crate::db::next_preview_id(&tx)?.to_string();
    tx.execute(
        "INSERT INTO reprice_previews(id,body) VALUES (?1,'')",
        [&view.id],
    )?;
    tx.execute(
        "UPDATE reprice_previews SET body=?1 WHERE id=?2",
        params![
            serde_json::to_string(&Stored {
                created_at: chrono::Utc::now().timestamp(),
                view: view.clone(),
                changes
            })?,
            view.id
        ],
    )?;
    crate::db::prune_previews(&tx)?;
    tx.commit()?;
    Ok(view)
}
pub fn apply_reprice(db: &mut Database, id: &str) -> Result<RepricePreview> {
    let body: String =
        db.connection
            .query_row("SELECT body FROM reprice_previews WHERE id=?1 AND COALESCE(json_extract(body,'$.created_at'),0)>=unixepoch()-86400", [id], |r| {
                r.get(0)
            })?;
    let p: Stored = serde_json::from_str(&body)?;
    db.backup_before("reprice")?;
    let tx = db.connection.transaction()?;
    for change in &p.changes {
        let current: Option<String> = tx
            .query_row(
                "SELECT body FROM effective_usage WHERE source=?1 AND batch_id=?2 AND item_key=?3",
                params![change.source, change.batch, change.key],
                |r| r.get(0),
            )
            .optional()?;
        ensure!(
            current.as_deref() == Some(&change.before),
            "usage or source coverage changed after preview; preview again"
        );
    }
    let mut changed = false;
    let mut history = crate::cache_savings::Backfill::default();
    for c in &p.changes {
        changed |= history.put_preview_record(&tx, &c.source, &c.batch, &c.after)?;
    }
    if changed {
        advance_revision(&tx)?;
    }
    tx.execute("DELETE FROM reprice_previews WHERE id=?1", [id])?;
    tx.commit()?;
    Ok(p.view)
}

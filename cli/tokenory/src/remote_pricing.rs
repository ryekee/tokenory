// [INPUT]: 读取 updates 分支的标准价格、分档价格、工具别名及各自最近一次接受的目录。
// [OUTPUT]: 校验带版本的官方费率，生成可追溯的模型价格条目。
// [POS]: Tokenory 官方费率的网络与持久化边界。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{pricing::PriceEntry, pricing_aliases::AliasFeed};
use anyhow::{ensure, Result};
use chrono::{DateTime, FixedOffset, Utc};
use rusqlite::{Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::{collections::HashSet, time::Duration};
use tokens_core::pricing::ModelPricing;

const URL: &str = "https://raw.githubusercontent.com/ryekee/tokenory/updates/pricing.json";
const TIER_URL: &str =
    "https://raw.githubusercontent.com/ryekee/tokenory/updates/pricing-tiers.json";
const ALIAS_URL: &str =
    "https://raw.githubusercontent.com/ryekee/tokenory/updates/pricing-aliases.json";
pub(crate) const MAX_BYTES: usize = 1024 * 1024;

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct RemotePolicy {
    pub fast: Option<f64>,
    pub ultrafast: Option<f64>,
    pub long_cache_write: Option<f64>,
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Feed {
    schema_version: u32,
    pub(crate) revision: u64,
    effective_at: DateTime<FixedOffset>,
    entries: Vec<Entry>,
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Entry {
    provider: String,
    model: String,
    source: String,
    standard: Rates,
    long_context: Option<Rates>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    long_context_from: Option<i64>,
    fast: Option<f64>,
    ultrafast: Option<f64>,
    ultrafast_change: Option<SpeedChange>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Rates {
    input: f64,
    output: f64,
    cache_read: Option<f64>,
    cache_write: Option<f64>,
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SpeedChange {
    effective_at: DateTime<FixedOffset>,
    multiplier: f64,
}

/// Stored in the snapshot extension. Older workers ignore it and see no usable
/// flat rates for these entries, so they cannot incorrectly book the short rate.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct ContextTier {
    pub(crate) from: i64,
    pub(crate) standard: Rates,
    pub(crate) long: Rates,
}

impl Rates {
    pub(crate) fn per_token(&self) -> ModelPricing {
        ModelPricing {
            input_cost_per_token: Some(self.input / 1e6),
            output_cost_per_token: Some(self.output / 1e6),
            cache_read_input_token_cost: self.cache_read.map(|v| v / 1e6),
            cache_creation_input_token_cost: self.cache_write.map(|v| v / 1e6),
            ..Default::default()
        }
    }
}

#[derive(Clone, Copy, PartialEq)]
pub(crate) enum Channel {
    Standard,
    Tiers,
}
impl Channel {
    pub(crate) fn key(self) -> &'static str {
        match self {
            Self::Standard => "remotePricingFeed",
            Self::Tiers => "remotePricingTiers",
        }
    }
    fn schema(self) -> u32 {
        match self {
            Self::Standard => 1,
            Self::Tiers => 2,
        }
    }
}
pub(crate) fn official_source(provider: &str, source: &str) -> bool {
    reqwest::Url::parse(source).is_ok_and(|url| {
        url.scheme() == "https"
            && matches!(
                (provider, url.host_str().unwrap_or("")),
                ("openai", "developers.openai.com")
                    | ("anthropic", "platform.claude.com")
                    | ("google", "ai.google.dev" | "aistudio.google.com")
                    | ("xai", "docs.x.ai" | "docs.grok.com")
                    | ("meta", "dev.meta.ai")
            )
    })
}

impl Feed {
    pub fn parse(bytes: &[u8]) -> Result<Self> {
        ensure!(bytes.len() <= MAX_BYTES, "price feed exceeds size limit");
        let feed: Self = serde_json::from_slice(bytes)?;
        ensure!(
            matches!(feed.schema_version, 1 | 2) && feed.revision > 0,
            "unsupported price feed version"
        );
        ensure!(!feed.entries.is_empty(), "price feed is empty");

        let mut seen = HashSet::new();
        for e in &feed.entries {
            let valid_id = |id: &str| {
                !id.is_empty()
                    && id.bytes().all(|b| {
                        b.is_ascii_lowercase() || b.is_ascii_digit() || b"-._".contains(&b)
                    })
            };
            ensure!(
                valid_id(&e.provider)
                    && valid_id(&e.model)
                    && !matches!(e.provider.as_str(), "unknown" | "_session")
                    && e.provider != "deepseek"
                    && !crate::price_catalog::subscription_provider(&e.provider)
                    && !matches!(
                        (e.provider.as_str(), e.model.as_str()),
                        ("openai", "codex-auto-review")
                            | ("devin", "compactor")
                            | ("xiaomi", "mimo-v2-pro")
                    ),
                "invalid official provider or model"
            );
            ensure!(
                seen.insert((&e.provider, &e.model)),
                "duplicate price feed entry"
            );
            ensure!(
                reqwest::Url::parse(&e.source)
                    .is_ok_and(|url| url.scheme() == "https" && url.host_str().is_some()),
                "price feed source must be an HTTPS URL"
            );
            if feed.schema_version == 2 {
                ensure!(e.long_context_from.is_some_and(|v| v > 0) && e.long_context.is_some(),
                    "tier entry requires a positive inclusive prompt threshold and long-context rates");
                ensure!(
                    official_source(&e.provider, &e.source),
                    "tier source does not match official provider"
                );
            } else {
                ensure!(
                    e.long_context_from.is_none(),
                    "standard feed cannot specify a context boundary"
                );
            }
            for rates in std::iter::once(&e.standard).chain(&e.long_context) {
                ensure!(
                    rates.input > 0. && rates.output > 0.,
                    "official input and output rates must be positive"
                );
                for rate in [
                    Some(rates.input),
                    Some(rates.output),
                    rates.cache_read,
                    rates.cache_write,
                ]
                .into_iter()
                .flatten()
                {
                    ensure!(rate.is_finite() && rate >= 0., "invalid token rate");
                }
            }
            for factor in [
                e.fast,
                e.ultrafast,
                e.ultrafast_change.as_ref().map(|c| c.multiplier),
            ]
            .into_iter()
            .flatten()
            {
                ensure!(
                    factor.is_finite() && factor > 0.,
                    "invalid speed multiplier"
                );
            }
            ensure!(
                e.ultrafast_change
                    .as_ref()
                    .is_none_or(|c| e.ultrafast.is_some() && c.effective_at > feed.effective_at),
                "invalid Ultrafast price change"
            );
        }
        Ok(feed)
    }

    pub(crate) fn is_effective(&self) -> bool {
        self.effective_at <= Utc::now()
    }

    pub(crate) fn prices(
        &self,
        at: DateTime<FixedOffset>,
    ) -> impl Iterator<Item = (PriceEntry, Option<ContextTier>)> + '_ {
        self.entries.iter().map(move |e| {
            let long = e.long_context.as_ref();
            let per_token = |rate: f64| rate / 1e6;
            let ultrafast = e.ultrafast_change.as_ref()
                .filter(|change| change.effective_at <= at)
                .map(|change| change.multiplier)
                .or(e.ultrafast);
            let tier = e.long_context_from.zip(long).map(|(from, rates)| ContextTier {
                from,
                standard: e.standard.clone(),
                long: rates.clone(),
            });
            let rates = if tier.is_some() {
                // A legacy client cannot apply this threshold. It must leave new rows pending.
                ModelPricing::default()
            } else {
                ModelPricing {
                    input_cost_per_token_above_272k_tokens: long.map(|r| per_token(r.input)),
                    output_cost_per_token_above_272k_tokens: long.map(|r| per_token(r.output)),
                    cache_read_input_token_cost_above_272k_tokens: long.and_then(|r| r.cache_read).map(per_token),
                    ..e.standard.per_token()
                }
            };
            let remote = RemotePolicy {
                fast: e.fast,
                ultrafast,
                long_cache_write: long.and_then(|r| r.cache_write).map(per_token),
            };
            let entry = PriceEntry {
                remote_policy: Some(remote),
                schedule: None,
                provider: e.provider.clone(),
                model: e.model.clone(),
                matched_key: e.model.clone(),
                source: e.source.clone(),
                assumption: format!(
                    "Official API reference from Tokenory pricing feed revision {}; USD; effective {}",
                    self.revision, self.effective_at
                ),
                explicit_free: false,
                allow_fast: false,
                rates,
            };
            (entry, tier)
        })
    }
}

pub(crate) fn cached(db: &Connection, channel: Channel) -> Result<Option<Feed>> {
    let raw: Option<String> = db
        .query_row(
            "SELECT value FROM app_state WHERE key=?1",
            [channel.key()],
            |row| row.get(0),
        )
        .optional()?;
    Ok(raw.and_then(|data| match Feed::parse(data.as_bytes()) {
        Ok(feed) if feed.schema_version == channel.schema() => Some(feed),
        _ => {
            tracing::warn!(
                channel = channel.key(),
                "Invalid saved official pricing feed"
            );
            None
        }
    }))
}

async fn download(url: &str) -> Result<Vec<u8>> {
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(15))
        .build()?;
    let mut response = client.get(url).send().await?.error_for_status()?;
    let mut body = Vec::new();
    while let Some(chunk) = response.chunk().await? {
        ensure!(
            body.len() + chunk.len() <= MAX_BYTES,
            "price feed exceeds size limit"
        );
        body.extend_from_slice(&chunk);
    }
    Ok(body)
}

pub(crate) async fn fetch_aliases() -> Result<AliasFeed> {
    AliasFeed::parse(&download(ALIAS_URL).await?)
}

pub(crate) async fn fetch(channel: Channel) -> Result<Feed> {
    let url = match channel {
        Channel::Standard => URL,
        Channel::Tiers => TIER_URL,
    };
    let feed = Feed::parse(&download(url).await?)?;
    ensure!(
        feed.schema_version == channel.schema(),
        "unexpected pricing schema for channel"
    );
    Ok(feed)
}

/// Overlay an accepted feed, or reuse its saved copy when the network feed is unavailable.
pub fn apply_refresh(
    db: &mut crate::db::Database,
    upstream: &tokens_core::pricing::PricingService,
    fetched: Option<Feed>,
) -> Result<String> {
    apply_feeds(db, upstream, fetched, None)
}

pub fn apply_feeds(
    db: &mut crate::db::Database,
    upstream: &tokens_core::pricing::PricingService,
    standard: Option<Feed>,
    tiers: Option<Feed>,
) -> Result<String> {
    apply_with_aliases(db, upstream, standard, tiers, None)
}

/// No rate source responded. A cached upstream catalog may be older than the
/// active snapshot, so overlay the new aliases directly and retain every rate.
pub fn apply_aliases_only(db: &mut crate::db::Database, aliases: AliasFeed) -> Result<String> {
    let (id, mut current) = crate::pricing::active_snapshot(&db.connection)?
        .ok_or_else(|| anyhow::anyhow!("no active price snapshot"))?;
    if !aliases.newer_than(&AliasFeed::cached_or_bundled(&db.connection)?) {
        return Ok(id);
    }
    current.aliases = Some(aliases.clone());
    current.created_at = Utc::now().to_rfc3339();
    crate::pricing::save_snapshot_with_feeds(db, current, &[], Some(&aliases))
}

pub fn apply_with_aliases(
    db: &mut crate::db::Database,
    upstream: &tokens_core::pricing::PricingService,
    standard: Option<Feed>,
    tiers: Option<Feed>,
    aliases: Option<AliasFeed>,
) -> Result<String> {
    let channels = [Channel::Standard, Channel::Tiers];
    let saved = [
        cached(&db.connection, channels[0])?,
        cached(&db.connection, channels[1])?,
    ];
    let fetched = [standard, tiers];
    let mut active = Vec::new();
    let mut changed = Vec::new();
    for ((channel, old), new) in channels.into_iter().zip(&saved).zip(&fetched) {
        if let Some(feed) = new {
            ensure!(
                feed.schema_version == channel.schema(),
                "unexpected pricing schema for channel"
            );
        }
        if let Some(feed) = new.as_ref().filter(|feed| {
            feed.is_effective()
                && old
                    .as_ref()
                    .is_none_or(|prior| feed.revision > prior.revision)
        }) {
            active.push(feed);
            changed.push((channel, feed));
        } else if let Some(prior) = old {
            active.push(prior);
        }
    }
    let saved_aliases = AliasFeed::cached_or_bundled(&db.connection)?;
    let updated = aliases.as_ref().filter(|feed| feed.newer_than(&saved_aliases));
    let snapshot = crate::pricing::snapshot_with_feeds(
        db, upstream, active, updated.unwrap_or(&saved_aliases),
    )?;
    crate::pricing::save_snapshot_with_feeds(db, snapshot, &changed, updated)
}

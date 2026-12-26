// [INPUT]: 官方别名表、独立的本机缓存和随包种子。
// [OUTPUT]: 按工具、供应商、原始模型 ID 查询单跳映射，供计价快照归档。
// [POS]: 只选择同厂官方价格，不改写采集、导入或同步使用的模型身份。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{clients::CLIENTS, price_coverage::reference_provider, remote_pricing::MAX_BYTES};
use anyhow::{ensure, Result};
use chrono::{DateTime, FixedOffset, Utc};
use rusqlite::{Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::{collections::HashSet, sync::LazyLock};

pub(crate) const CACHE_KEY: &str = "remotePricingAliases";

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AliasFeed {
    schema_version: u32,
    pub(crate) revision: u64,
    effective_at: DateTime<FixedOffset>,
    entries: Vec<Alias>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Alias {
    client: String,
    provider: String,
    model: String,
    target: String,
}

impl Alias {
    fn key(&self) -> (&str, &str, &str) {
        (&self.client, &self.provider, &self.model)
    }
}

impl AliasFeed {
    pub fn parse(bytes: &[u8]) -> Result<Self> {
        ensure!(bytes.len() <= MAX_BYTES, "alias feed exceeds size limit");
        let mut feed: Self = serde_json::from_slice(bytes)?;
        ensure!(
            feed.schema_version == 1 && (1..=i64::MAX as u64).contains(&feed.revision),
            "unsupported alias feed version"
        );
        let valid_id = |s: &str| {
            (1..=120).contains(&s.len())
                && s.as_bytes()[0].is_ascii_alphanumeric()
                && s.bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"-._".contains(&b))
        };
        let mut seen = HashSet::new();
        for e in &feed.entries {
            let prefix = match e.provider.as_str() {
                "google" => "gemini-",
                "anthropic" => "claude-",
                "openai" => "gpt-",
                "xai" => "grok-",
                "meta" => "muse-",
                _ => anyhow::bail!("unknown alias provider"),
            };
            ensure!(
                CLIENTS.iter().any(|c| c.as_str() == e.client)
                    && valid_id(&e.model)
                    && valid_id(&e.target)
                    && !matches!(
                        e.model.as_str(),
                        "unknown" | "codex-auto-review" | "compactor"
                    )
                    && reference_provider(&e.model).is_none_or(|p| p == e.provider)
                    && e.target.starts_with(prefix)
                    && e.target.len() > prefix.len(),
                "invalid client, provider or model in pricing alias"
            );
            ensure!(seen.insert(e.key()), "duplicate pricing alias");
        }
        // Empty revisions withdraw all mappings. The same ID may refer to
        // different targets in different tools, but never to another alias in this scope.
        for e in &feed.entries {
            ensure!(
                !seen.contains(&(e.client.as_str(), e.provider.as_str(), e.target.as_str())),
                "chained or cyclic pricing alias"
            );
        }
        feed.entries.sort_unstable_by(|a, b| a.key().cmp(&b.key()));
        Ok(feed)
    }

    pub(crate) fn target(&self, client: &str, provider: &str, model: &str) -> Option<&str> {
        let index = self
            .entries
            .binary_search_by(|e| e.key().cmp(&(client, provider, model)))
            .ok()?;
        Some(&self.entries[index].target)
    }

    pub(crate) fn bundled() -> &'static Self {
        static SEED: LazyLock<AliasFeed> = LazyLock::new(|| {
            AliasFeed::parse(include_bytes!("../data/pricing-aliases.json"))
                .expect("valid bundled pricing aliases")
        });
        &SEED
    }

    pub(crate) fn newer_than(&self, previous: &Self) -> bool {
        self.revision > previous.revision && self.effective_at <= Utc::now()
    }

    pub(crate) fn cached_or_bundled(db: &Connection) -> Result<Self> {
        let raw: Option<String> = db
            .query_row(
                "SELECT value FROM app_state WHERE key=?1",
                [CACHE_KEY],
                |row| row.get(0),
            )
            .optional()?;
        let seed = Self::bundled();
        if let Some(raw) = raw {
            match Self::parse(raw.as_bytes()) {
                Ok(saved) if saved.newer_than(seed) => return Ok(saved),
                Ok(_) => (),
                Err(error) => tracing::warn!(%error, "Invalid saved pricing aliases"),
            }
        }
        Ok(seed.clone())
    }
}

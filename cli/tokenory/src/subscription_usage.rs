// [INPUT]: Explicit tool/provider IDs, an optional quota model group and disjoint provider time windows.
// [OUTPUT]: Local Tokens, archived API estimates, unpriced Tokens and approximate source-record counts per window.
// [POS]: Read the effective ledger in one snapshot. A local match does not prove account ownership.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::db::revision;
use anyhow::{ensure, Result};
use rusqlite::{functions::FunctionFlags, params, Connection, OpenFlags};
use serde::Deserialize;
use serde_json::{json, Value};
use std::path::Path;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Window {
    from_ms: i64,
    to_ms: i64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Query {
    clients: Vec<String>,
    providers: Vec<String>,
    model_group: Option<ModelGroup>,
    windows: Vec<Window>,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
enum ModelGroup {
    Gemini,
    ClaudeGpt,
    Opus,
    Sonnet,
    Fable,
    Spark,
    CodexMain,
}

// Model aliases and family/version spellings follow tokens-core. Ignore routing
// prefixes and match whole family names, including compact versions like opus4.
fn family(token: &str, name: &str) -> bool {
    token
        .strip_prefix(name)
        .is_some_and(|suffix| suffix.is_empty() || suffix.as_bytes()[0].is_ascii_digit())
}

impl ModelGroup {
    fn matches(self, model: &str) -> bool {
        let leaf = model.rsplit('/').next().unwrap_or_default().trim();
        let normalized = tokens_core::pricing::aliases::resolve_alias(leaf)
            .unwrap_or(leaf)
            .to_ascii_lowercase();
        let mut parts = normalized
            .split(|c: char| !c.is_alphanumeric())
            .filter(|part| !part.is_empty());
        let mut head = parts.next().unwrap_or_default();
        if matches!(head, "anthropic" | "google" | "openai") {
            head = parts.next().unwrap_or_default();
        }
        let claude = family(head, "claude");
        let gpt = family(head, "gpt") || family(head, "chatgpt");
        // Both claude-3-5-sonnet and claude-sonnet-4-6 are common. The
        // product name in gpt-5.3-codex-spark also follows a version.
        let product = if claude || gpt {
            parts
                .find(|part| !part.as_bytes()[0].is_ascii_digit())
                .unwrap_or_default()
        } else {
            head
        };
        match self {
            // Antigravity keeps this routing label when the model is unknown.
            Self::Gemini => family(head, "gemini") && normalized != "gemini-default",
            Self::ClaudeGpt => {
                claude
                    || gpt
                    || ["opus", "sonnet", "fable", "haiku"]
                        .iter()
                        .any(|name| family(head, name))
            }
            Self::Opus => !gpt && family(product, "opus"),
            Self::Sonnet => !gpt && family(product, "sonnet"),
            Self::Fable => !gpt && family(product, "fable"),
            Self::Spark | Self::CodexMain => {
                let spark = !claude && product == "codex" && parts.next() == Some("spark");
                spark == matches!(self, Self::Spark)
            }
        }
    }
}

// Local rows usually occupy almost the entire source/batch index. Tell SQLite
// to seek the timestamp index instead, even on ledgers without ANALYZE data.
const WINDOW_SQL: &str = "
    SELECT coalesce(sum(tokens),0), sum(estimated_cost),
           coalesce(sum(tokens) FILTER (WHERE estimated_cost IS NULL),0), count(*),
           count(*) FILTER (WHERE json_extract(body,'$.metadata.granularity')='sourceRecord')
    FROM effective_usage
    WHERE likely(source='local') AND likely(batch_id='')
      AND json_extract(body,'$.timestampMs') IS NOT NULL
      AND json_extract(body,'$.timestampMs') >= max(?1,1)
      AND json_extract(body,'$.timestampMs') < ?2
      AND (?3 IS NULL OR client COLLATE NOCASE IN (SELECT value FROM json_each(?3)))
      AND (?4 IS NULL OR provider COLLATE NOCASE IN (SELECT value FROM json_each(?4)))
      AND json_extract(body,'$.metadata.granularity') IN ('event','sourceRecord')";

fn window_sql(reader: &Connection, group: Option<ModelGroup>) -> Result<String> {
    // Only the dedicated read connection has this predicate. The request never
    // supplies SQL, wildcard patterns or function names.
    let Some(group) = group else {
        return Ok(WINDOW_SQL.to_owned());
    };
    reader.create_scalar_function(
        "subscription_model_matches",
        1,
        FunctionFlags::SQLITE_DETERMINISTIC,
        move |ctx| Ok(group.matches(ctx.get_raw(0).as_str()?)),
    )?;
    Ok(format!(
        "{WINDOW_SQL} AND subscription_model_matches(model)"
    ))
}

impl Query {
    pub(crate) fn validate(self) -> Result<Self> {
        ensure!(
            !self.clients.is_empty() || !self.providers.is_empty(),
            "missing local usage filter"
        );
        for ids in [&self.clients, &self.providers] {
            ensure!(ids.len() <= 128, "too many local usage IDs");
            for id in ids {
                ensure!(
                    (1..=128).contains(&id.len())
                        && id.trim() == id
                        && !id.chars().any(char::is_control),
                    "invalid local usage ID"
                );
            }
        }
        ensure!(
            (1..=16).contains(&self.windows.len()),
            "expected 1–16 usage windows"
        );
        let mut sorted: Vec<_> = self.windows.iter().collect();
        sorted.sort_unstable_by_key(|w| w.from_ms);
        let mut previous_end = 0;
        for w in sorted {
            ensure!(
                w.from_ms >= previous_end
                    && w.to_ms > w.from_ms
                    && w.to_ms <= 253_402_300_800_000
                    && w.to_ms - w.from_ms <= 367 * 86_400_000,
                "invalid or overlapping usage windows"
            );
            previous_end = w.to_ms;
        }
        Ok(self)
    }

    pub(crate) fn read(self, directory: &Path) -> Result<Value> {
        let mut reader = Connection::open_with_flags(
            directory.join("tokenory.sqlite3"),
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        let sql = window_sql(&reader, self.model_group)?;
        let tx = reader.transaction()?;
        let revision = revision(&tx)?;
        let filter = |ids: &[String]| {
            (!ids.is_empty())
                .then(|| serde_json::to_string(ids))
                .transpose()
        };
        let clients = filter(&self.clients)?;
        let providers = filter(&self.providers)?;
        // Compile once. Every range is disjoint, so a matching event is visited
        // at most once and unrequested gaps aren't read. Preserve caller order.
        let mut statement = tx.prepare(&sql)?;
        let mut windows = Vec::with_capacity(self.windows.len());
        for w in self.windows {
            windows.push(statement.query_row(
                params![w.from_ms, w.to_ms, clients, providers],
                |row| {
                    Ok(json!({
                        "fromMs": w.from_ms, "toMs": w.to_ms,
                        "tokens": row.get::<_, i64>(0)?,
                        "knownEstimatedCostUsd": row.get::<_, Option<f64>>(1)?,
                        "unpricedTokens": row.get::<_, i64>(2)?,
                        "recordCount": row.get::<_, i64>(3)?,
                        "sourceRecordCount": row.get::<_, i64>(4)?,
                    }))
                },
            )?);
        }
        Ok(json!({"ledgerRevision": revision, "windows": windows}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn model_groups_only_match_the_model_family_or_a_known_alias() {
        use ModelGroup::*;
        for (group, label, expected) in [
            (Gemini, "google/gemini-4-hydrogen-tiered-high", true),
            (Gemini, "Gemini2-pro", true),
            (Gemini, "MODEL_PLACEHOLDER_M84", true),
            (Gemini, "gemini-default", false),
            (Gemini, "pregeminified", false),
            (Gemini, "gemini/claude-sonnet-4", false),
            (ClaudeGpt, "MODEL_OPENAI_GPT_OSS_120B_MEDIUM", true),
            (ClaudeGpt, "GPT4o", true),
            (ClaudeGpt, "claude-haiku-4-5", true),
            (ClaudeGpt, "haiku3", true),
            (ClaudeGpt, "claude/other", false),
            (ClaudeGpt, "agpt-model", false),
            (Opus, "anthropic.claude-opus-5-5-high", true),
            (Opus, "Claude3-Opus", true),
            (Opus, "opus4", true),
            (Opus, "claude-sonnet-5-opus", false),
            (Sonnet, "anthropic/claude-3-5-sonnet-20241022", true),
            (Sonnet, "gpt-4-sonnet", false),
            (Sonnet, "unsonneted", false),
            (Fable, "claude-fable-5[1m]", true),
            (Fable, "fable5", true),
            (Fable, "claude-fabled-5", false),
        ] {
            assert_eq!(group.matches(label), expected, "{label}");
        }
        for (label, expected) in [
            ("openai/gpt-5.3-codex-spark", true),
            ("GPT_5_3_CODEX_SPARK_2026", true),
            ("codex-spark", true),
            ("gpt-5.3-codex-sparkling", false),
            ("gpt-5.3-codex", false),
            ("meta/muse-spark-1.1", false),
            ("spark", false),
            ("gpt-5.3-spark", false),
        ] {
            assert_eq!(Spark.matches(label), expected, "{label}");
            assert_eq!(CodexMain.matches(label), !expected, "{label}");
        }
    }

    #[test]
    fn each_subscription_window_seeks_the_timestamp_index() {
        let data = tempfile::tempdir().unwrap();
        let db = crate::db::Database::open(data.path()).unwrap();
        for group in [None, Some(ModelGroup::Spark)] {
            let sql = window_sql(&db.connection, group).unwrap();
            let mut statement = db
                .connection
                .prepare(&format!("EXPLAIN QUERY PLAN {sql}"))
                .unwrap();
            let plan = statement
                .query_map(params![1, 2, "[\"codex\"]", "[\"openai\"]"], |row| {
                    row.get::<_, String>(3)
                })
                .unwrap()
                .collect::<rusqlite::Result<Vec<_>>>()
                .unwrap()
                .join("\n");
            assert!(plan.contains("USING INDEX usage_timestamp_ms"), "{plan}");
        }
    }
}

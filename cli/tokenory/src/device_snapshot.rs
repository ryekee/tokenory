// [INPUT]: A consistent read of the effective ledger, completed local turns and subagent evidence.
// [OUTPUT]: Beijing-time usage and per-tool work totals for one Mac, with no row, thread or file identifiers.
// [POS]: Apple-device sync export. Refresh changed archive days and merge their Beijing-time buckets and agent evidence.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    claude_subagents::{first_requests_sql, AGENT_ID_SQL},
    codex_subagents::UNIQUE_ALIASES_SQL,
    db::{revision, Database},
    queries::{read_summary, reporting_hour_sql, Summary, PROJECTED_INPUTS, PROJECTED_SUMMARY, ROLLUP_SUMMARY},
};
use anyhow::Result;
use rusqlite::Connection;
use serde::Serialize;

pub(crate) const REPORTING_TIMEZONE: &str = "Asia/Shanghai";

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceUsageSnapshot {
    pub schema_version: u32,
    pub complete_request_counts_only: bool,
    pub revision: i64,
    pub timezone: String,
    pub buckets: Vec<Bucket>,
    pub agent_work_days: Vec<AgentWorkDay>,
    pub subagent_starts: Vec<StartCount>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub antigravity_subagent_starts: Vec<AntigravityStartCount>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub claude_subagent_starts: Vec<StartCount>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Bucket {
    pub date: String,
    pub hour: Option<u8>,
    pub client: String,
    pub provider: String,
    pub model: String,
    pub source: String,
    pub is_subagent: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub is_antigravity_subagent: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub is_claude_subagent: Option<bool>,
    pub summary: Summary,
    #[serde(rename = "cacheSavingsUSD", skip_serializing_if = "Option::is_none")]
    pub cache_savings_usd: Option<f64>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StartCount {
    pub date: String,
    pub provider: Option<String>,
    pub model: Option<String>,
    pub nearest_before: Option<String>,
    pub nearest_after: Option<String>,
    pub count: i64,
}

#[derive(Serialize)]
pub struct AntigravityStartCount {
    pub client: String,
    #[serde(flatten)]
    pub start: StartCount,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentWorkDay {
    pub date: String,
    pub client: String,
    pub work_ms: i64,
}

fn agent_work_days(db: &Connection) -> Result<Vec<AgentWorkDay>> {
    // Remove time already covered by any earlier turn in this tool and session.
    // Only the resulting disjoint intervals need to be split at reporting midnight.
    let mut stmt = db.prepare(
        "WITH RECURSIVE turns AS (
             SELECT client, json_extract(body,'$.sessionId') AS session,
                    json_extract(body,'$.startMs') AS start, json_extract(body,'$.endMs') AS end
             FROM codex_turns
         ), coverage AS (
             SELECT *, MAX(end) OVER (PARTITION BY client, session ORDER BY start, end
                       ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS prior_end
             FROM turns
         ), uncovered AS (
             SELECT client, MAX(start, COALESCE(prior_end, start)) AS start, end
             FROM coverage WHERE prior_end IS NULL OR end > prior_end
         ), slices(client, start, end, midnight) AS (
             SELECT client, start, end,
                    ((start + :offset_ms) / :day_ms + 1) * :day_ms - :offset_ms
             FROM uncovered
             UNION ALL
             SELECT client, midnight, end, midnight + :day_ms FROM slices WHERE end > midnight
         )
         SELECT DATE(start / 1000, 'unixepoch', '+8 hours') AS date, client,
                SUM(MIN(end, midnight) - start)
         FROM slices GROUP BY date, client ORDER BY date, client",
    )?;
    let days = stmt.query_map(
        rusqlite::named_params! {":day_ms": 86_400_000, ":offset_ms": 28_800_000},
        |row| {
            Ok(AgentWorkDay {
                date: row.get(0)?,
                client: row.get(1)?,
                work_ms: row.get(2)?,
            })
        },
    )?;
    Ok(days.collect::<rusqlite::Result<_>>()?)
}

// This join has the same alias fallback as codex_subagents::query. The
// identifiers used in it are private to the worker connection.
const AGENT_JOIN: &str = "LEFT JOIN aliases a ON r.client='codex' AND r.source='local'
       AND a.ledger_id=json_extract(r.body,'$.sessionId')
    LEFT JOIN codex_activity_threads t ON r.client='codex' AND r.source='local'
       AND t.depth>0 AND t.id=coalesce(a.thread_id,json_extract(r.body,'$.sessionId'))";
const ANTIGRAVITY_JOIN: &str = "LEFT JOIN antigravity_subagent_spawns agy ON r.source='local'
        AND r.client=agy.client AND json_extract(r.body,'$.sessionId')=agy.child_id";

// Only individual local events can move to the common reporting day. Import
// days and approximate session timestamps describe their original buckets.
pub(crate) fn reporting_date_sql(timezone: &str) -> String {
    format!("CASE WHEN r.source='local'
        AND coalesce(json_extract(r.body, '$.timezone'), {timezone}) <> 'Asia/Shanghai'
        AND coalesce(json_extract(r.body, '$.metadata.granularity') NOT IN ('day', 'sourceRecord'), 1)
    THEN coalesce(strftime('%Y-%m-%d', json_extract(r.body, '$.timestampMs') / 1000.0, 'unixepoch', '+8 hours'), r.date)
    ELSE r.date END")
}
pub(crate) const AGENT_START_DATE: &str =
    "coalesce(strftime('%Y-%m-%d', t.started_ms / 1000.0, 'unixepoch', '+8 hours'), t.date)";

const ANTIGRAVITY_START_DATE: &str =
    "strftime('%Y-%m-%d', agy.started_ms / 1000.0, 'unixepoch', '+8 hours')";

const DIMENSIONS: &str = "date,h,client,provider,model,source,agent,agy_agent,claude_agent";

// Keep the raw JSON on the indexed side of the query. LIMIT -1 OFFSET 0
// prevents SQLite from flattening the projection into the GROUP BY sorter.
// Retain distinct agent IDs per bucket locally so starts() can match evidence
// without a second scan of the original events or changing the grouping keys.
fn bucket_day_sql() -> String {
    let (timed, hour) = reporting_hour_sql("%H");
    let reporting_date = reporting_date_sql("?1");
    format!(
        "INSERT INTO temp.snapshot_parts
         WITH aliases AS (SELECT ledger_id,thread_id FROM temp.snapshot_aliases),
         selected AS (
           SELECT {reporting_date} AS date, r.body, r.client, r.provider, r.model, r.source,
                  r.tokens, r.input, r.output, r.cache_read, r.cache_write, r.reasoning,
                  r.estimated_cost, r.requests, r.cache_savings_usd, t.id IS NOT NULL AS agent, agy.child_id IS NOT NULL AS agy_agent,
                  coalesce(t.id,agy.child_id) AS agent_id,
                  r.client='claude' AND r.source='local' AND {AGENT_ID_SQL} IS NOT NULL AS claude_agent
           FROM effective_usage r {AGENT_JOIN} {ANTIGRAVITY_JOIN}
           WHERE r.date=?2
         )
         SELECT ?2,{DIMENSIONS},{PROJECTED_SUMMARY},
                CASE WHEN agent OR agy_agent THEN json_group_array(DISTINCT agent_id) END
         FROM (SELECT date,CASE WHEN {timed} THEN CAST({hour} AS INTEGER) END AS h,
                      client,provider,model,source,agent,agy_agent,claude_agent,agent_id,{PROJECTED_INPUTS}
               FROM selected LIMIT -1 OFFSET 0)
         GROUP BY {DIMENSIONS}"
    )
}

fn prepare_buckets(db: &Connection) -> Result<()> {
    // Resolve aliases once for all days, in the same snapshot as the ledger.
    db.execute_batch(&format!(
        "CREATE TEMP TABLE IF NOT EXISTS snapshot_aliases(ledger_id TEXT PRIMARY KEY,thread_id TEXT) WITHOUT ROWID;
         DELETE FROM temp.snapshot_aliases;
         INSERT INTO temp.snapshot_aliases {UNIQUE_ALIASES_SQL};
         CREATE TEMP TABLE IF NOT EXISTS snapshot_parts(
             archive_date,{DIMENSIONS},tokens,input,output,cache_read,cache_write,reasoning,estimated_cost,
             unpriced,records,active_days,requests,partial_days,fast_tokens,fast_cost,cache_savings,
             priced_cache_tokens,measured_requests,measured_tokens,measured_records,measured_cost,
             measured_unknown_prices,agent_ids);
         CREATE INDEX IF NOT EXISTS temp.snapshot_part_day ON snapshot_parts(archive_date);
         DELETE FROM temp.snapshot_parts;"
    ))?;
    Ok(())
}

fn buckets(db: &Connection, timezone: &str) -> Result<Vec<Bucket>> {
    // Keep the original archive date even when a reporting hour spans two
    // archive dates. An edit replaces only that date's contribution.
    let changed = crate::usage_changes::snapshot(db, timezone)?;
    if changed.is_none() { prepare_buckets(db)?; }
    if changed.as_ref().is_none_or(|dates| !dates.is_empty()) {
        let mut day = db.prepare(&bucket_day_sql())?;
        if let Some(dates) = changed {
            let mut remove = db.prepare("DELETE FROM temp.snapshot_parts WHERE archive_date=?1")?;
            for date in dates {
                remove.execute([&date])?;
                day.execute([timezone, &date])?;
            }
        } else {
            let mut dates = db.prepare("SELECT DISTINCT date FROM coverage_choices ORDER BY date")?;
            for date in dates.query_map([], |row| row.get::<_, String>(0))? {
                day.execute([timezone, &date?])?;
            }
        }
    }
    // Two different archive dates can map to the same reporting hour. Merge
    // sufficient statistics, including incomplete price and request coverage.
    let mut stmt = db.prepare(&format!(
        "SELECT {DIMENSIONS},{ROLLUP_SUMMARY} FROM temp.snapshot_parts
         GROUP BY {DIMENSIONS} ORDER BY {DIMENSIONS}"
    ))?;
    let rows = stmt.query_map([], |row| {
        let summary = read_summary(row, 9)?;
        // Mobile's v1 bucket field represents complete coverage only.
        let cached = summary.token_breakdown.cache_read + summary.token_breakdown.cache_write;
        let cache_savings_usd = (summary.priced_cache_tokens == Some(cached))
            .then_some(summary.known_cache_savings_usd).flatten();
        Ok(Bucket {
            date: row.get(0)?,
            hour: row.get(1)?,
            client: row.get(2)?,
            provider: row.get(3)?,
            model: row.get(4)?,
            source: row.get(5)?,
            is_subagent: row.get(6)?,
            is_antigravity_subagent: row.get::<_, bool>(7)?.then_some(true),
            is_claude_subagent: row.get::<_, bool>(8)?.then_some(true),
            summary,
            cache_savings_usd,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

#[derive(Default)]
struct SubagentStarts {
    codex: Vec<StartCount>,
    antigravity: Vec<AntigravityStartCount>,
    claude: Vec<StartCount>,
}

// The Overview counts an agent once on its start day. A model filter can
// qualify it through usage on any day inside the selected range. Given a
// range containing the start day, its two nearest evidence days suffice to
// answer that question exactly, even for a multi-model agent. Collapse the
// counts by filter and date before they leave the worker.
fn starts(
    db: &Connection,
    timezone: &str,
) -> Result<SubagentStarts> {
    let reporting_date = reporting_date_sql("?1");
    let claude_first = first_requests_sql(&reporting_date);
    let mut stmt = db.prepare(&format!(
        "WITH codex_starts AS (
           SELECT t.id, {AGENT_START_DATE} AS date,t.provider FROM codex_activity_threads t WHERE t.depth>0
         ),
         codex_seen AS (
           SELECT DISTINCT t.id,{AGENT_START_DATE} AS start,p.date AS evidence,p.provider,p.model
           FROM temp.snapshot_parts p JOIN json_each(p.agent_ids) ids
           JOIN codex_activity_threads t ON t.id=ids.value WHERE p.agent
         ),
         agy_starts AS (
           SELECT agy.client,agy.child_id AS id,{ANTIGRAVITY_START_DATE} AS date
           FROM antigravity_subagent_spawns agy WHERE agy.started_ms IS NOT NULL
         ),
         agy_seen AS (
           SELECT DISTINCT agy.client,agy.child_id AS id,{ANTIGRAVITY_START_DATE} AS start,
                  p.date AS evidence,p.provider,p.model
           FROM temp.snapshot_parts p JOIN json_each(p.agent_ids) ids
           JOIN antigravity_subagent_spawns agy ON agy.client=p.client AND agy.child_id=ids.value
           WHERE p.agy_agent AND agy.started_ms IS NOT NULL
         ),
         claude_first AS MATERIALIZED ({claude_first}),
         claude_seen AS (
           SELECT DISTINCT json_array(first.session,first.agent) AS id,first.day AS start,
                  {reporting_date} AS evidence,r.provider,r.model
           FROM effective_usage r JOIN claude_first first
             ON json_extract(r.body,'$.sessionId')=first.session AND {AGENT_ID_SQL}=first.agent
           WHERE r.client='claude' AND r.source='local'
         ),
         scopes(client,id,start,evidence,provider,model) AS (
           SELECT 'codex',id,date,date,NULL,NULL FROM codex_starts
           UNION ALL SELECT 'codex',id,date,date,provider,NULL FROM codex_starts WHERE provider IS NOT NULL
           UNION ALL SELECT 'codex',id,start,evidence,provider,NULL FROM codex_seen
           UNION ALL SELECT 'codex',id,start,evidence,NULL,model FROM codex_seen
           UNION ALL SELECT 'codex',id,start,evidence,provider,model FROM codex_seen
           UNION ALL SELECT client,id,date,date,NULL,NULL FROM agy_starts WHERE date IS NOT NULL
           UNION ALL SELECT client,id,start,evidence,provider,NULL FROM agy_seen WHERE start IS NOT NULL
           UNION ALL SELECT client,id,start,evidence,NULL,model FROM agy_seen WHERE start IS NOT NULL
           UNION ALL SELECT client,id,start,evidence,provider,model FROM agy_seen WHERE start IS NOT NULL
           UNION ALL SELECT 'claude',id,start,evidence,NULL,NULL FROM claude_seen
           UNION ALL SELECT 'claude',id,start,evidence,provider,NULL FROM claude_seen
           UNION ALL SELECT 'claude',id,start,evidence,NULL,model FROM claude_seen
           UNION ALL SELECT 'claude',id,start,evidence,provider,model FROM claude_seen
         ),
         per_agent AS (
           SELECT client,start,provider,model,
               max(CASE WHEN evidence<=start THEN evidence END) AS earlier,
               min(CASE WHEN evidence>=start THEN evidence END) AS later
           FROM scopes GROUP BY client,id,start,provider,model
         )
         SELECT client,start,provider,model,earlier,later,count(*) FROM per_agent
         GROUP BY client,start,provider,model,earlier,later ORDER BY client,start,provider,model,earlier,later"
    ))?;
    let mut rows = stmt.query([timezone])?;
    let mut result = SubagentStarts::default();
    while let Some(row) = rows.next()? {
        let client: String = row.get(0)?;
        let start = StartCount {
            date: row.get(1)?,
            provider: row.get(2)?,
            model: row.get(3)?,
            nearest_before: row.get(4)?,
            nearest_after: row.get(5)?,
            count: row.get(6)?,
        };
        match client.as_str() {
            "codex" => result.codex.push(start),
            "claude" => result.claude.push(start),
            _ => result.antigravity.push(AntigravityStartCount { client, start }),
        }
    }
    Ok(result)
}

pub fn export(db: &mut Database, timezone: &str) -> Result<DeviceUsageSnapshot> {
    let tx = db.connection.transaction()?;
    let buckets = buckets(&tx, timezone)?;
    let starts = starts(&tx, timezone)?;
    let snapshot = DeviceUsageSnapshot {
        schema_version: 1,
        complete_request_counts_only: true,
        revision: revision(&tx)?,
        timezone: REPORTING_TIMEZONE.to_owned(),
        buckets,
        agent_work_days: agent_work_days(&tx)?,
        subagent_starts: starts.codex,
        antigravity_subagent_starts: starts.antigravity,
        claude_subagent_starts: starts.claude,
    };
    tx.commit()?;
    Ok(snapshot)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshot_projects_one_indexed_archive_date_before_sorting() {
        let root = tempfile::tempdir().unwrap();
        let db = Database::open(root.path()).unwrap();
        let c = &db.connection;
        prepare_buckets(c).unwrap();
        let plan = c.prepare(&format!("EXPLAIN QUERY PLAN {}", bucket_day_sql())).unwrap()
            .query_map(["Asia/Shanghai", "2026-12-01"], |r| r.get::<_, String>(3)).unwrap()
            .collect::<rusqlite::Result<Vec<_>>>().unwrap().join("\n");
        assert!(plan.contains("CO-ROUTINE"), "sorting raw JSON again: {plan}");
        assert!(plan.contains("usage_date_client (date=?"), "unbounded ledger scan: {plan}");
    }
}

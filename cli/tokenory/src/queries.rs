// [INPUT]: Validated filters, the effective ledger view, and local Codex/Antigravity title indexes including Insiders.
// [OUTPUT]: Compact live totals, effective rows in shared order for detail pages and price previews, tool/model and subagent breakdowns, archived day totals with matched request-volume samples, searchable conversations, revision-cached insight history, and system-local hourly activity.
// [POS]: Share day/hour totals and refresh changed archive dates in the reading transaction. Project raw fields before sorting. Never aggregate paginated details.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    config::Config,
    db::{revision, Database},
    usage::{validate_date, Tokens, UsageRecord},
};
use anyhow::{ensure, Result};
use chrono::{DateTime, SecondsFormat, TimeZone, Timelike};
use rusqlite::functions::FunctionFlags;
use rusqlite::{params_from_iter, types::Null, Connection, Row, ToSql};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, HashMap},
    fs::File,
    io::{BufRead, BufReader},
    path::{Path, PathBuf},
};
use tokens_core::sessions::codex::thread_id_from_rollout_path;

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct Filter {
    pub from: Option<String>,
    pub to: Option<String>,
    pub client: Option<String>,
    pub provider: Option<String>,
    pub model: Option<String>,
    pub source: Option<String>,
    pub timestamp_from_ms: Option<i64>,
    pub timestamp_to_ms: Option<i64>,
    pub conversation: Option<ConversationId>,
    pub offset: u32,
    pub limit: Option<u32>,
}
impl Filter {
    pub fn validate(&self) -> Result<()> {
        if let Some(s) = &self.from {
            validate_date(s)?;
        }
        if let Some(s) = &self.to {
            validate_date(s)?;
        }
        if let (Some(a), Some(b)) = (&self.from, &self.to) {
            ensure!(a <= b, "start date must not follow end date");
        }
        match (self.timestamp_from_ms, self.timestamp_to_ms) {
            (Some(from), Some(to)) => ensure!(from < to && self.from.is_some() && self.to.is_some(), "timestamp range needs ordered bounds and fallback dates"),
            (None, None) => {},
            _ => anyhow::bail!("both timestamp bounds are required"),
        }
        if let Some(n) = self.limit {
            ensure!((1..=500).contains(&n), "detail limit must be 1–500");
        }
        if let Some(conversation) = &self.conversation {
            ensure!(!conversation.client.is_empty() && !conversation.session_id.is_empty(), "conversation requires a client and session ID");
        }
        Ok(())
    }

    // Bound date or timestamp columns directly so SQLite can use B-tree indexes.
    // When a timestamp window is active, split the CASE predicate into an equivalent
    // MULTI-INDEX OR over `usage_timestamp_ms` and `usage_day_fallback`, preserving
    // exact timestamp-first semantics even when archive `date` differs from request day.
    fn indexed_where(&self) -> String {
        if self.timestamp_from_ms.is_none() {
            let mut sql = WHERE_SQL.to_owned();
            if self.from.is_some() { sql.push_str(" AND date >= ?1"); }
            if self.to.is_some() { sql.push_str(" AND date <= ?2"); }
            return sql;
        }
        let mut fallback = String::from(
            "(json_extract(body,'$.timestampMs') IS NULL OR json_extract(body,'$.metadata.granularity')='day')",
        );
        if self.from.is_some() { fallback.push_str(" AND date>=?1"); }
        if self.to.is_some() { fallback.push_str(" AND date<=?2"); }
        format!(
            " WHERE ((json_extract(body,'$.timestampMs') IS NOT NULL AND json_extract(body,'$.timestampMs')>=?7 AND json_extract(body,'$.timestampMs')<?8 AND coalesce(json_extract(body,'$.metadata.granularity')!='day',1)) OR ({fallback})) AND (?3 IS NULL OR client=?3) AND (?4 IS NULL OR provider=?4) AND (?5 IS NULL OR model=?5) AND (?6 IS NULL OR source=?6) AND (?9 IS NULL OR client=?9 AND json_extract(body, '$.sessionId')=?10)"
        )
    }

    pub(crate) fn detail_sql(&self) -> String {
        format!(
            "SELECT source,batch_id,body FROM effective_usage{} ORDER BY date DESC,client,source,batch_id,item_key",
            self.indexed_where()
        )
    }

    pub(crate) fn sql_parameters(&self) -> [&dyn ToSql; 10] {
        let (client, session): (&dyn ToSql, &dyn ToSql) = match &self.conversation {
            Some(id) => (&id.client, &id.session_id),
            None => (&Null, &Null),
        };
        [
            &self.from, &self.to, &self.client, &self.provider, &self.model, &self.source,
            &self.timestamp_from_ms, &self.timestamp_to_ms, client, session,
        ]
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ConversationId {
    pub client: String,
    pub session_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ConversationQuery {
    pub filter: Filter,
    pub search: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ConversationOption {
    pub id: ConversationId,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    pub last_date: String,
    pub model: Option<String>,
    pub last_timestamp_ms: Option<i64>,
}

#[derive(Deserialize)]
struct IndexedCodexTitle {
    id: String,
    thread_name: String,
}

pub(crate) fn codex_titles(home: &Path) -> HashMap<String, String> {
    let Ok(index) = File::open(home.join(".codex/session_index.jsonl")) else {
        return HashMap::new();
    };
    // Codex appends new entries on rename. Keep the last readable title per thread.
    BufReader::new(index)
        .split(b'\n')
        .map_while(std::result::Result::ok)
        .filter_map(|line| serde_json::from_slice::<IndexedCodexTitle>(&line).ok())
        .filter_map(|entry| {
            let title = entry.thread_name.split_whitespace().collect::<Vec<_>>().join(" ");
            (!title.is_empty() && !entry.id.is_empty()).then_some((entry.id, title))
        })
        .collect()
}

pub(crate) fn codex_title<'a>(titles: &'a HashMap<String, String>, session_id: &str) -> Option<&'a String> {
    titles.get(session_id).or_else(|| {
        let thread = thread_id_from_rollout_path(Path::new(session_id))?;
        titles.get(&thread)
    })
}

pub(crate) fn antigravity_titles(home: &Path, client: &str) -> HashMap<String, String> {
    let candidates: &[&str] = match client {
        "antigravity" => &tokens_core::scanner::ANTIGRAVITY_APP_DIRECTORIES,
        "antigravity-cli" => &["antigravity-cli"],
        _ => return HashMap::new(),
    };
    let mut titles = HashMap::new();
    for app in candidates {
        let path = home
            .join(".gemini")
            .join(app)
            .join("conversation_summaries.db");
        let Ok(conn) =
            Connection::open_with_flags(&path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
        else {
            continue;
        };
        let Ok(mut stmt) = conn.prepare(
            "SELECT conversation_id, title FROM conversation_summaries WHERE title != ''",
        ) else {
            continue;
        };
        let Ok(rows) = stmt.query_map([], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        }) else {
            continue;
        };
        for row in rows.flatten() {
            let title = row.1.split_whitespace().collect::<Vec<_>>().join(" ");
            if !row.0.is_empty() && !title.is_empty() {
                titles.entry(row.0).or_insert(title);
            }
        }
    }
    titles
}

pub(crate) fn conversation_title(home: &Path, id: &ConversationId) -> Option<String> {
    match id.client.as_str() {
        "codex" => codex_title(&codex_titles(home), &id.session_id).cloned(),
        "antigravity" | "antigravity-cli" => {
            antigravity_titles(home, &id.client).remove(&id.session_id)
        }
        _ => None,
    }
}

pub fn conversations(
    db: &Database,
    home: &Path,
    mut query: ConversationQuery,
) -> Result<Vec<ConversationOption>> {
    // Show alternatives to the selected conversation across all result pages.
    query.filter.conversation = None;
    query.filter.validate()?;
    let search = query.search.trim();
    let title_search = search.to_lowercase();
    let filter_client = query.filter.client.as_deref();
    let codex_map = if matches!(filter_client, None | Some("codex")) {
        codex_titles(home)
    } else {
        HashMap::new()
    };
    let agy_map = if matches!(filter_client, None | Some("antigravity")) {
        antigravity_titles(home, "antigravity")
    } else {
        HashMap::new()
    };
    let agy_cli_map = if matches!(filter_client, None | Some("antigravity-cli")) {
        antigravity_titles(home, "antigravity-cli")
    } else {
        HashMap::new()
    };
    let predicate = query.filter.indexed_where();
    let sql = format!(
        "SELECT client, session, max(date),
            CASE WHEN min(model) = max(model) THEN min(model) END,
            max(stamp) AS last_timestamp,
            ?11 = '' OR instr(lower(session), lower(?11)) > 0
                OR instr(lower(client), lower(?11)) > 0
                OR max(instr(lower(model), lower(?11))) > 0 AS matches_search
        FROM (SELECT client,{SESSION_SQL} AS session,date,model,json_extract(body,'$.timestampMs') AS stamp
              FROM effective_usage{predicate} AND {SESSION_SQL} != '' LIMIT -1 OFFSET 0)
        GROUP BY client, session
        ORDER BY max(date) DESC, last_timestamp DESC, client, session"
    );
    let mut stmt = db.connection.prepare(&sql)?;
    let params = query.filter.sql_parameters().into_iter().chain([&search as &dyn ToSql]);
    let mut rows = stmt.query(params_from_iter(params))?;
    let mut options = Vec::new();
    while let Some(row) = rows.next()? {
        let id = ConversationId {
            client: row.get(0)?,
            session_id: row.get(1)?,
        };
        let title = match id.client.as_str() {
            "codex" => codex_title(&codex_map, &id.session_id),
            "antigravity" => agy_map.get(&id.session_id),
            "antigravity-cli" => agy_cli_map.get(&id.session_id),
            _ => None,
        };
        if !row.get::<_, bool>(5)?
            && !title.is_some_and(|value| value.to_lowercase().contains(&title_search))
        {
            continue;
        }
        options.push(ConversationOption {
            id,
            title: title.cloned(),
            last_date: row.get(2)?,
            model: row.get(3)?,
            last_timestamp_ms: row.get(4)?,
        });
        if options.len() == 100 {
            break;
        }
    }
    Ok(options)
}
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RequestSample {
    pub requests: i64,
    pub tokens: i64,
    pub records: i64,
    pub estimated_cost_usd: Option<f64>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Summary {
    pub tokens: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fast_tokens: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fast_estimated_cost_usd: Option<f64>,
    pub token_breakdown: Tokens,
    pub known_estimated_cost_usd: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub known_cache_savings_usd: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub priced_cache_tokens: Option<i64>,
    pub unpriced_tokens: i64,
    pub cost_status: String,
    pub record_count: i64,
    pub active_days: i64,
    pub partial_days: i64,
    pub requests: Option<i64>,
    // Include the matched sample when ordinary totals cannot represent its
    // request coverage or its price coverage (even for a zero-token record).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub request_sample: Option<RequestSample>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Group {
    pub key: String,
    pub summary: Summary,
}

#[derive(Serialize)]
pub struct DailySourceUsage {
    pub date: String,
    pub client: String,
    pub source: String,
    pub tokens: i64,
}

pub fn daily_source_usage(db: &Database) -> Result<Vec<DailySourceUsage>> {
    let mut stmt = db.connection.prepare(
        "SELECT date, client, source, SUM(tokens) FROM effective_usage
         GROUP BY date, client, source ORDER BY date, client, source",
    )?;
    let rows = stmt.query_map([], |row| {
        Ok(DailySourceUsage {
            date: row.get(0)?,
            client: row.get(1)?,
            source: row.get(2)?,
            tokens: row.get(3)?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Detail {
    pub source: String,
    pub batch_id: String,
    #[serde(flatten)]
    pub record: UsageRecord,
}
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DetailPage {
    pub revision: i64,
    pub details: Vec<Detail>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Report {
    pub revision: i64,
    pub summary: Summary,
    pub daily: Vec<Group>,
    pub hourly: Option<HourlyReport>,
    pub clients: Vec<Group>,
    pub providers: Vec<Group>,
    pub models: Vec<Group>,
    pub details: Vec<Detail>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub client_models: Option<BTreeMap<String, Vec<Group>>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub codex_subagents: Option<crate::codex_subagents::Report>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub antigravity_subagents: Option<crate::codex_subagents::Report>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub antigravity_subagents_by_client: Option<BTreeMap<String, crate::codex_subagents::Report>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shared_antigravity_subagents: Option<crate::codex_subagents::Report>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub claude_subagents: Option<crate::codex_subagents::Report>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shared_claude_subagents: Option<crate::codex_subagents::Report>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HourlyReport {
    pub buckets: Vec<Group>,
    pub unallocated: Summary,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelDay {
    pub date: String,
    pub client: String,
    pub model: String,
    pub summary: Summary,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActivityReport {
    pub revision: i64,
    pub from: String,
    pub to: String,
    pub daily: Vec<Group>,
    pub model_days: Vec<ModelDay>,
    pub hourly: HourlyReport,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InsightContext {
    pub revision: i64,
    pub history: Vec<Group>,
    pub hourly_tokens: [i64; 24],
}

/// One ledger revision and dimension selection can serve every date preset.
pub(crate) struct DailyInsightCache {
    revision: i64,
    filter: Filter,
    zone: String,
    history: Vec<Group>,
    hours: BTreeMap<String, [i64; 24]>,
}

pub fn insight_context(db: &mut Database, filter: &Filter) -> Result<InsightContext> {
    filter.validate()?;
    let tx = db.connection.transaction()?;
    let revision = revision(&tx)?;
    let zone = Config::system_timezone().name();
    let mut dimensions = filter.clone();
    dimensions.from = None;
    dimensions.to = None;
    dimensions.timestamp_from_ms = None;
    dimensions.timestamp_to_ms = None;
    dimensions.offset = 0;
    dimensions.limit = None;

    let rollup = ensure_rollup(&tx, db.overview_rollup, revision, &dimensions, zone, &mut db.daily_insights)?;
    let refreshed = if db.daily_insights.as_ref().is_some_and(|c| c.revision == revision && c.zone == zone && c.filter == dimensions) {
        None
    } else {
        let history_source = SummarySource::new(&dimensions, rollup);
        let history = grouped_from(&tx, &dimensions, "date", &history_source)?;
        let mut hours = BTreeMap::<String, [i64; 24]>::new();
        let sql = if rollup {
            format!("SELECT date,hour,sum(tokens) FROM temp.overview_days{} GROUP BY date,hour", history_source.predicate)
        } else {
            format!("SELECT date,hour,sum(tokens)
                     FROM (SELECT date,{LOCAL_HOUR_KEY} AS hour,tokens
                           FROM effective_usage{WHERE_SQL} LIMIT -1 OFFSET 0) GROUP BY date,hour")
        };
        let mut stmt = tx.prepare(&sql)?;
        let params = dimensions.sql_parameters();
        let mut rows = if rollup {
            stmt.query(params_from_iter(&params[..history_source.parameters]))?
        } else {
            stmt.query(params_from_iter(params.into_iter().chain([&zone as &dyn ToSql, &false])))?
        };
        while let Some(row) = rows.next()? {
            if let Some(key) = row.get::<_, Option<String>>(1)? {
                let hour = key.parse::<usize>()?;
                hours.entry(row.get(0)?).or_default()[hour] = row.get(2)?;
            }
        }
        Some(DailyInsightCache { revision, filter: dimensions, zone: zone.to_owned(), history, hours })
    };
    let cache = refreshed.as_ref().or(db.daily_insights.as_ref()).expect("initialized above");
    let history = cache.history.iter().take_while(|g| filter.to.as_ref().is_none_or(|to| &g.key <= to)).cloned().collect();
    let mut hourly_tokens = [0; 24];
    if filter.timestamp_from_ms.is_some() {
        for group in hourly_aggregate(&tx, filter, false)?.buckets {
            hourly_tokens[group.key.parse::<usize>()?] = group.summary.tokens;
        }
    } else {
        use std::ops::Bound::{Included, Unbounded};
        let from = filter.from.as_ref().map_or(Unbounded, Included);
        let to = filter.to.as_ref().map_or(Unbounded, Included);
        for (_, hours) in cache.hours.range::<String, _>((from, to)) {
            for (total, hourly) in hourly_tokens.iter_mut().zip(hours) { *total += hourly; }
        }
    }
    tx.commit()?;
    if refreshed.is_some() { db.daily_insights = refreshed; }
    if rollup { db.overview_rollup = Some((revision, zone)); }
    Ok(InsightContext { revision, history, hourly_tokens })
}

pub fn activity(db: &mut Database, f: &Filter) -> Result<ActivityReport> {
    f.validate()?;
    let from = f.from.as_deref().ok_or_else(|| anyhow::anyhow!("activity requires a start date"))?;
    let to = f.to.as_deref().ok_or_else(|| anyhow::anyhow!("activity requires an end date"))?;
    let start = chrono::NaiveDate::parse_from_str(from, "%Y-%m-%d")?;
    let end = chrono::NaiveDate::parse_from_str(to, "%Y-%m-%d")?;
    ensure!((end - start).num_days() <= 366, "activity range must not exceed 367 days");
    let tx = db.connection.transaction()?;
    let revision = revision(&tx)?;
    let zone = Config::system_timezone().name();
    let rollup = ensure_rollup(&tx, db.overview_rollup, revision, f, zone, &mut db.daily_insights)?;
    let source = SummarySource::new(f, rollup);
    let daily = grouped_from(&tx, f, "date", &source)?;
    let select = source.select("date,client,model");
    let model_days = tx.prepare(&format!("{select} GROUP BY date,client,model ORDER BY date,client,model"))?
        .query_map(params_from_iter(&f.sql_parameters()[..source.parameters]), |r| {
            Ok(ModelDay { date: r.get(0)?, client: r.get(1)?, model: r.get(2)?, summary: read_summary(r, 3)? })
        })?.collect::<rusqlite::Result<Vec<_>>>()?;
    let hourly = if rollup {
        let sql = format!("{} GROUP BY hour ORDER BY hour", source.select("hour"));
        let mut stmt = tx.prepare(&sql)?;
        let rows = stmt.query(params_from_iter(&f.sql_parameters()[..source.parameters]))?;
        read_hours(rows)?
    } else {
        hourly_aggregate(&tx, f, false)?
    };
    let result = ActivityReport { revision, from: from.into(), to: to.into(), daily, model_days, hourly };
    tx.commit()?;
    if rollup { db.overview_rollup = Some((revision, zone)); }
    Ok(result)
}
pub(crate) const SESSION_SQL: &str = "json_extract(body, '$.sessionId')";
pub(crate) const WHERE_SQL:&str=" WHERE (CASE WHEN ?7 IS NOT NULL AND json_extract(body,'$.timestampMs') IS NOT NULL AND coalesce(json_extract(body,'$.metadata.granularity')!='day',1) THEN json_extract(body,'$.timestampMs')>=?7 AND json_extract(body,'$.timestampMs')<?8 ELSE (?1 IS NULL OR date>=?1) AND (?2 IS NULL OR date<=?2) END) AND (?3 IS NULL OR client=?3) AND (?4 IS NULL OR provider=?4) AND (?5 IS NULL OR model=?5) AND (?6 IS NULL OR source=?6) AND (?9 IS NULL OR client=?9 AND json_extract(body, '$.sessionId')=?10)";
// Both raw queries and the small per-day projection must expose exactly
// the same columns to read_summary, including partial and zero-token samples.
macro_rules! summary_sql {
    ($partial:expr, $fast:expr) => {
        concat!("coalesce(sum(tokens),0),coalesce(sum(input),0),coalesce(sum(output),0),
        coalesce(sum(cache_read),0),coalesce(sum(cache_write),0),coalesce(sum(reasoning),0),
        sum(estimated_cost),coalesce(sum(CASE WHEN estimated_cost IS NULL THEN tokens ELSE 0 END),0),
        count(*),count(DISTINCT CASE WHEN tokens>0 THEN date END),
        CASE WHEN count(requests)=count(*) THEN sum(requests) END,
        count(DISTINCT CASE WHEN ", $partial, " THEN date END),
        sum(CASE WHEN ", $fast, " THEN tokens END),
        sum(CASE WHEN ", $fast, " THEN estimated_cost END),
        sum(cache_savings_usd),
        sum(CASE WHEN cache_savings_usd IS NOT NULL THEN cache_read + cache_write END),
        sum(requests) FILTER (WHERE requests>0),sum(tokens) FILTER (WHERE requests>0),
        count(*) FILTER (WHERE requests>0),sum(estimated_cost) FILTER (WHERE requests>0),
        count(*) FILTER (WHERE requests>0 AND (estimated_cost IS NULL OR ", $partial, "))")
    };
}
macro_rules! partial_day {
    () => { "json_extract(body,'$.metadata.partialDay')=1" };
}
macro_rules! fast_request {
    () => { "json_extract(body,'$.metadata.inferenceSpeed.speed')='fast'
             AND json_extract(body,'$.metadata.inferenceSpeed.source') IN ('selected','reported')" };
}
pub(crate) const SUMMARY_SQL: &str = summary_sql!(partial_day!(), fast_request!());
pub(crate) const PROJECTED_SUMMARY: &str = summary_sql!("is_partial", "is_fast");
pub(crate) const PROJECTED_INPUTS: &str = concat!(
    "tokens,input,output,cache_read,cache_write,reasoning,estimated_cost,requests,cache_savings_usd,",
    partial_day!(), " AS is_partial,", fast_request!(), " AS is_fast"
);

pub(crate) fn read_summary(row: &Row<'_>, start: usize) -> rusqlite::Result<Summary> {
    let known: Option<f64> = row.get(start + 6)?;
    let pending: i64 = row.get(start + 7)?;
    let count: i64 = row.get(start + 8)?;
    let measured: i64 = row.get(start + 18)?;
    let partial_days: i64 = row.get(start + 11)?;
    let unknown_prices: i64 = row.get(start + 20)?;
    let total_looks_priced = known.is_some() && pending == 0 && partial_days == 0;
    let request_sample = if measured > 0 && (measured < count || (unknown_prices > 0 && total_looks_priced)) {
        Some(RequestSample {
            requests: row.get(start + 16)?,
            tokens: row.get(start + 17)?,
            records: measured,
            estimated_cost_usd: if unknown_prices == 0 { row.get(start + 19)? } else { None },
        })
    } else { None };
    Ok(Summary {
        request_sample,
        tokens: row.get(start)?,
        token_breakdown: Tokens {
            input: row.get(start + 1)?,
            output: row.get(start + 2)?,
            cache_read: row.get(start + 3)?,
            cache_write: row.get(start + 4)?,
            reasoning: row.get(start + 5)?,
        },
        known_estimated_cost_usd: known,
        unpriced_tokens: pending,
        cost_status: if count == 0 {
            "empty"
        } else if known.is_none() {
            "unknown"
        } else if pending > 0 {
            "partial"
        } else {
            "complete"
        }
        .into(),
        record_count: count,
        active_days: row.get(start + 9)?,
        requests: row.get(start + 10)?,
        partial_days,
        fast_tokens: row.get(start + 12)?,
        fast_estimated_cost_usd: row.get(start + 13)?,
        known_cache_savings_usd: row.get(start + 14)?,
        priced_cache_tokens: row.get(start + 15)?,
    })
}
// The rollup belongs to the connection. Publish its key only after the
// surrounding read transaction commits, so a failed rebuild can be retried.
fn ensure_rollup(
    c: &Connection,
    prior: Option<(i64, &'static str)>,
    revision: i64,
    filter: &Filter,
    zone: &'static str,
    insights: &mut Option<DailyInsightCache>,
) -> Result<bool> {
    if filter.conversation.is_some() || filter.timestamp_from_ms.is_some() {
        return Ok(false);
    }
    let children = c.query_row("SELECT EXISTS(SELECT 1 FROM codex_activity_threads WHERE depth > 0)", [], |r| r.get::<_, bool>(0))?;
    let changed = crate::usage_changes::overview(c, zone, children)?;
    let dates = if prior.is_some_and(|(rev, previous_zone)| rev <= revision && previous_zone == zone) {
        changed.as_deref()
    } else {
        None
    };
    // The change tracker also covers writes that did not advance revision.
    // A rolled-back refresh can safely discard the derived cache, but must
    // never publish new insight values before committing the transaction.
    if dates != Some(&[]) {
        *insights = None;
        refresh_daily_rollup(c, zone, children, dates)?;
    }
    Ok(true)
}

// A whole-ledger GROUP BY carries the JSON body and record key into SQLite's
// external sort. Bound the sort by archive date, using the date/client index.
// LIMIT -1 OFFSET 0 prevents flattening the projection back into the sorter.
// The hour is the local wall-clock hour. Exact single-day charts still use
// the timestamp-aware path so repeated hours on DST days remain distinct.
fn day_projection() -> String {
    format!("INSERT INTO temp.overview_days
        SELECT date,client,provider,model,source,hour,{PROJECTED_SUMMARY}
        FROM (SELECT date,client,provider,model,source,{LOCAL_HOUR_KEY} AS hour,{PROJECTED_INPUTS}
              FROM effective_usage WHERE date=?1 LIMIT -1 OFFSET 0)
        GROUP BY date,client,provider,model,source,hour")
}

fn create_daily_tables(c: &Connection, children: bool) -> Result<()> {
    c.execute_batch(
        "DROP TABLE IF EXISTS temp.overview_days;
         CREATE TEMP TABLE overview_days(
             date,client,provider,model,source,hour,tokens,input,output,cache_read,cache_write,
             reasoning,estimated_cost,unpriced,records,active_days,requests,partial_days,
             fast_tokens,fast_cost,cache_savings,priced_cache_tokens,measured_requests,
             measured_tokens,measured_records,measured_cost,measured_unknown_prices);
         DROP TABLE IF EXISTS temp.overview_codex_days;"
    )?;
    if children {
        c.execute_batch("CREATE TEMP TABLE overview_codex_days(date,provider,model,session,tokens,estimated_cost,unpriced)")?;
    }
    Ok(())
}

fn refresh_daily_rollup(c: &Connection, zone: &str, children: bool, dates: Option<&[String]>) -> Result<()> {
    if dates.is_none() { create_daily_tables(c, children)?; }
    let mut day = c.prepare(&day_projection())?;
    let mut sessions = if children {
        Some(c.prepare(&format!(
            "INSERT INTO temp.overview_codex_days
             SELECT date,provider,model,session,sum(tokens),sum(estimated_cost),
                    sum(CASE WHEN estimated_cost IS NULL THEN tokens ELSE 0 END)
             FROM (SELECT date,provider,model,{SESSION_SQL} AS session,tokens,estimated_cost
                   FROM effective_usage WHERE date=?1 AND client='codex' AND source='local'
                   LIMIT -1 OFFSET 0)
             WHERE session IS NOT NULL GROUP BY date,provider,model,session"
        ))?)
    } else { None };
    let mut insert = |date: &str| -> Result<()> {
        day.execute(rusqlite::named_params!{"?1": date, "?11": zone, "?12": false})?;
        if let Some(stmt) = &mut sessions { stmt.execute([date])?; }
        Ok(())
    };
    if let Some(dates) = dates {
        // The last selected source may have disappeared. Remove the old
        // rows even if the day no longer occurs in coverage_choices.
        let mut remove = c.prepare("DELETE FROM temp.overview_days WHERE date=?1")?;
        let mut remove_sessions = children
            .then(|| c.prepare("DELETE FROM temp.overview_codex_days WHERE date=?1"))
            .transpose()?;
        for date in dates {
            remove.execute([date])?;
            if let Some(stmt) = &mut remove_sessions { stmt.execute([date])?; }
            insert(date)?;
        }
        return Ok(());
    }
    let mut days = c.prepare("SELECT DISTINCT date FROM coverage_choices ORDER BY date")?;
    for date in days.query_map([], |r| r.get::<_, String>(0))? {
        insert(&date?)?;
    }
    c.execute_batch("CREATE INDEX temp.overview_days_date ON overview_days(date)")?;
    if children {
        c.execute_batch("CREATE INDEX temp.overview_codex_date ON overview_codex_days(date)")?;
    }
    Ok(())
}

pub(crate) const ROLLUP_SUMMARY: &str = "coalesce(sum(tokens),0),coalesce(sum(input),0),coalesce(sum(output),0),
    coalesce(sum(cache_read),0),coalesce(sum(cache_write),0),coalesce(sum(reasoning),0),
    sum(estimated_cost),coalesce(sum(unpriced),0),coalesce(sum(records),0),
    count(DISTINCT CASE WHEN active_days>0 THEN date END),
    CASE WHEN count(requests)=count(*) THEN sum(requests) END,
    count(DISTINCT CASE WHEN partial_days>0 THEN date END),
    sum(fast_tokens),sum(fast_cost),sum(cache_savings),sum(priced_cache_tokens),
    sum(measured_requests),sum(measured_tokens),coalesce(sum(measured_records),0),
    sum(measured_cost),coalesce(sum(measured_unknown_prices),0)";

struct SummarySource {
    rollup: bool,
    indexed_groups: &'static [&'static str],
    predicate: String,
    parameters: usize,
}

impl SummarySource {
    fn new(f: &Filter, rollup: bool) -> Self {
        if rollup {
            Self {
                rollup,
                indexed_groups: &["date"],
                predicate: " WHERE (?1 IS NULL OR date>=?1) AND (?2 IS NULL OR date<=?2)
                    AND (?3 IS NULL OR client=?3) AND (?4 IS NULL OR provider=?4)
                    AND (?5 IS NULL OR model=?5) AND (?6 IS NULL OR source=?6)".into(),
                parameters: 6,
            }
        } else {
            Self {
                rollup,
                indexed_groups: if f.timestamp_from_ms.is_some() {
                    &[]
                } else if f.from.is_some() || f.to.is_some() {
                    &["date"]
                } else {
                    &["date", "client", "model"]
                },
                predicate: f.indexed_where(),
                parameters: 10,
            }
        }
    }

    // Group keys are fixed at the call sites. Full scans can follow an index
    // on date, client or model. Date ranges only retain date order, and the
    // two index ranges for a timestamp window can interleave archive dates.
    fn select(&self, groups: &str) -> String {
        let comma = if groups.is_empty() { "" } else { "," };
        let predicate = &self.predicate;
        if self.rollup {
            format!("SELECT {groups}{comma}{ROLLUP_SUMMARY} FROM temp.overview_days{predicate}")
        } else if groups.is_empty() || self.indexed_groups.contains(&groups) {
            format!("SELECT {groups}{comma}{SUMMARY_SQL} FROM effective_usage{predicate}")
        } else {
            // Apply the indexed filter before the projection. Prevent SQLite
            // from flattening it and sorting the full body and ledger key.
            format!("SELECT {groups},{PROJECTED_SUMMARY}
                     FROM (SELECT date,client,provider,model,{PROJECTED_INPUTS}
                           FROM effective_usage{predicate} LIMIT -1 OFFSET 0)")
        }
    }
}

fn grouped_from(c: &Connection, f: &Filter, column: &str, source: &SummarySource) -> Result<Vec<Group>> {
    // Columns come only from the fixed call sites below.
    let select = source.select(column);
    let order = if column == "date" { "date ASC" } else { "sum(tokens) DESC" };
    let sql = format!("{select} GROUP BY {column} ORDER BY {order}");
    Ok(c.prepare(&sql)?
        .query_map(
            params_from_iter(&f.sql_parameters()[..source.parameters]),
            |r| {
                Ok(Group {
                    key: r.get(0)?,
                    summary: read_summary(r, 1)?,
                })
            },
        )?
        .collect::<rusqlite::Result<_>>()?)
}

fn models_by_client(c: &Connection, f: &Filter, source: &SummarySource) -> Result<BTreeMap<String, Vec<Group>>> {
    let select = source.select("client,model");
    let sql = format!("{select} GROUP BY client,model ORDER BY client,sum(tokens) DESC,model");
    let mut statement = c.prepare(&sql)?;
    let rows = statement.query_map(params_from_iter(&f.sql_parameters()[..source.parameters]), |row| {
        Ok((
            row.get::<_, String>(0)?,
            Group {
                key: row.get(1)?,
                summary: read_summary(row, 2)?,
            },
        ))
    })?;
    let mut groups = BTreeMap::<String, Vec<Group>>::new();
    for row in rows {
        let (client, model) = row?;
        groups.entry(client).or_default().push(model);
    }
    Ok(groups)
}

fn hourly(c: &Connection, f: &Filter) -> Result<Option<HourlyReport>> {
    if f.timestamp_from_ms.is_some() || f.from.is_none() || f.from != f.to {
        return Ok(None);
    }
    Ok(Some(hourly_aggregate(c, f, true)?))
}
pub(crate) fn reporting_hour_sql(format: &str) -> (String, String) {
    // Imported daily totals cannot be reconstructed as hourly activity. Only
    // timestamps that belong to the selected Beijing reporting day qualify.
    let timestamp = "json_extract(body, '$.timestampMs') / 1000.0";
    let timed = format!("coalesce(json_extract(body, '$.metadata.granularity') NOT IN ('day', 'sourceRecord'), 1) AND coalesce(strftime('%Y-%m-%d', {timestamp}, 'unixepoch', '+8 hours') = date, 0)");
    (timed, format!("strftime('{format}', {timestamp}, 'unixepoch', '+8 hours')"))
}
pub(crate) fn register_local_hour(c: &Connection) -> Result<()> {
    c.create_scalar_function(
        "local_usage_hour",
        4,
        FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| {
            let Some(instant) = ctx
                .get::<Option<i64>>(0)?
                .and_then(DateTime::from_timestamp_millis)
            else {
                return Ok(None);
            };
            let zone = ctx.get_or_create_aux(1, |value| {
                value.as_str()?.parse::<chrono_tz::Tz>().map_err(anyhow::Error::msg)
            })?;
            let local = instant.with_timezone(&*zone);
            let day = local.date_naive();
            if day.format("%Y-%m-%d").to_string() != ctx.get::<String>(2)? {
                return Ok(None);
            }
            if !ctx.get::<bool>(3)? {
                return Ok(Some(format!("{:02}", local.hour())));
            }
            // Anchor the chart's hours at local midnight, including short or long DST days.
            let midnight = day.and_time(chrono::NaiveTime::MIN);
            let start = zone
                .from_local_datetime(&midnight)
                .earliest()
                .or_else(|| chrono_tz::GapInfo::new(&midnight, &zone)?.end);
            Ok(start.and_then(|start| {
                let elapsed_hours = (instant.timestamp() - start.timestamp()) / 3600;
                let bucket = start.checked_add_signed(chrono::TimeDelta::hours(elapsed_hours))?;
                Some(bucket.to_rfc3339_opts(SecondsFormat::Secs, false))
            }))
        },
    )?;
    Ok(())
}

const LOCAL_HOUR_KEY: &str = "CASE WHEN coalesce(json_extract(body,'$.metadata.granularity') NOT IN ('day','sourceRecord'),1)
               THEN local_usage_hour(json_extract(body,'$.timestampMs'),?11,date,?12) END";

fn hourly_sql(f: &Filter, include_day: bool) -> String {
    let order = if include_day { "julianday(hour)" } else { "hour" };
    let predicate = f.indexed_where();
    format!("SELECT hour,{PROJECTED_SUMMARY}
             FROM (SELECT date,{LOCAL_HOUR_KEY} AS hour,{PROJECTED_INPUTS}
                   FROM effective_usage{predicate} LIMIT -1 OFFSET 0)
             GROUP BY hour ORDER BY {order}")
}

fn hourly_aggregate(c: &Connection, f: &Filter, include_day: bool) -> Result<HourlyReport> {
    let zone = Config::system_timezone().name();
    let params = f.sql_parameters().into_iter().chain([&zone as &dyn ToSql, &include_day]);
    let mut stmt = c.prepare(&hourly_sql(f, include_day))?;
    let rows = stmt.query(params_from_iter(params))?;
    read_hours(rows)
}

fn read_hours(mut rows: rusqlite::Rows<'_>) -> Result<HourlyReport> {
    let mut buckets = Vec::new();
    let mut unallocated = Summary { cost_status: "empty".into(), ..Default::default() };
    while let Some(row) = rows.next()? {
        let summary = read_summary(row, 1)?;
        if let Some(key) = row.get(0)? {
            buckets.push(Group { key, summary });
        } else {
            unallocated = summary;
        }
    }
    Ok(HourlyReport { buckets, unallocated })
}
pub fn report(db: &mut Database, f: &Filter) -> Result<Report> {
    usage_report(db, f, None)
}

#[derive(Serialize)]
pub struct LiveUsage {
    revision: i64,
    summary: Summary,
    clients: Vec<Group>,
}

/// The HUD and menu bar only display the total and its per-tool breakdown.
pub fn live_usage(db: &mut Database, f: &Filter) -> Result<LiveUsage> {
    f.validate()?;
    let tx = db.connection.transaction()?;
    let source = SummarySource::new(f, false);
    let revision = revision(&tx)?;
    let summary = tx.query_row(
        &source.select(""),
        params_from_iter(&f.sql_parameters()[..source.parameters]),
        |row| read_summary(row, 0),
    )?;
    let clients = grouped_from(&tx, f, "client", &source)?;
    tx.commit()?;
    Ok(LiveUsage { revision, summary, clients })
}

pub fn overview(db: &mut Database, f: &Filter, home: &Path) -> Result<Report> {
    overview_with_claude_paths(db, f, home, &[])
}

pub(crate) fn overview_with_claude_paths(
    db: &mut Database,
    f: &Filter,
    home: &Path,
    claude_paths: &[PathBuf],
) -> Result<Report> {
    let mut report = usage_report(db, f, Some(home))?;
    if let Some(subagents) = &mut report.codex_subagents {
        crate::codex_subagents::add_titles(subagents, home);
    }
    crate::claude_subagents::add_titles(
        [&mut report.claude_subagents, &mut report.shared_claude_subagents],
        home,
        claude_paths,
    );
    Ok(report)
}

fn detail_rows(connection: &Connection, f: &Filter) -> Result<Vec<Detail>> {
    let rows = {
        let mut stmt = connection.prepare(&format!("{} LIMIT ?11 OFFSET ?12", f.detail_sql()))?;
        let limit = f.limit.unwrap_or(200);
        let params = f.sql_parameters().into_iter().chain([&limit as &dyn ToSql, &f.offset]);
        let rows = stmt
            .query_map(
                params_from_iter(params),
                |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, String>(2)?,
                    ))
                },
            )?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        rows
    };
    rows
        .into_iter()
        .map(|(source, batch_id, body)| {
            Ok(Detail {
                source,
                batch_id,
                record: serde_json::from_str(&body)?,
            })
        })
        .collect()
}

pub fn detail_page(db: &mut Database, f: &Filter) -> Result<DetailPage> {
    f.validate()?;
    let tx = db.connection.transaction()?;
    let revision = revision(&tx)?;
    let details = detail_rows(&tx, f)?;
    tx.commit()?;
    Ok(DetailPage { revision, details })
}

fn usage_report(db: &mut Database, f: &Filter, overview_home: Option<&Path>) -> Result<Report> {
    let include_overview_fields = overview_home.is_some();
    f.validate()?;
    let tx = db.connection.transaction()?;
    let revision = revision(&tx)?;
    let zone = Config::system_timezone().name();
    let rollup = include_overview_fields && ensure_rollup(&tx, db.overview_rollup, revision, f, zone, &mut db.daily_insights)?;
    let source = SummarySource::new(f, rollup);
    let summary = tx.query_row(
        &source.select(""),
        params_from_iter(&f.sql_parameters()[..source.parameters]),
        |r| read_summary(r, 0),
    )?;
    let details = detail_rows(&tx, f)?;
    let antigravity_subagents = overview_home
        .map(|home| crate::antigravity_subagents::reports(&tx, f, home))
        .transpose()?
        .unwrap_or_default();
    let shared_antigravity_subagents = overview_home
        .map(|home| crate::antigravity_subagents::shared_report(&tx, f, home))
        .transpose()?
        .flatten();
    let result = Report {
        revision,
        summary,
        daily: grouped_from(&tx, f, "date", &source)?,
        hourly: hourly(&tx, f)?,
        clients: grouped_from(&tx, f, "client", &source)?,
        providers: grouped_from(&tx, f, "provider", &source)?,
        models: grouped_from(&tx, f, "model", &source)?,
        details,
        client_models: if include_overview_fields {
            Some(models_by_client(&tx, f, &source)?)
        } else {
            None
        },
        codex_subagents: if include_overview_fields {
            crate::codex_subagents::query(&tx, f)?
        } else {
            None
        },
        antigravity_subagents: antigravity_subagents.family,
        antigravity_subagents_by_client: (!antigravity_subagents.by_client.is_empty())
            .then_some(antigravity_subagents.by_client),
        shared_antigravity_subagents,
        claude_subagents: if include_overview_fields {
            crate::claude_subagents::query(&tx, f, false)?
        } else {
            None
        },
        shared_claude_subagents: if include_overview_fields {
            crate::claude_subagents::query(&tx, f, true)?
        } else {
            None
        },
    };
    tx.commit()?;
    if rollup { db.overview_rollup = Some((revision, zone)); }
    Ok(result)
}

#[cfg(test)]
mod rollup_tests {
    use super::*;

    #[test]
    fn raw_grouping_projects_before_sorting_and_preserves_indexed_scans() {
        let dir = tempfile::tempdir().unwrap();
        let db = Database::open(dir.path()).unwrap();
        let plan = |sql: &str| {
            let mut stmt = db.connection.prepare(&format!("EXPLAIN QUERY PLAN {sql}")).unwrap();
            let params = vec![Null; stmt.parameter_count()];
            let rows = stmt.query_map(params_from_iter(params), |row| row.get::<_, String>(3)).unwrap();
            rows.collect::<rusqlite::Result<Vec<_>>>().unwrap().join("\n")
        };
        let filter = Filter {
            from: Some("2026-11-05".into()),
            to: Some("2026-11-05".into()),
            timestamp_from_ms: Some(1),
            timestamp_to_ms: Some(2),
            ..Default::default()
        };
        let raw = SummarySource::new(&filter, false);
        for sql in [
            format!("{} GROUP BY client ORDER BY sum(tokens) DESC", raw.select("client")),
            format!("{} GROUP BY date ORDER BY date", raw.select("date")),
            format!("{} GROUP BY date,client,model", raw.select("date,client,model")),
            hourly_sql(&filter, false),
        ] {
            let grouped = plan(&sql);
            assert!(grouped.contains("CO-ROUTINE"), "SQLite flattened the compact projection: {grouped}");
            assert!(grouped.contains("usage_timestamp_ms") && grouped.contains("usage_day_fallback"),
                    "timestamp and daily fallback should both use indexes: {grouped}");
        }
        let total = plan(&raw.select(""));
        assert!(!total.contains("CO-ROUTINE"), "totals need no grouping projection: {total}");
        let all = SummarySource::new(&Filter::default(), false);
        for (group, index) in [
            ("date", "usage_date_client"),
            ("client", "usage_tool_source_date"),
            ("model", "usage_model_provider"),
        ] {
            let grouped = plan(&format!("{} GROUP BY {group}", all.select(group)));
            assert!(grouped.contains(index) && !grouped.contains("TEMP B-TREE FOR GROUP BY"),
                    "{group} should stream in index order: {grouped}");
        }
    }

    #[test]
    fn rollup_sorts_a_projected_day_and_invalidates_on_zone_change() {
        let dir = tempfile::tempdir().unwrap();
        let mut db = Database::open(dir.path()).unwrap();
        let tx = db.connection.transaction().unwrap();
        let c = &*tx;
        let mut insights = None;
        ensure_rollup(c, None, 1, &Filter::default(), "UTC", &mut insights).unwrap();
        let plan = c.prepare(&format!("EXPLAIN QUERY PLAN {}", day_projection())).unwrap()
            .query_map(rusqlite::named_params!{"?1": "2026-01-01", "?11": "UTC", "?12": false},
                       |row| row.get::<_, String>(3)).unwrap()
            .collect::<rusqlite::Result<Vec<_>>>().unwrap().join("\n");
        assert!(plan.contains("CO-ROUTINE"), "SQLite flattened the compact projection: {plan}");
        assert!(plan.contains("usage_date_client (date=?"), "expected a bounded date lookup: {plan}");

        c.execute("INSERT INTO temp.overview_days(date) VALUES ('sentinel')", []).unwrap();
        let prior = Some((1, "UTC"));
        let rows = || c.query_row("SELECT count(*) FROM temp.overview_days", [], |r| r.get::<_, i64>(0)).unwrap();
        assert!(ensure_rollup(c, prior, 1, &Filter::default(), "UTC", &mut insights).unwrap());
        assert_eq!(rows(), 1);
        assert!(ensure_rollup(c, prior, 1, &Filter::default(), "Asia/Shanghai", &mut insights).unwrap());
        assert_eq!(rows(), 0);
    }
}

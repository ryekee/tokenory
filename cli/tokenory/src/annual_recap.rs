// [INPUT]: Effective usage ledger, completed local turns, price snapshots, and Codex/Antigravity/Claude subagent records.
// [OUTPUT]: Available natural years and a Beijing-time camelCase AnnualRecapDevicePayload matching Swift AnnualRecap.swift.
// [POS]: Read-only annual aggregation with a worker-local cache scoped to ledger revision and archive timezone; degrades safely when snapshots or optional tables are empty.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    claude_subagents::{first_requests_sql, AGENT_ID_SQL},
    config::Config,
    db::{revision, Database},
    device_snapshot::{reporting_date_sql, AGENT_START_DATE, REPORTING_TIMEZONE},
    pricing::{self, PriceSnapshot},
    queries::reporting_hour_sql,
    usage::UsageRecord,
};
use anyhow::{Context, Result};
use chrono::{DateTime, Datelike, NaiveDate, NaiveTime, TimeZone, Timelike};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};

const SCHEMA_VERSION: u32 = 1;
const MAX_PEAK_DAYS: usize = 5;
const MAX_TOP_NIGHTS: usize = 5;
const MAX_TOP_AUTO_RUNS: usize = 5;
const MAX_TOP_SUBAGENT_NAMES: usize = 12;

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AnnualRecapDevicePayload {
    pub schema_version: u32,
    pub year: i32,
    pub revision: i64,
    pub timezone: String,
    pub date_min: Option<String>,
    pub date_max: Option<String>,
    pub active_days: u64,
    pub total_tokens: u64,
    pub total_input: u64,
    pub total_output: u64,
    pub total_cache_read: u64,
    pub total_cache_write: u64,
    pub total_reasoning: u64,
    pub total_cost_usd: f64,
    pub unpriced_tokens: u64,
    pub cache_savings_usd: f64,
    pub priced_cache_tokens: u64,
    pub total_requests: u64,
    pub total_agent_work_ms: u64,
    pub daily_tokens: BTreeMap<String, u64>,
    pub daily_cost_usd: BTreeMap<String, f64>,
    pub daily_agent_work_ms: BTreeMap<String, u64>,
    pub months: Vec<AnnualRecapMonth>,
    pub clients: Vec<AnnualRecapClient>,
    pub models: Vec<AnnualRecapModel>,
    pub hourly_tokens: [u64; 24],
    pub hourly_human_starts: [u64; 24],
    pub weekday_tokens: [u64; 7],
    pub effort_counts: BTreeMap<String, u64>,
    pub speed_tokens: BTreeMap<String, u64>,
    pub total_turns: u64,
    pub total_tool_calls: u64,
    pub peak_days: Vec<AnnualRecapPeakDay>,
    pub top_human_nights: Vec<AnnualRecapHumanNight>,
    pub top_auto_runs: Vec<AnnualRecapAutoRun>,
    pub subagents: AnnualRecapSubagents,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AnnualRecapMonth {
    pub month: String,
    pub tokens: u64,
    pub cost_usd: f64,
    pub top_client: Option<String>,
    pub client_tokens: BTreeMap<String, u64>,
    pub top_model: Option<String>,
    pub top_model_tokens: u64,
    pub model_tokens: BTreeMap<String, u64>,
    pub speed_tokens: BTreeMap<String, u64>,
    pub effort_counts: BTreeMap<String, u64>,
    pub turns: u64,
    pub total_tool_calls: u64,
    pub codex_subagents: u64,
    pub antigravity_subagents: u64,
    pub claude_subagents: u64,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AnnualRecapClient {
    pub client: String,
    pub tokens: u64,
    pub cost_usd: f64,
    pub active_days: u64,
    pub first_date: Option<String>,
    pub last_date: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AnnualRecapModel {
    pub model: String,
    pub provider: String,
    pub tokens: u64,
    pub cost_usd: f64,
    pub active_days: u64,
    pub first_date: Option<String>,
    pub last_date: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AnnualRecapPeakDay {
    pub date: String,
    pub tokens: u64,
    pub cost_usd: f64,
    pub top_client: Option<String>,
    pub top_model: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AnnualRecapHumanNight {
    pub date: String,
    pub hour: u32,
    pub client: String,
    pub tokens: u64,
    pub turns: u64,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AnnualRecapAutoRun {
    pub date: String,
    pub hour: u32,
    pub client: String,
    pub model: Option<String>,
    pub tokens: u64,
    pub tool_calls: u64,
    pub duration_ms: u64,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct AnnualRecapSubagents {
    pub total: u64,
    pub codex_total: u64,
    pub codex_max_depth: u32,
    pub codex_top_names: BTreeMap<String, u64>,
    pub codex_peak_day: Option<String>,
    pub codex_peak_count: u64,
    #[serde(default)]
    pub codex_daily_counts: BTreeMap<String, u64>,
    pub antigravity_total: u64,
    pub antigravity_top_names: BTreeMap<String, u64>,
    pub claude_total: u64,
}

/// Owned by one worker. Keep only a few recent years and no open SQLite
/// connection between requests, so idle readers cannot pin the WAL or page cache.
#[derive(Default)]
pub(crate) struct RecapCache {
    snapshot: Option<(i64, chrono_tz::Tz)>,
    results: std::collections::VecDeque<(Option<i32>, serde_json::Value)>,
}

impl RecapCache {
    pub(crate) fn query(
        &mut self,
        directory: &std::path::Path,
        year: Option<i32>,
    ) -> Result<serde_json::Value> {
        let mut reader = Connection::open_with_flags(
            directory.join("tokenory.sqlite3"),
            // Match rusqlite's normal single-owner mode. This connection
            // lives entirely inside one blocking job.
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        crate::queries::register_local_hour(&reader)?;
        let tx = reader.transaction()?;
        // Read the key and all aggregates in the same WAL snapshot.
        let key = (revision(&tx)?, Config::system_timezone());
        if self.snapshot != Some(key) {
            self.results.clear();
            self.snapshot = Some(key);
        }
        if let Some((_, value)) = self.results.iter().find(|(cached, _)| *cached == year) {
            return Ok(value.clone());
        }
        let value = match year {
            None => serde_json::json!({"years": years_in(&tx, key.1)?}),
            Some(y) => serde_json::to_value(compute_in(&tx, y, key.0, key.1)?)?,
        };
        self.results.push_front((year, value.clone()));
        self.results.truncate(5);
        Ok(value)
    }
}

/// Returns natural calendar years with non-zero effective usage, ordered descending.
pub fn available_years(db: &mut Database) -> Result<Vec<i32>> {
    let tx = db.connection.transaction()?;
    years_in(&tx, Config::system_timezone())
}

fn years_in(tx: &Connection, archive_zone: chrono_tz::Tz) -> Result<Vec<i32>> {
    let date = reporting_date_sql("?1");
    let mut stmt = tx.prepare(&format!(
        "SELECT DISTINCT CAST(substr({date}, 1, 4) AS INTEGER) AS y
         FROM effective_usage r WHERE tokens > 0 ORDER BY y DESC"
    ))?;
    let years = stmt
        .query_map([archive_zone.name()], |row| row.get::<_, i32>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?
        .into_iter()
        .filter(|y| *y > 0)
        .collect();
    Ok(years)
}

/// Aggregates a full calendar year (`YYYY-01-01..=YYYY-12-31`) from the local ledger.
pub fn compute(db: &mut Database, year: i32) -> Result<AnnualRecapDevicePayload> {
    let tx = db.connection.transaction()?;
    compute_in(&tx, year, revision(&tx)?, Config::system_timezone())
}

fn compute_in(
    tx: &Connection,
    year: i32,
    ledger_revision: i64,
    archive_zone: chrono_tz::Tz,
) -> Result<AnnualRecapDevicePayload> {
    let from = format!("{year:04}-01-01");
    let to = format!("{year:04}-12-31");
    let zone = REPORTING_TIMEZONE.parse::<chrono_tz::Tz>()?;
    let daily_agg = query_daily_usage(tx, &from, &to, archive_zone.name())?;
    let totals = daily_agg.totals;

    let mut weekday_tokens = [0_u64; 7];
    for (date, tokens) in &daily_agg.daily_tokens {
        if let Ok(naive) = NaiveDate::parse_from_str(date, "%Y-%m-%d") {
            let idx = naive.weekday().num_days_from_monday() as usize;
            weekday_tokens[idx] = weekday_tokens[idx].saturating_add(*tokens);
        }
    }

    let turns_agg = query_turns(tx, year, zone, &daily_agg.late_night_usage)?;
    let subagents_agg = query_subagents(tx, &from, &to, zone, archive_zone.name())?;

    let months = build_months(
        year,
        &daily_agg.monthly_usage,
        &turns_agg.monthly_turns,
        &subagents_agg.monthly_spawns,
    );

    let active_days = daily_agg.daily_tokens.len() as u64;

    Ok(AnnualRecapDevicePayload {
        schema_version: SCHEMA_VERSION,
        year,
        revision: ledger_revision,
        timezone: zone.name().to_owned(),
        date_min: daily_agg.daily_tokens.keys().next().cloned(),
        date_max: daily_agg.daily_tokens.keys().next_back().cloned(),
        active_days,
        total_tokens: totals.total_tokens,
        total_input: totals.total_input,
        total_output: totals.total_output,
        total_cache_read: totals.total_cache_read,
        total_cache_write: totals.total_cache_write,
        total_reasoning: totals.total_reasoning,
        total_cost_usd: totals.total_cost_usd,
        unpriced_tokens: totals.unpriced_tokens,
        cache_savings_usd: totals.cache_savings_usd,
        priced_cache_tokens: totals.priced_cache_tokens,
        total_requests: totals.total_requests,
        total_agent_work_ms: turns_agg.total_agent_work_ms,
        daily_tokens: daily_agg.daily_tokens,
        daily_cost_usd: daily_agg.daily_cost_usd,
        daily_agent_work_ms: turns_agg.daily_agent_work_ms,
        months,
        clients: daily_agg.clients,
        models: daily_agg.models,
        hourly_tokens: daily_agg.hourly_tokens,
        hourly_human_starts: turns_agg.hourly_human_starts,
        weekday_tokens,
        effort_counts: turns_agg.effort_counts,
        speed_tokens: daily_agg.speed_tokens,
        total_turns: turns_agg.total_turns,
        total_tool_calls: turns_agg.total_tool_calls,
        peak_days: daily_agg.peak_days,
        top_human_nights: turns_agg.top_human_nights,
        top_auto_runs: turns_agg.top_auto_runs,
        subagents: subagents_agg.summary,
    })
}

fn nonneg_u64(v: i64) -> u64 {
    v.max(0) as u64
}

fn parse_month(date: &str) -> Option<u32> {
    let m = date.get(5..7)?.parse::<u32>().ok()?;
    (1..=12).contains(&m).then_some(m)
}

fn is_late_night_hour(hour: usize) -> bool {
    hour < 5 || hour == 23
}

fn local_midnight(zone: chrono_tz::Tz, day: NaiveDate) -> Option<DateTime<chrono_tz::Tz>> {
    let midnight = day.and_time(NaiveTime::MIN);
    zone.from_local_datetime(&midnight)
        .earliest()
        .or_else(|| chrono_tz::GapInfo::new(&midnight, &zone)?.end)
}

#[derive(Default)]
struct UsageTotals {
    cache_savings_usd: f64,
    priced_cache_tokens: u64,
    total_tokens: u64,
    total_input: u64,
    total_output: u64,
    total_cache_read: u64,
    total_cache_write: u64,
    total_reasoning: u64,
    total_cost_usd: f64,
    unpriced_tokens: u64,
    total_requests: u64,
}

// Older ledgers can have pending cache backfill. Reuse each immutable rate
// snapshot once per recap and never substitute today's rates.
fn archived_savings(
    c: &Connection,
    snapshots: &mut HashMap<String, Option<PriceSnapshot>>,
    source: &str,
    body: &str,
) -> Option<f64> {
    let record = serde_json::from_str::<UsageRecord>(body).ok()?;
    let id = record.price_snapshot_id.as_deref()?;
    let snapshot = snapshots
        .entry(id.to_owned())
        .or_insert_with(|| pricing::find_snapshot(c, id).ok().flatten())
        .as_ref()?;
    pricing::estimate(source, &record, snapshot)
        .cache_savings_usd
        .filter(|n| n.is_finite())
}

#[derive(Default)]
struct MonthlyUsageAcc {
    tokens: u64,
    cost_usd: f64,
    client_tokens: BTreeMap<String, u64>,
    model_tokens: BTreeMap<String, u64>,
    speed_tokens: BTreeMap<String, u64>,
}

struct DailyUsageAgg {
    totals: UsageTotals,
    clients: Vec<AnnualRecapClient>,
    models: Vec<AnnualRecapModel>,
    hourly_tokens: [u64; 24],
    late_night_usage: HashMap<(String, u32, String), u64>,
    daily_tokens: BTreeMap<String, u64>,
    daily_cost_usd: BTreeMap<String, f64>,
    speed_tokens: BTreeMap<String, u64>,
    peak_days: Vec<AnnualRecapPeakDay>,
    monthly_usage: BTreeMap<u32, MonthlyUsageAcc>,
}

fn pick_top_btree(map: &BTreeMap<String, u64>) -> (Option<String>, u64) {
    map.iter()
        .filter(|(k, v)| !k.is_empty() && **v > 0)
        .max_by(|(k1, v1), (k2, v2)| v1.cmp(v2).then_with(|| k2.cmp(k1)))
        .map(|(k, v)| (Some(k.clone()), *v))
        .unwrap_or((None, 0))
}

fn pick_top_hash(map: &HashMap<String, u64>) -> (Option<String>, u64) {
    map.iter()
        .filter(|(k, v)| !k.is_empty() && **v > 0)
        .max_by(|(k1, v1), (k2, v2)| v1.cmp(v2).then_with(|| k2.cmp(k1)))
        .map(|(k, v)| (Some(k.clone()), *v))
        .unwrap_or((None, 0))
}

fn query_daily_usage(
    c: &Connection,
    from: &str,
    to: &str,
    archive_zone: &str,
) -> Result<DailyUsageAgg> {
    #[derive(Default)]
    struct DayAcc {
        tokens: u64,
        cost_usd: f64,
        clients: HashMap<String, u64>,
        models: HashMap<String, u64>,
    }

    let mut days = BTreeMap::<String, DayAcc>::new();
    let mut monthly_usage = BTreeMap::<u32, MonthlyUsageAcc>::new();
    let mut speed_tokens = BTreeMap::<String, u64>::new();

    #[derive(Default)]
    struct Ranking {
        tokens: u64,
        cost_usd: f64,
        dates: std::collections::BTreeSet<String>,
    }
    let mut client_usage = HashMap::<String, Ranking>::new();
    let mut model_usage = HashMap::<(String, String), Ranking>::new();
    let mut totals = UsageTotals::default();
    let mut snapshots = HashMap::new();
    let mut hourly_tokens = [0_u64; 24];
    let mut late_night_usage = HashMap::new();

    // Scan the year once. A precise timestamp can cross an archive boundary,
    // so include the neighbouring days before filtering by the shared date.
    let date_sql = reporting_date_sql("?3");
    let (timed, hour) = reporting_hour_sql("%H");
    let mut stmt = c.prepare(&format!(
        "WITH usage AS (
             SELECT {date_sql} AS date, client, model, provider, source, body,
                    tokens, input, output, cache_read, cache_write, reasoning,
                    estimated_cost, requests, cache_savings_usd
             FROM effective_usage r
             WHERE r.date BETWEEN date(?1, '-1 day') AND date(?2, '+1 day')
         )
         SELECT date, client, model, provider,
                CASE WHEN json_extract(body, '$.metadata.inferenceSpeed.speed') = 'fast'
                      AND json_extract(body, '$.metadata.inferenceSpeed.source') IN ('selected', 'reported')
                     THEN 'fast' ELSE 'standard' END,
                CASE WHEN {timed} THEN CAST({hour} AS INTEGER) END,
                tokens, input, output, cache_read, cache_write, reasoning, estimated_cost,
                requests, cache_savings_usd, source, body
         FROM usage WHERE date BETWEEN ?1 AND ?2"
    ))?;
    let mut rows = stmt.query(params![from, to, archive_zone])?;
    while let Some(row) = rows.next()? {
        let tokens = nonneg_u64(row.get(6)?);
        let read = nonneg_u64(row.get(9)?);
        let write = nonneg_u64(row.get(10)?);
        let estimated_cost: Option<f64> = row.get(12)?;
        let cost = estimated_cost.unwrap_or_default();
        totals.total_tokens += tokens;
        totals.total_input += nonneg_u64(row.get(7)?);
        totals.total_output += nonneg_u64(row.get(8)?);
        totals.total_cache_read += read;
        totals.total_cache_write += write;
        totals.total_reasoning += nonneg_u64(row.get(11)?);
        totals.total_cost_usd += cost;
        totals.total_requests += nonneg_u64(row.get::<_, Option<i64>>(13)?.unwrap_or_default());
        if estimated_cost.is_none() {
            totals.unpriced_tokens += tokens;
        } else if read + write > 0 {
            let savings = match row.get::<_, Option<f64>>(14)? {
                Some(amount) => Some(amount),
                None => archived_savings(
                    c,
                    &mut snapshots,
                    row.get_ref(15)?.as_str()?,
                    row.get_ref(16)?.as_str()?,
                ),
            };
            if let Some(amount) = savings {
                totals.cache_savings_usd += amount;
                totals.priced_cache_tokens += read + write;
            }
        }
        if tokens == 0 {
            continue;
        }
        let date: String = row.get(0)?;
        let client: String = row.get(1)?;
        let model: String = row.get(2)?;
        let provider: String = row.get(3)?;
        let speed: String = row.get(4)?;
        if let Some(hour @ 0..=23) = row.get::<_, Option<usize>>(5)? {
            hourly_tokens[hour] += tokens;
            if is_late_night_hour(hour) {
                *late_night_usage
                    .entry((date.clone(), hour as u32, client.clone()))
                    .or_default() += tokens;
            }
        }
        for rank in [
            client_usage.entry(client.clone()).or_default(),
            model_usage.entry((model.clone(), provider)).or_default(),
        ] {
            rank.tokens += tokens;
            rank.cost_usd += cost;
            rank.dates.insert(date.clone());
        }
        let day = days.entry(date.clone()).or_default();
        day.tokens = day.tokens.saturating_add(tokens);
        day.cost_usd += cost;
        *day.clients.entry(client.clone()).or_default() += tokens;
        *day.models.entry(model.clone()).or_default() += tokens;

        if tokens > 0 {
            *speed_tokens.entry(speed.clone()).or_default() += tokens;
        }

        if let Some(month) = parse_month(&date) {
            let m = monthly_usage.entry(month).or_default();
            m.tokens = m.tokens.saturating_add(tokens);
            m.cost_usd += cost;
            *m.client_tokens.entry(client).or_default() += tokens;
            *m.model_tokens.entry(model).or_default() += tokens;
            if tokens > 0 {
                *m.speed_tokens.entry(speed).or_default() += tokens;
            }
        }
    }

    let mut daily_tokens = BTreeMap::new();
    let mut daily_cost_usd = BTreeMap::new();
    let mut peak_days = Vec::with_capacity(days.len());
    for (date, acc) in days {
        daily_tokens.insert(date.clone(), acc.tokens);
        if acc.cost_usd > 0.0 {
            daily_cost_usd.insert(date.clone(), acc.cost_usd);
        }
        let (top_client, _) = pick_top_hash(&acc.clients);
        let (top_model, _) = pick_top_hash(&acc.models);
        peak_days.push(AnnualRecapPeakDay {
            date,
            tokens: acc.tokens,
            cost_usd: acc.cost_usd,
            top_client,
            top_model,
        });
    }
    peak_days.sort_by(|a, b| b.tokens.cmp(&a.tokens).then_with(|| a.date.cmp(&b.date)));
    peak_days.truncate(MAX_PEAK_DAYS);

    let mut clients: Vec<_> = client_usage
        .into_iter()
        .map(|(client, rank)| AnnualRecapClient {
            client,
            tokens: rank.tokens,
            cost_usd: rank.cost_usd,
            active_days: rank.dates.len() as u64,
            first_date: rank.dates.first().cloned(),
            last_date: rank.dates.last().cloned(),
        })
        .collect();
    clients.sort_by(|a, b| {
        b.tokens
            .cmp(&a.tokens)
            .then_with(|| a.client.cmp(&b.client))
    });
    let mut models: Vec<_> = model_usage
        .into_iter()
        .map(|((model, provider), rank)| AnnualRecapModel {
            model,
            provider,
            tokens: rank.tokens,
            cost_usd: rank.cost_usd,
            active_days: rank.dates.len() as u64,
            first_date: rank.dates.first().cloned(),
            last_date: rank.dates.last().cloned(),
        })
        .collect();
    models.sort_by(|a, b| {
        b.tokens
            .cmp(&a.tokens)
            .then_with(|| a.model.cmp(&b.model))
            .then_with(|| a.provider.cmp(&b.provider))
    });
    Ok(DailyUsageAgg {
        totals,
        clients,
        models,
        hourly_tokens,
        late_night_usage,
        daily_tokens,
        daily_cost_usd,
        speed_tokens,
        peak_days,
        monthly_usage,
    })
}

#[derive(Default)]
struct MonthlyTurnsAcc {
    turns: u64,
    total_tool_calls: u64,
    effort_counts: BTreeMap<String, u64>,
    client_turns: BTreeMap<String, u64>,
    model_turns: BTreeMap<String, u64>,
}

struct TurnsAgg {
    total_agent_work_ms: u64,
    daily_agent_work_ms: BTreeMap<String, u64>,
    hourly_human_starts: [u64; 24],
    effort_counts: BTreeMap<String, u64>,
    total_turns: u64,
    total_tool_calls: u64,
    top_human_nights: Vec<AnnualRecapHumanNight>,
    top_auto_runs: Vec<AnnualRecapAutoRun>,
    monthly_turns: BTreeMap<u32, MonthlyTurnsAcc>,
}

struct RawTurn {
    client: String,
    session_id: String,
    model: String,
    effort: Option<String>,
    start_ms: i64,
    end_ms: i64,
    duration_ms: i64,
    generated_tokens: u64,
    tool_calls: Option<u64>,
}

fn query_turns(
    c: &Connection,
    year: i32,
    zone: chrono_tz::Tz,
    late_night_usage: &HashMap<(String, u32, String), u64>,
) -> Result<TurnsAgg> {
    let year_start_day = NaiveDate::from_ymd_opt(year, 1, 1).context("invalid recap start year")?;
    let year_end_day = NaiveDate::from_ymd_opt(year + 1, 1, 1).context("invalid recap end year")?;
    let year_start_ms = local_midnight(zone, year_start_day)
        .context("invalid year start midnight")?
        .timestamp_millis();
    let year_end_ms = local_midnight(zone, year_end_day)
        .context("invalid year end midnight")?
        .timestamp_millis();

    let mut stmt = c.prepare(
        "SELECT client,
                json_extract(body, '$.sessionId') AS session,
                model,
                json_extract(body, '$.effort'),
                json_extract(body, '$.startMs') AS start_ms,
                json_extract(body, '$.endMs') AS end_ms,
                json_extract(body, '$.durationMs'),
                coalesce(json_extract(body, '$.generatedTokens'), 0),
                json_extract(body, '$.toolCalls')
         FROM codex_turns
         WHERE start_ms < ?2 AND end_ms > ?1
         ORDER BY client, session, start_ms",
    )?;
    let turns = stmt
        .query_map(params![year_start_ms, year_end_ms], |row| {
            let start_ms: i64 = row.get(4)?;
            let end_ms: i64 = row.get(5)?;
            let duration_ms: i64 = row.get::<_, Option<i64>>(6)?.unwrap_or(end_ms - start_ms);
            let effort = row
                .get::<_, Option<String>>(3)?
                .map(|s| s.trim().to_owned())
                .filter(|s| !s.is_empty());
            let tool_calls = row.get::<_, Option<i64>>(8)?.map(nonneg_u64);
            Ok(RawTurn {
                client: row.get(0)?,
                session_id: row.get(1)?,
                model: row.get(2)?,
                effort,
                start_ms,
                end_ms,
                duration_ms: duration_ms.max(0),
                generated_tokens: nonneg_u64(row.get(7)?),
                tool_calls,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;

    // 1. Agent work time per day: union overlapping intervals within each (client, session).
    let mut day_work_ms = BTreeMap::<String, i64>::new();
    for session in turns.chunk_by(|a, b| a.client == b.client && a.session_id == b.session_id) {
        let mut right = year_start_ms;
        for turn in session {
            let turn_start = year_start_ms.max(turn.start_ms);
            let turn_end = year_end_ms.min(turn.end_ms);
            if turn_start >= turn_end {
                continue;
            }
            let mut left = right.max(turn_start);
            if turn_end <= left {
                continue;
            }
            right = turn_end;
            while left < turn_end {
                let Some(dt) =
                    DateTime::from_timestamp_millis(left).map(|t| t.with_timezone(&zone))
                else {
                    break;
                };
                let day = dt.date_naive();
                let Some(next_day) = day.succ_opt() else {
                    break;
                };
                let Some(boundary) = local_midnight(zone, next_day).map(|t| t.timestamp_millis())
                else {
                    break;
                };
                if boundary <= left {
                    break;
                }
                let until = turn_end.min(boundary);
                let key = day.format("%Y-%m-%d").to_string();
                let entry = day_work_ms.entry(key).or_default();
                *entry = entry.saturating_add(until - left);
                left = until;
            }
        }
    }

    let daily_agent_work_ms: BTreeMap<String, u64> = day_work_ms
        .into_iter()
        .filter(|(_, ms)| *ms > 0)
        .map(|(day, ms)| (day, nonneg_u64(ms)))
        .collect();
    let total_agent_work_ms: u64 = daily_agent_work_ms
        .values()
        .copied()
        .fold(0_u64, u64::saturating_add);

    // 2. Per-turn metrics for turns started in `year`.
    let mut hourly_human_starts = [0_u64; 24];
    let mut effort_counts = BTreeMap::<String, u64>::new();
    let mut total_turns = 0_u64;
    let mut total_tool_calls = 0_u64;
    let mut monthly_turns = BTreeMap::<u32, MonthlyTurnsAcc>::new();

    let mut late_nights = BTreeMap::<(String, u32, String), (u64, u64)>::new();
    let mut auto_runs = Vec::<AnnualRecapAutoRun>::new();

    for turn in &turns {
        if turn.start_ms < year_start_ms || turn.start_ms >= year_end_ms {
            continue;
        }
        let Some(start_dt) =
            DateTime::from_timestamp_millis(turn.start_ms).map(|t| t.with_timezone(&zone))
        else {
            continue;
        };
        let start_hour = start_dt.hour() as usize;
        let date = start_dt.date_naive().format("%Y-%m-%d").to_string();
        let tc = turn.tool_calls.unwrap_or(0);

        total_turns += 1;
        total_tool_calls = total_tool_calls.saturating_add(tc);
        if start_hour < 24 {
            hourly_human_starts[start_hour] += 1;
        }

        let month = start_dt.month();
        let m = monthly_turns.entry(month).or_default();
        m.turns += 1;
        m.total_tool_calls = m.total_tool_calls.saturating_add(tc);
        *m.client_turns.entry(turn.client.clone()).or_default() += 1;
        *m.model_turns.entry(turn.model.clone()).or_default() += 1;
        if let Some(effort) = &turn.effort {
            *effort_counts.entry(effort.clone()).or_default() += 1;
            *m.effort_counts.entry(effort.clone()).or_default() += 1;
        }

        // Human late night: turns started in 23:00..05:00 Beijing time.
        if is_late_night_hour(start_hour) {
            let entry = late_nights
                .entry((date.clone(), start_hour as u32, turn.client.clone()))
                .or_default();
            entry.0 += 1;
            entry.1 = entry.1.saturating_add(turn.generated_tokens);
        }

        // Autonomous / heavy single-turn runs.
        if turn.duration_ms > 0 && (tc > 0 || turn.duration_ms >= 60_000) {
            let model = (!turn.model.trim().is_empty()).then(|| turn.model.clone());
            auto_runs.push(AnnualRecapAutoRun {
                date,
                hour: start_hour as u32,
                client: turn.client.clone(),
                model,
                tokens: turn.generated_tokens,
                tool_calls: tc,
                duration_ms: nonneg_u64(turn.duration_ms),
            });
        }
    }

    let mut top_human_nights: Vec<AnnualRecapHumanNight> = late_nights
        .into_iter()
        .map(|((date, hour, client), (turns, gen_tokens))| {
            let tokens = late_night_usage
                .get(&(date.clone(), hour, client.clone()))
                .copied()
                .filter(|t| *t > 0)
                .unwrap_or(gen_tokens);
            AnnualRecapHumanNight {
                date,
                hour,
                client,
                tokens,
                turns,
            }
        })
        .collect();
    top_human_nights.sort_by(|a, b| {
        b.tokens
            .cmp(&a.tokens)
            .then_with(|| a.date.cmp(&b.date))
            .then_with(|| a.hour.cmp(&b.hour))
            .then_with(|| a.client.cmp(&b.client))
    });
    top_human_nights.truncate(MAX_TOP_NIGHTS);

    auto_runs.sort_by(|a, b| {
        b.tokens
            .cmp(&a.tokens)
            .then_with(|| b.tool_calls.cmp(&a.tool_calls))
            .then_with(|| b.duration_ms.cmp(&a.duration_ms))
            .then_with(|| a.date.cmp(&b.date))
            .then_with(|| a.hour.cmp(&b.hour))
    });
    auto_runs.truncate(MAX_TOP_AUTO_RUNS);

    Ok(TurnsAgg {
        total_agent_work_ms,
        daily_agent_work_ms,
        hourly_human_starts,
        effort_counts,
        total_turns,
        total_tool_calls,
        top_human_nights,
        top_auto_runs: auto_runs,
        monthly_turns,
    })
}

#[derive(Default)]
struct MonthlySubagentsAcc {
    codex: u64,
    antigravity: u64,
    claude: u64,
}

impl MonthlySubagentsAcc {
    fn total(&self) -> u64 {
        self.codex
            .saturating_add(self.antigravity)
            .saturating_add(self.claude)
    }
}

struct SubagentsAgg {
    summary: AnnualRecapSubagents,
    monthly_spawns: BTreeMap<u32, MonthlySubagentsAcc>,
}

fn record_name(counts: &mut HashMap<String, u64>, name: Option<String>) {
    if let Some(name) = name {
        let trimmed = name.trim();
        if !trimmed.is_empty() {
            *counts.entry(trimmed.to_owned()).or_default() += 1;
        }
    }
}

fn top_names_map(counts: HashMap<String, u64>, limit: usize) -> BTreeMap<String, u64> {
    let mut entries: Vec<(String, u64)> = counts.into_iter().collect();
    entries.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    entries.into_iter().take(limit).collect()
}

fn query_subagents(
    c: &Connection,
    from: &str,
    to: &str,
    zone: chrono_tz::Tz,
    archive_zone: &str,
) -> Result<SubagentsAgg> {
    let mut codex_total = 0_u64;
    let mut codex_max_depth = 0_u32;
    let mut codex_day_counts = BTreeMap::<String, u64>::new();
    let mut codex_name_counts = HashMap::<String, u64>::new();

    let mut antigravity_total = 0_u64;
    let mut antigravity_name_counts = HashMap::<String, u64>::new();

    let mut claude_total = 0_u64;
    let mut monthly_spawns = BTreeMap::<u32, MonthlySubagentsAcc>::new();

    // 1. Codex subagents
    {
        let mut stmt = c.prepare(&format!(
            "SELECT {AGENT_START_DATE}, depth, name
             FROM codex_activity_threads t
             WHERE depth > 0 AND {AGENT_START_DATE} BETWEEN ?1 AND ?2"
        ))?;
        let mut rows = stmt.query(params![from, to])?;
        while let Some(row) = rows.next()? {
            let date: String = row.get(0)?;
            let depth: i64 = row.get(1)?;
            let name: Option<String> = row.get(2)?;
            codex_total += 1;
            if depth > 0 {
                codex_max_depth = codex_max_depth.max(depth as u32);
            }
            *codex_day_counts.entry(date.clone()).or_default() += 1;
            if let Some(m) = parse_month(&date) {
                monthly_spawns.entry(m).or_default().codex += 1;
            }
            record_name(&mut codex_name_counts, name);
        }
    }

    // 2. Antigravity subagents
    {
        let mut stmt = c.prepare(
            "SELECT started_ms, name
             FROM antigravity_subagent_spawns
             WHERE started_ms IS NOT NULL",
        )?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            let started_ms: i64 = row.get(0)?;
            let Some(dt) =
                DateTime::from_timestamp_millis(started_ms).map(|t| t.with_timezone(&zone))
            else {
                continue;
            };
            let date = dt.date_naive().format("%Y-%m-%d").to_string();
            if date.as_str() < from || date.as_str() > to {
                continue;
            }
            let name: Option<String> = row.get(1)?;
            antigravity_total += 1;
            if let Some(m) = parse_month(&date) {
                monthly_spawns.entry(m).or_default().antigravity += 1;
            }
            record_name(&mut antigravity_name_counts, name);
        }
    }

    // 3. Claude subagents
    {
        let first_sql = first_requests_sql(&reporting_date_sql("?3"));
        let mut stmt = c.prepare(&format!(
            "WITH first_requests AS MATERIALIZED ({first_sql}),
                   visible AS (
                       SELECT DISTINCT json_extract(body,'$.sessionId') AS session,
                                       {AGENT_ID_SQL} AS agent
                       FROM effective_usage WHERE client='claude' AND source='local'
                         AND {AGENT_ID_SQL} IS NOT NULL
                   )
             SELECT f.day FROM first_requests f JOIN visible USING (session, agent)
             WHERE f.day BETWEEN ?1 AND ?2"
        ))?;
        let mut rows = stmt.query(params![from, to, archive_zone])?;
        while let Some(row) = rows.next()? {
            let date: String = row.get(0)?;
            claude_total += 1;
            if let Some(m) = parse_month(&date) {
                monthly_spawns.entry(m).or_default().claude += 1;
            }
        }
    }

    let (codex_peak_day, codex_peak_count) = codex_day_counts
        .iter()
        .max_by(|(d1, c1), (d2, c2)| c1.cmp(c2).then_with(|| d2.cmp(d1)))
        .map(|(d, c)| (Some(d.clone()), *c))
        .unwrap_or((None, 0));

    let total = codex_total
        .saturating_add(antigravity_total)
        .saturating_add(claude_total);

    Ok(SubagentsAgg {
        summary: AnnualRecapSubagents {
            total,
            codex_total,
            codex_max_depth,
            codex_top_names: top_names_map(codex_name_counts, MAX_TOP_SUBAGENT_NAMES),
            codex_peak_day,
            codex_peak_count,
            codex_daily_counts: codex_day_counts,
            antigravity_total,
            antigravity_top_names: top_names_map(antigravity_name_counts, MAX_TOP_SUBAGENT_NAMES),
            claude_total,
        },
        monthly_spawns,
    })
}

fn build_months(
    year: i32,
    monthly_usage: &BTreeMap<u32, MonthlyUsageAcc>,
    monthly_turns: &BTreeMap<u32, MonthlyTurnsAcc>,
    monthly_spawns: &BTreeMap<u32, MonthlySubagentsAcc>,
) -> Vec<AnnualRecapMonth> {
    let mut months = Vec::new();
    for month in 1..=12 {
        let usage = monthly_usage.get(&month);
        let turns = monthly_turns.get(&month);
        let spawns = monthly_spawns.get(&month);
        if usage.is_none() && turns.is_none() && spawns.map_or(0, MonthlySubagentsAcc::total) == 0 {
            continue;
        }
        let (top_client, top_model, top_model_tokens) = if let Some(u) = usage {
            let (client, _) = pick_top_btree(&u.client_tokens);
            let (model, model_tok) = pick_top_btree(&u.model_tokens);
            (client, model, model_tok)
        } else if let Some(t) = turns {
            let (client, _) = pick_top_btree(&t.client_turns);
            let (model, _) = pick_top_btree(&t.model_turns);
            (client, model, 0)
        } else {
            (None, None, 0)
        };
        months.push(AnnualRecapMonth {
            month: format!("{year:04}-{month:02}"),
            tokens: usage.map_or(0, |u| u.tokens),
            cost_usd: usage.map_or(0.0, |u| u.cost_usd),
            top_client,
            client_tokens: usage.map(|u| u.client_tokens.clone()).unwrap_or_default(),
            top_model,
            top_model_tokens,
            model_tokens: usage.map(|u| u.model_tokens.clone()).unwrap_or_default(),
            speed_tokens: usage.map(|u| u.speed_tokens.clone()).unwrap_or_default(),
            effort_counts: turns.map(|t| t.effort_counts.clone()).unwrap_or_default(),
            turns: turns.map_or(0, |t| t.turns),
            total_tool_calls: turns.map_or(0, |t| t.total_tool_calls),
            codex_subagents: spawns.map_or(0, |s| s.codex),
            antigravity_subagents: spawns.map_or(0, |s| s.antigravity),
            claude_subagents: spawns.map_or(0, |s| s.claude),
        });
    }
    months
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        codex_turns::CodexTurn,
        db::put_record,
        pricing::{save_snapshot, PriceSnapshot},
        usage::Tokens,
    };
    use serde_json::json;
    use tempfile::TempDir;

    fn open_test_db() -> (TempDir, Database) {
        let dir = TempDir::new().unwrap();
        let db = Database::open(dir.path()).unwrap();
        (dir, db)
    }

    fn local_ms(y: i32, m: u32, d: u32, h: u32, min: u32) -> i64 {
        let zone = chrono_tz::Asia::Shanghai;
        let dt = NaiveDate::from_ymd_opt(y, m, d)
            .unwrap()
            .and_hms_opt(h, min, 0)
            .unwrap();
        zone.from_local_datetime(&dt)
            .earliest()
            .unwrap()
            .timestamp_millis()
    }

    fn insert_usage(db: &mut Database, record: &UsageRecord) {
        put_record(&db.connection, "local", "", record).unwrap();
        db.connection
            .execute(
                "INSERT OR REPLACE INTO coverage_choices(date, client, source, batch_id)
                 VALUES (?1, ?2, 'local', '')",
                params![record.date, record.client],
            )
            .unwrap();
    }

    fn insert_turn(db: &mut Database, turn: &CodexTurn) {
        let zone = chrono_tz::Asia::Shanghai;
        let date = DateTime::from_timestamp_millis(turn.start_ms)
            .unwrap()
            .with_timezone(&zone)
            .date_naive()
            .format("%Y-%m-%d")
            .to_string();
        let body = serde_json::to_string(turn).unwrap();
        db.connection
            .execute(
                "INSERT INTO codex_turns(id, date, model, body, client) VALUES (?1, ?2, ?3, ?4, ?5)",
                params![turn.id, date, turn.model, body, turn.client],
            )
            .unwrap();
    }

    #[test]
    fn reader_reuses_only_the_current_snapshot_and_bounds_history() {
        let (dir, mut db) = open_test_db();
        let mut cache = RecapCache::default();
        let query = |cache: &mut RecapCache, year| cache.query(dir.path(), year).unwrap();
        let first = query(&mut cache, Some(2026));
        assert_eq!(
            first,
            serde_json::to_value(compute(&mut db, 2026).unwrap()).unwrap()
        );
        assert_eq!(query(&mut cache, None), json!({"years":[]}));
        assert_eq!(first, query(&mut cache, Some(2026)));
        assert_eq!(cache.results.len(), 2);
        let new_revision = crate::db::advance_revision(&db.connection).unwrap();
        assert_eq!(query(&mut cache, Some(2026))["revision"], new_revision);
        assert_eq!(cache.results.len(), 1);
        for y in 2010..2026 {
            query(&mut cache, Some(y));
        }
        assert_eq!(cache.results.len(), 5);
        assert!(cache.query(&dir.path().join("missing"), None).is_err());
    }

    #[test]
    fn empty_database_returns_no_years_and_zero_payload() {
        let (_dir, mut db) = open_test_db();
        assert_eq!(available_years(&mut db).unwrap(), Vec::<i32>::new());

        let payload = compute(&mut db, 2026).unwrap();
        assert_eq!(payload.schema_version, 1);
        assert_eq!(payload.year, 2026);
        assert_eq!(payload.revision, revision(&db.connection).unwrap());
        assert_eq!(payload.timezone, chrono_tz::Asia::Shanghai.name());
        assert_eq!(payload.date_min, None);
        assert_eq!(payload.date_max, None);
        assert_eq!(payload.active_days, 0);
        assert_eq!(payload.total_tokens, 0);
        assert_eq!(payload.total_cost_usd, 0.0);
        assert_eq!(payload.unpriced_tokens, 0);
        assert_eq!(payload.cache_savings_usd, 0.0);
        assert_eq!(payload.priced_cache_tokens, 0);
        assert_eq!(payload.total_requests, 0);
        assert_eq!(payload.total_agent_work_ms, 0);
        assert!(payload.daily_tokens.is_empty());
        assert!(payload.daily_cost_usd.is_empty());
        assert!(payload.daily_agent_work_ms.is_empty());
        assert!(payload.months.is_empty());
        assert!(payload.clients.is_empty());
        assert!(payload.models.is_empty());
        assert_eq!(payload.hourly_tokens, [0; 24]);
        assert_eq!(payload.hourly_human_starts, [0; 24]);
        assert_eq!(payload.weekday_tokens, [0; 7]);
        assert!(payload.effort_counts.is_empty());
        assert!(payload.speed_tokens.is_empty());
        assert_eq!(payload.total_turns, 0);
        assert_eq!(payload.total_tool_calls, 0);
        assert!(payload.peak_days.is_empty());
        assert!(payload.top_human_nights.is_empty());
        assert!(payload.top_auto_runs.is_empty());
        assert_eq!(payload.subagents, AnnualRecapSubagents::default());
    }

    #[test]
    fn multiple_natural_years_are_isolated_and_sorted_descending() {
        let (_dir, mut db) = open_test_db();
        insert_usage(
            &mut db,
            &UsageRecord {
                key: "codex:y2025".into(),
                client: "codex".into(),
                provider: "openai".into(),
                model: "gpt-5.4".into(),
                date: "2025-12-30".into(),
                timezone: Some(chrono_tz::Asia::Shanghai.name().into()),
                timestamp_ms: Some(local_ms(2025, 12, 30, 10, 0)),
                session_id: Some("s-2025".into()),
                tokens: Tokens {
                    input: 1_000,
                    output: 500,
                    ..Default::default()
                },
                requests: Some(2),
                source_cost_usd: None,
                estimated_cost_usd: Some(0.05),
                cost_basis: None,
                price_snapshot_id: None,
                metadata: json!({"granularity": "event"}),
                cache_savings_usd: None,
            },
        );
        insert_usage(
            &mut db,
            &UsageRecord {
                key: "claude:y2026".into(),
                client: "claude".into(),
                provider: "anthropic".into(),
                model: "claude-opus-4-6".into(),
                date: "2026-02-14".into(),
                timezone: Some(chrono_tz::Asia::Shanghai.name().into()),
                timestamp_ms: Some(local_ms(2026, 2, 14, 15, 0)),
                session_id: Some("s-2026".into()),
                tokens: Tokens {
                    input: 2_000,
                    output: 1_000,
                    ..Default::default()
                },
                requests: Some(3),
                source_cost_usd: None,
                estimated_cost_usd: Some(0.12),
                cost_basis: None,
                price_snapshot_id: None,
                metadata: json!({"granularity": "event"}),
                cache_savings_usd: None,
            },
        );

        assert_eq!(available_years(&mut db).unwrap(), vec![2026, 2025]);

        let y2025 = compute(&mut db, 2025).unwrap();
        assert_eq!(y2025.year, 2025);
        assert_eq!(y2025.total_tokens, 1_500);
        assert_eq!(y2025.active_days, 1);
        assert_eq!(y2025.date_min.as_deref(), Some("2025-12-30"));
        assert_eq!(y2025.clients.len(), 1);
        assert_eq!(y2025.clients[0].client, "codex");

        let y2026 = compute(&mut db, 2026).unwrap();
        assert_eq!(y2026.year, 2026);
        assert_eq!(y2026.total_tokens, 3_000);
        assert_eq!(y2026.active_days, 1);
        assert_eq!(y2026.date_min.as_deref(), Some("2026-02-14"));
        assert_eq!(y2026.clients.len(), 1);
        assert_eq!(y2026.clients[0].client, "claude");
    }

    #[test]
    fn recap_matches_snapshot_at_beijing_new_year() {
        let (_dir, mut db) = open_test_db();
        let midnight = local_ms(2026, 1, 1, 0, 0);
        // Dec 31 at 20:00 in Los Angeles is Jan 1 at 12:00 in Beijing.
        let instant = midnight + 12 * 3_600_000;
        let mut request = UsageRecord {
            key: "claude:cross".into(),
            client: "claude".into(),
            provider: "anthropic".into(),
            model: "opus".into(),
            date: "2025-12-31".into(),
            timezone: Some("America/Los_Angeles".into()),
            timestamp_ms: Some(instant),
            session_id: Some("s".into()),
            tokens: Tokens {
                input: 900,
                cache_read: 100,
                ..Default::default()
            },
            requests: Some(1),
            source_cost_usd: None,
            estimated_cost_usd: Some(1.0),
            cost_basis: None,
            price_snapshot_id: None,
            metadata: json!({"granularity":"event","claudeSubagent":{"id":"agent"}}),
            cache_savings_usd: Some(0.03),
        };
        insert_usage(&mut db, &request);
        assert_eq!(available_years(&mut db).unwrap(), vec![2026]);
        db.connection.execute(
            "INSERT INTO codex_activity_threads(id,parent_id,depth,name,provider,started_ms,date)
             VALUES ('child','root',1,'Worker','openai',?1,'2025-12-31')", [instant]).unwrap();
        db.connection.execute(
            "INSERT INTO codex_turns(id,date,model,body,client) VALUES ('t','2025-12-31','opus',?1,'claude')",
            [json!({"sessionId":"s","startMs": midnight-60000, "endMs": midnight+120000}).to_string()]).unwrap();
        // Approximate timestamps must stay on the archived day.
        request.key = "claude:daily".into();
        request.metadata = json!({"granularity":"day"});
        request.tokens.input = 400;
        insert_usage(&mut db, &request);
        let snapshot = crate::device_snapshot::export(&mut db, "America/Los_Angeles").unwrap();
        assert_eq!(available_years(&mut db).unwrap(), vec![2026, 2025]);
        let before = compute(&mut db, 2025).unwrap();
        let after = compute(&mut db, 2026).unwrap();
        assert_eq!(before.total_tokens, 500);
        assert_eq!(before.hourly_tokens, [0; 24]);
        assert_eq!(before.total_agent_work_ms, 60000);
        assert_eq!(before.subagents.total, 0);
        assert_eq!(after.total_tokens, 1000);
        assert_eq!(after.hourly_tokens[12], 1000);
        assert_eq!(after.subagents.codex_daily_counts["2026-01-01"], 1);
        assert_eq!(after.subagents.claude_total, 1);
        assert_eq!(after.total_agent_work_ms, 120000);
        assert_eq!(after.cache_savings_usd, 0.03);
        assert_eq!(after.clients[0].first_date.as_deref(), Some("2026-01-01"));
        for recap in [before, after] {
            assert_eq!(recap.timezone, snapshot.timezone);
            let date = recap.date_min.unwrap();
            let bucket = snapshot
                .buckets
                .iter()
                .find(|item| item.date == date)
                .unwrap();
            assert_eq!(bucket.summary.tokens as u64, recap.total_tokens);
            let work = snapshot
                .agent_work_days
                .iter()
                .find(|item| item.date == date)
                .unwrap();
            assert_eq!(work.work_ms as u64, recap.total_agent_work_ms);
        }
    }

    #[test]
    fn computes_full_2026_recap_with_turns_subagents_fast_and_cache_savings() {
        let (_dir, mut db) = open_test_db();
        let snap_id = save_snapshot(&mut db, PriceSnapshot::bundled_reference()).unwrap();
        let tz_name = chrono_tz::Asia::Shanghai.name().to_owned();

        // Record 1: Codex fast + cache read with snapshot fallback (cache_savings_usd = None)
        insert_usage(
            &mut db,
            &UsageRecord {
                key: "codex:r1".into(),
                client: "codex".into(),
                provider: "openai".into(),
                model: "gpt-5.4-mini".into(),
                date: "2026-03-16".into(), // Monday
                timezone: Some(tz_name.clone()),
                timestamp_ms: Some(local_ms(2026, 3, 16, 14, 30)),
                session_id: Some("sess-codex-1".into()),
                tokens: Tokens {
                    input: 100_000,
                    output: 20_000,
                    cache_read: 400_000,
                    cache_write: 0,
                    reasoning: 5_000,
                },
                requests: Some(4),
                source_cost_usd: None,
                estimated_cost_usd: Some(0.725),
                cost_basis: Some("test".into()),
                price_snapshot_id: Some(snap_id),
                metadata: json!({
                    "granularity": "event",
                    "inferenceSpeed": { "speed": "fast", "source": "reported" }
                }),
                cache_savings_usd: None,
            },
        );

        // Record 2: Claude late-night + direct cacheSavingsUsd + Claude subagent metadata
        insert_usage(
            &mut db,
            &UsageRecord {
                key: "claude:r2".into(),
                client: "claude".into(),
                provider: "anthropic".into(),
                model: "claude-opus-4-6".into(),
                date: "2026-04-02".into(), // Thursday
                timezone: Some(tz_name.clone()),
                timestamp_ms: Some(local_ms(2026, 4, 2, 2, 15)),
                session_id: Some("sess-claude-1".into()),
                tokens: Tokens {
                    input: 10_000,
                    output: 5_000,
                    cache_read: 90_000,
                    cache_write: 10_000,
                    reasoning: 0,
                },
                requests: Some(2),
                source_cost_usd: None,
                estimated_cost_usd: Some(0.50),
                cost_basis: Some("test".into()),
                price_snapshot_id: None,
                metadata: json!({
                    "granularity": "event",
                    "claudeSubagent": { "id": "agent-1", "name": "Code Reviewer" }
                }),
                cache_savings_usd: Some(0.35),
            },
        );

        // Record 3: Missing snapshot degrades cache savings safely to 0
        insert_usage(
            &mut db,
            &UsageRecord {
                key: "codex:r3-nosnap".into(),
                client: "codex".into(),
                provider: "openai".into(),
                model: "gpt-5.4".into(),
                date: "2026-04-02".into(),
                timezone: Some(tz_name),
                timestamp_ms: Some(local_ms(2026, 4, 2, 2, 45)),
                session_id: Some("sess-codex-2".into()),
                tokens: Tokens {
                    input: 5_000,
                    output: 1_000,
                    cache_read: 50_000,
                    cache_write: 0,
                    reasoning: 0,
                },
                requests: Some(1),
                source_cost_usd: None,
                estimated_cost_usd: Some(0.10),
                cost_basis: None,
                price_snapshot_id: Some("missing-snapshot-id".into()),
                metadata: json!({"granularity": "event"}),
                cache_savings_usd: None,
            },
        );

        // Turns:
        // 1) Daytime epic turn (10 mins, 40 tool calls, effort = "high")
        let t1_start = local_ms(2026, 3, 16, 14, 0);
        let t1_end = local_ms(2026, 3, 16, 14, 10);
        insert_turn(
            &mut db,
            &CodexTurn {
                id: "t1".into(),
                client: "codex".into(),
                duration_estimated: false,
                session_id: "sess-codex-1".into(),
                turn_id: "turn-1".into(),
                project: "tokenory".into(),
                model: "gpt-5.4".into(),
                effort: Some("high".into()),
                inference_speed: None,
                start_ms: t1_start,
                end_ms: t1_end,
                duration_ms: t1_end - t1_start,
                ttft_ms: None,
                generated_tokens: 20_000,
                reasoning_tokens: Some(5_000),
                requests: Some(8),
                tool_calls: Some(40),
                tool_wait_ms: None,
            },
        );

        // 2) Overlapping turn in same session (14:05..14:15) -> merged total for session is 15 min = 900_000 ms
        let t2_start = local_ms(2026, 3, 16, 14, 5);
        let t2_end = local_ms(2026, 3, 16, 14, 15);
        insert_turn(
            &mut db,
            &CodexTurn {
                id: "t2".into(),
                client: "codex".into(),
                duration_estimated: false,
                session_id: "sess-codex-1".into(),
                turn_id: "turn-2".into(),
                project: "tokenory".into(),
                model: "gpt-5.4".into(),
                effort: Some("medium".into()),
                inference_speed: None,
                start_ms: t2_start,
                end_ms: t2_end,
                duration_ms: t2_end - t2_start,
                ttft_ms: None,
                generated_tokens: 5_000,
                reasoning_tokens: None,
                requests: Some(2),
                tool_calls: Some(4),
                tool_wait_ms: None,
            },
        );

        // 3) Late-night autonomous run (02:10..02:55, 45 mins = 2_700_000 ms, 12 tool calls)
        let t3_start = local_ms(2026, 4, 2, 2, 10);
        let t3_end = local_ms(2026, 4, 2, 2, 55);
        insert_turn(
            &mut db,
            &CodexTurn {
                id: "t3".into(),
                client: "claude".into(),
                duration_estimated: true,
                session_id: "sess-claude-1".into(),
                turn_id: "turn-3".into(),
                project: "tokenory".into(),
                model: "claude-opus-4-6".into(),
                effort: Some("xhigh".into()),
                inference_speed: None,
                start_ms: t3_start,
                end_ms: t3_end,
                duration_ms: t3_end - t3_start,
                ttft_ms: None,
                generated_tokens: 12_000,
                reasoning_tokens: None,
                requests: Some(6),
                tool_calls: Some(12),
                tool_wait_ms: None,
            },
        );

        // Subagents: 2 Codex (depth 1 & 2) on 2026-04-02, 1 Antigravity on 2026-04-02, + 1 Claude from record 2
        db.connection
            .execute(
                "INSERT INTO codex_activity_threads(id, parent_id, depth, name, provider, started_ms, date)
                 VALUES ('root-1', NULL, 0, NULL, 'openai', ?1, '2026-04-02'),
                        ('child-1', 'root-1', 1, 'Scout', 'openai', ?1, '2026-04-02'),
                        ('child-2', 'child-1', 2, 'Verifier', 'openai', ?1, '2026-04-02')",
                params![local_ms(2026, 4, 2, 10, 0)],
            )
            .unwrap();
        db.connection
            .execute(
                "INSERT INTO antigravity_subagent_spawns(client, child_id, parent_id, name, started_ms)
                 VALUES ('antigravity', 'agy-c1', 'agy-p1', 'Rust Engineer', ?1)",
                params![local_ms(2026, 4, 2, 11, 0)],
            )
            .unwrap();

        let recap = compute(&mut db, 2026).unwrap();

        assert_eq!(recap.schema_version, 1);
        assert_eq!(recap.year, 2026);
        assert_eq!(recap.revision, revision(&db.connection).unwrap());
        assert_eq!(recap.timezone, chrono_tz::Asia::Shanghai.name());
        assert_eq!(recap.date_min.as_deref(), Some("2026-03-16"));
        assert_eq!(recap.date_max.as_deref(), Some("2026-04-02"));
        assert_eq!(recap.active_days, 2);
        assert_eq!(recap.total_tokens, 525_000 + 115_000 + 56_000);
        assert_eq!(recap.total_input, 115_000);
        assert_eq!(recap.total_output, 26_000);
        assert_eq!(recap.total_cache_read, 540_000);
        assert_eq!(recap.total_cache_write, 10_000);
        assert_eq!(recap.total_reasoning, 5_000);
        assert!((recap.total_cost_usd - 1.325).abs() < 1e-9);
        assert_eq!(recap.unpriced_tokens, 0);
        assert_eq!(recap.total_requests, 7);
        assert_eq!(recap.speed_tokens.get("fast"), Some(&525_000));
        assert_eq!(recap.speed_tokens.get("standard"), Some(&171_000));

        // Cache savings: Record 1 via snapshot (400k cache) + Record 2 via direct field (100k cache, $0.35); Record 3 safely skipped.
        assert!(recap.cache_savings_usd > 0.35);
        assert_eq!(recap.priced_cache_tokens, 500_000);

        // Agent work ms: 900_000 (Mar 16 merged) + 2_700_000 (Apr 2) = 3_600_000 ms
        assert_eq!(recap.total_agent_work_ms, 3_600_000);
        assert_eq!(recap.daily_agent_work_ms.get("2026-03-16"), Some(&900_000));
        assert_eq!(
            recap.daily_agent_work_ms.get("2026-04-02"),
            Some(&2_700_000)
        );

        // Daily cost
        assert!((recap.daily_cost_usd["2026-03-16"] - 0.725).abs() < 1e-9);
        assert!((recap.daily_cost_usd["2026-04-02"] - 0.60).abs() < 1e-9);

        // Weekday tokens: 2026-03-16 is Monday (0), 2026-04-02 is Thursday (3)
        assert_eq!(recap.weekday_tokens[0], 525_000);
        assert_eq!(recap.weekday_tokens[3], 171_000);

        // Hourly tokens & human starts
        assert_eq!(recap.hourly_tokens[14], 525_000);
        assert_eq!(recap.hourly_tokens[2], 171_000);
        assert_eq!(recap.hourly_human_starts[14], 2);
        assert_eq!(recap.hourly_human_starts[2], 1);

        // Monthly breakdown (March & April)
        assert_eq!(recap.months.len(), 2);
        assert_eq!(recap.months[0].month, "2026-03");
        assert_eq!(recap.months[0].top_client.as_deref(), Some("codex"));
        assert_eq!(recap.months[0].client_tokens.get("codex"), Some(&525_000));
        assert_eq!(recap.months[0].top_model.as_deref(), Some("gpt-5.4-mini"));
        assert_eq!(recap.months[0].top_model_tokens, 525_000);
        assert_eq!(recap.months[0].speed_tokens.get("fast"), Some(&525_000));
        assert_eq!(recap.months[0].turns, 2);
        assert_eq!(recap.months[0].total_tool_calls, 44);
        assert_eq!(recap.months[0].effort_counts.get("high"), Some(&1));
        assert_eq!(recap.months[0].effort_counts.get("medium"), Some(&1));

        assert_eq!(recap.months[1].month, "2026-04");
        assert_eq!(recap.months[1].codex_subagents, 2);
        assert_eq!(recap.months[1].antigravity_subagents, 1);
        assert_eq!(recap.months[1].claude_subagents, 1);
        assert_eq!(recap.months[1].effort_counts.get("xhigh"), Some(&1));

        // Top-level turns & efforts
        assert_eq!(recap.total_turns, 3);
        assert_eq!(recap.total_tool_calls, 56);
        assert_eq!(recap.effort_counts.get("high"), Some(&1));
        assert_eq!(recap.effort_counts.get("medium"), Some(&1));
        assert_eq!(recap.effort_counts.get("xhigh"), Some(&1));

        // Top human nights (2026-04-02 hour 2 claude)
        assert_eq!(recap.top_human_nights.len(), 1);
        let night = &recap.top_human_nights[0];
        assert_eq!(night.date, "2026-04-02");
        assert_eq!(night.hour, 2);
        assert_eq!(night.client, "claude");
        assert_eq!(night.tokens, 115_000);
        assert_eq!(night.turns, 1);

        // Top auto runs sorted by tokens DESC
        assert_eq!(recap.top_auto_runs.len(), 3);
        assert_eq!(recap.top_auto_runs[0].date, "2026-03-16");
        assert_eq!(recap.top_auto_runs[0].hour, 14);
        assert_eq!(recap.top_auto_runs[0].tool_calls, 40);
        assert_eq!(recap.top_auto_runs[0].duration_ms, 600_000);
        assert_eq!(recap.top_auto_runs[1].date, "2026-04-02");
        assert_eq!(recap.top_auto_runs[1].hour, 2);
        assert_eq!(recap.top_auto_runs[1].duration_ms, 2_700_000);

        // Subagents
        assert_eq!(recap.subagents.total, 4);
        assert_eq!(recap.subagents.codex_total, 2);
        assert_eq!(recap.subagents.codex_max_depth, 2);
        assert_eq!(recap.subagents.codex_top_names.get("Scout"), Some(&1));
        assert_eq!(recap.subagents.codex_top_names.get("Verifier"), Some(&1));
        assert_eq!(
            recap.subagents.codex_peak_day.as_deref(),
            Some("2026-04-02")
        );
        assert_eq!(recap.subagents.codex_peak_count, 2);
        assert_eq!(recap.subagents.antigravity_total, 1);
        assert_eq!(
            recap.subagents.antigravity_top_names.get("Rust Engineer"),
            Some(&1)
        );
        assert_eq!(recap.subagents.claude_total, 1);

        // Verify exact camelCase JSON keys matching Swift AnnualRecap.swift
        let value = serde_json::to_value(&recap).unwrap();
        let top_obj = value.as_object().unwrap();
        let expected_top_keys = [
            "schemaVersion",
            "year",
            "revision",
            "timezone",
            "dateMin",
            "dateMax",
            "activeDays",
            "totalTokens",
            "totalInput",
            "totalOutput",
            "totalCacheRead",
            "totalCacheWrite",
            "totalReasoning",
            "totalCostUsd",
            "unpricedTokens",
            "cacheSavingsUsd",
            "pricedCacheTokens",
            "totalRequests",
            "totalAgentWorkMs",
            "dailyTokens",
            "dailyCostUsd",
            "dailyAgentWorkMs",
            "months",
            "clients",
            "models",
            "hourlyTokens",
            "hourlyHumanStarts",
            "weekdayTokens",
            "effortCounts",
            "speedTokens",
            "totalTurns",
            "totalToolCalls",
            "peakDays",
            "topHumanNights",
            "topAutoRuns",
            "subagents",
        ];
        assert_eq!(top_obj.len(), expected_top_keys.len());
        for key in expected_top_keys {
            assert!(top_obj.contains_key(key), "missing camelCase key: {key}");
        }

        // Verify nested struct keys
        let month_obj = value["months"][0].as_object().unwrap();
        for key in [
            "month",
            "tokens",
            "costUsd",
            "topClient",
            "clientTokens",
            "topModel",
            "topModelTokens",
            "modelTokens",
            "speedTokens",
            "effortCounts",
            "turns",
            "totalToolCalls",
            "codexSubagents",
            "antigravitySubagents",
            "claudeSubagents",
        ] {
            assert!(month_obj.contains_key(key), "missing month key: {key}");
        }

        let sub_obj = value["subagents"].as_object().unwrap();
        for key in [
            "total",
            "codexTotal",
            "codexMaxDepth",
            "codexTopNames",
            "codexPeakDay",
            "codexPeakCount",
            "codexDailyCounts",
            "antigravityTotal",
            "antigravityTopNames",
            "claudeTotal",
        ] {
            assert!(sub_obj.contains_key(key), "missing subagents key: {key}");
        }
    }
}

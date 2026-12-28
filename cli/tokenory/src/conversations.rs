// [INPUT]: Local main-turn, parallel child and recovery events, effective priced records and completed turns.
// [OUTPUT]: Live snapshots, session lists, lifetime totals and daily history with date-scoped Codex requests.
// [POS]: Keep ordered, compact per-thread markers. Read-only ledger projection. Live status stays in the worker and is never synced or restored.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    claude_subagents::CustomTitleCache,
    codex_subagents::ThreadActivity,
    config::Config,
    db::{revision, Database},
    queries::{Detail, Filter},
    turn_analytics::TurnActivity,
};
use anyhow::{ensure, Result};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};

mod antigravity_live;
mod codex_live;
mod live;
use live::Parallel;
mod sessions;
pub(crate) use live::ActivityBatch;

pub(crate) const INACTIVE_MS: i64 = 10 * 60 * 1000;
const PAGE: usize = 20;

#[derive(PartialEq)]
struct Marker {
    start: i64,
    last: i64,
    outcome: Option<&'static str>,
    continuation: Option<Box<Continuation>>,
}

#[derive(PartialEq)]
struct Continuation {
    model: Option<String>,
    provider: Option<String>,
}

#[derive(Default)]
pub(crate) struct Activity {
    children: HashMap<&'static str, HashMap<(String, String), TurnActivity>>,
    codex_children: codex_live::Children,
    // Most threads have very few turns. Store the parser's ordered markers
    // inline in one vector per thread, retaining terminal evidence on replay.
    threads: HashMap<String, Vec<(String, Marker)>>,
    other: HashMap<&'static str, HashMap<String, TurnActivity>>,
    pub(crate) version: u64,
}

impl Activity {
    // Apply evidence only after a successful ledger commit. Replayed/shorter copies
    // cannot reopen a terminal turn. A new user turn supersedes an unfinished one.
    pub(crate) fn record(&mut self, batch: &[ThreadActivity]) {
        if self.codex_children.record(batch) {
            self.version += 1;
        }
        for thread in batch {
            if thread.main_turns.is_empty() {
                continue;
            }
            let turns = self.threads.entry(thread.id.clone())
                .or_insert_with(|| Vec::with_capacity(thread.main_turns.len()));
            for turn in &thread.main_turns {
                let marker = Marker {
                    start: turn.started_ms,
                    last: turn.last_ms,
                    outcome: turn.outcome.map(|value| value.as_str()),
                    continuation: turn.continuation.then(|| Box::new(Continuation {
                        model: turn.model.clone(),
                        provider: thread.provider.clone(),
                    })),
                };
                let slot = turns.binary_search_by(|(id, _)| id.cmp(&turn.id));
                if let Ok(index) = slot {
                    let old = &turns[index].1;
                    if marker == *old
                        || matches!(old.outcome, Some("completed" | "aborted"))
                        || (marker.outcome.is_none() && marker.last <= old.last)
                    {
                        continue;
                    }
                    turns[index].1 = marker;
                } else if let Err(index) = slot {
                    turns.insert(index, (turn.id.clone(), marker));
                }
                self.version += 1;
            }
        }
    }
    fn active(&self, now: i64) -> HashMap<&str, (&str, &Marker)> {
        self.threads
            .iter()
            .filter_map(|(id, turns)| {
                let (key, marker) = turns.iter().max_by(|(a, left), (b, right)| {
                    (left.start, a).cmp(&(right.start, b))
                })?;
                (marker.outcome.is_none()
                    && marker.start <= now
                    && marker.last <= now + 5_000
                    && now - marker.last < INACTIVE_MS)
                    .then_some((id.as_str(), (key.as_str(), marker)))
            })
            .collect()
    }
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Query {
    filter: Filter,
    search: String,
    active_only: bool,
    speed_only: bool,
    thread_id: Option<String>,
    thread_client: Option<String>,
    timings_only: bool,
    turn_id: Option<String>,
    turn_date: Option<String>,
    offset: u32,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Report {
    revision: i64,
    total: usize,
    sessions: Vec<Summary>,
    days: Vec<Day>,
    turns: Vec<Turn>,
    details: Vec<Detail>,
    timings: Vec<sessions::Timing>,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct Usage {
    tokens: i64,
    records: i64,
    requests: Option<i64>,
    cost: Option<f64>,
    partial: bool,
    #[serde(skip)]
    generated: i64,
    #[serde(skip)]
    fast: bool,
    #[serde(skip)]
    last: i64,
}

impl Usage {
    fn add(&mut self, row: &Self) {
        if row.records == 0 {
            return;
        }
        self.requests = if self.records == 0 {
            row.requests
        } else {
            self.requests.zip(row.requests).map(|(a, b)| a + b)
        };
        self.records += row.records;
        self.tokens += row.tokens;
        self.generated += row.generated;
        self.last = self.last.max(row.last);
        self.fast |= row.fast;
        if let Some(n) = row.cost {
            *self.cost.get_or_insert(0.) += n;
        }
        self.partial |= row.partial;
    }
}

#[derive(Default)]
struct MeasuredSpeed {
    generated: i64,
    duration_ms: i64,
}

impl MeasuredSpeed {
    fn add(&mut self, duration_ms: i64, generated: i64) {
        self.duration_ms += duration_ms;
        self.generated += generated;
    }

    fn average(&self) -> Option<f64> {
        (self.duration_ms > 0).then(|| self.generated as f64 * 1000. / self.duration_ms as f64)
    }
}

#[derive(Default)]
struct DailyTotals {
    usage: Usage,
    speed: MeasuredSpeed,
}

type Days = BTreeMap<String, DailyTotals>;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Day {
    date: String,
    #[serde(flatten)]
    usage: Usage,
    average_speed: Option<f64>,
}

impl Day {
    fn from_totals((date, totals): (String, DailyTotals)) -> Self {
        Self {
            date,
            usage: totals.usage,
            average_speed: totals.speed.average(),
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Turn {
    id: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    date: String,
    start_ms: i64,
    model: Option<String>,
    status: &'static str,
    duration_ms: Option<i64>,
    reported_ms: Option<i64>,
    speed: Option<f64>,
    #[serde(skip)]
    measured_tokens: Option<i64>,
    #[serde(flatten)]
    usage: Usage,
}

#[derive(Serialize, Clone)]
struct LiveChild {
    id: String,
    name: Option<String>,
    speed: Option<f64>,
    fast: bool,
}

#[derive(Serialize, Default)]
#[serde(rename_all = "camelCase")]
struct Summary {
    fast: bool,
    children: Vec<LiveChild>,
    client: String,
    id: String,
    title: Option<String>,
    model: Option<String>,
    last_ms: i64,
    expires_ms: Option<i64>,
    turn_count: usize,
    duration_ms: i64,
    speed: Option<f64>,
    average_speed: Option<f64>,
    #[serde(flatten)]
    usage: Usage,
}

// Only unambiguous aliases may contribute. Multiple files can represent the
// same thread, and one file stem can be claimed by unrelated rollouts.
// Unary + removes the TEXT affinity of ledger_id, so SQLite can seek the
// JSON expression index instead of scanning every Codex request per thread.
const OWNED: &str = " FROM usage_records r INDEXED BY usage_codex_session
    WHERE r.client='codex' AND r.source='local'
      AND EXISTS (SELECT 1 FROM coverage_choices c WHERE c.date=r.date AND c.client=r.client
                    AND c.source=r.source AND c.batch_id=r.batch_id)
      AND json_extract(r.body,'$.sessionId') IN (
        SELECT +ledger_id FROM codex_activity_aliases a WHERE a.thread_id=?1
        AND NOT EXISTS (SELECT 1 FROM codex_activity_aliases b
                        WHERE b.ledger_id=a.ledger_id AND b.thread_id!=a.thread_id))";

const FAST_SQL: &str = "coalesce(max(json_extract(r.body,'$.metadata.inferenceSpeed.speed')='fast'
    AND json_extract(r.body,'$.metadata.inferenceSpeed.source') IN ('reported','selected')),0)";

type Fragments = HashMap<String, Vec<(String, Usage)>>;

fn usage(
    c: &Connection,
    id: &str,
    mut fragments: Option<&mut Fragments>,
) -> Result<BTreeMap<String, Usage>> {
    let date = if fragments.is_some() { ",r.date" } else { "" };
    let mut stmt = c.prepare_cached(&format!(
        "SELECT coalesce(json_extract(r.body,'$.metadata.codexTurnId'),'') AS turn,
        sum(tokens),count(*),CASE WHEN count(requests)=count(*) THEN sum(requests) END,
        sum(estimated_cost),count(estimated_cost)!=count(*),sum(output+reasoning),
        CASE WHEN count(json_extract(r.body,'$.metadata.codexReportedMs'))=count(*)
             THEN max(json_extract(r.body,'$.metadata.codexReportedMs')) ELSE 0 END, {FAST_SQL}{date}
        {OWNED} GROUP BY turn{date}"
    ))?;
    let mut rows = stmt.query([id])?;
    let mut by_turn = BTreeMap::<String, Usage>::new();
    while let Some(r) = rows.next()? {
        let key: String = r.get(0)?;
        let usage = Usage {
            tokens: r.get(1)?,
            records: r.get(2)?,
            requests: r.get(3)?,
            cost: r.get(4)?,
            partial: r.get(5)?,
            generated: r.get(6)?,
            last: r.get(7)?,
            fast: r.get(8)?,
        };
        if let Some(parts) = fragments.as_deref_mut() {
            let total = by_turn.entry(key.clone()).or_default();
            // Live speed needs a report timestamp for every request, even across dates.
            let missing = usage.last == 0 || (total.records > 0 && total.last == 0);
            total.add(&usage);
            if missing {
                total.last = 0;
            }
            parts.entry(key).or_default().push((r.get(9)?, usage));
        } else {
            by_turn.insert(key, usage);
        }
    }
    Ok(by_turn)
}

fn requests(
    c: &Connection,
    id: &str,
    turn: &str,
    date: Option<&str>,
    offset: u32,
) -> Result<Vec<Detail>> {
    let mut stmt=c.prepare_cached(&format!("SELECT source,batch_id,body {OWNED}
        AND coalesce(json_extract(r.body,'$.metadata.codexTurnId'),'')=?2
        AND (?4 IS NULL OR r.date=?4)
        ORDER BY coalesce(json_extract(r.body,'$.metadata.codexReportedMs'),
                          json_extract(r.body,'$.timestampMs')) DESC, item_key LIMIT {PAGE} OFFSET ?3"))?;
    let rows = stmt.query(params![id, turn, offset, date])?;
    read_details(rows)
}

fn read_details(mut rows: rusqlite::Rows<'_>) -> Result<Vec<Detail>> {
    let mut result = Vec::new();
    while let Some(r) = rows.next()? {
        result.push(Detail {
            source: r.get(0)?,
            batch_id: r.get(1)?,
            record: serde_json::from_str(&r.get::<_, String>(2)?)?,
        });
    }
    Ok(result)
}

// A turn can spend on multiple archived days. Its validated timing sample is
// indivisible and belongs to the same start date as in the speed report.
fn daily_turns(turns: Vec<Turn>, mut fragments: Fragments) -> Vec<Turn> {
    let mut rows = Vec::with_capacity(turns.len());
    for mut turn in turns {
        let Some(mut parts) = fragments.remove(&turn.id) else {
            rows.push(turn);
            continue;
        };
        parts.sort_unstable_by(|a, b| a.0.cmp(&b.0));
        let timed = if turn.status == "active" {
            parts.len() - 1
        } else if let Some(index) = parts.iter().position(|(date, _)| date == &turn.date) {
            index
        } else if turn.measured_tokens.is_some() {
            // The first request may arrive after midnight. Keep the measured
            // work on the original day without moving any cost.
            parts.push((turn.date.clone(), Usage::default()));
            parts.len() - 1
        } else {
            0
        };
        // Reuse the original row for the timed fragment. Only a cross-day
        // turn needs extra rows, and only its latest fragment can be live.
        (turn.date, turn.usage) = parts.swap_remove(timed);
        turn.reported_ms = (turn.usage.last > turn.start_ms).then_some(turn.usage.last);
        for (date, usage) in parts {
            rows.push(Turn {
                id: turn.id.clone(),
                date,
                start_ms: turn.start_ms,
                model: turn.model.clone(),
                status: if turn.status == "active" {
                    "completed"
                } else {
                    turn.status
                },
                duration_ms: None,
                reported_ms: (usage.last > turn.start_ms).then_some(usage.last),
                speed: None,
                measured_tokens: None,
                usage,
            });
        }
        rows.push(turn);
    }
    // Stable: retain the most recent start first within each day.
    rows.sort_by(|a, b| b.date.cmp(&a.date));
    rows
}

fn read_session(
    db: &Database,
    id: &str,
    title: Option<String>,
    last: i64,
    live: Option<(&str, &Marker)>,
    config: &Config,
    split: bool,
) -> Result<(Summary, Vec<Turn>)> {
    let c = &db.connection;
    let mut fragments = Fragments::new();
    let mut by_turn = usage(c, id, split.then_some(&mut fragments))?;
    let mut total = Usage::default();
    for u in by_turn.values() {
        total.add(u);
    }
    let mut stmt=c.prepare_cached(
        "SELECT s.turn_id,s.started_ms,s.model,json_extract(t.body,'$.durationMs'),
                json_extract(t.body,'$.generatedTokens'),CASE WHEN ?2 THEN coalesce(t.date,s.date) END
         FROM codex_main_turn_starts s LEFT JOIN codex_turns t ON t.id=json_array(s.thread_id,s.turn_id)
         WHERE s.thread_id=?1 ORDER BY s.started_ms DESC,s.turn_id DESC")?;
    let rows = stmt.query_map(params![id, split], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, Option<String>>(2)?,
            r.get::<_, Option<i64>>(3)?,
            r.get::<_, Option<i64>>(4)?,
            r.get::<_, Option<String>>(5)?.unwrap_or_default(),
        ))
    })?;
    // Render a running continuation with its own ID and timing. Its requests
    // already belong to this thread, but it must not inflate user-turn counts.
    let resumed = live.and_then(|(key, marker)| {
        let context = marker.continuation.as_ref()?;
        Some(Ok((
            key.to_owned(),
            marker.start,
            context.model.clone(),
            None,
            None,
            String::new(),
        )))
    });
    let extra = usize::from(resumed.is_some());
    let mut turns = Vec::new();
    let mut duration = 0_i64;
    let mut measured_speed = MeasuredSpeed::default();
    let mut current = None;
    let mut fast = false;
    let mut expires = None;
    for row in resumed.into_iter().chain(rows) {
        let (key, start, model, completed, generated, mut date) = row?;
        if split && date.is_empty() && !fragments.contains_key(&key) {
            let zone = config.timezone.parse::<chrono_tz::Tz>()?;
            date = chrono::DateTime::from_timestamp_millis(start)
                .ok_or_else(|| anyhow::anyhow!("invalid continuation start"))?
                .with_timezone(&zone)
                .format("%Y-%m-%d")
                .to_string();
        }
        let u = by_turn.remove(&key).unwrap_or_default();
        let reported = (u.last > start).then_some(u.last);
        let marker = db.conversations.threads.get(id).and_then(|turns| {
            let i = turns.binary_search_by(|(id, _)| id.cmp(&key)).ok()?;
            Some(&turns[i].1)
        });
        let status = if completed.is_some() {
            "completed"
        } else if let Some(outcome) = marker.and_then(|m| m.outcome) {
            outcome
        } else if turns.is_empty() && live.is_some_and(|(k, _)| k == key) {
            expires = marker.map(|m| m.last + INACTIVE_MS);
            "active"
        } else {
            "unknown"
        };
        // The denominator freezes at the same report as the numerator. The
        // completed-turn analyzer supplies BOTH values after final validation.
        let measured = completed
            .zip(generated)
            .filter(|(ms, n)| *ms > 0 && *n >= 0);
        if let Some((ms, n)) = measured {
            measured_speed.add(ms, n);
        }
        let sample = if status == "active" {
            reported
                .filter(|end| live.is_some_and(|(_, marker)| *end <= marker.last))
                .map(|end| (end - start, u.generated))
        } else {
            measured
        };
        let speed = sample.map(|(ms, n)| {
            // Work time and the live row include the current turn. Session
            // and day averages both use completed samples only.
            duration += ms;
            n as f64 * 1000. / ms as f64
        });
        if status == "active" {
            current = speed;
            fast = u.fast;
        }
        turns.push(Turn {
            id: key,
            date,
            start_ms: start,
            model,
            status,
            duration_ms: sample.map(|s| s.0),
            reported_ms: reported,
            speed,
            measured_tokens: measured.map(|(_, n)| n),
            usage: u,
        });
    }
    let count = turns.len() - extra;
    // Requests without verified human turn evidence remain inspectable and
    // contribute once to the thread. Never assign them by timestamp proximity.
    for (key, u) in by_turn {
        turns.push(Turn {
            id: key,
            date: String::new(),
            start_ms: 0,
            model: None,
            status: "unassigned",
            duration_ms: None,
            reported_ms: (u.last > 0).then_some(u.last),
            speed: None,
            measured_tokens: None,
            usage: u,
        });
    }
    let average = measured_speed.average();
    let summary = Summary {
        fast,
        children: Vec::new(),
        client: "codex".into(),
        id: id.to_owned(),
        title,
        model: turns.first().and_then(|t| t.model.clone()),
        last_ms: last
            .max(total.last)
            .max(live.map_or(0, |(_, marker)| marker.last)),
        expires_ms: expires,
        turn_count: count,
        duration_ms: duration,
        speed: if expires.is_some() { current } else { average },
        average_speed: average,
        usage: total,
    };
    if split {
        turns = daily_turns(turns, fragments);
    }
    Ok((summary, turns))
}

fn codex_candidates(
    c: &Connection,
    config: &Config,
    q: &Query,
    active: &HashMap<&str, (&str, &Marker)>,
) -> Result<HashMap<String, i64>> {
    let mut candidates = HashMap::<String, i64>::new();
    if let Some(id) = &q.thread_id {
        let mut stmt = c.prepare_cached(
            "SELECT max(started_ms) FROM codex_main_turn_starts WHERE thread_id=?1",
        )?;
        if let Some(ms) = stmt.query_row([id], |r| r.get::<_, Option<i64>>(0))? {
            candidates.insert(id.clone(), ms);
        }
    } else if q.active_only {
        for (id, (_, marker)) in active {
            candidates.insert(id.to_string(), marker.last);
        }
    } else {
        let f = &q.filter;
        if f.client.as_deref().is_some_and(|v| v != "codex")
            || f.source.as_deref().is_some_and(|v| v != "local")
        {
            return Ok(candidates);
        }
        // Filters discover threads. Once opened, their totals always include
        // every effective date, including the portion before midnight.
        // Collapse requests by file before resolving aliases. The same index
        // supplies every field in this scan, including the archived time fallback.
        let mut stmt = c.prepare_cached(
            "WITH matched AS (
                SELECT json_extract(body,'$.sessionId') AS ledger,
                    max(coalesce(json_extract(body,'$.metadata.codexReportedMs'),
                                 json_extract(body,'$.timestampMs'),0)) AS last
                FROM usage_records r INDEXED BY usage_codex_session
                WHERE client='codex' AND source='local'
                AND (?1 IS NULL OR model=?1) AND (?2 IS NULL OR provider=?2)
                AND (?3 IS NULL OR date>=?3) AND (?4 IS NULL OR date<=?4)
                AND (r.date,r.batch_id) IN (SELECT date,batch_id FROM coverage_choices
                                            WHERE client='codex' AND source='local')
                GROUP BY ledger)
             SELECT a.thread_id,max(m.last) FROM matched m JOIN codex_activity_aliases a ON a.ledger_id=m.ledger
             JOIN codex_activity_threads t ON t.id=a.thread_id AND t.depth=0
             WHERE EXISTS(SELECT 1 FROM codex_main_turn_starts s WHERE s.thread_id=a.thread_id)
             AND NOT EXISTS(SELECT 1 FROM codex_activity_aliases b
                              WHERE a.ledger_id=b.ledger_id AND a.thread_id!=b.thread_id)
             GROUP BY a.thread_id")?;
        let mut rows = stmt.query(params![f.model, f.provider, f.from, f.to])?;
        while let Some(r) = rows.next()? {
            candidates.insert(r.get(0)?, r.get(1)?);
        }
        // A new prompt can be visible before the first usage sample.
        for (id, (key, marker)) in active {
            if let Some(context) = &marker.continuation {
                if let Some(last) = candidates.get_mut(*id) {
                    *last = marker.last;
                } else if f
                    .provider
                    .as_ref()
                    .is_none_or(|p| Some(p) == context.provider.as_ref())
                    && f.model
                        .as_ref()
                        .is_none_or(|m| Some(m) == context.model.as_ref())
                    && live::within_dates(config, f, marker.last)?
                {
                    candidates.insert(id.to_string(), marker.last);
                }
                continue;
            }
            let matches:bool=c.query_row("SELECT EXISTS(SELECT 1 FROM codex_main_turn_starts s
                JOIN codex_activity_threads t ON t.id=s.thread_id WHERE s.thread_id=?1 AND s.turn_id=?2
                AND (?3 IS NULL OR s.date>=?3) AND (?4 IS NULL OR s.date<=?4)
                AND (?5 IS NULL OR s.model=?5) AND (?6 IS NULL OR t.provider=?6))",
                params![id,key,f.from,f.to,f.model,f.provider],|r|r.get(0))?;
            if matches {
                candidates.insert(id.to_string(), marker.last);
            }
        }
    }
    Ok(candidates)
}

pub(crate) fn report(
    db: &Database,
    config: &Config,
    claude_titles: &mut CustomTitleCache,
    q: Query,
    now: i64,
) -> Result<Report> {
    q.filter.validate()?;
    ensure!(
        !q.speed_only || (q.active_only && q.thread_id.is_none() && q.search.is_empty()),
        "speedOnly requires the live session list"
    );
    let selected = q
        .thread_id
        .as_ref()
        .map(|_| q.thread_client.as_deref().unwrap_or("codex"));
    ensure!(
        q.turn_id.is_none() || selected == Some("codex"),
        "request page needs a Codex conversation"
    );
    if let Some(date) = &q.turn_date {
        ensure!(q.turn_id.is_some(), "turnDate needs a turnId");
        crate::usage::validate_date(date)?;
    }
    ensure!(
        !q.timings_only || selected.is_some_and(|c| c != "codex"),
        "timings need a tool session"
    );
    let c = &db.connection;
    let mut result = Report {
        revision: revision(c)?,
        ..Default::default()
    };
    let mut days = (selected.is_some() && !q.timings_only && !q.active_only && q.turn_id.is_none())
        .then(Days::new);
    let active = db.conversations.active(now);
    // Discover first, sort and paginate once across tools. Only compute lifetime
    // totals and retrieve record bodies for the visible selection.
    let mut grouped = HashMap::new();
    if selected.is_none_or(|client| client == "codex") {
        let codex = codex_candidates(c, config, &q, &active)?;
        if !codex.is_empty() {
            grouped.insert("codex".to_owned(), codex);
        }
    }
    if !q.active_only && selected != Some("codex") {
        sessions::discover(c, &q, selected, &mut grouped)?;
    }
    let other_live = db
        .conversations
        .include_live(c, config, &q, selected, now, &mut grouped)?;
    let parallel = live::parallel(db, config, &q, selected, now, &mut grouped)?;
    let needle = q.search.trim().to_lowercase();
    let mut ordered = Vec::new();
    for (client, matches) in grouped {
        let mut titles = if q.speed_only {
            HashMap::new()
        } else {
            crate::turn_analytics::selected_titles(
                &client,
                matches.keys().map(String::as_str).collect(),
                config,
                claude_titles,
            )
        };
        for (id, last) in matches {
            let title = titles.remove(&id);
            if !needle.is_empty()
                && !id.to_lowercase().contains(&needle)
                && !title
                    .as_ref()
                    .is_some_and(|t| t.to_lowercase().contains(&needle))
            {
                continue;
            }
            let start = if client == "codex" {
                active.get(id.as_str()).map(|(_, marker)| marker.start)
            } else {
                other_live
                    .get(client.as_str())
                    .and_then(|sessions| sessions.get(id.as_str()))
                    .map(|turn| turn.start_ms)
            };
            let start = start.or_else(|| parallel.get(client.as_str())?.get(&id).map(|p| p.start));
            // Menu updates must not move a row under the pointer. Break ties by
            // tool and session ID before considering any changing sample fields.
            let order = if q.active_only {
                start.unwrap_or(i64::MAX)
            } else {
                last.saturating_neg()
            };
            ordered.push((start.is_none(), order, client.clone(), id, last, title));
        }
    }
    ordered.sort_unstable();
    result.total = ordered.len();
    let paged = !q.active_only && selected.is_none();
    for (_, _, client, id, last, title) in ordered
        .into_iter()
        .skip(if paged { q.offset as usize } else { 0 })
        .take(if paged { PAGE } else { usize::MAX })
    {
        let children = parallel.get(client.as_str()).and_then(|rows| rows.get(&id));
        if client != "codex" {
            let marker = other_live
                .get(client.as_str())
                .and_then(|sessions| sessions.get(id.as_str()));
            let mut summary = if q.speed_only {
                Summary {
                    client,
                    id,
                    ..Default::default()
                }
            } else {
                sessions::summary(c, client, id, title, days.as_mut())?
            };
            if let Some(marker) = marker {
                summary.apply_live(marker);
            }
            if let Some(p) = children {
                p.apply(&mut summary);
            }
            if selected.is_some() {
                if q.timings_only {
                    result.timings = sessions::timings(c, &summary, q.offset)?;
                } else {
                    result.details = sessions::records(c, &summary, q.offset)?;
                }
            }
            result.sessions.push(summary);
            continue;
        }
        let marker = active.get(id.as_str()).copied();
        let (mut summary, turns) = if q.speed_only {
            (codex_live::speed_summary(c, id, marker)?, Vec::new())
        } else {
            read_session(
                db,
                &id,
                title,
                last,
                marker,
                config,
                days.is_some() || q.turn_date.is_some(),
            )?
        };
        if let Some(p) = children {
            p.apply(&mut summary);
        }
        if q.active_only && summary.expires_ms.is_none() {
            continue;
        }
        if selected.is_some() {
            if let Some(turn) = &q.turn_id {
                result.details = requests(c, &summary.id, turn, q.turn_date.as_deref(), q.offset)?;
            } else if let Some(days) = &mut days {
                for turn in &turns {
                    let day = days.entry(turn.date.clone()).or_default();
                    day.usage.add(&turn.usage);
                    if let (Some(ms), Some(n)) = (turn.duration_ms, turn.measured_tokens) {
                        day.speed.add(ms, n);
                    }
                }
            }
            result.turns = turns;
        }
        result.sessions.push(summary);
    }
    if q.active_only {
        result.total = result.sessions.len();
    }
    if let Some(days) = days {
        result.days = days.into_iter().rev().map(Day::from_totals).collect();
    }
    Ok(result)
}

#[cfg(test)]
mod tests;

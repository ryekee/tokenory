// [INPUT]: Non-Codex local session IDs, coverage choices, agent ownership and completed timing samples.
// [OUTPUT]: Session discovery, lifetime and archived-day totals, paged usage and measured turns.
// [POS]: Tool and session ID are inseparable. Never assign prices to a turn by proximity in time.
use super::{read_details, Days, Detail, MeasuredSpeed, Query, Summary, Usage, PAGE};
use anyhow::Result;
use rusqlite::{params, Connection};
use serde::Serialize;
use std::collections::HashMap;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Timing {
    id: String,
    model: String,
    start_ms: i64,
    duration_ms: i64,
    generated_tokens: i64,
    requests: Option<i64>,
}

// Scope discovery, totals and paging identically. In particular, Claude sidechains
// share the parent's ID, while Antigravity child sessions have their own IDs.
const LOCAL: &str = " FROM usage_records r INDEXED BY usage_other_session
    WHERE r.source='local' AND r.client!='codex'
      AND json_extract(r.body,'$.metadata.claudeSubagent.id') IS NULL
      AND EXISTS (SELECT 1 FROM coverage_choices c WHERE c.date=r.date AND c.client=r.client
                    AND c.source=r.source AND c.batch_id=r.batch_id)
      AND NOT EXISTS (SELECT 1 FROM antigravity_subagent_spawns a
                      WHERE a.client=r.client AND a.child_id=json_extract(r.body,'$.sessionId'))";

const SESSION: &str = " AND r.client=?1 AND json_extract(r.body,'$.sessionId')=?2";
const SAMPLES: &str = " FROM codex_turns WHERE client!='codex' AND client=?1
    AND json_extract(body,'$.sessionId')=?2 AND json_extract(body,'$.durationMs')>0
    AND json_extract(body,'$.generatedTokens')>=0";

pub(super) fn usable(client: &str, id: &str) -> bool {
    let id = id.trim();
    if matches!(id, "" | "unknown" | "unknown-session" | "default")
        || id.starts_with("unknown:path:")
    {
        return false;
    }
    match client {
        // These are account/workspace counters, not conversations.
        "warp" | "mux" | "reasonix" => false,
        "cursor" => {
            !(id.starts_with("cursor-")
                && id.get(id.len().saturating_sub(10)..).is_some_and(|date| {
                    chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d").is_ok()
                }))
        }
        // Missing Copilot session attributes can fall back to a trace ID.
        "copilot" => !(id.len() == 32 && id.bytes().all(|b| b.is_ascii_hexdigit())),
        _ => crate::clients::CLIENTS
            .iter()
            .any(|candidate| candidate.as_str() == client),
    }
}

pub(super) fn discover(
    c: &Connection,
    q: &Query,
    selected: Option<&str>,
    groups: &mut HashMap<String, HashMap<String, i64>>,
) -> Result<()> {
    let mut sql = format!(
        "SELECT r.client, json_extract(r.body,'$.sessionId') AS session,
         max(json_extract(r.body,'$.timestampMs')) {LOCAL}
         AND json_extract(r.body,'$.sessionId') IS NOT NULL"
    );
    let f = &q.filter;
    let mut stmt;
    let mut rows = if let (Some(client), Some(id)) = (selected, &q.thread_id) {
        sql.push_str(SESSION);
        sql.push_str(" GROUP BY r.client, session");
        stmt = c.prepare_cached(&sql)?;
        stmt.query(params![client, id])?
    } else {
        if f.client.as_deref() == Some("codex") || f.source.as_deref().is_some_and(|s| s != "local")
        {
            return Ok(());
        }
        if f.client.is_some() {
            sql.push_str(" AND r.client=?1");
        }
        sql.push_str(
            " AND (?2 IS NULL OR r.model=?2)
            AND (?3 IS NULL OR r.provider=?3) AND (?4 IS NULL OR r.date>=?4)
            AND (?5 IS NULL OR r.date<=?5) GROUP BY r.client, session",
        );
        stmt = c.prepare_cached(&sql)?;
        stmt.query(params![f.client, f.model, f.provider, f.from, f.to])?
    };
    while let Some(row) = rows.next()? {
        let client: String = row.get(0)?;
        let id: String = row.get(1)?;
        if usable(&client, &id) {
            groups
                .entry(client)
                .or_default()
                .insert(id, row.get::<_, Option<i64>>(2)?.unwrap_or_default());
        }
    }
    Ok(())
}

pub(super) fn summary(
    c: &Connection,
    client: String,
    id: String,
    title: Option<String>,
    mut days: Option<&mut Days>,
) -> Result<Summary> {
    // On history pages fold the same indexed session query by date, independent
    // of the visible page. The menu and lists keep their single aggregate row.
    let (date, group) = if days.is_some() {
        (",date", " GROUP BY date")
    } else {
        ("", "")
    };
    let mut stmt = c.prepare_cached(&format!(
        "SELECT coalesce(sum(tokens),0),count(*),CASE WHEN count(requests)=count(*) THEN sum(requests) END,
                sum(estimated_cost),count(estimated_cost)!=count(*),
                max(json_extract(body,'$.timestampMs')),model{date} {LOCAL} {SESSION}{group}"
    ))?;
    // With a single max(), SQLite takes the bare model from the most recent row.
    let mut usage = Usage::default();
    let mut model = None;
    let mut rows = stmt.query(params![client, id])?;
    while let Some(row) = rows.next()? {
        let part = Usage {
            tokens: row.get(0)?,
            records: row.get(1)?,
            requests: row.get(2)?,
            cost: row.get(3)?,
            partial: row.get(4)?,
            last: row.get::<_, Option<i64>>(5)?.unwrap_or_default(),
            ..Usage::default()
        };
        if model.is_none() || part.last > usage.last {
            model = row.get(6)?;
        }
        usage.add(&part);
        if let Some(days) = days.as_deref_mut() {
            days.entry(row.get(7)?).or_default().usage = part;
        }
    }
    let mut stats = c.prepare_cached(&format!(
        "SELECT count(*),coalesce(sum(json_extract(body,'$.durationMs')),0),
          coalesce(sum(json_extract(body,'$.generatedTokens')),0){date} {SAMPLES}{group}"
    ))?;
    let mut turn_count = 0;
    let mut measured = MeasuredSpeed::default();
    let mut rows = stats.query(params![client, id])?;
    while let Some(row) = rows.next()? {
        let duration = row.get::<_, i64>(1)?;
        let generated = row.get::<_, i64>(2)?;
        turn_count += row.get::<_, usize>(0)?;
        measured.add(duration, generated);
        if let Some(days) = days.as_deref_mut() {
            if let Some(day) = days.get_mut(&row.get::<_, String>(3)?) {
                day.speed.add(duration, generated);
            }
        }
    }
    let speed = measured.average();
    Ok(Summary {
        client,
        id,
        title,
        model,
        last_ms: usage.last,
        expires_ms: None,
        turn_count,
        duration_ms: measured.duration_ms,
        speed,
        average_speed: speed,
        fast: false,
        children: Vec::new(),
        usage,
    })
}

pub(super) fn records(c: &Connection, s: &Summary, offset: u32) -> Result<Vec<Detail>> {
    let mut stmt = c.prepare_cached(&format!(
        "SELECT r.source,r.batch_id,r.body {LOCAL} {SESSION}
         ORDER BY r.date DESC,json_extract(r.body,'$.timestampMs') DESC,r.item_key LIMIT {PAGE} OFFSET ?3"
    ))?;
    let rows = stmt.query(params![s.client, s.id, offset])?;
    read_details(rows)
}

pub(super) fn timings(c: &Connection, s: &Summary, offset: u32) -> Result<Vec<Timing>> {
    let mut stmt = c.prepare_cached(&format!(
        "SELECT id,model,json_extract(body,'$.startMs'),json_extract(body,'$.durationMs'),
            json_extract(body,'$.generatedTokens'),json_extract(body,'$.requests') {SAMPLES}
         ORDER BY json_extract(body,'$.startMs') DESC,id LIMIT {PAGE} OFFSET ?3"
    ))?;
    let rows = stmt.query_map(params![s.client, s.id, offset], |r| {
        Ok(Timing {
            id: r.get(0)?,
            model: r.get(1)?,
            start_ms: r.get(2)?,
            duration_ms: r.get(3)?,
            generated_tokens: r.get(4)?,
            requests: r.get(5)?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

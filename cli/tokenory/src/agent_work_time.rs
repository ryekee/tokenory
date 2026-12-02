// [INPUT]: Validated completed local turns, optional absolute window and overview filters.
// [OUTPUT]: Clipped work time ranked by tool for insights, or titled sessions for detail callers.
// [POS]: Read-only worker aggregation; overlapping turns merge only inside their own session.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{db::Database, queries};
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use std::{collections::HashMap, path::Path};
use tokens_core::sessions::codex::thread_id_from_rollout_path;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Query {
    from_ms: Option<i64>,
    to_ms: Option<i64>,
    client: Option<String>,
    model: Option<String>,
    provider: Option<String>,
    #[serde(default)]
    by_tool: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Report {
    total_ms: i64,
    turn_count: usize,
    estimated_turn_count: usize,
    #[serde(flatten)]
    breakdown: Breakdown,
}

#[derive(Serialize)]
#[serde(untagged)]
enum Breakdown {
    Sessions { sessions: Vec<Session> },
    Tools { tools: Vec<Tool> },
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Tool {
    client: String,
    work_ms: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Session {
    client: String,
    session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    title: Option<String>,
    work_ms: i64,
    turn_count: usize,
}

#[derive(Eq, Hash, PartialEq)]
struct SessionModel {
    client: String,
    session: String,
    model: String,
}

struct Turn {
    key: SessionModel,
    start: i64,
    end: i64,
    estimated: bool,
}

// A turn has no provider field. Attribute it only when timed local usage in its
// full original interval identifies a single provider for this session and model.
type ProviderEvents = HashMap<SessionModel, Vec<(i64, bool)>>;

fn provider_events(
    connection: &Connection,
    turns: &[Turn],
    query: &Query,
    provider: &str,
) -> Result<ProviderEvents> {
    let mut events = ProviderEvents::new();
    let Some(start) = turns.iter().map(|t| t.start).min() else {
        return Ok(events);
    };
    let end = turns.iter().map(|t| t.end).max().expect("nonempty turns");
    let mut stmt = connection.prepare(
        "SELECT client, json_extract(body,'$.sessionId') AS session, model,
                json_extract(body,'$.timestampMs') AS timestamp, provider
         FROM effective_usage
         WHERE source='local' AND (?1 IS NULL OR client=?1) AND (?2 IS NULL OR model=?2)
           AND timestamp BETWEEN ?3 AND ?4 AND session IS NOT NULL
           AND json_extract(body,'$.metadata.granularity')='event'
         ORDER BY timestamp",
    )?;
    let mut rows = stmt.query(params![query.client, query.model, start, end])?;
    while let Some(row) = rows.next()? {
        let client: String = row.get(0)?;
        let mut session: String = row.get(1)?;
        if matches!(client.as_str(), "codex" | "openclaw") {
            if let Some(thread) = thread_id_from_rollout_path(Path::new(&session)) {
                session = thread;
            }
        }
        let key = SessionModel {
            client,
            session,
            model: row.get(2)?,
        };
        let matches = row.get_ref(4)?.as_str()? == provider;
        events.entry(key).or_default().push((row.get(3)?, matches));
    }
    Ok(events)
}

fn matches_provider(events: &ProviderEvents, turn: &Turn) -> bool {
    let Some(session) = events.get(&turn.key) else {
        return false;
    };
    let from = session.partition_point(|(ts, _)| *ts < turn.start);
    let to = session.partition_point(|(ts, _)| *ts <= turn.end);
    from < to && session[from..to].iter().all(|(_, matches)| *matches)
}

pub(crate) fn query(db: &mut Database, home: &Path, query: Query) -> Result<Report> {
    let (start, end) = match (query.from_ms, query.to_ms) {
        (Some(start), Some(end)) if start < end => (start, end),
        (None, None) => (i64::MIN, i64::MAX),
        _ => anyhow::bail!("agentWorkTime requires both ordered timestamp bounds"),
    };
    let tx = db.connection.transaction()?;
    let turns = {
        let mut stmt = tx.prepare(
            "SELECT client, json_extract(body,'$.sessionId') AS session, model,
                    json_extract(body,'$.startMs') AS start, json_extract(body,'$.endMs') AS end,
                    COALESCE(json_extract(body,'$.durationEstimated'),0)
             FROM codex_turns
             WHERE start<?2 AND end>?1 AND (?3 IS NULL OR client=?3) AND (?4 IS NULL OR model=?4)
             ORDER BY client, session, start",
        )?;
        let turns = stmt
            .query_map(params![start, end, query.client, query.model], |r| {
                Ok(Turn {
                    key: SessionModel {
                        client: r.get(0)?,
                        session: r.get(1)?,
                        model: r.get(2)?,
                    },
                    start: r.get(3)?,
                    end: r.get(4)?,
                    estimated: r.get(5)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        turns
    };
    let providers = query
        .provider
        .as_deref()
        .map(|provider| provider_events(&tx, &turns, &query, provider))
        .transpose()?;
    tx.commit()?;

    let mut report = Report {
        total_ms: 0,
        turn_count: 0,
        estimated_turn_count: 0,
        breakdown: if query.by_tool {
            Breakdown::Tools { tools: Vec::new() }
        } else {
            Breakdown::Sessions {
                sessions: Vec::new(),
            }
        },
    };
    let mut titles = HashMap::new();
    // SQL orders turns by client, session and start. Union intervals within each
    // session before adding its duration to either projection.
    for session in
        turns.chunk_by(|a, b| a.key.client == b.key.client && a.key.session == b.key.session)
    {
        let mut right = start;
        let mut work_ms = 0_i64;
        let mut turn_count = 0;
        for turn in session {
            if providers
                .as_ref()
                .is_some_and(|events| !matches_provider(events, turn))
            {
                continue;
            }
            let turn_start = start.max(turn.start);
            let turn_end = end.min(turn.end);
            ensure!(turn_start < turn_end, "invalid stored turn interval");
            if turn_end > right {
                let added = turn_end
                    .checked_sub(right.max(turn_start))
                    .context("agent work time overflow")?;
                work_ms = work_ms
                    .checked_add(added)
                    .context("agent work time overflow")?;
                right = turn_end;
            }
            turn_count += 1;
            report.estimated_turn_count += usize::from(turn.estimated);
        }
        if turn_count == 0 {
            continue;
        }
        report.total_ms = report
            .total_ms
            .checked_add(work_ms)
            .context("agent work time overflow")?;
        report.turn_count += turn_count;
        let key = &session[0].key;
        match &mut report.breakdown {
            Breakdown::Tools { tools } => {
                if let Some(tool) = tools.last_mut().filter(|tool| tool.client == key.client) {
                    tool.work_ms += work_ms;
                } else {
                    tools.push(Tool {
                        client: key.client.clone(),
                        work_ms,
                    });
                }
            }
            Breakdown::Sessions { sessions } => {
                let index = titles.entry(&key.client).or_insert_with(|| {
                    if key.client == "codex" {
                        queries::codex_titles(home)
                    } else {
                        queries::antigravity_titles(home, &key.client)
                    }
                });
                let title = if key.client == "codex" {
                    queries::codex_title(index, &key.session)
                } else {
                    index.get(&key.session)
                }
                .cloned();
                sessions.push(Session {
                    client: key.client.clone(),
                    session_id: key.session.clone(),
                    title,
                    work_ms,
                    turn_count,
                });
            }
        }
    }
    match &mut report.breakdown {
        Breakdown::Tools { tools } => {
            tools.sort_by(|a, b| {
                b.work_ms
                    .cmp(&a.work_ms)
                    .then_with(|| a.client.cmp(&b.client))
            });
        }
        Breakdown::Sessions { sessions } => sessions.sort_by(|a, b| {
            b.work_ms
                .cmp(&a.work_ms)
                .then_with(|| a.client.cmp(&b.client))
                .then_with(|| a.session_id.cmp(&b.session_id))
        }),
    }
    Ok(report)
}

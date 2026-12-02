// [INPUT]: Claude sidechain identities on locally scanned requests and parent transcript titles.
// [OUTPUT]: Conversation and model totals, plus selected transcript titles for the overview and speed report.
// [POS]: Read-only aggregation shares identity and first-request rules with device snapshots.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    codex_subagents::{Agent, Conversation, Cost, ModelUsage, Report},
    device_snapshot::reporting_date_sql,
    queries::{Filter, SESSION_SQL, WHERE_SQL},
};
use anyhow::Result;
use rusqlite::{params_from_iter, Connection};
use serde::Deserialize;
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    fs::File,
    io::{BufRead, BufReader},
    path::{Path, PathBuf},
};
use walkdir::WalkDir;

pub(crate) const AGENT_ID_SQL: &str = "json_extract(body, '$.metadata.claudeSubagent.id')";

// Find the first recorded request before applying date, model or provider
// filters. A coverage choice can hide the first request without moving a start.
pub(crate) fn first_requests_sql(date: &str) -> String {
    format!(
        "SELECT session, agent, day, timestamp FROM (
            SELECT {SESSION_SQL} AS session, {AGENT_ID_SQL} AS agent, {date} AS day,
                   json_extract(body, '$.timestampMs') AS timestamp,
                   row_number() OVER (
                       PARTITION BY {SESSION_SQL}, {AGENT_ID_SQL}
                       ORDER BY json_extract(body, '$.timestampMs'), r.item_key
                   ) AS ordinal
            FROM usage_records r
            WHERE r.client='claude' AND r.source='local' AND {AGENT_ID_SQL} IS NOT NULL
        ) WHERE ordinal=1"
    )
}

pub(crate) fn query(db: &Connection, f: &Filter, shared_days: bool) -> Result<Option<Report>> {
    if f.client.as_deref().is_some_and(|client| client != "claude")
        || f.source.as_deref().is_some_and(|source| source != "local")
        || f.conversation
            .as_ref()
            .is_some_and(|id| id.client != "claude")
    {
        return Ok(None);
    }
    let date = if shared_days {
        reporting_date_sql("'Asia/Shanghai'")
    } else {
        "r.date".into()
    };
    let first_requests = first_requests_sql(&date);
    // Materialize before joining. Otherwise SQLite can rerun the historical
    // window query for every selected request on a large ledger.
    let mut stmt = db.prepare(&format!(
        "WITH first_requests AS MATERIALIZED ({first_requests}),
              ledger AS (SELECT r.body, {date} AS date, r.client, r.source, r.provider,
                                r.model, r.estimated_cost, r.tokens
                         FROM effective_usage r WHERE r.client='claude' AND r.source='local'),
              selected AS MATERIALIZED (SELECT {SESSION_SQL} AS session, {AGENT_ID_SQL} AS agent,
                                  json_extract(body, '$.metadata.claudeSubagent.name') AS name,
                                  model, estimated_cost, tokens
                           FROM ledger {WHERE_SQL}),
              main AS (SELECT session, sum(tokens) AS tokens FROM selected
                       WHERE agent IS NULL GROUP BY session)
         SELECT s.session, s.agent, max(s.name), s.model, sum(s.tokens), sum(s.estimated_cost),
                sum(CASE WHEN s.estimated_cost IS NULL THEN s.tokens ELSE 0 END),
                main.tokens, CASE
                    WHEN ?7 IS NOT NULL AND first.timestamp IS NOT NULL
                    THEN first.timestamp >= ?7 AND first.timestamp < ?8
                    ELSE (?1 IS NULL OR first.day >= ?1) AND (?2 IS NULL OR first.day <= ?2)
                END
         FROM selected s JOIN first_requests first ON first.session=s.session AND first.agent=s.agent
         LEFT JOIN main ON main.session=s.session
         GROUP BY s.session, s.agent, s.model, main.tokens, first.day, first.timestamp
         ORDER BY s.session, s.agent, sum(s.tokens) DESC, s.model"
    ))?;
    let mut rows = stmt.query(params_from_iter(f.sql_parameters()))?;
    let mut conversations = BTreeMap::<String, Conversation>::new();
    while let Some(row) = rows.next()? {
        let session: String = row.get(0)?;
        let agent_id: String = row.get(1)?;
        let tokens: i64 = row.get(4)?;
        let cost = Cost {
            known_estimated_cost_usd: row.get(5)?,
            unpriced_tokens: row.get(6)?,
        };
        let main_tokens = row.get(7)?;
        let starts = i64::from(row.get::<_, bool>(8)?);
        let conversation = conversations
            .entry(session.clone())
            .or_insert(Conversation {
                id: session,
                title: None,
                starts: 0,
                tokens: 0,
                cost: Cost::default(),
                main_turns: None,
                main_tokens,
                agents: Vec::new(),
            });
        if conversation
            .agents
            .last()
            .is_none_or(|agent| agent.id != agent_id)
        {
            conversation.starts += starts;
            conversation.agents.push(Agent {
                id: agent_id,
                name: row.get(2)?,
                starts,
                models: Vec::new(),
            });
        }
        conversation.tokens += tokens;
        conversation.cost.merge(&cost);
        conversation
            .agents
            .last_mut()
            .unwrap()
            .models
            .push(ModelUsage {
                model: row.get(3)?,
                tokens,
                cost,
            });
    }
    if conversations.is_empty() {
        return Ok(None);
    }
    let mut report = Report {
        starts: 0,
        tokens: 0,
        cost: Cost::default(),
        conversations: conversations.into_values().collect(),
    };
    report
        .conversations
        .sort_by(|a, b| b.tokens.cmp(&a.tokens).then(a.id.cmp(&b.id)));
    for conversation in &report.conversations {
        report.starts += conversation.starts;
        report.tokens += conversation.tokens;
        report.cost.merge(&conversation.cost);
    }
    Ok(Some(report))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TranscriptTitle {
    session_id: String,
    #[serde(rename = "type")]
    kind: String,
    ai_title: Option<String>,
    custom_title: Option<String>,
}

fn read_parent_title(path: &Path, session_id: &str, include_ai_title: bool) -> Option<String> {
    let file = File::open(path).ok()?;
    let mut ai_title = None;
    let mut custom_title = None;
    for line in BufReader::new(file)
        .lines()
        .map_while(std::result::Result::ok)
    {
        if !line.contains(r#""custom-title""#) && !(include_ai_title && line.contains(r#""ai-title""#)) {
            continue;
        }
        let Ok(entry) = serde_json::from_str::<TranscriptTitle>(&line) else {
            continue;
        };
        if entry.session_id != session_id {
            continue;
        }
        let (value, slot) = match entry.kind.as_str() {
            "ai-title" if include_ai_title => (entry.ai_title, &mut ai_title),
            "custom-title" => (entry.custom_title, &mut custom_title),
            _ => continue,
        };
        if let Some(value) = value {
            let title = value.split_whitespace().collect::<Vec<_>>().join(" ");
            if !title.is_empty() {
                *slot = Some(title);
            }
        }
    }
    custom_title.or(ai_title)
}

pub(crate) fn add_titles(reports: [&mut Option<Report>; 2], home: &Path, extra_paths: &[PathBuf]) {
    let pending = reports
        .iter()
        .filter_map(|r| r.as_ref())
        .flat_map(|r| {
            r.conversations
                .iter()
                .map(|conversation| conversation.id.as_str())
        })
        .collect();
    let titles = transcript_titles(pending, home, extra_paths, |path, id| {
        read_parent_title(path, id, true)
    });
    for report in reports.into_iter().filter_map(Option::as_mut) {
        for conversation in &mut report.conversations {
            conversation.title = titles.get(&conversation.id).cloned();
        }
    }
}

#[derive(Default)]
pub(crate) struct CustomTitleCache {
    files: HashMap<PathBuf, (std::time::SystemTime, u64, Option<String>)>,
}

impl CustomTitleCache {
    pub(crate) fn selected(
        &mut self,
        sessions: HashSet<&str>,
        home: &Path,
        extra: &[PathBuf],
    ) -> HashMap<String, String> {
        // Keep only this selection. An unchanged transcript, including a titleless one,
        // is opened at most once across repeated speed-page refreshes.
        let mut previous = std::mem::take(&mut self.files);
        transcript_titles(sessions, home, extra, |path, id| {
            let meta = path.metadata().ok()?;
            let modified = meta.modified().ok()?;
            let title = match previous.remove(path) {
                Some((time, len, value)) if time == modified && len == meta.len() => value,
                _ => read_parent_title(path, id, false),
            };
            self.files
                .insert(path.to_owned(), (modified, meta.len(), title.clone()));
            title
        })
    }
}

fn transcript_titles(
    mut pending: HashSet<&str>,
    home: &Path,
    extra_paths: &[PathBuf],
    mut read: impl FnMut(&Path, &str) -> Option<String>,
) -> HashMap<String, String> {
    if pending.is_empty() {
        return HashMap::new();
    }
    let roots = tokens_core::scanner::default_scan_roots(
        &home.to_string_lossy(),
        &["claude".into()],
        false,
    );
    let mut titles = HashMap::new();
    'roots: for root in roots.iter().map(|(_, path)| path).chain(extra_paths) {
        for entry in WalkDir::new(root)
            .into_iter()
            .filter_entry(|entry| !entry.file_type().is_dir() || entry.file_name() != "subagents")
            .filter_map(std::result::Result::ok)
        {
            let path = entry.path();
            if path.extension().and_then(|ext| ext.to_str()) != Some("jsonl") {
                continue;
            }
            let Some(id) = path.file_stem().and_then(|stem| stem.to_str()) else {
                continue;
            };
            if pending.contains(id) {
                if let Some(title) = read(path, id) {
                    titles.insert(id.to_owned(), title);
                    pending.remove(id);
                    if pending.is_empty() {
                        break 'roots;
                    }
                }
            }
        }
    }
    titles
}

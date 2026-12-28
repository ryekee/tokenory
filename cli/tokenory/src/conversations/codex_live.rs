// [INPUT]: Post-commit child boundaries and indexed local Codex requests.
// [OUTPUT]: Active descendants grouped once by verified root, without changing ledger totals.
// [POS]: Check aborted roots in the ordered turn list. Ephemeral worker state. Never persisted or exposed as independent conversations.
use super::{Database, Parallel, ThreadActivity, FAST_SQL, INACTIVE_MS, OWNED};
use crate::codex_subagents::ChildTurn;
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::{BTreeSet, HashMap};

#[derive(Default)]
pub(super) struct Children {
    // Tombstones stop an older duplicate or targeted read from reopening a closed turn.
    latest: HashMap<String, ChildTurn>,
    open: BTreeSet<(i64, String)>,
}

impl Children {
    pub(super) fn record(&mut self, batch: &[ThreadActivity]) -> bool {
        let mut changed = false;
        for thread in batch {
            let Some(turn) = &thread.child_turn else {
                continue;
            };
            if let Some(old) = self.latest.get(&thread.id) {
                if old.id == turn.id {
                    if old.stopped || (!turn.stopped && old.last_ms >= turn.last_ms) {
                        continue;
                    }
                } else if (old.started_ms, &old.id) > (turn.started_ms, &turn.id) {
                    continue;
                }
                if !old.stopped {
                    changed |= self.open.remove(&(old.last_ms, thread.id.clone()));
                }
            }
            if !turn.stopped {
                changed |= self.open.insert((turn.last_ms, thread.id.clone()));
            }
            self.latest.insert(thread.id.clone(), turn.clone());
        }
        changed
    }
}

// Limit HUD reads to the indexed current turn, retaining the same coverage and
// alias checks as the full menu report. Unknown timing keeps the row warming.
fn sample(
    c: &Connection,
    id: &str,
    key: &str,
    start: i64,
    last: i64,
) -> Result<(Option<f64>, bool)> {
    let mut stmt=c.prepare_cached(&format!(
        "SELECT sum(output+reasoning), CASE WHEN count(*)=count(json_extract(r.body,'$.metadata.codexReportedMs'))
             THEN max(json_extract(r.body,'$.metadata.codexReportedMs')) END, {FAST_SQL}
         {OWNED} AND json_extract(r.body,'$.metadata.codexTurnId')=?2"
    ))?;
    Ok(stmt.query_row(params![id, key], |r| {
        let generated: Option<i64> = r.get(0)?;
        let reported: Option<i64> = r.get(1)?;
        let speed = generated
            .zip(reported)
            .filter(|(_, ms)| *ms > start && *ms <= last)
            .map(|(n, ms)| n as f64 * 1000. / (ms - start) as f64);
        Ok((speed, r.get(2)?))
    })?)
}

pub(super) fn speed_summary(
    c: &Connection,
    id: String,
    marker: Option<(&str, &super::Marker)>,
) -> Result<super::Summary> {
    let mut s = super::Summary {
        client: "codex".into(),
        id,
        ..Default::default()
    };
    if let Some((key, m)) = marker {
        if m.continuation.is_none() {
            let latest: Option<String>=c.prepare_cached("SELECT turn_id FROM codex_main_turn_starts WHERE thread_id=?1 ORDER BY started_ms DESC,turn_id DESC LIMIT 1")?.query_row([&s.id],|r|r.get(0)).optional()?;
            let completed: bool = c
                .prepare_cached(
                    "SELECT EXISTS(SELECT 1 FROM codex_turns WHERE id=json_array(?1,?2))",
                )?
                .query_row([s.id.as_str(), key], |r| r.get(0))?;
            if latest.as_deref() != Some(key) || completed {
                return Ok(s);
            }
        }
        s.last_ms = m.last;
        s.expires_ms = Some(m.last + INACTIVE_MS);
        (s.speed, s.fast) = sample(c, &s.id, key, m.start, m.last)?;
    }
    Ok(s)
}

pub(super) fn collect(
    db: &Database,
    c: &Connection,
    now_ms: i64,
) -> Result<HashMap<String, Parallel>> {
    let children = &db.conversations.codex_children;
    let mut roots = HashMap::<String, Parallel>::new();
    if children.open.is_empty() {
        return Ok(roots);
    }
    // Walk only candidate ancestries through the primary key. Missing parents,
    // inconsistent depths and cycles cannot qualify as a root.
    let mut owner = c.prepare_cached(
        "WITH RECURSIVE ancestors(id,parent_id,depth) AS (
            SELECT id,parent_id,depth FROM codex_activity_threads WHERE id=?1 AND depth>0
            UNION ALL
            SELECT t.id,t.parent_id,t.depth FROM ancestors a JOIN codex_activity_threads t
                ON t.id=a.parent_id AND t.depth=a.depth-1
        ) SELECT id,(SELECT name FROM codex_activity_threads WHERE id=?1) FROM ancestors WHERE depth=0",
    )?;
    for (last, id) in children.open.iter().rev() {
        if now_ms - last >= INACTIVE_MS {
            break;
        }
        let turn = &children.latest[id];
        if turn.started_ms > now_ms || *last > now_ms + 5_000 {
            continue;
        }
        let Some((root, name)) = owner
            .query_row([id], |r| Ok((r.get::<_, String>(0)?, r.get(1)?)))
            .optional()?
        else {
            continue;
        };
        if db.conversations.threads.get(&root).is_some_and(|turns| {
            turns
                .iter()
                .any(|(_, m)| m.outcome == Some("aborted") && m.last >= *last)
        }) {
            continue;
        }
        let (speed, fast) = sample(c, id, &turn.id, turn.started_ms, *last)?;
        roots.entry(root).or_default().add(
            turn.started_ms,
            *last,
            super::LiveChild {
                id: id.clone(),
                name,
                speed,
                fast,
            },
        );
    }
    Ok(roots)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::collector::{collect_live_changes, collect_once, persist, DiagnosticCache};
    use crate::config::Config;
    use crate::conversations::{report, Query};
    use serde_json::{json, Value};
    use std::{fs, io::Write, path::Path};

    fn append(path: &Path, row: Value) {
        writeln!(
            fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(path)
                .unwrap(),
            "{row}"
        )
        .unwrap();
    }

    #[test]
    fn fork_rejects_replayed_parent_turns_and_tracks_follow_ups() {
        let dir = tempfile::tempdir().unwrap();
        let child = "01912345-1000-7000-8000-000000000002";
        let parent_turn = "01912345-0000-7000-8000-000000000001";
        let own_turn = "01912345-2000-7000-8000-000000000003";
        let path = dir
            .path()
            .join(format!("rollout-2026-11-21T23-59-00-{child}.jsonl"));
        let mut cache = crate::codex_subagents::Cache::default();
        append(
            &path,
            json!({"type":"session_meta","timestamp":"2026-11-21T23:59:00Z","payload":{
                "id":child,"forked_from_id":"root",
                "source":{"subagent":{"thread_spawn":{"parent_thread_id":"root","depth":1}}}
            }}),
        );
        let event = |kind, turn| {
            append(
                &path,
                json!({"type":"event_msg","timestamp":"2026-11-21T23:59:01Z",
            "payload":{"type":kind,"turn_id":turn}}),
            )
        };
        event("task_started", parent_turn);
        assert!(cache.read(&path).unwrap().unwrap().child_turn.is_none());
        event("task_started", own_turn);
        event("task_complete", parent_turn);
        let open = cache.read(&path).unwrap().unwrap();
        assert!(open.main_turns.is_empty());
        assert!(!open.child_turn.unwrap().stopped);
        event("task_aborted", own_turn);
        assert!(
            cache
                .read(&path)
                .unwrap()
                .unwrap()
                .child_turn
                .unwrap()
                .stopped
        );
        event("task_started", "01912345-3000-7000-8000-000000000004");
        assert!(
            !cache
                .read(&path)
                .unwrap()
                .unwrap()
                .child_turn
                .unwrap()
                .stopped
        );
    }

    #[tokio::test]
    async fn codex_live_children_follow_parallel_descendants_and_targeted_stops() {
        let home = tempfile::tempdir().unwrap();
        let data = tempfile::tempdir().unwrap();
        let root = home.path().join(".codex/sessions");
        fs::create_dir_all(&root).unwrap();
        let config = Config {
            home_dir: home.path().into(),
            timezone: "UTC".into(),
            ..Default::default()
        };
        let mut db = Database::open(data.path()).unwrap();
        let mut cache = DiagnosticCache::default();
        let id = |n| format!("01912345-1234-7abc-8abc-abcdef12345{n}");
        let path = |n| root.join(format!("rollout-2026-11-21T23-59-00-{}.jsonl", id(n)));
        let time = |sec| format!("2026-11-21T23:59:{sec:02}Z");
        let now = chrono::DateTime::parse_from_rfc3339(&time(20))
            .unwrap()
            .timestamp_millis();
        for (n, parent, depth) in [(0, 0, 0), (1, 0, 1), (2, 0, 1), (3, 1, 2), (4, 1, 3)] {
            let source = if depth == 0 {
                json!("cli")
            } else {
                json!({"subagent":{"thread_spawn":{"parent_thread_id":id(parent),"depth":depth}}})
            };
            let turn = format!("turn-{n}");
            let out = 10 * (n + 1);
            append(
                &path(n),
                json!({"type":"session_meta","timestamp":time(0),"payload":{"id":id(n),"timestamp":time(0),"source":source,"model_provider":"openai"}}),
            );
            append(
                &path(n),
                json!({"type":"event_msg","timestamp":time(5),"payload":{"type":"task_started","turn_id":turn}}),
            );
            append(
                &path(n),
                json!({"type":"turn_context","timestamp":time(5),"payload":{"turn_id":turn,"model":"test-model"}}),
            );
            if n == 0 {
                append(
                    &path(n),
                    json!({"type":"event_msg","timestamp":time(5),"payload":{"type":"user_message","message":"Run"}}),
                );
            }
            append(
                &path(n),
                json!({"type":"token_usage_record","timestamp":time(10),"payload":{
                    "turn_id":turn,"response_id":format!("response-{n}"),
                    "usage":{"input_tokens":100,"output_tokens":out,"cached_input_tokens":0,"reasoning_output_tokens":0},
                    "turn_token_usage":{"output_tokens":out,"reasoning_output_tokens":0}
                }}),
            );
            let usage = json!({"input_tokens":100,"output_tokens":out,"cached_input_tokens":0,"reasoning_output_tokens":0});
            append(
                &path(n),
                json!({"type":"event_msg","timestamp":time(10),"payload":{"type":"token_count",
                "info":{"last_token_usage":usage,"total_token_usage":usage}}}),
            );
        }
        persist(&mut db, collect_once(&config, &mut cache).await.unwrap()).unwrap();
        let read = |db: &Database| {
            serde_json::to_value(
                report(
                    db,
                    &config,
                    &mut Default::default(),
                    Query {
                        active_only: true,
                        ..Default::default()
                    },
                    now,
                )
                .unwrap(),
            )
            .unwrap()
        };
        let sessions = read(&db);
        assert_eq!(sessions["total"], 1);
        let main = &sessions["sessions"][0];
        assert_eq!(main["id"], id(0));
        assert_eq!(main["speed"], 20.);
        assert_eq!(main["tokens"], 110);
        let observed = collect(&db, &db.connection, now).unwrap();
        assert_eq!(observed[&id(0)].speed, 18.);
        assert!(collect(&db, &db.connection, now + INACTIVE_MS)
            .unwrap()
            .is_empty());
        let old = crate::codex_subagents::Cache::default()
            .read(&path(1))
            .unwrap()
            .unwrap();
        for (n, kind) in [(1, "task_complete"), (2, "turn_aborted")] {
            append(
                &path(n),
                json!({"type":"event_msg","timestamp":time(15),"payload":{"type":kind,"turn_id":format!("turn-{n}")}}),
            );
        }
        let batch = collect_live_changes(&config, &mut cache, Some(vec![path(1), path(2)]))
            .await
            .unwrap();
        persist(&mut db, batch).unwrap();
        // A stale duplicate must not reopen the finished child, and a running
        // grandchild still belongs to the original root through its stopped parent.
        db.conversations.record(&[old]);
        assert_eq!(read(&db)["sessions"][0]["speed"], 10.);
        append(
            &path(0),
            json!({"type":"event_msg","timestamp":time(18),"payload":{"type":"turn_aborted","turn_id":"turn-0"}}),
        );
        let batch = collect_live_changes(&config, &mut cache, Some(vec![path(0)]))
            .await
            .unwrap();
        persist(&mut db, batch).unwrap();
        assert!(collect(&db, &db.connection, now).unwrap().is_empty());
    }
}

// [INPUT]: Antigravity App / CLI SQLite steps, generations and optional executor boundaries.
// [OUTPUT]: Main activity, isolated live child samples including system-started Swarm members and measured user turns.
// [POS]: Antigravity turn-analytics boundary; child trajectories never enter measured history.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use super::{live_inputs::Progress, ParseOutcome};
use crate::codex_turns::CodexTurn;
use anyhow::Result;
use rusqlite::{Connection, OpenFlags, OptionalExtension};
use std::{
    collections::{BTreeSet, HashMap},
    path::Path,
};
use tokens_core::sessions::antigravity_cli::{
    proto_count_len_fields, proto_message_field, proto_string_field, proto_timestamp_ms_field,
    proto_varint_field, read_antigravity_db_generations, AntigravityGeneration,
};

const STEP_USER_INPUT: i64 = 14;
const STEP_PLANNER_RESPONSE: i64 = 15;
const STEP_ERROR_MESSAGE: i64 = 17;
const STEP_SYSTEM_MESSAGE: i64 = 101;
const SOURCE_MODEL: u64 = 2;
const SOURCE_USER_EXPLICIT: u64 = 4;
const SOURCE_SYSTEM: u64 = 5;
const STATUS_DONE: i64 = 3;
const STATUS_ERROR: i64 = 7;

fn running(status: i64) -> bool {
    // CortexStepStatus: pending, running, generating, waiting, queued.
    matches!(status, 1 | 2 | 8 | 9 | 11)
}

struct ActiveTurn {
    session: String,
    turn_id: String,
    has_turn_uuid: bool,
    project: String,
    start_ms: i64,
    end_ms: Option<i64>,
    reopened: bool,
    invalid: bool,
    aborted: bool,
    responses: HashMap<String, (String, i64, i64)>,
    tool_calls: i64,
    tool_intervals: Vec<(i64, i64)>,
}

impl ActiveTurn {
    fn reopen(&mut self) {
        self.reopened |= self.end_ms.take().is_some();
    }

    fn finish(self, client: &str) -> Option<CodexTurn> {
        let end_ms = self.end_ms?;
        let duration_ms = end_ms.checked_sub(self.start_ms)?;
        if self.invalid
            || self.aborted
            || self.session.is_empty()
            || self.turn_id.is_empty()
            || self.start_ms < 0
            || duration_ms <= 0
            || self.responses.is_empty()
        {
            return None;
        }
        let models: BTreeSet<&str> = self
            .responses
            .values()
            .map(|(model, _, _)| model.as_str())
            .collect();
        if models.len() != 1 {
            return None;
        }
        let model = (*models.iter().next()?).to_string();
        if model.is_empty() || model == "unknown" {
            return None;
        }
        let generated_tokens = self
            .responses
            .values()
            .try_fold(0i64, |acc, (_, out, _)| acc.checked_add(*out))?;
        let reasoning_tokens = self
            .responses
            .values()
            .try_fold(0i64, |acc, (_, _, r)| acc.checked_add(*r))?;
        if reasoning_tokens < 0 || reasoning_tokens > generated_tokens {
            return None;
        }
        let tool_wait_ms = if self.tool_calls == 0 {
            Some(0)
        } else if self.tool_intervals.is_empty() {
            None
        } else {
            Some(merged_interval_ms(&self.tool_intervals, self.start_ms, end_ms).min(duration_ms))
        };
        let turn = CodexTurn {
            id: serde_json::to_string(&(client, &self.session, &self.turn_id)).ok()?,
            client: client.into(),
            duration_estimated: true,
            session_id: self.session,
            turn_id: self.turn_id,
            project: self.project,
            model,
            effort: None,
            inference_speed: None,
            start_ms: self.start_ms,
            end_ms,
            duration_ms,
            ttft_ms: None,
            generated_tokens,
            reasoning_tokens: Some(reasoning_tokens),
            requests: Some(self.responses.len() as i64),
            tool_calls: Some(self.tool_calls),
            tool_wait_ms,
        };
        turn.validate().ok()?;
        Some(turn)
    }
}

fn merged_interval_ms(intervals: &[(i64, i64)], start_ms: i64, end_ms: i64) -> i64 {
    let mut clipped: Vec<(i64, i64)> = intervals
        .iter()
        .filter_map(|&(a, b)| {
            let a = a.max(start_ms);
            let b = b.min(end_ms);
            (b > a).then_some((a, b))
        })
        .collect();
    clipped.sort_unstable();
    let mut total = 0i64;
    let mut current: Option<(i64, i64)> = None;
    for (a, b) in clipped {
        match current {
            Some((ca, cb)) if a <= cb => current = Some((ca, cb.max(b))),
            Some((ca, cb)) => {
                total = total.saturating_add(cb - ca);
                current = Some((a, b));
            }
            None => current = Some((a, b)),
        }
    }
    if let Some((ca, cb)) = current {
        total = total.saturating_add(cb - ca);
    }
    total
}

fn record_turn(result: &mut ParseOutcome, turn: ActiveTurn, client: &str) {
    let id = serde_json::to_string(&(client, &turn.session, &turn.turn_id)).expect("turn id");
    let should_invalidate =
        turn.reopened || (!turn.invalid && !turn.session.is_empty() && !turn.turn_id.is_empty());
    if let Some(finished) = turn.finish(client) {
        result.invalidated_ids.retain(|old| old != &id);
        result.turns.retain(|existing| existing.id != id);
        result.turns.push(finished);
    } else if should_invalidate {
        result.turns.retain(|existing| existing.id != id);
        result.invalidated_ids.push(id);
    }
}

fn table_exists(conn: &Connection, name: &str) -> Result<bool> {
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1)",
        [name],
        |row| row.get(0),
    )?)
}

fn is_subagent_conversation(conn: &Connection) -> Result<bool> {
    if !table_exists(conn, "parent_references")? {
        return Ok(false);
    }
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM parent_references)",
        [],
        |row| row.get(0),
    )?)
}

// An executor can finish on a tool or system step, without a final text reply.
// Its last recorded step is local to that execution. Later steps supersede it.
fn executor_finished_at(conn: &Connection, idx: i64) -> Result<bool> {
    if !table_exists(conn, "executor_metadata")? {
        return Ok(false);
    }
    let last: Option<Vec<u8>> = conn
        .query_row(
            "SELECT data FROM executor_metadata ORDER BY idx DESC LIMIT 1",
            [],
            |r| r.get(0),
        )
        .optional()?
        .flatten();
    Ok(last
        .as_deref()
        .and_then(|b| proto_varint_field(b, 3))
        .is_some_and(|end| i64::try_from(end) == Ok(idx)))
}

pub(super) fn parse(path: &Path, client: &str) -> Result<ParseOutcome> {
    if path.extension().and_then(|s| s.to_str()) != Some("db") {
        return Ok(ParseOutcome::default());
    }
    let conn = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    conn.execute_batch("BEGIN;")?;
    if !table_exists(&conn, "steps")? || !table_exists(&conn, "gen_metadata")? {
        return Ok(ParseOutcome::default());
    }

    let child = is_subagent_conversation(&conn)?;
    let db_gens = read_antigravity_db_generations(&conn, path)?;
    let measure_history = !child && !db_gens.generations.is_empty();

    let mut by_response_id: HashMap<&str, &AntigravityGeneration> = HashMap::new();
    let mut by_gen_idx: HashMap<i64, &AntigravityGeneration> = HashMap::new();
    for gen in &db_gens.generations {
        if let Some(rid) = gen.response_id.as_deref() {
            by_response_id.insert(rid, gen);
        }
        if let Some(idx) = gen.gen_idx {
            by_gen_idx.insert(idx, gen);
        }
    }

    let project = db_gens.workspace_label.unwrap_or_default();
    let mut stmt = conn
        .prepare("SELECT idx, step_type, status, metadata, step_payload FROM steps ORDER BY idx")?;
    let mut rows = stmt.query([])?;
    let mut result = ParseOutcome::default();
    let mut active: Option<ActiveTurn> = None;
    let mut progress: Option<Progress> = None;
    let mut tail = None;

    while let Some(row) = rows.next()? {
        let idx: i64 = row.get(0)?;
        let step_type: i64 = row.get(1)?;
        let status: i64 = row.get(2)?;
        tail = Some((idx, status));
        let metadata: Option<Vec<u8>> = row.get(3)?;
        let payload: Option<Vec<u8>> = row.get(4)?;
        let meta = metadata.as_deref().unwrap_or(&[]);

        let source = proto_varint_field(meta, 3);
        let created_ms = proto_timestamp_ms_field(meta, 1);
        let step_turn_uuid = proto_string_field(meta, 12).filter(|s| !s.trim().is_empty());

        if step_type == STEP_USER_INPUT && source == Some(SOURCE_USER_EXPLICIT) {
            if let Some(prev) = active.take().filter(|_| measure_history) {
                record_turn(&mut result, prev, client);
            }
            progress = None;
            if let Some(start_ms) = created_ms.filter(|&ms| ms >= 0) {
                let (turn_id, has_turn_uuid) = match step_turn_uuid {
                    Some(uuid) => (uuid.to_string(), true),
                    None => (format!("step-{idx}"), false),
                };
                progress = Progress::start(&db_gens.session_id, &turn_id, Some(start_ms));
                if let Some(live) = &mut progress {
                    live.event.active = status == STATUS_DONE || running(status);
                }
                active = Some(ActiveTurn {
                    session: db_gens.session_id.clone(),
                    turn_id,
                    has_turn_uuid,
                    project: project.clone(),
                    start_ms,
                    end_ms: None,
                    reopened: false,
                    invalid: false,
                    aborted: false,
                    responses: HashMap::new(),
                    tool_calls: 0,
                    tool_intervals: Vec::new(),
                });
            }
            continue;
        }

        let gen_idx = proto_message_field(meta, 20)
            .and_then(|m| proto_varint_field(m, 3))
            .and_then(|v| i64::try_from(v).ok());
        // Swarm members start on system messages without a user prompt or
        // parent_references. Their first generation index (zero) can be absent.
        // Keep these candidates separate until an indexed spawn confirms ownership.
        // Main-thread resumptions still require a generation reference.
        if step_type == STEP_SYSTEM_MESSAGE {
            let (Some(id), Some(at)) = (step_turn_uuid, created_ms) else {
                continue;
            };
            if source != Some(SOURCE_SYSTEM) || (active.is_some() && gen_idx.is_none()) {
                continue;
            }
            if progress.is_none() && active.is_none() && (running(status) || status == STATUS_DONE)
            {
                progress = Progress::start(&db_gens.session_id, id, Some(at));
            }
            let Some(live) = progress.as_mut().filter(|p| at >= p.event.start_ms) else {
                continue;
            };
            if !running(status) && status != STATUS_DONE {
                if live.event.turn_id == id {
                    live.touch(Some(at));
                    live.event.active = false;
                }
            } else if live.event.turn_id == id && live.event.active {
                live.touch(Some(at));
            } else {
                progress = Progress::start(&db_gens.session_id, id, Some(at));
            }
            continue;
        }
        // Live activity follows the executor. Measured turns remain scoped to
        // the user's original UUID, even when the executor keeps working.
        let mut step_progress = progress.as_mut().filter(|p| {
            active.as_ref().is_some_and(|user_turn| {
                !user_turn.has_turn_uuid && p.event.turn_id == user_turn.turn_id
            }) || step_turn_uuid.is_none_or(|id| id == p.event.turn_id)
        });
        let turn = active.as_mut().filter(|user_turn| {
            !user_turn.has_turn_uuid || step_turn_uuid.is_none_or(|id| id == user_turn.turn_id)
        });
        if turn.is_none() && step_progress.is_none() {
            continue;
        }
        let reported =
            proto_timestamp_ms_field(meta, 8).or_else(|| proto_timestamp_ms_field(meta, 7));
        if let Some(live) = &mut step_progress {
            live.touch(reported.or(created_ms));
            if step_type == STEP_ERROR_MESSAGE || matches!(status, 4 | 5 | 6 | 12) {
                live.event.active = false;
            }
        }

        match step_type {
            STEP_PLANNER_RESPONSE => {
                let p20 = payload
                    .as_deref()
                    .and_then(|buf| proto_message_field(buf, 20));
                let tool_count = p20.map(|buf| proto_count_len_fields(buf, 7)).unwrap_or(0);
                // A final reply can arrive before the matching usage blob. Its
                // terminal state must not depend on successful token accounting.
                if let Some(live) = &mut step_progress {
                    live.event.active =
                        running(status) || (status == STATUS_DONE && tool_count > 0);
                }
                if status != STATUS_DONE {
                    if let Some(turn) = turn {
                        turn.reopen();
                        turn.aborted = true;
                    }
                    continue;
                }
                let resp_id = proto_message_field(meta, 9)
                    .and_then(|m| proto_string_field(m, 11))
                    .map(str::trim)
                    .filter(|s| !s.is_empty());
                let Some(gen) = resp_id
                    .and_then(|id| by_response_id.get(id).copied())
                    .or_else(|| gen_idx.and_then(|g| by_gen_idx.get(&g).copied()))
                else {
                    if let Some(live) = &mut step_progress {
                        live.missing_output();
                    }
                    if let Some(turn) = turn {
                        turn.invalid = true;
                    }
                    continue;
                };

                let response_key = resp_id
                    .map(str::to_owned)
                    .or_else(|| gen_idx.map(|g| format!("gen-{g}")))
                    .unwrap_or_else(|| format!("step-{idx}"));
                if let Some(live) = &mut step_progress {
                    live.model(Some(&gen.model_id));
                    live.report(&response_key, Some(gen.output_tokens), reported);
                }
                let Some(turn) = turn else { continue };
                let value = (
                    gen.model_id.clone(),
                    gen.output_tokens,
                    gen.reasoning_tokens,
                );
                if let Some(old) = turn.responses.get(&response_key) {
                    if old != &value {
                        turn.invalid = true;
                        continue;
                    }
                } else {
                    turn.reopen();
                    turn.responses.insert(response_key, value);
                }

                let has_response_text = p20.is_some_and(|buf| {
                    proto_message_field(buf, 1).is_some_and(|text| !text.is_empty())
                        || proto_message_field(buf, 8).is_some_and(|text| !text.is_empty())
                });
                turn.tool_calls = turn.tool_calls.saturating_add(tool_count as i64);

                if tool_count == 0 && has_response_text {
                    turn.end_ms = reported.or(created_ms);
                } else {
                    turn.reopen();
                }
            }
            STEP_ERROR_MESSAGE => {
                if let Some(turn) = turn {
                    turn.reopen();
                    turn.aborted = true;
                }
            }
            _ if source == Some(SOURCE_MODEL) => {
                let Some(turn) = turn else { continue };
                // Synchronous completed/errored tool steps record exact execution
                // spans in metadata.#7..#8. Canceled tasks are excluded.
                if matches!(status, STATUS_DONE | STATUS_ERROR) {
                    let t_start = proto_timestamp_ms_field(meta, 7).or(created_ms);
                    let t_end = proto_timestamp_ms_field(meta, 8);
                    if let (Some(a), Some(b)) = (t_start, t_end) {
                        if b > a {
                            turn.tool_intervals.push((a, b));
                        }
                    }
                }
            }
            _ => {}
        }
    }

    if let (Some(mut live), Some((idx, status))) = (progress, tail) {
        if live.event.active && status == STATUS_DONE && executor_finished_at(&conn, idx)? {
            live.event.active = false;
        }
        if child || active.is_none() {
            // parent_references contains trajectory IDs, not a reliable parent
            // conversation ID. Resolve the transcript edge in the committed ledger.
            result.observe_child("", &db_gens.session_id, live.event);
        } else {
            live.publish(&mut result);
        }
    }
    if let Some(last) = active.filter(|_| measure_history) {
        record_turn(&mut result, last, client);
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    // Minimal protobuf fields for the SQLite step and generation fixtures.
    fn field(tag: u8, payload: &[u8]) -> Vec<u8> {
        let key = tag * 8 + 2;
        let mut value = vec![key];
        if key >= 128 {
            value.push(1);
        }
        value.push(payload.len() as u8);
        value.extend_from_slice(payload);
        value
    }

    #[test]
    fn automatic_continuations_keep_the_main_conversation_live_without_extra_user_turns() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("main.db");
        let db = Connection::open(&path).unwrap();
        db.execute_batch(
            "CREATE TABLE steps(idx INTEGER PRIMARY KEY, step_type, status, metadata, step_payload);
             CREATE TABLE executor_metadata(idx INTEGER PRIMARY KEY, data BLOB);
             CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);"
        ).unwrap();
        let step =
            |idx: u8, kind: i64, source: u8, id: &[u8], generation: Option<u8>, tools: bool| {
                let mut meta = [field(1, &[8, idx]), vec![24, source], field(12, id)].concat();
                if let Some(gen) = generation {
                    meta.extend(field(20, &[24, gen]));
                }
                let mut payload = Vec::new();
                if kind == STEP_PLANNER_RESPONSE {
                    meta.extend(field(8, &[8, idx + 1]));
                    payload = field(20, &field(if tools { 7 } else { 1 }, b"entry"));
                    let usage = vec![24, 16, 72, 10, 80, 6];
                    let row = field(1, &[field(4, &usage), field(19, b"model")].concat());
                    db.execute(
                        "INSERT INTO gen_metadata VALUES (?1,?2)",
                        rusqlite::params![generation.unwrap(), row],
                    )
                    .unwrap();
                }
                db.execute(
                    "INSERT INTO steps VALUES (?1,?2,3,?3,?4)",
                    rusqlite::params![idx, kind, meta, payload],
                )
                .unwrap();
            };
        let read = || {
            let app = parse(&path, "antigravity").unwrap();
            let cli = parse(&path, "antigravity-cli").unwrap();
            assert_eq!(app.activity, cli.activity);
            assert_eq!(app.turns.len(), 1);
            assert_eq!(app.turns[0].generated_tokens, 16);
            app.activity["main"].clone()
        };
        step(1, 101, 5, b"background", Some(0), false);
        assert!(parse(&path, "antigravity").unwrap().activity.is_empty());
        step(2, 14, 4, b"user", None, false);
        step(3, 15, 2, b"user", Some(1), false);
        assert!(!read().active);
        step(4, 101, 5, b"notice", None, false);
        assert!(!read().active);
        step(5, 101, 5, b"auto", Some(2), false);
        assert!(read().active);
        assert_eq!(read().sample, None);
        step(6, 15, 2, b"auto", Some(2), true);
        step(7, 132, 2, b"auto", None, false);
        assert_eq!(read().sample, Some((16, 7000)));
        step(8, 15, 2, b"auto", Some(3), false);
        assert!(!read().active);
        // A second execution can reuse the UUID and reset the speed clock.
        step(9, 101, 5, b"auto", Some(4), false);
        assert!(read().active);
        assert_eq!(read().start_ms, 9000);
        step(10, 15, 2, b"auto", Some(4), true);
        assert_eq!(read().sample, Some((16, 11000)));
        step(11, 132, 2, b"auto", None, false);
        db.execute("INSERT INTO executor_metadata VALUES (1,?1)", [[24u8, 11]])
            .unwrap();
        assert!(!read().active);
        step(12, 101, 5, b"next", Some(5), false);
        assert!(read().active);
        step(13, 17, 2, b"next", None, false);
        assert!(!read().active);
    }

    #[test]
    fn swarm_system_wakeup_yields_only_child_rates_until_executor_stops() -> Result<()> {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("worker.db");
        let db = Connection::open(&path).unwrap();
        db.execute_batch(
            "CREATE TABLE steps(idx INTEGER PRIMARY KEY,step_type,status,metadata,step_payload);
            CREATE TABLE executor_metadata(idx INTEGER PRIMARY KEY,data BLOB);
            CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY,data BLOB);
            CREATE TABLE parent_references(idx INTEGER PRIMARY KEY);",
        )?;
        let wake = [field(1, &[8, 1]), vec![24, 5], field(12, b"w")].concat();
        db.execute("INSERT INTO steps VALUES(0,101,3,?1,NULL)", [wake])?;
        let planner = [
            field(1, &[8, 2]),
            field(8, &[8, 3]),
            field(9, &field(11, b"r")),
            field(12, b"w"),
        ]
        .concat();
        db.execute(
            "INSERT INTO steps VALUES(1,15,3,?1,?2)",
            [planner, field(20, &field(7, b"tool"))],
        )?;
        let usage = [vec![24, 16, 72, 10, 80, 6], field(11, b"r")].concat();
        let generation = field(1, &[field(4, &usage), field(19, b"model")].concat());
        db.execute("INSERT INTO gen_metadata VALUES(0,?1)", [generation])?;
        for client in ["antigravity", "antigravity-cli"] {
            let result = parse(&path, client)?;
            assert!(
                result.activity.is_empty()
                    && result.turns.is_empty()
                    && result.invalidated_ids.is_empty()
            );
            let child = &result.children[&(String::new(), "worker".into())];
            assert!(child.active);
            assert_eq!(child.sample, Some((16, 3000)));
        }
        db.execute("INSERT INTO executor_metadata VALUES(0,?1)", [[24u8, 1]])?;
        assert!(!parse(&path, "antigravity")?.children[&(String::new(), "worker".into())].active);
        Ok(())
    }

    #[test]
    fn app_and_cli_share_user_tool_and_terminal_states_without_children() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("main.db");
        let db = Connection::open(&path).unwrap();
        db.execute_batch(
            "CREATE TABLE steps(idx INTEGER PRIMARY KEY, step_type, status, metadata, step_payload);
             CREATE TABLE parent_references(idx INTEGER PRIMARY KEY);
             CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);"
        ).unwrap();
        let user = [field(1, &[8, 1]), vec![24, 4], field(12, b"t")].concat();
        db.execute("INSERT INTO steps VALUES (1,14,3,?1,NULL)", [user])
            .unwrap();
        let read = || {
            let a = parse(&path, "antigravity").unwrap();
            let b = parse(&path, "antigravity-cli").unwrap();
            assert_eq!(a.activity, b.activity);
            a.activity["main"].clone()
        };
        assert!(read().active);
        assert_eq!(read().sample, None);
        let planner = [
            field(1, &[8, 2]),
            field(8, &[8, 3]),
            field(9, &field(11, b"r")),
            field(12, b"t"),
        ]
        .concat();
        db.execute("INSERT INTO steps VALUES (2,15,8,?1,NULL)", [&planner])
            .unwrap();
        assert!(read().active);
        let usage = [vec![24, 16, 72, 10, 80, 6], field(11, b"r")].concat();
        let generation = field(1, &[field(4, &usage), field(19, b"model")].concat());
        db.execute("INSERT INTO gen_metadata VALUES (0,?1)", [generation])
            .unwrap();
        db.execute(
            "UPDATE steps SET status=3,step_payload=?1 WHERE idx=2",
            [field(20, &field(7, b"tool"))],
        )
        .unwrap();
        assert_eq!(read().sample, Some((16, 3000)));
        db.execute("INSERT INTO parent_references VALUES (1)", [])
            .unwrap();
        for client in ["antigravity", "antigravity-cli"] {
            let result = parse(&path, client).unwrap();
            assert!(result.activity.is_empty());
            assert!(result.turns.is_empty() && result.invalidated_ids.is_empty());
            let live = &result.children[&(String::new(), "main".into())];
            assert!(live.active);
            assert_eq!(live.sample, Some((16, 3000)));
        }
        db.execute("DELETE FROM parent_references", []).unwrap();
        db.execute(
            "INSERT INTO steps VALUES (3,132,3,?1,NULL)",
            [field(8, &[8, 4])],
        )
        .unwrap();
        assert_eq!(read().last_ms, 4000);
        assert_eq!(read().sample, Some((16, 3000)));
        for status in [6, 7, 12] {
            db.execute("UPDATE steps SET status=?1 WHERE idx=2", [status])
                .unwrap();
            assert!(!read().active);
        }
        db.execute(
            "UPDATE steps SET status=3,step_payload=?1 WHERE idx=2",
            [field(20, &field(1, b"done"))],
        )
        .unwrap();
        assert!(!read().active);
        db.execute("DELETE FROM gen_metadata", []).unwrap();
        assert!(!read().active);
        db.execute("INSERT INTO parent_references VALUES (1)", [])
            .unwrap();
        for client in ["antigravity", "antigravity-cli"] {
            let result = parse(&path, client).unwrap();
            assert!(result.activity.is_empty());
            assert!(!result.children[&(String::new(), "main".into())].active);
        }
    }
}

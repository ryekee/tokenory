// [INPUT]: Metadata, user input and attributed resumptions from plain and compressed Codex rollouts.
// [OUTPUT]: Owned threads, spawn evidence, user turns and separately flagged live continuations and child progress.
// [POS]: Log decoding boundary. User messages are read only to recognize legacy input and are never retained.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use anyhow::Result;
use serde_json::Value;
use std::{
    collections::{BTreeMap, HashMap},
    fs::{self, Metadata},
    io::BufRead,
    path::{Path, PathBuf},
    time::SystemTime,
};
use tokens_core::sessions::codex::{read_rollout, rollout_stem, thread_id_from_rollout_path};

#[derive(Clone)]
pub(crate) struct ThreadActivity {
    pub(crate) id: String,
    pub(crate) ledger_session_id: String,
    pub(crate) started_ms: i64,
    pub(crate) provider: Option<String>,
    pub(crate) kind: ThreadKind,
    pub(crate) main_turns: Vec<MainTurn>,
    pub(crate) child_turn: Option<ChildTurn>,
}

#[derive(Clone)]
pub(crate) struct ChildTurn {
    pub(crate) id: String,
    pub(crate) started_ms: i64,
    pub(crate) last_ms: i64,
    pub(crate) stopped: bool,
}

#[derive(Clone)]
pub(crate) enum ThreadKind {
    Main,
    Spawned {
        parent_id: String,
        depth: u32,
        name: Option<String>,
    },
}

#[derive(Clone)]
pub(crate) struct MainTurn {
    pub(crate) id: String,
    pub(crate) continuation: bool,
    pub(crate) started_ms: i64,
    pub(crate) model: Option<String>,
    pub(crate) mixed_models: bool,
    pub(crate) last_ms: i64,
    pub(crate) outcome: Option<&'static str>,
}

#[derive(Default)]
pub(crate) struct Cache {
    files: HashMap<PathBuf, CachedActivity>,
}

struct CachedActivity {
    size: u64,
    modified: SystemTime,
    activity: Option<ThreadActivity>,
}

impl Cache {
    pub(crate) fn read(&mut self, path: &Path) -> Result<Option<ThreadActivity>> {
        let before = fs::metadata(path)?;
        if let Some(entry) = self.files.get(path) {
            if entry.matches(&before)? {
                return Ok(entry.activity.clone());
            }
        }
        let activity = read_rollout(path, |reader| parse(path, reader))?;
        let entry = CachedActivity {
            size: before.len(),
            modified: before.modified()?,
            activity: activity.clone(),
        };
        if entry.matches(&fs::metadata(path)?)? {
            self.files.insert(path.to_owned(), entry);
        }
        Ok(activity)
    }
}

impl CachedActivity {
    fn matches(&self, metadata: &Metadata) -> Result<bool> {
        Ok(self.size == metadata.len() && self.modified == metadata.modified()?)
    }
}

struct PendingTurn {
    started_ms: i64,
    user_input: bool,
    continuation: bool,
    last_ms: i64,
    outcome: Option<&'static str>,
    model: Option<String>,
    mixed_models: bool,
}

fn format_spawn_name(spawn: &Value, meta: &Value) -> Option<String> {
    let nickname = nonempty(&spawn["agent_nickname"])
        .or_else(|| nonempty(&meta["agent_nickname"]))
        .map(str::trim);
    let role = nonempty(&spawn["agent_role"])
        .or_else(|| nonempty(&meta["agent_role"]))
        .map(capitalize_first);
    let path_label = nonempty(&spawn["agent_path"])
        .or_else(|| nonempty(&meta["agent_path"]))
        .and_then(|raw| raw.rsplit('/').find(|segment| !segment.trim().is_empty()))
        .map(|segment| segment.replace('_', " ").trim().to_owned())
        .filter(|label| !label.is_empty());

    let head = match (role.as_deref(), nickname) {
        (Some(role), Some(nick)) => Some(format!("{role}: {nick}")),
        (None, Some(nick)) => Some(nick.to_owned()),
        (Some(role), None) => Some(role.to_owned()),
        (None, None) => None,
    };
    let combined = match (head, path_label) {
        (Some(head), Some(label)) => format!("{head} - {label}"),
        (Some(head), None) => head,
        (None, Some(label)) => label,
        (None, None) => return None,
    };
    Some(combined.chars().take(120).collect())
}

fn capitalize_first(text: &str) -> String {
    let trimmed = text.trim();
    let mut chars = trimmed.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
        None => String::new(),
    }
}

fn nonempty(value: &Value) -> Option<&str> {
    value.as_str().filter(|text| !text.trim().is_empty())
}

fn timestamp(value: &Value) -> Option<i64> {
    chrono::DateTime::parse_from_rfc3339(value.as_str()?)
        .ok()
        .map(|date| date.timestamp_millis())
        .filter(|ms| *ms > 0)
}

fn own_metadata(row: &Value, alias: &str) -> Option<ThreadActivity> {
    let meta = &row["payload"];
    let id = nonempty(&meta["id"])?;
    let origin = nonempty(&meta["originator"]);
    if origin.is_some_and(|value| value.trim().eq_ignore_ascii_case("openclaw")) {
        return None;
    }
    let source = &meta["source"];
    let thread_source = nonempty(&meta["thread_source"]);
    let kind = if let Some(spawn) = source.get("subagent").and_then(|s| s.get("thread_spawn")) {
        let parent_id = nonempty(&spawn["parent_thread_id"])?;
        let depth = u32::try_from(spawn["depth"].as_u64()?).ok()?;
        if depth == 0 || parent_id == id || !matches!(thread_source, None | Some("subagent")) {
            return None;
        }
        ThreadKind::Spawned {
            parent_id: parent_id.to_owned(),
            depth,
            name: format_spawn_name(spawn, meta),
        }
    } else if matches!(thread_source, None | Some("user"))
        && matches!(
            source.as_str(),
            Some("cli" | "vscode" | "desktop" | "chat" | "interactive" | "exec")
        )
    {
        ThreadKind::Main
    } else {
        return None;
    };
    Some(ThreadActivity {
        id: id.to_owned(),
        ledger_session_id: alias.to_owned(),
        started_ms: timestamp(&meta["timestamp"]).or_else(|| timestamp(&row["timestamp"]))?,
        provider: nonempty(&meta["model_provider"]).map(str::to_owned),
        kind,
        main_turns: Vec::new(),
        child_turn: None,
    })
}

fn uuid_v7_timestamp_ms(id: &str) -> Option<i64> {
    if id.len() != 36 || id.as_bytes()[14] != b'7' {
        return None;
    }
    let first = i64::from_str_radix(id.get(..8)?, 16).ok()?;
    let second = i64::from_str_radix(id.get(9..13)?, 16).ok()?;
    Some(first * 65536 + second)
}

fn main_turn_belongs_to_owner(
    owner: &ThreadActivity,
    id: &str,
    started_ms: i64,
    copied_history: bool,
) -> bool {
    started_ms >= owner.started_ms
        && (!copied_history
            || uuid_v7_timestamp_ms(id)
                .zip(uuid_v7_timestamp_ms(&owner.id))
                .is_some_and(|(turn_ms, owner_ms)| turn_ms > owner_ms))
}

pub(crate) fn legacy_human_input(payload: &Value) -> bool {
    nonempty(&payload["message"]).is_some_and(|message| {
        // Codex has also emitted these injected blocks as legacy user events.
        ![
            "<environment_context>",
            "<system-reminder>",
            "<user_instructions>",
            "<subagent_notification>",
        ]
        .iter()
        .any(|prefix| message.trim_start().starts_with(prefix))
    })
}

pub(crate) fn human_input_turn(payload: &Value) -> Option<&str> {
    let metadata = &payload["internal_chat_message_metadata_passthrough"];
    let kinds = metadata["content_item_kinds"].as_array()?;
    nonempty(&metadata["turn_id"]).filter(|_| {
        kinds
            .iter()
            .any(|kind| matches!(kind.as_str(), Some("user.text" | "user.image")))
    })
}

// A recovered task emits another task_started, often with a different ID
// and no user message. Accept only explicit triggers in an owned main thread.
pub(crate) fn resumes_main_task(
    payload: &Value,
    id: &str,
    has_user: impl FnOnce() -> bool,
    owned: impl Fn(&str) -> bool,
) -> bool {
    let attribution = &payload["turn_attribution"];
    if nonempty(&attribution["turn_id"]) != Some(id) {
        return false;
    }
    let parent = nonempty(&attribution["parent_turn_id"]);
    match attribution["turn_trigger"].as_str() {
        Some("goal") => {
            parent.is_some_and(&owned) && nonempty(&attribution["root_turn_id"]).is_some_and(owned)
        }
        Some("app_update_resume" | "daemon_recovery" | "resume_interrupted_task") => {
            parent.is_none() && has_user()
        }
        // A message from another thread has an external parent. Its receiving
        // thread must already be a conversation with the user.
        Some("app_tool_send_message") => parent.is_some() && has_user(),
        _ => false,
    }
}

fn parse(path: &Path, mut reader: impl BufRead) -> Result<Option<ThreadActivity>> {
    let Some(alias) = rollout_stem(path) else {
        return Ok(None);
    };
    let expected_id = thread_id_from_rollout_path(path);
    let mut owner = None::<ThreadActivity>;
    let mut copied_history = false;
    let mut active = None::<String>;
    let mut turns = BTreeMap::<String, PendingTurn>::new();
    let mut line = String::new();

    loop {
        line.clear();
        if reader.read_line(&mut line)? == 0 {
            break;
        }
        if line.trim().is_empty() {
            continue;
        }
        let metadata_row = line.contains(r#""session_meta""#);
        if owner.is_none() && expected_id.is_none() && !metadata_row {
            // For renamed logs only the first record can establish ownership.
            return Ok(None);
        }
        // Forks replay their parent transcript, often including large tool outputs.
        // Before an owned child start only boundary rows can affect child activity.
        if owner.as_ref().is_some_and(|thread| {
            matches!(thread.kind, ThreadKind::Spawned { .. })
                && thread.child_turn.as_ref().is_none_or(|t| t.stopped)
        }) && !metadata_row
            && !line.contains(r#""task_started""#)
        {
            continue;
        }
        if !metadata_row {
            let turn_row = [
                r#""turn_context""#,
                r#""task_started""#,
                r#""task_complete""#,
                r#""turn_aborted""#,
                r#""task_aborted""#,
                r#""user_message""#,
                r#""token_count""#,
                r#""token_usage_record""#,
                r#""function_call""#,
                r#""custom_tool_call""#,
                r#""function_call_output""#,
                r#""custom_tool_call_output""#,
            ]
            .iter()
            .any(|marker| line.contains(marker));
            let input_row = line.contains(r#""content_item_kinds""#) && line.contains(r#""user""#);
            if owner.is_none() || (!turn_row && !input_row) {
                continue;
            }
        }
        let Ok(row) = serde_json::from_str::<Value>(&line) else {
            continue;
        };
        let payload = &row["payload"];
        let kind = row["type"].as_str().unwrap_or_default();
        let event = payload["type"].as_str().unwrap_or_default();
        if kind == "session_meta" {
            let id = nonempty(&payload["id"]);
            if let Some(current_owner) = &owner {
                if id != Some(current_owner.id.as_str()) {
                    if expected_id.is_none() {
                        return Ok(None);
                    }
                    copied_history = true;
                    active = None;
                    turns.retain(|id, turn| {
                        main_turn_belongs_to_owner(current_owner, id, turn.started_ms, true)
                    });
                }
                continue;
            }
            if expected_id
                .as_deref()
                .is_some_and(|expected| Some(expected) != id)
            {
                continue;
            }
            let Some(activity) = own_metadata(&row, alias) else {
                return Ok(None);
            };
            copied_history = nonempty(&payload["forked_from_id"]).is_some();
            owner = Some(activity);
            continue;
        }
        let Some(current_owner) = &mut owner else {
            continue;
        };
        let explicit_turn = nonempty(&payload["turn_id"]);
        // Child turns need no user input. Keep only the newest owned boundary,
        // never letting forked parent events or child work enter main_turns.
        if matches!(current_owner.kind, ThreadKind::Spawned { .. }) {
            if kind == "event_msg" && event == "task_started" {
                if let (Some(id), Some(ms)) = (explicit_turn, timestamp(&row["timestamp"])) {
                    if main_turn_belongs_to_owner(current_owner, id, ms, copied_history)
                        && current_owner
                            .child_turn
                            .as_ref()
                            .is_none_or(|t| t.id != id && ms >= t.started_ms)
                    {
                        current_owner.child_turn = Some(ChildTurn {
                            id: id.to_owned(),
                            started_ms: ms,
                            last_ms: ms,
                            stopped: false,
                        });
                    }
                }
            } else if let Some(turn) = current_owner.child_turn.as_mut() {
                if !turn.stopped && explicit_turn.is_none_or(|id| id == turn.id) {
                    if let Some(ms) = timestamp(&row["timestamp"]) {
                        turn.last_ms = turn.last_ms.max(ms);
                    }
                    turn.stopped = kind == "event_msg"
                        && matches!(event, "task_complete" | "turn_aborted" | "task_aborted");
                }
            }
            continue;
        }
        if let Some(turn) = explicit_turn
            .or(active.as_deref())
            .and_then(|id| turns.get_mut(id))
        {
            if turn.outcome.is_none() {
                if let Some(ms) = timestamp(&row["timestamp"]) {
                    turn.last_ms = turn.last_ms.max(ms);
                }
                if kind == "event_msg" {
                    turn.outcome = match event {
                        "task_complete" => Some("completed"),
                        "turn_aborted" | "task_aborted" => Some("aborted"),
                        _ => None,
                    };
                }
            }
        }
        match (kind, event) {
            ("event_msg", "task_started") => {
                active = None;
                if let (Some(id), Some(started_ms)) = (explicit_turn, timestamp(&row["timestamp"]))
                {
                    let continuation = resumes_main_task(
                        payload,
                        id,
                        || {
                            turns
                                .values()
                                .any(|t| t.user_input && t.started_ms < started_ms)
                        },
                        |key| {
                            turns.get(key).is_some_and(|t| {
                                (t.user_input || t.continuation) && t.started_ms < started_ms
                            })
                        },
                    );
                    if (continuation
                        || nonempty(&payload["turn_attribution"]["parent_turn_id"]).is_none())
                        && main_turn_belongs_to_owner(current_owner, id, started_ms, copied_history)
                    {
                        // Keep the earliest start and evidence already seen for this ID.
                        let turn = turns.entry(id.to_owned()).or_insert(PendingTurn {
                            started_ms,
                            user_input: false,
                            continuation,
                            last_ms: started_ms,
                            outcome: None,
                            model: None,
                            mixed_models: false,
                        });
                        turn.started_ms = turn.started_ms.min(started_ms);
                        active = Some(id.to_owned());
                    }
                }
            }
            ("event_msg", "task_complete" | "turn_aborted" | "task_aborted") => {
                if explicit_turn.is_none() || explicit_turn == active.as_deref() {
                    active = None;
                }
            }
            ("turn_context", _) => {
                if let Some(turn) = explicit_turn
                    .or(active.as_deref())
                    .and_then(|id| turns.get_mut(id))
                {
                    if let Some(model) = nonempty(&payload["model"]) {
                        turn.mixed_models |= turn.model.as_deref().is_some_and(|old| old != model);
                        turn.model = Some(model.to_owned());
                    }
                }
            }
            ("event_msg", "user_message") if legacy_human_input(payload) => {
                if let Some(turn) = explicit_turn
                    .or(active.as_deref())
                    .and_then(|id| turns.get_mut(id))
                {
                    if timestamp(&row["timestamp"]).is_some_and(|ms| ms >= turn.started_ms) {
                        turn.user_input = true;
                    }
                }
            }
            ("response_item", "message") if payload["role"] == "user" => {
                if let Some(turn) = human_input_turn(payload).and_then(|id| turns.get_mut(id)) {
                    if timestamp(&row["timestamp"]).is_some_and(|ms| ms >= turn.started_ms) {
                        turn.user_input = true;
                    }
                }
            }
            _ => {}
        }
    }
    if let Some(activity) = &mut owner {
        activity.main_turns = turns
            .into_iter()
            .filter(|(_, turn)| turn.user_input || turn.continuation)
            .map(|(id, turn)| MainTurn {
                continuation: turn.continuation,
                started_ms: turn.started_ms,
                model: turn.model.filter(|_| !turn.mixed_models),
                mixed_models: turn.mixed_models,
                last_ms: turn.last_ms,
                outcome: turn
                    .outcome
                    .or_else(|| (active.as_ref() != Some(&id)).then_some("unknown")),
                id,
            })
            .collect();
    }
    Ok(owner)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn from_rows(path: &str, rows: &[Value]) -> Option<ThreadActivity> {
        let jsonl = rows
            .iter()
            .map(Value::to_string)
            .collect::<Vec<_>>()
            .join("\n");
        parse(Path::new(path), jsonl.as_bytes()).unwrap()
    }

    #[test]
    fn codex_activity_uses_owned_spawn_metadata_and_ignores_copied_parent() {
        let child = "019bf4cb-5000-7000-8000-000000000001";
        let filename = format!("rollout-2026-01-20T09-00-00-{child}.jsonl");
        let activity = from_rows(&filename, &[
            json!({"type":"session_meta","timestamp":"2026-01-20T09:00:11Z",
                "payload":{"id":"copied-parent","source":"vscode","thread_source":"user"}}),
            json!({"type":"session_meta","timestamp":"2026-01-20T09:00:10Z","payload":{
                "id":child,"timestamp":"2026-01-20T09:00:00Z","thread_source":"subagent",
                "source":{"subagent":{"thread_spawn":{"parent_thread_id":"copied-parent","depth":1,"agent_nickname":"Worker"}}}
            }}),
        ]).unwrap();
        assert_eq!(activity.id, child);
        assert_eq!(
            activity.ledger_session_id,
            filename.trim_end_matches(".jsonl")
        );
        assert_eq!(activity.started_ms, 1_768_899_600_000);
        assert!(activity.main_turns.is_empty());
        assert!(
            matches!(activity.kind, ThreadKind::Spawned { parent_id, depth: 1, name: Some(name) }
            if parent_id == "copied-parent" && name == "Worker")
        );
    }

    #[test]
    fn codex_activity_counts_confirmed_user_input_once_even_on_abort() {
        let rows = [
            json!({"type":"session_meta","timestamp":"2026-01-20T09:00:00Z",
                "payload":{"id":"main","source":"vscode","thread_source":"user","model_provider":"openai"}}),
            json!({"type":"event_msg","timestamp":"2026-01-20T09:00:01Z","payload":{"type":"task_started","turn_id":"direct"}}),
            json!({"type":"turn_context","payload":{"turn_id":"direct","model":"gpt-5.6-sol"}}),
            json!({"type":"response_item","timestamp":"2026-01-20T09:00:02Z","payload":{"type":"message","role":"user",
                "internal_chat_message_metadata_passthrough":{"turn_id":"direct","content_item_kinds":["user.text","user.image"]}}}),
            json!({"type":"event_msg","timestamp":"2026-01-20T09:00:03Z","payload":{"type":"turn_aborted","turn_id":"direct"}}),
            json!({"type":"event_msg","timestamp":"2026-01-20T09:00:01Z","payload":{"type":"task_started","turn_id":"direct"}}),
            json!({"type":"event_msg","timestamp":"2026-01-20T09:03:00Z","payload":{"type":"task_started","turn_id":"injected"}}),
            json!({"type":"response_item","timestamp":"2026-01-20T09:03:01Z","payload":{"type":"message","role":"user",
                "internal_chat_message_metadata_passthrough":{"turn_id":"injected","content_item_kinds":["agents_md.instructions","environments.environment_context"]}}}),
            json!({"type":"event_msg","timestamp":"2026-01-20T09:03:02Z","payload":{"type":"user_message","message":"<environment_context>cwd=/tmp</environment_context>"}}),
            json!({"type":"event_msg","timestamp":"2026-01-20T09:06:00Z","payload":{"type":"task_started","turn_id":"legacy"}}),
            json!({"type":"event_msg","timestamp":"2026-01-20T09:06:01Z","payload":{"type":"user_message","message":"<div>style question</div>"}}),
        ];
        let activity = from_rows("legacy-owner.jsonl", &rows).unwrap();
        assert_eq!(activity.provider.as_deref(), Some("openai"));
        let [direct, legacy] = activity.main_turns.as_slice() else {
            panic!("expected only direct and legacy human turns");
        };
        assert_eq!(direct.id, "direct");
        assert_eq!(direct.model.as_deref(), Some("gpt-5.6-sol"));
        assert_eq!(legacy.id, "legacy");
    }

    #[test]
    fn codex_activity_rejects_unowned_or_ambiguous_sources() {
        for (source, thread_source, originator) in [
            (json!("other"), "user", "codex"),
            (json!("cli"), "user", "OpenClaw"),
            (
                json!({"subagent":{"other":"guardian"}}),
                "guardian_review",
                "codex",
            ),
            (
                json!({"subagent":{"thread_spawn":{"parent_thread_id":"x","depth":0}}}),
                "subagent",
                "codex",
            ),
        ] {
            let row = json!({"type":"session_meta","timestamp":"2026-01-20T09:00:00Z",
                "payload":{"id":"main","source":source,"thread_source":thread_source,"originator":originator}});
            assert!(from_rows("legacy-owner.jsonl", &[row]).is_none());
        }
    }

    #[test]
    fn codex_activity_omits_replayed_turns_in_user_forks() {
        fn uuid_v7(ms: u64) -> String {
            format!(
                "{:08x}-{:04x}-7000-8000-000000000001",
                ms >> 16,
                ms & 0xffff
            )
        }
        fn turn_events(id: &str) -> [Value; 2] {
            [
                json!({"type":"event_msg","timestamp":"2026-01-20T09:00:01Z",
                    "payload":{"type":"task_started","turn_id":id}}),
                json!({"type":"response_item","timestamp":"2026-01-20T09:00:02Z","payload":{
                    "type":"message","role":"user",
                    "internal_chat_message_metadata_passthrough":{"turn_id":id,"content_item_kinds":["user.text"]}
                }}),
            ]
        }

        let fork_ms = 1_768_899_600_000;
        let old_turn = uuid_v7(fork_ms - 1000);
        let owner = uuid_v7(fork_ms);
        let new_turn = uuid_v7(fork_ms + 1000);
        let mut rows = vec![
            json!({"type":"session_meta","timestamp":"2026-01-20T09:00:00Z",
                "payload":{"id":owner,"forked_from_id":"parent","source":"vscode","thread_source":"user"}}),
            json!({"type":"session_meta","timestamp":"2026-01-20T09:00:00Z",
                "payload":{"id":"parent","source":"vscode","thread_source":"user"}}),
        ];
        rows.extend(turn_events(&old_turn));
        rows.extend(turn_events(&new_turn));
        let activity =
            from_rows(&format!("rollout-2026-01-20T09-00-00-{owner}.jsonl"), &rows).unwrap();
        let [turn] = activity.main_turns.as_slice() else {
            panic!("expected only the fork's own turn");
        };
        assert_eq!(turn.id, new_turn);
    }
}

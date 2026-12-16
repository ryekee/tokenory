// [INPUT]: Confirmed main and child turn events, their timestamps and already-deduplicated response usage.
// [OUTPUT]: The latest open or terminal turn per session, independent of historical timing validation.
// [POS]: Shared by Claude, Devin, OpenCode-family and linked Pi/OpenClaw transcript parsers.
use super::{ParseOutcome, Pending, TurnActivity};
use serde_json::Value;
use std::collections::HashSet;

#[derive(Default)]
pub(super) struct Evidence {
    last_ms: i64,
    reported_ms: Option<i64>,
    closed: bool,
    excluded: bool,
    awaiting_request: bool,
    live_only: bool,
    model: Option<String>,
}

impl Evidence {
    pub(super) fn claude_prompt(event: &Value) -> Self {
        let awaiting_request = event["turnOrigin"] == "task_notification";
        Self {
            closed: awaiting_request || claude_control(&event["message"]["content"]),
            awaiting_request,
            ..Self::default()
        }
    }

    // A task notification can be queued without triggering a new model call.
    // Only the main-thread API request confirms that Claude resumed the task.
    pub(super) fn claude_request(&mut self, event: &Value, at: i64) {
        if event["querySource"] != "repl_main_thread"
            || event["id"].as_str().is_none_or(str::is_empty)
        {
            return;
        }
        if self.awaiting_request {
            self.closed = false;
            self.awaiting_request = false;
        }
        if !self.closed {
            self.touch(Some(at));
            if self.model.is_none() {
                self.model = event["params"]["model"]
                    .as_str()
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned);
            }
        }
    }

    pub(super) fn opencode_prompt(d: &Value, excluded: bool) -> Self {
        Self {
            model: opencode_model(d).map(str::to_owned),
            excluded: excluded || d["synthetic"] == true || d["summary"] == true,
            ..Self::default()
        }
    }

    pub(super) fn live_only(&mut self) {
        self.live_only = true;
    }

    pub(super) fn opencode_tool(&mut self, part: &Value) {
        let time = &part["state"]["time"];
        self.touch(opencode_time(&time["end"]).or_else(|| opencode_time(&time["start"])));
    }

    pub(super) fn opencode_reply(&mut self, d: &Value) {
        let completed = opencode_time(&d["time"]["completed"]);
        let at = completed.or_else(|| opencode_time(&d["time"]["created"]));
        // V2 writes a placeholder before content or usage arrives. A retry
        // may reuse the same prompt after idle, an error or compaction.
        if completed.is_none() && at.is_some_and(|at| at >= self.last_ms) {
            self.closed = false;
        }
        self.touch(at);
        if d["summary"] == true || !d["error"].is_null() {
            self.close(at);
        }
        if let Some(model) = opencode_model(d) {
            self.model = Some(model.into());
        }
    }

    pub(super) fn touch(&mut self, at: Option<i64>) {
        if let Some(at) = at {
            self.last_ms = self.last_ms.max(at);
        }
    }

    pub(super) fn close(&mut self, at: Option<i64>) {
        self.touch(at);
        self.awaiting_request = false;
        self.closed = true;
    }
}

impl Pending {
    // A compacted Devin main chain can lose its prompt and replay old requests.
    // Require a fresh generation after the summary. Its full duration and usage
    // are unknown, so this marker cannot supply a speed or a historical turn.
    pub(super) fn devin_continuation(session: &str, summary: i64, event: &Value) -> Option<Self> {
        let meta = &event["metadata"];
        if event["role"] != "assistant"
            || !matches!(
                meta["finish_reason"].as_str(),
                Some("tool_calls" | "function_call")
            )
        {
            return None;
        }
        let start = super::ms(&meta["started_generation_at"])?;
        let end = super::ms(&meta["created_at"])?;
        let id = meta["request_id"].as_str().filter(|s| !s.is_empty())?;
        if start < summary || end < start {
            return None;
        }
        Some(Self {
            session: session.into(),
            id: id.into(),
            start,
            invalid: true,
            activity: Evidence {
                live_only: true,
                ..Evidence::default()
            },
            ..Self::default()
        })
    }

    // A streamed response can span many blocks with the same output count.
    // Only a new usage sample advances the speed denominator. A later tool
    // result can extend freshness without moving that denominator.
    pub(super) fn transcript_response(
        &mut self,
        id: &str,
        model: &str,
        usage: (Option<i64>, Option<i64>),
        at: Option<i64>,
        terminal: bool,
    ) {
        let previous = self.responses.get(id).map(|r| r.1);
        self.response(id, model, usage.0, usage.1);
        if self.latest_response.as_deref() != Some(id) {
            return;
        }
        self.activity.touch(at);
        self.activity.awaiting_request = false;
        if !model.is_empty() {
            self.activity.model = Some(model.to_owned());
        }
        if terminal {
            self.activity.closed = true;
        } else if previous.is_none()
            && !id.is_empty()
            && at.is_some_and(|at| at >= self.start && at >= self.activity.last_ms)
        {
            // A new tool request is lifecycle evidence even without a usage
            // report. Replayed blocks of a previously closed response are not.
            self.activity.closed = false;
        }
        if previous != usage.0 {
            self.activity.reported_ms = at.filter(|ms| *ms >= self.activity.last_ms);
        }
    }

    pub(super) fn snapshot(&self, client: &str) -> TurnActivity {
        // MiMo builds use both seconds and milliseconds, just as in the ledger.
        let epoch_ms = |at: i64| {
            if client == "micode" && (1..=1_000_000_000_000).contains(&at) {
                at * 1000
            } else {
                at
            }
        };
        let active = self.end.is_none() && !self.activity.closed && !self.activity.excluded;
        let model = self.activity.model.clone();
        let sample = self.activity.reported_ms.and_then(|at| {
            if !active || self.invalid || at <= self.start {
                return None;
            }
            let total = self
                .responses
                .values()
                .try_fold(0i64, |sum, (name, count, _)| {
                    if Some(name) != model.as_ref() {
                        return None;
                    }
                    sum.checked_add(*count)
                })?;
            (total > 0).then_some((total, epoch_ms(at)))
        });
        TurnActivity {
            fast: self
                .latest_response
                .as_ref()
                .and_then(|id| self.response_speeds.get(id))
                .is_some_and(|s| s.is_some_and(|v| v.speed == tokens_core::speed::Speed::Fast)),
            start_ms: epoch_ms(self.start),
            last_ms: epoch_ms(self.start.max(self.activity.last_ms)),
            turn_id: self.id.clone(),
            active,
            model,
            sample,
        }
    }
}

impl ParseOutcome {
    pub(super) fn record_transcript(&mut self, turn: Pending, client: &str) {
        if !turn.activity.excluded {
            self.observe(&turn.session, turn.snapshot(client));
        }
        if !turn.activity.live_only {
            self.record(turn, client);
        }
    }
}

// Claude also writes local commands, notifications and cancellation markers
// as user messages. These are not new interactive turns.
fn claude_control(content: &Value) -> bool {
    let control = |text: &str| {
        let text = text.trim_start();
        [
            "[Request interrupted by user",
            "<local-command-",
            "<command-name>",
            "<task-notification>",
            "<teammate-message",
            "<system-reminder>",
        ]
        .iter()
        .any(|prefix| text.starts_with(prefix))
    };
    content.as_str().is_some_and(control)
        || content.as_array().is_some_and(|blocks| {
            blocks
                .iter()
                .any(|block| block["text"].as_str().is_some_and(control))
        })
}

// MiMo imports Claude transcripts into the very same tables as new requests.
// Message IDs, rather than session IDs, allow a later native prompt to resume.
pub(super) fn mimo_imports(c: &rusqlite::Connection) -> rusqlite::Result<HashSet<String>> {
    let present: bool = c.query_row(
        "SELECT EXISTS(SELECT 1 FROM pragma_table_info('claude_import') WHERE name='message_ids')",
        [],
        |row| row.get(0),
    )?;
    if !present {
        return Ok(HashSet::new());
    }
    let mut ids = c.prepare(
        "SELECT item.value FROM claude_import i, json_each(
             CASE WHEN json_valid(i.message_ids) THEN i.message_ids ELSE '[]' END
         ) item WHERE item.type='text'",
    )?;
    let rows = ids.query_map([], |r| r.get(0))?;
    rows.collect()
}

// Kilo can serialize milliseconds as a JSON floating-point number.
pub(super) fn opencode_time(v: &Value) -> Option<i64> {
    v.as_i64()
        .or_else(|| v.as_f64().filter(|n| n.is_finite()).map(|n| n as i64))
}

fn opencode_model(d: &Value) -> Option<&str> {
    d["modelID"]
        .as_str()
        .or_else(|| d["model"]["id"].as_str())
        .or_else(|| d["model"]["modelID"].as_str())
        .filter(|model| !model.is_empty())
}

// The OpenClaw gateway mirrors responses from its Codex engine. Only the
// engine's own rollout can establish a running turn for those sessions.
pub(super) fn mirrors_and_children(
    c: &rusqlite::Connection,
) -> rusqlite::Result<std::collections::HashSet<String>> {
    let mut excluded = std::collections::HashSet::new();
    for table in ["session_windows", "sessions"] {
        let mut schema = c.prepare("SELECT name FROM pragma_table_info(?1)")?;
        let columns = schema
            .query_map([table], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<std::collections::HashSet<_>>>()?;
        if !columns.contains("session_id") {
            continue;
        }
        let mut filters = vec![];
        if columns.contains("session_key") {
            filters.push("session_key LIKE '%:subagent:%'");
        }
        if columns.contains("agent_harness_id") {
            filters.push("agent_harness_id = 'codex'");
        }
        if !filters.is_empty() {
            let mut stmt = c.prepare(&format!(
                "SELECT session_id FROM {table} WHERE {}",
                filters.join(" OR ")
            ))?;
            for id in stmt.query_map([], |row| row.get(0))? {
                excluded.insert(id?);
            }
        }
    }
    Ok(excluded)
}

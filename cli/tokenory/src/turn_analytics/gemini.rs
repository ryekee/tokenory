// [INPUT]: Gemini CLI stream-json and interactive chat recordings in JSON/JSONL.
// [OUTPUT]: Main-chat activity and measured headless user-to-result durations.
// [POS]: Does not infer requests or reasoning from partial stream messages.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use super::{live_inputs::Progress, ms, ParseOutcome};
use crate::codex_turns::CodexTurn;
use anyhow::Result;
use serde_json::Value;
use std::{
    io::{BufRead, BufReader},
    path::Path,
};

pub(super) fn parse(path: &Path) -> Result<ParseOutcome> {
    if path.extension().is_some_and(|s| s == "json") {
        if !path
            .parent()
            .and_then(Path::file_name)
            .is_some_and(|name| name == "chats")
            && !path
                .file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.starts_with("session-"))
        {
            return Ok(ParseOutcome::default());
        }
        let Ok(chat) =
            serde_json::from_reader::<_, Value>(BufReader::new(std::fs::File::open(path)?))
        else {
            return Ok(ParseOutcome::default());
        };
        let mut result = ParseOutcome::default();
        if let Some(rows) = chat["messages"].as_array() {
            let mut recording = Recording::default();
            recording.push(&chat);
            for row in rows {
                recording.push(row);
            }
            recording.publish(&mut result);
        }
        return Ok(result);
    }
    if path.extension().and_then(|s| s.to_str()) != Some("jsonl") {
        return Ok(ParseOutcome::default());
    }
    parse_stream(BufReader::new(std::fs::File::open(path)?))
}

#[derive(Default)]
struct Recording {
    session: Option<String>,
    progress: Option<Progress>,
    latest_message_ms: Option<i64>,
    edited: bool,
    ignored: bool,
}

impl Recording {
    fn push(&mut self, d: &Value) {
        if self.ignored {
            return;
        }
        if d["kind"] == "subagent" {
            self.ignored = true;
            return;
        }
        // Rewinds and reordering invalidate the old message sequence. Wait
        // for the next explicit user message before taking activity from it.
        if d.get("$rewindTo").is_some()
            || d["$patch"].get("removeIds").is_some()
            || d["$patch"].get("orderIds").is_some()
        {
            if let Some(live) = &mut self.progress {
                live.event.active = false;
            }
            self.edited = true;
            return;
        }
        if let Some(id) = d["sessionId"].as_str() {
            if self.session.as_deref().is_some_and(|s| s != id) {
                self.ignored = true;
                return;
            }
            self.session = Some(id.into());
        }
        let Some(session) = self.session.as_deref() else {
            return;
        };
        let kind = d["type"].as_str().unwrap_or_default();
        let ts = ms(&d["timestamp"]);
        let id = d["id"].as_str().unwrap_or_default();
        if kind == "user" {
            self.progress = Progress::start(session, id, ts);
            self.edited = false;
            self.latest_message_ms = ts;
            return;
        }
        let Some(live) = &mut self.progress else {
            return;
        };
        // The JSONL writer appends a fresh copy with the original timestamp
        // when a tool finishes. Older tools must not reopen a later reply.
        if self.edited
            || ts
                .zip(self.latest_message_ms)
                .is_some_and(|(at, last)| at < last)
        {
            return;
        }
        match kind {
            "gemini" => {
                self.latest_message_ms = ts.or(self.latest_message_ms);
                live.touch(ts);
                live.model(d["model"].as_str());
                let calls = d["toolCalls"]
                    .as_array()
                    .map(Vec::as_slice)
                    .unwrap_or_default();
                live.event.active = !calls.is_empty()
                    && !calls.iter().any(|call| {
                        matches!(call["status"].as_str(), Some("cancelled" | "canceled"))
                    });
                for call in calls {
                    live.touch(ms(&call["timestamp"]));
                }
                let tokens = &d["tokens"];
                if tokens.is_object() {
                    // The recording lists thought tokens separately. Do not
                    // attribute generated text to a missing usage sample.
                    let output = tokens["output"].as_i64().filter(|n| *n >= 0);
                    let thoughts = tokens["thoughts"].as_i64().filter(|n| *n >= 0).or_else(|| {
                        let known = tokens["input"]
                            .as_i64()?
                            .checked_add(output?)?
                            .checked_add(tokens["tool"].as_i64().unwrap_or(0))?;
                        (tokens.get("thoughts").is_none()
                            && tokens["total"].as_i64() == Some(known))
                        .then_some(0)
                    });
                    live.report(id, output.and_then(|n| n.checked_add(thoughts?)), ts);
                }
            }
            "error" | "warning" | "cancelled" => {
                self.latest_message_ms = ts.or(self.latest_message_ms);
                live.touch(ts);
                live.event.active = false;
            }
            _ => {}
        }
    }

    fn publish(self, result: &mut ParseOutcome) {
        if let Some(live) = self.progress.filter(|_| !self.ignored) {
            live.publish(result);
        }
    }
}

fn parse_stream(reader: impl BufRead) -> Result<ParseOutcome> {
    let mut result = ParseOutcome::default();
    let mut session = None::<String>;
    let mut start = None;
    let mut terminal = None;
    let mut failed = false;
    let mut recording = Recording::default();
    let mut progress = None::<Progress>;
    for line in reader.lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let Ok(d) = serde_json::from_str::<Value>(&line) else {
            return Ok(ParseOutcome::default());
        };
        recording.push(&d);
        if let Some(live) = &mut progress {
            live.touch(ms(&d["timestamp"]));
        }
        match d["type"].as_str() {
            Some("init") if session.is_none() && start.is_none() && terminal.is_none() => {
                session = d["session_id"]
                    .as_str()
                    .filter(|id| !id.is_empty())
                    .map(str::to_owned);
            }
            Some("message")
                if d["role"] == "user"
                    && session.is_some()
                    && start.is_none()
                    && terminal.is_none() =>
            {
                start = ms(&d["timestamp"]);
                failed |= start.is_none();
                if let (Some(sid), Some(ts)) = (session.as_deref(), start) {
                    progress = Progress::start(sid, &ts.to_string(), start);
                }
            }
            Some("result") if terminal.is_none() && d["status"] == "success" => {
                terminal = Some(d);
            }
            Some("error" | "result" | "init") => {
                failed = true;
            }
            Some("message") if d["role"] == "user" || terminal.is_some() => {
                failed = true;
            }
            _ => {}
        }
    }
    if let Some(mut live) = progress {
        live.event.active = !failed && terminal.is_none();
        live.publish(&mut result);
    } else {
        recording.publish(&mut result);
    }
    let Some((session, start, terminal)) = session
        .zip(start)
        .zip(terminal)
        .map(|((session, start), terminal)| (session, start, terminal))
    else {
        return Ok(result);
    };
    let turn_id = start.to_string();
    let id = serde_json::to_string(&("gemini", &session, &turn_id))?;
    if failed {
        result.invalidated_ids.push(id);
        return Ok(result);
    }
    let stats = &terminal["stats"];
    let Some(models) = stats["models"].as_object().filter(|map| map.len() == 1) else {
        return Ok(result);
    };
    let Some((model, usage)) = models
        .iter()
        .next()
        .filter(|(model, _)| !model.trim().is_empty())
    else {
        return Ok(result);
    };
    let Some(output) = usage["output_tokens"].as_i64().filter(|n| *n > 0) else {
        return Ok(result);
    };
    let Some(end) = ms(&terminal["timestamp"]) else {
        return Ok(result);
    };
    let Some(tools) = stats["tool_calls"].as_i64().filter(|n| *n >= 0) else {
        return Ok(result);
    };
    let Some(input) = usage["input_tokens"].as_i64().filter(|n| *n >= 0) else {
        return Ok(result);
    };
    let Some(total) = usage["total_tokens"].as_i64().filter(|n| *n > 0) else {
        return Ok(result);
    };
    if tools != 0 || input.checked_add(output) != Some(total) {
        return Ok(result);
    }
    let Some(duration) = end.checked_sub(start).filter(|d| *d > 0) else {
        return Ok(result);
    };
    result.turns.push(CodexTurn {
        id,
        client: "gemini".into(),
        duration_estimated: true,
        session_id: session,
        turn_id,
        project: String::new(),
        model: model.clone(),
        effort: None,
        inference_speed: None,
        start_ms: start,
        end_ms: end,
        duration_ms: duration,
        ttft_ms: None,
        // The formatter reports candidates, without all generated reasoning.
        // Only emit this when accounting also proves no hidden output below.
        generated_tokens: output,
        reasoning_tokens: Some(0),
        requests: None,
        tool_calls: Some(tools),
        tool_wait_ms: None,
    });
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn headless_stream_waits_for_result_and_does_not_infer_speed_from_chunks() {
        let stream = r#"{"type":"init","session_id":"s"}
{"type":"message","role":"user","timestamp":"2026-11-14T00:00:01Z"}
{"type":"message","role":"assistant","timestamp":"2026-11-14T00:00:02Z"}"#;
        let r = parse_stream(stream.as_bytes()).unwrap();
        assert!(r.activity["s"].active);
        assert_eq!(r.activity["s"].sample, None);
        for kind in ["error", "result"] {
            let done = format!("{stream}\n{}", json!({"type":kind,"status":"success"}));
            assert!(!parse_stream(done.as_bytes()).unwrap().activity["s"].active);
        }
    }

    #[test]
    fn chat_json_and_jsonl_keep_tool_work_but_close_a_final_reply() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("session-abc.json");
        let mut rows = vec![
            json!({"sessionId":"s","kind":"main"}),
            json!({"type":"user","timestamp":"2026-11-14T00:00:00Z","id":"u"}),
            json!({"type":"gemini","timestamp":"2026-11-14T00:00:01Z","id":"r","model":"gemini","tokens":{"output":20,"thoughts":4},"toolCalls":[{"status":"executing"}]}),
        ];
        let parse_lines = |rows: &[Value]| {
            parse_stream(
                rows.iter()
                    .map(Value::to_string)
                    .collect::<Vec<_>>()
                    .join("\n")
                    .as_bytes(),
            )
            .unwrap()
        };
        std::fs::write(
            &path,
            json!({"sessionId":"s","messages":rows[1..].to_vec()}).to_string(),
        )
        .unwrap();
        let r = parse(&path).unwrap();
        assert_eq!(r.activity, parse_lines(&rows).activity);
        assert!(r.activity["s"].active);
        assert_eq!(
            r.activity["s"].sample,
            Some((24, r.activity["s"].start_ms + 1000))
        );
        rows.push(json!({"type":"gemini","id":"final","timestamp":"2026-11-14T00:00:03Z"}));
        assert!(!parse_lines(&rows).activity["s"].active);
        rows.push(rows[2].clone());
        assert!(!parse_lines(&rows).activity["s"].active);
        for edit in [
            json!({"$rewindTo":"r"}),
            json!({"$patch":{"removeIds":["r"]}}),
        ] {
            let mut modified = rows[..3].to_vec();
            modified.push(edit);
            assert!(!parse_lines(&modified).activity["s"].active);
            modified.push(json!({"type":"user","id":"n","timestamp":"2026-11-14T00:00:06Z"}));
            let next = parse_lines(&modified).activity["s"].clone();
            assert!(next.active);
            assert_eq!(next.turn_id, "n");
            assert_eq!(next.sample, None);
        }
        rows[0]["kind"] = "subagent".into();
        assert!(parse_lines(&rows[..3]).activity.is_empty());
    }
    #[test]
    fn headless_terminal_counts_only_fully_accounted_generation() {
        let input = r#"{"type":"init","session_id":"session","timestamp":"2026-11-14T00:00:00Z","model":"requested"}
{"type":"message","role":"user","timestamp":"2026-11-14T00:00:01Z"}
{"type":"result","status":"success","timestamp":"2026-11-14T00:00:04Z","stats":{"tool_calls":0,"models":{"actual":{"input_tokens":60,"output_tokens":10,"total_tokens":70}}}}"#;
        let parsed = parse_stream(input.as_bytes()).unwrap();
        let t = &parsed.turns[0];
        assert_eq!(
            (
                t.model.as_str(),
                t.generated_tokens,
                t.reasoning_tokens,
                t.duration_ms,
                t.requests
            ),
            ("actual", 10, Some(0), 3000, None)
        );
        for invalid in [
            input.replace(r#""total_tokens":70"#, r#""total_tokens":72"#),
            input.replace(r#""tool_calls":0"#, r#""tool_calls":1"#),
            input.replace("success", "error"),
        ] {
            assert!(parse_stream(invalid.as_bytes()).unwrap().turns.is_empty());
        }
    }
}

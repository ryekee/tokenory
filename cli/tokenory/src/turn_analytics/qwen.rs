// [INPUT]: Qwen main chat recording with daemon turn_result events.
// [OUTPUT]: Live main turns across daemon retries and measured, daemon-confirmed completed turns.
// [POS]: Rejects unbound prompts and out-of-line history.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use super::{live_inputs::Progress, ms, ParseOutcome, Pending};
use anyhow::Result;
use serde_json::Value;
use std::{
    collections::HashSet,
    io::{BufRead, BufReader},
    path::Path,
};

pub(super) fn parse(path: &Path) -> Result<ParseOutcome> {
    parse_stream(BufReader::new(std::fs::File::open(path)?))
}

fn parse_stream(reader: impl BufRead) -> Result<ParseOutcome> {
    let mut result = ParseOutcome::default();
    let mut session = String::new();
    let mut tail = None::<String>;
    let mut seen = HashSet::new();
    let mut active = None::<(Pending, String)>;
    let mut progress = None::<Progress>;
    let mut live_daemon = None::<String>;
    for line in reader.lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let Ok(d) = serde_json::from_str::<Value>(&line) else {
            return Ok(ParseOutcome::default());
        };
        let subtype = d["subtype"].as_str().unwrap_or("");
        if d["isSidechain"] == true {
            continue;
        }
        if matches!(subtype, "parent_session" | "conversation_rewind" | "rewind") {
            return Ok(ParseOutcome::default());
        }
        let Some((id, sid)) = d["uuid"]
            .as_str()
            .filter(|id| !id.is_empty())
            .zip(d["sessionId"].as_str().filter(|s| !s.is_empty()))
        else {
            return Ok(ParseOutcome::default());
        };
        if session.is_empty() {
            session = sid.into();
        }
        if session != sid
            || !seen.insert(id.to_owned())
            || d.get("parentUuid").is_none()
            || d["parentUuid"].as_str() != tail.as_deref()
            || (!d["parentUuid"].is_null() && !d["parentUuid"].is_string())
        {
            return Ok(ParseOutcome::default());
        }
        tail = Some(id.into());
        if d["type"] == "user" && subtype.is_empty() && d["provenance"] != "mod_prompt" {
            if let Some((t, _)) = active.take() {
                result.record(t, "qwen");
            }
            let prompt = d["promptId"].as_str().filter(|s| !s.is_empty());
            progress = Progress::start(sid, prompt.unwrap_or(id), ms(&d["timestamp"]));
            let daemon = d["daemonPromptId"].as_str().filter(|s| !s.is_empty());
            live_daemon = prompt.and(daemon).map(str::to_owned);
            if let (Some(prompt), Some(daemon)) = (prompt, daemon) {
                active = Some((
                    Pending {
                        id: prompt.into(),
                        session: session.clone(),
                        start: -1,
                        project: super::project(d["cwd"].as_str().unwrap_or("")),
                        ..Default::default()
                    },
                    daemon.into(),
                ));
            }
            continue;
        }
        if let Some(live) = &mut progress {
            let ts = ms(&d["timestamp"]);
            if d.get("promptId")
                .and_then(Value::as_str)
                .is_none_or(|p| p == live.event.turn_id)
            {
                match (d["type"].as_str(), subtype) {
                    (Some("assistant"), "") => {
                        live.model(d["model"].as_str());
                        let usage = &d["usageMetadata"];
                        live.report(id, generated(usage).0, ts);
                        // Plain CLI chats have no daemon result. A non-tool reply
                        // closes them even when the transcript has no usage.
                        if live_daemon.is_none()
                            && !d["message"]["parts"].as_array().is_some_and(|parts| {
                                parts.iter().any(|p| p.get("functionCall").is_some())
                            })
                        {
                            live.event.active = false;
                        }
                    }
                    // Retry/Continue keeps the owner prompt but gets a new
                    // daemon ID. A late result for the old ID cannot close it.
                    (Some("system"), "turn_attempt") => {
                        if let (Some(prompt), Some(daemon), Some(at)) = (
                            d["promptId"].as_str(),
                            d["daemonPromptId"]
                                .as_str()
                                .filter(|v| !v.is_empty() && Some(*v) != live_daemon.as_deref()),
                            ts.filter(|t| *t >= live.event.last_ms),
                        ) {
                            live_daemon = Some(daemon.to_owned());
                            progress = Progress::start(sid, prompt, Some(at));
                        }
                    }
                    (Some("system"), "turn_result") => {
                        let payload = &d["systemPayload"];
                        if live_daemon
                            .as_deref()
                            .is_none_or(|daemon| payload["promptId"].as_str() == Some(daemon))
                        {
                            live.touch(payload["endedAt"].as_i64().or(ts));
                            live.event.active = false;
                        }
                    }
                    (Some("tool_result"), _) => live.touch(ts),
                    (Some("error"), _) | (Some("system"), "turn_error" | "turn_cancelled") => {
                        live.touch(ts);
                        live.event.active = false;
                    }
                    _ => {}
                }
            }
        }
        let Some((t, daemon)) = &mut active else {
            continue;
        };
        match (d["type"].as_str(), subtype) {
            (Some("assistant"), "") => {
                let (output, reasoning) = generated(&d["usageMetadata"]);
                t.response(id, d["model"].as_str().unwrap_or(""), output, reasoning);
                if let Some(parts) = d["message"]["parts"].as_array() {
                    for part in parts.iter().filter_map(|p| p.get("functionCall")) {
                        if let Some(id) = part["id"].as_str().filter(|id| !id.is_empty()) {
                            t.tools.insert(id.into());
                        } else {
                            t.invalid = true;
                        }
                    }
                }
            }
            (Some("system"), "turn_result") => {
                let p = &d["systemPayload"];
                if p["promptId"].as_str() != Some(daemon.as_str())
                    || d.get("promptId")
                        .is_some_and(|p| p.as_str() != Some(t.id.as_str()))
                {
                    continue;
                }
                if p["state"] == "completed" && p["stopReason"] == "end_turn" {
                    t.start = p["startedAt"].as_i64().unwrap_or(-1);
                    t.end = p["endedAt"].as_i64();
                } else {
                    t.reopen();
                }
            }
            (Some("system"), "turn_attempt" | "chat_compression") => {
                t.reopen();
                t.invalid = true;
            }
            _ => {}
        }
    }
    if let Some((t, _)) = active {
        result.record(t, "qwen");
    }
    if let Some(live) = progress {
        live.publish(&mut result);
    }
    Ok(result)
}

fn generated(usage: &Value) -> (Option<i64>, Option<i64>) {
    let reasoning = usage["thoughtsTokenCount"].as_i64().filter(|n| *n >= 0);
    let output = usage["candidatesTokenCount"].as_i64().filter(|n| *n >= 0);
    // Candidate and thought buckets are disjoint. Only infer zero thoughts
    // when the total proves it.
    let reasoning = reasoning.or_else(|| {
        let known = usage["promptTokenCount"]
            .as_i64()?
            .checked_add(output?)?
            .checked_add(usage["toolUsePromptTokenCount"].as_i64().unwrap_or(0))?;
        (usage["totalTokenCount"].as_i64() == Some(known)
            && usage.get("thoughtsTokenCount").is_none())
        .then_some(0)
    });
    (output.and_then(|n| n.checked_add(reasoning?)), reasoning)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn activity_requires_a_timestamped_user_and_tracks_bound_daemon_results() {
        let mut rows = vec![
            json!({"type":"user","timestamp":"2026-11-21T01:00:00Z","uuid":"u","parentUuid":null,"sessionId":"s","promptId":"p","daemonPromptId":"d"}),
            json!({"type":"assistant","timestamp":"2026-11-21T01:00:01Z","uuid":"a","parentUuid":"u","sessionId":"s","model":"qwen","usageMetadata":{"candidatesTokenCount":7,"thoughtsTokenCount":2},"message":{"parts":[{"functionCall":{"id":"tool"}}]}}),
            json!({"type":"system","subtype":"turn_result","uuid":"e","parentUuid":"a","sessionId":"s","promptId":"p","systemPayload":{"promptId":"d","state":"cancelled"}}),
        ];
        let parse = |r: &[Value]| {
            parse_stream(
                r.iter()
                    .map(Value::to_string)
                    .collect::<Vec<_>>()
                    .join("\n")
                    .as_bytes(),
            )
            .unwrap()
        };
        assert!(parse(&rows[..1]).activity["s"].active);
        let live = parse(&rows[..2]);
        assert_eq!(live.activity["s"].sample, Some((9, 1795222801000)));
        assert!(!parse(&rows).activity["s"].active);
        rows[0].as_object_mut().unwrap().remove("daemonPromptId");
        assert!(parse(&rows[..2]).activity["s"].active);
        rows[1]["message"]["parts"] = json!([{"text":"done"}]);
        assert!(!parse(&rows[..2]).activity["s"].active);
        rows[0]["timestamp"] = Value::Null;
        assert!(parse(&rows).activity.is_empty());
    }

    #[test]
    fn retry_follows_the_new_daemon_and_resets_its_generation_sample() {
        let mut rows = vec![
            json!({"type":"user","timestamp":"2026-11-21T01:00:00Z","uuid":"u","parentUuid":null,"sessionId":"s","promptId":"p","daemonPromptId":"first"}),
            json!({"type":"assistant","timestamp":"2026-11-21T01:00:01Z","uuid":"a","parentUuid":"u","sessionId":"s","model":"qwen","usageMetadata":{"candidatesTokenCount":10,"thoughtsTokenCount":0}}),
            json!({"type":"system","subtype":"turn_result","uuid":"r","parentUuid":"a","sessionId":"s","promptId":"p","systemPayload":{"promptId":"first","state":"cancelled"}}),
            json!({"type":"system","subtype":"turn_attempt","timestamp":"2026-11-21T01:00:03Z","uuid":"t","parentUuid":"r","sessionId":"s","promptId":"p","daemonPromptId":"next"}),
            json!({"type":"assistant","timestamp":"2026-11-21T01:00:04Z","uuid":"b","parentUuid":"t","sessionId":"s","model":"qwen","usageMetadata":{"candidatesTokenCount":7,"thoughtsTokenCount":2}}),
            json!({"type":"system","subtype":"turn_result","uuid":"late","parentUuid":"b","sessionId":"s","promptId":"p","systemPayload":{"promptId":"first","state":"cancelled"}}),
            json!({"type":"system","subtype":"turn_result","uuid":"e","parentUuid":"late","sessionId":"s","promptId":"p","systemPayload":{"promptId":"next","state":"completed","stopReason":"end_turn"}}),
        ];
        let parse = |r: &[Value]| {
            parse_stream(
                r.iter()
                    .map(Value::to_string)
                    .collect::<Vec<_>>()
                    .join("\n")
                    .as_bytes(),
            )
            .unwrap()
        };
        assert!(!parse(&rows[..3]).activity["s"].active);
        let retry = parse(&rows[..4]);
        assert!(retry.activity["s"].active);
        assert_eq!(retry.activity["s"].sample, None);
        let later = parse(&rows[..6]);
        assert!(later.activity["s"].active);
        assert_eq!(later.activity["s"].sample, Some((9, 1795222804000)));
        let done = parse(&rows);
        assert!(!done.activity["s"].active);
        assert!(done.turns.is_empty());
        for owner in [json!("other"), Value::Null] {
            rows[3]["promptId"] = owner;
            assert!(!parse(&rows[..4]).activity["s"].active);
        }
    }
    #[test]
    fn authoritative_daemon_result_bounds_the_turn() {
        let mut rows = vec![
            json!({"type":"user","uuid":"u","parentUuid":null,"sessionId":"session","promptId":"client","daemonPromptId":"daemon"}),
            json!({"type":"assistant","uuid":"a","parentUuid":"u","sessionId":"session","model":"qwen","usageMetadata":{"candidatesTokenCount":7,"thoughtsTokenCount":2},"message":{"parts":[{"functionCall":{"id":"tool"}}]}}),
            json!({"type":"tool_result","uuid":"t","parentUuid":"a","sessionId":"session"}),
            json!({"type":"assistant","uuid":"a2","parentUuid":"t","sessionId":"session","model":"qwen","usageMetadata":{"promptTokenCount":40,"candidatesTokenCount":3,"totalTokenCount":43}}),
            json!({"type":"system","subtype":"turn_result","uuid":"end","parentUuid":"a2","sessionId":"session","promptId":"client","systemPayload":{"promptId":"daemon","state":"completed","stopReason":"end_turn","startedAt":1000,"endedAt":2500}}),
        ];
        let parse = |rows: &[Value]| {
            parse_stream(
                rows.iter()
                    .map(Value::to_string)
                    .collect::<Vec<_>>()
                    .join("\n")
                    .as_bytes(),
            )
            .unwrap()
        };
        let r = parse(&rows);
        let t = &r.turns[0];
        assert_eq!(
            (
                t.generated_tokens,
                t.reasoning_tokens,
                t.duration_ms,
                t.requests,
                t.tool_calls
            ),
            (12, Some(2), 1500, Some(2), Some(1))
        );
        rows[4]["systemPayload"]["promptId"] = "other".into();
        assert!(parse(&rows).turns.is_empty());
        rows[4]["systemPayload"]["promptId"] = "daemon".into();
        rows[4]["systemPayload"]["state"] = "cancelled".into();
        assert!(parse(&rows).turns.is_empty());
        rows[4]["systemPayload"]["state"] = "completed".into();
        rows[4]["parentUuid"] = "u".into();
        assert!(parse(&rows).turns.is_empty());
    }
}

// [INPUT]: Kimi CLI legacy wire events and Kimi Code main-agent turn and loop events.
// [OUTPUT]: Main activity across directed continuations and separately verified user turns.
// [POS]: Kimi wire adapter; never retains content or uses legacy config model.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use super::{live_inputs::Progress, ParseOutcome, Pending};
use anyhow::Result;
use serde_json::Value;
use std::{
    collections::{BTreeMap, HashMap},
    io::{BufRead, BufReader},
    path::Path,
};

#[derive(Default)]
struct Evidence {
    turn: Pending,
    steps: HashMap<String, Option<i64>>,
    usage: BTreeMap<i64, usize>,
    model: Option<String>,
    request_model: Option<String>,
    progress: Option<Progress>,
    reported_ms: Option<i64>,
    handoff_ms: Option<i64>,
    activity_only: bool,
}

impl Evidence {
    fn record(mut self, out: &mut ParseOutcome) {
        let mut counts = BTreeMap::<i64, usize>::new();
        for value in self.steps.values().copied().flatten() {
            *counts.entry(value).or_default() += 1;
        }
        // A completed segment can explicitly hand work to the next turn.
        // Keep this interval live without charging the prior segment twice.
        if let Some(waiting) = Progress::start(&self.turn.session, &self.turn.id, self.handoff_ms) {
            waiting.publish(out);
        } else if let Some(mut live) = self.progress {
            live.model(self.request_model.as_deref().or(self.model.as_deref()));
            if !self.turn.invalid && counts == self.usage {
                let total = self
                    .steps
                    .values()
                    .copied()
                    .flatten()
                    .try_fold(0i64, i64::checked_add);
                live.event.sample = total.filter(|n| *n > 0).zip(self.reported_ms);
            }
            live.publish(out);
        }
        if self.activity_only {
            return;
        }
        // Step usage and usage.record are independent representations of
        // the same calls. Count the step UUID once; require matching records
        // before using their model attribution.
        if self.steps.values().any(Option::is_none) || counts != self.usage {
            self.turn.reopen();
        }
        if let Some(model) = self.model {
            for (id, usage) in self.steps {
                if let Some(usage) = usage {
                    // Pending.response clears a provisional end on a newly
                    // seen response. Preserve the wire's already known end.
                    let end = self.turn.end.take();
                    self.turn.response(&id, &model, Some(usage), None);
                    self.turn.end = end;
                }
            }
        }
        out.record(self.turn, "kimi");
    }
}

fn model(value: &Value) -> Option<&str> {
    let value = value.as_str()?.trim();
    let value = value.strip_prefix("kimi-code/").unwrap_or(value);
    (!value.is_empty() && !(value.starts_with("__") && value.ends_with("__"))).then_some(value)
}

pub(super) fn parse(path: &Path) -> Result<ParseOutcome> {
    if !tokens_core::sessions::kimi::is_kimi_code_path(path) {
        let Some(session) = path
            .parent()
            .and_then(Path::file_name)
            .and_then(|s| s.to_str())
        else {
            return Ok(ParseOutcome::default());
        };
        return parse_legacy(BufReader::new(std::fs::File::open(path)?), session);
    }
    let Some(agent) = path
        .parent()
        .filter(|p| p.file_name().is_some_and(|n| n == "main"))
    else {
        return Ok(ParseOutcome::default());
    };
    let Some(session) = agent
        .parent()
        .filter(|p| p.file_name().is_some_and(|n| n == "agents"))
        .and_then(Path::parent)
        .and_then(Path::file_name)
        .and_then(|n| n.to_str())
    else {
        return Ok(ParseOutcome::default());
    };
    parse_wire(BufReader::new(std::fs::File::open(path)?), session)
}

// Classic Kimi CLI uses seconds with a fractional component. Only top-level
// wire events affect the user turn. SubagentEvent carries a separate envelope.
fn parse_legacy(reader: impl BufRead, session: &str) -> Result<ParseOutcome> {
    let mut out = ParseOutcome::default();
    let mut current = None::<Progress>;
    for line in reader.lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let Ok(row) = serde_json::from_str::<Value>(&line) else {
            return Ok(out);
        };
        let ts = row["timestamp"].as_f64().map(|v| (v * 1000.0) as i64);
        let message = &row["message"];
        let payload = &message["payload"];
        let kind = message["type"].as_str().unwrap_or_default();
        if kind == "TurnBegin" {
            current = ts
                .filter(|_| payload["user_input"].is_string() || payload["user_input"].is_array())
                .and_then(|ms| Progress::start(session, &ms.to_string(), Some(ms)));
            continue;
        }
        let Some(live) = &mut current else { continue };
        match kind {
            "TurnEnd" | "TurnCancelled" | "TurnInterrupted" | "Error" => {
                live.touch(ts);
                live.event.active = false;
            }
            "StatusUpdate" if payload["token_usage"].is_object() => {
                live.report(
                    payload["message_id"].as_str().unwrap_or_default(),
                    payload["token_usage"]["output"].as_i64(),
                    ts,
                );
            }
            "StepBegin" | "StepEnd" | "ContentPart" | "ToolCall" | "ToolResult" => live.touch(ts),
            _ => {}
        }
    }
    if let Some(live) = current {
        live.publish(&mut out);
    }
    Ok(out)
}

fn parse_wire(reader: impl BufRead, session: &str) -> Result<ParseOutcome> {
    let mut result = ParseOutcome::default();
    let mut active = None::<Evidence>;
    let mut cwd = String::new();
    let mut damaged = false;
    for line in reader.lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let Ok(d) = serde_json::from_str::<Value>(&line) else {
            damaged = true;
            if let Some(t) = &mut active {
                t.turn.invalid = true;
            }
            continue;
        };
        if d["agentId"] != "main" {
            continue;
        }
        let kind = d["type"].as_str().unwrap_or("");
        if kind == "forked" {
            // The journal carries the inherited prefix before this marker.
            result = ParseOutcome::default();
            active = None;
            continue;
        }
        if kind == "config.update" {
            cwd = super::project(d["cwd"].as_str().unwrap_or(""));
            continue;
        }
        if kind == "turn.prompt" {
            let mut following = false;
            if let Some(mut t) = active.take() {
                following = t
                    .handoff_ms
                    .take()
                    .is_some_and(|end| d["time"].as_i64().is_some_and(|start| start >= end));
                if let Some(live) = &mut t.progress {
                    live.event.active = false;
                }
                t.record(&mut result);
            }
            let user = d["origin"]["kind"] == "user" && d["trigger"] == "normal";
            if user || following {
                if let (Some(id), Some(start)) = (d["turnId"].as_u64(), d["time"].as_i64()) {
                    active = Some(Evidence {
                        activity_only: !user,
                        progress: Progress::start(session, &id.to_string(), Some(start)),
                        turn: Pending {
                            id: id.to_string(),
                            session: session.into(),
                            project: cwd.clone(),
                            start,
                            ..Default::default()
                        },
                        ..Default::default()
                    });
                }
            }
            continue;
        }
        let Some(t) = &mut active else { continue };
        let at = d["time"].as_i64();
        if let Some(live) = &mut t.progress {
            if matches!(
                kind,
                "llm.request" | "usage.record" | "context.append_loop_event" | "turn.steer"
            ) && d["turnId"]
                .as_u64()
                .is_none_or(|n| n.to_string() == t.turn.id)
                && d["event"]["turnId"]
                    .as_str()
                    .is_none_or(|id| id == t.turn.id)
            {
                live.touch(at);
            }
        }
        match kind {
            "llm.request" if d["kind"] == "loop" => {
                t.turn.reopen();
                t.request_model = model(&d["model"]).map(str::to_owned);
            }
            "usage.record" if d["usageScope"] == "turn" => {
                t.reported_ms = at;
                t.turn.reopen();
                let reported = model(&d["model"]).or(t.request_model.as_deref());
                if let (Some(output), Some(reported)) =
                    (d["usage"]["output"].as_i64().filter(|n| *n >= 0), reported)
                {
                    if t.model.as_deref().is_some_and(|old| old != reported)
                        || t.request_model
                            .as_deref()
                            .is_some_and(|request| request != reported)
                    {
                        t.turn.invalid = true;
                    }
                    t.model = Some(reported.into());
                    *t.usage.entry(output).or_default() += 1;
                } else {
                    t.turn.invalid = true;
                }
                t.request_model = None;
            }
            "context.append_loop_event" => {
                let event = &d["event"];
                if event["turnId"].as_str() != Some(t.turn.id.as_str()) {
                    continue;
                }
                match event["type"].as_str() {
                    Some("step.begin") => {
                        t.turn.reopen();
                        if let Some(id) = event["uuid"].as_str().filter(|s| !s.is_empty()) {
                            t.steps.entry(id.into()).or_default();
                        } else {
                            t.turn.invalid = true;
                        }
                    }
                    Some("step.end") => {
                        let output = event["usage"]["output"].as_i64().filter(|n| *n >= 0);
                        if let Some(value) =
                            event["uuid"].as_str().and_then(|id| t.steps.get_mut(id))
                        {
                            if *value != output {
                                t.turn.reopen();
                            }
                            if value.is_some() && *value != output {
                                t.turn.invalid = true;
                            }
                            *value = output;
                        } else {
                            t.turn.invalid = true;
                        }
                    }
                    Some("tool.call") => {
                        if let Some(id) = event["toolCallId"].as_str().filter(|s| !s.is_empty()) {
                            if t.turn.tools.insert(id.into()) {
                                t.turn.reopen();
                            }
                        } else {
                            t.turn.invalid = true;
                        }
                    }
                    _ => {}
                }
            }
            "turn.cancel"
                if d["target"] != "queued"
                    && d["turnId"]
                        .as_u64()
                        .is_none_or(|id| id.to_string() == t.turn.id) =>
            {
                t.handoff_ms = None;
                if let Some(live) = &mut t.progress {
                    live.touch(at);
                    live.event.active = false;
                }
            }
            "turn.ended"
                if d["turnId"]
                    .as_u64()
                    .is_some_and(|id| id.to_string() == t.turn.id) =>
            {
                t.handoff_ms = at.filter(|ms| {
                    d["reason"] == "completed"
                        && d["continuation"] == "turn"
                        && *ms > t.turn.start
                        && t.progress.as_ref().is_some_and(|p| p.event.active)
                });
                if let Some(live) = &mut t.progress {
                    live.touch(at);
                    live.event.active = false;
                }
                if d["reason"] == "completed" {
                    t.turn.end = d["time"].as_i64();
                } else {
                    t.turn.reopen();
                }
            }
            _ => {}
        }
    }
    if let Some(t) = active {
        t.record(&mut result);
    }
    if damaged {
        result.activity.clear();
        result.invalidated_ids.clear();
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn rows() -> Vec<Value> {
        vec![
            json!({"agentId":"main","type":"turn.prompt","turnId":2,"origin":{"kind":"user"},"trigger":"normal","time":1000}),
            json!({"agentId":"main","type":"context.append_loop_event","event":{"type":"step.begin","uuid":"step-id","turnId":"2"}}),
            json!({"agentId":"main","type":"llm.request","kind":"loop","model":"kimi-code/concrete"}),
            json!({"agentId":"main","type":"usage.record","usageScope":"turn","model":"__symbolic__","usage":{"output":8}}),
            json!({"agentId":"main","type":"context.append_loop_event","event":{"type":"tool.call","turnId":"2","toolCallId":"call"}}),
            json!({"agentId":"main","type":"context.append_loop_event","event":{"type":"step.end","uuid":"step-id","turnId":"2","usage":{"output":8}}}),
            json!({"agentId":"main","type":"turn.ended","turnId":2,"reason":"completed","time":3000}),
        ]
    }
    fn parse(rows: &[Value]) -> ParseOutcome {
        let text = rows
            .iter()
            .map(Value::to_string)
            .collect::<Vec<_>>()
            .join("\n");
        parse_wire(text.as_bytes(), "session").unwrap()
    }
    #[test]
    fn live_wire_excludes_children_and_stops_on_cancel() {
        let mut data = rows();
        data[3]["time"] = 2000.into();
        let r = parse(&data[..6]);
        assert_eq!(r.activity["session"].sample, Some((8, 2000)));
        assert!(r.activity["session"].active);
        assert!(r.turns.is_empty());
        data[6]["reason"] = "cancelled".into();
        assert!(!parse(&data).activity["session"].active);
        data[6]["agentId"] = "other".into();
        assert!(parse(&data).activity["session"].active);
        data[0]["agentId"] = "other".into();
        assert!(parse(&data).activity.is_empty());
    }

    #[test]
    fn directed_handoff_remains_live_across_turn_ids_without_extra_history() {
        let mut data = rows();
        data[6]["continuation"] = "turn".into();
        let waiting = parse(&data);
        assert!(waiting.activity["session"].active);
        assert_eq!(waiting.activity["session"].start_ms, 3000);
        assert_eq!(waiting.activity["session"].sample, None);
        assert_eq!(waiting.turns.len(), 1);
        data.extend([
            json!({"agentId":"main","type":"turn.prompt","turnId":3,"origin":{"kind":"task"},"trigger":"notify","time":3000}),
            json!({"agentId":"main","type":"context.append_loop_event","event":{"type":"step.begin","uuid":"second","turnId":"3"}}),
            json!({"agentId":"main","type":"usage.record","usageScope":"turn","model":"kimi-k2","usage":{"output":9},"time":4000}),
            json!({"agentId":"main","type":"context.append_loop_event","event":{"type":"step.end","uuid":"second","turnId":"3","usage":{"output":9}}}),
        ]);
        let next = parse(&data);
        assert!(next.activity["session"].active);
        assert_eq!(next.activity["session"].turn_id, "3");
        assert_eq!(next.activity["session"].sample, Some((9, 4000)));
        data.push(json!({"agentId":"main","type":"turn.ended","turnId":3,"reason":"completed","continuation":"background","time":5000}));
        let ended = parse(&data);
        assert!(!ended.activity["session"].active);
        assert_eq!(ended.turns.len(), 1);
        data[6]["continuation"] = "background".into();
        assert!(!parse(&data[..11]).activity["session"].active);
        assert!(parse(&data[7..11]).activity.is_empty());
    }

    #[test]
    fn queued_cancel_leaves_the_active_turn_running() {
        let mut data = rows();
        data[6] =
            json!({"agentId":"main","type":"turn.cancel","turnId":3,"target":"queued","time":3000});
        assert!(parse(&data).activity["session"].active);
        data[6]["target"] = "active".into();
        assert!(parse(&data).activity["session"].active);
        data[6]["turnId"] = 2.into();
        assert!(!parse(&data).activity["session"].active);
    }

    #[test]
    fn legacy_status_replaces_same_message_and_ends() {
        let input = r#"{"timestamp":1780000000,"message":{"type":"TurnBegin","payload":{"user_input":"hi"}}}
{"timestamp":1780000001,"message":{"type":"StatusUpdate","payload":{"message_id":"a","token_usage":{"output":8}}}}
{"timestamp":1780000002.2,"message":{"type":"StatusUpdate","payload":{"message_id":"a","token_usage":{"output":14}}}}"#;
        let live = parse_legacy(input.as_bytes(), "s").unwrap();
        assert_eq!(live.activity["s"].sample, Some((14, 1780000002200)));
        let done = format!(
            "{input}\n{}",
            json!({"timestamp":1780000003,"message":{"type":"TurnEnd"}})
        );
        assert!(!parse_legacy(done.as_bytes(), "s").unwrap().activity["s"].active);
    }

    #[test]
    fn completed_measured_main_agent_turns() {
        let mut rows = rows();
        rows.insert(6, rows[5].clone());
        let result = parse(&rows);
        assert_eq!(result.turns.len(), 1);
        let turn = &result.turns[0];
        assert_eq!(
            (
                turn.generated_tokens,
                turn.requests,
                turn.tool_calls,
                turn.duration_ms
            ),
            (8, Some(1), Some(1), 2000)
        );
        assert_eq!(turn.model, "concrete");
        assert_eq!(turn.reasoning_tokens, None);
        rows.last_mut().unwrap()["reason"] = "cancelled".into();
        assert!(parse(&rows).turns.is_empty());
    }
    #[test]
    fn conflicting_or_unpaired_usage_is_not_a_measured_turn() {
        let mut rows = rows();
        rows[3]["usage"]["output"] = 9.into();
        assert!(parse(&rows).turns.is_empty());
        rows[3]["usage"]["output"] = 8.into();
        rows.insert(6, rows[3].clone());
        assert!(parse(&rows).turns.is_empty());
    }
}

// [INPUT]: Cline extension ui_messages.json and CLI lead-agent *.messages.json.
// [OUTPUT]: Main task activity across retries and separately measured completed extension tasks.
// [POS]: Extension request timestamps mark starts, so patched totals alone cannot give live speed.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use super::{live_inputs::Progress, ms, ParseOutcome, Pending};
use anyhow::Result;
use serde_json::Value;
use std::path::Path;

pub(super) fn parse(path: &Path) -> Result<ParseOutcome> {
    if path
        .file_name()
        .and_then(|s| s.to_str())
        .is_some_and(|n| n.ends_with(".messages.json"))
    {
        let log: Value =
            serde_json::from_reader(std::io::BufReader::new(std::fs::File::open(path)?))?;
        return Ok(parse_cli(&log));
    }
    if path.file_name().is_none_or(|n| n != "ui_messages.json") {
        return Ok(ParseOutcome::default());
    }
    let Some(session) = path
        .parent()
        .and_then(Path::file_name)
        .and_then(|n| n.to_str())
    else {
        return Ok(ParseOutcome::default());
    };
    let rows: Vec<Value> =
        serde_json::from_reader(std::io::BufReader::new(std::fs::File::open(path)?))?;
    Ok(parse_rows(&rows, session))
}

fn parse_cli(log: &Value) -> ParseOutcome {
    let mut result = ParseOutcome::default();
    let (Some(session), Some(rows)) = (log["sessionId"].as_str(), log["messages"].as_array())
    else {
        return result;
    };
    if log
        .get("agent")
        .is_some_and(|agent| agent != "lead" && agent != "main")
    {
        return result;
    }
    let mut progress = None::<Progress>;
    for row in rows {
        let ts = row["ts"].as_i64().or_else(|| ms(&row["ts"]));
        let blocks = row["content"]
            .as_array()
            .map(Vec::as_slice)
            .unwrap_or_default();
        let has = |kind: &str| blocks.iter().any(|block| block["type"] == kind);
        if row["role"] == "user" && has("text") && !has("tool_result") {
            progress = ts.and_then(|time| {
                Progress::start(session, row["id"].as_str().unwrap_or(&time.to_string()), ts)
            });
            continue;
        }
        let Some(live) = &mut progress else { continue };
        live.touch(ts);
        if row["role"] == "assistant" {
            live.model(row["modelInfo"]["id"].as_str());
            live.event.active = has("tool_use") || row["partial"] == true;
            if live.event.active && !row["metrics"].is_null() {
                live.report(
                    row["id"].as_str().unwrap_or(""),
                    row["metrics"]["outputTokens"].as_i64(),
                    ts,
                );
            }
        }
        if row["role"] == "error" || row["cancelled"] == true || row["aborted"] == true {
            live.event.active = false;
        }
    }
    if let Some(live) = progress {
        live.publish(&mut result);
    }
    result
}

fn parse_rows(rows: &[Value], session: &str) -> ParseOutcome {
    let mut result = ParseOutcome::default();
    let mut active = None::<Pending>;
    let mut progress = None::<Progress>;
    for d in rows {
        if d["type"] == "say"
            && (d["say"] == "task"
                || (d["say"] == "user_feedback"
                    && active.as_ref().is_some_and(|t| t.end.is_some())))
        {
            if let Some(t) = active.take() {
                result.record(t, "cline");
            }
            progress = None;
            if let Some(start) = d["ts"].as_i64().filter(|ts| *ts > 0) {
                progress = Progress::start(session, &start.to_string(), Some(start));
                active = Some(Pending {
                    session: session.into(),
                    id: start.to_string(),
                    start,
                    ..Default::default()
                });
            }
            continue;
        }
        let Some(t) = &mut active else { continue };
        // The extension emits the retry or the user's reply before it starts
        // the next API request. A resumable task alone is still paused.
        if d["type"] == "say"
            && matches!(d["say"].as_str(), Some("api_req_retried" | "user_feedback"))
            && progress.as_ref().is_some_and(|p| !p.event.active)
        {
            if let Some(ts) = d["ts"].as_i64() {
                progress = Progress::start(session, &ts.to_string(), Some(ts));
            }
        }
        if let Some(live) = &mut progress {
            live.touch(d["ts"].as_i64());
            if (d["type"] == "ask"
                && matches!(
                    d["ask"].as_str(),
                    Some(
                        "api_req_failed"
                            | "resume_task"
                            | "resume_completed_task"
                            | "mistake_limit_reached"
                    )
                ))
                || (d["type"] == "say"
                    && matches!(d["say"].as_str(), Some("error" | "error_retry")))
                || ((d["ask"] == "completion_result" || d["say"] == "completion_result")
                    && d["partial"] != true)
            {
                live.event.active = false;
            }
        }
        if d["type"] == "say" && d["say"] == "api_req_started" {
            let Some((ts, usage)) = d["ts"].as_i64().zip(
                d["text"]
                    .as_str()
                    .and_then(|s| serde_json::from_str::<Value>(s).ok()),
            ) else {
                if let Some(live) = &mut progress {
                    live.event.active = false;
                }
                t.reopen();
                t.invalid = true;
                continue;
            };
            if ["cancelReason", "streamingFailedMessage", "retryStatus"]
                .iter()
                .any(|k| usage.get(k).is_some_and(|v| !v.is_null()))
            {
                if let Some(live) = &mut progress {
                    live.event.active = false;
                }
                t.reopen();
                t.invalid = true;
                continue;
            }
            let model = d["modelInfo"]["modelId"]
                .as_str()
                .filter(|m| !matches!(*m, "auto" | "unknown" | "default"))
                .unwrap_or("");
            if let Some(live) = &mut progress {
                live.event.active = true;
                live.model(Some(model));
            }
            t.response(&ts.to_string(), model, usage["tokensOut"].as_i64(), None);
        } else if d["type"] == "ask"
            && d["ask"] == "completion_result"
            && (d.get("partial").is_none() || d["partial"] == false)
        {
            t.end = d["ts"].as_i64();
        } else if (d["type"] == "ask"
            && matches!(d["ask"].as_str(), Some("api_req_failed" | "resume_task")))
            || (d["type"] == "say" && d["say"] == "error_retry")
        {
            t.reopen();
            t.invalid = true;
        }
    }
    if let Some(live) = progress {
        live.publish(&mut result);
    }
    if let Some(t) = active {
        result.record(t, "cline");
    }
    // UI messages need not enumerate actual provider tool invocations; the
    // adapter leaves this ancillary count unknown.
    for turn in &mut result.turns {
        turn.tool_calls = None;
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn extension_tracks_pending_requests_and_stops_on_failure_or_completion() {
        let mut rows = vec![
            json!({"type":"say","say":"task","ts":1000}),
            json!({"type":"say","say":"api_req_started","ts":1100,"modelInfo":{"modelId":"claude"},"text":"{}"}),
        ];
        let r = parse_rows(&rows, "s");
        assert!(r.activity["s"].active);
        assert_eq!(r.activity["s"].last_ms, 1100);
        rows[1]["text"] = r#"{"tokensOut":10}"#.into();
        assert_eq!(parse_rows(&rows, "s").activity["s"].sample, None);
        rows.push(json!({"type":"ask","ask":"api_req_failed","ts":1600}));
        assert!(!parse_rows(&rows, "s").activity["s"].active);
        rows[2] = json!({"type":"ask","ask":"completion_result","ts":1700});
        assert!(!parse_rows(&rows, "s").activity["s"].active);
        rows.push(json!({"type":"say","say":"user_feedback","ts":2000}));
        assert_eq!(parse_rows(&rows, "s").activity["s"].start_ms, 2000);
    }

    #[test]
    fn retry_resumes_before_the_next_request_and_pauses_on_a_resume_prompt() {
        // Event order from a local ui_messages.json with two additional calls.
        let mut rows = vec![
            json!({"type":"say","say":"task","ts":1000}),
            json!({"type":"say","say":"api_req_started","ts":1100,"text":"{}"}),
            json!({"type":"ask","ask":"api_req_failed","ts":1200}),
            json!({"type":"say","say":"api_req_retried","ts":1300}),
            json!({"type":"say","say":"api_req_started","ts":1400,"text":"{}"}),
            json!({"type":"say","say":"api_req_started","ts":1500,"text":"{}"}),
            json!({"type":"ask","ask":"mistake_limit_reached","ts":1600}),
            json!({"type":"ask","ask":"resume_task","ts":1700}),
        ];
        let states = (1..=rows.len())
            .map(|n| parse_rows(&rows[..n], "s").activity["s"].active)
            .collect::<Vec<_>>();
        assert_eq!(states, [true, true, false, true, true, true, false, false]);
        rows.push(json!({"type":"say","say":"user_feedback","ts":1800}));
        let resumed = parse_rows(&rows, "s");
        assert!(resumed.activity["s"].active);
        assert_eq!(resumed.activity["s"].start_ms, 1800);
        assert!(resumed.turns.is_empty());
    }

    #[test]
    fn cli_only_tracks_lead_and_distinguishes_tools_from_final_output() {
        let mut log = json!({"agent":"lead","sessionId":"s","messages":[
            {"ts":1000,"role":"user","content":[{"type":"text"}]},
            {"ts":1200,"id":"r","role":"assistant","content":[{"type":"tool_use"}],"metrics":{"outputTokens":20}},
            {"ts":1300,"role":"user","content":[{"type":"tool_result"}]}
        ]});
        let live = parse_cli(&log);
        assert_eq!(live.activity["s"].sample, Some((20, 1200)));
        assert_eq!(live.activity["s"].start_ms, 1000);
        log["messages"][2] = json!({"role":"assistant","ts":1400,"content":[{"type":"text"}]});
        assert!(!parse_cli(&log).activity["s"].active);
        log["agent"] = "child".into();
        assert!(parse_cli(&log).activity.is_empty());
    }
    #[test]
    fn final_ask_closes_a_task_with_measured_requests() {
        let mut rows = vec![
            json!({"type":"say","say":"task","ts":1000}),
            json!({"type":"say","say":"api_req_started","ts":1100,"modelInfo":{"modelId":"claude"},"text":"{\"tokensOut\":10}"}),
            json!({"type":"say","say":"completion_result","ts":1600,"partial":false}),
            json!({"type":"ask","ask":"completion_result","ts":2000}),
        ];
        assert!(parse_rows(&rows[..3], "s").turns.is_empty());
        let r = parse_rows(&rows, "s");
        let t = &r.turns[0];
        assert_eq!(
            (t.generated_tokens, t.duration_ms, t.requests, t.tool_calls),
            (10, 1000, Some(1), None)
        );
        rows[1]["text"] = r#"{"tokensOut":10,"cancelReason":"user_cancelled"}"#.into();
        assert!(parse_rows(&rows, "s").turns.is_empty());
    }
}

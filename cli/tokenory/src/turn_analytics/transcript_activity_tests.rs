// [INPUT]: Minimal local transcript and database snapshots with verified session identity.
// [OUTPUT]: Regression checks for pending, terminal, interrupted, replayed and cached rollout activity.
// [POS]: Parser tests. No live user files or network needed.
use super::*;
use serde_json::json;
use std::fs;

const START: &str = "2026-11-14T00:00:00Z";
const REPLY: &str = "2026-11-14T00:00:01Z";
const LATER: &str = "2026-11-14T00:00:02Z";
const END: &str = "2026-11-14T00:00:03Z";

fn lines(rows: &[Value]) -> String {
    rows.iter()
        .map(Value::to_string)
        .collect::<Vec<_>>()
        .join("\n")
}

fn claude(rows: &[Value]) -> TurnActivity {
    parse_claude_outcome(lines(rows).as_bytes())
        .unwrap()
        .activity
        .remove("s")
        .unwrap()
}

#[test]
fn claude_keeps_live_usage_frozen_during_tool_waits_and_closes_on_final_blocks() {
    let user = json!({"type":"user","sessionId":"s","uuid":"u","timestamp":START,"message":{"content":"input"}});
    let mut rows = vec![user];
    let first = claude(&rows);
    assert!(first.active && first.sample.is_none());
    let tool = json!({"type":"assistant","sessionId":"s","timestamp":REPLY,
        "message":{"id":"r","model":"claude","usage":{"output_tokens":20},"stop_reason":"tool_use",
        "content":[{"type":"tool_use","id":"tool"}]}});
    let mut duplicate = tool.clone();
    duplicate["timestamp"] = LATER.into();
    rows.extend([
        tool,
        duplicate,
        json!({"type":"user","sessionId":"s","timestamp":END,
        "message":{"content":[{"type":"tool_result","tool_use_id":"tool"}]}}),
    ]);
    let active = claude(&rows);
    assert!(active.active);
    assert_eq!(active.sample, Some((20, first.start_ms + 1000)));
    assert_eq!(active.last_ms, first.start_ms + 3000);
    rows.push(
        json!({"type":"assistant","sessionId":"s","timestamp":END,"message":{
        "id":"end","model":"claude","usage":{"output_tokens":5},"stop_reason":"end_turn"}}),
    );
    assert!(!claude(&rows).active);
    rows.push(json!({"type":"user","isSidechain":true,"uuid":"child","sessionId":"s","timestamp":END,"message":{"content":"child"}}));
    assert!(!claude(&rows).active);
    rows.push(json!({"type":"user","sessionId":"s","uuid":"u2","timestamp":END,"message":{"content":"again"}}));
    assert!(claude(&rows).active);
    assert_eq!(claude(&rows).turn_id, "u2");
}

#[test]
fn claude_control_rows_are_not_prompts_and_replayed_terminal_cannot_close_a_continuation() {
    for content in [
        json!("<command-name>/status</command-name>"),
        json!("<local-command-stdout>"),
        json!([{"type":"text","text":"[Request interrupted by user]"}]),
        json!("<task-notification>"),
    ] {
        assert!(!claude(&[json!({"type":"user","uuid":"u","timestamp":START,"sessionId":"s","message":{"content":content}})]).active);
    }
    let end = json!({"type":"assistant","sessionId":"s","timestamp":REPLY,"message":{
        "id":"r","model":"m","usage":{"output_tokens":5},"stop_reason":"end_turn"}});
    let rows = [
        json!({"type":"user","sessionId":"s","uuid":"u","timestamp":START,"message":{"content":"input"}}),
        end.clone(),
        json!({"type":"assistant","sessionId":"s","timestamp":LATER,"message":{
            "id":"r2","model":"m","usage":{"output_tokens":3},"stop_reason":"tool_use"}}),
        end,
    ];
    let active = claude(&rows);
    assert!(active.active);
    assert_eq!(active.sample, Some((8, active.start_ms + 2000)));
}

#[test]
fn claude_resumes_only_on_a_confirmed_main_thread_call_after_notification() {
    let notify = json!({"type":"user","sessionId":"s","uuid":"n","turnOrigin":"task_notification",
        "message":{"content":"<task-notification>"},"timestamp":START});
    let api = json!({"type":"api-request","id":"call","sessionId":"s","querySource":"repl_main_thread",
        "params":{"model":"model"},"timestamp":REPLY});
    let mut rows = vec![notify];
    assert!(!claude(&rows).active);
    let mut child = api.clone();
    child["querySource"] = "agent".into();
    rows.push(child);
    assert!(!claude(&rows).active);
    rows.push(api.clone());
    let resumed = claude(&rows);
    assert!(resumed.active && resumed.sample.is_none());
    assert_eq!(resumed.last_ms, resumed.start_ms + 1000);
    assert_eq!(resumed.model.as_deref(), Some("model"));
    rows.push(json!({"type":"system","sessionId":"s","timestamp":LATER,"subtype":"turn_duration"}));
    rows.push(api);
    assert!(!claude(&rows).active);
}

#[test]
fn devin_follows_the_selected_chain_including_tool_replies_and_cancellation() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("sessions.db");
    let db = Connection::open(&path).unwrap();
    db.execute_batch("CREATE TABLE sessions(id TEXT,working_directory TEXT,main_chain_id INTEGER);
        CREATE TABLE message_nodes(session_id TEXT,node_id INTEGER,parent_node_id INTEGER,chat_message TEXT);
        INSERT INTO sessions VALUES('s','',1);").unwrap();
    for (id, parent, body) in [
        (
            1,
            None,
            json!({"role":"user","metadata":{"created_at":START,"is_user_input":true}}),
        ),
        (
            2,
            Some(1),
            json!({"role":"assistant","metadata":{"created_at":REPLY,"request_id":"a",
             "generation_model":"devin","metrics":{"output_tokens":12},"finish_reason":"tool_calls"}}),
        ),
        (
            3,
            Some(2),
            json!({"role":"tool","metadata":{"created_at":LATER}}),
        ),
        (
            4,
            Some(1),
            json!({"role":"assistant","metadata":{"created_at":END,"request_id":"b",
             "generation_model":"devin","metrics":{"output_tokens":42},"finish_reason":"stop"}}),
        ),
        (
            5,
            Some(3),
            json!({"role":"assistant","metadata":{"created_at":END,"request_id":"c",
            "generation_model":"devin","finish_reason":"error"}}),
        ),
    ] {
        db.execute(
            "INSERT INTO message_nodes VALUES('s',?1,?2,?3)",
            params![id, parent, body.to_string()],
        )
        .unwrap();
    }
    let read = |head: i64| {
        db.execute("UPDATE sessions SET main_chain_id=?1", [head])
            .unwrap();
        parse_devin_outcome(&path)
            .unwrap()
            .activity
            .remove("s")
            .unwrap()
    };
    assert!(read(1).active);
    let active = read(3);
    assert!(active.active);
    assert_eq!(active.sample, Some((12, active.start_ms + 1000)));
    assert_eq!(active.last_ms, active.start_ms + 2000);
    assert!(!read(4).active);
    assert!(!read(5).active);
}

#[test]
fn devin_compaction_needs_a_fresh_request_and_never_creates_a_measured_turn() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("sessions.db");
    let db = Connection::open(&path).unwrap();
    db.execute_batch("CREATE TABLE sessions(id TEXT,working_directory TEXT,main_chain_id INTEGER);
        CREATE TABLE message_nodes(session_id TEXT,node_id INTEGER,parent_node_id INTEGER,chat_message TEXT);
        INSERT INTO sessions VALUES('s','',1);").unwrap();
    let append = |n: i64, d: Value| {
        db.execute(
            "INSERT INTO message_nodes VALUES('s',?1,nullif(?1-1,0),?2)",
            params![n, d.to_string()],
        )
        .unwrap();
        db.execute("UPDATE sessions SET main_chain_id=?1", [n])
            .unwrap();
        let parsed = parse_devin_outcome(&path).unwrap();
        assert!(parsed.turns.is_empty() && parsed.invalidated_ids.is_empty());
        parsed.activity
    };
    let reply = |id: &str, start: &str, end: &str, reason: &str| {
        json!({"role":"assistant","metadata":{"generation_model":"model",
        "request_id":id,"started_generation_at":start,"created_at":end,"finish_reason":reason,"metrics":{"output_tokens":12}}})
    };
    assert!(append(1,json!({"role":"system","metadata":{"created_at":REPLY,"extensions":{"devin-rs/summary":{}}}})).is_empty());
    assert!(append(2, reply("replay", START, REPLY, "tool_calls")).is_empty());
    let live = append(3, reply("new", REPLY, LATER, "tool_calls"));
    assert!(live["s"].active && live["s"].sample.is_none());
    let tools = append(4, json!({"role":"tool","metadata":{"created_at":END}}));
    assert!(tools["s"].active && tools["s"].last_ms > live["s"].last_ms);
    assert!(!append(5, reply("end", LATER, END, "stop"))["s"].active);
}

#[test]
fn opencode_family_distinguishes_pending_tool_cycles_errors_and_stops() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("opencode.db");
    let db = Connection::open(&path).unwrap();
    db.execute_batch("CREATE TABLE session(id TEXT,directory TEXT,parent_id TEXT,revert TEXT);
        CREATE TABLE message(id TEXT,session_id TEXT,time_created INTEGER,data TEXT);
        CREATE TABLE part(id TEXT,message_id TEXT,data TEXT);
        INSERT INTO session VALUES('s','',NULL,NULL),('child','','s',NULL),('reverted','',NULL,'{}');").unwrap();
    let human = json!({"role":"user","time":{"created":1000},"model":{"modelID":"m"}});
    db.execute(
        "INSERT INTO message SELECT 'u',id,1000,?1 FROM session",
        [human.to_string()],
    )
    .unwrap();
    for client in ["opencode", "kilo", "micode"] {
        let read = || {
            let out = parse_opencode_outcome(&path, client).unwrap();
            assert_eq!(out.activity.len(), 1);
            out.activity["s"].clone()
        };
        let waiting = read();
        assert!(waiting.active && waiting.sample.is_none());
        assert_eq!(waiting.model.as_deref(), Some("m"));
        let mut reply = json!({"role":"assistant","parentID":"u","agent":"main","modelID":"m",
                                "time":{"created":1100}});
        let put = |reply: &Value| {
            db.execute("DELETE FROM message WHERE id='a'", []).unwrap();
            db.execute(
                "INSERT INTO message VALUES('a','s',1100,?1)",
                [reply.to_string()],
            )
            .unwrap();
        };
        put(&reply);
        assert!(read().active && read().sample.is_none());
        reply["time"]["completed"] = 1800.into();
        reply["tokens"] = json!({"output":12,"reasoning":3});
        reply["finish"] = "tool-calls".into();
        put(&reply);
        assert!(read().active);
        let scale = if client == "micode" { 1000 } else { 1 };
        assert_eq!(read().sample, Some((15, 1800 * scale)));
        db.execute(
            "INSERT INTO part VALUES('tool','a',?1)",
            [json!({"type":"tool","state":{"time":{"start":1900,"end":2800}}}).to_string()],
        )
        .unwrap();
        let waiting = read();
        assert!(waiting.active);
        assert_eq!(waiting.last_ms, 2800 * scale);
        assert_eq!(waiting.sample, Some((15, 1800 * scale)));
        db.execute("DELETE FROM part", []).unwrap();
        reply["finish"] = "stop".into();
        put(&reply);
        assert!(!read().active);
        reply["error"] = json!({"name":"MessageAbortedError"});
        reply["finish"] = Value::Null;
        put(&reply);
        assert!(!read().active);
        db.execute(
            "INSERT INTO message VALUES('retry','s',2900,?1)",
            [json!({
                "role":"assistant","parentID":"u","agent":"main","time":{"created":2900}
            })
            .to_string()],
        )
        .unwrap();
        let retry = read();
        assert!(retry.active && retry.sample.is_none());
        db.execute("DELETE FROM message WHERE id IN ('a','retry')", [])
            .unwrap();
    }
}

#[test]
fn mimo_only_excludes_imported_prompts_and_background_agents() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("mimocode.db");
    let db = Connection::open(&path).unwrap();
    db.execute_batch(
        "CREATE TABLE session(id TEXT,directory TEXT,parent_id TEXT,revert TEXT);
        CREATE TABLE message(id TEXT,session_id TEXT,time_created INTEGER,data TEXT);
        CREATE TABLE claude_import(session_id TEXT,message_ids TEXT);
        INSERT INTO claude_import VALUES('s','[\"u\"]');
        INSERT INTO session VALUES('s','',NULL,NULL);",
    )
    .unwrap();
    let insert = |id: &str, agent: &str, at: i64| {
        let row = json!({"role":"user","agent":agent,"time":{"created":at},"summary":{}});
        db.execute(
            "INSERT INTO message VALUES(?1,'s',?2,?3)",
            params![id, at, row.to_string()],
        )
        .unwrap();
        parse_opencode_outcome(&path, "micode").unwrap().activity
    };
    assert!(insert("u", "main", 1700000000).is_empty());
    assert!(insert("d", "dream", 1700000001).is_empty());
    assert!(insert("t", "distill", 1700000002).is_empty());
    let live = insert("native", "build", 1700000003);
    assert!(live["s"].active);
    assert_eq!(live["s"].start_ms, 1700000003000);
    assert_eq!(live["s"].turn_id, "native");
}

#[test]
fn kilo_top_level_modes_with_float_timestamps_remain_live_during_tool_calls() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("kilo.db");
    let db = Connection::open(&path).unwrap();
    db.execute_batch(
        "CREATE TABLE session(id TEXT,directory TEXT,parent_id TEXT,revert TEXT);
        CREATE TABLE message(id TEXT,session_id TEXT,time_created INTEGER,data TEXT);
        CREATE TABLE part(id TEXT,message_id TEXT,data TEXT);
        INSERT INTO session VALUES('s','',NULL,NULL),('child','','s',NULL);",
    )
    .unwrap();
    for mode in ["architect", "code", "debug"] {
        db.execute("DELETE FROM message", []).unwrap();
        let prompt = json!({"role":"user","agent":mode,"time":{"created":1700000000123.0}});
        db.execute(
            "INSERT INTO message SELECT 'u',id,1,?1 FROM session",
            [prompt.to_string()],
        )
        .unwrap();
        for finish in ["tool-calls", "stop"] {
            let reply = json!({"role":"assistant","agent":mode,"parentID":"u","modelID":"m","finish":finish,"tokens":{"output":12,"reasoning":3},"time":{"created":1700000000200.0,"completed":1700000001123.0}});
            db.execute(
                "INSERT INTO message SELECT ?1,id,?2,?3 FROM session",
                params![
                    finish,
                    if finish == "stop" { 3 } else { 2 },
                    reply.to_string()
                ],
            )
            .unwrap();
            let out = parse_opencode_outcome(&path, "kilo").unwrap();
            assert_eq!(out.activity.len(), 1);
            assert_eq!(out.activity["s"].active, finish == "tool-calls");
            if finish == "tool-calls" {
                assert_eq!(out.activity["s"].sample, Some((15, 1700000001123)));
            }
        }
    }
}

#[test]
fn opencode_v2_waits_for_idle_and_clears_interrupted_turns() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("opencode.db");
    let db = Connection::open(&path).unwrap();
    db.execute_batch(
        "CREATE TABLE session_v2(id TEXT,directory TEXT,parent_id TEXT,revert TEXT);
        CREATE TABLE session_message(id TEXT,session_id TEXT,type TEXT,seq INTEGER,data TEXT);
        INSERT INTO session_v2 VALUES('s','',NULL,NULL);",
    )
    .unwrap();
    let add = |seq: i64, kind: &str, body: Value| {
        db.execute(
            "INSERT INTO session_message VALUES(?1,'s',?2,?3,?4)",
            params![seq.to_string(), kind, seq, body.to_string()],
        )
        .unwrap();
    };
    let read = || {
        parse_opencode_outcome(&path, "opencode")
            .unwrap()
            .activity
            .remove("s")
            .unwrap()
    };
    add(1, "user", json!({"time":{"created":1000}}));
    add(
        2,
        "assistant",
        json!({"model":{"id":"m"},"time":{"completed":2000},"tokens":{"output":3,"reasoning":1},"content":[]}),
    );
    assert!(read().active);
    assert_eq!(read().sample, Some((4, 2000)));
    add(
        3,
        "idle",
        json!({"time":{"created":3000},"outcome":"interrupted"}),
    );
    assert!(!read().active);
    add(4, "user", json!({"time":{"created":4000}}));
    assert!(read().active && read().sample.is_none());
    add(
        5,
        "idle",
        json!({"time":{"created":5000},"outcome":"succeeded"}),
    );
    assert!(!read().active);
    add(
        6,
        "assistant",
        json!({"model":{"id":"m"},"summary":true,"time":{"created":5100,"completed":5200},"content":[]}),
    );
    assert!(!read().active);
    add(
        7,
        "assistant",
        json!({"model":{"id":"m"},"time":{"created":5300}}),
    );
    let retry = read();
    assert!(retry.active && retry.sample.is_none());
    add(
        8,
        "idle",
        json!({"time":{"created":5400},"outcome":"interrupted"}),
    );
    assert!(!read().active);
}

#[test]
fn opencode_file_storage_observes_the_same_turn_boundaries() {
    let dir = tempfile::tempdir().unwrap();
    let write = |rel: &str, body: Value| {
        let path = dir.path().join(rel);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, body.to_string()).unwrap();
        path
    };
    write("session/p/s.json", json!({"id":"s"}));
    let user = write(
        "message/s/msg_u.json",
        json!({"sessionID":"s","id":"msg_u","role":"user","time":{"created":1000}}),
    );
    let reply = |finish: &str| {
        write(
            "message/s/msg_a.json",
            json!({
        "sessionID":"s","id":"msg_a","parentID":"msg_u","role":"assistant","modelID":"m",
        "tokens":{"output":10,"reasoning":2},"time":{"created":1100,"completed":1500},"finish":finish}),
        )
    };
    let entries = [user, reply("tool-calls")];
    let read = || {
        parse_opencode_legacy(&entries)
            .unwrap()
            .activity
            .remove("s")
            .unwrap()
    };
    assert!(read().active);
    assert_eq!(read().sample, Some((12, 1500)));
    reply("stop");
    assert!(!read().active);
}

fn linked() -> Vec<Value> {
    vec![
        json!({"type":"session","id":"s"}),
        json!({"type":"message","id":"u","parentId":null,"timestamp":START,"message":{"role":"user"}}),
        json!({"type":"message","id":"a","parentId":"u","timestamp":REPLY,
            "message":{"role":"assistant","model":"m","stopReason":"toolUse","usage":{"output":10},
                       "content":[{"type":"toolCall","id":"c"}]}}),
        json!({"type":"message","id":"t","parentId":"a","timestamp":LATER,
            "message":{"role":"toolResult","toolCallId":"c"}}),
    ]
}

#[test]
fn pi_and_openclaw_require_unambiguous_lineage_and_end_on_stop_or_abort() {
    for client in ["pi", "openclaw"] {
        let read = |rows: &[Value]| {
            parse_linked_transcript(lines(rows).as_bytes(), client, None)
                .unwrap()
                .activity
        };
        let mut rows = linked();
        let active = read(&rows)["s"].clone();
        assert!(active.active);
        assert_eq!(active.sample, Some((10, active.start_ms + 1000)));
        assert_eq!(active.last_ms, active.start_ms + 2000);
        for reason in ["stop", "aborted", "error", "length"] {
            rows.push(json!({"type":"message","id":"b","parentId":"t","timestamp":END,
                "message":{"role":"assistant","model":"m","usage":{"output":2},"stopReason":reason}}));
            assert!(!read(&rows)["s"].active);
            rows.pop();
        }
        rows[3]["parentId"] = "u".into();
        assert!(read(&rows).is_empty());
        rows[0]["parentSession"] = "parent.jsonl".into();
        assert!(read(&rows[..2]).is_empty());
    }
}

#[test]
fn linked_retry_needs_a_new_request_after_compaction_but_no_usage() {
    for client in ["pi", "openclaw"] {
        let read = |rows: &[Value]| {
            parse_linked_transcript(lines(rows).as_bytes(), client, None)
                .unwrap()
                .activity
                .remove("s")
                .unwrap()
        };
        let mut rows = linked();
        rows.truncate(2);
        rows.push(
            json!({"type":"message","id":"err","parentId":"u","timestamp":REPLY,
            "message":{"role":"assistant","model":"m","stopReason":"error"}}),
        );
        rows.push(json!({"type":"compaction","id":"compact","parentId":"err","timestamp":LATER}));
        assert!(!read(&rows).active);
        rows.push(json!({"type":"message","id":"retry","parentId":"compact","timestamp":END,
            "message":{"role":"assistant","model":"m","stopReason":"toolUse","content":[{"type":"toolCall","id":"t"}]}}));
        let retry = read(&rows);
        assert!(retry.active && retry.sample.is_none());
        rows.push(json!({"type":"message","id":"result","parentId":"retry","timestamp":"2026-11-14T00:00:04Z",
            "message":{"role":"toolResult","toolCallId":"t"}}));
        assert_eq!(read(&rows).last_ms, retry.start_ms + 4000);
        rows.push(json!({"type":"message","id":"abort","parentId":"result","timestamp":"2026-11-14T00:00:05Z",
            "message":{"role":"assistant","model":"m","stopReason":"aborted"}}));
        assert!(!read(&rows).active);
    }
}

#[test]
fn openclaw_sqlite_skips_children_and_codex_mirrors_and_archives_do_not_go_live() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("openclaw-agent.sqlite");
    let db = Connection::open(&path).unwrap();
    db.execute_batch(
        "CREATE TABLE session_windows(session_id TEXT,session_key TEXT,agent_harness_id TEXT);
        CREATE TABLE transcript_events(session_id TEXT,seq INTEGER,event_json TEXT);
        INSERT INTO session_windows VALUES('s','agent:main:main',NULL);",
    )
    .unwrap();
    let rows = linked();
    for (i, event) in rows.iter().enumerate() {
        db.execute(
            "INSERT INTO transcript_events VALUES('s',?1,?2)",
            params![i, event.to_string()],
        )
        .unwrap();
    }
    assert!(parse_openclaw_turns(&path).unwrap().activity["s"].active);
    db.execute("UPDATE session_windows SET agent_harness_id='codex'", [])
        .unwrap();
    assert!(parse_openclaw_turns(&path).unwrap().activity.is_empty());
    db.execute(
        "UPDATE session_windows SET session_key='agent:main:subagent:x',agent_harness_id=NULL",
        [],
    )
    .unwrap();
    assert!(parse_openclaw_turns(&path).unwrap().activity.is_empty());
    let transcript = dir.path().join("s.jsonl");
    fs::write(&transcript, lines(&rows)).unwrap();
    assert!(parse_openclaw_turns(&transcript).unwrap().activity["s"].active);
    let mut mirror = rows.clone();
    mirror[2]["message"]["idempotencyKey"] = "codex-app-server:thread:turn:assistant".into();
    fs::write(&transcript, lines(&mirror)).unwrap();
    assert!(!parse_openclaw_turns(&transcript).unwrap().activity["s"].active);
    let archive = dir.path().join("s.jsonl.zst");
    fs::write(
        &archive,
        zstd::encode_all(lines(&rows).as_bytes(), 0).unwrap(),
    )
    .unwrap();
    assert!(parse_openclaw_turns(&archive).unwrap().activity.is_empty());
}

#[test]
fn openclaw_rollouts_require_their_own_main_turn_and_do_not_leak_native_codex() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("rollout-2026-11-14-example.jsonl");
    let mut cache = Cache::default();
    let mut read = |rows: &[Value]| {
        fs::write(&path, lines(rows)).unwrap();
        let expected = parse_openclaw_turns(&path).unwrap();
        for _ in 0..2 {
            let cached = cache.read("openclaw", &path).unwrap();
            assert_eq!(cached.activity, expected.activity);
            assert_eq!(cached.turns, expected.turns);
            assert_eq!(cached.invalidated_ids, expected.invalidated_ids);
            assert!(cache.files.is_empty());
        }
        expected.activity
    };
    let mut rows = vec![
        json!({"type":"session_meta","payload":{"id":"s","originator":"openclaw","source":"cli"}}),
        json!({"type":"event_msg","timestamp":START,"payload":{"type":"task_started","turn_id":"t"}}),
        json!({"type":"turn_context","timestamp":START,"payload":{"turn_id":"t","model":"m"}}),
        json!({"type":"event_msg","timestamp":START,"payload":{"type":"user_message","message":"test"}}),
        json!({"type":"token_usage_record","timestamp":REPLY,"payload":{"turn_id":"t","response_id":"r",
              "usage":{"output_tokens":14},"turn_token_usage":{"output_tokens":14}}}),
    ];
    assert!(read(&rows[..3]).is_empty());
    let active = read(&rows)["s"].clone();
    assert!(active.active);
    assert_eq!(active.sample, Some((14, active.start_ms + 1000)));
    rows.push(
        json!({"type":"event_msg","timestamp":END,"payload":{"type":"turn_aborted","turn_id":"t"}}),
    );
    assert!(!read(&rows)["s"].active);
    let mut replayed = rows.clone();
    replayed.extend_from_slice(&rows[1..4]);
    assert!(!read(&replayed)["s"].active);
    replayed.push(json!({"type":"event_msg","timestamp":END,
        "payload":{"type":"task_started","turn_id":"system"}}));
    assert!(!read(&replayed)["s"].active);
    rows.pop();
    let mut direct = rows.clone();
    direct[3] = json!({"type":"response_item","timestamp":START,"payload":{"type":"message","role":"user",
        "internal_chat_message_metadata_passthrough":{"turn_id":"t","content_item_kinds":["user.image"]}}});
    assert!(read(&direct)["s"].active);
    direct[1]["payload"]["turn_attribution"] = json!({"parent_turn_id":"parent"});
    assert!(read(&direct).is_empty());
    rows[0]["payload"]["originator"] = "Codex Desktop".into();
    assert!(read(&rows).is_empty());
    let owned = dir
        .path()
        .join("agent/codex-home/sessions/rollout-test.jsonl");
    fs::create_dir_all(owned.parent().unwrap()).unwrap();
    fs::write(&owned, lines(&rows)).unwrap();
    assert!(parse_openclaw_turns(&owned).unwrap().activity["rollout-test"].active);
    let uuid = "0192f3a4-5b6c-7d8e-9f01-23456789abcd";
    let canonical = owned.with_file_name(format!("rollout-2026-12-13T11-22-33-{uuid}.jsonl"));
    fs::write(&canonical, lines(&rows)).unwrap();
    assert!(parse_openclaw_turns(&canonical)
        .unwrap()
        .activity
        .is_empty());
    rows[0]["payload"]["id"] = uuid.into();
    fs::write(&canonical, lines(&rows)).unwrap();
    assert!(parse_openclaw_turns(&canonical).unwrap().activity[uuid].active);
    rows[0]["payload"]["source"] = json!({"subagent":"worker"});
    fs::write(&owned, lines(&rows)).unwrap();
    assert!(parse_openclaw_turns(&owned).unwrap().activity.is_empty());
}

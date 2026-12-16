// [INPUT]: Isolated worker scans, local ledger rows and main-session progress observations.
// [OUTPUT]: Stable menu ordering, cross-tool and resumed activity, totals, filtering, HUD speed-only parity, Fast provenance, child attribution, expiry and timing regressions.
use super::{report, ActivityBatch, Query, TurnActivity};
use crate::{
    collector::{collect_live_changes, collect_once, persist, DiagnosticCache},
    config::Config,
    db::{put_record, Database},
    queries::Filter,
    usage::UsageRecord,
};
use chrono::DateTime;
use serde_json::{json, Value};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
};

const MAIN: &str = "01912345-1234-7abc-8abc-abcdef123450";
const SECOND: &str = "01912345-1234-7abc-8abc-abcdef123451";
const CHILD: &str = "01912345-1234-7abc-8abc-abcdef123452";

fn ms(time: &str) -> i64 {
    DateTime::parse_from_rfc3339(time)
        .unwrap()
        .timestamp_millis()
}
fn line(path: &Path, value: Value) {
    writeln!(
        fs::OpenOptions::new().append(true).open(path).unwrap(),
        "{value}"
    )
    .unwrap();
}
fn rollout(root: &Path, id: &str, source: Value, kind: &str) -> PathBuf {
    let path = root.join(format!("rollout-2026-11-21T23-59-00-{id}.jsonl"));
    let meta = json!({"type":"session_meta","timestamp":"2026-11-21T23:59:00Z","payload":{
        "id":id,"timestamp":"2026-11-21T23:59:00Z","source":source,"thread_source":kind,"model_provider":"openai"
    }});
    fs::write(&path, format!("{meta}\n")).unwrap();
    path
}
fn begin(path: &Path, turn: &str, time: &str) {
    line(
        path,
        json!({"type":"event_msg","timestamp":time,"payload":{"type":"task_started","turn_id":turn}}),
    );
    line(
        path,
        json!({"type":"turn_context","timestamp":time,"payload":{"turn_id":turn,"model":"unknown-unique-model"}}),
    );
    line(
        path,
        json!({"type":"event_msg","timestamp":time,"payload":{"type":"user_message","message":"Run the task"}}),
    );
}
fn sample(
    path: &Path,
    turn: &str,
    time: &str,
    response: &str,
    (input, output): (i64, i64),
    (total_input, total_output): (i64, i64),
    turn_output: i64,
) {
    line(
        path,
        json!({"type":"token_usage_record","timestamp":time,"payload":{
            "turn_id":turn,"response_id":response,"usage":{"input_tokens":input,"cached_input_tokens":0,"output_tokens":output,"reasoning_output_tokens":0},
            "turn_token_usage":{"output_tokens":turn_output,"reasoning_output_tokens":0}
        }}),
    );
    line(
        path,
        json!({"type":"event_msg","timestamp":time,"payload":{"type":"token_count","info":{
            "last_token_usage":{"input_tokens":input,"cached_input_tokens":0,"output_tokens":output,"reasoning_output_tokens":0},
            "total_token_usage":{"input_tokens":total_input,"cached_input_tokens":0,"output_tokens":total_output,"reasoning_output_tokens":0}
        }}}),
    );
}
fn end(path: &Path, turn: &str, time: &str, duration: i64) {
    line(
        path,
        json!({"type":"event_msg","timestamp":time,"payload":{"type":"task_complete","turn_id":turn,"duration_ms":duration}}),
    );
}
fn snapshot(db: &Database, home: &Path, query: Query, time: &str) -> Value {
    let config = Config {
        home_dir: home.into(),
        ..Config::default()
    };
    serde_json::to_value(report(db, &config, &mut Default::default(), query, ms(time)).unwrap())
        .unwrap()
}
async fn changes(
    db: &mut Database,
    config: &Config,
    cache: &mut DiagnosticCache,
    paths: Vec<PathBuf>,
) {
    let batch = collect_live_changes(config, cache, Some(paths))
        .await
        .unwrap();
    persist(db, batch).unwrap();
}

#[tokio::test]
async fn targeted_appends_refresh_progress_without_repricing_or_retiring_siblings() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let root = home.path().join(".claude/projects/example");
    fs::create_dir_all(&root).unwrap();
    let config = Config {
        home_dir: home.path().into(),
        timezone: "UTC".into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    for id in [MAIN, SECOND] {
        let user = json!({"type":"user","sessionId":id,"uuid":"u","timestamp":"2026-11-21T12:00:00Z",
            "message":{"role":"user","content":"test"}});
        fs::write(root.join(format!("{id}.jsonl")), format!("{user}\n")).unwrap();
    }
    let batch = collect_once(&config, &mut cache).await.unwrap();
    persist(&mut db, batch).unwrap();
    let menu = |db: &Database| {
        snapshot(
            db,
            home.path(),
            Query {
                active_only: true,
                ..Default::default()
            },
            "2026-11-21T12:00:15Z",
        )
    };
    let initial = menu(&db);
    assert_eq!(initial["total"], 2);
    assert!(initial["sessions"][0]["cost"].is_null());
    let file = root.join(format!("{MAIN}.jsonl"));
    line(
        &file,
        json!({"type":"assistant","sessionId":MAIN,"uuid":"a","requestId":"first","timestamp":"2026-11-21T12:00:02Z",
        "message":{"role":"assistant","id":"a","model":"claude-sonnet-4","stop_reason":"tool_use",
        "content":[{"type":"tool_use","id":"call"}],"usage":{"input_tokens":50,"output_tokens":10}}}),
    );
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    let first = menu(&db);
    assert_eq!(first["total"], 2);
    assert_eq!(first["sessions"][0]["tokens"], 60);
    assert_eq!(first["sessions"][0]["speed"], 5.);
    let version = db.conversations.version;
    line(
        &file,
        json!({"type":"user","sessionId":MAIN,"uuid":"b","timestamp":"2026-11-21T12:00:08Z",
        "message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"call"}]}}),
    );
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    let waiting = menu(&db);
    assert!(db.conversations.version > version);
    assert_eq!(waiting["revision"], first["revision"]);
    assert_eq!(waiting["sessions"][0]["speed"], 5.);
    assert_eq!(waiting["sessions"][0]["lastMs"], ms("2026-11-21T12:00:08Z"));
    line(
        &file,
        json!({"type":"assistant","sessionId":MAIN,"uuid":"c","requestId":"last","timestamp":"2026-11-21T12:00:10Z",
        "message":{"role":"assistant","id":"c","model":"claude-sonnet-4","stop_reason":"end_turn",
        "content":[{"type":"text","text":"done"}],"usage":{"input_tokens":20,"output_tokens":10}}}),
    );
    changes(&mut db, &config, &mut cache, vec![file]).await;
    let closed = menu(&db);
    assert_eq!(closed["total"], 1);
    assert_eq!(closed["sessions"][0]["id"], SECOND);
    let list = snapshot(&db, home.path(), Query::default(), "2026-11-21T12:00:15Z");
    assert_eq!(list["sessions"][0]["id"], SECOND);
    assert_eq!(list["sessions"][1]["id"], MAIN);
    assert_eq!(list["sessions"][1]["tokens"], 90);
    assert!(list["sessions"][1]["expiresMs"].is_null());
}

#[tokio::test]
async fn running_turn_updates_then_completion_and_cross_midnight_keep_same_session() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let root = home.path().join(".codex/sessions");
    fs::create_dir_all(&root).unwrap();
    let file = rollout(&root, MAIN, json!("cli"), "user");
    begin(&file, "turn-a", "2026-11-21T23:59:50Z");
    let config = Config {
        home_dir: home.path().into(),
        timezone: "UTC".into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    let batch = collect_once(&config, &mut cache).await.unwrap();
    persist(&mut db, batch).unwrap();
    let active = || Query {
        active_only: true,
        ..Default::default()
    };
    let detail = || Query {
        thread_id: Some(MAIN.into()),
        ..Default::default()
    };
    let initial = snapshot(&db, home.path(), active(), "2026-11-21T23:59:51Z");
    assert_eq!(initial["sessions"].as_array().unwrap().len(), 1);
    assert_eq!(initial["sessions"][0]["tokens"], 0);
    assert!(initial["sessions"][0]["speed"].is_null());
    sample(
        &file,
        "turn-a",
        "2026-11-21T23:59:55Z",
        "r1",
        (100, 10),
        (100, 10),
        10,
    );
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    let first = snapshot(&db, home.path(), detail(), "2026-11-21T23:59:56Z");
    assert_eq!(first["sessions"][0]["tokens"], 110);
    assert_eq!(first["turns"][0]["status"], "active");
    assert_eq!(first["turns"][0]["speed"], 2.0);
    assert_eq!(first["turns"][0]["reportedMs"], ms("2026-11-21T23:59:55Z"));
    sample(
        &file,
        "turn-a",
        "2026-11-22T00:00:00Z",
        "r2",
        (200, 10),
        (300, 20),
        20,
    );
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    let running = snapshot(&db, home.path(), detail(), "2026-11-22T00:00:01Z");
    assert_eq!(running["sessions"][0]["tokens"], 320);
    assert_eq!(running["turns"][0]["requests"], 2);
    assert_eq!(running["turns"][0]["speed"], 2.0);
    assert_eq!(running["turns"][0]["partial"], true);
    assert!(running["turns"][0]["cost"].is_null());
    let page = snapshot(
        &db,
        home.path(),
        Query {
            thread_id: Some(MAIN.into()),
            turn_id: Some("turn-a".into()),
            ..Default::default()
        },
        "2026-11-22T00:00:01Z",
    );
    assert_eq!(page["details"].as_array().unwrap().len(), 2);
    assert!(page["details"]
        .as_array()
        .unwrap()
        .iter()
        .all(|row| row["metadata"]["codexTurnId"] == "turn-a"));
    end(&file, "turn-a", "2026-11-22T00:00:02Z", 12_000);
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    let finished = snapshot(&db, home.path(), detail(), "2026-11-22T00:00:03Z");
    assert_eq!(finished["turns"][0]["status"], "completed");
    assert!((finished["turns"][0]["speed"].as_f64().unwrap() - 20.0 / 12.0).abs() < 1e-9);
    assert!(
        snapshot(&db, home.path(), active(), "2026-11-22T00:00:03Z")["sessions"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    begin(&file, "turn-b", "2026-11-22T00:00:10Z");
    sample(
        &file,
        "turn-b",
        "2026-11-22T00:00:15Z",
        "r3",
        (50, 5),
        (350, 25),
        5,
    );
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    let next = snapshot(&db, home.path(), detail(), "2026-11-22T00:00:16Z");
    assert_eq!(next["sessions"][0]["tokens"], 375);
    assert_eq!(next["sessions"][0]["turnCount"], 2);
    assert_eq!(next["turns"][0]["id"], "turn-b");
    assert_eq!(next["turns"][0]["speed"], 1.0);
    let filtered = snapshot(
        &db,
        home.path(),
        Query {
            filter: Filter {
                from: Some("2026-11-22".into()),
                to: Some("2026-11-22".into()),
                ..Default::default()
            },
            ..Default::default()
        },
        "2026-11-22T00:00:16Z",
    );
    assert_eq!(
        filtered["sessions"][0]["tokens"], 375,
        "date discovers the session without truncating its lifetime total"
    );
}

#[tokio::test]
async fn an_older_copy_cannot_revive_an_interrupted_turn_but_a_later_retry_can() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let root = home.path().join(".claude/projects");
    let config = Config {
        home_dir: home.path().into(),
        timezone: "UTC".into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    let now = chrono::Utc::now();
    let at = |ago| (now - chrono::Duration::seconds(ago)).to_rfc3339();
    let original = root.join("one").join(format!("{MAIN}.jsonl"));
    let copy = root.join("two").join(format!("{MAIN}.jsonl"));
    for path in [&original, &copy] {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let user = json!({"type":"user","uuid":"a","sessionId":MAIN,"timestamp":at(20),"message":{"role":"user","content":"task"}});
        fs::write(path, format!("{user}\n")).unwrap();
    }
    let menu = |db: &Database| {
        snapshot(
            db,
            home.path(),
            Query {
                active_only: true,
                ..Default::default()
            },
            &at(0),
        )["total"]
            .as_u64()
            .unwrap()
    };
    let initial = collect_once(&config, &mut cache).await.unwrap();
    persist(&mut db, initial).unwrap();
    assert_eq!(menu(&db), 1);
    line(
        &original,
        json!({"type":"system","subtype":"turn_aborted","sessionId":MAIN,"timestamp":at(10)}),
    );
    changes(&mut db, &config, &mut cache, vec![original.clone()]).await;
    assert_eq!(menu(&db), 0);
    changes(&mut db, &config, &mut cache, vec![copy]).await;
    assert_eq!(
        menu(&db),
        0,
        "a stale copy should not reopen the aborted task"
    );
    line(
        &original,
        json!({"type":"user","uuid":"b","sessionId":MAIN,"timestamp":at(2),"message":{"role":"user","content":"retry"}}),
    );
    changes(&mut db, &config, &mut cache, vec![original]).await;
    assert_eq!(menu(&db), 1);
}

#[tokio::test]
async fn openclaw_codex_recovery_keeps_its_tool_identity_and_rejects_unrelated_parents() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let root = home.path().join(".codex/sessions");
    fs::create_dir_all(&root).unwrap();
    let file = root.join(format!("rollout-2026-11-21T23-59-00-{MAIN}.jsonl"));
    let meta = json!({"type":"session_meta","timestamp":"2026-11-21T23:59:00Z",
        "payload":{"id":MAIN,"source":"cli","thread_source":"user","originator":"OpenClaw","model_provider":"openai"}});
    fs::write(&file, format!("{meta}\n")).unwrap();
    begin(&file, "user", "2026-11-21T23:59:01Z");
    end(&file, "user", "2026-11-21T23:59:06Z", 5000);
    let start = |id: &str, at: &str, parent: &str| {
        line(
            &file,
            json!({"type":"event_msg","timestamp":at,"payload":{
                "type":"task_started","turn_id":id,
                "turn_attribution":{"turn_id":id,"root_turn_id":parent,"parent_turn_id":parent,"turn_trigger":"goal"}
            }}),
        )
    };
    let config = Config {
        home_dir: home.path().into(),
        timezone: "UTC".into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    let menu = |db: &Database| {
        snapshot(
            db,
            home.path(),
            Query {
                active_only: true,
                ..Default::default()
            },
            "2026-11-22T00:01:00Z",
        )
    };
    start("other", "2026-11-21T23:59:07Z", "unknown");
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    assert_eq!(menu(&db)["total"], 0);
    start("resume", "2026-11-21T23:59:10Z", "user");
    line(
        &file,
        json!({"type":"turn_context","timestamp":"2026-11-21T23:59:10Z",
        "payload":{"turn_id":"resume","model":"gpt-5.2-codex"}}),
    );
    sample(
        &file,
        "resume",
        "2026-11-21T23:59:13Z",
        "r1",
        (50, 15),
        (50, 15),
        15,
    );
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    let active = menu(&db);
    assert_eq!(active["total"], 1);
    assert_eq!(active["sessions"][0]["client"], "openclaw");
    assert_eq!(active["sessions"][0]["tokens"], 65);
    assert_eq!(active["sessions"][0]["speed"], 5.);
    end(&file, "resume", "2026-11-21T23:59:15Z", 5000);
    changes(&mut db, &config, &mut cache, vec![file]).await;
    assert_eq!(menu(&db)["total"], 0);
}

#[tokio::test]
async fn codex_recovery_reuses_the_conversation_but_never_creates_an_extra_user_turn() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let root = home.path().join(".codex/sessions");
    fs::create_dir_all(&root).unwrap();
    let file = rollout(&root, MAIN, json!("vscode"), "user");
    let config = Config {
        home_dir: home.path().into(),
        timezone: "UTC".into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    begin(&file, "user", "2026-11-21T23:59:50Z");
    sample(
        &file,
        "user",
        "2026-11-21T23:59:52Z",
        "first",
        (50, 10),
        (50, 10),
        10,
    );
    line(
        &file,
        json!({"type":"event_msg","timestamp":"2026-11-21T23:59:56Z",
        "payload":{"type":"turn_aborted","turn_id":"user"}}),
    );
    let initial = collect_once(&config, &mut cache).await.unwrap();
    persist(&mut db, initial).unwrap();
    let read = |db: &Database, q: Value| {
        serde_json::to_value(
            report(
                db,
                &config,
                &mut Default::default(),
                serde_json::from_value(q).unwrap(),
                ms("2026-11-22T00:01:00Z"),
            )
            .unwrap(),
        )
        .unwrap()
    };
    let menu = |db: &Database| read(db, json!({"activeOnly":true}));
    assert_eq!(menu(&db)["total"], 0);
    let resume = |id: &str, trigger: &str, root: &str, parent: Option<&str>, at: &str| {
        line(
            &file,
            json!({"type":"event_msg","timestamp":at,"payload":{
              "type":"task_started","turn_id":id,"root_turn_id":root,
              "turn_attribution":{"turn_trigger":trigger,"turn_id":id,"root_turn_id":root,"parent_turn_id":parent}
            }}),
        );
        line(
            &file,
            json!({"type":"turn_context","timestamp":at,"payload":{"turn_id":id,"model":"test-model"}}),
        );
    };
    resume(
        "recovered",
        "daemon_recovery",
        "user",
        None,
        "2026-11-22T00:00:01Z",
    );
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    let running = menu(&db);
    assert_eq!(running["total"], 1);
    assert_eq!(running["sessions"][0]["turnCount"], 1);
    assert_eq!(running["sessions"][0]["tokens"], 60);
    assert!(running["sessions"][0]["speed"].is_null());
    assert_eq!(
        running["sessions"],
        read(
            &db,
            json!({"filter":{"from":"2026-11-22","model":"test-model"}})
        )["sessions"]
    );
    assert_eq!(read(&db, json!({"filter":{"model":"other"}}))["total"], 0);
    sample(
        &file,
        "recovered",
        "2026-11-22T00:00:03Z",
        "second",
        (32, 16),
        (82, 26),
        16,
    );
    line(
        &file,
        json!({"type":"response_item","timestamp":"2026-11-22T00:00:23Z","payload":{"type":"function_call_output","call_id":"tool"}}),
    );
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    let detail = read(&db, json!({"threadId":MAIN}));
    assert_eq!(menu(&db)["sessions"], detail["sessions"]);
    assert_eq!(detail["sessions"][0]["tokens"], 108);
    assert_eq!(detail["sessions"][0]["speed"], 8.);
    assert_eq!(detail["sessions"][0]["lastMs"], ms("2026-11-22T00:00:23Z"));
    assert_eq!(detail["turns"][0]["id"], "recovered");
    assert_eq!(detail["turns"][0]["status"], "active");
    assert_eq!(detail["turns"][1]["status"], "aborted");
    assert_eq!(
        read(&db, json!({"threadId":MAIN,"turnId":"recovered"}))["details"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    end(&file, "recovered", "2026-11-22T00:00:24Z", 23000);
    resume("goal", "goal", "user", Some("user"), "2026-11-22T00:00:25Z");
    resume("next", "goal", "user", Some("goal"), "2026-11-22T00:00:26Z");
    changes(&mut db, &config, &mut cache, vec![file.clone()]).await;
    assert_eq!(
        read(&db, json!({"threadId":MAIN}))["turns"][0]["id"],
        "next"
    );
    end(&file, "next", "2026-11-22T00:00:29Z", 3000);
    resume(
        "not-owned",
        "goal",
        "foreign",
        Some("foreign"),
        "2026-11-22T00:00:35Z",
    );
    resume(
        "other",
        "background",
        "user",
        Some("user"),
        "2026-11-22T00:00:36Z",
    );
    changes(&mut db, &config, &mut cache, vec![file]).await;
    assert_eq!(menu(&db)["total"], 0);
    let closed = read(&db, json!({"threadId":MAIN}));
    assert_eq!(closed["sessions"][0]["tokens"], 108);
    assert_eq!(closed["sessions"][0]["turnCount"], 1);
    assert_eq!(
        db.connection
            .query_row("SELECT count(*) FROM codex_main_turn_starts", [], |row| row
                .get::<_, i64>(0))
            .unwrap(),
        1
    );
}

#[tokio::test]
async fn concurrent_sessions_abort_expiry_and_child_exclusion() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let root = home.path().join(".codex/sessions");
    fs::create_dir_all(&root).unwrap();
    let a = rollout(&root, MAIN, json!("cli"), "user");
    let b = rollout(&root, SECOND, json!("cli"), "user");
    let child = rollout(
        &root,
        CHILD,
        json!({"subagent":{"thread_spawn":{"parent_thread_id":MAIN,"depth":1}}}),
        "subagent",
    );
    begin(&a, "a", "2026-11-21T23:59:50Z");
    begin(&b, "b", "2026-11-21T23:59:51Z");
    begin(&child, "child", "2026-11-21T23:59:52Z");
    sample(
        &a,
        "a",
        "2026-11-21T23:59:55Z",
        "a1",
        (100, 10),
        (100, 10),
        10,
    );
    sample(
        &b,
        "b",
        "2026-11-21T23:59:56Z",
        "b1",
        (200, 20),
        (200, 20),
        20,
    );
    sample(
        &child,
        "child",
        "2026-11-21T23:59:57Z",
        "c1",
        (300, 30),
        (300, 30),
        30,
    );
    let config = Config {
        home_dir: home.path().into(),
        timezone: "UTC".into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    persist(&mut db, collect_once(&config, &mut cache).await.unwrap()).unwrap();
    let active = || Query {
        active_only: true,
        ..Default::default()
    };
    let list = snapshot(&db, home.path(), active(), "2026-11-21T23:59:58Z");
    let sessions = list["sessions"].as_array().unwrap();
    assert_eq!(sessions.len(), 2);
    assert!(sessions.iter().all(|s| s["id"] != CHILD));
    let speed_only: Query =
        serde_json::from_value(json!({"activeOnly":true,"speedOnly":true})).unwrap();
    let minimal = snapshot(&db, home.path(), speed_only, "2026-11-21T23:59:58Z");
    assert_eq!(minimal["total"], 2);
    for (row, full) in minimal["sessions"].as_array().unwrap().iter().zip(sessions) {
        for key in ["id", "client", "speed", "expiresMs", "children", "fast"] {
            assert_eq!(row[key], full[key], "{key}");
        }
        assert_eq!(row["records"], 0);
        assert!(row["title"].is_null() && row["cost"].is_null());
    }
    assert_eq!(minimal["sessions"][0]["children"][0]["id"], CHILD);
    assert_eq!(minimal["sessions"][0]["children"][0]["speed"], 6.);
    assert_eq!(minimal["sessions"][0]["fast"], false);
    line(
        &a,
        json!({"type":"event_msg","timestamp":"2026-11-21T23:59:59Z","payload":{"type":"turn_aborted","turn_id":"a"}}),
    );
    changes(&mut db, &config, &mut cache, vec![a.clone()]).await;
    let list = snapshot(&db, home.path(), active(), "2026-11-22T00:00:00Z");
    assert_eq!(list["sessions"].as_array().unwrap().len(), 1);
    assert_eq!(list["sessions"][0]["id"], SECOND);
    let aborted = snapshot(
        &db,
        home.path(),
        Query {
            thread_id: Some(MAIN.into()),
            ..Default::default()
        },
        "2026-11-22T00:00:00Z",
    );
    assert_eq!(aborted["turns"][0]["status"], "aborted");
    assert!(
        snapshot(&db, home.path(), active(), "2026-11-22T00:09:57Z")["sessions"]
            .as_array()
            .unwrap()
            .is_empty()
    );
}

#[tokio::test]
async fn old_priced_rows_gain_attribution_without_changing_archived_price_or_savings() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let root = home.path().join(".codex/sessions");
    fs::create_dir_all(&root).unwrap();
    let file = rollout(&root, MAIN, json!("cli"), "user");
    begin(&file, "turn-a", "2026-11-21T23:59:50Z");
    sample(
        &file,
        "turn-a",
        "2026-11-21T23:59:55Z",
        "r1",
        (100, 10),
        (100, 10),
        10,
    );
    let config = Config {
        home_dir: home.path().into(),
        timezone: "UTC".into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    persist(&mut db, collect_once(&config, &mut cache).await.unwrap()).unwrap();
    let (body, key): (String, String) = db
        .connection
        .query_row(
            "SELECT body,item_key FROM usage_records WHERE client='codex'",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    let mut old: UsageRecord = serde_json::from_str(&body).unwrap();
    old.metadata.as_object_mut().unwrap().remove("codexTurnId");
    old.metadata
        .as_object_mut()
        .unwrap()
        .remove("codexReportedMs");
    old.estimated_cost_usd = Some(3.25);
    old.cost_basis = Some("historical quote".into());
    old.price_snapshot_id = Some("historical-snapshot".into());
    old.cache_savings_usd = Some(0.37);
    old.timezone = Some("America/Los_Angeles".into());
    put_record(&db.connection, "local", "", &old).unwrap();
    db.connection.execute("INSERT INTO cache_savings_history(source,batch_id,item_key,usd) VALUES('local','',?1,0.37)",[&key]).unwrap();
    db.persisted_records = None;
    changes(&mut db, &config, &mut cache, vec![file]).await;
    let body: String = db
        .connection
        .query_row(
            "SELECT body FROM usage_records WHERE item_key=?1",
            [&key],
            |r| r.get(0),
        )
        .unwrap();
    let updated: UsageRecord = serde_json::from_str(&body).unwrap();
    assert_eq!(updated.metadata["codexTurnId"], "turn-a");
    assert_eq!(
        updated.metadata["codexReportedMs"],
        ms("2026-11-21T23:59:55Z")
    );
    assert_eq!(updated.estimated_cost_usd, old.estimated_cost_usd);
    assert_eq!(updated.cost_basis.as_deref(), Some("historical quote"));
    assert_eq!(
        updated.price_snapshot_id.as_deref(),
        Some("historical-snapshot")
    );
    assert_eq!(updated.cache_savings_usd, Some(0.37));
    assert_eq!(updated.timezone.as_deref(), Some("America/Los_Angeles"));
    let saving: f64 = db
        .connection
        .query_row(
            "SELECT usd FROM cache_savings_history WHERE item_key=?1",
            [&key],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(saving, 0.37);
}

fn add_usage(db: &Database, client: &str, id: &str, day: &str, n: i64, metadata: Value) {
    let record = UsageRecord {
        key: format!("{client}:{id}:{n}"),
        client: client.into(),
        provider: "provider".into(),
        model: "test-model".into(),
        date: day.into(),
        timezone: Some("UTC".into()),
        timestamp_ms: Some(ms(&format!("{day}T01:00:00Z")) + n),
        session_id: Some(id.into()),
        tokens: crate::usage::Tokens {
            input: n,
            ..Default::default()
        },
        requests: Some(1),
        source_cost_usd: None,
        estimated_cost_usd: (n != 1).then_some(n as f64 / 100.),
        cost_basis: None,
        price_snapshot_id: None,
        metadata,
        cache_savings_usd: None,
    };
    put_record(&db.connection, "local", "", &record).unwrap();
    db.connection
        .execute(
            "INSERT OR IGNORE INTO coverage_choices(date,client,source,batch_id)
        VALUES(?1,?2,'local','')",
            [day, client],
        )
        .unwrap();
}

#[test]
fn progress_is_scoped_to_the_tool_and_never_uses_average_speed_as_live_speed() {
    let tmp = tempfile::tempdir().unwrap();
    let mut db = Database::open(tmp.path()).unwrap();
    let start = ms("2026-11-21T12:00:00Z");
    let event = TurnActivity {
        fast: false,
        turn_id: "current".into(),
        start_ms: start,
        last_ms: start + 6000,
        model: Some("new-model".into()),
        sample: Some((40, start + 4000)),
        active: true,
    };
    let mut evidence = ActivityBatch::new();
    for client in crate::turn_analytics::COLLECTED_CLIENTS {
        let outcome = evidence.entry(client.as_str()).or_default();
        outcome.observe(MAIN, event.clone());
    }
    evidence
        .get_mut("claude")
        .unwrap()
        .activity
        .get_mut(MAIN)
        .unwrap()
        .sample = None;
    evidence
        .get_mut("antigravity")
        .unwrap()
        .observe(CHILD, event.clone());
    db.connection.execute(
        "INSERT INTO antigravity_subagent_spawns(client,child_id,parent_id) VALUES('antigravity',?1,?2)",
        [CHILD, MAIN],
    ).unwrap();
    add_usage(&db, "claude", MAIN, "2026-11-20", 20, json!({}));
    add_usage(&db, "claude", MAIN, "2026-11-21", 50, json!({}));
    add_usage(&db, "pi", MAIN, "2026-11-21", 99, json!({}));
    let old = json!({"sessionId": MAIN, "startMs": start - 2000, "durationMs": 1000, "generatedTokens": 30});
    db.connection.execute("INSERT INTO codex_turns(id,client,date,body,model) VALUES('old','claude','2026-11-21',?1,'old-model')",[old.to_string()]).unwrap();
    db.conversations.record_other(evidence, false, &[]);
    let read = |q: Value, time| snapshot(&db, tmp.path(), serde_json::from_value(q).unwrap(), time);
    let now = "2026-11-21T12:00:07Z";
    let menu = read(json!({"activeOnly":true}), now);
    assert_eq!(menu["total"], 13);
    assert_eq!(read(json!({}), now)["sessions"], menu["sessions"]);
    let selected = read(json!({"threadClient":"claude","threadId":MAIN}), now);
    let thread = &selected["sessions"][0];
    assert_eq!(thread["tokens"], 70);
    assert_eq!(thread["speed"], Value::Null);
    assert_eq!(thread["averageSpeed"], 30.0);
    assert_eq!(thread["model"], "new-model");
    assert_eq!(thread["expiresMs"], start + 606000);
    assert_eq!(selected["details"].as_array().unwrap().len(), 2);
    let no_usage = read(json!({"threadClient":"gemini","threadId":MAIN}), now);
    assert_eq!(no_usage["sessions"][0]["records"], 0);
    assert_eq!(no_usage["sessions"][0]["cost"], Value::Null);
    let pi = read(json!({"filter":{"client":"pi"}}), now);
    assert_eq!(pi["total"], 1);
    assert_eq!(pi["sessions"][0]["speed"], 10.0);
    assert_eq!(pi["sessions"][0]["tokens"], 99);
    assert_eq!(
        read(
            json!({"filter":{"client":"cline","model":"new-model"}}),
            now
        )["total"],
        1
    );
    for filter in [
        json!({"from":"2026-11-23"}),
        json!({"provider":"not-present"}),
        json!({"source":"external"}),
    ] {
        assert_eq!(read(json!({"filter": filter}), now)["total"], 0);
    }
    assert_eq!(
        read(json!({"activeOnly":true}), "2026-11-21T12:10:06Z")["total"],
        0
    );
    assert_eq!(
        read(json!({"activeOnly":true}), "2026-11-21T11:59:59Z")["total"],
        0
    );
    let mut update = ActivityBatch::new();
    update.entry("pi").or_default().observe(
        MAIN,
        TurnActivity {
            active: false,
            ..event
        },
    );
    let version = db.conversations.version;
    db.conversations.record_other(update, true, &[]);
    assert!(db.conversations.version > version);
    let live: Query = serde_json::from_value(json!({"activeOnly":true})).unwrap();
    let current = snapshot(&db, tmp.path(), live, now);
    assert_eq!(current["total"], 12);
    assert!(!current["sessions"]
        .as_array()
        .unwrap()
        .iter()
        .any(|s| s["client"] == "pi"));
}

#[test]
fn session_identity_filters_price_coverage_and_paging_are_tool_scoped() {
    let tmp = tempfile::tempdir().unwrap();
    let db = Database::open(tmp.path()).unwrap();
    let day = "2026-11-20";
    let next = "2026-11-21";
    for n in 1..=21 {
        add_usage(
            &db,
            "claude",
            MAIN,
            if n == 1 { day } else { next },
            n,
            json!({}),
        );
    }
    add_usage(
        &db,
        "claude",
        MAIN,
        next,
        900,
        json!({"claudeSubagent":{"id":"child"}}),
    );
    add_usage(&db, "claude", MAIN, "2026-11-22", 999, json!({}));
    db.connection
        .execute("DELETE FROM coverage_choices WHERE date='2026-11-22'", [])
        .unwrap();
    add_usage(&db, "antigravity", MAIN, next, 100, json!({}));
    add_usage(&db, "antigravity", CHILD, next, 901, json!({}));
    db.connection
        .execute(
            "INSERT INTO antigravity_subagent_spawns(client,child_id,parent_id)
        VALUES('antigravity',?1,?2)",
            [CHILD, MAIN],
        )
        .unwrap();
    for (client, id) in [
        ("warp", "warp-aggregate-account"),
        ("mux", "workspace"),
        ("reasonix", "reasonix-stats:file"),
        ("cursor", "cursor-account-2026-11-20"),
        ("opencode", "unknown"),
        ("copilot", "unknown-session"),
        ("pi", ""),
    ] {
        add_usage(&db, client, id, day, 700, json!({}));
    }
    let titles = tmp.path().join(".gemini/antigravity");
    fs::create_dir_all(&titles).unwrap();
    let index = rusqlite::Connection::open(titles.join("conversation_summaries.db")).unwrap();
    index
        .execute(
            "CREATE TABLE conversation_summaries(conversation_id TEXT,title TEXT)",
            [],
        )
        .unwrap();
    index
        .execute(
            "INSERT INTO conversation_summaries VALUES(?1,'A Named Chat')",
            [MAIN],
        )
        .unwrap();
    let read = |query: Value| {
        snapshot(
            &db,
            tmp.path(),
            serde_json::from_value(query).unwrap(),
            "2026-11-22T01:00:00Z",
        )
    };
    let all = read(json!({}));
    assert_eq!(all["total"], 2);
    assert_eq!(all["sessions"][0]["client"], "antigravity");
    assert_eq!(all["sessions"][0]["tokens"], 100);
    assert_eq!(all["sessions"][0]["speed"], Value::Null);
    assert_eq!(read(json!({"activeOnly":true}))["total"], 0);
    assert_eq!(read(json!({"search":"named chat"}))["total"], 1);
    assert_eq!(read(json!({"search":MAIN}))["total"], 2);
    assert_eq!(read(json!({"filter":{"provider":"other"}}))["total"], 0);
    assert_eq!(read(json!({"filter":{"source":"tokens-ci"}}))["total"], 0);
    let scoped = read(json!({"filter":{"from":day,"to":day,"client":"claude"}}));
    assert_eq!(scoped["total"], 1);
    assert_eq!(scoped["sessions"][0]["tokens"], 231);
    assert_eq!(scoped["sessions"][0]["records"], 21);
    assert_eq!(scoped["sessions"][0]["partial"], true);
    assert!((scoped["sessions"][0]["cost"].as_f64().unwrap() - 2.30).abs() < 1e-8);
    let opened =
        read(json!({"threadId":MAIN,"threadClient":"claude","filter":{"client":"copilot"}}));
    assert_eq!(opened["details"].as_array().unwrap().len(), 20);
    let last = read(json!({"threadId":MAIN,"threadClient":"claude","offset":20}));
    assert_eq!(last["details"].as_array().unwrap().len(), 1);
    assert_eq!(
        read(json!({"threadId":CHILD,"threadClient":"antigravity"}))["total"],
        0
    );
    assert_eq!(read(json!({"threadId":MAIN}))["total"], 0);
}

#[test]
fn session_timing_uses_verified_turns_without_manufacturing_priced_matches() {
    let tmp = tempfile::tempdir().unwrap();
    let db = Database::open(tmp.path()).unwrap();
    let day = "2026-11-21";
    for client in [
        "gemini",
        "devin-cli",
        "opencode",
        "pi",
        "copilot",
        "antigravity-cli",
        "kimi",
        "qwen",
        "openclaw",
        "cline",
        "kilo",
        "micode",
    ] {
        add_usage(&db, client, MAIN, day, 50, json!({}));
    }
    for (i, client, duration, output) in [
        (1, "gemini", 1000, 20),
        (2, "gemini", 3000, 30),
        (3, "pi", 500, 70),
    ] {
        let body = json!({"sessionId":MAIN,"durationMs":duration,"generatedTokens":output,"startMs":i,"requests":3});
        db.connection
            .execute(
                "INSERT INTO codex_turns(id,client,date,body,model) VALUES(?1,?2,?3,?4,'sample')",
                rusqlite::params![i.to_string(), client, day, body.to_string()],
            )
            .unwrap();
    }
    let read = |query: Value| {
        snapshot(
            &db,
            tmp.path(),
            serde_json::from_value(query).unwrap(),
            "2026-11-22T01:00:00Z",
        )
    };
    assert_eq!(read(json!({}))["total"], 12);
    let page = read(json!({"threadId":MAIN,"threadClient":"gemini","timingsOnly":true}));
    assert_eq!(page["sessions"][0]["speed"], 12.5);
    assert_eq!(page["sessions"][0]["tokens"], 50);
    assert_eq!(page["sessions"][0]["requests"], 1);
    assert_eq!(page["timings"].as_array().unwrap().len(), 2);
    assert_eq!(page["timings"][0]["generatedTokens"], 30);
    assert_eq!(page["details"], json!([]));
    assert_eq!(page["turns"], json!([]));
    let other = read(json!({"threadId":MAIN,"threadClient":"pi"}));
    assert_eq!(other["sessions"][0]["speed"], 140.);
    assert_eq!(other["timings"], json!([]));
    assert_eq!(other["details"].as_array().unwrap().len(), 1);
    for n in 1..=12 {
        add_usage(&db, "gemini", &format!("new-{n}"), day, n, json!({}));
    }
    let first = read(json!({}));
    let last = read(json!({"offset":20}));
    assert_eq!(first["total"], 24);
    assert_eq!(first["sessions"].as_array().unwrap().len(), 20);
    assert_eq!(last["sessions"].as_array().unwrap().len(), 4);
}

#[test]
fn menu_keeps_start_order_when_tools_alternate_reports() {
    let tmp = tempfile::tempdir().unwrap();
    let mut db = Database::open(tmp.path()).unwrap();
    let start = ms("2026-11-21T12:00:00Z");
    let now = "2026-11-21T12:00:15Z";
    for (pi, claude) in [(4000, 6000), (8000, 6000), (8000, 10000)] {
        let mut batch = ActivityBatch::new();
        for (client, id, offset, last) in [
            ("pi", MAIN, 0, pi),
            ("claude", SECOND, 1000, 5000),
            ("claude", MAIN, 1000, claude),
        ] {
            batch.entry(client).or_default().observe(
                id,
                TurnActivity {
                    fast: false,
                    turn_id: "current".into(),
                    start_ms: start + offset,
                    last_ms: start + last,
                    model: None,
                    sample: Some((40, start + last)),
                    active: true,
                },
            );
        }
        db.conversations.record_other(batch, false, &[]);
        let read = |active_only| {
            snapshot(
                &db,
                tmp.path(),
                Query {
                    active_only,
                    ..Default::default()
                },
                now,
            )
        };
        let menu = read(true);
        let rows = menu["sessions"].as_array().unwrap();
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0]["client"], "pi");
        assert_eq!(rows[0]["lastMs"], start + pi);
        assert_eq!(rows[1]["id"], MAIN);
        assert_eq!(rows[1]["lastMs"], start + claude);
        assert_eq!(rows[2]["id"], SECOND);
        assert_eq!(read(false)["sessions"][0]["lastMs"], start + pi.max(claude));
    }
}

#[tokio::test]
async fn claude_parallel_rates_follow_the_parent_even_after_main_completion() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let root = home.path().join(".claude/projects/example");
    let agents = root.join(MAIN).join("subagents");
    fs::create_dir_all(&agents).unwrap();
    let config = Config {
        home_dir: home.path().into(),
        timezone: "UTC".into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    let file = |id: &str| {
        if id == "main" {
            root.join(format!("{MAIN}.jsonl"))
        } else if id == "one" {
            agents.join("agent-aside_question-0320a3d71bc1d01e.jsonl")
        } else {
            agents.join(format!("agent-{id}.jsonl"))
        }
    };
    let event = |id: &str, mut row: Value| {
        row["sessionId"] = json!(MAIN);
        if id != "main" {
            row["isSidechain"] = json!(true);
            // Some rows lack agentId. Their file-derived ID must match
            // explicit IDs on usage rows, including prefixed filenames.
            if id != "one" {
                row["agentId"] = json!(id);
            } else if row["type"] == "assistant" {
                row["agentId"] = json!("0320a3d71bc1d01e");
            }
        }
        line(&file(id), row);
    };
    for (id, tokens) in [("main", 100), ("one", 160), ("two", 200)] {
        fs::write(file(id), "").unwrap();
        event(
            id,
            json!({"type":"user","uuid":id,"timestamp":"2026-11-21T12:00:00Z","message":{"role":"user","content":"test"}}),
        );
        event(
            id,
            json!({"type":"assistant","uuid":format!("answer-{id}"),"requestId":id,"timestamp":"2026-11-21T12:00:02Z",
            "message":{"role":"assistant","id":id,"model":"claude-sonnet-4","stop_reason":"tool_use","content":[{"type":"tool_use","id":"call"}],"usage":{"input_tokens":1,"speed":if id=="one" {"fast"} else {"standard"},"output_tokens":tokens}}}),
        );
    }
    persist(&mut db, collect_once(&config, &mut cache).await.unwrap()).unwrap();
    let read = |db: &Database, active_only| {
        snapshot(
            db,
            home.path(),
            Query {
                active_only,
                ..Default::default()
            },
            "2026-11-21T12:00:10Z",
        )
    };
    for menu in [true, false] {
        let view = read(&db, menu);
        assert_eq!(view["total"], 1);
        assert_eq!(view["sessions"][0]["id"], MAIN);
        assert_eq!(view["sessions"][0]["speed"], 230.);
        assert_eq!(view["sessions"][0]["fast"], true);
        assert_eq!(view["sessions"][0]["children"][0]["fast"], true);
        assert_eq!(view["sessions"][0]["children"][1]["fast"], false);
    }
    for (id, speed) in [("one", 150.), ("main", 100.), ("two", 0.)] {
        event(
            id,
            json!({"type":"system","subtype":"turn_duration","timestamp":"2026-11-21T12:00:08Z"}),
        );
        changes(&mut db, &config, &mut cache, vec![file(id)]).await;
        let menu = read(&db, true);
        if speed > 0. {
            assert_eq!(menu["sessions"][0]["speed"], speed);
            assert_eq!(menu["sessions"][0]["fast"], false);
            assert_eq!(menu["sessions"][0]["children"].as_array().unwrap().len(), 1);
        } else {
            assert_eq!(menu["total"], 0);
        }
    }
    assert!(read(&db, false)["sessions"][0]["averageSpeed"].is_null());
}

#[test]
fn speed_only_preserves_warming_swarm_and_does_not_infer_fast_from_load() {
    let tmp = tempfile::tempdir().unwrap();
    let mut db = Database::open(tmp.path()).unwrap();
    let start = ms("2026-11-21T12:00:00Z");
    db.connection.execute(
        "INSERT INTO antigravity_subagent_spawns(client,child_id,parent_id,name) VALUES('antigravity',?1,?2,'worker')",
        [CHILD, MAIN],
    ).unwrap();
    let read = |db: &Database, time: &str| {
        snapshot(
            db,
            tmp.path(),
            Query {
                active_only: true,
                speed_only: true,
                ..Default::default()
            },
            time,
        )
    };
    for sample in [None, Some((786, start + 4000))] {
        let mut evidence = ActivityBatch::new();
        evidence.entry("antigravity").or_default().observe_child(
            "",
            CHILD,
            TurnActivity {
                fast: false,
                turn_id: "task".into(),
                start_ms: start,
                last_ms: start + 4000,
                model: None,
                sample,
                active: true,
            },
        );
        db.conversations.record_other(evidence, false, &[]);
        let data = read(&db, "2026-11-21T12:00:05Z");
        assert_eq!(data["total"], 1);
        let root = &data["sessions"][0];
        assert_eq!(root["id"], MAIN);
        assert_eq!(root["speed"], json!(sample.map(|_| 196.5)));
        assert_eq!(root["children"][0]["speed"], root["speed"]);
        assert_eq!(root["children"][0]["name"], "worker");
        assert_eq!(root["fast"], false);
        assert_eq!(root["expiresMs"], start + 604000);
        assert_eq!(read(&db, "2026-11-21T12:10:04Z")["total"], 0);
    }
}

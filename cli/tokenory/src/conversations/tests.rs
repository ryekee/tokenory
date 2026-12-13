use super::{report, Query};
use crate::{
    collector::{collect_codex_changes, collect_once, persist, DiagnosticCache},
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
    let batch = collect_codex_changes(config, cache, Some(paths))
        .await
        .unwrap();
    persist(db, batch).unwrap();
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

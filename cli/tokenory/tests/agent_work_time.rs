// [INPUT]: Completed turn fixtures, provider evidence and a real stdio worker.
// [OUTPUT]: Verify session union, clipping, provider attribution and compact per-tool aggregation.
// [POS]: Process-level regression for the desktop Agent work-time insight.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use serde_json::{json, Value};
use std::{collections::HashMap, io::Write, time::Duration};
use tokenory::{
    config::Config,
    db::{put_record, Database},
    usage::UsageRecord,
};

#[test]
fn worker_reports_clipped_work_by_session_and_supported_filters() {
    let data = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    let session = "00000000-0000-0000-0000-000000000001";
    let codex_home = home.path().join(".codex");
    std::fs::create_dir(&codex_home).unwrap();
    std::fs::write(
        codex_home.join("session_index.jsonl"),
        json!({"id":session,"thread_name":"Example"}).to_string(),
    )
    .unwrap();
    Config {
        home_dir: home.path().into(),
        interval_seconds: 86400,
        ..Default::default()
    }
    .save(data.path())
    .unwrap();
    // Midnight is 1000; only [1000, 2000) is displayed.
    let db = Database::open(data.path()).unwrap();
    for (id, client, sid, model, start, end, estimated) in [
        ("a", "codex", session, "m1", 900, 1200, false),
        ("b", "codex", session, "m1", 1100, 1400, false),
        ("c", "codex", session, "m2", 1800, 2300, true),
        ("d", "claude", session, "m1", 1100, 1500, true),
        ("e", "codex", "parallel", "m2", 1100, 1200, false),
        ("before", "codex", session, "m1", 700, 1000, false),
        ("after", "codex", session, "m1", 2000, 2500, false),
    ] {
        db.connection.execute(
            "INSERT INTO codex_turns(id,date,model,body,client) VALUES(?1,'1970-01-01',?2,?3,?4)",
            rusqlite::params![id, model, json!({"sessionId":sid,"startMs":start,"endMs":end,"durationEstimated":estimated}).to_string(), client],
        ).unwrap();
    }
    let rollout = format!("rollout-2026-01-01T00-00-00-{session}");
    for (i, (ts, provider, model, granularity)) in [
        // Only A has a unique supplier, evidenced before the display window.
        (950, "p1", "m1", "event"),
        (1210, "p1", "m1", "event"),
        (1290, "p2", "m1", "event"),
        (1850, "p1", "m2", "sourceRecord"),
    ]
    .into_iter()
    .enumerate()
    {
        let record: UsageRecord = serde_json::from_value(json!({
            "key":format!("k{i}"), "client":"codex","provider":provider,"model":model,
            "date":"1970-01-01","sessionId":rollout,"timestampMs":ts,"metadata":{"granularity":granularity},
            "tokens":{"input":1,"output":0,"reasoning":0,"cacheRead":0,"cacheWrite":0}
        })).unwrap();
        put_record(&db.connection, "local", "", &record).unwrap();
    }
    db.connection
        .execute(
            "INSERT INTO coverage_choices VALUES('1970-01-01','codex','local','')",
            [],
        )
        .unwrap();
    drop(db);
    let mut input = Vec::new();
    for (id, payload) in [
        ("range", json!({"fromMs":1000,"toMs":2000})),
        ("tools", json!({"fromMs":1000,"toMs":2000,"byTool":true})),
        (
            "filteredTools",
            json!({"fromMs":1000,"toMs":2000,"byTool":true,"provider":"p1"}),
        ),
        ("emptyTools", json!({"client":"untracked","byTool":true})),
        (
            "scoped",
            json!({"fromMs":1000,"toMs":2000,"client":"codex","model":"m1"}),
        ),
        (
            "provider",
            json!({"fromMs":1000,"toMs":2000,"provider":"p1"}),
        ),
        ("empty", json!({"client":"untracked"})),
        ("all", json!({})),
        ("invalid", json!({"fromMs":1000})),
    ] {
        writeln!(
            input,
            "{}",
            json!({"version":1,"id":id,"operation":"agentWorkTime","payload":payload})
        )
        .unwrap();
    }
    let output = assert_cmd::Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
        .args([
            "--data-dir",
            data.path().to_str().unwrap(),
            "worker",
            "--stdio",
        ])
        .write_stdin(input)
        .timeout(Duration::from_secs(15))
        .assert()
        .success();
    let responses: HashMap<String, Value> = std::str::from_utf8(&output.get_output().stdout)
        .unwrap()
        .lines()
        .filter_map(|line| {
            let value: Value = serde_json::from_str(line).unwrap();
            Some((value["id"].as_str()?.to_string(), value))
        })
        .collect();
    let range = &responses["range"]["result"];
    assert_eq!(
        range,
        &json!({"totalMs":1100,"turnCount":5,"estimatedTurnCount":2,"sessions":[
        {"client":"codex","sessionId":session,"title":"Example","workMs":600,"turnCount":3},
        {"client":"claude","sessionId":session,"workMs":400,"turnCount":1},
        {"client":"codex","sessionId":"parallel","workMs":100,"turnCount":1}]})
    );
    assert_eq!(
        responses["tools"]["result"],
        json!({
            "totalMs":1100,"turnCount":5,"estimatedTurnCount":2,
            "tools":[{"client":"codex","workMs":700},{"client":"claude","workMs":400}]
        })
    );
    assert_eq!(
        responses["filteredTools"]["result"],
        json!({
            "totalMs":200,"turnCount":1,"estimatedTurnCount":0,"tools":[{"client":"codex","workMs":200}]
        })
    );
    assert_eq!(
        responses["emptyTools"]["result"],
        json!({
            "totalMs":0,"turnCount":0,"estimatedTurnCount":0,"tools":[]
        })
    );
    assert_eq!(responses["scoped"]["result"]["totalMs"], 400);
    assert_eq!(responses["provider"]["result"]["totalMs"], 200);
    assert_eq!(responses["provider"]["result"]["turnCount"], 1);
    assert_eq!(
        responses["empty"]["result"],
        json!({"totalMs":0,"turnCount":0,"estimatedTurnCount":0,"sessions":[]})
    );
    assert_eq!(responses["all"]["result"]["totalMs"], 1900);
    assert!(!responses["invalid"]["error"].is_null());
}

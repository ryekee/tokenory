// [INPUT]: A temporary empty ledger and completed turns persisted by the collector.
// [OUTPUT]: Verifies Shanghai midnight splitting, same-session union, tool totals and turn-only revisions.
// [POS]: Worker-to-mobile device snapshot contract.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use serde_json::{json, Value};
use tokenory::{
    codex_turns::CodexTurn,
    collector::{collect_once, persist, DiagnosticCache},
    config::Config,
    db::Database,
    device_snapshot,
};

fn turn(id: &str, client: &str, session: &str, start_ms: i64, end_ms: i64) -> CodexTurn {
    serde_json::from_value(json!({
        "id":id, "client":client, "sessionId":session, "turnId":id, "model":"m", "project":"p",
        "generatedTokens":1, "startMs":start_ms, "endMs":end_ms, "durationMs":end_ms - start_ms
    }))
    .unwrap()
}

fn wire(db: &mut Database) -> Value {
    serde_json::to_value(device_snapshot::export(db, "America/Los_Angeles").unwrap()).unwrap()
}

#[tokio::test]
async fn turn_only_scans_publish_disjoint_work_on_each_shanghai_day() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let config = Config {
        home_dir: home.path().into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    let initial = wire(&mut db);
    assert_eq!(initial["agentWorkDays"], json!([]));

    // 1970-01-02 00:00:00 in Shanghai.
    let midnight = 16 * 3_600_000;
    let day_ms = 24 * 3_600_000;
    let mut batch = collect_once(&config, &mut cache).await.unwrap();
    batch.codex_turns = vec![
        turn("long", "codex", "s", midnight - 1000, midnight + 500),
        turn("nested", "codex", "s", midnight - 900, midnight - 20),
        turn("overlap", "codex", "s", midnight - 30, midnight + 1000),
        turn("parallel", "codex", "other", midnight - 500, midnight),
        turn(
            "other-tool",
            "claude",
            "s",
            midnight,
            midnight + day_ms + 25,
        ),
    ];
    let updated = persist(&mut db, batch).unwrap();
    assert!(updated.revision > initial["revision"].as_i64().unwrap());
    let snapshot = wire(&mut db);
    assert_eq!(snapshot["revision"], updated.revision);
    assert_eq!(snapshot["buckets"], json!([]));
    assert_eq!(
        snapshot["agentWorkDays"],
        json!([
            {"date":"1970-01-01","client":"codex","workMs":1500},
            {"date":"1970-01-02","client":"claude","workMs":day_ms},
            {"date":"1970-01-02","client":"codex","workMs":1000},
            {"date":"1970-01-03","client":"claude","workMs":25}
        ])
    );
    let mut batch = collect_once(&config, &mut cache).await.unwrap();
    batch.invalidated_turn_ids.push("parallel".into());
    let removed = persist(&mut db, batch).unwrap();
    assert!(removed.revision > updated.revision);
    assert_eq!(wire(&mut db)["agentWorkDays"][0]["workMs"], 1000);
}

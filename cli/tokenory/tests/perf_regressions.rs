// [INPUT]: Isolated client logs and SQLite ledgers, plus the worker's stdio protocol.
// [OUTPUT]: Regression checks for cached scans, committed Codex appends across price refreshes, source reconciliation and live usage.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use serde_json::{json, Value};
use std::{
    fs,
    io::{BufRead, BufReader, Write},
    path::Path,
    process::{Command, Stdio},
    sync::mpsc,
    time::{Duration, Instant},
};
use tempfile::TempDir;
use tokenory::{
    collector::{collect_live_changes, collect_once, persist_with_cache, DiagnosticCache, ScanResult},
    config::Config,
    db::{put_record, Database},
    queries::{self, Filter},
    usage::{Tokens, UsageRecord},
};

fn write_jsonl(path: &Path, lines: &[Value]) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    let body: String = lines.iter().map(|line| format!("{line}\n")).collect();
    fs::write(path, body).unwrap();
}

struct CachedLedger {
    config: Config,
    db: Database,
    cache: DiagnosticCache,
}

impl CachedLedger {
    fn new(home: &Path) -> Self {
        Self {
            config: Config {
                home_dir: home.into(),
                timezone: "UTC".into(),
                ..Config::default()
            },
            db: Database::open(&home.join("db")).unwrap(),
            cache: DiagnosticCache::persistent(),
        }
    }

    fn check_totals(&mut self, records: i64, tokens: i64) {
        let summary = queries::report(&mut self.db, &Filter::default())
            .unwrap()
            .summary;
        assert_eq!((summary.record_count, summary.tokens), (records, tokens));
    }

    async fn scan(&mut self, records: i64, tokens: i64) -> ScanResult {
        let batch = collect_once(&self.config, &mut self.cache).await.unwrap();
        let result = persist_with_cache(&mut self.db, batch, &mut self.cache).unwrap();
        self.check_totals(records, tokens);
        result
    }

    async fn check_stable(&mut self, records: i64, tokens: i64) {
        let first = self.scan(records, tokens).await;
        let repeated = self.scan(records, tokens).await;
        assert_eq!(repeated.revision, first.revision);
        assert_eq!(repeated.changed, 0);
    }
}

fn write_codex_rollout(path: &Path, thread_id: &str, turn_id: &str, input: i64, output: i64) {
    let lines = [
        json!({
            "timestamp": "2026-12-09T01:00:00.000Z",
            "type": "session_meta",
            "payload": {
                "id": thread_id,
                "originator": "codex_cli_rs",
                "cwd": "/tmp/project",
                "model_provider": "openai"
            }
        }),
        json!({
            "timestamp": "2026-12-09T01:00:01.000Z",
            "type": "turn_context",
            "payload": {
                "turn_id": turn_id,
                "model": "gpt-5.4"
            }
        }),
        json!({
            "timestamp": "2026-12-09T01:00:02.000Z",
            "type": "event_msg",
            "payload": {
                "type": "token_count",
                "info": {
                    "total_token_usage": {
                        "input_tokens": input,
                        "cached_input_tokens": 0,
                        "output_tokens": output,
                        "reasoning_output_tokens": 0,
                        "total_tokens": input + output
                    },
                    "last_token_usage": {
                        "input_tokens": input,
                        "cached_input_tokens": 0,
                        "output_tokens": output,
                        "reasoning_output_tokens": 0,
                        "total_tokens": input + output
                    }
                }
            }
        }),
    ];
    write_jsonl(path, &lines);
}

fn write_openclaw_mirror(path: &Path, thread_id: &str, turn_id: &str, input: i64, output: i64) {
    let lines = [
        json!({
            "type": "session",
            "id": "openclaw-session-1",
            "timestamp": "2026-12-09T01:00:00.000Z"
        }),
        json!({
            "type": "message",
            "id": "msg-mirror-1",
            "timestamp": "2026-12-09T01:00:03.000Z",
            "message": {
                "role": "assistant",
                "provider": "openai",
                "model": "gpt-5.4",
                "stopReason": "stop",
                "usage": {
                    "input": input,
                    "output": output,
                    "totalTokens": input + output
                },
                "api": "openai-chatgpt-responses",
                "idempotencyKey": format!("codex-app-server:{thread_id}:{turn_id}:assistant"),
                "__openclaw": {
                    "mirrorOrigin": "codex-app-server",
                    "mirrorIdentity": format!("{turn_id}:assistant")
                }
            }
        }),
        json!({
            "type": "message",
            "id": "msg-native-2",
            "timestamp": "2026-12-09T01:05:00.000Z",
            "message": {
                "role": "assistant",
                "provider": "openai",
                "model": "gpt-5.4",
                "stopReason": "stop",
                "usage": {
                    "input": 900,
                    "output": 150,
                    "totalTokens": 1050
                }
            }
        }),
    ];
    write_jsonl(path, &lines);
}

fn append_codex_total(path: &Path, input: i64, output: i64) {
    let mut log = fs::OpenOptions::new().append(true).open(path).unwrap();
    writeln!(log, "{}", json!({
        "timestamp":"2026-12-09T01:00:05.000Z",
        "type":"event_msg",
        "payload":{"type":"token_count","info":{"total_token_usage":{
            "input_tokens":input,"output_tokens":output,"total_tokens":input + output
        }}}
    })).unwrap();
}

fn local_records(db: &Database) -> Vec<String> {
    db.connection.prepare("SELECT body FROM usage_records WHERE source='local' ORDER BY item_key")
        .unwrap().query_map([], |row| row.get(0)).unwrap()
        .collect::<rusqlite::Result<_>>().unwrap()
}

#[tokio::test]
async fn committed_codex_appends_reuse_full_inventory_without_losing_records_or_counts() {
    let home = TempDir::new().unwrap();
    let mut ledger = CachedLedger::new(home.path());
    let dir = home.path().join(".codex/sessions");
    let active = dir.join("active.jsonl");
    let other = dir.join("other.jsonl");
    write_codex_rollout(&active, "a", "turn-1", 1000, 500);
    write_codex_rollout(&other, "b", "turn-2", 200, 100);
    ledger.scan(2, 1800).await;
    for i in 1..=3 {
        append_codex_total(&active, 1000 + 10 * i, 500);
        let live = collect_live_changes(&ledger.config, &mut ledger.cache, Some(vec![active.clone()])).await.unwrap();
        let result = persist_with_cache(&mut ledger.db, live, &mut ledger.cache).unwrap();
        assert_eq!((result.added, result.unchanged), (1, i as usize));
        let next = collect_once(&ledger.config, &mut ledger.cache).await.unwrap();
        assert!(next.records.is_empty(), "a proven append should not replay the whole client");
        let status = next.result.sources.iter().find(|s| s.client == "codex").unwrap();
        assert_eq!((status.files, status.records), (2, 2 + i as usize));
        let repeated = persist_with_cache(&mut ledger.db, next, &mut ledger.cache).unwrap();
        assert_eq!((repeated.changed, repeated.unchanged), (0, 2 + i as usize));
        ledger.check_totals(2 + i, 1800 + 10 * i);
    }

    // No notification for the second file: discovery must still see it.
    append_codex_total(&other, 250, 100);
    assert_eq!(ledger.scan(6, 1880).await.added, 1);
    let mut fresh = CachedLedger::new(home.path());
    fresh.db = Database::open(&home.path().join("fresh-db")).unwrap();
    fresh.scan(6, 1880).await;
    assert_eq!(local_records(&ledger.db), local_records(&fresh.db));
}

#[tokio::test]
async fn price_refresh_preserves_the_committed_prefix_and_prices_the_append() {
    use tokenory::pricing::{active_snapshot, initialize, save_snapshot};
    let home = TempDir::new().unwrap();
    let mut ledger = CachedLedger::new(home.path());
    initialize(&mut ledger.db).unwrap();
    let file = home.path().join(".codex/sessions/active.jsonl");
    write_codex_rollout(&file, "a", "turn-1", 1000, 500);
    ledger.scan(1, 1500).await;
    let original = local_records(&ledger.db).pop().unwrap();
    let (old_id, mut prices) = active_snapshot(&ledger.db.connection).unwrap().unwrap();
    prices.created_at = "2026-12-25T21:00:00Z".into();
    let new_id = save_snapshot(&mut ledger.db, prices).unwrap();
    assert_ne!(old_id, new_id);
    append_codex_total(&file, 1010, 500);
    let live = collect_live_changes(&ledger.config, &mut ledger.cache, Some(vec![file]))
        .await.unwrap();
    let result = persist_with_cache(&mut ledger.db, live, &mut ledger.cache).unwrap();
    assert_eq!((result.added, result.unchanged), (1, 1));
    ledger.check_totals(2, 1510);
    let records = local_records(&ledger.db);
    assert!(records.contains(&original));
    let added = records.iter().find(|r| **r != original).unwrap();
    let row: UsageRecord = serde_json::from_str(added).unwrap();
    assert_eq!(row.price_snapshot_id.as_ref(), Some(&new_id));
    let next = collect_once(&ledger.config, &mut ledger.cache).await.unwrap();
    assert!(next.records.is_empty(), "price refresh invalidated the committed prefix");
}

#[tokio::test]
async fn live_commit_cannot_hide_a_changed_tail_failed_write_or_mirror() {
    let home = TempDir::new().unwrap();
    let mut ledger = CachedLedger::new(home.path());
    let thread = "0192f3a4-5b6c-7d8e-9f01-23456789abcd";
    let file = home.path().join(format!(".codex/sessions/rollout-2026-12-09T01-00-00-{thread}.jsonl"));
    write_codex_rollout(&file, thread, "turn-1", 1000, 500);
    ledger.scan(1, 1500).await;

    append_codex_total(&file, 1010, 500);
    let live = collect_live_changes(&ledger.config, &mut ledger.cache, Some(vec![file.clone()])).await.unwrap();
    append_codex_total(&file, 1020, 500);
    persist_with_cache(&mut ledger.db, live, &mut ledger.cache).unwrap();
    assert_eq!(ledger.scan(3, 1520).await.added, 1);

    append_codex_total(&file, 1030, 500);
    let live = collect_live_changes(&ledger.config, &mut ledger.cache, Some(vec![file.clone()])).await.unwrap();
    ledger.db.connection.execute_batch("CREATE TRIGGER fail_live BEFORE INSERT ON usage_records BEGIN SELECT RAISE(FAIL, 'retry'); END").unwrap();
    assert!(persist_with_cache(&mut ledger.db, live, &mut ledger.cache).is_err());
    ledger.db.connection.execute_batch("DROP TRIGGER fail_live").unwrap();
    assert_eq!(ledger.scan(4, 1530).await.added, 1);

    let mirror = home.path().join(".openclaw/agents/main/sessions/session-1.jsonl");
    write_openclaw_mirror(&mirror, thread, "turn-1", 1000, 500);
    ledger.scan(5, 2580).await;
    append_codex_total(&file, 1040, 500);
    let live = collect_live_changes(&ledger.config, &mut ledger.cache, Some(vec![file])).await.unwrap();
    persist_with_cache(&mut ledger.db, live, &mut ledger.cache).unwrap();
    let next = collect_once(&ledger.config, &mut ledger.cache).await.unwrap();
    assert!(next.records.iter().any(|r| r.client == "codex"));
    assert!(next.records.iter().any(|r| r.client == "openclaw"));
    persist_with_cache(&mut ledger.db, next, &mut ledger.cache).unwrap();
    ledger.check_totals(6, 2590);
}

#[tokio::test]
async fn openclaw_rescan_keeps_codex_dedup_when_codex_files_are_unchanged() {
    let temp = TempDir::new().unwrap();
    let home = temp.path();
    let mut ledger = CachedLedger::new(home);
    let thread = "0192f3a4-5b6c-7d8e-9f01-23456789abcd";
    let codex_file = home.join(format!(
        ".codex/sessions/2026/12/09/rollout-2026-12-09T01-00-00-{thread}.jsonl"
    ));
    write_codex_rollout(&codex_file, thread, "turn-1", 1000, 500);
    ledger.scan(1, 1500).await;

    // Only the native OpenClaw message (1050 tokens) should be added.
    let openclaw_file = home.join(".openclaw/agents/main/sessions/session-1.jsonl");
    write_openclaw_mirror(&openclaw_file, thread, "turn-1", 1000, 500);
    ledger.check_stable(2, 2550).await;

    // Compare against a clean single-pass scan on a fresh database to prove exact dedup parity.
    let mut fresh_db = Database::open(&home.join("fresh-db")).unwrap();
    let mut fresh_cache = DiagnosticCache::default();
    let clean = collect_once(&ledger.config, &mut fresh_cache)
        .await
        .unwrap();
    persist_with_cache(&mut fresh_db, clean, &mut fresh_cache).unwrap();
    let clean_report = queries::report(&mut fresh_db, &Filter::default()).unwrap();
    assert_eq!(clean_report.summary.record_count, 2);
    assert_eq!(clean_report.summary.tokens, 2550);
}

#[tokio::test]
async fn kiro_rescan_notices_messages_appended_without_session_metadata_changes() {
    let home = TempDir::new().unwrap();
    let mut ledger = CachedLedger::new(home.path());
    let session = home.path().join(".kiro/sessions/project/sess_review");
    fs::create_dir_all(&session).unwrap();
    fs::write(
        session.join("session.json"),
        json!({
            "schemaVersion": "1.0.0", "id": "sess_review", "status": "completed",
            "createdAt": "2026-06-30T12:57:10.991Z",
            "lastModifiedAt": "2026-06-30T12:57:12.991Z"
        })
        .to_string(),
    )
    .unwrap();
    let pair = [
        json!({"role":"user","content":"hello world"}),
        json!({"role":"assistant","content":"response text"}),
    ];
    let path = session.join("messages.jsonl");
    write_jsonl(&path, &pair);
    ledger.scan(1, 7).await;
    let mut file = fs::OpenOptions::new().append(true).open(path).unwrap();
    for line in pair {
        writeln!(file, "{line}").unwrap();
    }
    drop(file);
    ledger.check_stable(1, 13).await;
}

#[tokio::test]
async fn copilot_rescan_notices_a_restored_archive_without_a_new_head() {
    let home = TempDir::new().unwrap();
    let mut ledger = CachedLedger::new(home.path());
    let dir = home.path().join(".copilot/session-state/session-1");
    let start = json!({
        "type":"session.start", "id":"session-start", "timestamp":"2026-11-18T08:00:00Z",
        "data":{"selectedModel":"gpt-5.4"}
    });
    let mut replay = start.clone();
    replay["checkpoint"] = json!(true);
    let checkpoint = |n: i64| {
        json!({
            "type":"session.usage_checkpoint", "id":format!("checkpoint-{n}"),
            "timestamp":format!("2026-11-{}T09:00:00Z", 17 + n),
            "data":{"providerModelMetrics":[{"modelId":"gpt-5.4","metrics":{
                "requests":{"count":n}, "usage":{"inputTokens":100*n,"outputTokens":10*n}
            }}]}
        })
    };
    write_jsonl(
        &dir.join("events.jsonl"),
        &[
            replay,
            json!({"type":"session.journal_link","data":{"previousFile":"events.1.jsonl"}}),
            checkpoint(2),
            checkpoint(3),
        ],
    );
    ledger.scan(1, 110).await;
    write_jsonl(
        &dir.join("events.1.jsonl"),
        &[start, checkpoint(1), checkpoint(2)],
    );
    ledger.check_stable(3, 330).await;
}

fn devin_cli(home: &Path) -> rusqlite::Connection {
    let dir = home.join(".local/share/devin/cli");
    fs::create_dir_all(&dir).unwrap();
    let cli = rusqlite::Connection::open(dir.join("sessions.db")).unwrap();
    cli.execute_batch(
        "CREATE TABLE sessions(id TEXT PRIMARY KEY, working_directory TEXT, model TEXT, title TEXT, main_chain_id INTEGER);
         CREATE TABLE message_nodes(row_id INTEGER PRIMARY KEY, session_id TEXT, chat_message TEXT, created_at INTEGER);
         INSERT INTO sessions VALUES('cli-session', '/tmp/project', 'gpt-5', 'Shared task', NULL);",
    ).unwrap();
    cli
}

fn add_devin_request(cli: &rusqlite::Connection) {
    let assistant =
        json!({"role":"assistant","metadata":{"metrics":{"input_tokens":50,"output_tokens":25}}});
    cli.execute(
        "INSERT INTO message_nodes VALUES (1, 'cli-session', ?1, 1700000000)",
        [assistant.to_string()],
    )
    .unwrap();
}

fn write_devin_desktop(home: &Path, title: &str) {
    let dir = home.join("Library/Application Support/Devin/User/acp-events");
    write_jsonl(
        &dir.join(format!("{title}.ndjson")),
        &[
            json!({"notification":{"sessionUpdate":"session_info_update","title":title}}),
            json!({"notification":{"sessionUpdate":"usage_update","_meta":{
                "cognition.ai/inputTokens":100,"cognition.ai/outputTokens":20,
                "cognition.ai/cachedReadTokens":10
            }}}),
        ],
    );
}

#[tokio::test]
async fn devin_desktop_rescan_deduplicates_against_unchanged_cli() {
    let home = TempDir::new().unwrap();
    let mut ledger = CachedLedger::new(home.path());
    add_devin_request(&devin_cli(home.path()));
    ledger.scan(1, 75).await;
    write_devin_desktop(home.path(), "Shared task");
    ledger.check_stable(1, 75).await;
}

#[tokio::test]
async fn devin_new_cli_database_supersedes_the_desktop_file_session() {
    let home = TempDir::new().unwrap();
    let mut ledger = CachedLedger::new(home.path());
    write_devin_desktop(home.path(), "Shared task");
    ledger.scan(1, 120).await;
    // Without the CLI title lookup, the first scan used the NDJSON file stem.
    let session: String = ledger
        .db
        .connection
        .query_row(
            "SELECT json_extract(body,'$.sessionId') FROM usage_records",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(session, "Shared task");
    add_devin_request(&devin_cli(home.path()));
    ledger.check_stable(1, 75).await;
}

#[tokio::test]
async fn devin_cli_rescan_replaces_only_the_matching_local_desktop_snapshot() {
    let home = TempDir::new().unwrap();
    let mut ledger = CachedLedger::new(home.path());
    let cli = devin_cli(home.path());
    write_devin_desktop(home.path(), "Shared task");
    write_devin_desktop(home.path(), "Desktop only");
    ledger.scan(2, 240).await;
    // A matching imported snapshot must never be swept by local reconciliation.
    let copy: String = ledger.db.connection.query_row(
        "SELECT body FROM usage_records WHERE client='devin-desktop' AND json_extract(body,'$.sessionId')='cli-session'",
        [],
        |row| row.get(0),
    ).unwrap();
    let record: UsageRecord = serde_json::from_str(&copy).unwrap();
    put_record(&ledger.db.connection, "import", "1", &record).unwrap();
    add_devin_request(&cli);
    ledger.check_stable(2, 195).await;
    let rows = ledger.db.connection.prepare(
        "SELECT source,client,json_extract(body,'$.sessionId') FROM usage_records ORDER BY source,client",
    ).unwrap().query_map([], |row| {
        Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?, row.get::<_, String>(2)?))
    }).unwrap().collect::<rusqlite::Result<Vec<_>>>().unwrap();
    assert_eq!(
        rows,
        [
            (
                "import".into(),
                "devin-desktop".into(),
                "cli-session".into()
            ),
            ("local".into(), "devin-cli".into(), "cli-session".into()),
            (
                "local".into(),
                "devin-desktop".into(),
                "Desktop only".into()
            ),
        ]
    );
}

#[tokio::test]
async fn failed_persist_does_not_cache_client_fingerprints_for_next_scan() {
    let temp = TempDir::new().unwrap();
    let home = temp.path();
    let config = Config {
        home_dir: home.into(),
        ..Config::default()
    };
    let mut db = Database::open(&home.join("db")).unwrap();
    let mut cache = DiagnosticCache::persistent();

    let codex_file = home.join(".codex/sessions/2026/12/09/rollout-fail.jsonl");
    write_codex_rollout(&codex_file, "thread-fail", "turn-fail", 300, 100);

    // Force persist failure via a temporary SQLite trigger.
    db.connection
        .execute_batch(
            "CREATE TRIGGER fail_usage_insert BEFORE INSERT ON usage_records BEGIN
               SELECT RAISE(ABORT, 'simulated disk error');
             END;",
        )
        .unwrap();

    let first = collect_once(&config, &mut cache).await.unwrap();
    assert!(persist_with_cache(&mut db, first, &mut cache).is_err());
    assert_eq!(
        queries::report(&mut db, &Filter::default())
            .unwrap()
            .summary
            .record_count,
        0
    );

    // Database recovers; source file has NOT changed. Next scan must still persist the record.
    db.connection
        .execute_batch("DROP TRIGGER fail_usage_insert;")
        .unwrap();
    let second = collect_once(&config, &mut cache).await.unwrap();
    persist_with_cache(&mut db, second, &mut cache).unwrap();

    let report = queries::report(&mut db, &Filter::default()).unwrap();
    assert_eq!(report.summary.record_count, 1);
    assert_eq!(report.summary.tokens, 400);
}

#[test]
fn live_usage_includes_request_timestamp_even_when_archive_date_is_earlier() {
    let temp = TempDir::new().unwrap();
    let mut db = Database::open(temp.path()).unwrap();

    // Archive date is 5 days earlier than the request timestamp (2026-12-09T04:00:00Z).
    let ts_ms = chrono::DateTime::parse_from_rfc3339("2026-12-09T04:00:00Z")
        .unwrap()
        .timestamp_millis();
    let start_ms = chrono::DateTime::parse_from_rfc3339("2026-12-09T00:00:00Z")
        .unwrap()
        .timestamp_millis();
    let end_ms = chrono::DateTime::parse_from_rfc3339("2026-12-10T00:00:00Z")
        .unwrap()
        .timestamp_millis();

    let record = UsageRecord {
        key: "codex:archived-earlier-37".into(),
        client: "codex".into(),
        provider: "openai".into(),
        model: "gpt-5.4".into(),
        date: "2026-12-04".into(),
        timezone: Some("UTC".into()),
        session_id: Some("sess-old-date".into()),
        timestamp_ms: Some(ts_ms),
        tokens: Tokens {
            input: 30,
            output: 7,
            cache_read: 0,
            cache_write: 0,
            reasoning: 0,
        },
        requests: Some(1),
        source_cost_usd: None,
        estimated_cost_usd: Some(0.01),
        cache_savings_usd: None,
        cost_basis: Some("estimated".into()),
        price_snapshot_id: None,
        metadata: json!({"granularity": "event"}),
    };
    put_record(&db.connection, "local", "", &record).unwrap();
    db.connection
        .execute(
            "INSERT OR IGNORE INTO coverage_choices(date,client,source,batch_id) VALUES ('2026-12-04','codex','local','')",
            [],
        )
        .unwrap();

    let filter = Filter {
        from: Some("2026-12-09".into()),
        to: Some("2026-12-09".into()),
        timestamp_from_ms: Some(start_ms),
        timestamp_to_ms: Some(end_ms),
        ..Filter::default()
    };
    let live = queries::live_usage(&mut db, &filter).unwrap();
    let value = serde_json::to_value(&live).unwrap();
    assert_eq!(value["summary"]["tokens"].as_i64(), Some(37));
    assert_eq!(value["summary"]["recordCount"].as_i64(), Some(1));
}

#[tokio::test]
async fn persistent_cache_still_records_antigravity_transcript_only_subagent_spawns() {
    let temp = TempDir::new().unwrap();
    let home = temp.path();
    let config = Config {
        home_dir: home.into(),
        ..Config::default()
    };
    let mut db = Database::open(&home.join("db")).unwrap();
    let mut cache = DiagnosticCache::persistent();

    let first = collect_once(&config, &mut cache).await.unwrap();
    let before = persist_with_cache(&mut db, first, &mut cache).unwrap();

    // Add ONLY an Antigravity subagent transcript.jsonl (no usage DB/log changes).
    let log_dir = home.join(".gemini/antigravity/brain/parent-1/.system_generated/logs");
    fs::create_dir_all(&log_dir).unwrap();
    let line = json!({
        "type": "GENERIC",
        "created_at": "2026-12-09T02:00:00Z",
        "content": "Created the following subagent: {\"conversationId\":\"child-1\"}"
    });
    fs::write(log_dir.join("transcript.jsonl"), format!("{line}\n")).unwrap();

    let second = collect_once(&config, &mut cache).await.unwrap();
    let after = persist_with_cache(&mut db, second, &mut cache).unwrap();

    let spawn_count: i64 = db
        .connection
        .query_row("SELECT count(*) FROM antigravity_subagent_spawns", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(spawn_count, 1);
    assert_eq!(after.revision, before.revision + 1);
}

#[test]
fn continuous_codex_appends_respect_live_min_gap() {
    let home = TempDir::new().unwrap();
    let data = TempDir::new().unwrap();
    let config = Config {
        home_dir: home.path().into(),
        interval_seconds: 3600,
        ..Config::default()
    };
    config.save(data.path()).unwrap();

    let mut child = Command::new(env!("CARGO_BIN_EXE_tokenory"))
        .args([
            "--data-dir",
            data.path().to_str().unwrap(),
            "worker",
            "--stdio",
        ])
        .env("XDG_CACHE_HOME", data.path().join("cache"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
        .unwrap();
    let mut input = child.stdin.take().unwrap();
    let output = child.stdout.take().unwrap();
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        for line in BufReader::new(output).lines() {
            if tx
                .send(serde_json::from_str::<Value>(&line.unwrap()).unwrap())
                .is_err()
            {
                break;
            }
        }
    });

    let wait_for = |field: &str, value: &str| -> Value {
        let deadline = Instant::now() + Duration::from_secs(12);
        loop {
            let msg = rx
                .recv_timeout(deadline.saturating_duration_since(Instant::now()))
                .unwrap_or_else(|e| panic!("waiting for {field}={value}: {e}"));
            if msg[field] == value {
                return msg;
            }
        }
    };
    wait_for("event", "scanFinished");

    let dir = home.path().join(".codex/sessions/2026/12/09");
    fs::create_dir_all(&dir).unwrap();
    let path = dir.join("stream.jsonl");
    let header = format!(
        "{}\n{}\n",
        json!({"timestamp":"2026-12-09T01:00:00Z","type":"session_meta","payload":{"id":"stream-1","model_provider":"openai"}}),
        json!({"timestamp":"2026-12-09T01:00:00Z","type":"turn_context","payload":{"model":"gpt-5.4"}})
    );
    let event = |n: i64| {
        format!(
            "{}\n",
            json!({
                "timestamp": format!("2026-12-09T01:00:{n:02}Z"),
                "type": "event_msg",
                "payload": {
                    "type": "token_count",
                    "info": {
                        "total_token_usage": {
                            "input_tokens": n * 100,
                            "cached_input_tokens": 0,
                            "output_tokens": 10,
                            "reasoning_output_tokens": 0,
                            "total_tokens": n * 100 + 10
                        }
                    }
                }
            })
        )
    };
    fs::write(&path, header + &event(1)).unwrap();
    wait_for("event", "todayUsageChanged");
    let first_change = Instant::now();

    // Rapidly append multiple events while live scans are running / queued.
    let mut file = fs::OpenOptions::new().append(true).open(&path).unwrap();
    for n in 2..=6 {
        std::thread::sleep(Duration::from_millis(120));
        file.write_all(event(n).as_bytes()).unwrap();
        file.flush().unwrap();
    }
    wait_for("event", "todayUsageChanged");
    let gap = first_change.elapsed();
    assert!(
        gap >= Duration::from_millis(1300),
        "expected >= 1.3s gap between consecutive live scans, got {gap:?}"
    );

    writeln!(input, "{}", json!({"version":1,"id":"bye","operation":"shutdown"})).unwrap();
    input.flush().unwrap();
    let _ = child.wait();
}

#[tokio::test]
async fn unpriced_live_write_is_covered_after_a_no_change_full_scan() {
    use tokens_core::pricing::{ModelPricing, PricingService};
    let home = TempDir::new().unwrap();
    let mut ledger = CachedLedger::new(home.path());
    tokenory::pricing::initialize(&mut ledger.db).unwrap();
    let active = home.path().join(".codex/sessions/active.jsonl");
    write_codex_rollout(&active, "a", "turn-1", 1000, 500);
    let data = fs::read_to_string(&active).unwrap().replace("gpt-5.4", "unlisted-model");
    fs::write(&active, data).unwrap();
    let live = collect_live_changes(&ledger.config, &mut ledger.cache, Some(vec![active])).await.unwrap();
    assert_eq!(persist_with_cache(&mut ledger.db, live, &mut ledger.cache).unwrap().added, 1);
    let full = ledger.scan(1, 1500).await;
    assert_eq!((full.added, full.updated), (0, 0));
    let service = PricingService::new([("openai/unlisted-model".into(), ModelPricing {
        input_cost_per_token: Some(2e-6),
        output_cost_per_token: Some(8e-6),
        ..Default::default()
    })].into_iter().collect(), Default::default());
    assert!(tokenory::price_coverage::extend_from_service(&mut ledger.db, &service).unwrap());
    let row: UsageRecord = serde_json::from_str(&local_records(&ledger.db)[0]).unwrap();
    assert!((row.estimated_cost_usd.unwrap() - 0.006).abs() < 1e-12);
}

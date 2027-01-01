// [INPUT]: 临时账本、配置和真正的 worker 进程。
// [OUTPUT]: 校验按回合时长加权的半开窗口查询、订阅周期的模型组、本机用量和计价覆盖、普通请求、明细有效费率与原始目录、错误、退出、进程锁、异步年度请求和完整多帧快照。
// [POS]: Rust worker 的进程级 IPC 回归。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use serde_json::{json, Value};
use std::{
    io::{BufRead, BufReader, Write},
    process::{Command, Stdio},
    sync::mpsc,
    time::Duration,
};
use tokenory::{
    db::{put_record, Database},
    usage::UsageRecord,
};

#[test]
#[cfg(target_os = "macos")]
fn manual_scan_waits_for_running_incremental_collection() {
    struct Worker(std::process::Child);
    impl Drop for Worker {
        fn drop(&mut self) {
            let _ = self.0.kill();
            let _ = self.0.wait();
        }
    }

    let data = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    let sessions = home.path().join(".codex/sessions");
    std::fs::create_dir_all(&sessions).unwrap();
    let rollout = sessions.join("rollout-live.jsonl");
    let finished_rollout = home.path().join("finished-rollout");
    // The first scan registers this rollout with the active-file poller.
    std::fs::write(&rollout, "{}\n").unwrap();
    std::fs::write(&finished_rollout, "{}\n").unwrap();
    tokenory::config::Config {
        home_dir: home.path().into(),
        interval_seconds: 86400,
        ..Default::default()
    }
    .save(data.path())
    .unwrap();
    let mut child = Worker(
        Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
            .args([
                "--data-dir",
                data.path().to_str().unwrap(),
                "worker",
                "--stdio",
            ])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .unwrap(),
    );
    let mut input = child.0.stdin.take().unwrap();
    let output = child.0.stdout.take().unwrap();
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
    let deadline = std::time::Instant::now() + Duration::from_secs(40);
    let receive = |phase| {
        let message = rx
            .recv_timeout(deadline.saturating_duration_since(std::time::Instant::now()))
            .unwrap_or_else(|error| panic!("worker timeout during {phase}: {error}"));
        assert_ne!(
            message["event"], "scanFailed",
            "worker scan failed during {phase}: {message}"
        );
        message
    };
    while receive("initial scan")["event"] != "scanFinished" {}

    // The replacement is visible to the active-file poller even without FSEvents.
    // A held pipe keeps the incremental reader blocked until the manual request is queued.
    let pipe = home.path().join("blocked-rollout");
    assert!(Command::new("/usr/bin/mkfifo")
        .arg(&pipe)
        .status()
        .unwrap()
        .success());
    let hold = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(&pipe)
        .unwrap();
    std::fs::rename(&pipe, &rollout).unwrap();
    let mut query = |operation| {
        writeln!(
            input,
            "{}",
            json!({"version":1,"id":operation,"operation":operation})
        )
        .unwrap();
        input.flush().unwrap();
        loop {
            let message = receive(operation);
            if message["id"] == operation {
                break message;
            }
        }
    };
    while query("status")["result"]["scanning"] != true {
        assert!(std::time::Instant::now() < deadline, "missing incremental scan");
        std::thread::sleep(Duration::from_millis(10));
    }
    let reply = query("scan");
    assert_eq!(reply["result"], json!({"started":false,"queued":true}));
    // The next read must see a regular rollout. Closing the pipe ends a read already in progress.
    std::fs::rename(&finished_rollout, &rollout).unwrap();
    drop(hold);
    while receive("waiting for queued scan to start")["event"] != "scanStarted" {}
    while receive("waiting for queued scan to finish")["event"] != "scanFinished" {}
    drop(input);
    assert!(child.0.wait().unwrap().success());
}

#[test]
fn worker_streams_a_complete_snapshot_and_stays_available() {
    let data = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    tokenory::config::Config {
        home_dir: home.path().into(),
        ..Default::default()
    }
    .save(data.path())
    .unwrap();
    let model = format!("model\"{}\\end", "程".repeat(400_000));
    {
        let db = Database::open(data.path()).unwrap();
        let record: UsageRecord = serde_json::from_value(json!({
            "key":"private-row", "client":"codex", "provider":"test", "model":model,
            "date":"2026-11-06", "tokens":{"input":7,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0}
        }))
        .unwrap();
        put_record(&db.connection, "local", "", &record).unwrap();
        db.connection
            .execute(
                "INSERT INTO coverage_choices VALUES ('2026-11-06','codex','local','')",
                [],
            )
            .unwrap();
    }
    let mut input = Vec::new();
    for (id, operation, payload) in [
        ("snapshot", "deviceUsageSnapshot", json!({"stream":true})),
        ("status", "status", json!({})),
    ] {
        writeln!(
            input,
            "{}",
            json!({"version":1,"id":id,"operation":operation,"payload":payload})
        )
        .unwrap();
    }
    let response = assert_cmd::Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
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
    let mut assembled = String::new();
    let mut chunks = 0;
    let mut completed = false;
    let mut worker_still_available = false;
    for line in BufReader::new(response.get_output().stdout.as_slice()).lines() {
        let line = line.unwrap();
        assert!(line.len() < 64 * 1024 * 1024);
        let message: Value = serde_json::from_str(&line).unwrap();
        match message["id"].as_str() {
            Some("snapshot") if message["snapshotChunk"].is_object() => {
                assert!(!completed, "received a chunk after completion");
                assert_eq!(message["snapshotChunk"]["index"], chunks);
                assembled.push_str(message["snapshotChunk"]["json"].as_str().unwrap());
                chunks += 1;
            }
            Some("snapshot") => {
                assert!(chunks > 1, "the fixture must span several worker messages");
                assert_eq!(message["result"]["chunks"], chunks);
                completed = true;
            }
            Some("status") => worker_still_available = message["result"].is_object(),
            _ => {}
        }
    }
    assert!(completed);
    let snapshot: Value = serde_json::from_str(&assembled).unwrap();
    assert_eq!(snapshot["buckets"].as_array().unwrap().len(), 1);
    assert_eq!(
        snapshot["buckets"][0]["model"].as_str(),
        Some(model.as_str())
    );
    assert_eq!(snapshot["buckets"][0]["summary"]["tokens"], 7);
    assert!(worker_still_available);
}

#[test]
fn worker_queries_errors_writer_lock_and_eof_are_real_process_behaviors() {
    let data = tempfile::tempdir().unwrap();
    let archived_id = {
        let mut db = Database::open(data.path()).unwrap();
        tokenory::pricing::save_snapshot(&mut db, tokenory::pricing::PriceSnapshot::bundled_reference()).unwrap()
    };
    let home = tempfile::tempdir().unwrap();
    let codex = home.path().join(".codex");
    let thread = "01912345-1234-7abc-8abc-abcdef123456";
    std::fs::create_dir(&codex).unwrap();
    std::fs::write(
        codex.join("session_index.jsonl"),
        json!({"id": thread, "thread_name": "Review usage filters"}).to_string(),
    )
    .unwrap();
    let config = tokenory::config::Config {
        home_dir: home.path().into(),
        ..Default::default()
    };
    config.save(data.path()).unwrap();
    let exe = assert_cmd::cargo::cargo_bin!("tokenory");
    let mut child = Command::new(exe)
        .args([
            "--data-dir",
            data.path().to_str().unwrap(),
            "worker",
            "--stdio",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = child.stdin.take().unwrap();
    let output = child.stdout.take().unwrap();
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        for line in BufReader::new(output).lines() {
            tx.send(line.unwrap()).ok();
        }
    });
    let request =
        |input: &mut std::process::ChildStdin, id: &str, operation: &str, payload: Value| {
            writeln!(
                input,
                "{}",
                json!({"version":1,"id":id,"operation":operation,"payload":payload})
            )
            .unwrap();
            input.flush().unwrap();
        };
    let response = |id: &str| -> Value {
        loop {
            let s = rx
                .recv_timeout(Duration::from_secs(10))
                .expect("worker response timeout");
            let v: Value = serde_json::from_str(&s).expect("stdout must only contain JSON lines");
            if v["id"] == id {
                return v;
            }
        }
    };
    request(&mut input, "report", "overview", json!({}));
    let v = response("report");
    assert_eq!(v["result"]["summary"]["tokens"], 0);
    let mut row = json!({
        "source": "local", "batchId": "", "key": "a", "client": "codex",
        "provider": "openai", "model": "gpt-6.2-astra", "priceSnapshotId": archived_id,
        "date": "2026-11-04", "timestampMs": 1_793_750_400_000_i64, "estimatedCostUsd": 10.8,
        "tokens": {"input": 300000, "output": 10000, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0},
        "metadata": {"inferenceSpeed": {"speed": "fast"}}
    });
    request(&mut input, "fast", "recordPricing", row.clone());
    let quote = response("fast");
    assert!(quote["result"]["entries"].is_null());
    assert!(quote["result"]["entryCount"].as_u64().unwrap() > 1);
    assert!((quote["result"]["rates"]["input"].as_f64().unwrap() - 32.).abs() < 1e-10);
    row["metadata"] = json!({});
    row["estimatedCostUsd"] = json!(5.4);
    request(&mut input, "standard", "recordPricing", row);
    let standard = response("standard");
    assert!((standard["result"]["rates"]["input"].as_f64().unwrap() - 16.).abs() < 1e-10);
    request(&mut input, "raw", "priceSnapshot", json!({"id": archived_id}));
    let raw = response("raw");
    assert_eq!(raw["result"]["entries"].as_array().unwrap().len(), quote["result"]["entryCount"].as_u64().unwrap() as usize);
    request(&mut input, "usage", "dailySourceUsage", json!({}));
    assert_eq!(response("usage")["result"], json!([]));
    request(&mut input, "defaults", "defaultScanPaths", json!({}));
    let defaults = response("defaults");
    let codex_roots = defaults["result"]["codex"].as_array().unwrap();
    assert!(codex_roots.contains(&json!(home.path().join(".codex/sessions"))));
    let mut duplicate = config.clone();
    duplicate.extra_scan_paths.insert("codex".into(), vec![home.path().join(".codex/sessions")]);
    request(&mut input, "duplicate", "updateSettings", serde_json::to_value(duplicate).unwrap());
    assert!(response("duplicate")["error"].is_object());
    request(&mut input, "unchanged", "settings", json!({}));
    assert_eq!(response("unchanged")["result"]["extraScanPaths"], json!({}));
    let mut valid = config.clone();
    valid.extra_scan_paths.insert("codex".into(), vec![home.path().join("extra-sessions")]);
    request(&mut input, "savePaths", "updateSettings", serde_json::to_value(&valid).unwrap());
    assert!(response("savePaths")["error"].is_null());
    assert_eq!(tokenory::config::Config::load(data.path()).unwrap().extra_scan_paths, valid.extra_scan_paths);
    request(&mut input, "snapshot", "deviceUsageSnapshot", json!({}));
    let snapshot = response("snapshot");
    assert_eq!(snapshot["result"]["schemaVersion"], 1);
    assert_eq!(snapshot["result"]["timezone"], "Asia/Shanghai");
    assert_eq!(snapshot["result"]["buckets"], json!([]));
    assert_eq!(snapshot["result"]["subagentStarts"], json!([]));
    request(&mut input, "bad", "overview", json!({"from":"2026-02-30"}));
    assert!(response("bad")["error"].is_object());
    request(&mut input, "turns", "codexTurns", json!({"from":"2026-11-14","to":"2026-11-14"}));
    let turns = response("turns");
    assert_eq!(turns["result"]["turns"], json!([]));
    assert_eq!(turns["result"]["models"], json!([]));
    request(&mut input, "badTurns", "codexTurns", json!({"from":"2026-02-30"}));
    assert!(response("badTurns")["error"].is_object());
    request(&mut input, "turnAnalytics", "turnAnalytics", json!({}));
    let turns = response("turnAnalytics");
    assert_eq!(turns["result"]["clients"], json!([]));
    assert!(turns["result"]["capabilities"].is_array());
    let rollout = format!("rollout-2026-11-14T08-00-00-{thread}");
    for (client, session, title) in [
        ("codex", thread, Some("Review usage filters")),
        ("codex", rollout.as_str(), Some("Review usage filters")),
        ("claude", thread, None),
        ("codex", "untitled", None),
    ] {
        request(&mut input, "title", "conversationTitle", json!({"client": client, "sessionId": session}));
        assert_eq!(response("title")["result"], json!({"title": title}));
    }
    request(&mut input, "unknown", "invented", json!({}));
    assert_eq!(response("unknown")["error"]["code"], "invalidRequest");
    request(&mut input, "status", "status", json!({}));
    assert!(response("status")["result"].is_object());
    let other = Command::new(exe)
        .args(["--data-dir", data.path().to_str().unwrap(), "scan"])
        .output()
        .unwrap();
    assert!(!other.status.success());
    assert!(String::from_utf8_lossy(&other.stderr).contains("already running"));
    drop(input);
    let deadline = std::time::Instant::now() + Duration::from_secs(4);
    loop {
        if child.try_wait().unwrap().is_some() {
            break;
        }
        if std::time::Instant::now() > deadline {
            child.kill().unwrap();
            panic!("worker must exit on parent EOF");
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn worker_drains_annual_queries_by_id_after_stdin_closes() {
    let data = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    tokenory::config::Config {
        home_dir: home.path().into(),
        ..Default::default()
    }
    .save(data.path())
    .unwrap();
    let mut input = Vec::new();
    for (id, operation, payload) in [
        ("first", "annualRecap", json!({"year":2026})),
        ("status", "status", json!({})),
        ("years", "available_recap_years", json!({})),
        ("bad", "annualRecap", json!({"year":"invalid"})),
        ("repeat", "annual_recap", json!({"year":2026})),
    ] {
        writeln!(input, "{}", json!({"version":1,"id":id,"operation":operation,"payload":payload})).unwrap();
    }
    let replies = run_requests(data.path(), input);
    assert_eq!(replies["first"]["result"]["year"], 2026);
    assert_eq!(replies["first"]["result"], replies["repeat"]["result"]);
    assert_eq!(replies["years"]["result"]["years"], json!([]));
    assert!(replies["status"]["result"]["revision"].is_number());
    assert_eq!(replies["bad"]["error"]["code"], "invalidRequest");
}

fn run_requests(data: &std::path::Path, input: Vec<u8>) -> std::collections::HashMap<String, Value> {
    let response = assert_cmd::Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
        .arg("--data-dir")
        .arg(data)
        .args(["worker", "--stdio"])
        .write_stdin(input)
        .timeout(Duration::from_secs(15))
        .assert()
        .success();
    let mut replies = std::collections::HashMap::new();
    for line in BufReader::new(response.get_output().stdout.as_slice()).lines() {
        let message: Value = serde_json::from_str(&line.unwrap()).unwrap();
        if let Some(id) = message["id"].as_str() {
            assert!(replies.insert(id.to_owned(), message).is_none());
        }
    }
    replies
}

#[test]
fn subscription_windows_keep_exact_filters_local_coverage_and_archived_prices() {
    let data = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    tokenory::config::Config {
        home_dir: home.path().into(),
        ..Default::default()
    }
    .save(data.path())
    .unwrap();
    let db = Database::open(data.path()).unwrap();
    let mut input = Vec::new();
    // The archived date is deliberately different from the request time.
    for (i, (client, provider, ts, kind, tokens, cost)) in [
        ("codex", "OpenAI", Some(999), "event", 1, None),
        ("codex", "OpenAI", Some(1000), "event", 10, Some(0.25)),
        ("codex", "org", Some(1999), "event", 12, None),
        ("codex", "openai", Some(2000), "event", 25, None),
        ("codex", "openai", Some(3000), "event", 30, Some(0.0)),
        ("codex", "openai", Some(4000), "event", 40, Some(1.0)),
        ("pi", "openai", Some(1500), "sourceRecord", 3, Some(0.5)),
        ("codex-copy", "openai", Some(1100), "event", 80, None),
        ("codex", "openai-copy", Some(1200), "event", 160, None),
        ("codex", "openai", Some(1250), "day", 320, None),
        ("codex", "openai", None, "event", 640, None),
        ("codex", "openai", Some(0), "sourceRecord", 1280, None),
        ("copilot", "openai", Some(1300), "event", 2560, None),
    ]
    .into_iter()
    .enumerate()
    {
        let record: UsageRecord = serde_json::from_value(json!({
            "key":i.to_string(), "date":"2026-12-30", "client":client, "provider":provider,
            "model":"openai", "timestampMs":ts, "metadata":{"granularity":kind},
            "tokens":{"input":tokens,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0},
            "estimatedCostUsd":cost, "sourceCostUsd":999.0
        }))
        .unwrap();
        put_record(&db.connection, "local", "", &record).unwrap();
        // A selected import hides both its own amount and the superseded local row.
        if client == "copilot" {
            put_record(&db.connection, "tokens-ci", "batch", &record).unwrap();
            db.connection
                .execute(
                    "INSERT INTO coverage_choices VALUES ('2026-12-30',?1,'tokens-ci','batch')",
                    [client],
                )
                .unwrap();
        } else {
            db.connection
                .execute(
                    "INSERT OR IGNORE INTO coverage_choices VALUES ('2026-12-30',?1,'local','')",
                    [client],
                )
                .unwrap();
        }
    }
    let revision = tokenory::db::advance_revision(&db.connection).unwrap();
    drop(db);
    let range = json!([{"fromMs":1000,"toMs":2000}]);
    for (id, operation, payload) in [
        (
            "usage",
            "subscriptionUsage",
            json!({
                "clients":["CODEX","pi","copilot"], "providers":["openai","ORG","openai"],
                "windows":[{"fromMs":3000,"toMs":4000},{"fromMs":1000,"toMs":2000},
                           {"fromMs":2000,"toMs":3000},{"fromMs":0,"toMs":998}]
            }),
        ),
        ("years", "availableRecapYears", json!({})),
        (
            "client",
            "subscriptionUsage",
            json!({
                "clients":["codex"], "providers":[], "windows":range
            }),
        ),
        ("status", "status", json!({})),
        (
            "provider",
            "subscriptionUsage",
            json!({
                "clients":[], "providers":["OpenAI"], "windows":range
            }),
        ),
    ] {
        writeln!(
            input,
            "{}",
            json!({
                "version":1,"id":id,"operation":operation,"payload":payload
            })
        )
        .unwrap();
    }
    let replies = run_requests(data.path(), input);
    let report = &replies["usage"]["result"];
    assert!(report["ledgerRevision"].as_i64().unwrap() >= revision);
    assert_eq!(
        report["windows"],
        json!([
            {"fromMs":3000,"toMs":4000,"tokens":30,"knownEstimatedCostUsd":0.0,
             "unpricedTokens":0,"recordCount":1,"sourceRecordCount":0},
            {"fromMs":1000,"toMs":2000,"tokens":25,"knownEstimatedCostUsd":0.75,
             "unpricedTokens":12,"recordCount":3,"sourceRecordCount":1},
            {"fromMs":2000,"toMs":3000,"tokens":25,"knownEstimatedCostUsd":null,
             "unpricedTokens":25,"recordCount":1,"sourceRecordCount":0},
            {"fromMs":0,"toMs":998,"tokens":0,"knownEstimatedCostUsd":null,
             "unpricedTokens":0,"recordCount":0,"sourceRecordCount":0}
        ])
    );
    assert_eq!(replies["client"]["result"]["windows"][0]["tokens"], 182);
    assert_eq!(replies["provider"]["result"]["windows"][0]["tokens"], 93);
    assert!(replies["years"]["result"]["years"].is_array());
    assert!(replies["status"]["result"]["revision"].is_number());
}

#[test]
fn subscription_model_groups_intersect_the_original_scope_and_window() {
    let data = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    tokenory::config::Config {
        home_dir: home.path().into(),
        ..Default::default()
    }
    .save(data.path())
    .unwrap();
    let db = Database::open(data.path()).unwrap();
    for (i, (client, provider, model, ts, tokens)) in [
        ("antigravity", "google", "gemini-4-helium", 1000, 1),
        ("antigravity", "anthropic", "claude-opus-5-5", 1500, 2),
        ("antigravity", "openai", "gpt-oss-120b", 1999, 4),
        ("antigravity", "google", "gemini-4-helium", 2000, 8),
        ("claude", "anthropic", "claude-opus-5-5", 1000, 16),
        ("claude", "anthropic", "claude-3-5-sonnet", 1500, 32),
        ("claude", "anthropic", "claude-fable-5", 1999, 64),
        ("claude", "other", "claude-opus-5-5", 1000, 128),
        ("codex", "openai", "gpt-5.3-codex-spark", 1000, 256),
        ("codex", "openai", "gpt-5.3-codex", 1999, 512),
        ("codex", "other", "gpt-5.3-codex-spark", 1500, 1024),
    ]
    .into_iter()
    .enumerate()
    {
        let record: UsageRecord = serde_json::from_value(json!({
            "key":i.to_string(), "date":"2026-12-30", "client":client, "provider":provider,
            "model":model, "timestampMs":ts, "metadata":{"granularity":"event"},
            "tokens":{"input":tokens,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0},
            "estimatedCostUsd":tokens as f64 / 8.0
        }))
        .unwrap();
        put_record(&db.connection, "local", "", &record).unwrap();
        db.connection
            .execute(
                "INSERT OR IGNORE INTO coverage_choices VALUES ('2026-12-30',?1,'local','')",
                [client],
            )
            .unwrap();
    }
    drop(db);
    let groups = [
        ("gemini", "antigravity", 1),
        ("claudeGpt", "antigravity", 6),
        ("opus", "claude", 16),
        ("sonnet", "claude", 32),
        ("fable", "claude", 64),
        ("spark", "codex", 256),
        ("codexMain", "codex", 512),
        ("%", "codex", -1),
        ("claudeGPT", "antigravity", -1),
    ];
    let mut input = Vec::new();
    for (group, client, _) in groups {
        writeln!(
            input,
            "{}",
            json!({
                "version":1, "id":group, "operation":"subscriptionUsage",
                "payload":{"clients":[client],"providers":["google","anthropic","openai"],
                           "modelGroup":group, "windows":[{"fromMs":1000,"toMs":2000}]}
            })
        )
        .unwrap();
    }
    let replies = run_requests(data.path(), input);
    for (group, _, expected) in groups {
        let reply = &replies[group];
        if expected < 0 {
            assert_eq!(reply["error"]["code"], "invalidRequest", "{group}");
        } else {
            let window = &reply["result"]["windows"][0];
            assert_eq!(window["tokens"], expected, "{group}: {reply}");
            assert_eq!(
                window["knownEstimatedCostUsd"],
                expected as f64 / 8.0,
                "{group}"
            );
        }
    }
}

#[test]
fn subscription_windows_reject_unscoped_overlapping_and_excessive_reads() {
    let data = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    tokenory::config::Config {
        home_dir: home.path().into(),
        ..Default::default()
    }
    .save(data.path())
    .unwrap();
    let mut input = Vec::new();
    let range = json!([{"fromMs":1000,"toMs":2000}]);
    let clients = json!(["codex"]);
    let invalid = [
        (json!([]), range.clone()),
        (json!([" "]), range.clone()),
        (json!(["codex\u{0}"]), range.clone()),
        (json!(["x".repeat(129)]), range.clone()),
        (json!(vec!["a"; 129]), range.clone()),
        (clients.clone(), json!([])),
        (clients.clone(), json!([{"fromMs":-1,"toMs":2000}])),
        (clients.clone(), json!([{"fromMs":1000,"toMs":1000}])),
        (clients.clone(), json!([{"fromMs":1,"toMs":i64::MAX}])),
        (
            clients.clone(),
            json!([{"fromMs":1200,"toMs":2000},{"fromMs":1000,"toMs":1201}]),
        ),
        (
            clients.clone(),
            json!([{"fromMs":1,"toMs":1000,"typo":true}]),
        ),
        (
            clients,
            json!((1..=17)
                .map(|i| json!({"fromMs":i,"toMs":i+1}))
                .collect::<Vec<_>>()),
        ),
    ];
    for (id, (clients, windows)) in invalid.iter().enumerate() {
        writeln!(
            input,
            "{}",
            json!({
                "version":1,"id":id.to_string(),"operation":"subscriptionUsage",
                "payload":{"clients":clients,"providers":[],"windows":windows}
            })
        )
        .unwrap();
    }
    let replies = run_requests(data.path(), input);
    assert_eq!(replies.len(), invalid.len());
    for (id, reply) in replies {
        assert_eq!(
            reply["error"]["code"], "invalidRequest",
            "case {id}: {reply}"
        );
    }
}

#[test]
fn worker_reports_only_weighted_turn_speed_for_a_half_open_window() {
    let data = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    tokenory::config::Config {
        home_dir: home.path().into(),
        ..Default::default()
    }
    .save(data.path())
    .unwrap();
    let db = Database::open(data.path()).unwrap();
    for (client, start, tokens, duration) in [
        ("codex", 9, 999, 10),
        ("codex", 10, 20, 500),
        ("claude", 19, 30, 1500),
        ("claude", 20, 999, 10),
    ] {
        let body = json!({"startMs":start,"generatedTokens":tokens,"durationMs":duration});
        db.connection.execute(
            "INSERT INTO codex_turns(id, date, model, body, client) VALUES (?1, '1970-01-01', 'm', ?2, ?3)",
            rusqlite::params![start.to_string(), body.to_string(), client],
        ).unwrap();
    }
    drop(db);
    let mut input = Vec::new();
    for (id, from, to) in [("window", 10, 20), ("empty", 21, 22), ("invalid", 10, 10)] {
        writeln!(input, "{}", json!({
            "version":1, "id":id, "operation":"turnSpeed",
            "payload":{"timestampFromMs":from, "timestampToMs":to}
        })).unwrap();
    }
    let replies = run_requests(data.path(), input);
    assert_eq!(replies["window"]["result"], json!({"averageSpeed":25.0}));
    assert_eq!(replies["empty"]["result"], json!({"averageSpeed":null}));
    assert_eq!(replies["invalid"]["error"]["code"], "invalidRequest");
}

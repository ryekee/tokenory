// [INPUT]: Isolated ledgers and standard and tiered price feeds.
// [OUTPUT]: Verify exact boundaries, historical rates, model identity and independent caches.
// [POS]: Regression coverage for tiered official API estimates.
use serde_json::{json, Value};
use tokenory::{
    db::{put_record, Database},
    pricing::{estimate, load_snapshot, PriceSnapshot},
    remote_pricing::{apply_feeds, Feed},
    usage::UsageRecord,
};
use tokens_core::pricing::PricingService;

fn tier(provider: &str, model: &str, threshold: i64) -> Value {
    let source = match provider {
        "xai" => "https://docs.grok.com/developers/models",
        "meta" => "https://dev.meta.ai/docs/pricing-rate-limits",
        _ => "https://platform.claude.com/docs/en/about-claude/pricing",
    };
    json!({"provider":provider,"model":model,"source":source,"longContextFrom":threshold,
        "standard":{"input":2,"output":6,"cacheRead":0.5,"cacheWrite":2.5},
        "longContext":{"input":4,"output":12,"cacheRead":1,"cacheWrite":5}, "fast":2})
}
fn feed(schema: u32, revision: u64, entries: Value) -> Value {
    json!({"schemaVersion":schema,"revision":revision,"effectiveAt":"2025-01-01T00:00:00Z","entries":entries})
}
fn parse(raw: &Value) -> Feed {
    Feed::parse(&serde_json::to_vec(raw).unwrap()).unwrap()
}
fn row(provider: &str, model: &str, prompt: i64) -> UsageRecord {
    serde_json::from_value(json!({"key": "fixture", "client":"codex","provider": provider,
        "model":model,"date":"2026-12-12","timestampMs":1797048000000u64,"metadata":{"granularity":"event"},
        "tokens":{"input":prompt-1000,"cacheRead":700,"cacheWrite":300,"output":400,"reasoning":100}
    })).unwrap()
}
fn basic(model: &str, input: f64) -> Value {
    json!({"provider":"openai","model":model,"source":"https://developers.openai.com/api/docs/pricing",
           "standard":{"input":input,"output":10,"cacheRead":0.1,"cacheWrite":3}})
}
fn cost(prompt: i64, multiplier: f64) -> f64 {
    ((prompt - 1_000) as f64 * 2. + 700. * 0.5 + 300. * 2.5 + 500. * 6.) * multiplier / 1e6
}
fn check(snapshot: &PriceSnapshot, record: &UsageRecord, expected: f64) {
    let result = estimate("local", record, snapshot);
    assert!(
        (result.cost.unwrap() - expected).abs() < 1e-10,
        "{result:?}"
    );
}
#[test]
fn switches_whole_request_at_the_inclusive_archived_threshold() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let service = PricingService::new(Default::default(), Default::default());
    for (index, (provider, model, threshold)) in [
        ("xai", "grok-tier", 200000),
        ("meta", "muse-tier", 200001),
        ("anthropic", "claude-tier", 100001),
    ]
    .into_iter()
    .enumerate()
    {
        let id = apply_feeds(
            &mut db,
            &service,
            None,
            Some(parse(&feed(
                2,
                index as u64 + 1,
                json!([tier(provider, model, threshold)]),
            ))),
        )
        .unwrap();
        let archived = load_snapshot(&db.connection, &id).unwrap();
        for prompt in [threshold - 1, threshold, threshold + 1] {
            let mut r = row(provider, model, prompt);
            let factor = if prompt >= threshold { 2. } else { 1. };
            let total = cost(prompt, factor);
            check(&archived, &r, total);
            r.estimated_cost_usd = Some(total);
            let rates = archived.record_pricing("local", &r).rates.unwrap();
            assert!((rates.output.unwrap() - 6. * factor).abs() < 1e-10);
            assert!((rates.cache_write.unwrap() - 2.5 * factor).abs() < 1e-10);
            r.metadata["inferenceSpeed"] = json!({"speed":"fast"});
            check(&archived, &r, total * 2.);
            r.metadata["inferenceSpeed"] = json!({"speed":"ultrafast"});
            assert!(estimate("local", &r, &archived).cost.is_none());
            r.metadata = json!({"granularity":"day"});
            check(&archived, &r, cost(prompt, 1.));
        }
        assert!(
            estimate("local", &row("reseller", model, threshold), &archived)
                .cost
                .is_none()
        );
        let catalog = tokenory::price_catalog::entries(Some(&archived)).unwrap();
        let displayed = catalog
            .iter()
            .find(|entry| entry.provider == provider && entry.model == model)
            .unwrap();
        assert_eq!(displayed.rates.input_cost_per_token, Some(2e-6));
        assert!(displayed
            .rates
            .input_cost_per_token_above_272k_tokens
            .is_none());
        let mut old_reader_view = serde_json::to_value(&archived).unwrap();
        old_reader_view
            .as_object_mut()
            .unwrap()
            .remove("contextTiers");
        let old_reader_snapshot: PriceSnapshot = serde_json::from_value(old_reader_view).unwrap();
        assert!(estimate(
            "local",
            &row(provider, model, threshold),
            &old_reader_snapshot
        )
        .cost
        .is_none());
    }
}

#[test]
fn backfills_aliases_and_retains_independent_revisions_after_restart() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let service = PricingService::new(Default::default(), Default::default());
    let model = "muse-example";
    let original = row("unknown", model, 210000);
    let mut same = row("meta", model, 210000);
    same.key = "known".into();
    same.estimated_cost_usd = Some(77.);
    put_record(&db.connection, "local", "", &original).unwrap();
    put_record(&db.connection, "local", "", &same).unwrap();
    let initial = apply_feeds(
        &mut db,
        &service,
        Some(parse(&feed(1, 5, json!([basic("gpt-example", 2.)])))),
        Some(parse(&feed(2, 1, json!([tier("meta", model, 200001)])))),
    )
    .unwrap();
    let query = |db: &Database, key: &str| {
        db.connection
            .query_row(
                "SELECT estimated_cost FROM usage_records WHERE item_key=?1",
                [key],
                |r| r.get::<_, f64>(0),
            )
            .unwrap()
    };
    assert!((query(&db, "fixture") - cost(210000, 2.)).abs() < 1e-10);
    assert_eq!(query(&db, "known"), 77.);
    let mut changed = tier("meta", model, 222222);
    changed["longContext"]["input"] = 8.into();
    let current = apply_feeds(
        &mut db,
        &service,
        Some(parse(&feed(1, 4, json!([basic("gpt-example", 888.)])))),
        Some(parse(&feed(2, 2, json!([changed])))),
    )
    .unwrap();
    let short = estimate(
        "local",
        &row("openai", "gpt-example", 210000),
        &load_snapshot(&db.connection, &initial).unwrap(),
    )
    .cost
    .unwrap();
    drop(db);
    let mut db = Database::open(dir.path()).unwrap();
    let offline = apply_feeds(&mut db, &service, None, None).unwrap();
    for id in [current, offline] {
        let snapshot = load_snapshot(&db.connection, &id).unwrap();
        check(&snapshot, &original, cost(210000, 1.));
        check(&snapshot, &row("openai", "gpt-example", 210000), short);
    }
    check(
        &load_snapshot(&db.connection, &initial).unwrap(),
        &original,
        cost(210000, 2.),
    );
    assert_eq!(query(&db, "known"), 77.);
}

#[test]
fn rejects_unknown_boundaries_and_cross_provider_sources() {
    for schema in [1, 2] {
        let empty = feed(schema, 2, json!([]));
        assert!(Feed::parse(&serde_json::to_vec(&empty).unwrap()).is_err());
    }
    let entry = tier("xai", "grok-tier", 200000);
    for (schema, key, value) in [
        (2, "longContextFrom", json!(0)),
        (2, "longContext", Value::Null),
        (2, "source", json!("https://dev.meta.ai/pricing")),
        (1, "longContextFrom", json!(200001)),
    ] {
        let mut invalid = entry.clone();
        invalid[key] = value;
        assert!(
            Feed::parse(&serde_json::to_vec(&feed(schema, 1, json!([invalid]))).unwrap()).is_err()
        );
    }
}

#[test]
fn startup_does_not_book_flat_cache_before_the_official_refresh() {
    use std::io::{BufRead, BufReader};
    use std::process::{Command, Stdio};

    let dir = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    tokenory::config::Config {
        home_dir: home.path().into(),
        ..Default::default()
    }
    .save(dir.path())
    .unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    tokenory::pricing::initialize(&mut db).unwrap();
    let record = row("anthropic", "claude-tier", 100001);
    put_record(&db.connection, "fixture", "", &record).unwrap();
    drop(db);
    let cache = dir.path().join("core/cache");
    std::fs::create_dir_all(&cache).unwrap();
    let flat = json!({"timestamp": 1, "data": {"anthropic/claude-tier": {
        "input_cost_per_token": 1e-6, "output_cost_per_token": 2e-6,
        "cache_read_input_token_cost": 0.1e-6, "cache_creation_input_token_cost": 1.25e-6
    }}});
    std::fs::write(cache.join("pricing-models-dev.json"), flat.to_string()).unwrap();
    let mut child = Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
        .arg("--data-dir")
        .arg(dir.path())
        .args(["worker", "--stdio"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut events = Vec::new();
    let mut output = BufReader::new(child.stdout.take().unwrap());
    for line in (&mut output).lines() {
        let message: Value = serde_json::from_str(&line.unwrap()).unwrap();
        let event = message["event"].as_str().unwrap().to_owned();
        let done = matches!(event.as_str(), "scanFinished" | "scanFailed");
        events.push(event);
        if done {
            break;
        }
    }
    drop(child.stdin.take());
    assert!(child.wait().unwrap().success());
    assert_eq!(events.last().map(String::as_str), Some("scanFinished"));
    assert!(
        !events.iter().any(|event| event == "pricesUpdated"),
        "{events:?}"
    );
}

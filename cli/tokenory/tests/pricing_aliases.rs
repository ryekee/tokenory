// [INPUT]: 隔离账本、模拟官方目录及独立别名修订。
// [OUTPUT]: 验证工具隔离、完整费率继承、离线回填与历史重放。
// [POS]: 线上别名发布格式与 worker 的回归测试，不接触用户账本。
use serde_json::{json, Value};
use tokenory::{
    db::{put_record, Database},
    pricing::{active_snapshot, estimate, initialize, load_snapshot, save_snapshot, PriceSnapshot},
    pricing_aliases::AliasFeed,
    remote_pricing::{apply_aliases_only, apply_with_aliases, Feed},
    usage::UsageRecord,
};
use tokens_core::pricing::PricingService;

fn envelope(revision: u64, entries: Value) -> Value {
    json!({"schemaVersion":1, "revision":revision, "effectiveAt":"2020-01-01T00:00:00Z", "entries":entries})
}
fn alias(client: &str, model: &str, target: &str) -> Value {
    json!({"client":client, "provider":"openai", "model":model, "target":target})
}
// The reviewed seed will continue to advance independently of app releases.
fn after_seed(delta: u64) -> u64 {
    let seed: Value =
        serde_json::from_slice(include_bytes!("../data/pricing-aliases.json")).unwrap();
    seed["revision"].as_u64().unwrap() + delta
}
fn aliases(delta: u64, entries: Value) -> AliasFeed {
    let revision = after_seed(delta);
    AliasFeed::parse(&serde_json::to_vec(&envelope(revision, entries)).unwrap()).unwrap()
}
fn row(client: &str, model: &str) -> UsageRecord {
    serde_json::from_value(json!({
        "key":client, "client":client, "provider":"openai", "model":model,
        "date":"2026-12-20", "timestampMs":1797753600000i64, "metadata":{"granularity":"event"},
        "tokens":{"input":1_000,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0}
    }))
    .unwrap()
}
fn refresh(db: &mut Database, prices: Option<Value>, aliases: Option<AliasFeed>) -> PriceSnapshot {
    let service = PricingService::new(Default::default(), Default::default());
    let standard = prices.as_ref().is_some_and(|p| p["schemaVersion"] == 1);
    let feed = prices.map(|p| Feed::parse(&serde_json::to_vec(&p).unwrap()).unwrap());
    let (standard, tiers) = if standard { (feed, None) } else { (None, feed) };
    let id = match aliases {
        Some(only) if standard.is_none() && tiers.is_none() => apply_aliases_only(db, only),
        other => apply_with_aliases(db, &service, standard, tiers, other),
    }
    .unwrap();
    load_snapshot(&db.connection, &id).unwrap()
}
fn read(db: &Database, key: &str) -> UsageRecord {
    let body: String = db
        .connection
        .query_row(
            "SELECT body FROM usage_records WHERE item_key=?1",
            [key],
            |r| r.get(0),
        )
        .unwrap();
    serde_json::from_str(&body).unwrap()
}

#[test]
fn parser_checks_scopes_ids_schema_and_direct_targets() {
    let a = alias("codex", "gpt-shadow", "gpt-target");
    let check = |data: &Value| AliasFeed::parse(&serde_json::to_vec(data).unwrap()).is_ok();
    let original = envelope(2, json!([a]));
    assert!(check(&original));
    assert!(check(&envelope(2, json!([]))));
    for (key, value) in [
        ("revision", json!(0)),
        ("revision", json!(1.1)),
        ("schemaVersion", json!(2)),
        ("effectiveAt", json!("yesterday")),
        ("extra", json!(1)),
    ] {
        let mut d = original.clone();
        d[key] = value;
        assert!(!check(&d), "{d}");
    }
    for (key, value) in [
        ("client", "*"),
        ("client", "custom"),
        ("provider", "anthropic"),
        ("model", "unknown"),
        ("model", "codex-auto-review"),
        ("model", "gemini-test"),
        ("model", "gpt-*"),
        ("model", "_bad"),
        ("model", "gpt-target"),
        ("target", "gemini-fake"),
        ("target", "gpt-"),
        ("target", "gpt-SPACE"),
        ("rate", "bad"),
    ] {
        let mut d = original.clone();
        d["entries"][0][key] = json!(value);
        assert!(!check(&d), "{d}");
    }
    for b in [
        a.clone(),
        alias("codex", "gpt-target", "gpt-other"),
        alias("codex", "gpt-target", "gpt-shadow"),
    ] {
        assert!(!check(&envelope(2, json!([a, b]))));
    }
    assert!(AliasFeed::parse(&vec![b' '; 1024 * 1024 + 1]).is_err());
}

#[test]
fn alias_only_updates_are_scoped_backed_up_and_reversible_without_repricing() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    initialize(&mut db).unwrap();
    let model = "gpt-private-preview";
    let request = row("codex", model);
    put_record(&db.connection, "local", "", &request).unwrap();
    let mut known = row("copilot", model);
    known.estimated_cost_usd = Some(99.);
    put_record(&db.connection, "local", "", &known).unwrap();
    let rows = json!([
        alias("copilot", model, "gpt-6.2-sol"),
        alias("codex", model, "gpt-6.2-astra")
    ]);
    let original = refresh(&mut db, None, Some(aliases(5, rows.clone())));
    assert_eq!(estimate("local", &request, &original).cost, Some(0.008));
    assert_eq!(estimate("local", &known, &original).cost, Some(0.002));
    assert!(estimate("local", &row("cursor", model), &original)
        .cost
        .is_none());
    assert_eq!(read(&db, "copilot").estimated_cost_usd, Some(99.));
    let booked = read(&db, "codex");
    assert_eq!(booked.model, model);
    assert_eq!(booked.estimated_cost_usd, Some(0.008));
    assert!(booked
        .cost_basis
        .as_ref()
        .unwrap()
        .contains(&format!("alias revision {}", after_seed(5))));
    assert!(dir.path().join("backups").read_dir().unwrap().any(|e| e
        .unwrap()
        .file_name()
        .to_string_lossy()
        .ends_with("-price-coverage.sqlite3")));
    drop(db);
    let mut db = Database::open(dir.path()).unwrap();
    initialize(&mut db).unwrap();
    let mut future = envelope(after_seed(8), json!([]));
    future["effectiveAt"] = json!("2099-01-01T00:00:00Z");
    for update in [
        None,
        Some(aliases(4, json!([]))),
        Some(aliases(5, json!([]))),
        Some(AliasFeed::parse(&serde_json::to_vec(&future).unwrap()).unwrap()),
    ] {
        let current = refresh(&mut db, None, update);
        assert_eq!(estimate("local", &request, &current).cost, Some(0.008));
    }
    for update in [Some(aliases(6, json!([]))), None, Some(aliases(5, rows))] {
        let withdrawn = refresh(&mut db, None, update);
        assert!(estimate("local", &request, &withdrawn).cost.is_none());
    }
    assert_eq!(
        read(&db, "codex").price_snapshot_id,
        booked.price_snapshot_id
    );
    let old = load_snapshot(&db.connection, booked.price_snapshot_id.as_ref().unwrap()).unwrap();
    assert_eq!(
        old.record_pricing("local", &booked)
            .rates
            .unwrap()
            .matched_model,
        "gpt-6.2-astra"
    );
}

#[test]
fn aliases_wait_for_verified_prices_and_inherit_context_speed_and_cache() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let model = "gpt-private-preview";
    let target = "gpt-tier";
    let mut request = row("codex", model);
    request.tokens.cache_read = 80;
    request.tokens.cache_write = 20;
    request.tokens.output = 50;
    request.metadata["inferenceSpeed"] = json!({"speed":"fast"});
    put_record(&db.connection, "local", "", &request).unwrap();
    let unofficial = envelope(
        1,
        json!([{"provider":"openai","model":target,"source":"https://ai.google.dev/pricing",
        "standard":{"input":45,"output":60,"cacheRead":2,"cacheWrite":50},"fast":2}]),
    );
    let pending = refresh(
        &mut db,
        Some(unofficial),
        Some(aliases(2, json!([alias("codex", model, target)]))),
    );
    assert!(estimate("local", &request, &pending).cost.is_none());
    assert!(read(&db, "codex").estimated_cost_usd.is_none());
    let mut tier = envelope(
        1,
        json!([{"provider":"openai","model":target,"source":"https://developers.openai.com/api/docs/pricing",
        "standard":{"input":2,"output":6,"cacheRead":0.5,"cacheWrite":2.5},
        "longContextFrom":1100,
        "longContext":{"input":4,"output":12,"cacheRead":1,"cacheWrite":5},"fast":2}]),
    );
    tier["schemaVersion"] = json!(2);
    let active = refresh(&mut db, Some(tier), None);
    let booked = read(&db, "codex");
    assert_eq!(booked.model, model);
    let rates = active.record_pricing("local", &booked).rates.unwrap();
    assert_eq!(rates.matched_model, target);
    assert_eq!(rates.input, Some(8.));
    assert_eq!(rates.cache_read, Some(2.));
    assert_eq!(rates.cache_write, Some(10.));
    assert_eq!(rates.output, Some(24.));
    for input in [999, 1000] {
        request.tokens.input = input;
        let mut canonical = request.clone();
        canonical.model = target.into();
        let quote = estimate("local", &request, &active);
        let control = estimate("local", &canonical, &active);
        assert!(quote.cost.is_some());
        assert_eq!(quote.cost, control.cost);
        assert_eq!(quote.cache_savings_usd, control.cache_savings_usd);
    }
    request.metadata["inferenceSpeed"] = json!({"speed":"ultrafast"});
    assert!(estimate("local", &request, &active).cost.is_none());
}

#[test]
fn migration_replays_legacy_synthetic_rows_but_scopes_new_quotes() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let base = PriceSnapshot::bundled_reference()
        .entries
        .into_iter()
        .find(|p| p.model == "claude-opus-5-5")
        .unwrap();
    let mut legacy = base.clone();
    legacy.model = "claude-opus-5-5-high".into();
    legacy
        .assumption
        .push_str("; Antigravity high effort at claude-opus-5-5 API rates");
    let mut request = row("claude", &legacy.model);
    request.provider = "anthropic".into();
    let mut helium = base.clone();
    helium.model = "gemini-helium".into();
    helium.matched_key = helium.model.clone();
    helium.provider = "google".into();
    helium.source = "https://ai.google.dev/gemini-api/docs/pricing".into();
    helium.assumption = "Official Gemini rates".into();
    helium.rates.input_cost_per_token = Some(1.5e-6);
    let mut old_helium = helium.clone();
    old_helium.model = "gemini-4-helium".into();
    old_helium
        .assumption
        .push_str("; Antigravity gemini-4-helium at gemini-helium API rates");
    let mut gemini_request = row("antigravity", &old_helium.model);
    gemini_request.provider = "google".into();
    let id = save_snapshot(
        &mut db,
        PriceSnapshot::new(vec![base, legacy, helium, old_helium]),
    )
    .unwrap();
    db.connection
        .execute(
            "INSERT INTO app_state VALUES ('officialCatalog','2026-12-26-antigravity-gemini-v1')",
            [],
        )
        .unwrap();
    initialize(&mut db).unwrap();
    let old = load_snapshot(&db.connection, &id).unwrap();
    assert_eq!(estimate("local", &request, &old).cost, Some(0.004));
    let (_, current) = active_snapshot(&db.connection).unwrap().unwrap();
    assert!(estimate("local", &request, &current).cost.is_none());
    request.client = "antigravity".into();
    assert_eq!(estimate("local", &request, &current).cost, Some(0.004));
    for snapshot in [&old, &current] {
        gemini_request.client = "antigravity".into();
        assert_eq!(
            estimate("local", &gemini_request, snapshot).cost,
            Some(0.0015)
        );
        gemini_request.client = "gemini".into();
        assert!(estimate("local", &gemini_request, snapshot).cost.is_none());
    }
    gemini_request.client = "antigravity".into();
    let withdrawn = refresh(&mut db, None, Some(aliases(2, json!([]))));
    assert!(estimate("local", &gemini_request, &withdrawn)
        .cost
        .is_none());
    assert_eq!(
        estimate(
            "local",
            &gemini_request,
            &load_snapshot(&db.connection, &id).unwrap()
        )
        .cost,
        Some(0.0015)
    );
}

#[test]
fn alias_only_refresh_and_seed_upgrade_reuse_active_rates() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let mut base = PriceSnapshot::bundled_reference()
        .entries
        .into_iter()
        .find(|e| e.model == "gpt-6.2-sol")
        .unwrap();
    base.rates.input_cost_per_token = Some(7e-6);
    save_snapshot(&mut db, PriceSnapshot::new(vec![base])).unwrap();
    db.connection
        .execute(
            "INSERT INTO app_state VALUES ('officialCatalog','2026-12-26-pricing-aliases-v0')",
            [],
        )
        .unwrap();
    initialize(&mut db).unwrap();
    let request = row("codex", "gpt-private-preview");
    let updated = refresh(
        &mut db,
        None,
        Some(aliases(
            8,
            json!([alias("codex", &request.model, "gpt-6.2-sol")]),
        )),
    );
    assert_eq!(estimate("local", &request, &updated).cost, Some(0.007));
    let current = refresh(&mut db, None, Some(aliases(7, json!([]))));
    assert_eq!(estimate("local", &request, &current).cost, Some(0.007));
    db.connection.execute(
        "UPDATE app_state SET value='2026-12-26-pricing-aliases-v0' WHERE key='officialCatalog'",
        [],
    ).unwrap();
    initialize(&mut db).unwrap();
    let (_, active) = active_snapshot(&db.connection).unwrap().unwrap();
    assert_eq!(estimate("local", &request, &active).cost, Some(0.007));
}

#[test]
fn invalid_cache_falls_back_to_bundled_aliases_and_cli_never_opens_the_ledger() {
    let dir = tempfile::tempdir().unwrap();
    let ledger = dir.path().join("data");
    let validate = std::process::Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
        .arg("--data-dir")
        .arg(&ledger)
        .arg("validate-pricing-aliases")
        .arg(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/data/pricing-aliases.json"
        ))
        .output()
        .unwrap();
    assert!(validate.status.success());
    assert!(!ledger.exists());
    let mut db = Database::open(&ledger).unwrap();
    db.connection
        .execute(
            "INSERT INTO app_state VALUES ('remotePricingAliases','invalid')",
            [],
        )
        .unwrap();
    let snapshot = refresh(&mut db, None, None);
    let mut request = row("antigravity-cli", "claude-sonnet-5-5-low");
    request.provider = "anthropic".into();
    assert_eq!(estimate("local", &request, &snapshot).cost, Some(0.002));
}

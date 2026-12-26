// [INPUT]: 使用真实计价、归档明细费率、导入和 SQLite 接口。
// [OUTPUT]: 验证价格匹配、Antigravity 模型别名和推理档位、原生请求时间、订阅等价估算、长上下文计价依据、免费路由、待计价回填与跨页筛选重估。
// [POS]: 隔离测试账本，验证计价规则的外部行为。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use tokenory::{
    db::Database,
    import::{apply_import, preview_records, ApplyOptions},
    pricing::{apply_reprice, estimate, preview_reprice, save_snapshot, PriceEntry, PriceSnapshot},
    queries::{report, Filter},
    usage::{Tokens, UsageRecord},
};
use tokens_core::pricing::ModelPricing;
fn record() -> UsageRecord {
    UsageRecord {
        key: "a".into(),
        client: "claude".into(),
        provider: "test".into(),
        model: "model-a".into(),
        date: "2026-11-04".into(),
        timezone: Some("Asia/Shanghai".into()),
        timestamp_ms: Some(1793750400000),
        session_id: None,
        tokens: Tokens {
            input: 1000,
            output: 500,
            ..Default::default()
        },
        requests: Some(1),
        source_cost_usd: Some(0.0),
        estimated_cost_usd: None,
        cache_savings_usd: None,
        cost_basis: None,
        price_snapshot_id: None,
        metadata: serde_json::json!({"granularity":"event"}),
    }
}
fn snapshot(input: f64, output: f64) -> PriceSnapshot {
    PriceSnapshot::new(vec![PriceEntry {
        remote_policy: None,
        schedule: None,
        provider: "test".into(),
        model: "model-a".into(),
        matched_key: "model-a".into(),
        source: "test fixture".into(),
        assumption: "test fixed API rates".into(),
        explicit_free: false,
        allow_fast: false,
        rates: ModelPricing {
            input_cost_per_token: Some(input / 1e6),
            output_cost_per_token: Some(output / 1e6),
            ..Default::default()
        },
    }])
}
#[test]
fn antigravity_gemini_uses_official_rates_without_changing_log_ids() {
    use tokenory::pricing::{active_snapshot, load_snapshot};
    use tokenory::remote_pricing::{apply_refresh, Feed};
    use tokens_core::pricing::PricingService;

    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let service = PricingService::new(Default::default(), Default::default());
    let feed = |revision: u64, input: f64| {
        let data = serde_json::json!({
            "schemaVersion": 1, "revision": revision, "effectiveAt": "2020-01-01T00:00:00Z",
            "entries": [
                {"provider":"google", "model":"gemini-helium",
                 "source":"https://ai.google.dev/gemini-api/docs/pricing",
                 "standard":{"input":input,"output":7.5,"cacheRead":0.075}},
                {"provider":"google", "model":"gemini-4-hydrogen",
                 "source":"https://ai.google.dev/gemini-api/docs/pricing",
                 "standard":{"input":2,"output":8,"cacheRead":0.1}},
                {"provider":"openai", "model":"gpt-6.2-sol",
                 "source":"https://developers.openai.com/api/docs/pricing",
                 "standard":{"input":9,"output":10,"cacheRead":0.1},"fast":3}
            ]
        });
        Feed::parse(&serde_json::to_vec(&data).unwrap()).unwrap()
    };
    let initial = apply_refresh(&mut db, &service, Some(feed(6, 1.5))).unwrap();
    let old = PriceSnapshot::new(load_snapshot(&db.connection, &initial).unwrap().entries);
    let previous = save_snapshot(&mut db, old).unwrap();
    db.connection.execute(
        "INSERT INTO app_state VALUES ('officialCatalog','2026-11-24-antigravity-claude-effort-v1')", [],
    ).unwrap();
    let mut r = record();
    r.client = "antigravity".into();
    r.provider = "google".into();
    r.model = "gemini-4-helium".into();
    r.tokens = Tokens { input: 1000, cache_read: 2000, output: 100, reasoning: 300, ..Default::default() };
    tokenory::db::put_record(&db.connection, "local", "", &r).unwrap();

    tokenory::pricing::initialize(&mut db).unwrap();
    let (id, active) = active_snapshot(&db.connection).unwrap().unwrap();
    let read = |db: &Database| -> UsageRecord {
        let body: String = db.connection.query_row(
            "SELECT body FROM usage_records WHERE item_key='a'", [], |row| row.get(0),
        ).unwrap();
        serde_json::from_str(&body).unwrap()
    };
    let filled = read(&db);
    assert_eq!(filled.model, r.model);
    assert_eq!(filled.price_snapshot_id.as_ref(), Some(&id));
    assert!((filled.estimated_cost_usd.unwrap() - 0.00465).abs() < 1e-12);
    assert!((filled.cache_savings_usd.unwrap() - 0.00285).abs() < 1e-12);
    let rates = active.record_pricing("local", &filled).rates.unwrap();
    assert_eq!(rates.matched_model, "gemini-helium");
    let gpt = active.entries.iter().find(|e| e.model == "gpt-6.2-sol").unwrap();
    assert_eq!(gpt.remote_policy.as_ref().unwrap().fast, Some(3.));
    assert!(estimate("local", &r, &load_snapshot(&db.connection, &previous).unwrap()).cost.is_none());
    tokenory::pricing::initialize(&mut db).unwrap();
    assert_eq!(active_snapshot(&db.connection).unwrap().unwrap().0, id);

    let refreshed = apply_refresh(&mut db, &service, Some(feed(7, 3.))).unwrap();
    let offline = apply_refresh(&mut db, &service, None).unwrap();
    for snapshot_id in [refreshed, offline] {
        let p = load_snapshot(&db.connection, &snapshot_id).unwrap();
        let mut next = r.clone();
        next.client = "antigravity-cli".into();
        assert!((estimate("local", &next, &p).cost.unwrap() - 0.00615).abs() < 1e-12);
        for alias in ["gemini-4-hydrogen-tiered-high", "gemini-4-hydrogen-tiered-xhigh"] {
            next.model = alias.into();
            assert!((estimate("local", &next, &p).cost.unwrap() - 0.0054).abs() < 1e-12);
        }
    }
    assert_eq!(read(&db).estimated_cost_usd, filled.estimated_cost_usd);
    assert_eq!(read(&db).price_snapshot_id, filled.price_snapshot_id);
    for (client, provider, model) in [
        ("antigravity", "reseller", "gemini-4-helium"),
        ("antigravity", "google", "gemini-4-helium-preview"),
        ("antigravity", "google", "gemini-4-hydrogen-tiered-fast"),
        ("other", "google", "gemini-4-helium"),
    ] {
        let mut other = r.clone();
        other.provider = provider.into();
        other.client = client.into();
        other.model = model.into();
        assert!(estimate("local", &other, &active).cost.is_none());
    }
    r.tokens.cache_write = 1;
    assert!(estimate("local", &r, &active).cost.is_none());
}

#[test]
fn antigravity_gemini_prefers_an_exact_price_and_never_borrows_hydrogen_for_helium() {
    use tokenory::pricing::load_snapshot;
    use tokenory::remote_pricing::{apply_refresh, Feed};
    use tokens_core::pricing::PricingService;

    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let service = PricingService::new(Default::default(), Default::default());
    let price = |model: &str, input: f64| serde_json::json!({
        "provider":"google", "model":model, "source":"https://ai.google.dev/gemini-api/docs/pricing",
        "standard":{"input":input,"output":7.5,"cacheRead":0.075}
    });
    let mut r = record();
    r.client = "antigravity".into();
    r.provider = "google".into();
    r.model = "gemini-4-helium".into();
    r.tokens = Tokens { input: 1_000_000, ..Default::default() };
    for (revision, entries, expected) in [
        (1, vec![price("gemini-4-hydrogen", 2.)], None),
        (2, vec![price("gemini-helium", 1.5), price("gemini-4-helium", 4.)], Some(4.)),
    ] {
        let data = serde_json::json!({
            "schemaVersion":1, "revision":revision, "effectiveAt":"2020-01-01T00:00:00Z",
            "entries":entries
        });
        let feed = Feed::parse(&serde_json::to_vec(&data).unwrap()).unwrap();
        let id = apply_refresh(&mut db, &service, Some(feed)).unwrap();
        let p = load_snapshot(&db.connection, &id).unwrap();
        assert_eq!(estimate("local", &r, &p).cost, expected);
    }
}

#[test]
fn antigravity_claude_effort_uses_model_rates_and_preserves_speed_rules() {
    let snapshot = PriceSnapshot::bundled_reference();
    let mut r = record();
    r.provider = "anthropic".into();
    r.tokens = Tokens { input: 1_000, cache_read: 2_000, output: 100, reasoning: 300, ..Default::default() };
    for client in ["antigravity", "antigravity-cli"] {
        r.client = client.into();
        for (model, standard) in [("claude-opus-5-5", 0.0124), ("claude-sonnet-5-5", 0.0062)] {
            for effort in ["low", "medium", "high", "max"] {
                r.model = format!("{model}-{effort}");
                r.metadata = serde_json::json!({"granularity": "event"});
                let result = estimate("local", &r, &snapshot);
                assert!((result.cost.unwrap() - standard).abs() < 1e-12);
                assert!(result.basis.contains(model));
                r.metadata["inferenceSpeed"] = serde_json::json!({"speed":"fast"});
                let fast = estimate("local", &r, &snapshot).cost;
                if model == "claude-opus-5-5" {
                    assert!((fast.unwrap() - standard * 2.).abs() < 1e-12);
                } else {
                    assert!(fast.is_none());
                }
            }
        }
    }
    r.metadata = serde_json::json!({});
    r.model = "claude-opus-5-5-fast".into();
    assert!(estimate("local", &r, &snapshot).cost.is_none());
    r.provider = "reseller".into();
    r.model = "claude-opus-5-5-medium".into();
    assert!(estimate("local", &r, &snapshot).cost.is_none());
}

#[test]
fn antigravity_upgrade_backfills_pending_at_the_active_opus_rate() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let mut old = PriceSnapshot::bundled_reference();
    old.entries.retain(|e| e.model == "claude-opus-5-5");
    old.entries[0].rates.input_cost_per_token = Some(7e-6);
    let old_id = save_snapshot(&mut db, PriceSnapshot::new(old.entries)).unwrap();
    db.connection.execute(
        "INSERT INTO app_state VALUES ('officialCatalog','2026-11-23-openclaw-request-and-routes-v1')", [],
    ).unwrap();
    let mut pending = record();
    pending.client = "antigravity".into();
    pending.provider = "anthropic".into();
    pending.model = "claude-opus-5-5-medium".into();
    tokenory::db::put_record(&db.connection, "local", "", &pending).unwrap();
    let mut known = pending.clone();
    known.key = "known".into();
    known.estimated_cost_usd = Some(0.50);
    known.price_snapshot_id = Some(old_id);
    tokenory::db::put_record(&db.connection, "local", "", &known).unwrap();

    tokenory::pricing::initialize(&mut db).unwrap();
    let (new_id, active) = tokenory::pricing::active_snapshot(&db.connection).unwrap().unwrap();
    let read = |key: &str| -> UsageRecord {
        let body: String = db.connection.query_row(
            "SELECT body FROM usage_records WHERE item_key=?1", [key], |row| row.get(0),
        ).unwrap();
        serde_json::from_str(&body).unwrap()
    };
    let filled = read(&pending.key);
    assert_eq!(active.record_pricing("local", &filled).rates.unwrap().matched_model, "claude-opus-5-5");
    assert!((filled.estimated_cost_usd.unwrap() - 0.017).abs() < 1e-12);
    assert_eq!(filled.price_snapshot_id, Some(new_id.clone()));
    assert_eq!(filled.model, pending.model);
    assert_eq!(filled.source_cost_usd, pending.source_cost_usd);
    assert_eq!(serde_json::to_value(read(&known.key)).unwrap(), serde_json::to_value(known).unwrap());
    tokenory::pricing::initialize(&mut db).unwrap();
    assert_eq!(tokenory::pricing::active_snapshot(&db.connection).unwrap().unwrap().0, new_id);
}

#[test]
fn record_rates_cover_fast_long_context_and_require_a_matching_booked_quote() {
    let p = PriceSnapshot::bundled_reference();
    let mut r = record();
    r.model = "gpt-6.2-astra".into();
    r.provider = "openai".into();
    r.tokens = Tokens {
        input: 270_000,
        cache_read: 3_000,
        output: 700,
        reasoning: 300,
        ..Default::default()
    };
    r.metadata["inferenceSpeed"] = serde_json::json!({"speed": "fast"});
    r.estimated_cost_usd = Some(8.7648);
    let rates = p.record_pricing("local", &r).rates.unwrap();
    assert_eq!(rates.matched_model, r.model);
    assert!((rates.input.unwrap() - 32.).abs() < 1e-10);
    assert!((rates.output.unwrap() - 120.).abs() < 1e-10);
    assert!((rates.cache_read.unwrap() - 1.6).abs() < 1e-10);
    assert_eq!(rates.cache_write, None);
    r.provider = "reseller".into();
    assert!(p.record_pricing("local", &r).rates.is_none());
    r.provider = "openai".into();
    r.metadata["granularity"] = "day".into();
    assert!(p.record_pricing("local", &r).rates.is_none());
    r.estimated_cost_usd = estimate("local", &r, &p).cost;
    let daily = p.record_pricing("local", &r).rates.unwrap();
    assert!((daily.input.unwrap() - 16.).abs() < 1e-10);
    r.estimated_cost_usd = None;
    assert!(p.record_pricing("local", &r).rates.is_none());
}

#[test]
fn record_rates_weight_progressive_tiers_and_mixed_cache_ttl() {
    let mut p = snapshot(2., 8.);
    let rates = &mut p.entries[0].rates;
    rates.input_cost_per_token_above_200k_tokens = Some(4e-6);
    rates.cache_creation_input_token_cost = Some(2.5e-6);
    let mut r = record();
    r.tokens.input = 400_000;
    r.tokens.cache_write = 1_000;
    r.metadata["cacheWrite1h"] = 500.into();
    r.estimated_cost_usd = Some(1.20725);
    let rates = p.record_pricing("local", &r).rates.unwrap();
    assert!((rates.input.unwrap() - 3.).abs() < 1e-10);
    assert!((rates.cache_write.unwrap() - 3.25).abs() < 1e-10);
}

#[test]
fn gpt_62_official_rates_cover_cache_speed_context_and_promotion_boundary() {
    let mut p = PriceSnapshot::bundled_reference();
    p.created_at = "2026-11-18T00:00:00Z".into();
    for (model, standard, at_limit, above_limit) in [
        ("gpt-6.2-astra", 0.0284, 2.576, 4.952016),
        ("gpt-6.2-sol", 0.0071, 0.644, 1.238004),
    ] {
        let mut r = record();
        r.provider = "openai".into();
        r.model = model.into();
        r.tokens.cache_read = 1000;
        for (speed, factor) in [("standard", 1.), ("fast", 2.), ("ultrafast", 3.)] {
            r.metadata["inferenceSpeed"] = serde_json::json!({"speed": speed});
            assert!((estimate("local", &r, &p).cost.unwrap() - standard * factor).abs() < 1e-12);
        }
        for (date, factor) in [
            ("2027-03-01T07:59:59Z", 3.),
            ("2027-03-01T08:00:00Z", 6.),
        ] {
            p.created_at = date.into();
            assert!((estimate("local", &r, &p).cost.unwrap() - standard * factor).abs() < 1e-12);
        }
        p.created_at = "2026-11-18T00:00:00Z".into();
        r.metadata["inferenceSpeed"] = serde_json::json!({"speed": "standard"});
        r.tokens = Tokens { input: 272_000, output: 10_000, ..Default::default() };
        assert!((estimate("local", &r, &p).cost.unwrap() - at_limit).abs() < 1e-12);
        r.tokens.input += 1;
        assert!((estimate("local", &r, &p).cost.unwrap() - above_limit).abs() < 1e-12);
        r.metadata["inferenceSpeed"] = serde_json::json!({"speed": "fast"});
        assert!((estimate("local", &r, &p).cost.unwrap() - above_limit * 2.).abs() < 1e-12);
        r.provider = "reseller".into();
        assert!(estimate("local", &r, &p).cost.is_none());
    }
}
#[test]
fn codex_review_reference_matches_export_and_is_scoped_to_codex() {
    let p = PriceSnapshot::bundled_reference();
    let mut r = record();
    r.client = "codex".into();
    r.model = "codex-auto-review".into();
    r.provider = "openai".into();
    r.tokens = Tokens {
        input: 202_135,
        cache_read: 641_280,
        output: 1_813,
        reasoning: 1_565,
        cache_write: 0,
    };
    for speed in ["standard", "fast", "ultrafast"] {
        r.metadata["inferenceSpeed"] = serde_json::json!({"speed": speed, "source": "selected"});
        let local = estimate("local", &r, &p);
        assert!((local.cost.unwrap() - 0.07652815).abs() < 1e-12);
        assert!(local.basis.contains("tokens.ci"));
        assert!(local.basis.contains("no speed multiplier"));
    }
    r.tokens.cache_write = 1;
    assert!(estimate("local", &r, &p).cost.is_none());
    r.tokens.cache_write = 0;
    r.metadata = serde_json::json!({});
    r.client = "claude".into();
    assert!(estimate("local", &r, &p).cost.is_none());
    r.client = "codex".into();
    r.provider = "reseller".into();
    assert!(estimate("local", &r, &p).cost.is_none());
    r.provider = "unknown".into();
    assert!(estimate("local", &r, &p).cost.is_none());
    assert!((estimate("tokens-ci", &r, &p).cost.unwrap() - 0.07652815).abs() < 1e-12);
    r.source_cost_usd = Some(0.12);
    assert_eq!(estimate("tokens-ci", &r, &p).cost, Some(0.12));
    assert!(estimate("tokens-ci", &r, &PriceSnapshot::new(vec![]))
        .cost
        .is_none());
}

#[test]
fn catalog_upgrade_fills_pending_review_without_repricing_known_usage() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let mut previous = PriceSnapshot::bundled_reference();
    previous.entries.iter_mut().find(|e| e.model == "codex-auto-review").unwrap().allow_fast = false;
    let old_id = save_snapshot(&mut db, previous).unwrap();
    db.connection.execute(
        "INSERT INTO app_state(key,value) VALUES ('officialCatalog','2026-11-18-openai-6.2-v1')",
        [],
    ).unwrap();

    let mut pending = record();
    pending.client = "codex".into();
    pending.provider = "openai".into();
    pending.model = "codex-auto-review".into();
    pending.metadata["inferenceSpeed"] = serde_json::json!({"speed": "fast", "source": "selected"});
    let old = tokenory::pricing::load_snapshot(&db.connection, &old_id).unwrap();
    tokenory::pricing::assign("local", &mut pending, &old_id, &old);
    assert!(pending.estimated_cost_usd.is_none());
    tokenory::db::put_record(&db.connection, "local", "", &pending).unwrap();

    let mut known = pending.clone();
    known.key = "known".into();
    known.estimated_cost_usd = Some(0.25);
    tokenory::db::put_record(&db.connection, "local", "", &known).unwrap();
    db.connection.execute("INSERT INTO coverage_choices VALUES ('2026-11-04','codex','local','')", []).unwrap();

    tokenory::pricing::initialize(&mut db).unwrap();
    let report = report(&mut db, &Filter::default()).unwrap();
    assert_eq!(report.summary.unpriced_tokens, 0);
    assert_eq!(report.summary.tokens, 3_000);
    assert_eq!(report.summary.fast_tokens, Some(3_000));
    let filled = &report.details[0].record;
    assert!((filled.estimated_cost_usd.unwrap() - 0.00125).abs() < 1e-12);
    assert_eq!(filled.metadata, pending.metadata);
    let unchanged = &report.details[1].record;
    assert_eq!(unchanged.estimated_cost_usd, known.estimated_cost_usd);
    assert_eq!(unchanged.price_snapshot_id, Some(old_id));
    assert!(std::fs::read_dir(root.path().join("backups"))
        .unwrap()
        .any(|entry| entry.unwrap().file_name().to_string_lossy().ends_with("-price-coverage.sqlite3")));
}
#[test]
fn direct_openai_event_uses_full_request_context_tier_but_daily_uses_base_rates() {
    let mut r = record();
    r.provider = "openai".into();
    r.model = "gpt-6-astra".into();
    r.tokens = Tokens {
        input: 300_000,
        output: 10_000,
        ..Default::default()
    };
    let mut p = snapshot(10., 50.);
    let e = &mut p.entries[0];
    e.provider = r.provider.clone();
    e.model = r.model.clone();
    e.matched_key = r.model.clone();
    e.source = "LiteLLM".into();
    e.rates.input_cost_per_token_above_272k_tokens = Some(20e-6);
    e.rates.output_cost_per_token_above_272k_tokens = Some(75e-6);
    let service = tokens_core::pricing::PricingService::new(
        [(e.matched_key.clone(), e.rates.clone())]
            .into_iter()
            .collect(),
        Default::default(),
    );
    let upstream = service.calculate_cost_with_provider(
        &r.model,
        Some(&r.provider),
        &tokens_core::TokenBreakdown {
            input: 300_000,
            output: 10_000,
            ..Default::default()
        },
    );
    assert_eq!(estimate("local", &r, &p).cost.unwrap(), upstream);
    assert!((estimate("local", &r, &p).cost.unwrap() - 6.75).abs() < 1e-12);
    r.estimated_cost_usd = Some(6.75);
    let rates = p.record_pricing("local", &r).rates.unwrap();
    assert!((rates.input.unwrap() - 20.).abs() < 1e-10);
    assert!((rates.output.unwrap() - 75.).abs() < 1e-10);
    r.tokens.input = 272_000;
    assert!((estimate("local", &r, &p).cost.unwrap() - 3.22).abs() < 1e-12);
    r.tokens.input = 300_000;
    r.metadata["granularity"] = "day".into();
    assert!((estimate("local", &r, &p).cost.unwrap() - 3.5).abs() < 1e-12);
}
#[test]
fn unknown_is_not_free_and_required_rates_must_exist() {
    let r = record();
    assert!(estimate("local", &r, &PriceSnapshot::new(vec![]))
        .cost
        .is_none());
    let mut p = snapshot(0., 0.);
    assert!(estimate("local", &r, &p).cost.is_none());
    p.entries[0].explicit_free = true;
    assert_eq!(estimate("local", &r, &p).cost, Some(0.));
    let mut r = r;
    r.tokens.cache_read = 1;
    assert!(estimate("local", &r, &snapshot(2., 8.)).cost.is_none());
}
#[test]
fn rates_ttl_speed_and_daily_granularity_are_explicit() {
    let mut r = record();
    let mut p = snapshot(2., 8.);
    assert!((estimate("local", &r, &p).cost.unwrap() - 0.006).abs() < 1e-12);
    p.entries[0].rates.cache_creation_input_token_cost = Some(2.5e-6);
    r.tokens.cache_write = 100;
    r.metadata["cacheWrite1h"] = 100.into();
    assert!((estimate("local", &r, &p).cost.unwrap() - 0.0064).abs() < 1e-12);
    r.metadata["inferenceSpeed"] = serde_json::json!({"speed":"fast","source":"reported"});
    assert!(estimate("local", &r, &p).cost.is_none());
    r.metadata = serde_json::json!({"granularity":"day"});
    r.tokens = Tokens {
        input: 1_000_000,
        ..Default::default()
    };
    p.entries[0].rates.input_cost_per_token_above_200k_tokens = Some(4e-6);
    assert!((estimate("local", &r, &p).cost.unwrap() - 2.).abs() < 1e-12);
    r.metadata["granularity"] = "event".into();
    assert!(estimate("local", &r, &p).cost.unwrap() > 2.);
}
#[test]
fn preview_covers_all_filtered_rows_once_ignoring_detail_pagination() {
    use tokenory::queries::ConversationId;
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let id = save_snapshot(&mut db, snapshot(2., 8.)).unwrap();
    let tx = db.connection.transaction().unwrap();
    for n in 0..504 {
        let mut r = record();
        r.key = n.to_string();
        r.estimated_cost_usd = Some(1.);
        r.session_id = Some(if n == 501 { "other" } else { "selected" }.into());
        if n == 502 {
            r.timestamp_ms = Some(1793750401000);
        }
        let source = if n == 503 { "hidden" } else { "fixture" };
        tokenory::db::put_record(&tx, source, "", &r).unwrap();
    }
    tx.execute("INSERT INTO coverage_choices VALUES ('2026-11-04','claude','fixture','')", []).unwrap();
    tx.commit().unwrap();
    let f = Filter {
        from: Some("2026-11-04".into()), to: Some("2026-11-04".into()),
        timestamp_from_ms: Some(1793750400000), timestamp_to_ms: Some(1793750401000),
        conversation: Some(ConversationId { client: "claude".into(), session_id: "selected".into() }),
        offset: 500, limit: Some(1), ..Default::default()
    };
    let preview = preview_reprice(&mut db, &f, &id).unwrap();
    assert_eq!(preview.records, 501);
    assert_eq!(preview.before, Some(501.));
    assert!((preview.after.unwrap() - 501. * 0.006).abs() < 1e-10);
    let unchanged: i64 = db.connection.query_row(
        "SELECT count(*) FROM usage_records WHERE estimated_cost=1", [], |row| row.get(0)
    ).unwrap();
    assert_eq!(unchanged, 504);
}
#[test]
fn refresh_fills_missing_prices_but_preserves_known_costs_and_rejects_stale_preview() {
    let t = tempfile::tempdir().unwrap();
    let mut db = Database::open(t.path()).unwrap();
    let p = preview_records(
        &mut db,
        "test",
        b"one",
        vec![record()],
        Some("Asia/Shanghai".into()),
    )
    .unwrap();
    apply_import(&mut db, &p.id, &ApplyOptions::default()).unwrap();
    let id = save_snapshot(&mut db, snapshot(2., 8.)).unwrap();
    let p = preview_reprice(&mut db, &Filter::default(), &id).unwrap();
    assert_eq!(
        report(&mut db, &Filter::default())
            .unwrap()
            .summary
            .known_estimated_cost_usd,
        Some(0.006)
    );
    apply_reprice(&mut db, &p.id).unwrap();
    assert_eq!(db.connection.query_row("SELECT count(*) FROM reprice_previews WHERE id=?1", [&p.id], |r| r.get::<_, i64>(0)).unwrap(), 0);
    let id2 = save_snapshot(&mut db, snapshot(4., 16.)).unwrap();
    assert!(
        (report(&mut db, &Filter::default())
            .unwrap()
            .summary
            .known_estimated_cost_usd
            .unwrap()
            - 0.006)
            .abs()
            < 1e-12
    );
    let preview = preview_reprice(&mut db, &Filter::default(), &id2).unwrap();
    let newer = preview_reprice(&mut db, &Filter::default(), &id).unwrap();
    apply_reprice(&mut db, &newer.id).unwrap();
    apply_reprice(&mut db, &preview.id).unwrap();
    assert!(apply_reprice(&mut db, &newer.id).is_err());
}
#[test]
fn deepseek_official_peak_prices_hit_miss_output_separately() {
    let mut r = record();
    r.timestamp_ms = Some(
        chrono::DateTime::parse_from_rfc3339("2026-11-04T10:00:00+08:00")
            .unwrap()
            .timestamp_millis(),
    );
    r.provider = "deepseek".into();
    r.model = "deepseek-flash".into();
    r.tokens = Tokens {
        input: 400,
        cache_read: 600,
        output: 150,
        reasoning: 50,
        ..Default::default()
    };
    let e = estimate("local", &r, &PriceSnapshot::deepseek_reference());
    assert!((e.cost.unwrap() - 0.0003636).abs() < 1e-12);
    assert!(e.basis.contains("peak"));
    assert!((e.cache_savings_usd.unwrap() - 600. * (0.3 - 0.006) / 1e6).abs() < 1e-12);
}

#[test]
fn deepseek_schedule_boundaries_weekends_holidays_and_aliases() {
    let p = PriceSnapshot::deepseek_reference();
    let mut r = record();
    r.provider = "deepseek".into();
    r.model = "deepseek-v4-flash".into();
    r.tokens = Tokens {
        input: 1_000_000,
        cache_read: 1_000_000,
        output: 1_000_000,
        ..Default::default()
    };
    for (time, factor) in [
        ("2026-11-05T08:59:59+08:00", 0.5),
        ("2026-11-05T09:00:00+08:00", 1.),
        ("2026-11-05T11:59:59+08:00", 1.),
        ("2026-11-05T12:00:00+08:00", 0.5),
        ("2026-11-05T14:00:00+08:00", 1.),
        ("2026-11-05T17:59:59+08:00", 1.),
        ("2026-11-05T18:00:00+08:00", 0.5),
        ("2026-09-20T10:00:00+08:00", 0.5),
        ("2026-10-01T10:00:00+08:00", 0.5),
        ("2026-11-07T10:00:00+08:00", 0.5),
        ("2026-11-05T01:00:00Z", 1.),
    ] {
        r.timestamp_ms = Some(
            chrono::DateTime::parse_from_rfc3339(time)
                .unwrap()
                .timestamp_millis(),
        );
        assert!(
            (estimate("local", &r, &p).cost.unwrap() - 1.506 * factor).abs() < 1e-10,
            "{time}"
        );
        r.estimated_cost_usd = Some(1.506 * factor);
        let rates = p.record_pricing("local", &r).rates.unwrap();
        assert!((rates.input.unwrap() - 0.3 * factor).abs() < 1e-10);
        assert!((rates.cache_read.unwrap() - 0.006 * factor).abs() < 1e-10);
    }
    r.timestamp_ms = None;
    r.date = "2026-11-05".into();
    assert!(estimate("local", &r, &p).cost.is_none());
    r.date = "2026-10-01".into();
    assert_eq!(estimate("local", &r, &p).cost, Some(0.753));
    r.timezone = None;
    assert!(estimate("local", &r, &p).cost.is_none());
    r.timestamp_ms = Some(
        chrono::DateTime::parse_from_rfc3339("2027-11-05T10:00:00+08:00")
            .unwrap()
            .timestamp_millis(),
    );
    assert!(estimate("local", &r, &p).cost.is_none());
    r.provider = "reseller".into();
    assert!(estimate("local", &r, &p).cost.is_none());
}
#[test]
fn legacy_snapshots_keep_their_original_fixed_rate() {
    let mut p = PriceSnapshot::deepseek_reference();
    for e in &mut p.entries {
        e.schedule = None;
    }
    let mut r = record();
    r.provider = "deepseek".into();
    r.model = "deepseek-flash".into();
    r.timestamp_ms = None;
    r.tokens = Tokens {
        input: 1_000_000,
        ..Default::default()
    };
    assert_eq!(estimate("local", &r, &p).cost, Some(0.3));
}

#[test]
fn bundled_official_prices_work_offline_with_context_speed_and_cache() {
    let p = PriceSnapshot::bundled_reference();
    p.validate().unwrap();
    let mut r = record();
    r.provider = "openai".into();
    r.model = "gpt-6.1-sol".into();
    r.tokens = Tokens {
        input: 280_000,
        output: 10_000,
        cache_read: 20_000,
        ..Default::default()
    };
    assert!((estimate("local", &r, &p).cost.unwrap() - 1.274).abs() < 1e-10);
    r.metadata["inferenceSpeed"] = serde_json::json!({"speed":"fast"});
    assert!((estimate("local", &r, &p).cost.unwrap() - 2.548).abs() < 1e-10);
    assert!((estimate("local", &r, &p).cache_savings_usd.unwrap() - 0.152).abs() < 1e-12);
    r.metadata["granularity"] = "day".into();
    assert!((estimate("local", &r, &p).cost.unwrap() - 1.324).abs() < 1e-10);
    r.metadata = serde_json::json!({"granularity":"event","cacheWrite1h":100});
    r.provider = "anthropic".into();
    r.model = "claude-opus-4-8".into();
    r.tokens = Tokens {
        input: 1000,
        output: 500,
        cache_write: 100,
        ..Default::default()
    };
    assert!((estimate("local", &r, &p).cost.unwrap() - 0.0185).abs() < 1e-10);
    // 100 one-hour cache writes cost twice the ordinary $5/M input rate.
    assert!((estimate("local", &r, &p).cache_savings_usd.unwrap() + 0.0005).abs() < 1e-12);
    r.metadata["inferenceSpeed"] = serde_json::json!({"speed":"fast"});
    assert!((estimate("local", &r, &p).cost.unwrap() - 0.037).abs() < 1e-10);
}

#[test]
fn catalog_upgrade_keeps_old_snapshots_and_is_idempotent_offline() {
    let t = tempfile::tempdir().unwrap();
    let mut db = Database::open(t.path()).unwrap();
    let mut old = PriceSnapshot::deepseek_reference();
    for e in &mut old.entries {
        e.schedule = None;
    }
    let old_id = save_snapshot(&mut db, old).unwrap();
    tokenory::pricing::initialize(&mut db).unwrap();
    let (new_id, new) = tokenory::pricing::active_snapshot(&db.connection)
        .unwrap()
        .unwrap();
    assert_ne!(old_id, new_id);
    assert!(new
        .entries
        .iter()
        .any(|e| e.model == "deepseek-flash" && e.schedule.is_some()));
    assert!(tokenory::pricing::load_snapshot(&db.connection, &old_id)
        .unwrap()
        .entries[0]
        .schedule
        .is_none());
    tokenory::pricing::initialize(&mut db).unwrap();
    assert_eq!(
        new_id,
        tokenory::pricing::active_snapshot(&db.connection)
            .unwrap()
            .unwrap()
            .0
    );
}

#[test]
fn reprice_checks_original_body_without_float_reserialization_false_conflict() {
    let t = tempfile::tempdir().unwrap();
    let mut db = Database::open(t.path()).unwrap();
    let mut r = record();
    r.estimated_cost_usd = Some(0.18448799999999999);
    let p = preview_records(
        &mut db,
        "test",
        b"float-cost",
        vec![r],
        Some("Asia/Shanghai".into()),
    )
    .unwrap();
    apply_import(&mut db, &p.id, &ApplyOptions::default()).unwrap();
    let mut body: String = db
        .connection
        .query_row("SELECT body FROM usage_records LIMIT 1", [], |row| {
            row.get(0)
        })
        .unwrap();
    let start = body.find("\"estimatedCostUsd\":").unwrap() + "\"estimatedCostUsd\":".len();
    let end = start + body[start..].find(',').unwrap();
    body.replace_range(start..end, "0.18448799999999999");
    db.connection
        .execute(
            "UPDATE usage_records SET estimated_cost=?1,body=?2",
            rusqlite::params![0.18448799999999999_f64, body],
        )
        .unwrap();
    let id = save_snapshot(&mut db, snapshot(2., 8.)).unwrap();
    let preview = preview_reprice(&mut db, &Filter::default(), &id).unwrap();
    apply_reprice(&mut db, &preview.id).unwrap();
    assert!(
        (report(&mut db, &Filter::default())
            .unwrap()
            .summary
            .known_estimated_cost_usd
            .unwrap()
            - 0.006)
            .abs()
            < 1e-12
    );
}

#[test]
fn session_totals_do_not_trigger_request_context_tiers_or_hourly_discounts() {
    let mut r = record();
    r.provider = "openai".into();
    r.model = "gpt-6-astra".into();
    r.tokens = Tokens {
        input: 300_000,
        output: 10_000,
        ..Default::default()
    };
    r.metadata = serde_json::json!({"granularity":"sourceRecord"});
    let p = PriceSnapshot::bundled_reference();
    let aggregate = estimate("local", &r, &p).cost.unwrap();
    r.metadata["granularity"] = "day".into();
    assert_eq!(estimate("local", &r, &p).cost, Some(aggregate));
    r.metadata["granularity"] = "event".into();
    assert!(estimate("local", &r, &p).cost.unwrap() > aggregate);

    r.provider = "deepseek".into();
    r.model = "deepseek-flash".into();
    r.timestamp_ms = Some(
        chrono::DateTime::parse_from_rfc3339("2026-11-06T01:00:00+08:00")
            .unwrap()
            .timestamp_millis(),
    );
    r.date = "2026-11-06".into();
    r.metadata["granularity"] = "sourceRecord".into();
    let aggregate = estimate("local", &r, &p).cost;
    r.metadata["granularity"] = "day".into();
    assert_eq!(estimate("local", &r, &p).cost, aggregate);
}

#[test]
fn devin_flash_variants_price_all_token_categories_at_list_rates() {
    let p = PriceSnapshot::bundled_reference();
    p.validate().unwrap();
    let mut r = record();
    r.client = "devin-cli".into();
    r.provider = "devin".into();
    r.metadata = serde_json::json!({"granularity":"sourceRecord"});
    r.tokens = Tokens {
        input: 1_000_000,
        cache_read: 2_000_000,
        cache_write: 3_000_000,
        output: 4_000_000,
        reasoning: 1_000_000,
    };
    for model in [
        "swe-2-flash",
        "swe-2-flash-medium",
        "swe-2-flash-high",
        "swe-2-flash-max",
    ] {
        r.model = model.into();
        let e = estimate("local", &r, &p);
        assert!((e.cost.unwrap() - 2.995).abs() < 1e-12);
        assert!(e.basis.contains("not quota consumption or billing"));
    }
    r.provider = "reseller".into();
    assert!(estimate("local", &r, &p).cost.is_none());
    r.provider = "devin".into();
    r.model = "swe-2-medium".into();
    assert!(estimate("local", &r, &p).cost.is_none());
}

#[test]
fn every_supported_client_uses_shared_prices_and_cached_models_fill_pending_rows() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    tokenory::pricing::initialize(&mut db).unwrap();
    for client in tokenory::clients::CLIENTS {
        let mut r = record();
        r.client = client.as_str().into();
        r.key = r.client.clone();
        r.provider = "openai".into();
        r.model = "gpt-6.1-sol".into();
        tokenory::pricing::assign("local", &mut r, "test", &PriceSnapshot::bundled_reference());
        assert_eq!(r.estimated_cost_usd, Some(0.007), "{}", r.client);
        r.provider = "test".into();
        r.model = "new-model".into();
        r.estimated_cost_usd = None;
        tokenory::db::put_record(&db.connection, "local", "", &r).unwrap();
    }
    let service = tokens_core::pricing::PricingService::new(
        [(
            "test/new-model".into(),
            ModelPricing {
                input_cost_per_token: Some(2e-6),
                output_cost_per_token: Some(8e-6),
                ..Default::default()
            },
        )]
        .into_iter()
        .collect(),
        Default::default(),
    );
    assert!(tokenory::price_coverage::extend_from_service(&mut db, &service).unwrap());
    let count: i64 = db
        .connection
        .query_row(
            "SELECT count(*) FROM usage_records WHERE estimated_cost IS NOT NULL",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(count, tokenory::clients::CLIENTS.len() as i64);
    assert!(!tokenory::price_coverage::extend_from_service(&mut db, &service).unwrap());
    assert!(std::fs::read_dir(dir.path().join("backups"))
        .unwrap()
        .any(|p| p
            .unwrap()
            .file_name()
            .to_string_lossy()
            .contains("price-coverage")));
}

#[test]
fn missing_price_fill_preserves_tokens_source_cost_known_amounts_and_unknown_models() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let mut pending = record();
    pending.source_cost_usd = Some(3.25);
    tokenory::db::put_record(&db.connection, "import", "batch", &pending).unwrap();
    let mut known = pending.clone();
    known.key = "known".into();
    known.estimated_cost_usd = Some(7.);
    tokenory::db::put_record(&db.connection, "import", "batch", &known).unwrap();
    let mut unknown = pending.clone();
    unknown.key = "unknown".into();
    unknown.provider = "reseller".into();
    tokenory::db::put_record(&db.connection, "import", "batch", &unknown).unwrap();
    let before = tokenory::db::revision(&db.connection).unwrap();
    let id = save_snapshot(&mut db, snapshot(2., 8.)).unwrap();
    let read = |key: &str| -> UsageRecord {
        let body: String = db
            .connection
            .query_row(
                "SELECT body FROM usage_records WHERE item_key=?1",
                [key],
                |r| r.get(0),
            )
            .unwrap();
        serde_json::from_str(&body).unwrap()
    };
    let filled = read("a");
    assert_eq!(filled.estimated_cost_usd, Some(0.006));
    assert_eq!(filled.tokens, pending.tokens);
    assert_eq!(filled.source_cost_usd, pending.source_cost_usd);
    assert_eq!(filled.price_snapshot_id, Some(id));
    assert_eq!(read("known").estimated_cost_usd, Some(7.));
    assert!(read("unknown").estimated_cost_usd.is_none());
    assert!(tokenory::db::revision(&db.connection).unwrap() > before);
}

#[test]
fn namespaced_official_models_use_bundled_rates_without_crossing_provider_boundary() {
    let dir = tempfile::tempdir().unwrap();
    let db = Database::open(dir.path()).unwrap();
    let mut r = record();
    r.provider = "openai".into();
    r.model = "openai/gpt-6.1-sol".into();
    tokenory::db::put_record(&db.connection, "local", "", &r).unwrap();
    let service = tokens_core::pricing::PricingService::new(Default::default(), Default::default());
    let p = tokenory::pricing::snapshot_from_service(&db, &service).unwrap();
    assert_eq!(estimate("local", &r, &p).cost, Some(0.007));
    r.metadata["inferenceSpeed"] = serde_json::json!({"speed":"fast"});
    assert_eq!(estimate("local", &r, &p).cost, Some(0.014));
    r.provider = "reseller".into();
    assert!(estimate("local", &r, &p).cost.is_none());
}

#[test]
fn unknown_providers_use_labeled_first_party_references_without_changing_identity() {
    let dir = tempfile::tempdir().unwrap();
    let db = Database::open(dir.path()).unwrap();
    let service = tokens_core::pricing::PricingService::new(
        [(
            "moonshot/kimi-k2.5".into(),
            ModelPricing {
                input_cost_per_token: Some(0.6e-6),
                output_cost_per_token: Some(3e-6),
                ..Default::default()
            },
        )]
        .into_iter()
        .collect(),
        [("moonshotai/kimi-k2.5".into(), ModelPricing {
            input_cost_per_token: Some(0.5e-6), output_cost_per_token: Some(2.5e-6), ..Default::default()
        })].into_iter().collect(),
    );
    for (i, (provider, model)) in [
        ("_session", "kimi-k2.5"),
        ("moonshotai", "kimi-k2.5"),
        ("unknown", "kimi-k2.5"),
        ("unknown", "gpt-6.1-sol"),
        ("reseller", "gpt-6.1-sol"),
        ("unknown", "openrouter/gpt-6.1-sol"),
        ("unknown", "compactor"),
        ("unknown", "deepseek-flash"),
    ]
    .into_iter()
    .enumerate()
    {
        let mut r = record();
        r.key = i.to_string();
        r.provider = provider.into();
        r.model = model.into();
        tokenory::db::put_record(&db.connection, "local", "", &r).unwrap();
    }
    let p = tokenory::pricing::snapshot_from_service(&db, &service).unwrap();
    p.validate().unwrap();
    for (provider, model, expected) in [
        ("_session", "kimi-k2.5", Some(0.0021)),
        ("unknown", "kimi-k2.5", Some(0.0021)),
        ("unknown", "gpt-6.1-sol", Some(0.007)),
        ("reseller", "gpt-6.1-sol", None),
        ("unknown", "openrouter/gpt-6.1-sol", None),
        ("unknown", "compactor", None),
    ] {
        let mut r = record();
        r.provider = provider.into();
        r.model = model.into();
        let e = estimate("local", &r, &p);
        match expected {
            Some(value) => {
                assert!((e.cost.unwrap() - value).abs() < 1e-12, "{model}");
                assert!(e.basis.contains("Provider unknown"));
            }
            None => assert!(e.cost.is_none(), "{provider}/{model}"),
        }
        assert_eq!(r.provider, provider);
    }
}

#[test]
fn archived_mimo_reference_uses_full_request_tier_but_not_daily_total() {
    let p = PriceSnapshot::bundled_reference();
    for provider in ["xiaomi", "xiaomi-tp"] {
        let mut r = record();
        r.client = "openclaw".into();
        r.provider = provider.into();
        r.model = "mimo-v2-pro".into();
        r.tokens = Tokens {
            input: 250_000,
            cache_read: 10_000,
            output: 1000,
            ..Default::default()
        };
        let time = r.timestamp_ms.unwrap();
        r.key = format!(r#"snapshot:["openclaw","s",["event","openclaw:e1:{time}:250000:1000"]]"#);
        r.metadata = serde_json::json!({"granularity":"sourceRecord","collectionMode":"sessionSnapshot"});
        let event = estimate("local", &r, &p);
        assert!((event.cost.unwrap() - 0.51).abs() < 1e-12, "{provider}");
        assert!(
            event.basis.contains("; long context true; event usage"),
            "{provider}: {}",
            event.basis
        );

        r.metadata = serde_json::json!({"granularity":"day"});
        let daily = estimate("local", &r, &p);
        assert!((daily.cost.unwrap() - 0.255).abs() < 1e-12, "{provider}");
        assert!(
            daily.basis.contains("; long context false; aggregate at base rates"),
            "{provider}: {}",
            daily.basis
        );
    }
}

#[test]
fn missing_category_rate_does_not_block_other_records_of_the_same_model() {
    let dir = tempfile::tempdir().unwrap();
    let db = Database::open(dir.path()).unwrap();
    let mut r = record();
    r.provider = "test".into();
    r.model = "model-a".into();
    tokenory::db::put_record(&db.connection, "local", "", &r).unwrap();
    let mut incomplete = r.clone();
    incomplete.key = "cache-write".into();
    incomplete.tokens.cache_write = 100;
    tokenory::db::put_record(&db.connection, "local", "", &incomplete).unwrap();
    let service = tokens_core::pricing::PricingService::new(
        [(
            "test/model-a".into(),
            ModelPricing {
                input_cost_per_token: Some(2e-6),
                output_cost_per_token: Some(8e-6),
                ..Default::default()
            },
        )]
        .into_iter()
        .collect(),
        Default::default(),
    );
    let p = tokenory::pricing::snapshot_from_service(&db, &service).unwrap();
    assert_eq!(estimate("local", &r, &p).cost, Some(0.006));
    assert_eq!(
        estimate("local", &incomplete, &p).reason.as_deref(),
        Some("a populated token category has no rate")
    );
}

#[test]
fn devin_compactor_reference_fills_missing_cost_without_renaming_the_model() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let mut r = record();
    r.client = "devin-cli".into(); r.provider = "devin".into(); r.model = "compactor".into();
    r.tokens = Tokens { input: 71_232, output: 5_038, ..Default::default() };
    tokenory::db::put_record(&db.connection, "local", "", &r).unwrap();
    tokenory::pricing::initialize(&mut db).unwrap();
    let body: String = db.connection.query_row("SELECT body FROM usage_records WHERE item_key='a'", [], |row| row.get(0)).unwrap();
    let updated: UsageRecord = serde_json::from_str(&body).unwrap();
    assert!((updated.estimated_cost_usd.unwrap() - 0.0096422).abs() < 1e-12);
    assert_eq!(updated.model, "compactor");
    assert_eq!(updated.tokens, r.tokens);
    assert!(updated.cost_basis.as_deref().unwrap().contains("User-selected reference estimate"));
    assert!(updated.cost_basis.as_deref().unwrap().contains("unconfirmed"));
    let p = PriceSnapshot::bundled_reference();
    r.client = "other-agent".into();
    assert!(estimate("local", &r, &p).cost.is_none());
    r.client = "devin-cli".into(); r.provider = "unknown".into();
    assert!(estimate("local", &r, &p).cost.is_none());
}

#[test]
fn remote_catalog_reprices_only_pending_rows_and_survives_offline_refresh() {
    use tokenory::pricing::{active_snapshot, load_snapshot};
    use tokenory::remote_pricing::{apply_refresh, Feed};
    use tokens_core::pricing::PricingService;

    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    tokenory::pricing::initialize(&mut db).unwrap();
    let (old_id, _) = active_snapshot(&db.connection).unwrap().unwrap();

    let mut new = record();
    new.provider = "openai".into();
    new.model = "gpt-remote-fixture".into();
    let mut existing = new.clone();
    existing.key = "b".into();
    existing.model = "gpt-6.2-sol".into();
    existing.estimated_cost_usd = Some(0.007);
    let preview = preview_records(
        &mut db, "test", b"remote-fee", vec![new.clone(), existing.clone()],
        Some("Asia/Shanghai".into()),
    ).unwrap();
    apply_import(&mut db, &preview.id, &ApplyOptions::default()).unwrap();

    // Keep the fixture independent of the live feed's ordering, models and promotions.
    Feed::parse(include_bytes!("../data/remote-pricing.json")).unwrap();
    let mut data = serde_json::json!({
        "schemaVersion": 1, "revision": 1, "effectiveAt": "2020-01-01T00:00:00Z",
        "entries": [
            {"provider":"openai", "model":"gpt-remote-fixture", "source":"https://example.com/pricing",
             "standard":{"input":2,"output":10,"cacheRead":0.1},
             "longContext":{"input":4,"output":15,"cacheRead":0.2}, "ultrafast":3,
             "ultrafastChange":{"effectiveAt":"2020-02-01T00:00:00Z","multiplier":6}},
            {"provider":"openai", "model":"gpt-6.2-sol", "source":"https://example.com/pricing",
             "standard":{"input":2,"output":20,"cacheRead":0.1}},
            {"provider":"anthropic", "model":"claude-opus-5-5",
             "source":"https://platform.claude.com/docs/en/about-claude/pricing",
             "standard":{"input":8,"output":40}, "fast":3}
        ]
    });
    let parse = |data: &serde_json::Value| Feed::parse(&serde_json::to_vec(data).unwrap());
    let upstream = PricingService::new(Default::default(), Default::default());
    let new_id = apply_refresh(&mut db, &upstream, Some(parse(&data).unwrap())).unwrap();
    let applied = load_snapshot(&db.connection, &new_id).unwrap();
    let old = load_snapshot(&db.connection, &old_id).unwrap();
    let mut opus = record();
    opus.client = "antigravity".into();
    opus.provider = "anthropic".into();
    opus.model = "claude-opus-5-5-medium".into();
    opus.metadata["inferenceSpeed"] = serde_json::json!({"speed":"fast"});
    assert!((estimate("local", &opus, &applied).cost.unwrap() - 0.084).abs() < 1e-12);
    assert!((estimate("test", &existing, &old).cost.unwrap() - 0.007).abs() < 1e-12);
    assert!((estimate("test", &existing, &applied).cost.unwrap() - 0.012).abs() < 1e-12);

    let stored = |db: &Database, key: &str| -> f64 {
        db.connection.query_row(
            "SELECT estimated_cost FROM usage_records WHERE json_extract(body,'$.key') = ?1",
            [key], |row| row.get(0),
        ).unwrap()
    };
    assert!((stored(&db, "a") - 0.007).abs() < 1e-12);
    assert!((stored(&db, "b") - 0.007).abs() < 1e-12);

    new.metadata["inferenceSpeed"] = serde_json::json!({"speed": "ultrafast"});
    new.tokens = Tokens { input: 300_000, output: 10_000, ..Default::default() };
    assert!((estimate("test", &new, &applied).cost.unwrap() - 8.1).abs() < 1e-12);

    drop(db);
    let mut db = Database::open(dir.path()).unwrap();
    let offline_id = apply_refresh(&mut db, &upstream, None).unwrap();
    let offline = load_snapshot(&db.connection, &offline_id).unwrap();
    assert_eq!(estimate("test", &new, &applied).cost, estimate("test", &new, &offline).cost);

    data["entries"][1]["standard"]["output"] = 100.into();
    let repeated_id = apply_refresh(&mut db, &upstream, Some(parse(&data).unwrap())).unwrap();
    let repeated = load_snapshot(&db.connection, &repeated_id).unwrap();
    assert_eq!(estimate("test", &existing, &applied).cost, estimate("test", &existing, &repeated).cost);

    data["entries"][1]["standard"]["output"] = (-1).into();
    assert!(parse(&data).is_err());
    data["entries"][1] = data["entries"][0].clone();
    assert!(parse(&data).is_err());
}

#[test]
fn openclaw_pricing_requires_a_matching_native_event_time() {
    let mut r = record();
    r.client = "openclaw".into();
    r.provider = "deepseek".into();
    r.model = "deepseek-v4-flash".into();
    r.date = "2026-11-05".into();
    r.timezone = Some("Asia/Shanghai".into());
    r.metadata = serde_json::json!({"granularity":"sourceRecord","collectionMode":"sessionSnapshot"});
    r.tokens = Tokens { input: 1_000_000, output: 1_000_000, ..Default::default() };
    let p = PriceSnapshot::bundled_reference();
    for (utc, expected) in [("2026-11-05T01:00:00Z", 1.5), ("2026-11-05T04:00:00Z", 0.75)] {
        let time = chrono::DateTime::parse_from_rfc3339(utc).unwrap().timestamp_millis();
        r.timestamp_ms = Some(time);
        r.key = format!(r#"snapshot:["openclaw","session",["event","openclaw:e1:{time}:1000000:1000000"]]"#);
        assert_eq!(estimate("local", &r, &p).cost, Some(expected));
        assert!(estimate("tokens-ci", &r, &p).cost.is_none());
        r.key = r#"snapshot:["openclaw","session",["event","openclaw:e1:1000000:1000000"]]"#.into();
        assert!(estimate("local", &r, &p).cost.is_none());
        r.key = format!(r#"snapshot:["openclaw","session",["event","openclaw:e1:{time}:1000000:999"]]"#);
        assert!(estimate("local", &r, &p).cost.is_none());
    }
}

#[test]
fn previous_catalog_repairs_only_missing_amounts_and_keeps_active_prices() {
    let t = tempfile::tempdir().unwrap();
    let mut db = Database::open(t.path()).unwrap();
    let mut old = PriceSnapshot::deepseek_reference();
    old.entries[0].rates.output_cost_per_token = Some(9e-6);
    let old_id = save_snapshot(&mut db, old).unwrap();
    db.connection.execute("INSERT OR REPLACE INTO app_state(key,value) VALUES ('officialCatalog','2026-11-20-codex-review-reference-v1')", []).unwrap();
    let mut r = record();
    r.client = "openclaw".into();
    r.provider = "xiaomi-tp".into();
    r.source_cost_usd = Some(23.);
    r.tokens = Tokens { input: 1_000_000, output: 1_000_000, cache_read: 1_000_000, ..Default::default() };
    r.metadata = serde_json::json!({"granularity":"sourceRecord","collectionMode":"sessionSnapshot"});
    let time = r.timestamp_ms.unwrap();
    for (n, model) in ["mimo-v2-pro", "mimo-v2.5-pro", "stepfun/step-3.5-flash :free",
                       "stepfun/step-3.5-flash", "mimo-v2.5-pro"].into_iter().enumerate() {
        r.provider = if n == 2 || n == 3 { "openrouter" } else { "xiaomi-tp" }.into();
        r.model = model.into();
        r.key = format!(r#"snapshot:["openclaw","s",["event","openclaw:{n}:{time}:1000000:1000000"]]"#);
        if n == 4 { r.estimated_cost_usd = Some(123.); }
        tokenory::db::put_record(&db.connection,"local","",&r).unwrap();
    }
    tokenory::pricing::initialize(&mut db).unwrap();
    let costs: Vec<Option<f64>> = db.connection.prepare("SELECT estimated_cost FROM usage_records ORDER BY item_key")
        .unwrap().query_map([], |r| r.get(0)).unwrap().collect::<Result<_,_>>().unwrap();
    assert!((costs[0].unwrap() - 8.4).abs() < 1e-10);
    assert!((costs[1].unwrap() - 1.3086).abs() < 1e-10);
    assert_eq!(&costs[2..], &[Some(0.), None, Some(123.)]);
    let unchanged: i64 = db.connection.query_row("SELECT count(*) FROM usage_records WHERE source_cost=23", [], |r|r.get(0)).unwrap();
    assert_eq!(unchanged, 5);
    assert!(tokenory::pricing::load_snapshot(&db.connection, &old_id).is_ok());
    let active = tokenory::pricing::active_snapshot(&db.connection).unwrap().unwrap();
    assert_eq!(active.1.entries[0].rates.output_cost_per_token, Some(9e-6));
    assert!(std::fs::read_dir(t.path().join("backups")).unwrap().flatten().any(|e| e.file_name().to_string_lossy().contains("price-coverage")));
    tokenory::pricing::initialize(&mut db).unwrap();
    assert_eq!(tokenory::pricing::active_snapshot(&db.connection).unwrap().unwrap().0, active.0);
}

#[test]
fn cache_savings_backfill_uses_archived_prices_and_keeps_partial_coverage() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let mut original = snapshot(3., 9.);
    original.entries[0].rates.cache_read_input_token_cost = Some(1e-6);
    let archived = save_snapshot(&mut db, original.clone()).unwrap();
    original.entries[0].rates.input_cost_per_token = Some(60e-6);
    save_snapshot(&mut db, original).unwrap();

    let mut r = record();
    r.tokens.cache_read = 10_000;
    r.estimated_cost_usd = Some(0.2);
    r.price_snapshot_id = Some(archived);
    tokenory::db::put_record(&db.connection, "local", "", &r).unwrap();
    r.key = "missing".into();
    r.price_snapshot_id = Some("missing-snapshot".into());
    tokenory::db::put_record(&db.connection, "local", "", &r).unwrap();
    db.connection.execute("INSERT INTO coverage_choices VALUES (?1,'claude','local','')", [&r.date]).unwrap();
    let legacy_backup = dir.path().join("pre-insights.sqlite3");
    db.backup(&legacy_backup).unwrap();
    let legacy = rusqlite::Connection::open(&legacy_backup).unwrap();
    legacy.execute_batch("DROP VIEW effective_usage;
        CREATE VIEW effective_usage AS SELECT r.* FROM usage_records r JOIN coverage_choices c
        ON r.date=c.date AND r.client=c.client AND r.source=c.source AND r.batch_id=c.batch_id;
        DROP TRIGGER remove_cache_savings_after_update;
        DROP TRIGGER remove_cache_savings_after_delete;
        DROP TABLE cache_savings_history;").unwrap();
    drop(legacy);
    // Simulate a partial pass and a worker restart. Extra records lie outside effective coverage.
    let mut dummy = record();
    for i in 0..130 {
        dummy.key = format!("padding-{i}");
        tokenory::db::put_record(&db.connection, "test", "", &dummy).unwrap();
    }
    let before = tokenory::db::revision(&db.connection).unwrap();
    assert!(!tokenory::cache_savings::Backfill::default().step(&mut db.connection).unwrap());
    assert_eq!(tokenory::db::revision(&db.connection).unwrap(), before);
    assert_eq!(report(&mut db, &Filter::default()).unwrap().summary.known_cache_savings_usd, None);
    drop(db);

    let mut db = Database::open(dir.path()).unwrap();
    let mut history = tokenory::cache_savings::Backfill::default();
    assert_eq!(report(&mut db, &Filter::default()).unwrap().summary.known_cache_savings_usd, None);
    while !history.step(&mut db.connection).unwrap() {}
    let summary = report(&mut db, &Filter::default()).unwrap().summary;
    assert_eq!(summary.known_estimated_cost_usd, Some(0.4));
    assert_eq!(summary.token_breakdown.cache_read, 20_000);
    assert_eq!(summary.priced_cache_tokens, Some(10_000));
    assert!((summary.known_cache_savings_usd.unwrap() - 0.02).abs() < 1e-12);
    let snapshot = tokenory::device_snapshot::export(&mut db, "Asia/Shanghai").unwrap();
    assert_eq!(snapshot.buckets.len(), 1);
    assert_eq!(snapshot.buckets[0].cache_savings_usd, None);
    assert_eq!(snapshot.buckets[0].summary.priced_cache_tokens, Some(10_000));
    db.connection.execute("DELETE FROM usage_records WHERE item_key='missing'", []).unwrap();
    let snapshot = tokenory::device_snapshot::export(&mut db, "Asia/Shanghai").unwrap();
    assert!((snapshot.buckets[0].cache_savings_usd.unwrap() - 0.02).abs() < 1e-12);
    let revision = tokenory::db::revision(&db.connection).unwrap();
    drop(db);
    let mut db = Database::open(dir.path()).unwrap();
    assert_eq!(tokenory::db::revision(&db.connection).unwrap(), revision);
    db.restore(&legacy_backup).unwrap();
    let mut restored_history = tokenory::cache_savings::Backfill::default();
    while !restored_history.step(&mut db.connection).unwrap() {}
    let restored = report(&mut db, &Filter::default()).unwrap().summary;
    assert_eq!(restored.priced_cache_tokens, Some(10_000));
    assert!((restored.known_cache_savings_usd.unwrap() - 0.02).abs() < 1e-12);
}

#[test]
fn report_leaves_worker_checkpoint_and_compact_resets_only_unfinished_history() {
    let dir = tempfile::tempdir().unwrap();
    let db = Database::open(dir.path()).unwrap();
    let checkpoint = || db.connection.query_row(
        "SELECT value FROM app_state WHERE key='cacheSavingsV1'", [], |row| row.get::<_, String>(0)
    ).unwrap();
    let run = |command: &str| {
        assert_cmd::Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
            .arg("--data-dir").arg(dir.path()).arg(command).assert().success();
    };
    db.connection.execute("INSERT INTO app_state VALUES ('cacheSavingsV1','128')", []).unwrap();
    run("report");
    assert_eq!(checkpoint(), "128");
    run("compact");
    assert_eq!(checkpoint(), "0");
    db.connection.execute("UPDATE app_state SET value='done' WHERE key='cacheSavingsV1'", []).unwrap();
    run("compact");
    assert_eq!(checkpoint(), "done");
}

#[tokio::test]
async fn claude_rescan_keeps_original_savings_while_attributing_a_legacy_request() {
    use tokenory::{collector::{collect_once, persist, DiagnosticCache}, config::Config, db::put_record};

    let home = tempfile::tempdir().unwrap();
    let logs = home.path().join(".claude/projects/example/parent/subagents");
    std::fs::create_dir_all(&logs).unwrap();
    std::fs::write(logs.join("agent-child.jsonl"), serde_json::json!({
        "type": "assistant", "timestamp": "2026-11-29T10:00:00Z",
        "isSidechain": true, "sessionId": "parent", "agentId": "child", "requestRef": "req",
        "message": {"id":"msg","model":"claude-sonnet-4","usage":{"input_tokens":20,"cache_read_input_tokens":10000}}
    }).to_string()).unwrap();
    let config = Config { home_dir: home.path().into(), ..Default::default() };
    for finish_before_rescan in [false, true] {
        let data = tempfile::tempdir().unwrap();
        let mut db = Database::open(data.path()).unwrap();
        let mut cache = DiagnosticCache::default();
        let scan = collect_once(&config, &mut cache).await.unwrap();
        assert_eq!(scan.records.len(), 1);
        let mut legacy = scan.records[0].clone();
        assert!(legacy.metadata.as_object_mut().unwrap().remove("claudeSubagent").is_some());
        legacy.session_id = Some("unclassified".into());
        let mut prices = snapshot(3., 9.);
        prices.entries[0].provider = legacy.provider.clone();
        prices.entries[0].model = legacy.model.clone();
        prices.entries[0].rates.cache_read_input_token_cost = Some(1e-6);
        let original = save_snapshot(&mut db, prices.clone()).unwrap();
        prices.entries[0].rates.input_cost_per_token = Some(60e-6);
        save_snapshot(&mut db, prices).unwrap();
        legacy.price_snapshot_id = Some(original.clone());
        legacy.estimated_cost_usd = Some(0.02);
        put_record(&db.connection, "local", "", &legacy).unwrap();
        db.connection.execute("INSERT INTO coverage_choices VALUES (?1,'claude','local','')", [&legacy.date]).unwrap();
        for i in 0..130 {
            let mut padding = record();
            padding.key = format!("padding-{i}");
            put_record(&db.connection, "padding", "", &padding).unwrap();
        }
        let mut history = tokenory::cache_savings::Backfill::default();
        assert!(!history.step(&mut db.connection).unwrap());
        if finish_before_rescan {
            assert!(history.step(&mut db.connection).unwrap());
        }
        let rescanned = persist(&mut db, scan).unwrap();
        assert_eq!(rescanned.updated, 1);
        let saved = |db: &mut Database| report(db, &Filter::default()).unwrap().summary.known_cache_savings_usd;
        if !finish_before_rescan {
            assert_eq!(saved(&mut db), None);
            assert!(history.step(&mut db.connection).unwrap());
        }
        assert!((saved(&mut db).unwrap() - 0.02).abs() < 1e-12);
        let stored = report(&mut db, &Filter::default()).unwrap().details.remove(0).record;
        assert_eq!(stored.price_snapshot_id, Some(original));
        assert_ne!(stored.session_id, legacy.session_id);
        assert!(!stored.metadata["claudeSubagent"].is_null());
        let repeat = collect_once(&config, &mut cache).await.unwrap();
        assert_eq!(persist(&mut db, repeat).unwrap().changed, 0);
    }
}

#[test]
fn pre_upgrade_import_and_reprice_previews_keep_their_frozen_cache_savings() {
    for finished in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let mut db = Database::open(dir.path()).unwrap();
        let mut prices = snapshot(3., 9.);
        prices.entries[0].rates.cache_read_input_token_cost = Some(1e-6);
        let archived = save_snapshot(&mut db, prices.clone()).unwrap();
        let mut priced = record();
        priced.tokens.cache_read = 10_000;
        tokenory::pricing::assign("legacy", &mut priced, &archived, &prices);
        priced.estimated_cost_usd = Some(12.34);
        let mut missing = priced.clone();
        missing.key = "missing".into();
        missing.price_snapshot_id = Some("lost-price-snapshot".into());
        let preview = preview_records(&mut db, "legacy", b"old", vec![priced.clone(), missing],
                                      Some("Asia/Shanghai".into())).unwrap();
        // Reproduce the saved JSON written by the pre-insights app before upgrading.
        db.connection.execute("UPDATE import_previews SET body=json_remove(body,
            '$.records[0].cacheSavingsUsd','$.records[1].cacheSavingsUsd') WHERE id=?1", [&preview.id]).unwrap();
        prices.entries[0].rates.input_cost_per_token = Some(60e-6);
        let current = save_snapshot(&mut db, prices.clone()).unwrap();
        drop(db);

        let mut db = Database::open(dir.path()).unwrap();
        let mut history = tokenory::cache_savings::Backfill::default();
        if finished { assert!(history.step(&mut db.connection).unwrap()); }
        apply_import(&mut db, &preview.id, &ApplyOptions::default()).unwrap();
        let summary = |db: &mut Database| report(db, &Filter::default()).unwrap().summary;
        assert_eq!(summary(&mut db).known_estimated_cost_usd, Some(24.68));
        if !finished {
            assert_eq!(summary(&mut db).known_cache_savings_usd, None);
            assert!(history.step(&mut db.connection).unwrap());
        }
        assert_eq!(summary(&mut db).priced_cache_tokens, Some(10_000));
        assert!((summary(&mut db).known_cache_savings_usd.unwrap() - 0.02).abs() < 1e-12);

        let repriced = preview_reprice(&mut db, &Filter::default(), &current).unwrap();
        db.connection.execute("UPDATE reprice_previews SET body=json_remove(body,
            '$.changes[0].after.cacheSavingsUsd','$.changes[1].after.cacheSavingsUsd') WHERE id=?1",
            [&repriced.id]).unwrap();
        prices.entries[0].rates.input_cost_per_token = Some(90e-6);
        save_snapshot(&mut db, prices).unwrap();
        apply_reprice(&mut db, &repriced.id).unwrap();
        assert_eq!(summary(&mut db).priced_cache_tokens, Some(20_000));
        assert!((summary(&mut db).known_cache_savings_usd.unwrap() - 1.18).abs() < 1e-12);
    }
}

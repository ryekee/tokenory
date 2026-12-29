use chrono::TimeZone;
use serde_json::json;
use tokenory::{db::{advance_revision, put_record, Database}, queries::{activity, conversations, detail_page, overview, report, ConversationId, ConversationQuery, Filter}, usage::UsageRecord};

#[test]
fn conversation_selection_is_client_scoped_and_precedes_pagination() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    for (key, date, client, session, tokens) in [
        ("first", "2026-11-01", "codex", Some("session_1"), 10),
        ("latest", "2026-11-02", "codex", Some("session_1"), 20),
        ("other", "2026-11-02", "codex", Some("session-2"), 50),
        ("same_id", "2026-11-02", "claude", Some("session_1"), 100),
        ("no_id", "2026-11-02", "claude", None, 150),
    ] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key": key, "date": date, "client": client, "provider": "test", "model": "model",
            "sessionId": session,
            "timestampMs": match key {
                "latest" => Some(1793606400000_i64),
                "other" => Some(1793602800000_i64),
                _ => None,
            },
            "tokens": {"input": tokens, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}
        })).unwrap();
        put_record(&db.connection, "local", "", &row).unwrap();
    }
    db.connection.execute_batch(
        "INSERT INTO coverage_choices VALUES
        ('2026-11-01','codex','local',''),('2026-11-02','codex','local',''),('2026-11-02','claude','local','');"
    ).unwrap();
    let filters = Filter { limit: Some(1), offset: 1, conversation: Some(ConversationId {
        client: "codex".into(), session_id: "session_1".into(),
    }), ..Default::default() };
    let scoped = report(&mut db, &filters).unwrap();
    assert_eq!(scoped.summary.record_count, 2);
    assert_eq!(scoped.summary.tokens, 30);
    assert_eq!(scoped.details[0].record.key, "first");
    let page = detail_page(&mut db, &filters).unwrap();
    assert_eq!(page.revision, scoped.revision);
    assert_eq!(serde_json::to_value(page.details).unwrap(), serde_json::to_value(scoped.details).unwrap());
    let first_page = Filter { offset: 0, ..filters.clone() };
    let first_page = detail_page(&mut db, &first_page).unwrap();
    assert_eq!(first_page.details[0].record.key, "latest");
    advance_revision(&db.connection).unwrap();
    assert!(detail_page(&mut db, &filters).unwrap().revision > page.revision);
    assert!(detail_page(&mut db, &Filter { limit: Some(0), ..filters.clone() }).is_err());

    let lookup = |filter, search: &str| serde_json::to_value(conversations(&db, root.path(), ConversationQuery {
        filter, search: search.into(),
    }).unwrap()).unwrap();
    let matches = lookup(filters.clone(), "SESSION_");
    assert_eq!(matches.as_array().unwrap().len(), 2);
    assert!(matches.as_array().unwrap().iter().all(|row| row["id"]["sessionId"] == "session_1"));
    let recent = lookup(filters.clone(), "");
    let recent = recent.as_array().unwrap();
    assert_eq!(recent.len(), 3);
    assert_eq!(recent[0]["id"]["sessionId"], "session_1");
    assert_eq!(recent[0]["id"]["client"], "codex");
    assert_eq!(recent[1]["id"]["sessionId"], "session-2");
    assert_eq!(recent[2]["id"]["client"], "claude");
    let date = Filter { to: Some("2026-11-01".into()), ..filters };
    assert_eq!(lookup(date, "")[0]["lastDate"], "2026-11-01");
}

#[test]
fn conversation_title_search_uses_latest_indexed_name_before_the_result_limit() {
    let root = tempfile::tempdir().unwrap();
    let db = Database::open(root.path()).unwrap();
    let codex = root.path().join(".codex");
    std::fs::create_dir(&codex).unwrap();
    let thread = "01912345-1234-7abc-8abc-abcdef123456";
    let rollout = format!("rollout-2026-11-01T09-00-00-{thread}");
    let index = [
        json!({"id": thread, "thread_name": "Previous title"}).to_string(),
        "invalid record".into(),
        json!({"id": thread, "thread_name": "  Review\n仪表盘  "}).to_string(),
        json!({"id": thread, "thread_name": " "}).to_string(),
    ];
    std::fs::write(codex.join("session_index.jsonl"), index.join("\n")).unwrap();
    let row = |key: &str, date: &str, client: &str, session: &str| {
        let record: UsageRecord = serde_json::from_value(json!({
            "key": key, "date": date, "client": client, "provider": "test", "model": "model",
            "sessionId": session,
            "tokens": {"input": 1, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}
        })).unwrap();
        put_record(&db.connection, "local", "", &record).unwrap();
    };
    for i in 0..100 {
        let key = format!("recent-{i}");
        row(&key, "2026-11-02", "codex", &key);
    }
    row("older", "2026-11-01", "codex", &rollout);
    row("same-id-other-client", "2026-11-01", "claude", &rollout);
    db.connection.execute_batch(
        "INSERT INTO coverage_choices VALUES
        ('2026-11-01','codex','local',''),('2026-11-02','codex','local',''),('2026-11-01','claude','local','');"
    ).unwrap();

    let lookup = |search: &str| conversations(&db, root.path(), ConversationQuery {
        filter: Filter::default(), search: search.into(),
    }).unwrap();
    let recent = lookup("");
    assert_eq!(recent.len(), 100);
    assert!(recent.iter().all(|option| option.title.is_none()));
    assert!(lookup("Previous title").is_empty());
    let matches = lookup("REVIEW 仪表盘");
    assert_eq!(matches.len(), 1);
    assert_eq!(matches[0].title.as_deref(), Some("Review 仪表盘"));
    assert_eq!(matches[0].id.session_id, rollout);
    let id_matches = lookup(thread);
    assert_eq!(id_matches.len(), 2);
    assert!(id_matches.iter().any(|option| option.id.client == "claude" && option.title.is_none()));
}

#[test]
fn fast_usage_is_a_filtered_subset_of_effective_usage_and_known_cost() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    for (key, source, model, tokens, cost, speed) in [
        ("a", "local", "codex-model", 100, Some(0.125), json!({"speed":"fast","source":"selected"})),
        ("b", "local", "codex-model", 20, Some(0.625), json!({"speed":"fast","source":"reported"})),
        ("c", "local", "codex-model", 50, Some(0.25), json!({"speed":"ultrafast","source":"selected"})),
        ("d", "local", "codex-model", 10, Some(0.125), json!({"speed":"fast"})),
        ("e", "local", "legacy-model", 5, Some(0.125), json!(null)),
        ("f", "local", "unpriced-model", 4, None, json!({"speed":"fast","source":"selected"})),
        ("duplicate", "old", "codex-model", 9999, Some(99.0), json!({"speed":"fast","source":"selected"})),
    ] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key": key, "date": "2026-11-01", "client": "codex", "provider": "test", "model": model,
            "tokens": {"input": tokens, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0},
            "metadata": {"inferenceSpeed": speed}, "estimatedCostUsd": cost,
        })).unwrap();
        put_record(&db.connection, source, "", &row).unwrap();
    }
    db.connection
        .execute("INSERT INTO coverage_choices VALUES ('2026-11-01','codex','local','')", [])
        .unwrap();
    let filter = Filter { limit: Some(1), offset: 500, ..Default::default() };
    let result = report(&mut db, &filter).unwrap();
    assert!(result.details.is_empty());
    assert_eq!(result.summary.tokens, 189);
    assert_eq!(result.summary.known_estimated_cost_usd, Some(1.25));
    let report_payload = serde_json::to_value(&result).unwrap();
    assert_eq!(report_payload["summary"]["fastTokens"], 124);
    assert_eq!(report_payload["summary"]["fastEstimatedCostUsd"], 0.75);
    assert_eq!(report_payload["clients"][0]["summary"]["fastTokens"], 124);
    assert_eq!(report_payload["clients"][0]["summary"]["fastEstimatedCostUsd"], 0.75);
    assert_eq!(report_payload["models"][0]["summary"]["fastTokens"], 120);
    assert_eq!(report_payload["models"][0]["summary"]["fastEstimatedCostUsd"], 0.75);
    assert!(report_payload["models"][1]["summary"].get("fastTokens").is_none());
    assert!(report_payload["models"][1]["summary"].get("fastEstimatedCostUsd").is_none());
    assert_eq!(report_payload["models"][2]["summary"]["fastTokens"], 4);
    assert!(report_payload["models"][2]["summary"].get("fastEstimatedCostUsd").is_none());
    let filter = Filter { model: Some("legacy-model".into()), ..filter };
    let filtered_payload = serde_json::to_value(report(&mut db, &filter).unwrap()).unwrap();
    assert!(filtered_payload["summary"].get("fastTokens").is_none());
    assert!(filtered_payload["summary"].get("fastEstimatedCostUsd").is_none());
}

#[test]
fn activity_uses_effective_rows_and_preserves_unknown_costs() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    for (key, date, client, source, model, tokens, cost) in [
        ("a", "2026-11-01", "codex", "local", "m", 100, Some(1.0)),
        ("b", "2026-11-01", "codex", "local", "m", 200, None),
        ("duplicate", "2026-11-01", "codex", "old", "m", 9999, Some(99.0)),
        ("c", "2026-11-01", "claude", "local", "m", 50, Some(0.0)),
        ("d", "2026-11-02", "codex", "local", "other", 30, None),
        ("e", "2026-11-03", "codex", "local", "m", 0, None),
    ] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key":key,"date":date,"client":client,"provider":"test","model":model,
            "tokens":{"input":tokens,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0},
            "estimatedCostUsd":cost
        })).unwrap();
        put_record(&db.connection, source, "", &row).unwrap();
    }
    db.connection.execute("INSERT INTO coverage_choices VALUES ('2026-11-01','codex','local',''),('2026-11-01','claude','local',''),('2026-11-02','codex','local',''),('2026-11-03','codex','local','')", []).unwrap();
    let mut filter = Filter { from: Some("2026-11-01".into()), to: Some("2026-11-03".into()), limit: Some(1), offset: 100, ..Default::default() };
    let result = activity(&mut db, &filter).unwrap();
    assert_eq!(result.model_days.len(), 4);
    assert_eq!(result.daily.iter().map(|d| d.summary.tokens).sum::<i64>(), 380);
    let codex = result.model_days.iter().find(|d| d.date == "2026-11-01" && d.client == "codex").unwrap();
    assert_eq!(codex.summary.tokens, 300);
    assert_eq!(codex.summary.unpriced_tokens, 200);
    assert_eq!(codex.summary.known_estimated_cost_usd, Some(1.0));
    assert_eq!(codex.summary.cost_status, "partial");
    assert_eq!(result.daily[2].summary.active_days, 0);
    assert_eq!(result.model_days.iter().find(|d| d.model == "other").unwrap().summary.known_estimated_cost_usd, None);
    filter.client = Some("codex".into()); filter.model = Some("m".into());
    assert_eq!(activity(&mut db, &filter).unwrap().model_days.len(), 2);
    filter.provider = Some("no-match".into());
    assert!(activity(&mut db, &filter).unwrap().daily.is_empty());
    filter.from = None;
    assert!(activity(&mut db, &filter).is_err());
    filter.from = Some("2024-01-01".into());
    assert!(activity(&mut db, &filter).is_err());
}

#[test]
fn overview_models_by_client_use_the_filtered_ledger_before_pagination() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    for (key, date, client, provider, model, tokens, cost) in [
        ("fast", "2026-11-01", "codex", "provider", "shared", 120, Some(0.75)),
        ("pending", "2026-11-01", "codex", "provider", "shared", 80, None),
        ("other-model", "2026-11-02", "codex", "provider", "other", 30, Some(0.0)),
        ("other-client", "2026-11-01", "claude", "provider", "shared", 50, Some(1.0)),
        ("excluded", "2026-11-01", "codex", "other-provider", "shared", 300, Some(3.0)),
        ("too-new", "2026-11-03", "codex", "provider", "shared", 400, Some(4.0)),
    ] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key": key, "date": date, "client": client, "provider": provider, "model": model,
            "tokens": {"input": tokens, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0},
            "estimatedCostUsd": cost,
            "metadata": if key == "fast" {
                json!({"inferenceSpeed": {"speed": "fast", "source": "selected"}})
            } else {
                json!({})
            },
        })).unwrap();
        put_record(&db.connection, "local", "", &row).unwrap();
    }
    db.connection.execute_batch(
        "INSERT INTO coverage_choices VALUES
         ('2026-11-01','codex','local',''), ('2026-11-01','claude','local',''),
         ('2026-11-02','codex','local',''), ('2026-11-03','codex','local','');"
    ).unwrap();

    let filter = Filter {
        to: Some("2026-11-02".into()),
        provider: Some("provider".into()),
        offset: 10,
        limit: Some(1),
        ..Default::default()
    };
    let result = overview(&mut db, &filter, root.path()).unwrap();
    assert!(result.details.is_empty());
    let payload = serde_json::to_value(&result).unwrap();
    let groups = result.client_models.unwrap();
    assert_eq!(groups["codex"].iter().map(|group| group.key.as_str()).collect::<Vec<_>>(), ["shared", "other"]);
    let shared = &groups["codex"][0].summary;
    assert_eq!(shared.tokens, 200);
    assert_eq!(shared.cost_status, "partial");
    assert_eq!(shared.known_estimated_cost_usd, Some(0.75));
    assert_eq!(shared.unpriced_tokens, 80);
    assert_eq!(shared.fast_tokens, Some(120));
    assert_eq!(shared.fast_estimated_cost_usd, Some(0.75));
    assert_eq!(groups["claude"][0].summary.tokens, 50);
    assert_eq!(payload["clientModels"]["codex"][1]["summary"]["knownEstimatedCostUsd"], 0.0);
    let records = serde_json::to_value(report(&mut db, &filter).unwrap()).unwrap();
    assert!(records.get("clientModels").is_none());
}

#[test]
fn activity_hourly_patterns_combine_days_and_exclude_daily_imports() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let zone = tokenory::config::Config::system_timezone();
    let time = |day, hour, minute| {
        zone.with_ymd_and_hms(2026, 11, day, hour, minute, 0)
            .earliest().unwrap().timestamp_millis()
    };
    for (key, date, timestamp, tokens, granularity) in [
        ("a", "2026-11-01", time(1, 9, 0), 10, "event"),
        ("b", "2026-11-02", time(2, 9, 30), 20, "event"),
        ("c", "2026-11-02", time(2, 23, 59), 40, "event"),
        ("daily", "2026-11-02", time(2, 9, 0), 100, "day"),
        ("mismatch", "2026-11-02", time(1, 9, 0), 200, "event"),
    ] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key": key, "date": date, "client": "codex", "provider": "test", "model": "m",
            "timestampMs": timestamp, "metadata": {"granularity": granularity},
            "requests": if key == "daily" { None } else { Some(1) },
            "tokens": {"input": tokens, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}
        })).unwrap();
        put_record(&db.connection, "local", "", &row).unwrap();
    }
    db.connection.execute("INSERT INTO coverage_choices VALUES ('2026-11-01','codex','local',''),('2026-11-02','codex','local','')", []).unwrap();
    let filter = Filter { from: Some("2026-11-01".into()), to: Some("2026-11-02".into()), ..Default::default() };
    let report = activity(&mut db, &filter).unwrap();
    assert_eq!(report.hourly.buckets.len(), 2);
    assert_eq!(report.hourly.buckets[0].key, "09");
    assert_eq!(report.hourly.buckets[0].summary.tokens, 30);
    assert_eq!(report.hourly.buckets[1].key, "23");
    assert_eq!(report.hourly.buckets[1].summary.tokens, 40);
    assert_eq!(report.hourly.unallocated.tokens, 300);
    let second_day = Filter { from: Some("2026-11-02".into()), ..filter.clone() };
    let insights = tokenory::queries::insight_context(&mut db, &second_day).unwrap();
    assert_eq!(insights.history.len(), 2);
    assert_eq!(insights.history[0].summary.requests, Some(1));
    assert_eq!(insights.history[1].summary.requests, None);
    let sample = insights.history[1].summary.request_sample.as_ref().unwrap();
    assert_eq!((sample.records, sample.requests, sample.tokens), (3, 3, 260));
    assert_eq!(sample.estimated_cost_usd, None);
    assert_eq!(insights.hourly_tokens[9], 20);
    assert_eq!(insights.hourly_tokens[23], 40);
    assert_eq!(insights.hourly_tokens.iter().sum::<i64>(), 60);
    let first_day = Filter { to: Some("2026-11-01".into()), ..filter.clone() };
    let first = tokenory::queries::insight_context(&mut db, &first_day).unwrap();
    assert_eq!(first.history.len(), 1);
    assert_eq!(first.hourly_tokens[9], 10);

    let absent = Filter { model: Some("absent".into()), ..filter.clone() };
    assert!(tokenory::queries::insight_context(&mut db, &absent).unwrap().history.is_empty());
    let before = overview(&mut db, &filter, root.path()).unwrap();
    let raw = tokenory::queries::report(&mut db, &filter).unwrap();
    for summary in [&before.summary, &raw.summary] {
        let sample = summary.request_sample.as_ref().unwrap();
        assert_eq!((sample.records, sample.requests, sample.tokens), (4, 4, 270));
    }
    assert_eq!(serde_json::to_value(before.daily).unwrap(), serde_json::to_value(raw.daily).unwrap());

    db.connection.execute("DELETE FROM coverage_choices WHERE date='2026-11-01'", []).unwrap();
    advance_revision(&db.connection).unwrap();
    let after = overview(&mut db, &filter, root.path()).unwrap();
    assert_eq!(after.daily.len(), 1);
    let updated = tokenory::queries::insight_context(&mut db, &filter).unwrap();
    assert_eq!(updated.history.len(), 1);
    assert_eq!(updated.hourly_tokens[9], 20);
    let filtered = activity(&mut db, &Filter { model: Some("absent".into()), ..filter }).unwrap();
    assert!(filtered.hourly.buckets.is_empty());
}

#[test]
fn matched_request_volume_excludes_unknown_and_zero_count_tokens_from_snapshot_and_rollup() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    for (key, tokens, requests, price) in [
        ("measured", 120, Some(2), Some(1.25)),
        ("empty-request", 0, Some(1), Some(0.0)),
        ("zero-count", 500, Some(0), Some(3.0)),
        ("unknown", 900, None, None),
        ("unknown-empty", 0, None, None),
    ] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key": key, "date": "2026-11-01", "client": "test", "provider": "test", "model": "m",
            "requests": requests, "estimatedCostUsd": price,
            "tokens": {"input": tokens, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}
        })).unwrap();
        put_record(&db.connection, "local", "", &row).unwrap();
    }
    db.connection.execute("INSERT INTO coverage_choices VALUES ('2026-11-01','test','local','')", []).unwrap();
    let filter = Filter { from: Some("2026-11-01".into()), to: Some("2026-11-01".into()), ..Default::default() };
    let local = overview(&mut db, &filter, root.path()).unwrap();
    let snapshot = tokenory::device_snapshot::export(&mut db, "Asia/Shanghai").unwrap();
    assert_eq!(snapshot.buckets.len(), 1);
    for summary in [&local.summary, &local.daily[0].summary, &snapshot.buckets[0].summary] {
        assert_eq!(summary.tokens, 1520);
        assert_eq!(summary.requests, None);
        let sample = summary.request_sample.as_ref().unwrap();
        assert_eq!((sample.records, sample.requests, sample.tokens), (2, 3, 120));
        assert_eq!(sample.estimated_cost_usd, Some(1.25));
    }
}

#[test]
fn unpriced_zero_token_request_keeps_the_same_sample_cost_across_projections() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let filter = Filter { from: Some("2026-11-01".into()), to: Some("2026-11-01".into()), ..Default::default() };
    db.connection.execute("INSERT INTO coverage_choices VALUES ('2026-11-01','test','local','')", []).unwrap();
    for (key, tokens, requests, price) in [
        ("priced", 120, Some(2), Some(1.25)),
        ("unpriced-empty-request", 0, Some(1), None),
        ("outside-sample", 300, None, None),
    ] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key": key, "date": "2026-11-01", "client": "test", "provider": "test", "model": "m",
            "requests": requests, "estimatedCostUsd": price,
            "tokens": {"input": tokens, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}
        })).unwrap();
        put_record(&db.connection, "local", "", &row).unwrap();
        advance_revision(&db.connection).unwrap();
        if key == "priced" { continue; }
        let local = overview(&mut db, &filter, root.path()).unwrap();
        let full = report(&mut db, &filter).unwrap();
        let snapshot = tokenory::device_snapshot::export(&mut db, "Asia/Shanghai").unwrap();
        for summary in [&local.summary, &local.daily[0].summary, &full.summary, &snapshot.buckets[0].summary] {
            let sample = summary.request_sample.as_ref().unwrap();
            assert_eq!((sample.records, sample.tokens, sample.requests), (2, 120, 3));
            assert_eq!(sample.estimated_cost_usd, None);
        }
    }
}

#[test]
fn overview_activity_and_insights_share_one_hour_projection_per_revision() {
    use rusqlite::functions::FunctionFlags;
    use std::sync::{Arc, atomic::{AtomicUsize, Ordering}};
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let calls = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&calls);
    db.connection.create_scalar_function("local_usage_hour", 4, FunctionFlags::SQLITE_UTF8, move |ctx| {
        counter.fetch_add(1, Ordering::Relaxed);
        Ok(if ctx.get::<i64>(0)? == 1 { "09" } else { "15" }.to_string())
    }).unwrap();
    for (key, provider, timestamp, tokens) in [("a", "p", 1, 10), ("b", "q", 2, 20), ("c", "p", 2, 40)] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key": key, "date": "2026-12-01", "client": "codex", "provider": provider, "model": "m",
            "timestampMs": timestamp, "sessionId": key,
            "metadata": {"partialDay": key == "b", "inferenceSpeed": {"speed":"fast","source":"reported"}},
            "estimatedCostUsd": 0.5, "requests": 1,
            "tokens": {"input": tokens, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}
        })).unwrap();
        put_record(&db.connection, "local", "", &row).unwrap();
    }
    db.connection.execute("INSERT INTO coverage_choices VALUES ('2026-12-01','codex','local','')", []).unwrap();
    let f = Filter { from: Some("2026-12-01".into()), to: Some("2026-12-02".into()), ..Default::default() };
    let first = activity(&mut db, &f).unwrap();
    assert_eq!(first.model_days.len(), 1);
    assert_eq!(first.model_days[0].summary.active_days, 1);
    assert_eq!(first.model_days[0].summary.partial_days, 1);
    assert_eq!(first.model_days[0].summary.fast_tokens, Some(70));
    assert_eq!(first.hourly.buckets[1].summary.tokens, 60);
    let initial = calls.load(Ordering::Relaxed);
    assert_eq!(initial, 3);
    let scoped = Filter { provider: Some("p".into()), ..f.clone() };
    let raw = report(&mut db, &scoped).unwrap();
    let cached = overview(&mut db, &scoped, root.path()).unwrap();
    assert_eq!(serde_json::to_value(raw.summary).unwrap(), serde_json::to_value(cached.summary).unwrap());
    let again = activity(&mut db, &scoped).unwrap();
    assert_eq!(again.hourly.buckets[1].summary.tokens, 40);
    let insight = tokenory::queries::insight_context(&mut db, &scoped).unwrap();
    assert_eq!((insight.hourly_tokens[9], insight.hourly_tokens[15]), (10, 40));
    assert_eq!(calls.load(Ordering::Relaxed), initial, "unchanged pages must not regroup raw events");

    db.connection.execute("DELETE FROM usage_records WHERE provider='q'", []).unwrap();
    advance_revision(&db.connection).unwrap();
    let updated = activity(&mut db, &f).unwrap();
    assert_eq!(updated.hourly.buckets[1].summary.tokens, 40);
    assert_eq!(calls.load(Ordering::Relaxed), initial + 2);
    let one = Filter { conversation: Some(ConversationId { client: "codex".into(), session_id: "a".into() }), ..f };
    assert_eq!(activity(&mut db, &one).unwrap().hourly.buckets[0].summary.tokens, 10);
}

#[test]
fn overview_reprojects_only_changed_archive_days_and_retries_after_rollback() {
    use rusqlite::functions::FunctionFlags;
    use std::sync::{Arc, Mutex, atomic::{AtomicBool, Ordering}};
    use tokenory::queries::insight_context;

    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let calls = Arc::new(Mutex::new(Vec::<String>::new()));
    let observed = Arc::clone(&calls);
    let fail_once = Arc::new(AtomicBool::new(false));
    let fail = Arc::clone(&fail_once);
    db.connection.create_scalar_function("local_usage_hour", 4, FunctionFlags::SQLITE_UTF8, move |ctx| {
        observed.lock().unwrap().push(ctx.get::<String>(2)?);
        if fail.swap(false, Ordering::Relaxed) { return Err(rusqlite::Error::InvalidQuery); }
        Ok("09".to_string())
    }).unwrap();
    let projected = || std::mem::take(&mut *calls.lock().unwrap());
    let filter = Filter {
        from: Some("2026-12-01".into()), to: Some("2026-12-03".into()), ..Default::default()
    };
    let put = |db: &Database, key: &str, date: &str, tokens: i64| {
        let row: UsageRecord = serde_json::from_value(json!({
            "key": key, "date": date, "client": "codex", "provider": "p", "model": "m",
            "sessionId": key, "timestampMs": 1, "requests": 1,
            "tokens": {"input": tokens, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}
        })).unwrap();
        put_record(&db.connection, "local", "", &row).unwrap();
    };
    db.connection.execute_batch(
        "INSERT INTO coverage_choices VALUES
         ('2026-12-01','codex','local',''),('2026-12-02','codex','local',''),('2026-12-03','codex','local','');"
    ).unwrap();
    put(&db, "history", "2026-12-01", 100);
    put(&db, "moving", "2026-12-02", 10);
    put(&db, "root", "2026-12-03", 20);
    assert_eq!(insight_context(&mut db, &filter).unwrap().hourly_tokens[9], 130);
    assert_eq!(projected(), ["2026-12-01", "2026-12-02", "2026-12-03"]);

    // An activity-only revision has no effect on the historical usage rows.
    advance_revision(&db.connection).unwrap();
    assert_eq!(activity(&mut db, &filter).unwrap().daily.len(), 3);
    assert!(projected().is_empty());
    // The first child requires session totals for dates before its discovery.
    db.connection.execute_batch(
        "INSERT INTO codex_activity_threads VALUES
         ('root',NULL,0,NULL,'p',1,'2026-12-03'),('moving','root',1,NULL,'p',2,'2026-12-03');"
    ).unwrap();
    advance_revision(&db.connection).unwrap();
    let report = overview(&mut db, &filter, root.path()).unwrap();
    assert_eq!(report.codex_subagents.unwrap().tokens, 10);
    assert_eq!(projected().len(), 3);
    assert_eq!(insight_context(&mut db, &filter).unwrap().hourly_tokens[9], 130);

    // Even with the same revision, the derived insight cache must follow
    // the first reader that consumes these two changes to one date.
    put(&db, "moving", "2026-12-02", 11);
    put(&db, "moving", "2026-12-02", 12);
    let report = overview(&mut db, &filter, root.path()).unwrap();
    assert_eq!(report.codex_subagents.unwrap().tokens, 12);
    assert_eq!(insight_context(&mut db, &filter).unwrap().hourly_tokens[9], 132);
    assert_eq!(projected(), ["2026-12-02"]);

    put(&db, "moving", "2026-12-03", 15);
    advance_revision(&db.connection).unwrap();
    let moved = activity(&mut db, &filter).unwrap();
    assert_eq!(moved.daily.len(), 2);
    assert_eq!(moved.daily[1].summary.tokens, 35);
    assert_eq!(projected(), ["2026-12-03", "2026-12-03"]);
    assert_eq!(overview(&mut db, &filter, root.path()).unwrap().codex_subagents.unwrap().tokens, 15);
    assert!(projected().is_empty());

    db.connection.execute("DELETE FROM usage_records WHERE item_key='moving'", []).unwrap();
    advance_revision(&db.connection).unwrap();
    fail_once.store(true, Ordering::Relaxed);
    assert!(activity(&mut db, &filter).is_err());
    assert_eq!(projected(), ["2026-12-03"]);
    let prior: i64 = db.connection.query_row("SELECT sum(tokens) FROM temp.overview_days", [], |r| r.get(0)).unwrap();
    assert_eq!(prior, 135, "failed refresh must roll back the deletion");
    let retried = overview(&mut db, &filter, root.path()).unwrap();
    assert_eq!(retried.summary.tokens, 120);
    assert_eq!(retried.codex_subagents.unwrap().tokens, 0);
    assert_eq!(projected(), ["2026-12-03"]);
    db.connection.execute("DELETE FROM coverage_choices WHERE date='2026-12-03'", []).unwrap();
    let after = insight_context(&mut db, &filter).unwrap();
    assert_eq!(after.hourly_tokens[9], 100);
    assert_eq!(after.history.len(), 1);
    assert!(projected().is_empty(), "a deleted day should not rescan older dates");
}

use chrono::TimeZone;
use serde_json::json;
use tokenory::{
    config::Config,
    db::{put_record, Database},
    queries::{activity, live_usage, report, Filter},
    usage::UsageRecord,
};

#[test]
fn local_day_selects_timestamp_window_across_stored_dates_and_keeps_daily_imports() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let millis = |s: &str| {
        chrono::DateTime::parse_from_rfc3339(s)
            .unwrap()
            .timestamp_millis()
    };
    for (key, date, stamp, tokens, granularity) in [
        ("before", "2026-11-05", "2026-11-05T07:59:59Z", 1, "event"),
        ("start", "2026-11-05", "2026-11-05T08:00:00Z", 10, "event"),
        ("late", "2026-11-06", "2026-11-06T07:59:59Z", 20, "event"),
        ("end", "2026-11-06", "2026-11-06T08:00:00Z", 100, "event"),
        ("daily", "2026-11-05", "2026-11-04T16:00:00Z", 7, "day"),
    ] {
        let record: UsageRecord = serde_json::from_value(json!({
            "key":key,"date":date,"client":"codex","provider":"openai","model":"m",
            "timestampMs":millis(stamp),"tokens":{"input":tokens,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0},
            "estimatedCostUsd":tokens as f64 / 100.0,"metadata":{"granularity":granularity}
        })).unwrap();
        put_record(&db.connection, "local", "", &record).unwrap();
        db.connection
            .execute(
                "INSERT OR IGNORE INTO coverage_choices VALUES (?1,'codex','local','')",
                [date],
            )
            .unwrap();
    }
    let filter = Filter {
        from: Some("2026-11-05".into()),
        to: Some("2026-11-05".into()),
        timestamp_from_ms: Some(millis("2026-11-05T08:00:00Z")),
        timestamp_to_ms: Some(millis("2026-11-06T08:00:00Z")),
        ..Default::default()
    };
    let result = report(&mut db, &filter).unwrap();
    assert_eq!(result.summary.tokens, 37);
    assert!((result.summary.known_estimated_cost_usd.unwrap() - 0.37).abs() < 1e-9);
    assert_eq!(result.clients[0].summary.tokens, 37);
    assert_eq!(result.details.len(), 3);
    let live = live_usage(&mut db, &filter).unwrap();
    assert_eq!(serde_json::to_value(live).unwrap(), json!({
        "revision": result.revision,
        "summary": result.summary,
        "clients": result.clients,
    }));
    let old = report(
        &mut db,
        &Filter {
            from: filter.from.clone(),
            to: filter.to.clone(),
            ..Default::default()
        },
    )
    .unwrap();
    assert_eq!(old.summary.tokens, 18); // Historical saved dates were not rewritten.
    assert!(Filter {
        timestamp_to_ms: None,
        ..filter.clone()
    }
    .validate()
    .is_err());
    assert!(Filter {
        timestamp_to_ms: filter.timestamp_from_ms,
        ..filter
    }
    .validate()
    .is_err());
}

#[test]
fn projected_live_groups_match_raw_client_totals_and_exact_hours() {
    let dir = tempfile::tempdir().unwrap();
    let mut db = Database::open(dir.path()).unwrap();
    let noon = Config::system_timezone()
        .with_ymd_and_hms(2026, 11, 5, 12, 0, 0)
        .single().unwrap().timestamp_millis();
    let today = "2026-11-05";
    for (key, client, date, stamp, input, requests, cost) in [
        ("fast", "codex", today, noon, 4, Some(2), Some(0.5)),
        ("daily", "codex", today, 0, 7, None, Some(0.25)),
        ("older", "claude", "2026-11-04", noon, 5, Some(1), Some(0.125)),
        ("zero", "claude", today, noon, 0, Some(1), None),
        ("excluded", "codex", today, noon + 1, 100, Some(1), Some(1.0)),
    ] {
        let mut record: UsageRecord = serde_json::from_value(json!({
            "key":key, "date":date, "client":client, "provider":"p", "model":"m",
            "timestampMs":stamp, "requests":requests, "estimatedCostUsd":cost,
            "tokens":{"input":input,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0},
            "metadata":{
                "partialDay": key == "daily",
                "granularity": if key == "daily" { "day" } else { "event" },
                "inferenceSpeed":{"speed":"fast","source": if key == "fast" { "reported" } else { "unknown" }}
            }
        })).unwrap();
        if key == "fast" {
            record.tokens.output = 1;
            record.tokens.cache_read = 2;
            record.tokens.cache_write = 1;
            record.tokens.reasoning = 2;
            record.cache_savings_usd = Some(0.125);
        }
        put_record(&db.connection, "local", "", &record).unwrap();
        db.connection.execute(
            "INSERT OR IGNORE INTO coverage_choices VALUES (?1,?2,'local','')",
            [date, client],
        ).unwrap();
    }
    let filter = Filter {
        from: Some(today.into()),
        to: Some(today.into()),
        timestamp_from_ms: Some(noon),
        timestamp_to_ms: Some(noon + 1),
        ..Default::default()
    };
    let live = serde_json::to_value(live_usage(&mut db, &filter).unwrap()).unwrap();
    let clients = live["clients"].as_array().unwrap();
    assert_eq!(clients.len(), 2);
    assert_eq!(clients[0]["key"], "codex");
    assert_eq!(clients[0]["summary"]["tokens"], 17);
    assert_eq!(clients[0]["summary"]["fastTokens"], 10);
    assert_eq!(clients[0]["summary"]["knownCacheSavingsUsd"], 0.125);
    assert_eq!(clients[0]["summary"]["pricedCacheTokens"], 3);
    assert_eq!(clients[0]["summary"]["partialDays"], 1);
    assert_eq!(clients[0]["summary"]["requestSample"]["requests"], 2);
    assert_eq!(clients[1]["summary"]["tokens"], 5);
    assert_eq!(clients[1]["summary"]["requestSample"]["requests"], 2);
    assert!(clients[1]["summary"]["requestSample"]["estimatedCostUsd"].is_null());
    for group in clients {
        let scoped = Filter {
            client: Some(group["key"].as_str().unwrap().into()),
            ..filter.clone()
        };
        let raw = report(&mut db, &scoped).unwrap().summary;
        assert_eq!(group["summary"], serde_json::to_value(raw).unwrap());
    }
    let hours = activity(&mut db, &filter).unwrap().hourly;
    assert_eq!(hours.buckets.len(), 1);
    assert_eq!(hours.buckets[0].key, "12");
    assert_eq!(hours.buckets[0].summary.tokens, 10);
    assert_eq!(hours.buckets[0].summary.fast_tokens, Some(10));
    assert_eq!(hours.unallocated.tokens, 12);
    assert_eq!(hours.unallocated.partial_days, 1);
}

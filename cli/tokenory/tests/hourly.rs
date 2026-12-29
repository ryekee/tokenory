use chrono::{SecondsFormat, TimeZone};
use serde_json::json;
use tokenory::{
    config::Config,
    db::{put_record, Database},
    queries::{report, Filter},
    usage::UsageRecord,
};

#[test]
fn hourly_uses_system_time_for_all_effective_rows() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let zone = Config::system_timezone();
    let time = |day, hour, minute, second| {
        zone.with_ymd_and_hms(2026, 11, day, hour, minute, second)
            .earliest().unwrap()
    };
    let add = |key: &str,
               client: &str,
               source: &str,
               timestamp: Option<chrono::DateTime<chrono_tz::Tz>>,
               tokens: i64,
               cost: Option<f64>,
               daily: bool| {
        let timestamp = timestamp.map(|instant| instant.timestamp_millis());
        let row: UsageRecord = serde_json::from_value(json!({
            "key": key, "client": client, "provider": "test", "model": "m", "date": "2026-11-06",
            "timestampMs": timestamp, "tokens": {"input":tokens,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0},
            "estimatedCostUsd": cost, "metadata": {"granularity": if daily {"day"} else {"request"}}
        })).unwrap();
        put_record(&db.connection, source, "", &row).unwrap();
    };
    add(
        "first",
        "codex",
        "local",
        Some(time(6, 0, 0, 0)),
        100,
        Some(0.2),
        false,
    );
    add(
        "second",
        "codex",
        "local",
        Some(time(6, 0, 59, 59)),
        200,
        None,
        false,
    );
    add(
        "later",
        "codex",
        "local",
        Some(time(6, 1, 0, 0)),
        50,
        None,
        false,
    );
    add("daily", "claude", "history", None, 400, Some(0.5), true);
    add(
        "daily-with-time",
        "claude",
        "history",
        Some(time(6, 0, 0, 0)),
        20,
        None,
        true,
    );
    add(
        "mismatched-day",
        "codex",
        "local",
        Some(time(7, 0, 0, 0)),
        10,
        None,
        false,
    );
    add(
        "inactive",
        "codex",
        "old",
        Some(time(6, 0, 0, 0)),
        9999,
        Some(9.0),
        false,
    );
    db.connection.execute("INSERT INTO coverage_choices VALUES ('2026-11-06','codex','local',''), ('2026-11-06','claude','history','')", []).unwrap();
    let mut filter = Filter {
        from: Some("2026-11-06".into()),
        to: Some("2026-11-06".into()),
        limit: Some(1),
        offset: 1,
        ..Default::default()
    };
    let result = report(&mut db, &filter).unwrap();
    assert_eq!(result.details.len(), 1);
    assert_eq!(result.summary.tokens, 780);
    let hours = result.hourly.unwrap();
    assert_eq!(hours.buckets.len(), 2);
    assert_eq!(hours.buckets[0].key, time(6, 0, 0, 0).to_rfc3339_opts(SecondsFormat::Secs, false));
    assert_eq!(hours.buckets[0].summary.tokens, 300);
    assert_eq!(hours.buckets[0].summary.known_estimated_cost_usd, Some(0.2));
    assert_eq!(hours.buckets[0].summary.cost_status, "partial");
    assert_eq!(hours.buckets[1].key, time(6, 1, 0, 0).to_rfc3339_opts(SecondsFormat::Secs, false));
    assert_eq!(hours.buckets[1].summary.known_estimated_cost_usd, None);
    assert_eq!(hours.unallocated.tokens, 430);
    assert_eq!(hours.unallocated.known_estimated_cost_usd, Some(0.5));
    filter.client = Some("codex".into());
    let filtered = report(&mut db, &filter).unwrap();
    assert_eq!(filtered.summary.tokens, 360);
    assert_eq!(filtered.hourly.unwrap().unallocated.tokens, 10);
    filter.model = Some("no-match".into());
    assert!(report(&mut db, &filter)
        .unwrap()
        .hourly
        .unwrap()
        .buckets
        .is_empty());
    filter.to = Some("2026-11-07".into());
    assert!(report(&mut db, &filter).unwrap().hourly.is_none());
}

#[test]
fn local_hour_keeps_repeated_dst_hours_distinct() {
    let root = tempfile::tempdir().unwrap();
    let db = Database::open(root.path()).unwrap();
    for (utc, local) in [
        ("2026-11-01T05:30:00Z", "2026-11-01T01:00:00-04:00"),
        ("2026-11-01T06:30:00Z", "2026-11-01T01:00:00-05:00"),
    ] {
        let instant = chrono::DateTime::parse_from_rfc3339(utc).unwrap().timestamp_millis();
        let bucket: String = db.connection.query_row(
            "SELECT local_usage_hour(?1, 'America/New_York', '2026-11-01', 1)",
            [instant],
            |row| row.get(0),
        ).unwrap();
        assert_eq!(bucket, local);
    }
}

#[test]
fn device_snapshots_share_a_reporting_day_across_ledger_timezones() {
    let instant = chrono::DateTime::parse_from_rfc3339("2026-11-22T16:30:00Z")
        .unwrap()
        .timestamp_millis();
    for (timezone, archived_day) in [
        ("America/Los_Angeles", "2026-11-22"),
        ("Asia/Shanghai", "2026-11-23"),
    ] {
        let root = tempfile::tempdir().unwrap();
        let mut db = Database::open(root.path()).unwrap();
        for (key, source, day, granularity, tokens) in [
            ("request", "local", archived_day, "event", 50),
            ("import", "tokens-ci", "2026-11-22", "day", 70),
            ("approximate", "local", "2026-11-21", "sourceRecord", 30),
        ] {
            let client = if source == "local" { "codex" } else { "claude" };
            let row: UsageRecord = serde_json::from_value(json!({
                "key":key, "client":client,
                "provider":"openai", "model":"model", "date":day,
                "sessionId":"agent", "timezone":timezone, "timestampMs":instant,
                "tokens":{"input":tokens,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0},
                "metadata":{"granularity":granularity}
            })).unwrap();
            put_record(&db.connection, source, "", &row).unwrap();
            db.connection.execute(
                "INSERT INTO coverage_choices VALUES (?1, ?2, ?3, '')",
                rusqlite::params![day, client, source],
            ).unwrap();
        }
        db.connection.execute(
            "INSERT INTO codex_activity_threads(id,parent_id,depth,name,provider,started_ms,date)
             VALUES ('agent','parent',1,NULL,'openai',?1,?2)",
            rusqlite::params![instant, archived_day],
        ).unwrap();
        let original = report(&mut db, &Filter::default()).unwrap();
        let snapshot = tokenory::device_snapshot::export(&mut db, timezone).unwrap();
        assert_eq!(snapshot.timezone, "Asia/Shanghai");
        let event = snapshot.buckets.iter().find(|row| row.summary.tokens == 50).unwrap();
        assert_eq!((event.date.as_str(), event.hour), ("2026-11-23", Some(0)));
        assert!(event.is_subagent);
        let imported = snapshot.buckets.iter().find(|row| row.source == "tokens-ci").unwrap();
        assert_eq!((imported.date.as_str(), imported.hour), ("2026-11-22", None));
        let unallocated = snapshot.buckets.iter().find(|row| row.summary.tokens == 30).unwrap();
        assert_eq!((unallocated.date.as_str(), unallocated.hour), ("2026-11-21", None));
        assert!(snapshot.subagent_starts.iter().any(|row| {
            row.date == "2026-11-23" && row.model.as_deref() == Some("model")
                && row.nearest_after.as_deref() == Some("2026-11-23")
        }));
        assert_eq!(report(&mut db, &Filter::default()).unwrap().daily.iter().map(|row| &row.key).collect::<Vec<_>>(),
                   original.daily.iter().map(|row| &row.key).collect::<Vec<_>>());
    }
}

#[test]
fn snapshot_merges_two_archive_days_into_one_beijing_bucket_and_retries() {
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let instant = chrono::DateTime::parse_from_rfc3339("2026-11-22T16:30:00Z").unwrap().timestamp_millis();
    for (date, zone, tokens, cost, requests) in [
        ("2026-11-22", "America/Los_Angeles", 50, Some(0.25), Some(2)),
        ("2026-11-23", "Asia/Shanghai", 20, None, None),
    ] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key": date, "client":"codex","provider":"openai","model":"m","date":date,
            "timezone":zone,"timestampMs":instant,"requests":requests,"estimatedCostUsd":cost,
            "metadata":{"partialDay": requests.is_none(),"inferenceSpeed":{"speed":"fast","source":"reported"}},
            "tokens":{"input":tokens,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0}
        })).unwrap();
        put_record(&db.connection, "local", "", &row).unwrap();
        db.connection.execute("INSERT INTO coverage_choices VALUES (?1,'codex','local','')", [date]).unwrap();
    }
    // A failed export must not leave its scratch tables behind on the shared connection.
    db.connection.execute_batch("CREATE TEMP TABLE snapshot_parts(dummy)").unwrap();
    assert!(tokenory::device_snapshot::export(&mut db, "Asia/Shanghai").is_err());
    db.connection.execute_batch("DROP TABLE temp.snapshot_parts").unwrap();
    for _ in 0..2 {
        let snapshot = tokenory::device_snapshot::export(&mut db, "Asia/Shanghai").unwrap();
        assert_eq!(snapshot.buckets.len(), 1);
        let bucket = &snapshot.buckets[0];
        assert_eq!((bucket.date.as_str(), bucket.hour), ("2026-11-23", Some(0)));
        let s = &bucket.summary;
        assert_eq!((s.record_count, s.active_days, s.partial_days), (2, 1, 1));
        assert_eq!((s.tokens, s.fast_tokens, s.unpriced_tokens), (70, Some(70), 20));
        assert_eq!(s.known_estimated_cost_usd, Some(0.25));
        assert_eq!(s.requests, None);
        let sample = s.request_sample.as_ref().unwrap();
        assert_eq!((sample.records, sample.tokens, sample.requests, sample.estimated_cost_usd), (1, 50, 2, Some(0.25)));
    }
}

#[test]
fn snapshot_refreshes_only_affected_archive_dates_and_retries_failures() {
    use tokenory::device_snapshot::export;
    let root = tempfile::tempdir().unwrap();
    let mut db = Database::open(root.path()).unwrap();
    let zone = "Asia/Shanghai";
    let backup = root.path().join("empty.sqlite3");
    db.backup(&backup).unwrap();
    for (date, tokens) in [("2026-11-22", 50), ("2026-11-23", 20)] {
        let row: UsageRecord = serde_json::from_value(json!({
            "key":date,"client":"codex","provider":"openai","model":"m","date":date,
            "timezone":zone,"sessionId":"alias","requests":1,
            "tokens":{"input":tokens,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0}
        })).unwrap();
        put_record(&db.connection, "local", "", &row).unwrap();
        db.connection.execute("INSERT INTO coverage_choices VALUES (?1,'codex','local','')", [date]).unwrap();
    }
    let initial = export(&mut db, zone).unwrap();
    assert_eq!(initial.buckets.len(), 2);
    assert!(!initial.buckets[0].is_subagent);
    db.connection.execute_batch(
        "CREATE TEMP TRIGGER untouched BEFORE DELETE ON snapshot_parts
         WHEN OLD.archive_date='2026-11-23' BEGIN SELECT RAISE(ABORT,'unnecessary rebuild'); END;
         UPDATE usage_records SET estimated_cost=1.25 WHERE date='2026-11-22';
         UPDATE usage_records SET estimated_cost=0.25 WHERE date='2026-11-22';
         CREATE TEMP TRIGGER fail BEFORE INSERT ON snapshot_parts BEGIN SELECT RAISE(ABORT,'retry'); END;"
    ).unwrap();
    assert!(export(&mut db, zone).is_err());
    db.connection.execute_batch("DROP TRIGGER temp.fail").unwrap();
    let updated = export(&mut db, zone).unwrap();
    assert_eq!(updated.buckets[0].summary.known_estimated_cost_usd, Some(0.25));
    db.connection.execute_batch(
        "DELETE FROM coverage_choices WHERE date='2026-11-22';"
    ).unwrap();
    let remaining = export(&mut db, zone).unwrap();
    assert_eq!(remaining.buckets.len(), 1);
    assert_eq!(remaining.buckets[0].summary.tokens, 20);
    db.connection.execute_batch(
        "DROP TRIGGER temp.untouched;
         INSERT INTO codex_activity_threads VALUES ('child','root',1,NULL,'openai',1795392000000,'2026-11-23');
         INSERT INTO codex_activity_aliases VALUES ('alias','child');"
    ).unwrap();
    let reclassified = export(&mut db, zone).unwrap();
    assert!(reclassified.buckets[0].is_subagent);
    assert!(reclassified.subagent_starts.iter().any(|s| s.model.as_deref() == Some("m")));
    db.connection.execute("DELETE FROM codex_activity_aliases", []).unwrap();
    assert!(!export(&mut db, zone).unwrap().buckets[0].is_subagent);
    db.restore(&backup).unwrap();
    assert!(export(&mut db, zone).unwrap().buckets.is_empty());
}

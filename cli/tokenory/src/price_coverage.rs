// [INPUT]: 读取价格快照、上游价格缓存和未计价记录。
// [OUTPUT]: 提供首次计价候选、Muse 等模型系列的原厂参考归属、OpenClaw 请求时间核验和新增模型的快照扩展。
// [POS]: 按工具、待补价用量、快照和上游文件状态复用未命中的结果。连接价格刷新与账本；已有金额只由显式重估修改。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    db::Database,
    pricing::{self, PriceSnapshot},
    usage::UsageRecord,
};
use anyhow::Result;
use rusqlite::Connection;
use tokens_core::pricing::{PricingCacheStamp, PricingService};

pub(crate) fn pending_assignments(
    connection: &Connection,
    id: &str,
    snapshot: &PriceSnapshot,
) -> Result<Vec<(String, String, UsageRecord)>> {
    let mut stmt = connection
        .prepare("SELECT source,batch_id,body FROM usage_records WHERE estimated_cost IS NULL")?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
        ))
    })?;
    let mut changes = Vec::new();
    for row in rows {
        let (source, batch, body) = row?;
        let mut record: UsageRecord = serde_json::from_str(&body)?;
        pricing::assign(&source, &mut record, id, snapshot);
        if record.estimated_cost_usd.is_some() {
            changes.push((source, batch, record));
        }
    }
    Ok(changes)
}

/// OpenClaw saves a message's own time in its event key. A fallback file
/// mtime or SQLite row time is only stored in timestampMs, not in that key.
pub(crate) fn request_timestamp(source: &str, record: &UsageRecord) -> Option<i64> {
    let time = record.timestamp_ms?;
    match record.metadata["granularity"].as_str() {
        Some("day") => return None,
        Some("sourceRecord") => (),
        _ => return Some(time),
    }
    if source != "local" || record.client != "openclaw" || time <= 0 {
        return None;
    }
    let key = record.key.strip_prefix("snapshot:")?;
    let (client, _, (kind, event)): (&str, serde::de::IgnoredAny, (&str, &str)) =
        serde_json::from_str(key).ok()?;
    if client != "openclaw" || kind != "event" {
        return None;
    }
    let mut parts = event.strip_prefix("openclaw:")?.rsplitn(4, ':');
    let output = parts.next()?.parse::<i64>().ok()?;
    let input = parts.next()?.parse::<i64>().ok()?;
    let timestamp = parts.next()?.parse::<i64>().ok()?;
    let identity = parts.next()?;
    (!identity.is_empty() && timestamp == time && input == record.tokens.input
        && output == record.tokens.output).then_some(time)
}

// 已接受的价格快照继续生效，新增模型按需查找上游缓存。
pub fn extend_from_service(db: &mut Database, service: &PricingService) -> Result<bool> {
    let pending = pricing::model_usage(db, true)?;
    let Some((_, current)) = pricing::active_snapshot(&db.connection)? else {
        return Ok(false);
    };
    extend(db, current, &pending, || service)
}

#[derive(Default)]
pub(crate) struct CacheCoverage {
    // Keep only small grouped inputs. The upstream price index lives for
    // one extension, and failed reads or transactions do not suppress retries.
    miss: Option<(String, Vec<pricing::ModelUsage>, PricingCacheStamp)>,
}

impl CacheCoverage {
    pub(crate) fn extend(&mut self, db: &mut Database) -> Result<bool> {
        self.check(db, PricingCacheStamp::load)
    }

    fn check(
        &mut self,
        db: &mut Database,
        load: impl Fn(&PricingCacheStamp) -> (Option<PricingService>, bool),
    ) -> Result<bool> {
        let pending = pricing::model_usage(db, true)?;
        if pending.is_empty() {
            self.miss = None;
            return Ok(false);
        }
        let Some(id) = pricing::active_snapshot_id(&db.connection)? else {
            return Ok(false);
        };
        let stamp = PricingCacheStamp::current().ok();
        if self.miss.as_ref().is_some_and(|(prior, rows, files)| {
            *prior == id && *rows == pending && Some(files) == stamp.as_ref()
        }) {
            return Ok(false);
        }
        self.miss = None;
        let current = pricing::load_snapshot(&db.connection, &id)?;
        let service = std::cell::OnceCell::new();
        let load = || match &stamp {
            Some(files) => {
                let (service, stable) = load(files);
                (service.unwrap_or_else(|| PricingService::new(Default::default(), Default::default())), stable)
            }
            None => (pricing::cached_service(), false),
        };
        let changed = extend(db, current, &pending, || &service.get_or_init(load).0)?;
        if !changed && service.get().is_none_or(|(_, stable)| *stable) {
            self.miss = stamp.map(|files| (id, pending, files));
        }
        Ok(changed)
    }
}

fn extend<'s>(
    db: &mut Database,
    mut current: PriceSnapshot,
    pending: &[pricing::ModelUsage],
    service: impl Fn() -> &'s PricingService,
) -> Result<bool> {
    let candidate = pricing::additions(db, &current, pending, service)?;
    let additions: Vec<_> = candidate
        .entries
        .into_iter()
        .filter(|entry| {
            !current
                .entries
                .iter()
                .any(|old| old.provider == entry.provider && old.model == entry.model)
        })
        .collect();
    if additions.is_empty() {
        return Ok(false);
    }
    // Copy only rules referenced by these new aliases. Preserve all previous rules for
    // existing entries until the next complete refresh.
    for entry in &additions {
        if let Some(rule) = candidate.context_tiers.get(&entry.source).and_then(|m| m.get(&entry.matched_key)) {
            current.context_tiers.entry(entry.source.clone()).or_default()
                .entry(entry.matched_key.clone()).or_insert_with(|| rule.clone());
        }
    }
    current.entries.extend(additions);
    current.created_at = chrono::Utc::now().to_rfc3339();
    pricing::save_snapshot(db, current)?;
    Ok(true)
}

// 此表只选择参考价厂商，不改写账本的提供方身份。
// 路由标签和任意自定义模型不满足明确的模型家族前缀。
pub(crate) fn reference_provider(model: &str) -> Option<&'static str> {
    let model = model.to_ascii_lowercase();
    [
        ("claude-", "anthropic"),
        ("gpt-", "openai"),
        ("o1-", "openai"),
        ("o3-", "openai"),
        ("o4-", "openai"),
        ("gemini-", "google"),
        ("deepseek-", "deepseek"),
        ("kimi-", "moonshotai"),
        ("mimo-", "xiaomi"),
        ("glm-", "zai"),
        ("grok-", "xai"),
        ("muse-", "meta"),
        ("minimax-", "minimax"),
        ("mistral-", "mistralai"),
        ("devstral-", "mistralai"),
        ("swe-2", "devin"),
        ("composer-", "cursor"),
    ]
    .into_iter()
    .find_map(|(prefix, provider)| model.starts_with(prefix).then_some(provider))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{db::put_record, import::{apply_import, preview_import, ApplyOptions}};
    use serde_json::json;
    use std::cell::Cell;
    use tokens_core::pricing::ModelPricing;

    fn row(client: &str, provider: &str, model: &str) -> UsageRecord {
        serde_json::from_value(json!({
            "key":client, "client":client, "provider":provider, "model":model, "date":"2026-12-09",
            "tokens":{"input":100,"output":20,"cacheRead":0,"cacheWrite":0,"reasoning":0}
        })).unwrap()
    }

    fn service() -> PricingService {
        PricingService::new([("test/new-model".into(), ModelPricing {
            input_cost_per_token: Some(2e-6),
            output_cost_per_token: Some(8e-6),
            ..Default::default()
        })].into_iter().collect(), Default::default())
    }

    #[test]
    fn cached_coverage_scopes_aliases_and_remembers_only_stable_misses() {
        let dir = tempfile::tempdir().unwrap();
        let mut db = Database::open(dir.path()).unwrap();
        pricing::initialize(&mut db).unwrap();
        let (id, mut snapshot) = pricing::active_snapshot(&db.connection).unwrap().unwrap();
        let mut cache = CacheCoverage::default();
        let model = "claude-opus-5-5-high";
        let mut alias = row("antigravity", "anthropic", model);
        pricing::assign("local", &mut alias, &id, &snapshot);
        assert!(alias.estimated_cost_usd.is_some());
        put_record(&db.connection, "local", "", &alias).unwrap();
        let loads = Cell::new(0);
        let check = |cache: &mut CacheCoverage, db: &mut Database| {
            assert!(!cache.check(db, |_| {
                loads.set(loads.get() + 1);
                (None, true)
            }).unwrap());
        };
        for _ in 0..3 {
            check(&mut cache, &mut db);
        }
        assert_eq!(loads.get(), 0);

        // An unpriceable alias (e.g. conflicting attribution) still cannot
        // use a generic upstream rate, but other tools can.
        alias.metadata = json!({"modelAttributionConflicted":true});
        pricing::assign("local", &mut alias, &id, &snapshot);
        assert!(alias.estimated_cost_usd.is_none());
        put_record(&db.connection, "local", "", &alias).unwrap();
        check(&mut cache, &mut db);
        assert_eq!(loads.get(), 0);
        put_record(&db.connection, "local", "", &row("codex", "anthropic", model)).unwrap();
        for _ in 0..3 {
            check(&mut cache, &mut db);
        }
        assert_eq!(loads.get(), 1);
        snapshot.created_at = "2026-12-09T16:00:00Z".into();
        pricing::save_snapshot(&mut db, snapshot).unwrap();
        check(&mut cache, &mut db);
        assert_eq!(loads.get(), 2);
    }

    #[test]
    fn imports_invalidate_misses_and_failed_reads_and_writes_retry() {
        let dir = tempfile::tempdir().unwrap();
        let mut db = Database::open(dir.path()).unwrap();
        pricing::initialize(&mut db).unwrap();
        let mut cache = CacheCoverage::default();
        put_record(&db.connection, "local", "", &row("codex", "local", "local-model")).unwrap();
        assert!(!cache.check(&mut db, |_| (None, true)).unwrap());
        assert!(!cache.check(&mut db, |_| panic!("unchanged miss reloaded")).unwrap());

        let data = json!([{
            "date":"2026-12-09", "app_type":"claude", "provider_id":"test", "model":"new-model",
            "request_count":1, "input_tokens":100, "output_tokens":20, "cache_read_tokens":0,
            "cache_creation_tokens":0, "total_cost_usd":"0.25", "input_token_semantics":2
        }]);
        let preview = preview_import(&mut db, "cc-switch", data.to_string().as_bytes(), Some("Asia/Shanghai".into())).unwrap();
        apply_import(&mut db, &preview.id, &ApplyOptions::default()).unwrap();
        assert!(!cache.check(&mut db, |_| (None, false)).unwrap());
        db.connection.execute_batch(
            "CREATE TEMP TRIGGER fail_price BEFORE INSERT ON price_snapshots
             BEGIN SELECT raise(ABORT,'price write failed'); END;"
        ).unwrap();
        assert!(cache.check(&mut db, |_| (Some(service()), true)).unwrap_err()
            .to_string().contains("price write failed"));
        db.connection.execute_batch("DROP TRIGGER fail_price").unwrap();
        assert!(cache.check(&mut db, |_| (Some(service()), true)).unwrap());
        let cost: f64 = db.connection.query_row(
            "SELECT estimated_cost FROM usage_records WHERE source='cc-switch'", [], |r| r.get(0)
        ).unwrap();
        assert!((cost - 0.00036).abs() < 1e-12);
        // A complete refresh must still include models whose rows are now all priced.
        let full = pricing::snapshot_from_service(&db, &service()).unwrap();
        assert!(full.entries.iter().any(|e| e.provider == "test" && e.model == "new-model"));
    }
}

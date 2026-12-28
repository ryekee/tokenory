// [INPUT]: 读取价格快照、上游价格缓存和未计价记录。
// [OUTPUT]: 提供首次计价候选、Muse 等模型系列的原厂参考归属、OpenClaw 请求时间核验和新增模型的快照扩展。
// [POS]: 按需补充上游目录。连接价格刷新与账本；已有金额只由显式重估修改。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    db::Database,
    pricing::{self, PriceSnapshot},
    usage::UsageRecord,
};
use anyhow::Result;
use rusqlite::Connection;
use tokens_core::pricing::PricingService;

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
    extend(db, Some(service))
}

pub(crate) fn extend_from_cache(db: &mut Database) -> Result<bool> {
    extend(db, None)
}

fn extend(db: &mut Database, service: Option<&PricingService>) -> Result<bool> {
    let Some((_, mut current)) = pricing::active_snapshot(&db.connection)? else {
        return Ok(false);
    };
    let candidate = pricing::additions(db, &current, service)?;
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

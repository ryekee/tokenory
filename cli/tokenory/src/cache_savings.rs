// [INPUT]: Archived usage records and their immutable price snapshots.
// [OUTPUT]: Historical net cache savings, published atomically at one ledger revision.
// [POS]: Resumable background projection. The worker yields to IPC between bounded batches.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    db::advance_revision,
    pricing::{estimate, PriceSnapshot},
    usage::UsageRecord,
};
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::{hash_map::Entry, HashMap};

const MARKER: &str = "cacheSavingsV1";
const BATCH: usize = 128;

pub(crate) fn install(c: &Connection) -> Result<()> {
    if c.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='cache_savings_history')",
        [],
        |r| r.get::<_, bool>(0),
    )? {
        return Ok(());
    }
    // Existing clients can still write this ledger. Discard a historical projection if
    // its source row changes. Newly priced records carry their estimate in the body.
    c.execute_batch("BEGIN IMMEDIATE;
        CREATE TABLE IF NOT EXISTS cache_savings_history (
          source TEXT NOT NULL, batch_id TEXT NOT NULL, item_key TEXT NOT NULL, usd REAL NOT NULL,
          PRIMARY KEY(source,batch_id,item_key)
        ) WITHOUT ROWID;
        CREATE TRIGGER IF NOT EXISTS remove_cache_savings_after_delete AFTER DELETE ON usage_records BEGIN
          DELETE FROM cache_savings_history WHERE source=OLD.source AND batch_id=OLD.batch_id AND item_key=OLD.item_key;
        END;
        CREATE TRIGGER IF NOT EXISTS remove_cache_savings_after_update AFTER UPDATE ON usage_records BEGIN
          DELETE FROM cache_savings_history WHERE source=OLD.source AND batch_id=OLD.batch_id AND item_key=OLD.item_key;
        END;
        DROP VIEW effective_usage;
        CREATE VIEW effective_usage AS
          SELECT r.*, coalesce(json_extract(r.body,'$.cacheSavingsUsd'),
                 CASE WHEN (r.cache_read>0 OR r.cache_write>0)
                        AND (SELECT value FROM app_state WHERE key='cacheSavingsV1')='done'
                      THEN (SELECT usd FROM cache_savings_history h
                            WHERE h.source=r.source AND h.batch_id=r.batch_id AND h.item_key=r.item_key)
                 END) AS cache_savings_usd
          FROM usage_records r JOIN coverage_choices c
          ON r.date=c.date AND r.client=c.client AND r.source=c.source AND r.batch_id=c.batch_id;
        COMMIT;")?;
    Ok(())
}

#[derive(Default)]
pub struct Backfill {
    snapshots: HashMap<String, Option<PriceSnapshot>>,
}

impl Backfill {
    fn archived_amount(
        &mut self,
        connection: &Connection,
        source: &str,
        record: &UsageRecord,
    ) -> Result<Option<f64>> {
        let Some(id) = &record.price_snapshot_id else {
            return Ok(None);
        };
        let snapshot = match self.snapshots.entry(id.clone()) {
            Entry::Occupied(entry) => entry.into_mut(),
            Entry::Vacant(entry) => entry.insert(crate::pricing::find_snapshot(connection, id)?),
        };
        Ok(snapshot
            .as_ref()
            .and_then(|p| estimate(source, record, p).cache_savings_usd))
    }

    /// A saved preview can predate the savings field and outlive the initial backfill.
    /// Preserve its booked quote and the same atomic visibility as other historical rows.
    pub(crate) fn put_preview_record(
        &mut self,
        connection: &Connection,
        source: &str,
        batch: &str,
        record: &UsageRecord,
    ) -> Result<bool> {
        let changed = crate::db::put_record(connection, source, batch, record)?;
        if changed
            && record.cache_savings_usd.is_none()
            && record.estimated_cost_usd.is_some()
            && (record.tokens.cache_read > 0 || record.tokens.cache_write > 0)
        {
            if let Some(amount) = self.archived_amount(connection, source, record)? {
                connection
                    .prepare_cached(
                        "INSERT OR REPLACE INTO cache_savings_history VALUES (?1,?2,?3,?4)",
                    )?
                    .execute(params![source, batch, record.key, amount])?;
            }
        }
        Ok(changed)
    }

    /// Checkpoint each batch, but expose historical results only on completion.
    /// Until then the report contains the independently priced new records.
    pub fn step(&mut self, connection: &mut Connection) -> Result<bool> {
        let tx = connection.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let state: Option<String> = tx
            .query_row("SELECT value FROM app_state WHERE key=?1", [MARKER], |r| {
                r.get(0)
            })
            .optional()?;
        if state.as_deref() == Some("done") {
            return Ok(true);
        }
        let mut cursor = state.map(|s| s.parse::<i64>()).transpose()?.unwrap_or(0);
        let mut count = 0;
        {
            let mut stmt = tx.prepare(
                "SELECT rowid,source,batch_id,item_key,
                        CASE WHEN (cache_read>0 OR cache_write>0) AND estimated_cost IS NOT NULL
                             AND json_extract(body,'$.cacheSavingsUsd') IS NULL THEN body END
                 FROM usage_records WHERE rowid>?1 ORDER BY rowid LIMIT ?2",
            )?;
            let mut insert =
                tx.prepare("INSERT OR REPLACE INTO cache_savings_history VALUES (?1,?2,?3,?4)")?;
            let mut rows = stmt.query(params![cursor, BATCH])?;
            while let Some(row) = rows.next()? {
                count += 1;
                cursor = row.get(0)?;
                let Some(body) = row.get::<_, Option<String>>(4)? else {
                    continue;
                };
                let record: UsageRecord = serde_json::from_str(&body)?;
                let source = row.get_ref(1)?.as_str()?;
                if let Some(amount) = self.archived_amount(&tx, source, &record)? {
                    insert.execute(params![
                        source,
                        row.get_ref(2)?.as_str()?,
                        row.get_ref(3)?.as_str()?,
                        amount
                    ])?;
                }
            }
        }
        let done = count < BATCH;
        let checkpoint = if done {
            "done".to_owned()
        } else {
            cursor.to_string()
        };
        tx.execute("INSERT INTO app_state VALUES (?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                   params![MARKER, checkpoint])?;
        if done
            && tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM cache_savings_history)",
                [],
                |r| r.get::<_, bool>(0),
            )?
        {
            advance_revision(&tx)?;
        }
        tx.commit()?;
        Ok(done)
    }
}

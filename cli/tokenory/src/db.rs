// [INPUT]: Ledger records, turn and subagent activity evidence, and SQLite backups.
// [OUTPUT]: Migrated analytics schema, local hour conversion, monotonic revisions and cache invalidation across restore, bounded transient storage and indexes for pending prices and tool-scoped conversations.
// [POS]: SQLite persistence and backup boundary.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::usage::UsageRecord;
use anyhow::{ensure, Context, Result};
use rusqlite::{params, Connection};
use std::{
    path::{Path, PathBuf},
    time::Duration,
};

pub struct Database {
    pub(crate) conversations: crate::conversations::Activity,
    pub(crate) overview_rollup: Option<(i64, &'static str)>,
    pub(crate) daily_insights: Option<crate::queries::DailyInsightCache>,
    pub(crate) persisted_records: Option<crate::collector::PersistedRecordCache>,
    pub connection: Connection,
    pub directory: PathBuf,
}
impl Database {
    pub fn open(directory: &Path) -> Result<Self> {
        std::fs::create_dir_all(directory)?;
        let connection = Connection::open(directory.join("tokenory.sqlite3"))?;
        connection.busy_timeout(Duration::from_secs(5))?;
        connection.execute_batch("PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL;")?;
        crate::queries::register_local_hour(&connection)?;
        let version: i64 = connection.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        ensure!(
            version <= 7,
            "database was created by a newer Tokenory version"
        );
        if version == 0 {
            connection.execute_batch(include_str!("../migrations/001_initial.sql"))?;
        }
        if version < 2 {
            connection.execute_batch(include_str!("../migrations/002_pricing.sql"))?;
        }
        let mut db = Self {
            conversations: Default::default(),
            daily_insights: None,
            overview_rollup: None,
            persisted_records: None,
            connection,
            directory: directory.to_owned(),
        };
        if (1..7).contains(&version) {
            db.backup_before("schema-7")?;
        }
        if version < 3 {
            db.migrate_local_keys()?;
        }
        if version < 4 {
            db.connection
                .execute_batch(include_str!("../migrations/004_codex_turns.sql"))?;
        }
        if version < 5 {
            db.connection
                .execute_batch(include_str!("../migrations/005_turn_clients.sql"))?;
        }
        if version < 6 {
            db.connection
                .execute_batch(include_str!("../migrations/006_codex_subagents.sql"))?;
        }
        if version < 7 {
            db.connection
                .execute_batch(include_str!("../migrations/007_antigravity_subagents.sql"))?;
        }
        index_tool_usage(&db.connection)?;
        crate::cache_savings::install(&db.connection)?;
        next_preview_id(&db.connection)?;
        prune_previews(&db.connection)?;
        db.prune_automatic_backups()?;
        Ok(db)
    }
    fn migrate_local_keys(&mut self) -> Result<()> {
        let tx = self.connection.transaction()?;
        let rows = {
            let mut stmt = tx.prepare("SELECT body FROM usage_records WHERE source='local' AND batch_id='' ORDER BY rowid")?;
            let rows = stmt
                .query_map([], |r| r.get::<_, String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            rows
        };
        let mut merged = std::collections::BTreeMap::<String, UsageRecord>::new();
        for body in rows {
            let mut record: UsageRecord = serde_json::from_str(&body)?;
            let prefix = format!("{}:{}:", record.client, record.provider);
            let Some(identity) = record.key.strip_prefix(&prefix) else {
                continue;
            };
            let key = format!("{}:{identity}", record.client);
            tx.execute(
                "DELETE FROM usage_records WHERE source='local' AND batch_id='' AND item_key=?1",
                [&record.key],
            )?;
            record.key = key.clone();
            // Later rows contain the corrected provider; preserve the first
            // observation's date, just as a normal streaming update does.
            if let Some(first) = merged.get(&key) {
                record.date = first.date.clone();
                record.timezone = first.timezone.clone();
            }
            merged.insert(key, record);
        }
        for record in merged.values() {
            put_record(&tx, "local", "", record)?;
        }
        if !merged.is_empty() {
            advance_revision(&tx)?;
        }
        tx.execute_batch("PRAGMA user_version=3;")?;
        tx.commit()?;
        Ok(())
    }
    pub fn backup(&self, destination: &Path) -> Result<()> {
        ensure!(!destination.exists(), "backup destination already exists");
        if let Some(parent) = destination.parent() {
            std::fs::create_dir_all(parent)?;
        }
        self.connection
            .backup(rusqlite::DatabaseName::Main, destination, None)
            .context("create consistent SQLite backup")?;
        Ok(())
    }
    pub fn restore(&mut self, source_path: &Path) -> Result<()> {
        let source =
            Connection::open_with_flags(source_path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
                .context("open backup")?;
        source.execute_batch("BEGIN;")?;
        let integrity: String = source.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
        ensure!(integrity == "ok", "backup integrity check failed");
        let version: i64 = source.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        ensure!(
            (1..=7).contains(&version),
            "unsupported backup schema version"
        );
        {
            let mut statement = source.prepare("SELECT body,tokens FROM usage_records")?;
            for row in
                statement.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?
            {
                let (body, total) = row?;
                let record: UsageRecord = serde_json::from_str(&body)?;
                record.validate()?;
                ensure!(
                    record.tokens.checked_total()? == total,
                    "backup token totals do not match record bodies"
                );
            }
            source.query_row("SELECT count(*) FROM effective_usage", [], |r| {
                r.get::<_, i64>(0)
            })?;
        }
        if version >= 4 {
            let mut statement = source.prepare("SELECT body FROM codex_turns")?;
            for row in statement.query_map([], |r| r.get::<_, String>(0))? {
                let turn: crate::codex_turns::CodexTurn = serde_json::from_str(&row?)?;
                turn.validate()?;
            }
        }
        if version >= 6 {
            crate::codex_subagents::validate_backup(&source)?;
        }
        if version >= 7 {
            crate::antigravity_subagents::validate_backup(&source)?;
        }
        let restored_revision = revision(&self.connection)?
            .max(revision(&source)?)
            .checked_add(1)
            .context("ledger revision cannot advance after restore")?;
        self.backup_before("restore")?;
        crate::usage_changes::reset(&self.connection)?;
        self.overview_rollup = None;
        self.daily_insights = None;
        // Keep the validated source read transaction open while copying it.
        // SQLite applies the replacement as one destination transaction.
        {
            let backup = rusqlite::backup::Backup::new(&source, &mut self.connection)?;
            backup.run_to_completion(100, Duration::from_millis(5), None)?;
        }
        source.execute_batch("COMMIT;")?;
        if version == 1 {
            self.connection
                .execute_batch(include_str!("../migrations/002_pricing.sql"))?;
        }
        if version < 3 {
            self.migrate_local_keys()?;
        }
        if version < 4 {
            self.connection
                .execute_batch(include_str!("../migrations/004_codex_turns.sql"))?;
        }
        if version < 5 {
            self.connection
                .execute_batch(include_str!("../migrations/005_turn_clients.sql"))?;
        }
        if version < 6 {
            self.connection
                .execute_batch(include_str!("../migrations/006_codex_subagents.sql"))?;
        }
        if version < 7 {
            self.connection
                .execute_batch(include_str!("../migrations/007_antigravity_subagents.sql"))?;
        }
        index_tool_usage(&self.connection)?;
        crate::cache_savings::install(&self.connection)?;
        next_preview_id(&self.connection)?;
        prune_previews(&self.connection)?;
        self.connection.execute(
            "UPDATE meta SET value=?1 WHERE key='revision'",
            [restored_revision],
        )?;
        self.persisted_records = None;
        self.conversations = Default::default();
        Ok(())
    }
    pub fn backup_before(&self, action: &str) -> Result<PathBuf> {
        let target = self.directory.join("backups").join(format!(
            "{}-{action}.sqlite3",
            chrono::Utc::now().format("%Y%m%dT%H%M%S%.9f")
        ));
        self.backup(&target)?;
        self.prune_automatic_backups()?;
        Ok(target)
    }
    /// Only exact app-generated names qualify; user-named backups remain untouched.
    pub fn prune_automatic_backups(&self) -> Result<()> {
        let folder = self.directory.join("backups");
        if !folder.exists() {
            return Ok(());
        }
        let mut backups = Vec::new();
        for entry in std::fs::read_dir(folder)? {
            let entry = entry?;
            if !entry.file_type()?.is_file() {
                continue;
            }
            let name = entry.file_name();
            let Some(name) = name.to_str() else {
                continue;
            };
            let Some(stem) = name.strip_suffix(".sqlite3") else {
                continue;
            };
            let Some((timestamp, action)) = stem.split_once('-') else {
                continue;
            };
            if timestamp.len() != 25
                || chrono::NaiveDateTime::parse_from_str(timestamp, "%Y%m%dT%H%M%S%.9f").is_err()
            {
                continue;
            }
            if !matches!(
                action,
                "import"
                    | "reprice"
                    | "price-coverage"
                    | "restore"
                    | "storage-maintenance"
                    | "schema-3"
                    | "schema-4"
                    | "schema-5"
                    | "schema-6"
                    | "schema-7"
            ) {
                continue;
            }
            backups.push(entry.path());
        }
        backups.sort();
        let remove = backups.len().saturating_sub(3);
        for path in backups.into_iter().take(remove) {
            std::fs::remove_file(path)?;
        }
        Ok(())
    }
}

/// IDs must not be reused after a consumed preview is deleted.
pub fn next_preview_id(connection: &Connection) -> Result<i64> {
    Ok(connection.query_row(
        "INSERT INTO app_state(key,value) VALUES ('preview_sequence', CAST(MAX(COALESCE((SELECT MAX(id) FROM import_previews),0), COALESCE((SELECT MAX(id) FROM reprice_previews),0)) + 1 AS TEXT)) ON CONFLICT(key) DO UPDATE SET value=CAST(MAX(CAST(value AS INTEGER), COALESCE((SELECT MAX(id) FROM import_previews),0), COALESCE((SELECT MAX(id) FROM reprice_previews),0)) + 1 AS TEXT) RETURNING CAST(value AS INTEGER)",
        [], |r| r.get(0))?)
}

pub fn prune_previews(connection: &Connection) -> Result<()> {
    // Legacy previews have no creation time. They are disposable proposals, not ledger history.
    for table in ["import_previews", "reprice_previews"] {
        connection.execute(&format!("DELETE FROM {table} WHERE COALESCE(json_extract(body,'$.created_at'),0) < unixepoch()-86400 OR id NOT IN (SELECT id FROM {table} ORDER BY id DESC LIMIT 3)"), [])?;
    }
    Ok(())
}

// Subagent queries select local rows for one tool, sometimes across all dates
// to find the first observed request. The date-first index cannot serve this lookup.
// Session-snapshot reconciliation, timestamp windows, and turn windows also need
// targeted indexes so live incremental scans never full-scan historical JSON bodies.
fn index_tool_usage(connection: &Connection) -> Result<()> {
    connection.execute_batch(
        "CREATE INDEX IF NOT EXISTS usage_tool_source_date ON usage_records(client,source,date);
         CREATE INDEX IF NOT EXISTS usage_pending_price
           ON usage_records(provider,model,client) WHERE estimated_cost IS NULL;
         CREATE INDEX IF NOT EXISTS usage_local_session_snapshots
           ON usage_records(client, json_extract(body, '$.sessionId'))
           WHERE source = 'local' AND batch_id = ''
             AND json_extract(body, '$.metadata.collectionMode') = 'sessionSnapshot';
         CREATE INDEX IF NOT EXISTS usage_timestamp_ms
           ON usage_records(json_extract(body, '$.timestampMs'))
           WHERE json_extract(body, '$.timestampMs') IS NOT NULL;
         CREATE INDEX IF NOT EXISTS usage_day_fallback
           ON usage_records(date)
           WHERE json_extract(body, '$.timestampMs') IS NULL
              OR json_extract(body, '$.metadata.granularity') = 'day';
         CREATE INDEX IF NOT EXISTS usage_codex_session
           ON usage_records(json_extract(body, '$.sessionId'),json_extract(body, '$.metadata.codexTurnId'),
                date,coalesce(json_extract(body,'$.metadata.codexReportedMs'),json_extract(body,'$.timestampMs'),0),
                batch_id,model,provider)
           WHERE client='codex' AND source='local';
         CREATE INDEX IF NOT EXISTS usage_other_session
           ON usage_records(client,json_extract(body,'$.sessionId'),date,json_extract(body,'$.timestampMs'),
                batch_id,model,provider,json_extract(body,'$.metadata.claudeSubagent.id'))
           WHERE source='local' AND client!='codex';
         CREATE INDEX IF NOT EXISTS other_turn_session
           ON codex_turns(client,json_extract(body,'$.sessionId'),json_extract(body,'$.startMs'))
           WHERE client!='codex';
         CREATE INDEX IF NOT EXISTS codex_thread_alias ON codex_activity_aliases(thread_id);
         CREATE INDEX IF NOT EXISTS codex_turns_start_ms
           ON codex_turns(json_extract(body, '$.startMs'));",
    )?;
    Ok(())
}

pub fn revision(connection: &Connection) -> Result<i64> {
    Ok(
        connection.query_row("SELECT value FROM meta WHERE key='revision'", [], |r| {
            r.get(0)
        })?,
    )
}
pub fn advance_revision(connection: &Connection) -> Result<i64> {
    connection.execute("UPDATE meta SET value=value+1 WHERE key='revision'", [])?;
    revision(connection)
}
pub fn put_record(
    connection: &Connection,
    source: &str,
    batch: &str,
    r: &UsageRecord,
) -> Result<bool> {
    let body = serde_json::to_string(r)?;
    let changed = connection.execute(
        "INSERT INTO usage_records(source,batch_id,item_key,date,client,provider,model,input,output,cache_read,cache_write,reasoning,tokens,estimated_cost,source_cost,requests,body)
         VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17)
         ON CONFLICT(source,batch_id,item_key) DO UPDATE SET date=excluded.date,client=excluded.client,provider=excluded.provider,model=excluded.model,input=excluded.input,output=excluded.output,cache_read=excluded.cache_read,cache_write=excluded.cache_write,reasoning=excluded.reasoning,tokens=excluded.tokens,estimated_cost=excluded.estimated_cost,source_cost=excluded.source_cost,requests=excluded.requests,body=excluded.body
         WHERE usage_records.body != excluded.body",
        params![source,batch,r.key,r.date,r.client,r.provider,r.model,r.tokens.input,r.tokens.output,r.tokens.cache_read,r.tokens.cache_write,r.tokens.reasoning,r.tokens.checked_total()?,r.estimated_cost_usd,r.source_cost_usd,r.requests,body])?;
    Ok(changed != 0)
}

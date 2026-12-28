// [INPUT]: Stable Codex file stamps and parsed, text-free analytics.
// [OUTPUT]: Reusable per-file results backed by a private temporary database.
// [POS]: Optional worker cache. A miss or storage failure always invokes the parser.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use anyhow::Result;
use rusqlite::{params, Connection};
use serde::{de::DeserializeOwned, Serialize};
use std::{cell::OnceCell, fs, path::Path, time::UNIX_EPOCH};

#[derive(Default)]
pub(crate) struct RolloutCache {
    db: OnceCell<Option<Connection>>,
}

impl RolloutCache {
    fn open() -> rusqlite::Result<Connection> {
        // SQLite owns the unnamed temporary file and removes it on close.
        // Keep the page cache small regardless of the number of past turns.
        let db = Connection::open("")?;
        db.execute_batch(
            "PRAGMA cache_size=-256;
             PRAGMA synchronous=OFF;
             CREATE TABLE entries(path BLOB PRIMARY KEY, size INTEGER, modified INTEGER, data BLOB) WITHOUT ROWID;",
        )?;
        Ok(db)
    }

    pub(crate) fn read<T: Serialize + DeserializeOwned>(
        &mut self,
        path: &Path,
        parse: impl FnOnce() -> Result<T>,
    ) -> Result<T> {
        let before = fs::metadata(path)?;
        let modified = before.modified()?;
        let Some(stamp) = modified
            .duration_since(UNIX_EPOCH)
            .ok()
            .and_then(|age| i64::try_from(age.as_nanos()).ok())
        else {
            return parse();
        };
        let Some(db) = self.db.get_or_init(|| Self::open().ok()) else {
            return parse();
        };
        let key = path.as_os_str().as_encoded_bytes();
        if let Ok(data) = db
            .prepare_cached("SELECT data FROM entries WHERE path=?1 AND size=?2 AND modified=?3")
            .and_then(|mut stmt| {
                stmt.query_row(params![key, before.len(), stamp], |r| {
                    r.get::<_, Vec<u8>>(0)
                })
            })
        {
            if let Ok(result) = serde_json::from_slice(&data) {
                return Ok(result);
            }
        }
        let result = parse()?;
        let after = fs::metadata(path)?;
        if after.len() == before.len() && after.modified()? == modified {
            if let Ok(data) = serde_json::to_vec(&result) {
                let _ = db.prepare_cached(
                    "INSERT OR REPLACE INTO entries(path,size,modified,data) VALUES (?1,?2,?3,?4)",
                ).and_then(|mut stmt| stmt.execute(params![key, before.len(), stamp, data]));
            }
        }
        Ok(result)
    }
}

// [INPUT]: Committed changes to the effective ledger on one SQLite connection.
// [OUTPUT]: Independent archive-day refresh lists for overview and device sync.
// [POS]: TEMP triggers and their consumers commit or roll back together. No ledger writes.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};

const TABLES: &[&str] = &[
    "usage_records",
    "coverage_choices",
    "codex_activity_threads",
    "codex_activity_aliases",
    "antigravity_subagent_spawns",
];
const ACTIONS: &[&str] = &["INSERT", "UPDATE", "DELETE"];

fn install(c: &Connection) -> Result<()> {
    if c.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_temp_master WHERE name='usage_rollups')",
        [],
        |r| r.get::<_, bool>(0),
    )? {
        return Ok(());
    }
    c.execute_batch(
        "CREATE TEMP TABLE usage_rollups(
             kind TEXT PRIMARY KEY, zone TEXT, external_version INTEGER, children INTEGER, savings INTEGER
         ) WITHOUT ROWID;
         CREATE TEMP TABLE usage_dirty(kind TEXT, day TEXT, PRIMARY KEY(kind, day)) WITHOUT ROWID;"
    )?;
    for &table in TABLES {
        for &action in ACTIONS {
            let mut body = String::new();
            if matches!(table, "usage_records" | "coverage_choices") {
                // A record can move between archive days. Do not rely on OR IGNORE:
                // the enclosing statement may supply a different conflict policy.
                for row in match action {
                    "INSERT" => &["NEW"][..],
                    "DELETE" => &["OLD"][..],
                    _ => &["OLD", "NEW"][..],
                } {
                    body.push_str(&format!(
                        "INSERT INTO usage_dirty SELECT kind,{row}.date FROM usage_rollups
                         WHERE true ON CONFLICT(kind,day) DO NOTHING;"
                    ));
                }
            } else {
                // A newly resolved session can reclassify older device buckets.
                body.push_str("DELETE FROM usage_rollups WHERE kind='snapshot';");
            }
            c.execute_batch(&format!(
                "CREATE TEMP TRIGGER track_{table}_{action} AFTER {action} ON main.{table}
                 BEGIN {body} END;"
            ))?;
        }
    }
    Ok(())
}

// The backup API replaces main without firing row triggers. Detach them before
// installing older schemas that may lack some of the observed tables.
pub(crate) fn reset(c: &Connection) -> Result<()> {
    for table in TABLES {
        for action in ACTIONS {
            c.execute_batch(&format!(
                "DROP TRIGGER IF EXISTS temp.track_{table}_{action}"
            ))?;
        }
    }
    c.execute_batch(
        "DROP TABLE IF EXISTS temp.usage_dirty;
                     DROP TABLE IF EXISTS temp.usage_rollups;",
    )?;
    Ok(())
}

pub(crate) fn overview(c: &Connection, zone: &str, children: bool) -> Result<Option<Vec<String>>> {
    take(c, "overview", zone, children)
}

pub(crate) fn snapshot(c: &Connection, zone: &str) -> Result<Option<Vec<String>>> {
    take(c, "snapshot", zone, false)
}

// None means rebuild all days. Some([]) means reuse. Always called in the
// transaction that updates the projections, so a failed query loses no changes.
fn take(c: &Connection, kind: &str, zone: &str, children: bool) -> Result<Option<Vec<String>>> {
    debug_assert!(!c.is_autocommit());
    install(c)?;
    let version: i64 = c.query_row("PRAGMA main.data_version", [], |r| r.get(0))?;
    // Historical savings stay invisible until the backfill publishes its marker.
    // Subsequent price edits update usage_records in the same transaction.
    let savings: bool = c.query_row(
        "SELECT EXISTS(SELECT 1 FROM app_state WHERE key='cacheSavingsV1' AND value='done')",
        [],
        |r| r.get(0),
    )?;
    let same = c
        .query_row(
            "SELECT zone=?2 AND external_version=?3 AND children=?4 AND savings=?5
         FROM temp.usage_rollups WHERE kind=?1",
            params![kind, zone, version, children, savings],
            |r| r.get::<_, bool>(0),
        )
        .optional()?
        .unwrap_or(false);
    let dates = if same {
        let mut stmt = c.prepare("SELECT day FROM temp.usage_dirty WHERE kind=?1 ORDER BY day")?;
        let rows = stmt.query_map([kind], |r| r.get(0))?;
        Some(rows.collect::<rusqlite::Result<Vec<String>>>()?)
    } else {
        c.execute(
            "INSERT OR REPLACE INTO temp.usage_rollups VALUES (?1,?2,?3,?4,?5)",
            params![kind, zone, version, children, savings],
        )?;
        None
    };
    if dates.as_ref().is_none_or(|days| !days.is_empty()) {
        c.execute("DELETE FROM temp.usage_dirty WHERE kind=?1", [kind])?;
    }
    Ok(dates)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::Database;

    #[test]
    fn consumers_advance_independently_and_rebuild_on_external_changes_and_publication() {
        let dir = tempfile::tempdir().unwrap();
        let mut db = Database::open(dir.path()).unwrap();
        let zone = "UTC";
        let tx = db.connection.transaction().unwrap();
        assert_eq!(overview(&tx, zone, false).unwrap(), None);
        assert_eq!(snapshot(&tx, zone).unwrap(), None);
        tx.execute_batch(
            "INSERT INTO coverage_choices VALUES ('2026-08-01','codex','local','');
             INSERT INTO coverage_choices VALUES ('2026-08-01','codex','local','')
               ON CONFLICT(date,client) DO UPDATE SET source=excluded.source;
             UPDATE coverage_choices SET date='2026-08-02';",
        )
        .unwrap();
        let days = Some(vec!["2026-08-01".to_owned(), "2026-08-02".to_owned()]);
        assert_eq!(overview(&tx, zone, false).unwrap(), days);
        assert_eq!(overview(&tx, zone, false).unwrap(), Some(vec![]));
        assert_eq!(snapshot(&tx, zone).unwrap(), days);
        tx.execute_batch("INSERT OR REPLACE INTO app_state VALUES ('cacheSavingsV1','done')")
            .unwrap();
        assert_eq!(snapshot(&tx, zone).unwrap(), None);
        assert_eq!(overview(&tx, zone, false).unwrap(), None);
        assert_eq!(snapshot(&tx, "Asia/Shanghai").unwrap(), None);
        tx.commit().unwrap();
        let external = Connection::open(dir.path().join("tokenory.sqlite3")).unwrap();
        external
            .execute("DELETE FROM coverage_choices", [])
            .unwrap();
        let tx = db.connection.transaction().unwrap();
        assert_eq!(overview(&tx, zone, false).unwrap(), None);
        assert_eq!(snapshot(&tx, "Asia/Shanghai").unwrap(), None);
    }
}

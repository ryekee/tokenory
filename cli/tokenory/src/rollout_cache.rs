// [INPUT]: Stable, local source identities and text-free parsing results.
// [OUTPUT]: Temporary results for active logs and optional history for closed logs and bounded Codex verification keys.
// [POS]: Worker-local acceleration only. Failure, file rotation or an unverifiable stamp never discards parsed data.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use anyhow::Result;
use rusqlite::{params, Connection};
use serde::{de::DeserializeOwned, Serialize};
use sha2::{Digest, Sha256};
use std::{
    cell::OnceCell,
    fs,
    path::{Path, PathBuf},
    time::UNIX_EPOCH,
};

#[derive(Default)]
pub(crate) struct RolloutCache {
    temporary: OnceCell<Option<Connection>>,
    history: OnceCell<Option<Connection>>,
    location: Option<PathBuf>,
}

// A replacement or a rewrite with a restored mtime must miss the cross-launch
// cache. Never trade a failed metadata check for a guessed identity.
#[cfg(unix)]
fn stamp(meta: &fs::Metadata) -> Option<[u8; 32]> {
    use std::os::unix::fs::MetadataExt;
    let modified = meta
        .modified()
        .ok()?
        .duration_since(UNIX_EPOCH)
        .ok()?
        .as_nanos();
    let mut digest = Sha256::new();
    digest.update(meta.dev().to_le_bytes());
    digest.update(meta.ino().to_le_bytes());
    digest.update(meta.len().to_le_bytes());
    digest.update(modified.to_le_bytes());
    digest.update(meta.ctime().to_le_bytes());
    digest.update(meta.ctime_nsec().to_le_bytes());
    Some(digest.finalize().into())
}

#[cfg(not(unix))]
fn stamp(meta: &fs::Metadata) -> Option<[u8; 32]> {
    let modified = meta
        .modified()
        .ok()?
        .duration_since(UNIX_EPOCH)
        .ok()?
        .as_nanos();
    let mut digest = Sha256::new();
    digest.update(meta.len().to_le_bytes());
    digest.update(modified.to_le_bytes());
    Some(digest.finalize().into())
}

impl RolloutCache {
    pub(crate) fn enable_history(&mut self, directory: &Path, name: &str) {
        // Bump the directory version whenever an adapter changes its interpretation.
        self.location = Some(directory.join("core/cache/analytics-v1").join(name));
    }

    fn open(location: Option<&Path>) -> Result<Connection> {
        let db = if let Some(path) = location {
            let mut dir = fs::DirBuilder::new();
            #[cfg(unix)]
            std::os::unix::fs::DirBuilderExt::mode(&mut dir, 0o700);
            dir.recursive(true).create(path.parent().unwrap())?;
            let db = Connection::open(path)?;
            // Private, disposable cache. Bound growth even when old sessions
            // disappear. Never change the ledger's journal or durability settings.
            db.execute_batch("PRAGMA max_page_count=8192; PRAGMA synchronous=NORMAL;")?;
            db
        } else {
            let db = Connection::open("")?;
            db.execute_batch("PRAGMA synchronous=OFF;")?;
            db
        };
        db.execute_batch(
            "PRAGMA cache_size=-256;
             CREATE TABLE IF NOT EXISTS entries(path BLOB PRIMARY KEY, stamp BLOB NOT NULL, data BLOB NOT NULL);",
        )?;
        Ok(db)
    }

    // Regular paths are 32-byte digests. This shorter reserved key cannot
    // collide with a log. The same private history DB supplies atomic writes.
    const VERIFIED: &'static [u8] = b"codex-verified-v1";

    fn history_db(&self) -> Option<&Connection> {
        let location = self.location.as_deref()?;
        self.history.get_or_init(|| Self::open(Some(location)).ok()).as_ref()
    }

    pub(crate) fn verified_keys(&self) -> Option<Vec<u8>> {
        let (checksum, bytes): (Vec<u8>, Vec<u8>) = self.history_db()?.query_row(
            "SELECT stamp,data FROM entries WHERE path=?1 AND length(stamp)=32 AND length(data) BETWEEN 32 AND ?2",
            params![Self::VERIFIED, tokens_core::VerifiedCodexFiles::MAX_CHECKPOINT_BYTES],
            |r| Ok((r.get(0)?, r.get(1)?))
        ).ok()?;
        (bytes.len() % 32 == 0 && checksum == Sha256::digest(&bytes)[..]).then_some(bytes)
    }

    pub(crate) fn save_verified_keys(&self, data: &[u8]) {
        if let Some(db) = self.history_db() {
            let _ = db.execute(
                "INSERT OR REPLACE INTO entries(path,stamp,data) VALUES (?1,?2,?3)",
                params![Self::VERIFIED, &Sha256::digest(data)[..], data],
            );
        }
    }

    // Group cold-start inserts into one transaction. No dirty pages on a hit.
    pub(crate) fn finish(&self) {
        if let Some(Some(db)) = self.history.get() {
            if !db.is_autocommit() && db.execute_batch("COMMIT").is_err() {
                let _ = db.execute_batch("ROLLBACK");
            }
        }
    }

    pub(crate) fn read<T: Serialize + DeserializeOwned>(
        &mut self,
        path: &Path,
        parse: impl FnOnce() -> Result<T>,
    ) -> Result<T> {
        let before = fs::metadata(path)?;
        let Some(signature) = stamp(&before) else {
            return parse();
        };
        // Active appends must not rewrite persistent analytics on every event.
        let stable = cfg!(unix)
            && self.location.is_some()
            && matches!(
                path.extension().and_then(|s| s.to_str()),
                Some("jsonl" | "ndjson" | "zst")
            )
            && before
                .modified()?
                .elapsed()
                .is_ok_and(|age| age.as_secs() >= 120);
        let connection = if stable {
            self.history
                .get_or_init(|| Self::open(self.location.as_deref()).ok())
        } else {
            self.temporary.get_or_init(|| Self::open(None).ok())
        };
        let Some(db) = connection else { return parse() };
        let key = Sha256::digest(path.as_os_str().as_encoded_bytes());
        if let Ok(data) = db
            .prepare_cached("SELECT data FROM entries WHERE path=?1 AND stamp=?2")
            .and_then(|mut stmt| {
                stmt.query_row(params![&key[..], &signature[..]], |r| {
                    r.get::<_, Vec<u8>>(0)
                })
            })
        {
            if let Ok(result) = serde_json::from_slice(&data) {
                return Ok(result);
            }
        }
        let result = parse()?;
        if fs::metadata(path).ok().as_ref().and_then(stamp) == Some(signature) {
            if let Ok(data) = serde_json::to_vec(&result) {
                if stable && db.is_autocommit() && db.execute_batch("BEGIN").is_err() {
                    return Ok(result);
                }
                let _ = db
                    .prepare_cached(
                        "INSERT OR REPLACE INTO entries(path,stamp,data) VALUES (?1,?2,?3)",
                    )
                    .and_then(|mut stmt| stmt.execute(params![&key[..], &signature[..], data]));
            }
        }
        Ok(result)
    }
}

#[test]
fn rotation_after_parse_does_not_discard_results_or_cache_an_unverified_stamp() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("active.jsonl");
    let archive = directory.path().join("archive.jsonl");
    fs::write(&path, "source").unwrap();
    let mut cache = RolloutCache::default();
    let parsed = cache
        .read(&path, || {
            fs::rename(&path, &archive)?;
            Ok(41)
        })
        .unwrap();
    assert_eq!(parsed, 41);
    // Restore the very same file and stamp. The unverified read must miss.
    fs::rename(&archive, &path).unwrap();
    assert_eq!(cache.read(&path, || Ok(42)).unwrap(), 42);
    assert_eq!(
        cache
            .read::<i32>(&path, || panic!("expected a hit"))
            .unwrap(),
        42
    );
}

#[cfg(all(test, unix))]
#[test]
fn history_survives_restart_but_rejects_replacements_rewrites_and_bad_rows() {
    use std::time::{Duration, SystemTime};
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("rollout-session.jsonl");
    let old = SystemTime::now() - Duration::from_secs(300);
    let write = |contents: &str| {
        fs::write(&path, contents).unwrap();
        fs::File::open(&path).unwrap().set_modified(old).unwrap();
    };
    let open = |name| {
        let mut cache = RolloutCache::default();
        cache.enable_history(root.path(), name);
        cache
    };
    write("first");
    let mut first = open("turns");
    assert_eq!(first.read(&path, || Ok(11)).unwrap(), 11);
    first.finish();
    drop(first);

    let mut second = open("turns");
    assert_eq!(
        second
            .read::<i32>(&path, || panic!("history miss"))
            .unwrap(),
        11
    );
    let db = second.history.get().unwrap().as_ref().unwrap();
    assert!(db.is_autocommit());
    assert_eq!(db.total_changes(), 0);
    // A second adapter can cache a different answer, including empty results.
    let mut other = open("openclaw");
    assert_eq!(other.read(&path, || Ok(None::<i32>)).unwrap(), None);
    other.finish();
    drop(other);
    assert_eq!(
        open("openclaw")
            .read::<Option<i32>>(&path, || panic!())
            .unwrap(),
        None
    );

    db.execute("UPDATE entries SET data=x'ff'", []).unwrap();
    assert_eq!(second.read(&path, || Ok(12)).unwrap(), 12);
    second.finish();
    std::thread::sleep(Duration::from_millis(5));
    write("other");
    assert_eq!(second.read(&path, || Ok(13)).unwrap(), 13);
    second.finish();
    fs::rename(&path, root.path().join("moved")).unwrap();
    write("third");
    assert_eq!(second.read(&path, || Ok(14)).unwrap(), 14);
    second.finish();
}

#[test]
fn active_sources_keep_using_the_temporary_cache_and_unavailable_history_is_optional() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("rollout-live.jsonl");
    fs::write(&path, "live").unwrap();
    let mut cache = RolloutCache::default();
    cache.enable_history(&path, "cannot-create-a-directory-inside-a-file");
    assert_eq!(cache.read(&path, || Ok(17)).unwrap(), 17);
    assert_eq!(
        cache.read::<i32>(&path, || panic!("live miss")).unwrap(),
        17
    );
    assert!(cache.history.get().is_none());
    fs::File::open(&path)
        .unwrap()
        .set_modified(UNIX_EPOCH + std::time::Duration::from_secs(50))
        .unwrap();
    assert_eq!(cache.read(&path, || Ok(18)).unwrap(), 18);
}

#[test]
fn verified_keys_reopen_and_reject_damaged_history() {
    let dir = tempfile::tempdir().unwrap();
    let mut cache = RolloutCache::default();
    cache.enable_history(dir.path(), "test.sqlite");
    assert!(cache.verified_keys().is_none());
    cache.save_verified_keys(&[42; 64]);
    drop(cache);
    let mut cache = RolloutCache::default();
    cache.enable_history(dir.path(), "test.sqlite");
    assert_eq!(cache.verified_keys(), Some(vec![42; 64]));
    cache.history_db().unwrap().execute("UPDATE entries SET data=zeroblob(64)", []).unwrap();
    assert!(cache.verified_keys().is_none());
    let unavailable = RolloutCache::default();
    unavailable.save_verified_keys(&[42; 64]);
    assert!(unavailable.verified_keys().is_none());
}

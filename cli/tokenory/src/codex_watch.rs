// [INPUT]: Scanner roots for tools with turn evidence, configured paths and filesystem notifications.
// [OUTPUT]: Tool-scoped transcript and SQLite changes. Ignore reader-created lock files and empty WALs, including in polling.
// [POS]: Live ingestion trigger; periodic scans remain the recovery path.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::config::Config;
use anyhow::Result;
use notify::{EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    time::SystemTime,
};
use tokens_core::sessions::codex::is_rollout_archive;
use tokens_core::ClientId;
use tokio::sync::mpsc::{self, UnboundedReceiver};

pub enum Change {
    Paths(Vec<PathBuf>),
    Rescan,
}

#[derive(Clone)]
pub(crate) struct WatchRoots {
    roots: Vec<(ClientId, PathBuf)>,
}

fn normalized(path: &Path) -> PathBuf {
    if let Ok(path) = path.canonicalize() {
        return path;
    }
    match (path.parent(), path.file_name()) {
        (Some(parent), Some(name)) => normalized(parent).join(name),
        _ => path.into(),
    }
}

/// Map SQLite WAL/SHM/journal sidecar paths back to their main database path.
pub(crate) fn normalize_sqlite_sidecar(path: &Path) -> PathBuf {
    if let Some(name) = path.file_name().and_then(|s| s.to_str()) {
        for suffix in ["-wal", "-shm", "-journal"] {
            if let Some(base) = name.strip_suffix(suffix) {
                if is_db_path(Path::new(base)) {
                    return path.with_file_name(base);
                }
            }
        }
    }
    path.to_path_buf()
}

fn is_db_path(path: &Path) -> bool {
    matches!(
        path.extension().and_then(|s| s.to_str()),
        Some("db" | "sqlite" | "sqlite3")
    )
}

pub(crate) fn wal_path(db: &Path) -> PathBuf {
    let mut path = db.as_os_str().to_owned();
    path.push("-wal");
    path.into()
}

// Even SQLITE_OPEN_READ_ONLY can create and unlink an empty WAL and its
// shared-memory index on a closed database. Treat that pair as no data,
// consistently in notifications, polling and committed scan inventories.
pub(crate) fn wal_stamp(wal: &Path) -> std::io::Result<Option<(u64, SystemTime)>> {
    match wal.metadata() {
        Ok(meta) if meta.len() == 0 => Ok(None),
        Ok(meta) => Ok(Some((meta.len(), meta.modified()?))),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error),
    }
}

fn reader_sidecar(path: &Path) -> bool {
    let Some(name) = path.file_name().and_then(|s| s.to_str()) else {
        return false;
    };
    name.ends_with("-shm")
        || (name
            .strip_suffix("-wal")
            .is_some_and(|s| is_db_path(Path::new(s)))
            && matches!(wal_stamp(path), Ok(None)))
}

fn is_jsonl_path(path: &Path) -> bool {
    path.extension().and_then(|s| s.to_str()) == Some("jsonl")
}

fn matches_source(client: ClientId, path: &Path) -> bool {
    let Some(name) = path.file_name().and_then(|s| s.to_str()) else {
        return false;
    };
    match client {
        ClientId::Codex => is_jsonl_path(path) || is_rollout_archive(path),
        ClientId::Antigravity => is_db_path(path) || is_jsonl_path(path),
        ClientId::AntigravityCli => is_db_path(path),
        ClientId::Claude | ClientId::Pi | ClientId::Qwen => is_jsonl_path(path),
        ClientId::DevinCli => name == "sessions.db",
        ClientId::Gemini => is_jsonl_path(path) || name.ends_with(".json"),
        ClientId::Cline => name == "ui_messages.json" || name.ends_with(".messages.json"),
        ClientId::Kimi => name == "wire.jsonl",
        ClientId::OpenClaw => {
            name == "openclaw-agent.sqlite"
                || is_jsonl_path(path)
                || name.ends_with(".jsonl.zst")
                || name.contains(".jsonl.deleted.")
                || name.contains(".jsonl.reset.")
        }
        ClientId::OpenCode => {
            (name.starts_with("opencode") && name.ends_with(".db"))
                || (name.ends_with(".json")
                    && path.components().any(|p| {
                        matches!(p.as_os_str().to_str(), Some("session" | "message" | "part"))
                    }))
        }
        ClientId::Kilo => name == "kilo.db",
        ClientId::MiMoCode => name.starts_with("mimocode") && name.ends_with(".db"),
        _ => false,
    }
}

impl WatchRoots {
    pub(crate) fn from_config(config: &Config) -> Self {
        let home = config.home_dir.to_string_lossy();
        let clients = crate::collector::live_clients();
        let names: Vec<_> = clients.iter().map(|c| c.as_str().to_owned()).collect();
        let mut roots = tokens_core::scanner::default_scan_roots(&home, &names, false);
        for client in clients {
            // Some single-database adapters are not directory scan tasks.
            if !roots.iter().any(|(id, _)| *id == client) {
                roots.push((
                    client,
                    PathBuf::from(client.data().resolve_path_with_env_strategy(&home, false)),
                ));
            }
            if let Some(extra) = config.extra_scan_paths.get(client.as_str()) {
                roots.extend(extra.iter().map(|p| (client, p.clone())));
            }
        }
        for (_, root) in &mut roots {
            *root = normalized(root);
        }
        // More specific paths win when a tool stores its own data beneath another tool's home.
        roots.sort_by_key(|(_, root)| std::cmp::Reverse(root.components().count()));
        roots.dedup();
        Self { roots }
    }

    fn all_roots(&self) -> impl Iterator<Item = &PathBuf> {
        self.roots.iter().map(|(_, path)| path)
    }

    pub(crate) fn classify_file(&self, path: &Path) -> Option<(ClientId, PathBuf)> {
        let candidate = normalize_sqlite_sidecar(path);
        let norm = normalized(&candidate);
        self.roots
            .iter()
            .find(|(client, root)| norm.starts_with(root) && matches_source(*client, &norm))
            .map(|(client, _)| (*client, candidate))
    }

    fn matches_any_root(&self, path: &Path) -> bool {
        let norm = normalized(path);
        self.all_roots()
            .any(|root| norm.starts_with(root) || root.starts_with(&norm))
    }
}

pub fn start(config: &Config) -> Result<(RecommendedWatcher, UnboundedReceiver<Change>)> {
    let watch = WatchRoots::from_config(config);
    let home = normalized(&config.home_dir);
    // Watch the nearest existing ancestor so creating a new sessions/conversations
    // root is noticed too. Avoid recursive watches on home_dir itself when an
    // optional client directory does not exist yet.
    let mut recursive_roots: Vec<PathBuf> = Vec::new();
    let mut ancestors = std::collections::HashSet::new();
    for root in watch.all_roots() {
        let mut parent = root.as_path();
        while !parent.is_dir() {
            parent = parent
                .parent()
                .ok_or_else(|| anyhow::anyhow!("no existing parent for {}", root.display()))?;
        }
        let parent_norm = normalized(parent);
        // Do not walk an entire home, application support or data tree merely because
        // an optional client has never been installed. Rebind if the root appears.
        if parent_norm == home || !root.is_dir() {
            ancestors.insert(parent_norm);
            continue;
        }
        if !recursive_roots
            .iter()
            .any(|existing| parent_norm.starts_with(existing))
        {
            recursive_roots.retain(|existing| !existing.starts_with(&parent_norm));
            recursive_roots.push(parent_norm);
        }
    }

    let (tx, rx) = mpsc::unbounded_channel();
    let mut watcher =
        notify::recommended_watcher(move |result: notify::Result<notify::Event>| match result {
            Ok(event)
                if matches!(
                    event.kind,
                    EventKind::Create(_)
                        | EventKind::Modify(_)
                        | EventKind::Remove(_)
                        | EventKind::Other
                ) =>
            {
                if event.need_rescan() {
                    let _ = tx.send(Change::Rescan);
                    return;
                }
                let mut paths = Vec::new();
                for path in event.paths {
                    // A checkpoint updates the main file. ActiveFiles also
                    // observes a previously nonempty WAL becoming empty.
                    if reader_sidecar(&path) {
                        continue;
                    }
                    if let Some((_, target)) = watch.classify_file(&path) {
                        if target.is_file() {
                            paths.push(target);
                        } else if !target.exists() {
                            let _ = tx.send(Change::Rescan);
                        }
                    } else if (path.is_dir() || (!path.exists() && path.extension().is_none()))
                        && watch.matches_any_root(&path)
                    {
                        let _ = tx.send(Change::Rescan);
                    }
                }
                if !paths.is_empty() {
                    let _ = tx.send(Change::Paths(paths));
                }
            }
            Err(error) => {
                eprintln!("Live watcher requested recovery scan: {error}");
                let _ = tx.send(Change::Rescan);
            }
            _ => {}
        })?;
    for root in &recursive_roots {
        watcher.watch(root, RecursiveMode::Recursive)?;
    }
    for root in ancestors {
        if !recursive_roots.iter().any(|r| root.starts_with(r)) {
            watcher.watch(&root, RecursiveMode::NonRecursive)?;
        }
    }
    Ok((watcher, rx))
}

type FileStamp = (u64, SystemTime, Option<(u64, SystemTime)>);

fn file_stamp(path: &Path) -> std::io::Result<FileStamp> {
    let meta = path.metadata()?;
    let modified = meta.modified()?;
    let wal = if is_db_path(path) {
        wal_stamp(&wal_path(path))?
    } else {
        None
    };
    Ok((meta.len(), modified, wal))
}

/// FSEvents may coalesce repeated writes until a writer closes its file (or
/// appends to a SQLite `-wal`). A Codex writer can keep the same handle
/// across turns. Keep polling only previously tracked Codex text logs
/// until removal or exclusion from scan roots, even after their rows expire.
pub struct ActiveFiles {
    roots: WatchRoots,
    files: HashMap<PathBuf, (FileStamp, bool)>,
}

impl ActiveFiles {
    pub fn new(config: &Config) -> Self {
        Self {
            roots: WatchRoots::from_config(config),
            files: Default::default(),
        }
    }

    pub fn reconfigure(&mut self, config: &Config) {
        let roots = WatchRoots::from_config(config);
        if roots.roots == self.roots.roots {
            return;
        }
        // Keep the old stamp so a concurrent append remains detectable.
        self.files.retain(|path, (_, keep_when_idle)| {
            let Some((client, _)) = roots.classify_file(path) else {
                return false;
            };
            *keep_when_idle = client == ClientId::Codex && is_jsonl_path(path);
            true
        });
        self.roots = roots;
    }

    pub fn track(&mut self, paths: impl IntoIterator<Item = PathBuf>) {
        for path in paths {
            let Some((client, target)) = self.roots.classify_file(&path) else {
                continue;
            };
            let target = normalized(&target);
            if let Ok(stamp) = file_stamp(&target) {
                let keep_when_idle = client == ClientId::Codex && is_jsonl_path(&target);
                self.files.entry(target).or_insert((stamp, keep_when_idle));
            }
        }
    }

    pub fn changed(&mut self) -> Vec<PathBuf> {
        let mut changed = Vec::new();
        self.files
            .retain(|path, (previous, keep_when_idle)| match file_stamp(path) {
                Ok(current) => {
                    if current != *previous {
                        changed.push(path.clone());
                        *previous = current;
                    }
                    let latest = current.2.map_or(current.1, |(_, wal)| wal.max(current.1));
                    *keep_when_idle
                        || latest.elapsed().unwrap_or_default().as_millis()
                            < crate::conversations::INACTIVE_MS as u128
                }
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => false,
                Err(error) => {
                    eprintln!("Active live file metadata {}: {error}", path.display());
                    false
                }
            });
        changed
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ClientId::*;

    #[test]
    fn live_routes_follow_the_scanner_and_sqlite_writes() {
        let home = tempfile::tempdir().unwrap();
        let mut config = Config {
            home_dir: home.path().into(),
            ..Default::default()
        };
        config
            .extra_scan_paths
            .insert("claude".into(), vec![home.path().join("external/projects")]);
        let roots = WatchRoots::from_config(&config);
        let examples = [
            (Codex, ".codex/sessions/rollout-x.jsonl"),
            (Antigravity, ".gemini/antigravity/conversations/x.db-wal"),
            (AntigravityCli, ".gemini/antigravity-cli/conversations/x.db"),
            (Claude, ".claude/projects/p/session.jsonl"),
            (Claude, "external/projects/chat.jsonl"),
            (Cline, "Library/Application Support/Code/User/globalStorage/saoudrizwan.claude-dev/tasks/x/ui_messages.json"),
            (Cline, ".cline/data/sessions/x.messages.json"),
            (DevinCli, ".local/share/devin/cli/sessions.db-wal"),
            (Gemini, ".gemini/tmp/p/chats/session-x.json"),
            (Gemini, ".gemini/tmp/p/chats/session-x.jsonl"),
            (Kilo, ".local/share/kilo/kilo.db-journal"),
            (Kimi, ".kimi/sessions/p/s/wire.jsonl"),
            (Kimi, ".kimi-code/sessions/s/agents/main/wire.jsonl"),
            (MiMoCode, ".local/share/mimocode/mimocode.db-wal"),
            (OpenCode, ".local/share/opencode/opencode-stable.db-wal"),
            (OpenCode, ".local/share/opencode/storage/part/msg/part.json"),
            (OpenClaw, ".openclaw/agents/main/agent/openclaw-agent.sqlite-wal"),
            (OpenClaw, ".openclaw/agents/main/sessions/s.jsonl"),
            (Pi, ".pi/agent/sessions/project/x.jsonl"),
            (Qwen, ".qwen/projects/p/x.jsonl"),
        ];
        for (client, example) in examples {
            let path = home.path().join(example);
            let expected = example
                .trim_end_matches("-wal")
                .trim_end_matches("-journal");
            assert_eq!(
                roots.classify_file(&path),
                Some((client, home.path().join(expected))),
                "{example}"
            );
        }
        for name in [
            ".local/share/opencode/other.db-wal",
            ".openclaw/agents/main/sessions/s.jsonl.lock",
            ".claude/settings.json",
            ".gemini/tmp/other.txt",
            ".kimi/sessions/p/history.jsonl",
        ] {
            assert_eq!(roots.classify_file(&home.path().join(name)), None);
        }
    }

    #[test]
    fn idle_codex_writer_resumes_without_a_new_filesystem_event() {
        use std::io::Write;
        let home = tempfile::tempdir().unwrap();
        let root = home.path().join(".codex/sessions");
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("rollout-test.jsonl");
        let mut writer = std::fs::File::create(&path).unwrap();
        let mut files = ActiveFiles::new(&Config {
            home_dir: home.path().into(),
            ..Default::default()
        });
        files.track([path.clone()]);
        writer
            .set_modified(SystemTime::now() - std::time::Duration::from_secs(700))
            .unwrap();
        files.changed();
        assert!(files.changed().is_empty());
        let mut config = Config {
            home_dir: home.path().into(),
            interval_seconds: 120,
            ..Default::default()
        };
        files.reconfigure(&config);
        for _ in 0..3 {
            writer.write_all(b"{}\n").unwrap();
            assert_eq!(files.changed(), vec![normalized(&path)]);
            assert!(files.changed().is_empty());
        }
        writer.write_all(b"{}\n").unwrap();
        config
            .extra_scan_paths
            .insert("claude".into(), vec![home.path().join("extra")]);
        files.reconfigure(&config);
        assert_eq!(files.changed(), vec![normalized(&path)]);
        config.home_dir = home.path().join("new-home");
        files.reconfigure(&config);
        assert!(files.files.is_empty());
        config.home_dir = home.path().into();
        files.reconfigure(&config);
        files.track([path.clone()]);
        assert_eq!(files.files.len(), 1);
        drop(writer);
        std::fs::remove_file(path).unwrap();
        assert!(files.changed().is_empty());
        assert!(files.files.is_empty());
    }

    #[test]
    fn sqlite_readers_do_not_trigger_scans_but_commits_and_checkpoints_do() {
        use rusqlite::{Connection, OpenFlags};
        let home = tempfile::tempdir().unwrap();
        let root = home.path().join(".gemini/antigravity-cli/conversations");
        std::fs::create_dir_all(&root).unwrap();
        let db = root.join("session.db");
        let wal = wal_path(&db);
        let shm = root.join("session.db-shm");
        Connection::open(&db)
            .unwrap()
            .execute_batch("PRAGMA journal_mode=WAL; CREATE TABLE usage(n INTEGER);")
            .unwrap();
        let mut files = ActiveFiles::new(&Config {
            home_dir: home.path().into(),
            ..Default::default()
        });
        files.track([db.clone()]);
        assert!(!reader_sidecar(&db));
        assert!(reader_sidecar(&shm));
        for _ in 0..3 {
            let reader =
                Connection::open_with_flags(&db, OpenFlags::SQLITE_OPEN_READ_ONLY).unwrap();
            reader.execute_batch("SELECT * FROM usage").unwrap();
            assert!(reader_sidecar(&wal));
            assert!(files.changed().is_empty());
            drop(reader);
            assert!(reader_sidecar(&wal));
            assert!(files.changed().is_empty());
        }
        let writer = Connection::open(&db).unwrap();
        for _ in 0..2 {
            writer.execute_batch("INSERT INTO usage VALUES(1)").unwrap();
            assert!(!reader_sidecar(&wal));
            assert_eq!(files.changed(), [normalized(&db)]);
            assert!(files.changed().is_empty());
        }
        writer
            .execute_batch("PRAGMA wal_checkpoint(TRUNCATE)")
            .unwrap();
        assert!(reader_sidecar(&wal));
        assert_eq!(files.changed(), [normalized(&db)]);
        drop(writer);
        assert!(files.changed().is_empty());
    }

    #[test]
    fn inactive_databases_stop_polling_but_a_recent_wal_keeps_them_observable() {
        let home = tempfile::tempdir().unwrap();
        let root = home.path().join(".local/share/opencode");
        std::fs::create_dir_all(&root).unwrap();
        let db = root.join("opencode.db");
        let old = SystemTime::now() - std::time::Duration::from_secs(700);
        std::fs::File::create(&db)
            .unwrap()
            .set_modified(old)
            .unwrap();
        let mut files = ActiveFiles::new(&Config {
            home_dir: home.path().into(),
            ..Default::default()
        });
        files.track([db.clone()]);
        assert!(files.changed().is_empty());
        assert!(files.files.is_empty());
        let wal = root.join("opencode.db-wal");
        std::fs::write(&wal, [1]).unwrap();
        files.track([wal.clone()]);
        assert!(files.changed().is_empty());
        assert_eq!(files.files.len(), 1);
        std::fs::write(&wal, [1, 2]).unwrap();
        assert_eq!(files.changed(), vec![normalized(&db)]);
    }
}

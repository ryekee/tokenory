// [INPUT]: Distinct OpenCode or Devin CLI session IDs selected on the Speed page.
// [OUTPUT]: Saved conversation titles from the current SQLite projection or legacy session metadata.
// [POS]: Read-only lookup, shared by all turns of a session; message contents are never consulted.
use rusqlite::{Connection, OpenFlags};
use serde::Deserialize;
use std::{
    collections::{HashMap, HashSet},
    fs,
    path::{Path, PathBuf},
};

pub(super) fn opencode(
    home: &Path,
    extra: &[PathBuf],
    mut pending: HashSet<&str>,
) -> HashMap<String, String> {
    let root = home.join(".local/share/opencode");
    let mut databases = tokens_core::scanner::discover_opencode_dbs(&root);
    let mut session_dirs = vec![root.join("storage/session")];
    for path in extra {
        if path.is_file() && path.extension().is_some_and(|ext| ext == "db") {
            databases.push(path.clone());
        } else if path.is_dir() {
            databases.extend(tokens_core::scanner::discover_opencode_dbs(path));
            session_dirs.push(path.join("storage/session"));
            if path.ends_with("message") {
                session_dirs.push(path.with_file_name("session"));
            }
        }
    }
    databases.sort();
    databases.dedup();
    let mut titles = database_titles(databases, &["session_v2", "session"], &mut pending);
    // Older OpenCode stores one metadata file at storage/session/<project>/<session>.json.
    for dir in session_dirs {
        if pending.is_empty() {
            break;
        }
        let Ok(projects) = fs::read_dir(dir) else {
            continue;
        };
        for project in projects.flatten() {
            if pending.is_empty() {
                break;
            }
            let Ok(files) = fs::read_dir(project.path()) else {
                continue;
            };
            for entry in files.flatten() {
                let path = entry.path();
                if path.extension().is_none_or(|ext| ext != "json") {
                    continue;
                }
                let Some(id) = path
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .filter(|id| pending.contains(*id))
                else {
                    continue;
                };
                let Some(session) = fs::File::open(&path)
                    .ok()
                    .and_then(|f| serde_json::from_reader::<_, Session>(f).ok())
                else {
                    continue;
                };
                if session.id == id {
                    pending.remove(id);
                    if let Some(title) = session.title.and_then(|s| normalized(&s)) {
                        titles.insert(session.id, title);
                    }
                }
            }
        }
    }
    titles
}

pub(super) fn devin(
    home: &Path,
    extra: &[PathBuf],
    mut pending: HashSet<&str>,
) -> HashMap<String, String> {
    let roots = tokens_core::scanner::default_scan_roots(
        &home.to_string_lossy(),
        &["devin-cli".into()],
        false,
    );
    let paths = roots
        .into_iter()
        .map(|(_, path)| path)
        .chain(extra.iter().cloned());
    let databases = tokens_core::scanner::discover_devin_cli_dbs(paths);
    database_titles(databases, &["sessions"], &mut pending)
}

fn database_titles(
    databases: Vec<PathBuf>,
    tables: &[&str],
    pending: &mut HashSet<&str>,
) -> HashMap<String, String> {
    let mut titles = HashMap::new();
    for path in databases {
        if pending.is_empty() {
            break;
        }
        let Ok(conn) = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY) else {
            continue;
        };
        for table in tables {
            if pending.is_empty() {
                break;
            }
            let sql = format!(
                "SELECT id,title FROM {table} WHERE id IN (SELECT value FROM json_each(?1))"
            );
            // A newer table can contain the session but omit titles. Its row still
            // owns the session and must suppress a stale name from old storage.
            let no_title = format!(
                "SELECT id,NULL FROM {table} WHERE id IN (SELECT value FROM json_each(?1))"
            );
            let Ok(mut query) = conn.prepare(&sql).or_else(|_| conn.prepare(&no_title)) else {
                continue;
            };
            let ids = serde_json::to_string(&*pending).expect("session IDs serialize as strings");
            let Ok(rows) = query.query_map([ids], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, Option<String>>(1)?))
            }) else {
                continue;
            };
            for (id, title) in rows.flatten() {
                pending.remove(id.as_str());
                if let Some(title) = title.and_then(|s| normalized(&s)) {
                    titles.insert(id, title);
                }
            }
        }
    }
    titles
}

#[derive(Deserialize)]
struct Session {
    id: String,
    title: Option<String>,
}

fn normalized(value: &str) -> Option<String> {
    let title = value.split_whitespace().collect::<Vec<_>>().join(" ");
    (!title.is_empty()).then_some(title)
}

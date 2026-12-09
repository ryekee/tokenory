// [INPUT]: Discovered client files, their dependencies and committed scan results.
// [OUTPUT]: Clients that can skip parsing and a scan limited to the remaining inputs.
// [POS]: The worker's coarse cache. Adapters with unknown dependencies use tokens-core's file cache.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use super::{DiagnosticCache, SourceStatus};
use crate::{clients::source_paths, config::Config};
use std::{
    collections::HashMap,
    fs, io,
    path::{Path, PathBuf},
    time::SystemTime,
};
use tokens_core::{scanner::ScanResult, ClientId};

type Stamp = (PathBuf, u64, SystemTime);

#[derive(PartialEq)]
pub(super) struct Inputs {
    primary: Vec<Stamp>,
    related: Vec<Stamp>,
    claude_parents: Vec<PathBuf>,
}

pub(super) struct CachedClientScan {
    pub files: Inputs,
    pub status: SourceStatus,
}

fn stamp(path: &Path) -> io::Result<Stamp> {
    let metadata = fs::metadata(path)?;
    Ok((path.to_owned(), metadata.len(), metadata.modified()?))
}

fn optional_stamp(path: &Path, out: &mut Vec<Stamp>) -> Option<()> {
    match stamp(path) {
        Ok(s) => out.push(s),
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(_) => return None,
    }
    Some(())
}

/// Only skip an adapter when we can observe every input it uses. Empty sources
/// are safe: discovery still runs on every scan. Unlisted adapters retain their
/// own related-file checks in tokens-core (e.g. Grok and Roo Code).
pub(super) fn inputs(
    config: &Config,
    scan: &ScanResult,
    client: ClientId,
    paths: &[PathBuf],
    previous: Option<&Inputs>,
) -> Option<Inputs> {
    use ClientId::*;
    for root in config
        .extra_scan_paths
        .get(client.as_str())
        .into_iter()
        .flatten()
    {
        fs::read_dir(root).ok()?;
    }
    if !paths.is_empty() {
        match client {
            Amp | Antigravity | AntigravityCli | Claude | Codebuff | Codex | Copilot | Cursor
            | DevinCli | DevinDesktop | Gemini | Goose | Hermes | Kilo | Kiro | MiMoCode
            | OpenClaw | Pi | Qwen | Reasonix | TraeCli | Warp | Zcode | Zed => {}
            // The legacy turn parser also reads session/ and part/ trees.
            OpenCode if scan.get(OpenCode).is_empty() => {}
            _ => return None,
        }
    }
    let mut primary = Vec::with_capacity(paths.len());
    let mut related = Vec::new();
    for path in paths {
        primary.push(stamp(path).ok()?);
        if matches!(
            path.extension().and_then(|e| e.to_str()),
            Some("db" | "sqlite" | "sqlite3")
        ) {
            // Keep both timestamps independently, including WAL creation and removal.
            let mut wal = path.as_os_str().to_owned();
            wal.push("-wal");
            optional_stamp(Path::new(&wal), &mut related)?;
        }
        if client == Kiro {
            if let Some(messages) = tokens_core::sessions::kiro::kiro_related_messages_path(path) {
                optional_stamp(&messages, &mut related)?;
            }
        }
        if client == Claude {
            for sidecar in tokens_core::claude_cache_paths(path, &config.home_dir) {
                optional_stamp(&sidecar, &mut related)?;
            }
        }
    }
    // Resolving a Claude parent can require reading a sidechain transcript.
    // Reuse its candidate paths while the transcripts are unchanged, including
    // missing parents so that creating one invalidates the scan.
    let claude_parents = if client == Claude {
        match previous.filter(|old| old.primary == primary) {
            Some(old) => old.claude_parents.clone(),
            None => paths
                .iter()
                .flat_map(|path| {
                    tokens_core::sessions::claudecode::parent_session_paths_for_cache(path)
                })
                .collect(),
        }
    } else {
        Vec::new()
    };
    for path in &claude_parents {
        optional_stamp(path, &mut related)?;
    }
    if client == Copilot {
        // A journal link can name any regular sibling. Never follow symlinks
        // or parse journal contents merely to decide whether to run the parser.
        for head in &scan.copilot_session_state_events {
            for entry in fs::read_dir(head.parent()?).ok()? {
                let entry = entry.ok()?;
                if entry.file_type().ok()?.is_file() && entry.path() != *head {
                    related.push(stamp(&entry.path()).ok()?);
                }
            }
        }
    }
    related.sort_unstable();
    related.dedup();
    Some(Inputs {
        primary,
        related,
        claude_parents,
    })
}

#[derive(Default)]
pub(super) struct Plan {
    pub active: Vec<ClientId>,
    pub skipped: HashMap<ClientId, SourceStatus>,
    pub before: HashMap<ClientId, Inputs>,
}

pub(super) fn plan(
    config: &Config,
    scan: &mut ScanResult,
    selected: &[ClientId],
    cache: &mut DiagnosticCache,
    live: bool,
) -> Plan {
    if live || !cache.persistent {
        return Plan {
            active: selected.to_vec(),
            ..Default::default()
        };
    }
    if cache.full_scan_timezone.as_deref() != Some(&config.timezone)
        || cache.full_scan_extra_paths != config.extra_scan_paths
        || cache.full_scan_home != config.home_dir
    {
        cache.full_scan_clients.clear();
        cache.full_scan_timezone = Some(config.timezone.clone());
        cache
            .full_scan_extra_paths
            .clone_from(&config.extra_scan_paths);
        cache.full_scan_home.clone_from(&config.home_dir);
    }
    let mut plan = Plan::default();
    for &client in selected {
        let prior = cache.full_scan_clients.get(&client);
        if let Some(files) = inputs(
            config,
            scan,
            client,
            &source_paths(scan, client),
            prior.map(|c| &c.files),
        ) {
            if let Some(cached) = prior {
                if cached.files == files {
                    plan.skipped.insert(client, cached.status.clone());
                }
            }
            plan.before.insert(client, files);
        }
    }

    // Keep both sides of a cross-client attribution decision in the same pass.
    // A live Codex-only scan must not claim to have reconciled OpenClaw.
    for [a, b] in [
        [ClientId::Codex, ClientId::OpenClaw],
        [ClientId::DevinCli, ClientId::DevinDesktop],
    ] {
        if selected.contains(&a)
            && selected.contains(&b)
            && !(plan.skipped.contains_key(&a) && plan.skipped.contains_key(&b))
        {
            plan.skipped.remove(&a);
            plan.skipped.remove(&b);
        }
    }
    for &client in selected {
        if plan.skipped.contains_key(&client) {
            plan.before.remove(&client);
            discard(scan, client);
        } else {
            // An interrupted scan or changing inputs must never revive an old
            // fingerprint. Only a committed, stable batch puts it back.
            cache.full_scan_clients.remove(&client);
            plan.active.push(client);
        }
    }
    plan
}

// Filtering messages at the end of parsing is too late: even an unused
// database or rollout would already have been opened and decoded.
fn discard(scan: &mut ScanResult, client: ClientId) {
    use ClientId::*;
    scan.get_mut(client).clear();
    match client {
        Antigravity => scan.antigravity_dbs.clear(),
        OpenCode => {
            scan.opencode_dbs.clear();
            scan.opencode_json_dir = None;
        }
        Copilot => {
            scan.copilot_desktop_db = None;
            scan.copilot_vscode_sessions.clear();
            scan.copilot_session_state_events.clear();
        }
        Kilo => scan.kilo_db = None,
        Hermes => scan.hermes_db = None,
        Goose => scan.goose_db = None,
        Zed => scan.zed_db = None,
        Kiro => scan.kiro_db = None,
        Crush => scan.crush_dbs.clear(),
        Zcode => scan.zcode_db = None,
        OpenClaw => scan.openclaw_dbs.clear(),
        MiMoCode => scan.micode_dbs.clear(),
        DevinCli => scan.devin_dbs.clear(),
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ClientId::*;

    #[test]
    fn a_claude_metadata_change_only_sends_claude_to_the_parser() {
        let root = tempfile::tempdir().unwrap();
        let config = Config {
            home_dir: root.path().into(),
            ..Config::default()
        };
        let mut scan = ScanResult::default();
        let session = root.path().join("session.jsonl");
        let rollout = root.path().join("rollout.jsonl");
        let db = root.path().join("usage.db");
        for file in [&session, &rollout, &db] {
            fs::write(file, "").unwrap();
        }
        scan.get_mut(Codex).push(rollout.clone());
        scan.get_mut(Claude).push(session.clone());
        scan.antigravity_dbs.push(db.clone());
        let selected = [Codex, OpenClaw, Claude, Antigravity];
        let mut cache = DiagnosticCache::persistent();
        let first = plan(&config, &mut scan, &selected, &mut cache, false);
        for (client, files) in first.before {
            let status = SourceStatus {
                client: client.as_str().into(),
                status: "ok".into(),
                files: 1,
                records: 1,
                errors: vec![],
            };
            cache
                .full_scan_clients
                .insert(client, CachedClientScan { files, status });
        }
        let mut next = scan.clone();
        fs::write(session.with_extension("meta.json"), "{}").unwrap();
        let changed = plan(&config, &mut next, &selected, &mut cache, false);
        assert_eq!(changed.active, [Claude]);
        assert_eq!(next.get(Claude), &[session]);
        assert!(next.get(Codex).is_empty());
        assert!(next.antigravity_dbs.is_empty());

        fs::write(root.path().join("usage.db-wal"), "delta").unwrap();
        let wal = plan(&config, &mut scan, &selected, &mut cache, false);
        assert!(wal.active.contains(&Antigravity));
        assert_eq!(scan.antigravity_dbs, [db]);
        assert!(scan.get(Codex).is_empty());
    }
}

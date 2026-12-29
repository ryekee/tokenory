// [INPUT]: 读取各客户端日志和当前价格快照。
// [OUTPUT]: 全量或按变更来源采集，生成规范化用量、主回合和子代理活动、完成回合、代理归因与诊断。
// [POS]: 采集与账本边界；同轮解析关联来源，按已确认的事件消除 Devin 重复项。稳定的历史日志按文件复用解析与已验证的文件身份。转换期间按批释放输入，实时 Codex 追加可延后更新消息分片，账本与已提交会话摘要仍逐批更新。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    clients::{source_paths, CLIENTS},
    config::Config,
    db::{advance_revision, put_record, Database},
    usage::{Tokens, UsageRecord},
};
use anyhow::{anyhow, Context, Result};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    fs::File,
    hash::{Hash, Hasher},
    io::{BufRead, BufReader, Read},
    path::{Path, PathBuf},
    time::{Instant, SystemTime},
};
mod hermes;
mod scan_cache;
use scan_cache::CachedClientScan;

#[derive(Default)]
pub(crate) struct PersistedRecordCache {
    revision: i64,
    snapshot_id: Option<String>,
    // Codex is append-heavy. One committed prefix per session replaces a
    // long event key for every usage record. Other clients retain a small
    // exact-key working set. Eviction always falls back to SQLite.
    codex: HashMap<String, (usize, u64)>,
    fingerprints: HashMap<String, u64>,
}

impl PersistedRecordCache {
    const MAX_SESSIONS: usize = 8192;
    const MAX_KEYS: usize = 2048;
    const MAX_KEY_BYTES: usize = 256;

    // A price refresh without backfill changes no usage rows. Archived
    // estimates are immutable, and the next new row still uses the new quote.
    pub(crate) fn prices_refreshed(&mut self, id: &str) {
        self.snapshot_id = Some(id.to_owned());
    }

    fn remember(&mut self, key: String, fingerprint: u64) {
        if key.capacity() > Self::MAX_KEY_BYTES {
            self.fingerprints.remove(&key);
            return;
        }
        if self.fingerprints.len() >= Self::MAX_KEYS {
            self.fingerprints.clear();
        }
        self.fingerprints.insert(key, fingerprint);
    }

    /// The collector sorts by client and session, and Codex already deduplicates
    /// event keys across files. A prefix is reusable only in that same order.
    /// A late insert, a change of owner or a correction takes the ordinary path.
    fn reuse_codex(
        &mut self,
        records: &mut Vec<UsageRecord>,
        live: &mut Option<scan_cache::LiveAppend>,
    ) -> usize {
        let mut skipped = Vec::new();
        let mut offset = 0;
        for group in records.chunk_by(|a, b| a.client == b.client && a.session_id == b.session_id) {
            let first = &group[0];
            let start = offset;
            offset += group.len();
            if first.client != "codex" { continue; }
            let Some(alias) = first.session_id.as_deref().filter(|s| s.len() <= Self::MAX_KEY_BYTES) else {
                *live = None;
                continue;
            };
            let prior = self.codex.get(alias).copied();
            let mut digest = std::collections::hash_map::DefaultHasher::new();
            let mut matched = 0;
            for (index, record) in group.iter().enumerate() {
                record_fingerprint(record).hash(&mut digest);
                if prior == Some((index + 1, digest.finish())) {
                    matched = index + 1;
                }
            }
            if matched > 0 {
                skipped.push(start..start + matched);
            }
            if let Some(append) = live {
                if matched == 0 || !append.accept(alias, group.len() - matched) {
                    *live = None;
                }
            }
            if self.codex.len() >= Self::MAX_SESSIONS && prior.is_none() {
                self.codex.clear();
            }
            self.codex.insert(alias.to_owned(), (group.len(), digest.finish()));
        }
        if skipped.is_empty() { return 0; }
        let original = records.len();
        let mut ranges = skipped.into_iter().peekable();
        let mut position = 0;
        records.retain(|_| {
            let skip = ranges.peek().is_some_and(|r| r.contains(&position));
            position += 1;
            if ranges.peek().is_some_and(|r| r.end == position) { ranges.next(); }
            !skip
        });
        original - records.len()
    }
}

fn record_fingerprint(record: &UsageRecord) -> u64 {
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    record.key.hash(&mut hasher);
    record.date.hash(&mut hasher);
    record.client.hash(&mut hasher);
    record.provider.hash(&mut hasher);
    record.model.hash(&mut hasher);
    record.tokens.input.hash(&mut hasher);
    record.tokens.output.hash(&mut hasher);
    record.tokens.cache_read.hash(&mut hasher);
    record.tokens.cache_write.hash(&mut hasher);
    record.tokens.reasoning.hash(&mut hasher);
    record.source_cost_usd.map(f64::to_bits).hash(&mut hasher);
    record.requests.hash(&mut hasher);
    record.timestamp_ms.hash(&mut hasher);
    record.session_id.hash(&mut hasher);
    if let Ok(meta) = serde_json::to_string(&record.metadata) {
        meta.hash(&mut hasher);
    }
    hasher.finish()
}

#[derive(Default)]
pub struct DiagnosticCache {
    recent: HashMap<PathBuf, SystemTime>,
    diagnostics: crate::rollout_cache::RolloutCache,
    verified_codex_files: Option<tokens_core::VerifiedCodexFiles>,
    persistent: bool,
    turns: crate::codex_turns::Cache,
    codex_activity: crate::codex_subagents::Cache,
    other_turns: crate::turn_analytics::Cache,
    full_scan_home: PathBuf,
    full_scan_timezone: Option<String>,
    full_scan_extra_paths: BTreeMap<String, Vec<PathBuf>>,
    full_scan_clients: HashMap<tokens_core::ClientId, CachedClientScan>,
}
impl DiagnosticCache {
    pub(crate) fn worker(directory: &Path) -> Self {
        let mut cache = Self::persistent();
        for (name, lane) in cache.rollout_caches() {
            lane.enable_history(directory, name);
        }
        cache
    }

    fn rollout_caches(&mut self) -> [(&'static str, &mut crate::rollout_cache::RolloutCache); 4] {
        [
            ("diagnostics.sqlite", &mut self.diagnostics),
            ("turns.sqlite", &mut self.turns.0),
            ("activity.sqlite", &mut self.codex_activity.0),
            ("openclaw.sqlite", &mut self.other_turns.openclaw_rollouts),
        ]
    }

    pub(crate) fn finish_history(&mut self) {
        for (_, lane) in self.rollout_caches() {
            lane.finish();
        }
    }

    pub fn recent_files(&mut self) -> Vec<PathBuf> {
        self.recent.retain(|_, modified| modified.elapsed().unwrap_or_default().as_secs() < 120);
        self.recent.keys().cloned().collect()
    }
    fn track_recent(&mut self, path: &Path, modified: SystemTime) {
        if modified.elapsed().unwrap_or_default().as_secs() < 120 {
            self.recent.insert(path.into(), modified);
        } else {
            self.recent.remove(path);
        }
    }
    pub fn persistent() -> Self {
        Self {
            persistent: true,
            ..Default::default()
        }
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceStatus {
    pub client: String,
    pub status: String,
    pub files: usize,
    pub records: usize,
    pub errors: Vec<String>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ScanResult {
    pub started_at: String,
    pub duration_ms: u64,
    pub changed: usize,
    #[serde(default)]
    pub added: usize,
    #[serde(default)]
    pub updated: usize,
    #[serde(default)]
    pub unchanged: usize,
    #[serde(default)]
    pub removed: usize,
    #[serde(default)]
    pub rejected: Option<usize>,
    pub revision: i64,
    pub sources: Vec<SourceStatus>,
}
pub struct ScanBatch {
    pub records: Vec<UsageRecord>,
    prior_keys: HashMap<String, String>,
    pi_legacy_keys: HashMap<String, String>,
    incomplete_copilot_sdk_sessions: HashSet<String>,
    covered_devin_keys: HashSet<String>,
    pub codex_turns: Vec<crate::codex_turns::CodexTurn>,
    codex_activity: Vec<crate::codex_subagents::ThreadActivity>,
    other_activity: crate::conversations::ActivityBatch,
    antigravity_spawns: Vec<crate::antigravity_subagents::ClientSpawn>,
    pub invalidated_turn_ids: Vec<String>,
    pub timezone: String,
    pub is_live: bool,
    pending_client_scans: Vec<(tokens_core::ClientId, CachedClientScan)>,
    live_append: Option<scan_cache::LiveAppend>,
    pub result: ScanResult,
}
fn diagnose(
    config: &Config,
    client: tokens_core::ClientId,
    paths: &[PathBuf],
    cache: &mut DiagnosticCache,
    prime_history: bool,
) -> SourceStatus {
    let mut status = SourceStatus {
        client: client.as_str().into(),
        status: if paths.is_empty() {
            "unavailable"
        } else {
            "ok"
        }
        .into(),
        files: paths.len(),
        records: 0,
        errors: vec![],
    };
    if let Some(extra) = config.extra_scan_paths.get(client.as_str()) {
        for root in extra {
            if let Err(e) = std::fs::read_dir(root) {
                status
                    .errors
                    .push(format!("configured directory {}: {e}", root.display()));
            }
        }
    }
    for path in paths {
        match diagnose_file(path, cache, prime_history) {
            Ok(errors) => status.errors.extend(errors),
            Err(e) => status.errors.push(format!("{}: {e}", path.display())),
        }
    }
    if !status.errors.is_empty() {
        status.status = "partial".into();
    }
    status
}

fn diagnose_file(path: &Path, cache: &mut DiagnosticCache, prime_history: bool) -> Result<Vec<String>> {
    let extension = path.extension().and_then(|e| e.to_str()).unwrap_or("");
    if matches!(extension, "db" | "sqlite" | "sqlite3") {
        // WAL content can change while the main file's mtime stays fixed.
        let db = rusqlite::Connection::open_with_flags(
            path,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
        )?;
        db.query_row("PRAGMA schema_version", [], |row| row.get::<_, i64>(0))?;
        if let Ok(m) = std::fs::metadata(path) {
            let mut modified = m.modified().unwrap_or(SystemTime::UNIX_EPOCH);
            let wal = crate::codex_watch::wal_path(path);
            if let Ok(Some((_, wal_mod))) = crate::codex_watch::wal_stamp(&wal) {
                modified = modified.max(wal_mod);
            }
            cache.track_recent(path, modified);
        }
        return Ok(vec![]);
    }
    let m = std::fs::metadata(path)?;
    let modified = m.modified()?;
    cache.track_recent(path, modified);
    let errors = cache.diagnostics.read(path, || {
        let errors = read_diagnostics(path, extension)?;
        // On a cold inventory the same large file feeds all three adapters.
        // Populate them together while its pages are hot. The normal passes
        // still own source ordering, revalidation, diagnostics and retries.
        if prime_history && path.file_name().is_some_and(|n| n.as_encoded_bytes().starts_with(b"rollout-")) {
            let _ = cache.codex_activity.read(path);
            let _ = cache.turns.read(path);
            let _ = cache.other_turns.read("openclaw", path);
        }
        Ok(errors)
    })?;
    Ok(errors.into_iter().map(|suffix| format!("{}{suffix}", path.display())).collect())
}

fn read_diagnostics(path: &Path, extension: &str) -> Result<Vec<String>> {
    let file = File::open(path)?;
    let mut errors = Vec::new();
    if matches!(extension, "jsonl" | "ndjson") {
        for (i, line) in BufReader::new(file).lines().enumerate() {
            let line = line?;
            if !line.trim().is_empty() && serde_json::from_str::<serde_json::Value>(&line).is_err()
            {
                errors.push(format!(":{} invalid or incomplete JSON", i + 1));
                if errors.len() == 5 {
                    break;
                }
            }
        }
    } else if extension == "json"
        && serde_json::from_reader::<_, serde_json::Value>(BufReader::new(file)).is_err()
    {
        errors.push(": invalid or incomplete JSON".into());
    }
    Ok(errors)
}
pub async fn collect_once(config: &Config, cache: &mut DiagnosticCache) -> Result<ScanBatch> {
    collect(config, cache, CLIENTS, None).await
}

pub(crate) fn live_clients() -> Vec<tokens_core::ClientId> {
    std::iter::once(tokens_core::ClientId::Codex)
        .chain(crate::turn_analytics::COLLECTED_CLIENTS.iter().copied())
        .collect()
}

fn live_scan_clients() -> Vec<tokens_core::ClientId> {
    // The CLI can supersede Desktop records even when a watcher requests recovery.
    let mut clients = live_clients();
    clients.push(tokens_core::ClientId::DevinDesktop);
    clients
}

// OpenClaw can drive Codex in the user's own home. In that case the scan also
// needs OpenClaw's mirrors. Never infer ownership from a project's directory.
fn openclaw_rollout(path: &Path) -> bool {
    if !path
        .file_name()
        .is_some_and(|name| name.to_string_lossy().starts_with("rollout-"))
        || !path
            .extension()
            .is_some_and(|extension| extension == "jsonl")
    {
        return false;
    }
    let Ok(file) = File::open(path) else {
        return false;
    };
    let mut header = Vec::new();
    if BufReader::new(file)
        .take(512 * 1024)
        .read_until(b'\n', &mut header)
        .is_err()
    {
        return false;
    }
    #[derive(Deserialize)]
    struct Header {
        r#type: String,
        payload: Origin,
    }
    #[derive(Deserialize)]
    struct Origin {
        originator: String,
    }
    serde_json::from_slice::<Header>(&header).is_ok_and(|event| {
        event.r#type == "session_meta"
            && event
                .payload
                .originator
                .trim()
                .eq_ignore_ascii_case("openclaw")
    })
}

pub async fn collect_codex_changes(
    config: &Config,
    cache: &mut DiagnosticCache,
    paths: Option<Vec<PathBuf>>,
) -> Result<ScanBatch> {
    match paths {
        None => collect(config, cache, &[tokens_core::ClientId::Codex], None).await,
        Some(paths) => collect_live_changes(config, cache, Some(paths)).await,
    }
}

pub async fn collect_live_changes(
    config: &Config,
    cache: &mut DiagnosticCache,
    paths: Option<Vec<PathBuf>>,
) -> Result<ScanBatch> {
    let Some(paths) = paths else {
        return collect(config, cache, &live_scan_clients(), None).await;
    };
    // Exec captures are superseded by matching rollouts in other files. Keep that
    // cross-file lookup when a capture changes, or it could be charged twice.
    let headless = tokens_core::scanner::headless_roots_with_env_strategy(
        &config.home_dir.to_string_lossy(),
        false,
    );
    let capture_changed = paths.iter().any(|path| {
        let path = path.canonicalize().unwrap_or_else(|_| path.clone());
        headless
            .iter()
            .any(|root| path.starts_with(root.canonicalize().unwrap_or_else(|_| root.clone())))
    });
    let watch = crate::codex_watch::WatchRoots::from_config(config);
    let mut scan = tokens_core::scanner::ScanResult::default();
    let mut selected = Vec::new();
    let mut add_client = |client: tokens_core::ClientId| {
        if !selected.contains(&client) {
            selected.push(client);
        }
    };
    for path in paths {
        match watch.classify_file(&path) {
            Some((tokens_core::ClientId::Codex, target)) => {
                add_client(tokens_core::ClientId::Codex);
                if openclaw_rollout(&target) {
                    add_client(tokens_core::ClientId::OpenClaw);
                }
                scan.get_mut(tokens_core::ClientId::Codex).push(target);
            }
            Some((tokens_core::ClientId::Claude, target)) => {
                add_client(tokens_core::ClientId::Claude);
                scan.get_mut(tokens_core::ClientId::Claude).push(target);
            }
            Some((tokens_core::ClientId::Antigravity, target)) => {
                add_client(tokens_core::ClientId::Antigravity);
                if target.extension().and_then(|s| s.to_str()) == Some("db") {
                    scan.antigravity_dbs.push(target);
                } else {
                    scan.get_mut(tokens_core::ClientId::Antigravity)
                        .push(target);
                }
            }
            Some((tokens_core::ClientId::AntigravityCli, target)) => {
                add_client(tokens_core::ClientId::AntigravityCli);
                scan.get_mut(tokens_core::ClientId::AntigravityCli)
                    .push(target);
            }
            Some((client, _)) => {
                add_client(client);
                if client == tokens_core::ClientId::DevinCli {
                    add_client(tokens_core::ClientId::DevinDesktop);
                }
            }
            None => {
                // Allow direct Codex paths passed by tests outside default watch roots.
                if path.extension().and_then(|s| s.to_str()) == Some("jsonl")
                    || tokens_core::sessions::codex::is_rollout_archive(&path)
                {
                    add_client(tokens_core::ClientId::Codex);
                    scan.get_mut(tokens_core::ClientId::Codex).push(path);
                }
            }
        }
    }
    if selected.is_empty() {
        return collect(config, cache, &live_scan_clients(), None).await;
    }
    // Directly ingest append-only logs and individual Antigravity databases. Other
    // tools can split or mirror a single snapshot across files. Reconcile those
    // tools with their existing scanner, without scanning unrelated clients.
    if capture_changed
        || !scan.get(tokens_core::ClientId::Antigravity).is_empty()
        || selected.iter().any(|client| {
            !matches!(
                client,
                tokens_core::ClientId::Codex
                    | tokens_core::ClientId::Claude
                    | tokens_core::ClientId::Antigravity
                    | tokens_core::ClientId::AntigravityCli
            )
        })
    {
        return collect(config, cache, &selected, None).await;
    }
    let db_clients: Vec<_> = selected
        .iter()
        .filter(|c| {
            matches!(
                c,
                tokens_core::ClientId::Antigravity | tokens_core::ClientId::AntigravityCli
            )
        })
        .map(|c| c.as_str().to_owned())
        .collect();
    if !db_clients.is_empty() {
        // App, IDE and configured roots may hold fragments of the same session.
        // Discover filenames, then decode only the changed sessions' databases.
        let peers = tokens_core::scanner::scan_all_clients_with_scanner_settings(
            &config.home_dir.to_string_lossy(),
            &db_clients,
            false,
            &tokens_core::scanner::ScannerSettings {
                extra_scan_paths: config.extra_scan_paths.clone(),
                ..Default::default()
            },
        );
        add_session_peers(&mut scan.antigravity_dbs, &peers.antigravity_dbs);
        add_session_peers(
            scan.get_mut(tokens_core::ClientId::AntigravityCli),
            peers.get(tokens_core::ClientId::AntigravityCli),
        );
    }
    scan.antigravity_dbs.sort();
    scan.antigravity_dbs.dedup();
    for &client in &selected {
        let bucket = scan.get_mut(client);
        bucket.sort();
        bucket.dedup();
    }
    collect(config, cache, &selected, Some(scan)).await
}

fn add_session_peers(changed: &mut Vec<PathBuf>, discovered: &[PathBuf]) {
    let sessions: HashSet<_> = changed
        .iter()
        .filter_map(|p| p.file_stem().map(|s| s.to_owned()))
        .collect();
    changed.extend(
        discovered
            .iter()
            .filter(|p| p.file_stem().is_some_and(|s| sessions.contains(s)))
            .cloned(),
    );
}

async fn collect(
    config: &Config,
    cache: &mut DiagnosticCache,
    selected: &[tokens_core::ClientId],
    live_scan: Option<tokens_core::scanner::ScanResult>,
) -> Result<ScanBatch> {
    config.validate()?;
    let start = Instant::now();
    let started_at = chrono::Utc::now().to_rfc3339();
    let clients: Vec<_> = selected.iter().map(|c| c.as_str().to_string()).collect();
    let options = tokens_core::LocalParseOptions {
        home_dir: Some(config.home_dir.to_string_lossy().into_owned()),
        use_env_roots: false,
        clients: Some(clients.clone()),
        scanner_settings: tokens_core::scanner::ScannerSettings {
            extra_scan_paths: config.extra_scan_paths.clone(),
            bucket_timezone: Some(config.timezone.clone()),
            ..Default::default()
        },
        ..Default::default()
    };
    let discover = || {
        if let Some(scan) = &live_scan {
            return scan.clone();
        }
        tokens_core::scanner::scan_all_clients_with_scanner_settings(
            &config.home_dir.to_string_lossy(),
            &clients,
            false,
            &options.scanner_settings,
        )
    };
    let mut scan = discover();
    let is_live = live_scan.is_some();
    let live_append = live_scan.as_ref()
        .and_then(|s| scan_cache::LiveAppend::begin(cache, config, s));
    let scan_cache::Plan {
        active: active_selected,
        skipped: mut skipped_statuses,
        before: mut before_stamps,
    } = scan_cache::plan(config, &mut scan, selected, cache, is_live);
    let skipped_unchanged = skipped_statuses.values().map(|s| s.records).sum();
    if active_selected.is_empty() {
        let sources: Vec<SourceStatus> = selected
            .iter()
            .filter_map(|c| skipped_statuses.remove(c))
            .collect();
        return Ok(ScanBatch {
            records: Vec::new(),
            prior_keys: HashMap::new(),
            pi_legacy_keys: HashMap::new(),
            incomplete_copilot_sdk_sessions: HashSet::new(),
            covered_devin_keys: HashSet::new(),
            codex_turns: Vec::new(),
            codex_activity: Vec::new(),
            other_activity: Default::default(),
            antigravity_spawns: crate::antigravity_subagents::collect_spawns(
                &config.home_dir,
                selected,
            ),
            invalidated_turn_ids: Vec::new(),
            timezone: config.timezone.clone(),
            is_live,
            pending_client_scans: Vec::new(),
            live_append: None,
            result: ScanResult {
                started_at,
                duration_ms: start.elapsed().as_millis() as u64,
                changed: 0,
                added: 0,
                updated: 0,
                unchanged: skipped_unchanged,
                removed: 0,
                rejected: Some(0),
                revision: 0,
                sources,
            },
        });
    }
    let active_clients: Vec<String> = active_selected
        .iter()
        .map(|c| c.as_str().to_string())
        .collect();
    let active_options = tokens_core::LocalParseOptions {
        clients: Some(active_clients.clone()),
        ..options.clone()
    };
    let prime_history = !is_live && cache.persistent
        && active_selected.contains(&tokens_core::ClientId::OpenClaw);
    let mut sources: Vec<_> = active_selected
        .iter()
        .map(|c| diagnose(config, *c, &source_paths(&scan, *c), cache,
            prime_history && *c == tokens_core::ClientId::Codex))
        .collect();
    let mut codex_turns = Vec::new();
    let mut codex_activity = Vec::new();
    let mut other_activity = crate::conversations::ActivityBatch::new();
    let mut invalidated_turn_ids = Vec::new();
    let mut analytics_errors = Vec::new();
    if active_selected.contains(&tokens_core::ClientId::Codex) {
        for path in source_paths(&scan, tokens_core::ClientId::Codex) {
            match cache.codex_activity.read(&path) {
                Ok(Some(activity)) => codex_activity.push(activity),
                Ok(None) => {}
                Err(e) => analytics_errors.push((
                    "codex",
                    format!("{}: subagent activity: {e}", path.display()),
                )),
            }
            match cache.turns.read(&path) {
                Ok(turns) => codex_turns.extend(turns),
                Err(e) => {
                    analytics_errors.push(("codex", format!("{}: turn analytics: {e}", path.display())))
                }
            }
        }
    }
    let mut open_code_sqlite_ids = HashSet::new();
    for &client in crate::turn_analytics::COLLECTED_CLIENTS {
        if !active_selected.contains(&client) {
            continue;
        }
        let activity = other_activity.entry(client.as_str()).or_default();
        for path in source_paths(&scan, client) {
            if client == tokens_core::ClientId::OpenCode
                && !matches!(
                    path.extension().and_then(|s| s.to_str()),
                    Some("db" | "sqlite" | "sqlite3")
                )
            {
                continue;
            }
            match cache.other_turns.read(client.as_str(), &path) {
                Ok(outcome) => {
                    for (session, observation) in outcome.activity {
                        activity.observe(&session, observation);
                    }
                    for ((parent, child), observation) in outcome.children {
                        activity.observe_child(&parent, &child, observation);
                    }
                    if client == tokens_core::ClientId::OpenCode {
                        open_code_sqlite_ids.extend(outcome.covered_ids);
                    }
                    codex_turns.extend(outcome.turns);
                    invalidated_turn_ids.extend(outcome.invalidated_ids);
                }
                Err(e) => analytics_errors.push((
                    client.as_str(),
                    format!("{}: turn analytics: {e}", path.display()),
                )),
            }
        }
    }
    let open_code_legacy = scan.get(tokens_core::ClientId::OpenCode);
    if active_selected.contains(&tokens_core::ClientId::OpenCode) && !open_code_legacy.is_empty() {
        match crate::turn_analytics::parse_opencode_legacy(open_code_legacy) {
            Ok(outcome) => {
                let activity = other_activity.entry("opencode").or_default();
                for (session, observation) in outcome.activity {
                    let key = serde_json::to_string(&("opencode", &session, &observation.turn_id))?;
                    if !open_code_sqlite_ids.contains(&key) {
                        activity.observe(&session, observation);
                    }
                }
                codex_turns.extend(
                    outcome
                        .turns
                        .into_iter()
                        .filter(|t| !open_code_sqlite_ids.contains(&t.id)),
                );
                invalidated_turn_ids.extend(
                    outcome
                        .invalidated_ids
                        .into_iter()
                        .filter(|id| !open_code_sqlite_ids.contains(id)),
                );
            }
            Err(e) => analytics_errors.push(("opencode", format!("legacy turn analytics: {e}"))),
        }
    }
    let mut records = Vec::new();
    let mut prior_keys = HashMap::new();
    let mut pi_legacy_keys = HashMap::new();
    let incomplete_copilot_sdk_sessions;
    let mut covered_devin_keys = HashSet::new();
    {
        let parsed = if is_live && cache.persistent {
            tokens_core::parse_live_scanned_files(active_options, scan, active_clients)
        } else if cache.persistent {
            // Checkpoint the first full Codex inventory only. No per-event
            // disk writes, and a cache miss always verifies the source samples.
            let first = cache.verified_codex_files.is_none() && active_clients.iter().any(|c| c == "codex");
            let mut prior_bytes = 0;
            if first {
                let bytes = cache.diagnostics.verified_keys().unwrap_or_default();
                prior_bytes = bytes.len();
                cache.verified_codex_files = Some(tokens_core::VerifiedCodexFiles::from_checkpoint(&bytes));
            }
            let empty = tokens_core::VerifiedCodexFiles::default();
            let verified = cache.verified_codex_files.as_ref().unwrap_or(&empty);
            let result = tokens_core::parse_worker_inventory(active_options, scan, active_clients, verified);
            if first && result.is_ok() {
                if let Some(data) = verified.checkpoint(prior_bytes) {
                    cache.diagnostics.save_verified_keys(&data);
                }
            }
            result
        } else {
            tokens_core::parse_scanned_files(active_options, scan, active_clients, false)
        }
        .map_err(|e| anyhow!(e))?;
        incomplete_copilot_sdk_sessions = parsed.incomplete_copilot_sdk_sessions;
        for (client, error) in parsed.source_errors {
            if let Some(source) = sources.iter_mut().find(|s| s.client == client.as_str()) {
                source.status = "partial".into();
                source.errors.push(error);
            }
        }
        let mut messages = parsed.messages;
        let tz = config.timezone.parse::<chrono_tz::Tz>()?;
        // New adapters also emit session totals or messages without an event ID.
        // Sort their rows to give a repeat scan stable snapshot positions. Their
        // current session is reconciled atomically by persist(), not added again.
        messages.sort_by(|a, b| {
            (
                &a.client,
                &a.session_id,
                a.timestamp,
                &a.model_id,
                &a.provider_id,
                &a.dedup_key,
            )
                .cmp(&(
                    &b.client,
                    &b.session_id,
                    b.timestamp,
                    &b.model_id,
                    &b.provider_id,
                    &b.dedup_key,
                ))
        });
        let mut positions: HashMap<(String, String), usize> = HashMap::new();
        // IntoIter retains the full input allocation until the last row.
        // Pop in stable sorted order and release emptied capacity geometrically.
        messages.reverse();
        records.reserve_exact(messages.len());
        while let Some(m) = messages.pop() {
            if messages.capacity() > 4096 && messages.len() <= messages.capacity() / 2 {
                messages.shrink_to_fit();
            }
            let snapshot = !matches!(m.client.as_str(), "claude" | "codex");
            let pi_keys = if m.client == "pi" {
                m.dedup_key
                    .as_deref()
                    .filter(|key| !key.is_empty())
                    .map(tokens_core::sessions::pi::pi_request_keys)
            } else {
                None
            };
            let devin_keys = (m.client == "devin-cli")
                .then(|| tokens_core::sessions::devin::devin_cli_request_keys(&m))
                .flatten();
            let position = positions
                .entry((m.client.clone(), m.session_id.clone()))
                .or_default();
            let index = *position;
            *position += 1;
            let converted = (|| -> Result<UsageRecord> {
                let key = if snapshot {
                    anyhow::ensure!(
                        !m.session_id.is_empty(),
                        "missing session identity for {}",
                        m.client
                    );
                    // Length-delimited JSON avoids collisions between arbitrary
                    // client/session IDs. No tokens or costs enter the identity.
                    let event_key = devin_keys
                        .as_ref()
                        .map(|(key, _)| key.as_str())
                        .or(pi_keys.map(|(current, _)| current))
                        .or(m.dedup_key.as_deref());
                    let event = event_key.filter(|key| !key.is_empty());
                    match (m.client.as_str(), event) {
                        // RPC and SQLite may name the same request's session differently.
                        ("antigravity", Some(response)) => antigravity_response_key(response),
                        // Forks can replay a request under a different session ID.
                        ("pi", Some(request)) => request.to_owned(),
                        (_, Some(key)) => snapshot_event_key(&m.client, &m.session_id, key)?,
                        (_, None) => format!(
                            "snapshot:{}",
                            serde_json::to_string(&(&m.client, &m.session_id, json!(["position", index])))?
                        ),
                    }
                } else {
                    let identity = m
                        .dedup_key
                        .as_deref()
                        .filter(|s| !s.is_empty())
                        .context("missing stable usage identity")?;
                    format!("{}:{identity}", m.client)
                };
                anyhow::ensure!(m.timestamp > 0, "missing event timestamp for {}", m.client);
                let date = chrono::DateTime::from_timestamp_millis(m.timestamp)
                    .context("invalid event timestamp")?
                    .with_timezone(&tz)
                    .format("%Y-%m-%d")
                    .to_string();
                use tokens_core::sessions::antigravity_cli::SqliteTime;
                let is_event = match m.antigravity_sqlite_time {
                    Some(SqliteTime::Request) => true,
                    Some(SqliteTime::SessionFallback) => false,
                    // RPC usage rows require their own positive request timestamp.
                    None => !snapshot || m.client == "antigravity",
                };
                let r = UsageRecord {
                    key,
                    client: m.client.clone(),
                    provider: m.provider_id.clone(),
                    model: m.model_id.clone(),
                    date,
                    timezone: Some(config.timezone.clone()),
                    timestamp_ms: Some(m.timestamp),
                    session_id: Some(m.session_id.clone()),
                    tokens: Tokens {
                        input: m.tokens.input,
                        output: m.tokens.output,
                        cache_read: m.tokens.cache_read,
                        cache_write: m.tokens.cache_write,
                        reasoning: m.tokens.reasoning,
                    },
                    requests: Some(i64::from(m.message_count)),
                    source_cost_usd: (matches!(m.cost_source, tokens_core::sessions::CostSource::ProviderReported)
                        // These upstream parsers supply USD but predate CostSource.
                        // Amp's credits, in particular, must never be treated as USD.
                        || (m.cost > 0.0 && matches!(m.client.as_str(), "trae" | "warp" | "crush" | "mux" | "roocode" | "kilocode" | "cline")))
                        .then_some(m.cost),
                    estimated_cost_usd: None,
                    cache_savings_usd: None,
                    cost_basis: None,
                    price_snapshot_id: None,
                    metadata: json!({"granularity":if is_event { "event" } else { "sourceRecord" },"parserVersion":"c2f3857c","cacheWrite1h":m.cache_write_1h,"inferenceSpeed":m.inference_speed,"modelAttributionConflicted":m.model_attribution_conflicted}),
                };
                let mut r = r;
                if m.client == "codex" {
                    if let Some(id) = &m.codex_turn_id {
                        r.metadata["codexTurnId"] = id.clone().into();
                    }
                    if let Some(reported_ms) = m.codex_reported_ms {
                        r.metadata["codexReportedMs"] = reported_ms.into();
                    }
                }
                if m.client == "claude" {
                    if let Some(id) = &m.claude_agent_id {
                        r.metadata["claudeSubagent"] = json!({"id": id, "name": m.agent});
                    }
                }
                if snapshot {
                    r.metadata["collectionMode"] = "sessionSnapshot".into();
                }
                if m.client == "copilot"
                    && m.dedup_key.as_deref().is_some_and(|key| {
                        key.starts_with(tokens_core::sessions::copilot_session_state::DEDUP_PREFIX)
                    })
                {
                    r.metadata["copilotSdk"] = true.into();
                }
                if m.client == "antigravity" && m.antigravity_sqlite_time.is_some() {
                    r.metadata["antigravitySqlite"] = true.into();
                }
                if m.client == "hermes" {
                    let (group, _) = m.dedup_key.as_deref()
                        .and_then(|key| key.rsplit_once('#'))
                        .context("missing Hermes usage group")?;
                    r.metadata["hermesUsageGroup"] = format!(
                        "snapshot:{}",
                        serde_json::to_string(&(&m.client, &m.session_id, ["event", group]))?
                    ).into();
                }
                r.validate()?;
                if let Some((current, legacy)) = pi_keys {
                    pi_legacy_keys.insert(r.key.clone(), legacy.unwrap_or(current).to_owned());
                }
                if let Some((_, row_key)) = &devin_keys {
                    let legacy_key = snapshot_event_key(&m.client, &m.session_id, row_key)?;
                    prior_keys.insert(r.key.clone(), legacy_key);
                }
                Ok(r)
            })();
            if let Some(s) = sources.iter_mut().find(|s| s.client == m.client) {
                match converted {
                    Ok(r) => {
                        if s.status == "unavailable" {
                            s.status = "ok".into();
                        }
                        s.records += 1;
                        records.push(r);
                    }
                    Err(e) => {
                        s.status = "partial".into();
                        s.errors.push(e.to_string());
                    }
                }
            }
        }
        // Logs can change while the parser is working. Recheck changed files
        // before accepting a cumulative source snapshot.
        let after_scan = discover();
        for (source, client) in sources.iter_mut().zip(&active_selected) {
            let after_paths = source_paths(&after_scan, *client);
            let after = diagnose(config, *client, &after_paths, cache, false);
            if after.status == "partial" {
                source.status = after.status;
                source.errors.extend(after.errors);
            } else if cache.persistent && !is_live {
                if let Some(before) = before_stamps.get(client) {
                    let after = scan_cache::inputs(config, &after_scan, *client, &after_paths, Some(before));
                    if after.as_ref() != Some(before) {
                        before_stamps.remove(client);
                    }
                }
            }
        }
        // A damaged cumulative log can change later deltas. Preserve that source's
        // entire previous snapshot until the log becomes parseable again.
        records.retain(|r| {
            sources
                .iter()
                .any(|s| s.client == r.client && s.status == "ok")
        });
        // Only withdraw exact local Desktop events observed in this pass, and
        // only when the authoritative CLI usage survived validation. A missing
        // Desktop file or a partial source cannot retire historical usage.
        if !parsed.covered_devin_desktop.is_empty()
            && sources.iter().any(|s| s.client == "devin-desktop" && s.status == "ok")
        {
            let cli_sessions: HashSet<_> = records.iter()
                .filter(|r| r.client == "devin-cli")
                .filter_map(|r| r.session_id.as_deref())
                .collect();
            for overlap in parsed.covered_devin_desktop {
                if cli_sessions.contains(overlap.session_id.as_str()) {
                    for session in [overlap.session_id, overlap.file_session_id] {
                        covered_devin_keys.insert(snapshot_event_key(
                            "devin-desktop", &session, &overlap.event,
                        )?);
                    }
                }
            }
        }
    }
    // Analytics has a narrower schema contract than usage collection. Report
    // its errors after deciding which usage snapshots are safe to reconcile.
    for (client, error) in analytics_errors {
        if let Some(source) = sources.iter_mut().find(|s| s.client == client) {
            source.errors.push(error);
            source.status = "partial".into();
        }
    }
    for source in &mut sources {
        if source.status == "ok" && source.records == 0 {
            source.status = "empty".into();
        }
        source.errors.sort();
        source.errors.dedup();
    }
    let pending_client_scans = active_selected.iter().zip(&sources)
        .filter(|(_, source)| source.errors.is_empty())
        .filter_map(|(client, source)| {
            let files = before_stamps.remove(client)?;
            Some((*client, CachedClientScan { files, status: source.clone() }))
        })
        .collect();
    let mut active_status_map: HashMap<tokens_core::ClientId, SourceStatus> = active_selected
        .iter()
        .copied()
        .zip(sources)
        .collect();
    let sources: Vec<SourceStatus> = selected
        .iter()
        .filter_map(|c| {
            active_status_map
                .remove(c)
                .or_else(|| skipped_statuses.remove(c))
        })
        .collect();
    Ok(ScanBatch {
        records,
        prior_keys,
        pi_legacy_keys,
        incomplete_copilot_sdk_sessions,
        covered_devin_keys,
        codex_turns,
        codex_activity,
        other_activity,
        antigravity_spawns: crate::antigravity_subagents::collect_spawns(
            &config.home_dir,
            selected,
        ),
        invalidated_turn_ids,
        timezone: config.timezone.clone(),
        is_live,
        pending_client_scans,
        live_append,
        result: ScanResult {
            started_at,
            duration_ms: start.elapsed().as_millis() as u64,
            changed: 0,
            added: 0,
            updated: 0,
            unchanged: skipped_unchanged,
            removed: 0,
            rejected: if sources.iter().any(|s| s.status == "partial") {
                None
            } else {
                Some(0)
            },
            revision: 0,
            sources,
        },
    })
}
fn snapshot_event_key(client: &str, session: &str, event: &str) -> Result<String> {
    let key = serde_json::to_string(&(client, session, ["event", event]))?;
    Ok(format!("snapshot:{key}"))
}

fn antigravity_response_key(response: &str) -> String {
    format!("antigravity:response:{response}")
}

// v0.1.11 identified every RPC row by client, session and event/position.
// Only named responses can be matched safely across different session IDs.
fn migrated_antigravity_key(key: &str, session: Option<&str>) -> Option<String> {
    let parts = key.strip_prefix("snapshot:")?;
    let (client, saved_session, (kind, response)): (String, String, (String, String)) =
        serde_json::from_str(parts).ok()?;
    (client == "antigravity"
        && Some(saved_session.as_str()) == session
        && kind == "event"
        && !response.is_empty())
    .then(|| antigravity_response_key(&response))
}

fn pi_legacy_event(key: &str) -> Option<String> {
    let (client, _, (kind, event)): (String, String, (String, String)) =
        serde_json::from_str(key.strip_prefix("snapshot:")?).ok()?;
    (client == "pi" && kind == "event").then_some(event)
}

pub fn persist_with_cache(
    db: &mut Database,
    batch: ScanBatch,
    cache: &mut DiagnosticCache,
) -> Result<ScanResult> {
    persist_batch(db, batch, Some(cache))
}

pub fn persist(db: &mut Database, batch: ScanBatch) -> Result<ScanResult> {
    persist_batch(db, batch, None)
}

fn persist_batch(
    db: &mut Database,
    mut batch: ScanBatch,
    scan_cache: Option<&mut DiagnosticCache>,
) -> Result<ScanResult> {
    let snapshot = crate::pricing::active_snapshot(&db.connection)?;
    let snapshot_id = snapshot.as_ref().map(|(id, _)| id.clone());
    let mut persisted_cache = db.persisted_records.take();
    let tx = db.connection.transaction()?;
    let current_rev = crate::db::revision(&tx)?;
    let cache_valid = persisted_cache
        .as_ref()
        .is_some_and(|c| c.revision == current_rev && c.snapshot_id == snapshot_id);
    let mut record_cache = if cache_valid {
        persisted_cache.take().unwrap()
    } else {
        PersistedRecordCache {
            revision: current_rev,
            snapshot_id,
            ..Default::default()
        }
    };
    batch.result.unchanged += record_cache.reuse_codex(&mut batch.records, &mut batch.live_append);
    hermes::reconcile(&tx, &mut batch.records)?;
    let sessions: HashSet<_> = batch
        .records
        .iter()
        .filter(|r| r.metadata["collectionMode"] == "sessionSnapshot")
        .map(|r| (r.client.clone(), r.session_id.clone()))
        .collect();
    let sqlite_sessions: HashSet<_> = batch
        .records
        .iter()
        .filter(|r| r.metadata["antigravitySqlite"] == true)
        .filter_map(|r| r.session_id.as_deref())
        .collect();
    let has_antigravity = sessions.iter().any(|(client, _)| client == "antigravity");
    // Snapshot withdrawals never target Codex or Claude event keys.
    let incoming: HashSet<_> = batch.records.iter()
        .filter(|r| r.metadata["collectionMode"] == "sessionSnapshot")
        .map(|r| r.key.as_str()).collect();
    let mut pi_candidates = HashMap::<&str, Vec<&UsageRecord>>::new();
    for record in &batch.records {
        if let Some(previous) = batch.pi_legacy_keys.get(&record.key) {
            pi_candidates.entry(previous).or_default().push(record);
        }
    }
    let mut saved_copilot_sessions_from_other_sources = HashSet::new();
    // Only replace sessions successfully read in this scan. Missing files and
    // failed sources keep their saved history, as do every imported batch.
    let mut obsolete = if sessions.is_empty()
        && pi_candidates.is_empty()
        && batch.incomplete_copilot_sdk_sessions.is_empty()
    {
        Vec::new()
    } else {
        let mut obsolete = Vec::new();
        let mut seen_keys = HashSet::new();
        let mut handle_row = |row: &rusqlite::Row<'_>| -> Result<()> {
            let key: String = row.get(0)?;
            if incoming.contains(key.as_str()) || !seen_keys.insert(key.clone()) {
                return Ok(());
            }
            let client: String = row.get(1)?;
            let session: Option<String> = row.get(2)?;
            if client == "pi" && !pi_candidates.is_empty() {
                let previous_event = pi_legacy_event(&key);
                if let Some(candidates) = previous_event
                    .as_deref()
                    .and_then(|event| pi_candidates.get(event))
                {
                    let prior: UsageRecord = serde_json::from_str(&row.get::<_, String>(5)?)?;
                    // A provider may have reused this response ID for a different
                    // request. Match the recorded time and billing inputs too.
                    let observed = candidates
                        .iter()
                        .filter(|record| {
                            record.timestamp_ms == prior.timestamp_ms
                                && record.provider == prior.provider
                                && record.model == prior.model
                                && record.tokens == prior.tokens
                        })
                        .min_by(|a, b| {
                            (a.session_id != session, &a.key).cmp(&(b.session_id != session, &b.key))
                        });
                    if let Some(record) = observed {
                        batch
                            .prior_keys
                            .entry(record.key.clone())
                            .or_insert_with(|| key.clone());
                        obsolete.push(key);
                        return Ok(());
                    }
                }
            }
            if client == "copilot" {
                if let Some(id) = session
                    .as_ref()
                    .filter(|id| batch.incomplete_copilot_sdk_sessions.contains(*id))
                {
                    // Existing non-SDK rows cover an unknown portion of this
                    // journal. Wait for a complete source before replacing them.
                    if !row.get::<_, bool>(4)? {
                        saved_copilot_sessions_from_other_sources.insert(id.clone());
                    }
                    // A missing archive cannot invalidate saved history.
                    return Ok(());
                }
            }
            if client == "antigravity" {
                if has_antigravity {
                    if let Some(new_key) = migrated_antigravity_key(&key, session.as_deref())
                        .filter(|key| incoming.contains(key.as_str()))
                    {
                        // Read the former row before deletion to inherit its price and timezone.
                        batch
                            .prior_keys
                            .entry(new_key)
                            .or_insert_with(|| key.clone());
                        obsolete.push(key);
                        return Ok(());
                    }
                }
                if row.get::<_, bool>(3)?
                    && !session
                        .as_deref()
                        .is_some_and(|id| sqlite_sessions.contains(id))
                {
                    // A missing or unreadable DB leaves history intact when only RPC is available.
                    return Ok(());
                }
            }
            if sessions.contains(&(client, session)) {
                obsolete.push(key);
            }
            Ok(())
        };

        let mut by_session = tx.prepare_cached(
            "SELECT item_key, client, json_extract(body, '$.sessionId'),
                    coalesce(json_extract(body, '$.metadata.antigravitySqlite'), 0),
                    coalesce(json_extract(body, '$.metadata.copilotSdk'), 0),
                    CASE WHEN client = 'pi' THEN body END
             FROM usage_records
             WHERE source = 'local' AND batch_id = ''
               AND json_extract(body, '$.metadata.collectionMode') = 'sessionSnapshot'
               AND client = ?1 AND json_extract(body, '$.sessionId') = ?2
             ORDER BY rowid",
        )?;
        let mut by_null_session = tx.prepare_cached(
            "SELECT item_key, client, json_extract(body, '$.sessionId'),
                    coalesce(json_extract(body, '$.metadata.antigravitySqlite'), 0),
                    coalesce(json_extract(body, '$.metadata.copilotSdk'), 0),
                    CASE WHEN client = 'pi' THEN body END
             FROM usage_records
             WHERE source = 'local' AND batch_id = ''
               AND json_extract(body, '$.metadata.collectionMode') = 'sessionSnapshot'
               AND client = ?1 AND json_extract(body, '$.sessionId') IS NULL
             ORDER BY rowid",
        )?;
        let mut target_sessions: Vec<(&str, Option<&str>)> = sessions
            .iter()
            .map(|(c, s)| (c.as_str(), s.as_deref()))
            .collect();
        for id in &batch.incomplete_copilot_sdk_sessions {
            target_sessions.push(("copilot", Some(id.as_str())));
        }
        target_sessions.sort_unstable();
        target_sessions.dedup();
        for (client, session) in target_sessions {
            if let Some(session_id) = session {
                let mut rows = by_session.query(params![client, session_id])?;
                while let Some(row) = rows.next()? {
                    handle_row(row)?;
                }
            } else {
                let mut rows = by_null_session.query([client])?;
                while let Some(row) = rows.next()? {
                    handle_row(row)?;
                }
            }
        }
        if !pi_candidates.is_empty() {
            let mut stmt = tx.prepare_cached(
                "SELECT item_key, client, json_extract(body, '$.sessionId'),
                        coalesce(json_extract(body, '$.metadata.antigravitySqlite'), 0),
                        coalesce(json_extract(body, '$.metadata.copilotSdk'), 0),
                        body
                 FROM usage_records
                 WHERE source = 'local' AND batch_id = ''
                   AND json_extract(body, '$.metadata.collectionMode') = 'sessionSnapshot'
                   AND client = 'pi'
                 ORDER BY rowid",
            )?;
            let mut rows = stmt.query([])?;
            while let Some(row) = rows.next()? {
                handle_row(row)?;
            }
        }
        if has_antigravity {
            // Legacy v0.1.11 rows can match across session IDs by response key.
            // The compact JSON key begins with the client. The byte after
            // the comma is '-' in the binary ordering of this primary key.
            let mut stmt = tx.prepare_cached(
                "SELECT item_key, client, json_extract(body, '$.sessionId'),
                        coalesce(json_extract(body, '$.metadata.antigravitySqlite'), 0),
                        coalesce(json_extract(body, '$.metadata.copilotSdk'), 0),
                        NULL
                 FROM usage_records
                 WHERE source = 'local' AND batch_id = ''
                   AND item_key >= 'snapshot:[\"antigravity\",' AND item_key < 'snapshot:[\"antigravity\"-'
                   AND client = 'antigravity'
                   AND json_extract(body, '$.metadata.collectionMode') = 'sessionSnapshot'
                 ORDER BY rowid",
            )?;
            let mut rows = stmt.query([])?;
            while let Some(row) = rows.next()? {
                handle_row(row)?;
            }
        }
        obsolete
    };
    // These keys are generated by the same snapshot identity as the parser.
    // Do not remove a key still owned by a visible Desktop message in this batch.
    obsolete.extend(
        batch.covered_devin_keys.into_iter().filter(|key| !incoming.contains(key.as_str())),
    );
    let obsolete_set: HashSet<&str> = obsolete.iter().map(String::as_str).collect();
    let mut read_prior = tx.prepare_cached(
        "SELECT r.body, r.estimated_cost, h.usd FROM usage_records r
         LEFT JOIN cache_savings_history h USING(source, batch_id, item_key)
         WHERE r.source='local' AND r.batch_id='' AND r.item_key=?1",
    )?;
    for mut record in batch.records {
        if record.client == "copilot"
            && record.session_id.as_ref().is_some_and(|id| {
                saved_copilot_sessions_from_other_sources.contains(id)
            })
        {
            batch.result.unchanged += 1;
            continue;
        }
        let has_hermes_allocation = record.metadata["hermesUsageGroup"].is_string();
        let is_incomplete_copilot = record.client == "copilot"
            && record
                .session_id
                .as_ref()
                .is_some_and(|id| batch.incomplete_copilot_sdk_sessions.contains(id));
        let fingerprint = (record.client != "codex" && !has_hermes_allocation && !is_incomplete_copilot)
            .then(|| record_fingerprint(&record));
        if !obsolete_set.contains(record.key.as_str())
            && fingerprint.is_some_and(|raw| record_cache.fingerprints.get(&record.key) == Some(&raw))
        {
            batch.result.unchanged += 1;
            continue;
        }
        let read_prior_row = |row: &rusqlite::Row<'_>| {
            Ok((row.get::<_, String>(0)?, row.get::<_, Option<f64>>(1)?, row.get::<_, Option<f64>>(2)?))
        };
        let mut prior = read_prior.query_row([&record.key], read_prior_row).optional()?;
        let is_new = prior.is_none();
        if !is_new && is_incomplete_copilot {
            // An incomplete journal can only append deltas. A missing
            // baseline may make it interpret known events differently.
            batch.result.unchanged += 1;
            continue;
        }
        if is_new {
            if let Some(key) = batch.prior_keys.get(&record.key) {
                prior = read_prior.query_row([key], read_prior_row).optional()?;
            }
        }
        let retained_hermes_estimate = has_hermes_allocation && record.estimated_cost_usd.is_some();
        if !retained_hermes_estimate {
            if let Some((id, p)) = &snapshot {
                crate::pricing::assign("local", &mut record, id, p);
            }
        }
        let mut retained_history = None;
        if let Some((prior, prior_estimate, historical_savings)) = prior {
            let mut old: UsageRecord = serde_json::from_str(&prior)?;
            if record.client == "claude" {
                // Copy existing prices without a float round trip through JSON.
                old.estimated_cost_usd = prior_estimate;
                // Attribution is independent of billing. Keep known identity
                // if only an unclassified copy of the request remains.
                if record.metadata["claudeSubagent"].is_null() {
                    if let Some(attribution) = old.metadata.get("claudeSubagent") {
                        record.metadata["claudeSubagent"] = attribution.clone();
                        record.session_id.clone_from(&old.session_id);
                    }
                }
                if let Some(attribution) = record.metadata.get("claudeSubagent") {
                    old.metadata["claudeSubagent"] = attribution.clone();
                }
            }
            if old.metadata["antigravitySqlite"] == true
                && record.metadata["antigravitySqlite"] != true
            {
                // The primary file disappeared since the last successful scan.
                batch.result.unchanged += 1;
                continue;
            }
            if matches!(record.client.as_str(), "antigravity" | "antigravity-cli") {
                // Refining hourly coverage or identifying the source is not a user-requested
                // historical reprice. Retain the former price if all billing inputs agree.
                old.metadata["granularity"] = record.metadata["granularity"].clone();
                if let Some(source) = record.metadata.get("antigravitySqlite") {
                    old.metadata["antigravitySqlite"] = source.clone();
                }
            }
            if record.client == "codex" {
                // A non-prefix row already in SQLite may be a copy or a
                // correction. Its owner must be reconciled by the full scan.
                batch.live_append = None;
                if old.session_id != record.session_id {
                    if let Some(owner) = &old.session_id {
                        record_cache.codex.remove(owner);
                    }
                }
                // Read the original SQLite value: JSON round-tripping can lose one ULP.
                old.estimated_cost_usd = prior_estimate;
                // Turn attribution and report time add no pricing evidence.
                // A partial source or older parser must not discard known attribution.
                for key in ["codexTurnId", "codexReportedMs"] {
                    if record.metadata.get(key).is_none() {
                        if let Some(value) = old.metadata.get(key) {
                            record.metadata[key] = value.clone();
                        }
                    }
                    if let Some(value) = record.metadata.get(key) {
                        old.metadata[key] = value.clone();
                    }
                }
            }
            if record.client == "codex"
                && old.tokens == record.tokens
                && old.model == record.model
                && old.provider == record.provider
                && old.timestamp_ms.is_some()
            {
                // The same event may now come from a compressed copy with a
                // different file modification time. Keep its original timing.
                record.timestamp_ms = old.timestamp_ms;
            }
            if !retained_hermes_estimate
                && (!has_hermes_allocation || old.timestamp_ms == record.timestamp_ms)
                && old.tokens == record.tokens
                && old.model == record.model
                && old.provider == record.provider
                && old.metadata == record.metadata
            {
                // 已有金额保持不可变；此前缺价格的记录采用当前首次估算。
                if old.estimated_cost_usd.is_some() || record.estimated_cost_usd.is_none() {
                    record.estimated_cost_usd = old.estimated_cost_usd;
                    record.cost_basis = old.cost_basis;
                    record.cache_savings_usd = old.cache_savings_usd;
                    retained_history = historical_savings;
                    record.price_snapshot_id = old.price_snapshot_id;
                }
            }
            // Hermes allocations already matched old timezones by timestamp.
            if !has_hermes_allocation {
                // A display/timezone preference must not silently move persisted events.
                if record.metadata["collectionMode"] == "sessionSnapshot" {
                    if let (Some(timestamp), Some(zone)) =
                        (record.timestamp_ms, old.timezone.as_deref())
                    {
                        record.date = chrono::DateTime::from_timestamp_millis(timestamp)
                            .context("invalid persisted timestamp")?
                            .with_timezone(&zone.parse::<chrono_tz::Tz>()?)
                            .format("%Y-%m-%d")
                            .to_string();
                    }
                } else {
                    record.date = old.date;
                }
                record.timezone = old.timezone;
            }
        }
        if put_record(&tx, "local", "", &record)? {
            // The row update invalidates its projection. When the archived quote
            // is retained, move its savings with it, including across key changes.
            // Keeping it in the projection preserves visibility during backfill.
            if let Some(amount) = retained_history {
                tx.execute(
                    "INSERT OR REPLACE INTO cache_savings_history(source,batch_id,item_key,usd)
                     VALUES ('local','',?1,?2)",
                    params![record.key, amount],
                )?;
            }
            batch.result.changed += 1;
            if is_new {
                batch.result.added += 1;
            } else {
                batch.result.updated += 1;
            }
        } else {
            batch.result.unchanged += 1;
        }
        tx.execute("INSERT OR IGNORE INTO coverage_choices(date,client,source,batch_id) VALUES (?1,?2,'local','')",params![record.date,record.client])?;
        if let Some(raw) = fingerprint {
            record_cache.remember(record.key, raw);
        }
    }
    drop(read_prior);
    // Keep legacy rows available until their replacement has inherited pricing.
    for key in obsolete {
        record_cache.fingerprints.remove(&key);
        batch.result.removed += tx.execute(
            "DELETE FROM usage_records WHERE source='local' AND batch_id='' AND item_key=?1",
            [key],
        )?;
    }
    batch.result.changed += batch.result.removed;
    let invalidated: HashSet<_> = batch.invalidated_turn_ids.iter().collect();
    batch
        .codex_turns
        .retain(|turn| !invalidated.contains(&turn.id));
    for id in invalidated {
        batch.result.changed += tx.execute("DELETE FROM codex_turns WHERE id=?1", [id])?;
    }
    batch.result.changed += crate::codex_turns::persist(&tx, &batch.codex_turns, &batch.timezone)?;
    let activity_changed = crate::codex_subagents::persist(&tx, &batch.codex_activity, &batch.timezone)?;
    let antigravity_changed = crate::antigravity_subagents::persist(&tx, &batch.antigravity_spawns)?;
    let ledger_changed = batch.result.changed > 0 || activity_changed || antigravity_changed;
    batch.result.revision = if ledger_changed {
        advance_revision(&tx)?
    } else {
        current_rev
    };
    let skip_noop_live_log = batch.is_live
        && !ledger_changed
        && batch.result.sources.iter().all(|s| s.errors.is_empty());
    if !skip_noop_live_log {
        tx.execute(
            "INSERT INTO scan_runs(started_at,body) VALUES (?1,?2)",
            params![
                batch.result.started_at,
                serde_json::to_string(&batch.result)?
            ],
        )?;
        // Scan diagnostics are operational state, not usage history.
        tx.execute("DELETE FROM scan_runs WHERE id NOT IN (SELECT id FROM scan_runs ORDER BY id DESC LIMIT 100)",[])?;
    }
    tx.commit()?;
    db.conversations.record(&batch.codex_activity);
    db.conversations
        .record_other(batch.other_activity, batch.is_live, &batch.result.sources);
    record_cache.revision = batch.result.revision;
    db.persisted_records = Some(record_cache);
    if let Some(cache) = scan_cache {
        cache.full_scan_clients.extend(batch.pending_client_scans);
        if !batch.is_live {
            scan_cache::share_inventory(cache);
        }
        if batch.is_live && batch.result.sources.iter().any(|s| s.client == "codex") {
            scan_cache::commit_live(cache, batch.live_append, &batch.result.sources);
        }
    }
    Ok(batch.result)
}

// [INPUT]: 接收原生应用的 JSON 请求，读取采集数据，独立刷新价格和工具别名。
// [OUTPUT]: 输出协议响应、HUD 与菜单栏使用的实时合计、工具分组和当日平均速度、设置费率目录及准确切档边界、明细有效单价、分页记录、系统时区设置、分块设备快照、年度回顾、有效来源、多工具对话详情与活动变化、回合及 Agent 工时查询、扫描状态和账本更新事件。
// [POS]: 直接转移统计结果到响应，批量提交历史解析缓存，采集与查询后回收系统堆空闲页。单写者 worker 协调采集、查询与计价。年度和订阅用量查询在独立只读连接串行执行，按请求 ID 异步回复，结束后也安排空闲回收。更新设置时保留仍在采集范围内的文件跟踪。启动时先合并官方费率和上游目录，再为新模型补价。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use crate::{
    collector::{self, DiagnosticCache, ScanBatch},
    config::Config,
    db::{revision, Database},
    import, pricing, remote_pricing,
    queries::{self, Filter},
};
use anyhow::{anyhow, bail, ensure, Result};
use serde::{de::DeserializeOwned, Deserialize};
use serde_json::{json, Value};
use std::{
    io::{self, Write},
    path::PathBuf,
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, BufReader},
    task::JoinHandle,
    time::Instant,
};
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    version: u32,
    id: String,
    operation: String,
    #[serde(default = "empty")]
    payload: Value,
}
fn empty() -> Value {
    json!({})
}
fn send(v: Value) -> Result<()> {
    let mut out = io::stdout().lock();
    serde_json::to_writer(&mut out, &v)?;
    writeln!(out)?;
    out.flush()?;
    Ok(())
}
fn reply(id: &str, r: Result<Value>) -> Result<()> {
    send(match r {
        Ok(v) => {
            // json! serializes nested expressions again. Transfer the complete
            // result instead of allocating a second tree for each report.
            let mut envelope = json!({"version":1,"id":id});
            envelope["result"] = v;
            envelope
        },
        Err(e) => {
            json!({"version":1,"id":id,"error":{"code":"invalidRequest","message":format!("{e:#}")}})
        }
    })
}

const SNAPSHOT_CHUNK_BYTES: usize = 1024 * 1024;
const MAX_REPLY_BYTES: usize = 64 * 1024 * 1024;

fn reply_snapshot(db: &mut Database, id: &str, stream: bool) -> Result<()> {
    let snapshot = match crate::device_snapshot::export(db, Config::system_timezone().name())
        .and_then(|snapshot| Ok(serde_json::to_string(&snapshot)?))
    {
        Ok(snapshot) => snapshot,
        Err(error) => return reply(id, Err(error)),
    };
    if !stream {
        let prefix = format!(
            r#"{{"version":1,"id":{},"result":"#,
            serde_json::to_string(id)?
        );
        if prefix.len() + snapshot.len() + 2 > MAX_REPLY_BYTES {
            return send(json!({
                "version":1,"id":id,"error":{"code":"snapshotTooLarge",
                "message":"The device snapshot requires a streamed request."}
            }));
        }
        let mut out = io::stdout().lock();
        writeln!(out, "{prefix}{snapshot}}}")?;
        out.flush()?;
        return Ok(());
    }

    let mut start = 0;
    let mut chunks = 0;
    while start < snapshot.len() {
        let mut end = (start + SNAPSHOT_CHUNK_BYTES).min(snapshot.len());
        while !snapshot.is_char_boundary(end) {
            end -= 1;
        }
        send(json!({
            "version":1,"id":id,"snapshotChunk":{"index":chunks,"json":&snapshot[start..end]}
        }))?;
        chunks += 1;
        start = end;
    }
    reply(id, Ok(json!({"chunks":chunks})))
}

fn payload<T: DeserializeOwned>(v: Value) -> Result<T> {
    Ok(serde_json::from_value(v)?)
}

// Replay the exact row displayed by the client, even if a new scan has replaced it.
// Snapshot IDs are content hashes. Retain just the last parsed catalog per worker.
fn record_pricing(
    db: &Database,
    cached: &mut Option<(String, pricing::PriceSnapshot)>,
    value: Value,
) -> Result<Value> {
    let detail: queries::Detail = payload(value)?;
    detail.record.validate()?;
    let id = detail.record.price_snapshot_id.as_deref().ok_or_else(|| anyhow!("missing price snapshot ID"))?;
    let snapshot = match cached {
        Some((key, snapshot)) if key == id => snapshot,
        _ => &mut cached.insert((id.to_owned(), pricing::load_snapshot(&db.connection, id)?)).1,
    };
    Ok(serde_json::to_value(snapshot.record_pricing(&detail.source, &detail.record))?)
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ImportFile {
    source: String,
    path: PathBuf,
    timezone: Option<String>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ImportApply {
    id: String,
    #[serde(default)]
    options: import::ApplyOptions,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Id {
    id: String,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FilePath {
    path: PathBuf,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Reprice {
    #[serde(default)]
    filter: Filter,
    snapshot_id: String,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Breakdown {
    group_by: String,
    #[serde(flatten)]
    filter: Filter,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SpeedWindow {
    timestamp_from_ms: i64,
    timestamp_to_ms: i64,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct AnnualRecap {
    year: i32,
}
enum BackgroundRead {
    Recap(Option<i32>),
    Subscription(crate::subscription_usage::Query),
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Export {
    path: PathBuf,
    format: String,
    #[serde(default)]
    filter: Filter,
}
pub fn sources(db: &Database) -> Result<Value> {
    let mut stmt=db.connection.prepare("SELECT r.source,r.batch_id,r.client,count(*),sum(r.tokens),min(r.date),max(r.date),sum(CASE WHEN c.source=r.source AND c.batch_id=r.batch_id THEN r.tokens ELSE 0 END) FROM usage_records r LEFT JOIN coverage_choices c ON r.date=c.date AND r.client=c.client GROUP BY r.source,r.batch_id,r.client")?;
    let coverage=stmt.query_map([],|r|Ok(json!({"source":r.get::<_,String>(0)?,"batchId":r.get::<_,String>(1)?,"client":r.get::<_,String>(2)?,"records":r.get::<_,i64>(3)?,"tokens":r.get::<_,i64>(4)?,"from":r.get::<_,String>(5)?,"to":r.get::<_,String>(6)?,"selectedTokens":r.get::<_,i64>(7)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let mut stmt = db
        .connection
        .prepare("SELECT id,active,created_at,body FROM import_batches ORDER BY id DESC")?;
    let batches = stmt
        .query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, bool>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
            ))
        })?
        .map(|r| {
            let (id, active, created, body) = r?;
            let v: Value = serde_json::from_str(&body)?;
            Ok(json!({"id":id.to_string(),"active":active,"createdAt":created,"preview":v["view"]}))
        })
        .collect::<Result<Vec<_>>>()?;
    Ok(json!({"coverage":coverage,"batches":batches,"clients":crate::clients::catalog()}))
}
pub fn prices(db: &Database) -> Result<Value> {
    price_response(db, false)
}

fn price_response(db: &Database, for_settings: bool) -> Result<Value> {
    let mut stmt=db.connection.prepare("SELECT provider,model,sum(tokens) FROM effective_usage WHERE estimated_cost IS NULL GROUP BY provider,model ORDER BY sum(tokens) DESC")?;
    let missing=stmt.query_map([],|r|Ok(json!({"provider":r.get::<_,String>(0)?,"model":r.get::<_,String>(1)?,"tokens":r.get::<_,i64>(2)?})))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let mut used_stmt = db
        .connection
        .prepare("SELECT DISTINCT provider,model FROM effective_usage ORDER BY provider,model")?;
    let used_models = used_stmt
        .query_map([], |r| {
            Ok(json!({"provider":r.get::<_,String>(0)?,"model":r.get::<_,String>(1)?}))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let active = pricing::active_snapshot(&db.connection)?;
    let catalog = crate::price_catalog::entries(active.as_ref().map(|(_, snapshot)| snapshot))?;
    if for_settings {
        let entries = catalog.into_iter().map(|entry| -> Result<Value> {
            let mut rates = serde_json::to_value(&entry.rates)?;
            if let Some(values) = rates.as_object_mut() {
                values.retain(|_, value| !value.is_null());
            }
            if let Some(tier) = active.as_ref().and_then(|(_, snapshot)| snapshot.context_tier(&entry)) {
                // Rate groups include the real boundary and all long-context prices.
                rates["long_context_from"] = json!(tier.from);
                if let Some(base) = serde_json::to_value(tier.long.per_token())?.as_object() {
                    for (key, value) in base.iter().filter(|(_, value)| !value.is_null()) {
                        rates[format!("long_context_{key}")] = value.clone();
                    }
                }
            }
            Ok(json!({"provider": entry.provider, "model": entry.model, "rates": rates,
                      "schedule": entry.schedule, "explicitFree": entry.explicit_free, "allowFast": entry.allow_fast}))
        }).collect::<Result<Vec<_>>>()?;
        return Ok(json!({"current": active.map(|(id, _)| json!({"id": id})), "catalog": entries,
                         "usedModels": used_models, "missing": missing}));
    }
    let current = active.map(|(id, snapshot)| json!({"id":id,"snapshot":snapshot}));
    let mut stmt = db
        .connection
        .prepare("SELECT id,created_at FROM price_snapshots ORDER BY created_at DESC")?;
    let history = stmt
        .query_map([], |r| {
            Ok(json!({"id":r.get::<_,String>(0)?,"createdAt":r.get::<_,String>(1)?}))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(
        json!({"current":current,"catalog":catalog,"usedModels":used_models,"missing":missing,"history":history}),
    )
}
pub fn export(
    db: &mut Database,
    path: &std::path::Path,
    format: &str,
    filter: &Filter,
) -> Result<()> {
    ensure!(
        matches!(format, "json" | "csv"),
        "export format must be json or csv"
    );
    let mut f = filter.clone();
    f.limit = Some(500);
    f.offset = 0;
    let mut rows = Vec::new();
    loop {
        let report = queries::report(db, &f)?;
        let count = report.details.len();
        rows.extend(report.details);
        if count < 500 {
            break;
        }
        f.offset += 500;
    }
    let mut output = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)?;
    if format == "json" {
        serde_json::to_writer_pretty(&mut output, &rows)?;
    } else {
        writeln!(output,"date,client,provider,model,source,tokens,input,output,cache_read,cache_write,reasoning,estimated_cost_usd,source_cost_usd,cost_basis")?;
        let quoted = |s: &str| format!("\"{}\"", s.replace('"', "\"\""));
        for d in rows {
            let r = d.record;
            writeln!(
                output,
                "{},{},{},{},{},{},{},{},{},{},{},{},{},{}",
                quoted(&r.date),
                quoted(&r.client),
                quoted(&r.provider),
                quoted(&r.model),
                quoted(&d.source),
                r.tokens.checked_total()?,
                r.tokens.input,
                r.tokens.output,
                r.tokens.cache_read,
                r.tokens.cache_write,
                r.tokens.reasoning,
                r.estimated_cost_usd
                    .map(|n| n.to_string())
                    .unwrap_or_default(),
                r.source_cost_usd.map(|n| n.to_string()).unwrap_or_default(),
                quoted(r.cost_basis.as_deref().unwrap_or(""))
            )?;
        }
    }
    output.flush()?;
    Ok(())
}
fn execute(db: &mut Database, config: &mut Config, claude_titles: &mut crate::claude_subagents::CustomTitleCache, op: &str, v: Value) -> Result<Value> {
    match op {
        "overview" => Ok(serde_json::to_value(queries::overview_with_claude_paths(
            db,
            &payload(v)?,
            &config.home_dir,
            config.extra_scan_paths.get("claude").map_or(&[], Vec::as_slice),
        )?)?),
        "liveUsage" => Ok(serde_json::to_value(queries::live_usage(db, &payload(v)?)?)?),
        "insightContext" => Ok(serde_json::to_value(queries::insight_context(db, &payload(v)?)?)?),
        "detailPage" => Ok(serde_json::to_value(queries::detail_page(db, &payload(v)?)?)?),
        "conversationReport" => Ok(serde_json::to_value(crate::conversations::report(
            db, config, claude_titles, payload(v)?, chrono::Utc::now().timestamp_millis(),
        )?)?),
        "conversations" => Ok(serde_json::to_value(queries::conversations(
            db,
            &config.home_dir,
            payload(v)?,
        )?)?),
        "conversationTitle" => Ok(json!({
            "title": queries::conversation_title(&config.home_dir, &payload(v)?)
        })),
        "agentWorkHistory" => Ok(serde_json::to_value(crate::agent_work_time::history(db, payload(v)?)?)?),
        "agentWorkTime" => Ok(serde_json::to_value(crate::agent_work_time::query(
            db, &config.home_dir, payload(v)?,
        )?)?),
        "turnSpeed" => {
            let window: SpeedWindow = payload(v)?;
            let speed = crate::turn_analytics::average_speed(
                &db.connection, window.timestamp_from_ms, window.timestamp_to_ms,
            )?;
            Ok(json!({"averageSpeed": speed}))
        }
        "turnAnalytics" => {
            let filter: Filter = payload(v)?;
            let mut report = crate::turn_analytics::query(db, &filter)?;
            if filter.timestamp_from_ms.is_none() {
                report.add_conversation_titles(config, claude_titles);
            }
            Ok(serde_json::to_value(report)?)
        }
        "codexTurns" => Ok(serde_json::to_value(crate::codex_turns::query(
            db,
            &payload(v)?,
        )?)?),
        "activity" => Ok(serde_json::to_value(queries::activity(db, &payload(v)?)?)?),
        "dailySourceUsage" => Ok(serde_json::to_value(queries::daily_source_usage(db)?)?),
        "daily" => Ok(serde_json::to_value(
            queries::report(db, &payload(v)?)?.daily,
        )?),
        "details" => Ok(serde_json::to_value(
            queries::report(db, &payload(v)?)?.details,
        )?),
        "breakdown" => {
            let b: Breakdown = payload(v)?;
            let r = queries::report(db, &b.filter)?;
            Ok(serde_json::to_value(match b.group_by.as_str() {
                "client" => r.clients,
                "provider" => r.providers,
                "model" => r.models,
                _ => bail!("groupBy must be client, provider or model"),
            })?)
        }
        "sources" => sources(db),
        "prices" => price_response(db, v["forSettings"].as_bool().unwrap_or(false)),
        "settings" => {
            config.follow_system_timezone();
            Ok(serde_json::to_value(&config)?)
        }
        "defaultScanPaths" => Ok(serde_json::to_value(crate::config::default_scan_paths(&config.home_dir))?),
        "priceSnapshot" => {
            let p: Id = payload(v)?;
            Ok(serde_json::to_value(pricing::load_snapshot(
                &db.connection,
                &p.id,
            )?)?)
        }
        "importPreview" => {
            let p: ImportFile = payload(v)?;
            Ok(serde_json::to_value(import::preview_import(
                db,
                &p.source,
                &std::fs::read(p.path)?,
                p.timezone,
            )?)?)
        }
        "importApply" => {
            let p: ImportApply = payload(v)?;
            Ok(serde_json::to_value(import::apply_import(
                db, &p.id, &p.options,
            )?)?)
        }
        "importUndo" => {
            let p: Id = payload(v)?;
            import::undo_import(db, &p.id)?;
            Ok(json!({"undone":p.id}))
        }
        "repricePreview" => {
            let p: Reprice = payload(v)?;
            Ok(serde_json::to_value(pricing::preview_reprice(
                db,
                &p.filter,
                &p.snapshot_id,
            )?)?)
        }
        "repriceApply" => {
            let p: Id = payload(v)?;
            Ok(serde_json::to_value(pricing::apply_reprice(db, &p.id)?)?)
        }
        "backup" => {
            let p: FilePath = payload(v)?;
            db.backup(&p.path)?;
            Ok(json!({"path":p.path}))
        }
        "export" => {
            let p: Export = payload(v)?;
            export(db, &p.path, &p.format, &p.filter)?;
            Ok(json!({"path":p.path}))
        }
        "updateSettings" => {
            let mut value: Config = payload(v)?;
            value.follow_system_timezone();
            value.validate()?;
            value.validate_new_paths(config)?;
            value.save(&db.directory)?;
            *config = value;
            Ok(serde_json::to_value(&config)?)
        }
        _ => bail!("unknown operation: {op}"),
    }
}
// Bulk parsing stays off the IPC runtime. Cancel network futures before Tokio shuts down.
fn parser_task<T: Send + 'static>(
    work: impl std::future::Future<Output = T> + Send + 'static,
) -> JoinHandle<T> {
    let handle = tokio::runtime::Handle::current();
    tokio::task::spawn_blocking(move || {
        #[cfg(target_os = "macos")]
        return rayon::scope(|_| handle.block_on(work));
        #[cfg(not(target_os = "macos"))]
        handle.block_on(work)
    })
}

fn start_scan(
    mut config: Config,
    mut cache: DiagnosticCache,
    live_paths: Option<Option<Vec<PathBuf>>>,
) -> JoinHandle<(DiagnosticCache, Result<ScanBatch>)> {
    parser_task(async move {
        config.follow_system_timezone();
        let result = match live_paths {
            Some(paths) => collector::collect_live_changes(&config, &mut cache, paths).await,
            None => collector::collect_once(&config, &mut cache).await,
        };
        cache.finish_history();
        (cache, result)
    })
}

fn reclaim_after_batch(db: &Database) {
    let _ = db.connection.execute_batch("PRAGMA shrink_memory");
    #[cfg(target_os = "macos")]
    crate::worker_memory::release_free_pages();
}

pub async fn run(db: &mut Database, mut config: Config) -> Result<()> {
    let mut lines = BufReader::new(tokio::io::stdin()).lines();
    let mut read_job = None;
    let mut input_closed = false;
    let mut recap_cache = crate::annual_recap::RecapCache::default();
    let mut pending_reads = std::collections::VecDeque::<(String, BackgroundRead)>::new();
    let mut inspected_snapshot = None;
    let mut claude_titles = crate::claude_subagents::CustomTitleCache::default();
    let mut cache_savings = Some(crate::cache_savings::Backfill::default());
    let mut savings_due = Instant::now() + Duration::from_millis(250);
    let mut watcher = crate::codex_watch::start(&config)
        .map_err(|error| {
            eprintln!("Live source watch unavailable; periodic scanning remains active: {error}");
            error
        })
        .ok();
    let mut active_files = crate::codex_watch::ActiveFiles::new(&config);
    const ACTIVE_POLL_INTERVAL: Duration = Duration::from_millis(1000);
    const LIVE_DEBOUNCE: Duration = Duration::from_millis(250);
    const LIVE_MIN_GAP: Duration = Duration::from_millis(1500);
    let mut active_poll = tokio::time::interval(ACTIVE_POLL_INTERVAL);
    active_poll.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut live_paths = std::collections::HashSet::new();
    let mut live_rescan = false;
    let mut live_due: Option<Instant> = None;
    let mut last_live_scan: Option<Instant> = None;
    let mut scan_is_live = false;
    let mut reclaim_due = None;
    let mut manual_scan_pending = false;
    let mut overview_refresh_pending = false;
    let mut cache = None;
    let mut scan = Some(start_scan(
        config.clone(),
        DiagnosticCache::worker(&db.directory),
        None,
    ));
    let mut next_scan = Instant::now() + Duration::from_secs(config.interval_seconds);
    let mut price_task = None;
    let mut price_coverage = crate::price_coverage::CacheCoverage::default();
    let (stop_prices, _) = tokio::sync::watch::channel(());
    let mut next_price_refresh = Instant::now();
    let mut last_scan: Option<Value> = {
        use rusqlite::OptionalExtension;
        db.connection
            .query_row(
                "SELECT body FROM scan_runs ORDER BY id DESC LIMIT 1",
                [],
                |r| r.get::<_, String>(0),
            )
            .optional()?
            .map(|s| serde_json::from_str(&s))
            .transpose()?
    };
    send(json!({"version":1,"event":"ready","revision":revision(&db.connection)?}))?;
    send(json!({"version":1,"event":"scanStarted"}))?;
    loop {
        // One blocking read at a time. The writer never waits for a reader or a full queue.
        if read_job.is_none() {
            if let Some((id, read)) = pending_reads.pop_front() {
                let directory = db.directory.clone();
                let mut cache = std::mem::take(&mut recap_cache);
                let task = tokio::task::spawn_blocking(move || {
                    let result = match read {
                        BackgroundRead::Recap(year) => cache.query(&directory, year),
                        BackgroundRead::Subscription(query) => query.read(&directory),
                    };
                    (result, cache)
                });
                read_job = Some((id, task));
            } else if input_closed {
                break;
            }
        }
        tokio::select! {
         done = async { match &mut read_job {
             Some((_, task)) => task.await,
             None => std::future::pending().await,
         }} => {
             let (id, _) = read_job.take().unwrap();
             match done {
                 Ok((result, cache)) => {
                     recap_cache = cache;
                     reply(&id, result)?;
                 }
                 Err(error) => reply(&id, Err(error.into()))?,
             }
             reclaim_due = Some(Instant::now() + LIVE_MIN_GAP);
         },
         line=lines.next_line(), if !input_closed => {
          let Some(line)=line?else{input_closed = true; continue;};
          savings_due = Instant::now() + Duration::from_millis(250);
          let parsed=(||->Result<Request>{ensure!(line.len()<=1_048_576,"request exceeds 1 MiB");let r:Request=serde_json::from_str(&line)?;ensure!(r.version==1,"unsupported protocol version");ensure!(!r.id.is_empty(),"request id is required");Ok(r)})();
          let r=match parsed {Ok(r)=>r,Err(e)=>{let id=serde_json::from_str::<Value>(&line).ok().and_then(|v|v["id"].as_str().map(str::to_owned)).unwrap_or_default();reply(&id,Err(e))?;continue;}};
          let before=revision(&db.connection)?;
          // Trim after a burst of dashboard reads, never on each HUD tick.
          if matches!(r.operation.as_str(), "overview" | "insightContext" | "activity"
              | "turnAnalytics" | "agentWorkHistory" | "detailPage" | "conversationReport"
              | "prices" | "deviceUsageSnapshot") {
              reclaim_due = Some(Instant::now() + LIVE_MIN_GAP);
          }
          match r.operation.as_str() {
           "shutdown"=>{reply(&r.id,Ok(json!({"stopped":true})))?;break;},
           "scan"=>{
               let started = scan.is_none();
               let queued = scan_is_live;
               if started {
                   scan = Some(start_scan(config.clone(), cache.take().unwrap_or_else(DiagnosticCache::persistent), None));
                   send(json!({"version":1,"event":"scanStarted"}))?;
               } else if queued {
                   manual_scan_pending = true;
               }
               reply(&r.id, Ok(json!({"started":started,"queued":queued})))?;
           },
           "status"=>reply(&r.id,Ok(json!({"scanning":scan.is_some(),"lastScan":last_scan,"dataDirectory":db.directory,"revision":before,"refreshingPrices":price_task.is_some()})))?,
           "availableRecapYears" | "available_recap_years" | "annualRecap" | "annual_recap" | "subscriptionUsage" => {
               let read = match r.operation.as_str() {
                   "subscriptionUsage" => payload::<crate::subscription_usage::Query>(r.payload)
                       .and_then(|query| query.validate()).map(BackgroundRead::Subscription),
                   "annualRecap" | "annual_recap" => payload::<AnnualRecap>(r.payload).map(|p| BackgroundRead::Recap(Some(p.year))),
                   _ => Ok(BackgroundRead::Recap(None)),
               };
               match read {
                   Err(error) => reply(&r.id, Err(error))?,
                   Ok(_) if pending_reads.len() >= 16 => reply(&r.id, Err(anyhow!("background read queue is full")))?,
                   Ok(read) => pending_reads.push_back((r.id, read)),
               }
           },
           "deviceUsageSnapshot"=>reply_snapshot(db,&r.id,r.payload["stream"].as_bool() == Some(true))?,
           "recordPricing"=>reply(&r.id,record_pricing(db,&mut inspected_snapshot,r.payload))?,
           "refreshPrices"=>{
            if price_task.is_some(){reply(&r.id,Err(anyhow!("price refresh already running")))?;}else{price_task=Some(parser_task(fetch_prices(r.id, stop_prices.subscribe())));}
           },
           _=>{let result=execute(db,&mut config,&mut claude_titles,&r.operation,r.payload);
               if r.operation == "updateSettings" && result.is_ok() {
                   watcher = crate::codex_watch::start(&config).map_err(|error| { eprintln!("Live watch reconfiguration failed: {error}"); error }).ok();
                   active_files.reconfigure(&config);
                   live_rescan = true; live_due = Some(Instant::now());
               }
               reply(&r.id,result)?;},
          }
          let after=revision(&db.connection)?;if before!=after{send(json!({"version":1,"event":"usageChanged","revision":after}))?;}
         },
         _=tokio::time::sleep_until(savings_due), if cache_savings.is_some()=>{
             let before = revision(&db.connection)?;
             match cache_savings.as_mut().unwrap().step(&mut db.connection) {
                 Ok(true) => {
                     cache_savings = None;
                     let after = revision(&db.connection)?;
                     if after != before { send(json!({"version":1,"event":"usageChanged","revision":after}))?; }
                 }
                 Ok(false) => savings_due = Instant::now() + Duration::from_millis(2),
                 Err(error) => {
                     eprintln!("Cache savings history paused: {error:#}");
                     savings_due = Instant::now() + Duration::from_secs(10);
                 }
             }
         },
         result=async {match &mut scan {Some(task)=>task.await,None=>std::future::pending().await}},if scan.is_some()=>{
          scan=None;
          let was_live = scan_is_live;
          scan_is_live = false;
          if !was_live { next_scan=Instant::now()+Duration::from_secs(config.interval_seconds); }

          let before_collection = revision(&db.connection)?;
          let before_activity = db.conversations.version;
          let result=match result {
              Ok((mut c, b)) => {
                  active_files.track(c.recent_files());
                  let persisted = b.and_then(|b| collector::persist_with_cache(db, b, &mut c));
                  cache = Some(c);
                  persisted
              },
              Err(e) => Err(e.into()),
          };
          if was_live {
              let completed_at = Instant::now();
              last_live_scan = Some(completed_at);
              reclaim_due = Some(completed_at + LIVE_MIN_GAP);
              if let Some(due) = live_due {
                  live_due = Some(due.max(completed_at + LIVE_MIN_GAP));
              }
              match result {
                  Ok(r) => {
                      overview_refresh_pending |= r.revision != before_collection;
                      if before_activity != db.conversations.version || r.revision != before_collection {
                          send(json!({"version":1,"event":"conversationChanged","revision":r.revision}))?;
                      }
                      if r.changed > 0 { send(json!({"version":1,"event":"todayUsageChanged","revision":r.revision,"durationMs":r.duration_ms}))?; }
                  }
                  Err(error) => { eprintln!("Live collection failed; periodic scan will retry: {error}"); }
              }
              if manual_scan_pending {
                  manual_scan_pending = false;
                  scan = Some(start_scan(config.clone(),cache.take().unwrap_or_else(DiagnosticCache::persistent), None));
                  send(json!({"version":1,"event":"scanStarted"}))?;
              }
              continue;
          }
          match result {Ok(mut r)=>{
            // A due or in-flight refresh already expands the catalog. Booking a flat
            // cache price first would permanently preempt an official context tier.
            if price_task.is_none() && Instant::now() < next_price_refresh {
                match price_coverage.extend(db) {
                    Ok(true) => send(json!({"version":1,"event":"pricesUpdated"}))?,
                    Ok(false) => {},
                    Err(error) => send(json!({"version":1,"event":"priceRefreshFailed","message":format!("{error:#}")}))?,
                }
            }
            r.revision = revision(&db.connection)?;
            last_scan=Some(serde_json::to_value(&r)?);
            send(json!({"version":1,"event":"scanFinished","payload":r}))?;
            if r.revision != before_collection || overview_refresh_pending {
                send(json!({"version":1,"event":"usageChanged","revision":r.revision}))?;
                overview_refresh_pending = false;
            }
          },Err(e)=>send(json!({"version":1,"event":"scanFailed","message":format!("{e:#}")}))?}
          reclaim_after_batch(db);
          reclaim_due = None;
         },
         _=active_poll.tick()=>{
             let changed = active_files.changed();
             if reclaim_due.is_some_and(|due| Instant::now() >= due)
                 && changed.is_empty() && scan.is_none() && live_due.is_none() {
                 reclaim_after_batch(db);
                 reclaim_due = None;
             }
             if !changed.is_empty() {
                 live_paths.extend(changed);
                 if live_due.is_none() {
                     let now = Instant::now();
                     live_due = Some(last_live_scan.map_or(now, |last| (last + LIVE_MIN_GAP).max(now)));
                 }
             }
         },
         change=async { match &mut watcher { Some((_, rx)) => rx.recv().await, None => std::future::pending().await } }=>{
             match change {
                 Some(crate::codex_watch::Change::Paths(paths)) => { active_files.track(paths.clone()); live_paths.extend(paths); },
                 Some(crate::codex_watch::Change::Rescan) => {
                     live_rescan = true;
                     if let Ok(rebound) = crate::codex_watch::start(&config) {
                         watcher = Some(rebound);
                     }
                 }
                 None => { watcher = None; }
             }
             if live_due.is_none() {
                 let now = Instant::now();
                 let debounced = now + LIVE_DEBOUNCE;
                 live_due = Some(last_live_scan.map_or(debounced, |last| (last + LIVE_MIN_GAP).max(debounced)));
             }
         },
         _=async { match live_due { Some(due) => tokio::time::sleep_until(due).await, None => std::future::pending().await } },if scan.is_none()=>{
             let paths = if live_rescan { None } else { Some(live_paths.drain().collect()) };
             live_paths.clear(); live_rescan = false; live_due = None;
             scan_is_live = true;
             scan=Some(start_scan(config.clone(),cache.take().unwrap_or_else(DiagnosticCache::persistent),Some(paths)));
         },
         _=tokio::time::sleep_until(next_scan),if scan.is_none()=>{scan=Some(start_scan(config.clone(),cache.take().unwrap_or_else(DiagnosticCache::persistent), None));send(json!({"version":1,"event":"scanStarted"}))?;},
         _=tokio::time::sleep_until(next_price_refresh),if scan.is_none() && price_task.is_none()=>{
          next_price_refresh=Instant::now()+Duration::from_secs(86400);
          price_task=Some(parser_task(fetch_prices(String::new(), stop_prices.subscribe())));
         },
         result=async {match &mut price_task {Some(task)=>task.await,None=>std::future::pending().await}},if price_task.is_some()=>{
          price_task = None;
          let Some((id, remote, tiers, aliases, upstream)) = result? else { break };
          let result = (|| -> Result<Value> {
              let before = revision(&db.connection)?;
              let service = upstream.ok().filter(|s| s.has_pricing_data());
              let feed = match remote {
                  Ok(feed) => Some(feed),
                  Err(error) => {
                      tracing::warn!(%error, "Official price feed unavailable");
                      None
                  }
              };
              let tiers = tiers.map_err(|error| tracing::warn!(%error, "Context price feed unavailable")).ok();
              let aliases = aliases.map_err(|error| tracing::warn!(%error, "Price alias feed unavailable")).ok();
              if feed.is_none() && tiers.is_none() && aliases.is_none() && service.is_none() {
                  // Keep the last accepted snapshot and allow offline alias resolution.
                  if price_coverage.extend(db)? {
                      let after = revision(&db.connection)?;
                      if before != after {
                          send(json!({"version":1,"event":"usageChanged","revision":after}))?;
                      }
                  }
                  return Err(anyhow!("No price source available; saved prices retained"));
              }
              let snapshot_id = match aliases {
                  Some(only) if feed.is_none() && tiers.is_none() && service.is_none() =>
                      remote_pricing::apply_aliases_only(db, only)?,
                  other => remote_pricing::apply_with_aliases(db, &service.unwrap_or_else(pricing::cached_service), feed, tiers, other)?,
              };
              let after = revision(&db.connection)?;
              if before != after {
                  send(json!({"version":1,"event":"usageChanged","revision":after}))?;
              }
              Ok(json!({"id":snapshot_id}))
          })();
          if id.is_empty() { match result { Ok(value)=>send(json!({"version":1,"event":"pricesUpdated","payload":value}))?, Err(error)=>send(json!({"version":1,"event":"priceRefreshFailed","message":format!("{error:#}")}))? } } else { reply(&id,result)?; }
          reclaim_after_batch(db);
          reclaim_due = None;
         }
        }
    }
    // Unlike a Tokio task, a running blocking job cannot be aborted by
    // dropping its handle. Drop HTTP timers while the runtime still exists.
    drop(stop_prices);
    if let Some(task) = price_task {
        task.await?;
    }
    Ok(())
}

async fn fetch_prices(id: String, mut stop: tokio::sync::watch::Receiver<()>) -> Option<(
    String,
    Result<remote_pricing::Feed>,
    Result<remote_pricing::Feed>,
    Result<crate::pricing_aliases::AliasFeed>,
    Result<tokens_core::pricing::PricingService, String>,
)> {
    let (official, tiers, aliases, upstream) = tokio::select! {
        biased;
        _ = stop.changed() => return None,
        prices = async { tokio::join!(
        remote_pricing::fetch(remote_pricing::Channel::Standard),
        remote_pricing::fetch(remote_pricing::Channel::Tiers),
        remote_pricing::fetch_aliases(),
        tokens_core::pricing::PricingService::fetch_snapshot(),
        ) } => prices,
    };
    Some((id, official, tiers, aliases, upstream))
}

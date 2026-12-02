// [INPUT]: 历史导入数据、覆盖选择和账本。
// [OUTPUT]: 自动识别支持的文件格式、生成限时预览并保留可撤销的覆盖历史。
// [POS]: 导入边界；实际用量和撤销历史不受预览清理影响。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
pub mod cc_switch;
pub mod tokens_ci;
use crate::{
    db::{advance_revision, Database},
    usage::UsageRecord,
};
use anyhow::{bail, ensure, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Conflict {
    pub id: String,
    pub date: String,
    pub client: String,
    pub existing_source: String,
    pub existing_tokens: i64,
    pub incoming_tokens: i64,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ImportPreview {
    pub id: String,
    pub source: String,
    pub content_hash: String,
    pub start: String,
    pub end: String,
    pub row_count: usize,
    pub day_count: usize,
    pub tokens: i64,
    pub unpriced_tokens: i64,
    pub source_timezone: Option<String>,
    pub conflicts: Vec<Conflict>,
    #[serde(default)]
    pub partial_dates: Vec<String>,
}
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct ApplyOptions {
    pub accept_original_dates: bool,
    pub accept_partial_dates: bool,
    pub replace_conflicts: bool,
    pub resolutions: BTreeMap<String, String>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ImportResult {
    pub batch_id: String,
    pub already_imported: bool,
    pub tokens: i64,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
struct Choice {
    source: String,
    batch_id: String,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
struct Scope {
    date: String,
    client: String,
    previous: Option<Choice>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
struct StoredPreview {
    #[serde(default)]
    created_at: i64,
    view: ImportPreview,
    records: Vec<UsageRecord>,
    scopes: Vec<Scope>,
    fingerprint: String,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
struct BatchHistory {
    view: ImportPreview,
    changes: Vec<Scope>,
}
fn selected(c: &Connection, date: &str, client: &str) -> Result<Option<Choice>> {
    Ok(c.query_row(
        "SELECT source,batch_id FROM coverage_choices WHERE date=?1 AND client=?2",
        params![date, client],
        |r| {
            Ok(Choice {
                source: r.get(0)?,
                batch_id: r.get(1)?,
            })
        },
    )
    .optional()?)
}
fn client_spans<'a>(
    pairs: impl Iterator<Item = (&'a str, &'a str)>,
) -> BTreeMap<String, (String, String)> {
    let mut spans = BTreeMap::<String, (String, String)>::new();
    for (client, date) in pairs {
        let span = spans
            .entry(client.into())
            .or_insert_with(|| (date.into(), date.into()));
        if date < span.0.as_str() {
            span.0 = date.into();
        }
        if date > span.1.as_str() {
            span.1 = date.into();
        }
    }
    spans
}
fn fingerprint(c: &Connection, scopes: &[Scope]) -> Result<String> {
    let mut hash = Sha256::new();
    let mut keys: BTreeSet<(String, String)> = scopes
        .iter()
        .map(|s| (s.date.clone(), s.client.clone()))
        .collect();
    let spans = client_spans(scopes.iter().map(|s| (s.client.as_str(), s.date.as_str())));
    let mut coverage = c.prepare(
        "SELECT date,client FROM coverage_choices WHERE client=?1 AND date>=?2 AND date<=?3",
    )?;
    for (client, (from, to)) in spans {
        for row in coverage.query_map(params![client, from, to], |r| Ok((r.get(0)?, r.get(1)?)))? {
            keys.insert(row?);
        }
    }
    let mut stmt=c.prepare("SELECT source,batch_id,item_key,body FROM effective_usage WHERE date=?1 AND client=?2 ORDER BY item_key")?;
    for (date, client) in keys {
        hash.update(serde_json::to_vec(&(
            &date,
            &client,
            selected(c, &date, &client)?,
        ))?);
        for row in stmt.query_map(params![date, client], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
            ))
        })? {
            hash.update(serde_json::to_vec(&row?)?);
        }
    }
    Ok(format!("{:x}", hash.finalize()))
}
pub fn preview_import(
    db: &mut Database,
    source: &str,
    bytes: &[u8],
    timezone: Option<String>,
) -> Result<ImportPreview> {
    let source = if source == "auto" {
        match bytes.iter().find(|byte| !byte.is_ascii_whitespace()) {
            Some(b'[') => "cc-switch",
            Some(b'{') => "tokens-ci",
            _ => bail!("choose a CC Switch rollup or tokens.ci snapshot JSON file"),
        }
    } else {
        source
    };
    let mut records = match source {
        "cc-switch" => cc_switch::parse(bytes, timezone.clone())?,
        "tokens-ci" => tokens_ci::parse(bytes, timezone.clone())?,
        _ => bail!("unsupported import source: {source}"),
    };
    if let Some((id, prices)) = crate::pricing::active_snapshot(&db.connection)? {
        for record in &mut records {
            crate::pricing::assign(source, record, &id, &prices);
        }
    }
    preview_records(db, source, bytes, records, timezone)
}
pub fn preview_records(
    db: &mut Database,
    source: &str,
    bytes: &[u8],
    records: Vec<UsageRecord>,
    timezone: Option<String>,
) -> Result<ImportPreview> {
    ensure!(!records.is_empty(), "import has no usage rows");
    let start = records.iter().map(|r| r.date.clone()).min().unwrap();
    let end = records.iter().map(|r| r.date.clone()).max().unwrap();
    let mut keys: BTreeSet<(String, String)> = records
        .iter()
        .map(|r| (r.date.clone(), r.client.clone()))
        .collect();
    // A full snapshot offers every selected date/client inside its stated span,
    // including a day/model removed from the replacement snapshot.
    let spans = client_spans(records.iter().map(|r| (r.client.as_str(), r.date.as_str())));
    let mut stmt = db
        .connection
        .prepare("SELECT date,client,source FROM coverage_choices WHERE date>=?1 AND date<=?2")?;
    for row in stmt.query_map(params![start, end], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
        ))
    })? {
        let pair = row?;
        if pair.2 == source
            || spans
                .get(&pair.1)
                .is_some_and(|(from, to)| pair.0 >= *from && pair.0 <= *to)
        {
            keys.insert((pair.0, pair.1));
        }
    }
    drop(stmt);
    let mut scopes = Vec::new();
    let mut conflicts = Vec::new();
    for (date, client) in keys {
        let previous = selected(&db.connection, &date, &client)?;
        if let Some(choice) = &previous {
            if choice.source != source {
                let existing_tokens=db.connection.query_row("SELECT coalesce(sum(tokens),0) FROM effective_usage WHERE date=?1 AND client=?2",params![date,client],|r|r.get(0))?;
                let incoming_tokens = records
                    .iter()
                    .filter(|r| r.date == date && r.client == client)
                    .try_fold(0_i64, |a, r| {
                        a.checked_add(r.tokens.checked_total()?)
                            .ok_or_else(|| anyhow::anyhow!("token total overflow"))
                    })?;
                conflicts.push(Conflict {
                    id: format!("{date}|{client}"),
                    date: date.clone(),
                    client: client.clone(),
                    existing_source: choice.source.clone(),
                    existing_tokens,
                    incoming_tokens,
                });
            }
        }
        scopes.push(Scope {
            date,
            client,
            previous,
        });
    }
    let mut tokens = 0_i64;
    let mut unpriced_tokens = 0;
    for r in &records {
        let count = r.tokens.checked_total()?;
        tokens = tokens.checked_add(count).context("token total overflow")?;
        if r.estimated_cost_usd.is_none() {
            unpriced_tokens += count;
        }
    }
    let mut view = ImportPreview {
        id: String::new(),
        source: source.into(),
        content_hash: format!("{:x}", Sha256::digest(bytes)),
        start,
        end,
        row_count: records.len(),
        day_count: records
            .iter()
            .map(|r| &r.date)
            .collect::<BTreeSet<_>>()
            .len(),
        tokens,
        unpriced_tokens,
        source_timezone: timezone,
        conflicts,
        partial_dates: records
            .iter()
            .filter(|r| r.metadata["partialDay"].as_bool() == Some(true))
            .map(|r| r.date.clone())
            .collect::<BTreeSet<_>>()
            .into_iter()
            .collect(),
    };
    let state = fingerprint(&db.connection, &scopes)?;
    let tx = db.connection.transaction()?;
    view.id = crate::db::next_preview_id(&tx)?.to_string();
    tx.execute(
        "INSERT INTO import_previews(id,source,content_hash,body) VALUES (?1,?2,?3,'')",
        params![view.id, source, view.content_hash],
    )?;
    let stored = StoredPreview {
        created_at: chrono::Utc::now().timestamp(),
        view: view.clone(),
        records,
        scopes,
        fingerprint: state,
    };
    tx.execute(
        "UPDATE import_previews SET body=?1 WHERE id=?2",
        params![serde_json::to_string(&stored)?, view.id],
    )?;
    crate::db::prune_previews(&tx)?;
    tx.commit()?;
    Ok(view)
}
pub fn apply_import(db: &mut Database, id: &str, options: &ApplyOptions) -> Result<ImportResult> {
    let body: String = db
        .connection
        .query_row("SELECT body FROM import_previews WHERE id=?1 AND COALESCE(json_extract(body,'$.created_at'),0)>=unixepoch()-86400", [id], |r| {
            r.get(0)
        })
        .context("import preview does not exist")?;
    let p: StoredPreview = serde_json::from_str(&body)?;
    if let Some(batch) = db
        .connection
        .query_row(
            "SELECT id FROM import_batches WHERE source=?1 AND content_hash=?2 AND active=1",
            params![p.view.source, p.view.content_hash],
            |r| r.get::<_, i64>(0),
        )
        .optional()?
    {
        db.connection
            .execute("DELETE FROM import_previews WHERE id=?1", [id])?;
        return Ok(ImportResult {
            batch_id: batch.to_string(),
            already_imported: true,
            tokens: p.view.tokens,
        });
    }
    ensure!(
        p.view.source_timezone.is_some() || options.accept_original_dates,
        "confirm preservation of original dates: source timezone is unknown"
    );
    ensure!(p.view.partial_dates.is_empty()||options.accept_partial_dates,"snapshot includes incomplete dates; explicitly accept partial coverage or import a completed snapshot");
    for c in &p.view.conflicts {
        ensure!(
            options.replace_conflicts
                || matches!(
                    options.resolutions.get(&c.id).map(String::as_str),
                    Some("imported" | "existing")
                ),
            "choose a source for {}",
            c.id
        );
    }
    ensure!(
        fingerprint(&db.connection, &p.scopes)? == p.fingerprint,
        "coverage changed after preview; preview again"
    );
    db.backup_before("import")?;
    let tx = db.connection.transaction()?;
    ensure!(
        fingerprint(&tx, &p.scopes)? == p.fingerprint,
        "coverage changed after preview; preview again"
    );
    tx.execute(
        "INSERT INTO import_batches(source,content_hash,created_at,body) VALUES (?1,?2,?3,'')",
        params![
            p.view.source,
            p.view.content_hash,
            chrono::Utc::now().to_rfc3339()
        ],
    )?;
    let batch = tx.last_insert_rowid().to_string();
    let mut history = crate::cache_savings::Backfill::default();
    for r in &p.records {
        history.put_preview_record(&tx, &p.view.source, &batch, r)?;
    }
    let mut changes = Vec::new();
    for scope in &p.scopes {
        let key = format!("{}|{}", scope.date, scope.client);
        let conflict = scope
            .previous
            .as_ref()
            .is_some_and(|c| c.source != p.view.source);
        if conflict
            && options
                .resolutions
                .get(&key)
                .is_some_and(|s| s == "existing")
        {
            continue;
        }
        tx.execute("INSERT INTO coverage_choices(date,client,source,batch_id) VALUES (?1,?2,?3,?4) ON CONFLICT(date,client) DO UPDATE SET source=excluded.source,batch_id=excluded.batch_id",params![scope.date,scope.client,p.view.source,batch])?;
        changes.push(scope.clone());
    }
    tx.execute(
        "UPDATE import_batches SET body=?1 WHERE id=?2",
        params![
            serde_json::to_string(&BatchHistory {
                view: p.view.clone(),
                changes
            })?,
            batch
        ],
    )?;
    advance_revision(&tx)?;
    tx.execute("DELETE FROM import_previews WHERE id=?1", [id])?;
    tx.commit()?;
    Ok(ImportResult {
        batch_id: batch,
        already_imported: false,
        tokens: p.view.tokens,
    })
}
pub fn undo_import(db: &mut Database, id: &str) -> Result<()> {
    let tx = db.connection.transaction()?;
    let (active, body): (bool, String) = tx
        .query_row(
            "SELECT active,body FROM import_batches WHERE id=?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .context("import batch does not exist")?;
    ensure!(active, "batch already undone");
    let history: BatchHistory = serde_json::from_str(&body)?;
    for scope in &history.changes {
        ensure!(
            selected(&tx, &scope.date, &scope.client)?.is_some_and(|c| c.batch_id == id),
            "later coverage depends on this batch; undo later batches first"
        );
    }
    for scope in &history.changes {
        if let Some(c) = &scope.previous {
            tx.execute(
                "UPDATE coverage_choices SET source=?1,batch_id=?2 WHERE date=?3 AND client=?4",
                params![c.source, c.batch_id, scope.date, scope.client],
            )?;
        } else {
            tx.execute(
                "DELETE FROM coverage_choices WHERE date=?1 AND client=?2",
                params![scope.date, scope.client],
            )?;
        }
    }
    tx.execute("UPDATE import_batches SET active=0 WHERE id=?1", [id])?;
    advance_revision(&tx)?;
    tx.commit()?;
    Ok(())
}

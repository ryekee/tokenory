// [INPUT]: Main and parallel turn evidence from successful source reads and the configured report timezone.
// [OUTPUT]: In-memory activity for both live lists and short-lived stop markers for duplicate logs.
// [POS]: Reconcile source snapshots after commit and project live readings onto effective session totals.
use super::{sessions, Activity, Config, Filter, Query, Summary, TurnActivity, INACTIVE_MS};
use crate::{collector::SourceStatus, turn_analytics::ParseOutcome};
use anyhow::Result;
use rusqlite::{params, Connection};
use std::collections::HashMap;

pub(crate) type ActivityBatch = HashMap<&'static str, ParseOutcome>;
type LiveSessions<'a> = HashMap<&'static str, HashMap<&'a str, &'a TurnActivity>>;

pub(super) fn within_dates(config: &Config, filter: &Filter, at: i64) -> Result<bool> {
    if filter.from.is_none() && filter.to.is_none() {
        return Ok(true);
    }
    let Some(date) = chrono::DateTime::from_timestamp_millis(at) else {
        return Ok(false);
    };
    let zone = config.timezone.parse::<chrono_tz::Tz>()?;
    let day = date.with_timezone(&zone).format("%Y-%m-%d").to_string();
    Ok(filter.from.as_ref().is_none_or(|from| &day >= from)
        && filter.to.as_ref().is_none_or(|to| &day <= to))
}

impl Activity {
    pub(crate) fn record_other(
        &mut self,
        batch: ActivityBatch,
        partial: bool,
        sources: &[SourceStatus],
    ) {
        let cutoff = chrono::Utc::now().timestamp_millis() - INACTIVE_MS;
        for (client, outcome) in batch {
            let merge = partial
                || sources
                    .iter()
                    .any(|s| s.client == client && !s.errors.is_empty());
            let mut main = outcome.activity;
            main.retain(|id, _| sessions::usable(client, id));
            let changed = reconcile(self.other.entry(client).or_default(), main, merge, cutoff);
            let child_changed = reconcile(
                self.children.entry(client).or_default(),
                outcome.children,
                merge,
                cutoff,
            );
            if changed || child_changed {
                self.version += 1;
            }
        }
    }

    pub(super) fn include_live<'a>(
        &'a self,
        c: &Connection,
        config: &Config,
        query: &Query,
        selected: Option<&str>,
        now: i64,
        groups: &mut HashMap<String, HashMap<String, i64>>,
    ) -> Result<LiveSessions<'a>> {
        let mut live = LiveSessions::new();
        let filter = &query.filter;
        if selected == Some("codex")
            || (selected.is_none() && filter.source.as_deref().is_some_and(|s| s != "local"))
        {
            return Ok(live);
        }
        for (&client, sessions) in &self.other {
            if sessions.is_empty()
                || selected
                    .or(filter.client.as_deref())
                    .is_some_and(|s| s != client)
            {
                continue;
            }
            for (id, turn) in sessions {
                if !active(turn, now) || query.thread_id.as_ref().is_some_and(|key| key != id) {
                    continue;
                }
                // Existing effective rows can qualify a conversation across a date or model
                // change. Before the first usage sample we only know the turn's own fields.
                if selected.is_none() && !groups.get(client).is_some_and(|g| g.contains_key(id)) {
                    if filter.provider.is_some()
                        || filter
                            .model
                            .as_ref()
                            .is_some_and(|m| Some(m) != turn.model.as_ref())
                    {
                        continue;
                    }
                    if !within_dates(config, filter, turn.last_ms)? {
                        continue;
                    }
                }
                // A duplicate transcript can lag behind the canonical source. Never revive
                // a measured turn or an Antigravity child from its stale open copy.
                let excluded: bool = c.prepare_cached(
                    "SELECT EXISTS(SELECT 1 FROM antigravity_subagent_spawns WHERE client=?1 AND child_id=?2)
                         OR EXISTS(SELECT 1 FROM codex_turns WHERE client!='codex' AND client=?1
                                   AND json_extract(body,'$.sessionId')=?2
                                   AND json_extract(body,'$.startMs')>=?3)"
                )?.query_row(params![client, id, turn.start_ms], |row| row.get(0))?;
                if !excluded {
                    groups
                        .entry(client.into())
                        .or_default()
                        .insert(id.clone(), turn.last_ms);
                    live.entry(client).or_default().insert(id.as_str(), turn);
                }
            }
        }
        Ok(live)
    }
}

impl Summary {
    pub(super) fn apply_live(&mut self, turn: &TurnActivity) {
        self.last_ms = turn.last_ms;
        self.expires_ms = Some(turn.last_ms + INACTIVE_MS);
        if let Some(model) = &turn.model {
            self.model = Some(model.clone());
        }
        // Tool waits extend freshness, but cannot advance the denominator of a token sample.
        self.speed = rate(turn);
        self.fast = turn.fast;
    }
}

pub(super) fn rate(turn: &TurnActivity) -> Option<f64> {
    turn.sample.and_then(|(generated, reported)| {
        (generated > 0 && reported > turn.start_ms && reported <= turn.last_ms)
            .then(|| generated as f64 * 1000.0 / (reported - turn.start_ms) as f64)
    })
}

pub(super) fn active(turn: &TurnActivity, now: i64) -> bool {
    turn.active
        && turn.start_ms <= now
        && turn.last_ms <= now + 5000
        && now - turn.last_ms < INACTIVE_MS
}

// Partial reads preserve other sources and terminal markers prevent stale replays.
fn reconcile<K: Clone + Eq + std::hash::Hash>(
    current: &mut HashMap<K, TurnActivity>,
    mut observed: HashMap<K, TurnActivity>,
    merge: bool,
    cutoff: i64,
) -> bool {
    if merge {
        for (id, prior) in current.iter() {
            if observed
                .get(id)
                .is_none_or(|next| next.order() < prior.order())
            {
                observed.insert(id.clone(), prior.clone());
            }
        }
    }
    observed.retain(|_, turn| turn.active || turn.last_ms >= cutoff);
    if *current == observed {
        return false;
    }
    let changed = current.values().chain(observed.values()).any(|t| t.active);
    *current = observed;
    changed
}

#[derive(Default)]
pub(super) struct Parallel {
    pub(super) speed: f64,
    pub(super) start: i64,
    last: i64,
    expiry: i64,
    children: Vec<super::LiveChild>,
}

impl Parallel {
    pub(super) fn add(&mut self, start: i64, last: i64, child: super::LiveChild) {
        if self.start == 0 || start < self.start {
            self.start = start;
        }
        self.last = self.last.max(last);
        self.speed += child.speed.unwrap_or_default();
        self.children.push(child);
        let expiry = last + INACTIVE_MS;
        if self.expiry == 0 || expiry < self.expiry {
            self.expiry = expiry;
        }
    }
    pub(super) fn apply(&self, summary: &mut Summary) {
        // Never add a completed turn's historical average. Requery on the first expiry.
        let main = summary.expires_ms.and(summary.speed);
        summary.speed = if self.speed > 0.0 {
            Some(main.unwrap_or_default() + self.speed)
        } else {
            main
        };
        summary.children = self.children.clone();
        summary.children.sort_unstable_by(|a, b| a.id.cmp(&b.id));
        summary.fast |= summary.children.iter().any(|c| c.fast);
        summary.last_ms = summary.last_ms.max(self.last);
        summary.expires_ms = Some(summary.expires_ms.unwrap_or(self.expiry).min(self.expiry));
    }
}

type RootRates = HashMap<&'static str, HashMap<String, Parallel>>;

pub(super) fn parallel(
    db: &super::Database,
    config: &Config,
    q: &Query,
    selected: Option<&str>,
    now: i64,
    groups: &mut HashMap<String, HashMap<String, i64>>,
) -> Result<RootRates> {
    let mut rates = RootRates::new();
    let f = &q.filter;
    if selected.is_none() && f.source.as_deref().is_some_and(|s| s != "local") {
        return Ok(rates);
    }
    for client in ["codex", "claude", "antigravity", "antigravity-cli"] {
        if selected
            .or(f.client.as_deref())
            .is_some_and(|s| s != client)
        {
            continue;
        }
        let rows = match client {
            "codex" => super::codex_live::collect(db, &db.connection, now)?,
            "claude" => {
                let mut rows = HashMap::<String, Parallel>::new();
                for ((parent, id), turn) in
                    db.conversations.children.get(client).into_iter().flatten()
                {
                    if active(turn, now) && sessions::usable(client, parent) {
                        rows.entry(parent.clone()).or_default().add(
                            turn.start_ms,
                            turn.last_ms,
                            super::LiveChild {
                                id: id.clone(),
                                name: None,
                                speed: rate(turn),
                                fast: turn.fast,
                            },
                        );
                    }
                }
                rows
            }
            _ => super::antigravity_live::collect(db, &db.connection, client, now)?,
        };
        for (id, p) in &rows {
            if q.thread_id.as_ref().is_some_and(|key| key != id) {
                continue;
            }
            let group = groups.entry(client.into()).or_default();
            if selected.is_none()
                && !group.contains_key(id)
                && (f.provider.is_some() || f.model.is_some() || !within_dates(config, f, p.last)?)
            {
                continue;
            }
            let last = group.entry(id.clone()).or_default();
            *last = (*last).max(p.last);
        }
        rates.insert(client, rows);
    }
    Ok(rates)
}

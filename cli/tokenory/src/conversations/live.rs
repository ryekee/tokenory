// [INPUT]: Main-turn evidence from successful source reads and the configured report timezone.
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
            let current = self.other.entry(client).or_default();
            let mut observed = outcome.activity;
            // A targeted read or an inaccessible file cannot close a different session.
            // A complete snapshot also retires sessions whose files have disappeared.
            if partial
                || sources
                    .iter()
                    .any(|s| s.client == client && !s.errors.is_empty())
            {
                for (id, prior) in current.iter() {
                    if observed
                        .get(id)
                        .is_none_or(|next| next.order() < prior.order())
                    {
                        observed.insert(id.clone(), prior.clone());
                    }
                }
            }
            // A cancellation can leave no completed speed sample in the database.
            // Keep that boundary while an older copy could still qualify as live.
            observed.retain(|id, turn| {
                (turn.active || turn.last_ms >= cutoff) && sessions::usable(client, id)
            });
            if *current != observed {
                if current.values().any(|turn| turn.active)
                    || observed.values().any(|turn| turn.active)
                {
                    self.version += 1;
                }
                *current = observed;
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
                if !turn.active
                    || turn.start_ms > now
                    || turn.last_ms > now + 5_000
                    || now - turn.last_ms >= INACTIVE_MS
                    || query.thread_id.as_ref().is_some_and(|key| key != id)
                {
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
        self.speed = turn.sample.and_then(|(generated, reported)| {
            (generated > 0 && reported > turn.start_ms && reported <= turn.last_ms)
                .then(|| generated as f64 * 1000.0 / (reported - turn.start_ms) as f64)
        });
    }
}

// [INPUT]: Committed App/CLI child samples and client-scoped transcript edges.
// [OUTPUT]: Concurrent generated-token rates by top-level conversation.
// [POS]: Live-only projection. No transcript or external source is opened here.
use super::{live, Database, Parallel, TurnActivity};
use anyhow::Result;
use rusqlite::{Connection, OptionalExtension};
use std::collections::HashMap;

pub(super) fn collect(
    db: &Database,
    c: &Connection,
    client: &str,
    now_ms: i64,
) -> Result<HashMap<String, Parallel>> {
    let mut totals = HashMap::<String, Parallel>::new();
    if !matches!(client, "antigravity" | "antigravity-cli") {
        return Ok(totals);
    }
    // Older databases lack parent_references. Their samples appear in other,
    // but only a confirmed parent edge can qualify them as children.
    let other = db.conversations.other.get(client);
    let children = db.conversations.children.get(client);
    if children.is_none() && other.is_none() {
        return Ok(totals);
    }
    // A stopped copy wins ties against older, incomplete copies. Keep the
    // index local to the committed child observations, not the full ledger.
    let mut samples = HashMap::<&str, &TurnActivity>::new();
    for ((_, id), turn) in children.into_iter().flatten() {
        if samples
            .get(id.as_str())
            .is_none_or(|old| turn.order() > old.order())
        {
            samples.insert(id.as_str(), turn);
        }
    }
    for (id, turn) in other.into_iter().flatten() {
        let replace = match samples.get(id.as_str()) {
            Some(old) => turn.order() > old.order(),
            None => live::active(turn, now_ms),
        };
        if replace {
            samples.insert(id.as_str(), turn);
        }
    }
    // Walk only fresh candidates via the (client, child_id) primary key.
    // UNION terminates cycles, which cannot yield a parentless root.
    let mut owner = c.prepare_cached(
        "WITH RECURSIVE parents(id) AS (
            SELECT parent_id FROM antigravity_subagent_spawns WHERE client=?1 AND child_id=?2
            UNION
            SELECT a.parent_id FROM parents p JOIN antigravity_subagent_spawns a
                ON a.client=?1 AND a.child_id=p.id
        ) SELECT id,(SELECT name FROM antigravity_subagent_spawns WHERE client=?1 AND child_id=?2) FROM parents p WHERE NOT EXISTS (
            SELECT 1 FROM antigravity_subagent_spawns a WHERE a.client=?1 AND a.child_id=p.id
        )",
    )?;
    for (child, turn) in samples {
        if !live::active(turn, now_ms) {
            continue;
        }
        let Some((id, name)) = owner
            .query_row([client, child], |r| Ok((r.get::<_, String>(0)?, r.get(1)?)))
            .optional()?
        else {
            continue;
        };
        if super::sessions::usable(client, &id) {
            totals.entry(id).or_default().add(
                turn.start_ms,
                turn.last_ms,
                super::LiveChild {
                    id: child.to_owned(),
                    name,
                    speed: live::rate(turn),
                    fast: turn.fast,
                },
            );
        }
    }
    Ok(totals)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::conversations::INACTIVE_MS;

    #[test]
    fn parallel_children_follow_indexed_edges_across_generations_with_client_isolation() {
        let tmp = tempfile::tempdir().unwrap();
        let mut db = Database::open(tmp.path()).unwrap();
        let now = INACTIVE_MS + 50_000;
        let sample = |tokens: i64| TurnActivity {
            fast: false,
            turn_id: "turn".into(),
            start_ms: now - 10_000,
            last_ms: now - 500,
            model: None,
            sample: Some((tokens, now - 5_000)),
            active: true,
        };
        for (client, root) in [("antigravity", "app"), ("antigravity-cli", "cli")] {
            let children = db.conversations.children.entry(client).or_default();
            for (child, parent, turn) in [
                ("direct", root, sample(50)),
                (
                    "no-rate",
                    root,
                    TurnActivity {
                        sample: None,
                        ..sample(0)
                    },
                ),
                ("nested", "direct", sample(25)),
                (
                    "stopped",
                    root,
                    TurnActivity {
                        active: false,
                        ..sample(125)
                    },
                ),
                (
                    "expired",
                    root,
                    TurnActivity {
                        start_ms: now - INACTIVE_MS - 10_000,
                        last_ms: now - INACTIVE_MS,
                        sample: Some((300, now - INACTIVE_MS - 500)),
                        ..sample(300)
                    },
                ),
                ("loop-a", "loop-b", sample(100)),
                ("loop-b", "loop-a", sample(100)),
            ] {
                db.connection.execute(
                    "INSERT INTO antigravity_subagent_spawns(client,child_id,parent_id) VALUES(?1,?2,?3)",
                    [client,child,parent],
                ).unwrap();
                children.insert((String::new(), child.into()), turn);
            }
            children.insert((String::new(), "unlinked".into()), sample(200));
            // An older copy without parent_references cannot revive a stopped child.
            let other = db.conversations.other.entry(client).or_default();
            other.insert("stopped".into(), sample(125));
            other.insert("direct".into(), sample(50));
            other.insert(root.into(), sample(900));
        }
        for (client, root) in [("antigravity", "app"), ("antigravity-cli", "cli")] {
            let totals = collect(&db, &db.connection, client, now).unwrap();
            assert_eq!(totals.len(), 1);
            assert_eq!(totals[root].speed, 15.0);
            assert!(collect(&db, &db.connection, client, now + INACTIVE_MS)
                .unwrap()
                .is_empty());
        }
    }
}

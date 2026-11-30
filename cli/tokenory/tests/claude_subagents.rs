use serde_json::{json, Value};
use tokenory::{
    collector::{collect_once, persist, DiagnosticCache},
    config::Config,
    db::Database,
    device_snapshot,
    queries::{overview, Filter},
};

#[tokio::test]
async fn claude_same_role_agents_and_resumed_usage_keep_their_identity() {
    let home = tempfile::tempdir().unwrap();
    let data = tempfile::tempdir().unwrap();
    let project = home.path().join(".claude/projects/example");
    let agents = project.join("parent/subagents");
    std::fs::create_dir_all(&agents).unwrap();
    let message = |id: &str, day: &str, tokens: i64| {
        json!({
            "type": "assistant", "timestamp": format!("2026-11-{day}T10:00:00Z"),
            "requestRef": format!("req-{id}"),
            "message": {"id": id, "model": "claude-sonnet-4", "usage": {"input_tokens": tokens}}
        })
    };
    std::fs::write(
        project.join("parent.jsonl"),
        [
            message("main", "30", 50).to_string(),
            json!({"type":"ai-title","sessionId":"parent","aiTitle":"Initial title"}).to_string(),
            json!({"type":"ai-title","sessionId":"parent","aiTitle":"  Claude   parent  session  "}).to_string(),
            json!({"type":"ai-title","sessionId":"another","aiTitle":"Wrong session"}).to_string(),
        ].join("\n"),
    )
    .unwrap();
    for (id, requests) in [
        (
            "first",
            vec![message("a", "29", 10), message("b", "30", 20)],
        ),
        ("second", vec![message("c", "29", 30)]),
    ] {
        let mut lines = vec![json!({
            "type": "user", "isSidechain": true, "sessionId": "parent", "agentId": id,
            "timestamp": "2026-11-29T09:59:00Z"
        })
        .to_string()];
        for mut request in requests {
            request["isSidechain"] = true.into();
            request["sessionId"] = "parent".into();
            request["agentId"] = id.into();
            lines.push(request.to_string());
            lines.push(request.to_string());
        }
        std::fs::write(agents.join(format!("agent-{id}.jsonl")), lines.join("\n")).unwrap();
        std::fs::write(
            agents.join(format!("agent-{id}.meta.json")),
            r#"{"agentType":"Explore"}"#,
        )
        .unwrap();
    }

    let config = Config {
        home_dir: home.path().into(),
        timezone: "Asia/Shanghai".into(),
        ..Default::default()
    };
    let mut db = Database::open(data.path()).unwrap();
    let mut cache = DiagnosticCache::default();
    for _ in 0..2 {
        let batch = collect_once(&config, &mut cache).await.unwrap();
        persist(&mut db, batch).unwrap();
    }

    let all = overview(&mut db, &Filter::default(), home.path()).unwrap();
    let all: Value = serde_json::to_value(all).unwrap();
    assert_eq!(all["summary"]["tokens"], 110);
    for field in ["claudeSubagents", "sharedClaudeSubagents"] {
        assert_eq!(
            all[field]["conversations"][0]["title"],
            "Claude parent session"
        );
    }
    let agents = &all["claudeSubagents"];
    assert_eq!(agents["starts"], 2);
    assert_eq!(agents["tokens"], 60);
    assert_eq!(agents["conversations"][0]["mainTokens"], 50);
    assert_eq!(
        agents["conversations"][0]["agents"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
    assert_eq!(agents["conversations"][0]["agents"][0]["name"], "Explore");

    std::fs::write(
        project.join("parent.jsonl"),
        [
            json!({"type":"custom-title","sessionId":"parent","customTitle":"Renamed parent"})
                .to_string(),
            json!({"type":"ai-title","sessionId":"parent","aiTitle":"Later automatic title"})
                .to_string(),
        ]
        .join("\n"),
    )
    .unwrap();
    let filter = Filter {
        from: Some("2026-11-30".into()),
        to: Some("2026-11-30".into()),
        ..Default::default()
    };
    let next_day = serde_json::to_value(overview(&mut db, &filter, home.path()).unwrap()).unwrap();
    assert_eq!(next_day["claudeSubagents"]["starts"], 0);
    assert_eq!(
        next_day["claudeSubagents"]["conversations"][0]["title"],
        "Renamed parent"
    );
    assert_eq!(next_day["claudeSubagents"]["tokens"], 20);

    let snapshot =
        serde_json::to_value(device_snapshot::export(&mut db, "Asia/Shanghai").unwrap()).unwrap();
    let counts = snapshot["claudeSubagentStarts"].as_array().unwrap();
    assert_eq!(
        counts
            .iter()
            .find(|row| row["provider"].is_null() && row["model"].is_null())
            .unwrap()["count"],
        2
    );
    assert!(counts.iter().all(|row| row["date"] == "2026-11-29"));
}

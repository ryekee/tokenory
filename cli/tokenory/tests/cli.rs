// [INPUT]: Isolated ledger and CLI subprocesses.
// [OUTPUT]: Report validation and worker lock exit-code contract.
// [POS]: CLI integration tests.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
use assert_cmd::Command;
use fs2::FileExt;

#[test]
fn app_command_lock_contention_returns_temporary_failure() {
    let dir = tempfile::tempdir().unwrap();
    let command = |args: &[&str]| {
        let mut child = Command::new(assert_cmd::cargo::cargo_bin!("tokenory"));
        child
            .env("HOME", dir.path())
            .arg("--data-dir")
            .arg(dir.path())
            .args(args)
            .timeout(std::time::Duration::from_secs(10));
        child
    };
    let worker = || command(&["worker", "--stdio"]);
    let path = dir.path().join("writer.lock");
    let lock = std::fs::File::create(&path).unwrap();
    lock.try_lock_exclusive().unwrap();
    worker().assert().code(75).stdout("");
    command(&["restore", "unused"]).assert().code(75);
    command(&["compact"])
        .assert()
        .code(1)
        .stderr(predicates::str::contains(
            "Tokenory writer is already running",
        ));

    drop(lock);
    assert!(path.exists());
    worker()
        .assert()
        .success()
        .stdout(predicates::str::contains("\"event\":\"ready\""));
}

#[test]
fn worker_lock_open_error_is_not_contention() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::create_dir(dir.path().join("writer.lock")).unwrap();
    Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
        .env("HOME", dir.path())
        .arg("--data-dir")
        .arg(dir.path())
        .args(["worker", "--stdio"])
        .assert()
        .code(1);
}

#[test]
fn report_is_json_and_invalid_dates_fail() {
    let t = tempfile::tempdir().unwrap();
    let result = Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
        .args(["--data-dir", t.path().to_str().unwrap(), "report"])
        .assert()
        .success();
    let json: serde_json::Value = serde_json::from_slice(&result.get_output().stdout).unwrap();
    assert_eq!(json["summary"]["tokens"], 0);
    Command::new(assert_cmd::cargo::cargo_bin!("tokenory"))
        .args([
            "--data-dir",
            t.path().to_str().unwrap(),
            "report",
            "--from",
            "2026-02-30",
        ])
        .assert()
        .failure();
}

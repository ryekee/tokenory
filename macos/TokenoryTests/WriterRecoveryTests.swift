// [INPUT]: Bundled helper and a temporary ledger with an independently held writer.lock.
// [OUTPUT]: Check centered, content-sized recovery actions in both appearances, hidden HUD recovery, startup retry, newer ledger guidance, date navigation restoration, delayed guidance, automatic reopening, retry and cancellation at quit.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class WriterRecoveryTests: XCTestCase {
    private func fixture() throws -> (UsageStore, FileHandle) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(EngineSettings(homeDir: root.path, intervalSeconds: 86400,
                                                 timezone: "Asia/Shanghai", extraScanPaths: [:]))
            .write(to: root.appending(path: "settings.json"))
        let path = root.appending(path: "writer.lock")
        try Data().write(to: path)
        let owner = try FileHandle(forWritingTo: path)
        XCTAssertEqual(flock(owner.fileDescriptor, LOCK_EX | LOCK_NB), 0)
        let store = UsageStore(directory: root)
        let engine = store.engine
        addTeardownBlock {
            await store.cancelStartup()
            await engine.stop()
            try? owner.close()
            try FileManager.default.removeItem(at: root)
        }
        return (store, owner)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(condition())
    }

    func testRestoreContentionDoesNotExposeDiagnostics() async throws {
        let (store, owner) = try fixture()
        defer { try? owner.close() }
        do {
            try await store.engine.restore(from: store.dataDirectory.appending(path: "unused"))
            XCTFail("Restore must not write while the ledger is in use")
        } catch let error as EngineError {
            XCTAssertEqual(error.code, "writerBusy")
            XCTAssertEqual(error.message, L("ledger.busy.detail"))
        }
    }

    func testMissingReadyTimesOutWithoutClaimingContention() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "silent-worker")
        // Keep the executable unchanged across retries. The first process waits for
        // EOF and only a second launch can report the incompatible ledger.
        try """
        #!/bin/sh
        if [ -f "$0.started" ]; then
            echo 'database was created by a newer Tokenory version' >&2
            exit 1
        fi
        : > "$0.started"
        while read -r line; do :; done
        """.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: root, requestTimeout: .seconds(1))
        let store = UsageStore(engine: engine, directory: root)
        store.start()
        try await waitFor { store.error != nil }
        XCTAssertFalse(store.connected)
        XCTAssertFalse(store.writerBlocked)
        XCTAssertEqual(store.error, L("error.timeout"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: helper.path + ".started"))
        await store.retryReport()
        try await waitFor { store.error != nil }
        XCTAssertEqual(store.errorAction, .reinstall)
        XCTAssertEqual(store.error, L("recovery.newer"))
        await engine.stop()
    }

    func testShortHandoffDoesNotShowFailure() async throws {
        let (store, owner) = try fixture()
        store.start()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(store.connected)
        XCTAssertNil(store.error)
        XCTAssertNil(store.reportLoadError)
        try owner.close()
        try await waitFor { store.connected && store.report != nil }
        XCTAssertNil(store.error)
    }

    func testPersistentContentionExplainsRecoveryThenReopensAutomatically() async throws {
        let (store, owner) = try fixture()
        store.start()
        try await waitFor { store.writerBlocked }
        let warning = try XCTUnwrap(WorkspaceWarning.writer(store))
        XCTAssertEqual(warning.title, L("ledger.busy.title"))
        XCTAssertEqual(warning.detail, store.reportLoadError)
        XCTAssertEqual(warning.secondary?.title, L("ledger.help"))
        XCTAssertEqual(warning.action, L("action.retry"))
        try checkRecoveryWindows(store)
        XCTAssertFalse(store.connected)
        try owner.close()
        try await waitFor { store.connected && store.report != nil }
        XCTAssertNil(WorkspaceWarning.writer(store))
        XCTAssertNil(store.error)
        XCTAssertNil(store.reportLoadError)
    }

    func testHiddenRecoveryRestoresLiveUsageBeforeDashboardIsOpened() async throws {
        let (store, owner) = try fixture()
        store.dashboardIsVisible = false
        store.start()
        try await waitFor { store.writerBlocked }
        try owner.close()
        try await waitFor { store.connected && store.today != nil }
        XCTAssertFalse(store.writerBlocked)
        XCTAssertNil(store.report)
        XCTAssertNil(store.activity)
        store.dashboardIsVisible = true
        await store.refresh()
        XCTAssertNotNil(store.report)
        XCTAssertNil(store.reportLoadError)
    }

    func testManualRetryAndQuitWhileBlocked() async throws {
        let (store, owner) = try fixture()
        store.start()
        try await waitFor { store.writerBlocked }
        store.cancelStartup()
        try owner.close()
        try await Task.sleep(for: .milliseconds(2200))
        XCTAssertFalse(store.connected)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 800, height: 640),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        store.dashboardIsVisible = true
        window.contentView = DashboardView(store: store)
        window.orderBack(nil)
        defer { store.dashboardIsVisible = false; window.contentView = nil; window.close() }
        let toolbar = try XCTUnwrap(window.toolbar)
        let controls = toolbar.items.filter { ["filters", "dates", "today"].contains($0.itemIdentifier.rawValue) }
        XCTAssertEqual(controls.count, 3)
        XCTAssertTrue(controls.allSatisfy(\.isHidden))
        try XCTUnwrap(WorkspaceWarning.writer(store)).retry()
        try await waitFor { store.connected && store.report != nil && controls.allSatisfy { !$0.isHidden } }
        XCTAssertFalse(store.writerBlocked)
    }

    private func checkRecoveryWindows(_ store: UsageStore) throws {
        let language = UserDefaults.standard.object(forKey: "appLanguage")
        defer { UserDefaults.standard.set(language, forKey: "appLanguage") }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let previousVisibility = store.dashboardIsVisible
        store.dashboardIsVisible = true
        defer { store.dashboardIsVisible = previousVisibility }
        for (locale, width, appearance) in [("zh-Hans", 1080, NSAppearance.Name.darkAqua), ("en", 800, .aqua)] {
            UserDefaults.standard.set(locale, forKey: "appLanguage")
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: 640),
                                  styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            let dashboard = DashboardView(store: store)
            window.contentView = dashboard
            window.orderBack(nil)
            defer { window.contentView = nil; window.close() }
            dashboard.layoutSubtreeIfNeeded()
            let controls = views(dashboard).filter { !$0.isHiddenOrHasHiddenAncestor }
            let recovery = try XCTUnwrap(controls.compactMap { $0 as? WorkspaceRecoveryView }.first)
            let buttons = controls.compactMap { $0 as? NSButton }
            let primary = try XCTUnwrap(buttons.first { $0.title == L("action.retry") })
            let help = try XCTUnwrap(buttons.first { $0.title == L("ledger.help") })
            XCTAssertNotNil(primary.bezelColor)
            XCTAssertNil(help.bezelColor)
            for button in [primary, help] {
                XCTAssertTrue(try XCTUnwrap(button as? WorkspaceButton).isWorkspaceAction)
                XCTAssertEqual(button.frame.height, WorkspaceLayout.controlHeight, accuracy: 0.5)
                XCTAssertEqual(button.frame.width, WorkspaceBezel.actionWidth(button.title), accuracy: 0.5)
            }
            XCTAssertLessThan(primary.convert(primary.bounds, to: recovery).maxY, help.convert(help.bounds, to: recovery).minY)
            for key in ["action.retry", "ledger.help"] {
                let button = try XCTUnwrap(buttons.first { $0.title == L(key) })
                XCTAssertTrue(dashboard.bounds.contains(button.convert(button.bounds, to: dashboard)))
                XCTAssertEqual(button.convert(button.bounds, to: recovery).midX, recovery.bounds.midX, accuracy: 1)
                XCTAssertGreaterThanOrEqual(button.bounds.width + 1, button.fittingSize.width)
            }
            let detail = try XCTUnwrap(controls.compactMap { $0 as? NSTextField }.first { $0.stringValue == L("ledger.busy.detail") })
            XCTAssertTrue(dashboard.bounds.contains(detail.convert(detail.bounds, to: dashboard)))
            XCTAssertGreaterThanOrEqual(detail.bounds.height + 1, detail.sizeThatFits(.init(width: detail.bounds.width, height: 1000)).height)
        }
    }

    func testMissingHelperOffersDownloadInsteadOfRetrying() async throws {
        let empty = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = UsageStore(engine: EngineClient(helper: empty, directory: empty), directory: empty)
        store.start()
        try await waitFor { store.error != nil }
        let issue = try XCTUnwrap(WorkspaceWarning.global(store))
        XCTAssertEqual(issue.action, L("recovery.download"))
        XCTAssertEqual(issue.detail, L("error.missing_helper"))
        XCTAssertEqual(store.errorAction, .reinstall)
        store.cancelStartup()
    }

    func testDiagnosticsDoNotLeakIntoRecoveryGuidance() async {
        let privateText = "SQLite error 35: /Users/example/secret.db"
        for (operation, detail, key) in [
            ("overview", privateText, "recovery.retry"),
            ("scan", privateText, "recovery.scan"),
            ("backup", "No space left on device: " + privateText, "recovery.space"),
            ("restore", "backup integrity check failed: " + privateText, "recovery.restore"),
            ("export", "permission denied: " + privateText, "recovery.permission"),
            ("importPreview", privateText, "recovery.import"),
            ("importApply", "coverage changed after preview", "recovery.preview"),
            ("refreshPrices", privateText, "recovery.network")
        ] {
            let error = EngineError(code: "invalidRequest", message: detail, operation: operation)
            XCTAssertEqual(error.localizedDescription, L(key))
            XCTAssertFalse(error.localizedDescription.contains("secret.db"))
            for locale in ["en", "zh-Hans"] { XCTAssertNotEqual(Localization.string(key, language: locale), key) }
        }
        let store = UsageStore()
        await store.consume(EngineEnvelope(version: 1, id: nil, result: nil, error: nil, event: "stopped",
                                           payload: nil, message: privateText, revision: nil))
        XCTAssertEqual(store.error, L("error.stopped"))
    }

    func testLocalizedGuidance() {
        for language in ["zh-Hans", "en"] {
            let steps = Localization.string("ledger.steps", language: language)
            XCTAssertEqual(steps.components(separatedBy: "\n\n").count, 3)
            for key in ["ledger.busy.title", "ledger.busy.detail", "ledger.older.title", "ledger.quit", "ledger.help", "ledger.steps"] {
                let text = Localization.string(key, language: language)
                XCTAssertNotEqual(text, key)
                for term in ["实例", "writer.lock", "os error", "Rust", "进程", "instance"] {
                    XCTAssertFalse(text.contains(term))
                }
            }
            XCTAssertTrue(Localization.format("ledger.older.detail", ["0.2.1"], language: language).contains("0.2.1"))
        }
    }
}

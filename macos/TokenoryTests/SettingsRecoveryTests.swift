// [INPUT]: Local settings drafts and isolated helper responses.
// [OUTPUT]: Checks retry actions, retained paths, backup layout and stale import and pricing previews.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class SettingsRecoveryTests: XCTestCase {
    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    func testMissingDefaultPathsOfferOneRetryAndRetainExistingValues() {
        let prefs = PrefSession(store: UsageStore())
        prefs.collectionDraftInitialized = true
        prefs.defaultPathsFailed = true
        let empty = descendants(prefs.pathCard())
        XCTAssertEqual(empty.compactMap { $0 as? PrefButton }.filter { $0.title == L("action.retry") }.count, 1)
        XCTAssertFalse(empty.contains { ($0 as? PrefButton)?.title == L("settings.save") })
        XCTAssertFalse(empty.contains { $0 is NSTextView })
        prefs.scanPaths[prefs.selectedClient] = "~/Projects"
        let retained = descendants(prefs.pathCard()).compactMap { $0 as? NSTextView }
        XCTAssertTrue(retained.contains { $0.string == "~/Projects" })
        prefs.setOperationStatus(.failed("failure"), for: .saveCollection)
        prefs.clearSavedCollectionStatus()
        XCTAssertNil(prefs.collectionStatus)
    }

    func testRetryAfterFailedRepriceOnlyPreviewsLatestData() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let helper = root.appending(path: "worker.py")
        try #"""
        #!/usr/bin/python3
        import json, sys, pathlib
        for line in sys.stdin:
            request = json.loads(line)
            op = request['operation']
            with (pathlib.Path(sys.argv[2]) / 'actions').open('a') as log: print(op, file=log)
            response = dict(version=1, id=request['id'])
            if op == 'prices':
                response['result'] = dict(current=dict(id='current'), catalog=[])
            elif op == 'repriceApply':
                response['error'] = dict(code='invalidRequest', message='usage or source coverage changed after preview; preview again')
            elif op == 'importApply':
                response['error'] = dict(code='invalidRequest', message='import preview does not exist: Query returned no rows')
            elif op == 'importPreview':
                response['result'] = dict(id='latest',source='tokens.ci',contentHash='new',start='2026-12-01',end='2026-12-07',
                                          rowCount=2,dayCount=1,tokens=50000,unpricedTokens=0,conflicts=[],partialDates=[])
            elif op == 'repricePreview':
                response['result'] = dict(id='review', snapshotId=request['payload']['snapshotId'], records=3, unpricedTokens=0)
            else:
                response['error'] = dict(code='unexpected', message=op)
            print(json.dumps(response), flush=True)
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let engine = EngineClient(helper: helper, directory: root)
        addTeardownBlock {
            await engine.stop()
            try FileManager.default.removeItem(at: root)
        }
        try await engine.start()
        let prefs = PrefSession(store: UsageStore(engine: engine, directory: root))
        prefs.priceFailure = .init(stage: .apply, detail: L("recovery.preview"))
        let actions = descendants(prefs.priceCards()[0]).compactMap { $0 as? PrefButton }
        XCTAssertFalse(actions.contains { $0.title == L("price.refresh") })
        let retry = try XCTUnwrap(actions.first { $0.title == L("price.preview_again") })
        retry.performClick(nil)
        for _ in 0..<300 where prefs.pricingBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(prefs.priceReview?.estimate.snapshotId, "current")
        XCTAssertNil(prefs.priceFailure)
        let estimate = try XCTUnwrap(prefs.priceReview?.estimate)
        prefs.applyReprice(estimate)
        for _ in 0..<300 where prefs.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(prefs.priceNotice, L("preview.updated"))
        XCTAssertNotNil(prefs.priceReview)
        let draft = prefs.importDraft
        draft.preview = ImportPreview(id: "old", source: "tokens.ci", contentHash: "old",
            start: "2026-12-01", end: "2026-12-07", rowCount: 24, dayCount: 7, tokens: 32000,
            unpricedTokens: 0, sourceTimezone: nil, conflicts: [], partialDates: [])
        draft.previewFile = root.appending(path: "usage.json")
        draft.acceptedDates = true
        draft.acceptedPartial = true
        draft.choices = ["old": "imported"]
        let apply = try XCTUnwrap(descendants(prefs.importCard()).compactMap { $0 as? PrefButton }.first { $0.title == L("import.apply") })
        apply.performClick(nil)
        for _ in 0..<300 where prefs.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(draft.preview?.id, "latest")
        XCTAssertTrue(draft.refreshedPreview)
        XCTAssertFalse(draft.acceptedDates)
        XCTAssertFalse(draft.acceptedPartial)
        XCTAssertTrue(draft.choices.isEmpty)
        XCTAssertEqual(try String(contentsOf: root.appending(path: "actions"), encoding: .utf8),
                       "prices\nrepricePreview\nrepriceApply\nprices\nrepricePreview\nimportApply\nimportPreview\n")
        XCTAssertFalse(UserFacingError.previewChanged(EngineError(code: "timeout", message: "timeout", operation: "importApply")))
    }
}

extension SettingsRecoveryTests {
    func testUncertainImportHasOnePrimaryActionAndCannotUndoHistory() throws {
        let store = UsageStore()
        store.sources = .object(["batches": .array([.object(["id": .string("old"), "active": .bool(true)])])])
        let prefs = PrefSession(store: store)
        prefs.showBatches = true
        let draft = prefs.importDraft
        draft.preview = ImportPreview(id: "demo", source: "tokens.ci", contentHash: "demo",
            start: "2026-12-01", end: "2026-12-07", rowCount: 24, dayCount: 7, tokens: 32000,
            unpricedTokens: 0, sourceTimezone: "Asia/Shanghai", conflicts: [], partialDates: [])
        draft.previewFile = URL(fileURLWithPath: "/tmp/usage.json")
        draft.failure = (.apply, L("recovery.preview"))
        let views = descendants(prefs.importCard())
        XCTAssertEqual(views.compactMap { ($0 as? PrefButton)?.title }, [L("import.preview_again")])
        let cancel = try XCTUnwrap(views.compactMap { $0 as? ActionButton }.first { $0.title == L("action.cancel") })
        cancel.invoke()
        XCTAssertNil(draft.preview)
        XCTAssertNil(draft.previewFile)
        XCTAssertNil(draft.failure)
        draft.failedBatch = "old"
        draft.failure = (.undo, L("recovery.retry"))
        XCTAssertEqual(descendants(prefs.importCard()).compactMap { ($0 as? PrefButton)?.title }.filter { !$0.isEmpty }, [L("import.choose"), L("import.retry_undo")])
    }

    func testBackupFailureKeepsDescriptionReadableAndPreservesMenu() throws {
        let prefs = PrefSession(store: UsageStore())
        prefs.setOperationStatus(.failed(L("recovery.space")), for: .backup)
        let card = prefs.backupCard()
        card.widthAnchor.constraint(equalToConstant: 488).isActive = true
        card.layoutSubtreeIfNeeded()
        let views = descendants(card)
        let note = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains(L("recovery.space")) })
        XCTAssertGreaterThan(note.frame.width, 220)
        let menu = try XCTUnwrap(views.compactMap { $0 as? NSPopUpButton }.first)
        XCTAssertTrue(menu.itemTitles.contains(L("export.choose_again")))
        XCTAssertFalse(views.contains { ($0 as? NSButton)?.title == L("action.cancel") })
    }
}

extension SettingsRecoveryTests {
    func testSavingOnlyDuplicatesNeedsNoWorkerAndCleansEditor() async throws {
        let store = UsageStore()
        store.settings = EngineSettings(homeDir: "/sample", intervalSeconds: 60, timezone: "UTC",
                                        extraScanPaths: ["claude": ["/sample/extra"]])
        let prefs = PrefSession(store: store)
        prefs.collectionDraftInitialized = true
        prefs.defaultPathsLoaded = true
        prefs.defaultScanPaths = ["claude": ["/sample/default"]]
        prefs.scanPaths = ["claude": "~/default\n~/extra\n/sample/extra/"]
        let card = prefs.pathCard()
        let save = try XCTUnwrap(descendants(card).compactMap { $0 as? PrefButton }.first { $0.title == L("settings.save") })
        XCTAssertTrue(save.isEnabled)
        save.performClick(nil)
        for _ in 0..<100 where prefs.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(prefs.collectionStatus?.isSucceeded == true)
        XCTAssertFalse(prefs.hasCollectionEdits)
        XCTAssertEqual(prefs.scanPaths, ["claude": "~/extra"])
        await Task.yield()
        XCTAssertTrue(descendants(card).compactMap { $0 as? NSTextView }.contains { $0.string == "~/extra" })
    }

    func testFailedPathSavePreservesDraftIncludingDuplicates() async throws {
        let store = UsageStore()
        store.settings = EngineSettings(homeDir: "/sample", intervalSeconds: 60, timezone: "UTC", extraScanPaths: [:])
        let prefs = PrefSession(store: store)
        prefs.collectionDraftInitialized = true
        prefs.defaultPathsLoaded = true
        let draft = ["claude": "~/extra\n/sample/extra/"]
        prefs.scanPaths = draft
        prefs.saveSettings()
        for _ in 0..<100 where prefs.busy { try await Task.sleep(for: .milliseconds(10)) }
        guard case .failed? = prefs.collectionStatus?.phase else { return XCTFail("Expected offline save failure") }
        XCTAssertEqual(prefs.scanPaths, draft)
        XCTAssertTrue(prefs.hasCollectionEdits)
    }
}

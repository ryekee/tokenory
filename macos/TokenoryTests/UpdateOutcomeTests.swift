// [INPUT]: Per-test preferences, build transitions and synthetic Sparkle callbacks.
// [OUTPUT]: Fresh launches and ignored choices stay quiet. Updates and failures surface once.
import Sparkle
import XCTest
@testable import Tokenory

@MainActor
final class UpdateOutcomeTests: XCTestCase {
    private func isolated() throws -> UserDefaults {
        let domain = "ee.ryek.tokenory.tests.update.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defaults.set(false, forKey: "SUHasLaunchedBefore")
        addTeardownBlock { UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain) }
        return defaults
    }

    func testFreshInstallAndNewBuildReportOnce() throws {
        let defaults = try isolated()
        func launch(_ build: Int) -> UpdateOutcome? {
            UpdateOutcomeTracker(defaults: defaults, build: build).launch()
        }
        XCTAssertNil(launch(45))
        defaults.set(true, forKey: "SUHasLaunchedBefore")
        XCTAssertNil(launch(45))
        XCTAssertEqual(launch(47), .success)
        XCTAssertNil(launch(46))
        XCTAssertNil(launch(47))
    }

    func testLegacySparkleInstallMigratesOnce() throws {
        let defaults = try isolated()
        defaults.set(true, forKey: "SUHasLaunchedBefore")
        XCTAssertEqual(UpdateOutcomeTracker(defaults: defaults, build: 45).launch(), .success)
        XCTAssertNil(UpdateOutcomeTracker(defaults: defaults, build: 45).launch())
    }

    func testHandoffSurvivesExitAndDetectsIncompleteInstallOnce() throws {
        let defaults = try isolated()
        func tracker(_ build: Int) -> UpdateOutcomeTracker { .init(defaults: defaults, build: build) }
        let old = tracker(45)
        XCTAssertNil(old.launch())
        old.willInstall(build: "46", version: "0.4.4")
        XCTAssertNil(old.finish(error: nil))
        XCTAssertNil(tracker(44).launch())
        XCTAssertEqual(tracker(45).launch(), .incomplete("0.4.4"))
        let retry = tracker(45)
        XCTAssertNil(retry.launch())
        retry.willInstall(build: "46", version: "0.4.4")
        XCTAssertEqual(tracker(46).launch(), .success)
        XCTAssertNil(tracker(46).launch())
    }

    func testCheckSkipDownloadAndAuthorizationCancellationStayQuiet() throws {
        let defaults = try isolated()
        let tracker = UpdateOutcomeTracker(defaults: defaults, build: 45)
        XCTAssertNil(tracker.launch())
        let error = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.installationError.rawValue))
        XCTAssertNil(tracker.finish(error: error))
        tracker.requested("0.4.4")
        tracker.requested(nil)
        XCTAssertNil(tracker.finish(error: error))
        tracker.requested("0.4.4")
        XCTAssertNil(tracker.finish(error: nil))
        XCTAssertNil(tracker.launch())
        for code in [SUError.installationCanceledError, .installationAuthorizeLaterError, .noUpdateError] {
            tracker.willInstall(build: "46", version: "0.4.4")
            XCTAssertNil(tracker.finish(error: NSError(domain: SUSparkleErrorDomain, code: Int(code.rawValue))))
            XCTAssertNil(tracker.launch())
        }
    }

    func testErrorAfterUserConfirmationDoesNotRepeatOnNextLaunch() throws {
        let defaults = try isolated()
        let tracker = UpdateOutcomeTracker(defaults: defaults, build: 45)
        XCTAssertNil(tracker.launch())
        tracker.requested("0.4.4")
        XCTAssertEqual(tracker.finish(error: URLError(.timedOut) as NSError), .incomplete("0.4.4"))
        tracker.willInstall(build: "46", version: "0.4.4")
        let error = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.installationError.rawValue))
        XCTAssertEqual(tracker.finish(error: error), .incomplete("0.4.4"))
        XCTAssertNil(tracker.finish(error: error))
        XCTAssertNil(tracker.launch())
    }
}

// [INPUT]: Launch order, build numbers and open files in isolated ledgers.
// [OUTPUT]: Confirm the winner is deterministic and stale lock files do not identify an app.
import XCTest
@testable import Tokenory

final class LaunchCoordinatorTests: XCTestCase {
    typealias Rank = LaunchCoordinator.Rank

    func testDirectLaunchHasAProcessStartTime() {
        let launch = LaunchCoordinator.launchTime(getpid())
        XCTAssertGreaterThan(launch, Date(timeIntervalSince1970: 0))
        XCTAssertLessThanOrEqual(launch, Date())
    }

    func testNewestBuildWinsRegardlessOfOrder() {
        let old = Rank(build: 40, launched: .distantPast, pid: 33)
        let new = Rank(build: 41, launched: .now, pid: 50)
        let mistakenDowngrade = Rank(build: 19, launched: .distantFuture, pid: 12)
        XCTAssertEqual([old, new, mistakenDowngrade].max(), new)
        XCTAssertEqual([new, mistakenDowngrade, old].max(), new)
    }

    func testSameBuildPrefersEarlierLaunchAndBreaksTiesConsistently() {
        let existing = Rank(build: 42, launched: .distantPast, pid: 50)
        let later = Rank(build: 42, launched: .now, pid: 12)
        let concurrent = Rank(build: 42, launched: .distantPast, pid: 51)
        XCTAssertEqual([existing, later, concurrent].max(), existing)
        XCTAssertEqual([later, concurrent, existing].max(), existing)
    }

    func testOpenRegistrationIsScopedToLedgerAndExpiresOnClose() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "app.lock")
        let other = directory.appending(path: "other.lock")
        try Data().write(to: file)
        try Data().write(to: other)
        let handle = try FileHandle(forReadingFrom: file)
        XCTAssertTrue(LaunchCoordinator.processesUsing(file).contains(getpid()))
        XCTAssertFalse(LaunchCoordinator.processesUsing(other).contains(getpid()))
        XCTAssertTrue(LaunchCoordinator.processesUsing(file, parent: getppid()).contains(getpid()))
        XCTAssertFalse(LaunchCoordinator.processesUsing(file, parent: getpid()).contains(getpid()))
        try handle.close()
        XCTAssertFalse(LaunchCoordinator.processesUsing(file).contains(getpid()))
    }
}

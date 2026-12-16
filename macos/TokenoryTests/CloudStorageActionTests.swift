// [INPUT]: Pending deletion scopes saved by the iCloud service.
// [OUTPUT]: An outstanding request only offers read-only checks for its own scope.
import XCTest
@testable import Tokenory

final class CloudStorageActionTests: XCTestCase {
    func testOutstandingDeletionOnlyOffersChecksForPendingScopes() {
        XCTAssertEqual(CloudStorageAction.available(devicePending: true, allPending: false), [.verifyDevice])
        XCTAssertEqual(CloudStorageAction.available(devicePending: false, allPending: true), [.verifyAll])
        XCTAssertEqual(CloudStorageAction.available(devicePending: true, allPending: true), [.verifyDevice, .verifyAll])
    }

    func testNewDeletionCanBeRequestedOnceBothChecksAreResolved() {
        XCTAssertEqual(CloudStorageAction.available(devicePending: false, allPending: false), [.delete])
    }
}

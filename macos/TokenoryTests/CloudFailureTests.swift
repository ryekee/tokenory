// [INPUT]: Transport, local storage and worker errors with private diagnostics.
// [OUTPUT]: Verify actionable sync instructions without exposing implementation details.
import CloudKit
import XCTest
@testable import Tokenory

final class CloudFailureTests: XCTestCase {
    func testTemporaryAccountFailureDoesNotAskUsersToSignIn() {
        XCTAssertNil(DeviceCloudError.accountFailure(.available))
        XCTAssertEqual(DeviceCloudError.accountFailure(.noAccount), .noAccount)
        XCTAssertEqual(DeviceCloudError.accountFailure(.restricted)?.localizedDescription, L("sync.issue.access"))
        XCTAssertEqual(DeviceCloudError.accountFailure(.couldNotDetermine)?.localizedDescription, L("sync.issue.retry"))
        XCTAssertEqual(DeviceCloudError.accountFailure(.temporarilyUnavailable)?.localizedDescription, L("sync.issue.retry"))
    }

    func testFailuresProvideSpecificRecoveryGuidance() {
        let cases: [(Error, String)] = [
            (CKError(.networkUnavailable), "sync.issue.connection"),
            (URLError(.networkConnectionLost), "sync.issue.connection"),
            (CKError(.quotaExceeded), "sync.issue.quota"),
            (CKError(.permissionFailure), "sync.issue.access"),
            (CocoaError(.fileWriteOutOfSpace), "sync.issue.disk"),
            (DeviceCloudError.unavailable, "sync.issue.unavailable"),
            (DeviceCloudError.invalidData, "sync.issue.verify"),
            (DeviceCloudError.unconfirmedDeletion, "sync.issue.pendingDeletion"),
            (EngineError(code: "fixture", message: "private path"), "sync.issue.local"),
            (NSError(domain: "fixture", code: 42, userInfo: [NSLocalizedDescriptionKey: "private path"]), "sync.issue.retry")
        ]
        for (error, key) in cases {
            let message = CloudFailure.message(error)
            XCTAssertEqual(message, L(key))
            XCTAssertFalse(message.contains("private path"))
            for language in ["en", "zh-Hans"] {
                XCTAssertNotEqual(Localization.string(key, language: language), key)
            }
        }
    }

    func testPartialFailureShowsTheUnderlyingCauseAndPreservesAuthorizationMessages() {
        let partial = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey:
            ["summary": CKError(.quotaExceeded), "index": CKError(.batchRequestFailed)]])
        XCTAssertEqual(CloudFailure.message(partial), L("sync.issue.quota"))
        XCTAssertEqual(CloudFailure.message(CKError(.notAuthenticated)), DeviceCloudError.noAccount.localizedDescription)
        XCTAssertEqual(CloudFailure.message(DeviceCloudError.revoked), DeviceCloudError.revoked.localizedDescription)
    }
}

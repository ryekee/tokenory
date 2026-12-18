// [INPUT]: Local build, Sparkle's launch history and actual installation handoff.
// [OUTPUT]: At most one launch notice and a retryable result for an interrupted installation.
// [POS]: Only the winning application records launches, before starting Sparkle.
import Foundation
import OSLog
import Sparkle

enum UpdateOutcome: Equatable {
    case success
    case incomplete(String)
}

@MainActor
final class UpdateOutcomeTracker {
    private static let log = Logger(subsystem: "ee.ryek.tokenory", category: "Update")
    private let defaults: UserDefaults
    private let build: Int
    private let previousKey = "updates.highestLaunchedBuild"
    private let pendingKey = "updates.pendingInstallation"
    private var requestedVersion: String?

    init(defaults: UserDefaults, build: Int) {
        self.defaults = defaults
        self.build = build
    }

    func launch() -> UpdateOutcome? {
        guard build > 0 else { return nil }
        let previous = defaults.integer(forKey: previousKey)
        if build > previous { defaults.set(build, forKey: previousKey) }
        if let pending = defaults.dictionary(forKey: pendingKey),
           let source = pending["source"] as? Int, let target = pending["target"] as? Int,
           let version = pending["version"] as? String, build >= source {
            defaults.removeObject(forKey: pendingKey)
            if build >= target { return .success }
            Self.log.error("Installation incomplete on launch: running build \(self.build), expected \(target)")
            return .incomplete(version)
        }
        // Pre-0.4.3 clients have no build marker. Sparkle 2 writes this flag
        // on its first start, so it must be read before calling updater.start().
        let migrated = previous == 0 && defaults.bool(forKey: "SUHasLaunchedBefore")
        return migrated || (previous > 0 && build > previous) ? .success : nil
    }

    // Download intent is in memory only. Cancelling before the installer
    // takes over must not leave a false failure for the next launch.
    func requested(_ version: String?) {
        requestedVersion = version
    }

    func willInstall(build target: String, version: String) {
        guard let target = Int(target), target > build, build > 0 else { return }
        requestedVersion = version
        defaults.set(["source": build, "target": target, "version": version], forKey: pendingKey)
    }

    func finish(error: NSError?) -> UpdateOutcome? {
        defer { requestedVersion = nil }
        guard let version = requestedVersion, let error else { return nil }
        defaults.removeObject(forKey: pendingKey)
        if error.domain == SUSparkleErrorDomain {
            let ignored: [SUError] = [.noUpdateError, .installationCanceledError, .installationAuthorizeLaterError]
            if ignored.contains(where: { Int($0.rawValue) == error.code }) { return nil }
        }
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return nil }
        if error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError { return nil }
        Self.log.error("Update failed from build \(self.build), error code \(error.code, privacy: .public)")
        return .incomplete(version)
    }
}

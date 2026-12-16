// [INPUT]: Running applications, signed bundle metadata and open files for this ledger.
// [OUTPUT]: Keep the newest trusted copy, reopen its dashboard or request a normal quit.
import AppKit
import Security

@MainActor
enum LaunchCoordinator {
    struct Rank: Comparable {
        let build: Int
        let launched: Date
        let pid: pid_t

        // Both sides of a simultaneous launch must choose the same winner.
        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.build != rhs.build { return lhs.build < rhs.build }
            if lhs.launched != rhs.launched { return lhs.launched > rhs.launched }
            return lhs.pid > rhs.pid
        }
    }

    @MainActor
    struct Peer {
        fileprivate let app: NSRunningApplication
        fileprivate let rank: Rank
        let version: String
        let url: URL
        var isTerminated: Bool { app.isTerminated }

        @discardableResult
        func requestQuit() -> Bool {
            guard !app.isTerminated else { return true }
            return app.terminate()
        }

        fileprivate func reopen() {
            app.activate(options: [.activateAllWindows])
            DistributedNotificationCenter.default().postNotificationName(
                reopenNotification, object: String(rank.pid), userInfo: nil, deliverImmediately: true)
        }
    }

    static let reopenNotification = Notification.Name("ee.ryek.tokenory.showDashboard")
    private static var registration: FileHandle?
    static var directory: URL {
        ProcessInfo.processInfo.environment["TOKENORY_DATA_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Tokenory")
    }

    // The open descriptor registers this app even before its worker starts. An empty file
    // left behind on exit (including a crash) does not count as a running application.
    static func shouldStart() async -> Bool {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.appending(path: "app.lock").path, O_RDONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if fd >= 0 { registration = FileHandle(fileDescriptor: fd, closeOnDealloc: true) }
        guard let current = currentRank else { return true }
        let peers = await peers(in: directory)
        if let winner = peers.max(by: { $0.rank < $1.rank }), winner.rank > current {
            winner.reopen()
            return false
        }
        // A later launch of the same build can finish registering first.
        for peer in peers where peer.rank < current { peer.requestQuit() }
        return true
    }

    static func runningOlderApp(in directory: URL) async -> Peer? {
        guard let current = currentRank else { return nil }
        return await peers(in: directory).first { $0.rank.build < current.build }
    }

    private static var currentRank: Rank? {
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
            let number = Int(build) else { return nil }
        return Rank(build: number, launched: launchTime(getpid()), pid: getpid())
    }

    // NSRunningApplication.launchDate can be nil when launched directly.
    nonisolated static func launchTime(_ pid: pid_t) -> Date {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return .distantPast }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    private static func peers(in directory: URL) async -> [Peer] {
        guard let identifier = Bundle.main.bundleIdentifier else { return [] }
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter { !$0.isTerminated && $0.processIdentifier > 0 && $0.processIdentifier != getpid() }
        guard !candidates.isEmpty else { return [] }
        let pids = candidates.map(\.processIdentifier)
        let verified = await Task.detached(priority: .userInitiated) { () -> [pid_t: [String: String]] in
            let registered = processesUsing(directory.appending(path: "app.lock"))
            // Releases before app registration held writer.lock in a direct child.
            let sameLedger = pids.filter { registered.contains($0) ||
                !processesUsing(directory.appending(path: "writer.lock"), parent: $0).isEmpty }
            guard !sameLedger.isEmpty, let requirement = ownRequirement() else { return [:] }
            var result: [pid_t: [String: String]] = [:]
            for pid in sameLedger { result[pid] = signedMetadata(pid: pid, requirement: requirement) }
            return result
        }.value
        return candidates.compactMap { app in
            let pid = app.processIdentifier
            guard let url = app.bundleURL, let metadata = verified[pid],
                metadata["CFBundleIdentifier"] == identifier,
                let build = metadata["CFBundleVersion"].flatMap(Int.init),
                let version = metadata["CFBundleShortVersionString"], !app.isTerminated else { return nil }
            return Peer(app: app, rank: Rank(build: build, launched: launchTime(pid), pid: pid), version: version, url: url)
        }
    }

    nonisolated static func processesUsing(_ url: URL, parent: pid_t? = nil) -> Set<pid_t> {
        var pids = [pid_t](repeating: 0, count: 128)
        let bytes = pids.withUnsafeMutableBytes { buffer in
            proc_listpidspath(UInt32(parent == nil ? PROC_ALL_PIDS : PROC_PPID_ONLY),
                UInt32(parent ?? 0), url.path, 0, buffer.baseAddress, Int32(buffer.count))
        }
        guard bytes > 0 else { return [] }
        return Set(pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride))
    }

    nonisolated private static let flags = SecCSFlags(rawValue: 0)

    nonisolated private static func ownRequirement() -> SecRequirement? {
        var code: SecCode?
        var executable: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf(flags, &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, flags, &executable) == errSecSuccess, let executable,
            SecCodeCopyDesignatedRequirement(executable, flags, &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    // Match the running code against our designated requirement. Reading the bundle
    // at its path alone could pick up a replacement installed while the old app runs.
    nonisolated private static func signedMetadata(pid: pid_t, requirement: SecRequirement) -> [String: String]? {
        var code: SecCode?
        var executable: SecStaticCode?
        var info: CFDictionary?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, flags, &code) == errSecSuccess, let code,
            SecCodeCheckValidity(code, flags, requirement) == errSecSuccess,
            SecCodeCopyStaticCode(code, flags, &executable) == errSecSuccess, let executable,
            SecCodeCopySigningInformation(executable, flags, &info) == errSecSuccess, let info,
            let plist = (info as NSDictionary)[kSecCodeInfoPList] as? [String: Any] else { return nil }
        return plist.compactMapValues { $0 as? String }
    }
}

// [INPUT]: Built-in CodexBarCLI, a provider-specific read policy and optional user-entered credentials.
// [OUTPUT]: Provider catalog and one active-account reading with verified browser, Kimi desktop/web or automatic login.
// [POS]: Only the bundled collector handles logins. Explicit credentials use stdin and per-provider private files.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Darwin
import Foundation
import Synchronization

/// Some upstream "usage" commands are connectivity probes or charge per request.
/// Keep the restriction here as well as in the scheduler, including after a credential change.
enum SubscriptionAccess: Sendable {
    case automatic, arkCLI, manualCostExplorer, localOnly

    init(_ id: String) {
        switch id {
        case "azureopenai": self = .localOnly
        case "doubao": self = .arkCLI
        case "bedrock": self = .manualCostExplorer
        default: self = .automatic
        }
    }
    var scheduled: Bool { self == .automatic || self == .arkCLI }
}

struct SubscriptionClient: Sendable {
    enum Credential: String, Sendable { case apiKey, cookie }
    enum Failure: Error, Equatable {
        case unavailable, invalidProvider, invalidCredential, configuration, failed, invalidResponse, timedOut, oversized
    }

    private final class Inventory: Sendable {
        let builtins = Mutex<[SubscriptionProvider]?>(nil)
    }

    private let inventory = Inventory()
    private let accounts: URL
    private let helper: URL
    private let timeout: Duration

    init(directory: URL, helper: URL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/CodexBarCLI"),
         timeout: Duration = .seconds(45)) {
        self.accounts = directory.appending(path: "SubscriptionAccounts", directoryHint: .isDirectory)
        self.helper = helper
        self.timeout = timeout
    }

    func catalog() async throws -> [SubscriptionProvider] {
        let builtins = try await builtinProviders()
        // A missing or unreadable shared configuration must not hide independently supported providers.
        let data = try? await run(["config", "providers"])
        try Task.checkCancellation()
        let defaults = data.flatMap { try? SubscriptionDecoder.catalog($0) } ?? []
        let byID = Dictionary(uniqueKeysWithValues: defaults.map { ($0.provider, $0) })
        return builtins.map { provider in
            let item = byID[provider.provider]
            let supportsCredentials = SubscriptionAccess(provider.provider) == .automatic
            let usesPrivate = usesPrivateConfiguration(provider.provider)
            let browser = (try? privateFile(provider.provider, browser: true)) != nil
            return SubscriptionProvider(provider: provider.provider, displayName: item?.displayName ?? provider.displayName,
                                        enabled: item?.enabled == true || usesPrivate || browser,
                                        supportsAPIKey: supportsCredentials && provider.supportsAPIKey && !browser,
                                        supportsCookie: supportsCredentials && provider.supportsCookie && !browser,
                                        supportsBrowserLogin: supportsCredentials && provider.supportsBrowserLogin && !usesPrivate,
                                        browserLoginSelected: browser, supportsWebSource: provider.supportsWebSource)
        }
    }

    func read(_ provider: String) async throws -> SubscriptionReading {
        guard SubscriptionAccess(provider).scheduled else { throw Failure.invalidProvider }
        return try await measure(provider)
    }

    func readAfterConfirmation(_ provider: String) async throws -> SubscriptionReading {
        guard SubscriptionAccess(provider) == .manualCostExplorer else { throw Failure.invalidProvider }
        return try await measure(provider)
    }

    /// Only invoked from the confirmation sheet. Ordinary usage reads never request an interactive import.
    func refreshBrowserLogin(_ provider: String, profile: SubscriptionBrowserProfile? = nil,
                             region: SubscriptionRegion? = nil) async throws {
        guard SubscriptionAccess(provider) == .automatic,
              try await requireBuiltin(provider).supportsBrowserLogin,
              (provider == "langdock") == (profile != nil) else { throw Failure.invalidProvider }
        try await replaceConfiguration(provider, browser: true) { file in
            try SubscriptionCredentialField.seedBrowser(file, provider: provider, profile: profile, region: region)
            try await verifyBrowser(provider, configuration: file)
        }
    }

    private func verifyBrowser(_ provider: String, configuration: URL?) async throws {
        if provider == "kimi" {
            // Kimi checks the selected region's desktop session, then signed-in browsers.
            // Its web adapter validates this choice via a usage read before saving it.
            let data = try await run(["usage", "--provider", provider, "--source", "web"], configuration: configuration)
            guard let readings = try? SubscriptionDecoder.readings(data), readings.count == 1,
                  let reading = readings.first, reading.provider == provider, reading.isFresh(at: .now) else {
                throw Failure.failed
            }
            return
        }
        let data = try await run(["cookie", "refresh", "--provider", provider, "--allow-keychain-prompt"],
                                 configuration: configuration)
        struct Outcome: Decodable {
            var provider: String
            var status: String
        }
        // Unlike usage and config, cookie refresh emits the CLI name for these products.
        let cli = ["alibaba": "alibaba-coding-plan", "alibabatokenplan": "alibaba-token-plan",
                   "qwencloud": "qwen-cloud"][provider] ?? provider
        guard let results = try? JSONDecoder().decode([Outcome].self, from: data), results.count == 1,
              results[0].provider == cli, results[0].status == "refreshed" else { throw Failure.failed }
    }

    private func measure(_ provider: String) async throws -> SubscriptionReading {
        let item = try await requireBuiltin(provider)
        let args = ["usage", "--provider", provider]
        let data: Data
        if SubscriptionAccess(provider) == .arkCLI {
            // An active saved Ark API-key account overrides --source cli and makes an inference request.
            data = try await run(args + ["--source", "cli"], configuration: Self.emptyConfiguration)
        } else if let browser = try privateFile(provider, browser: true) {
            guard item.supportsBrowserLogin, SubscriptionAccess(provider) == .automatic,
                  try privateFile(provider) == nil else { throw Failure.configuration }
            data = try await run(args + ["--source", "web"], configuration: browser)
        } else {
            data = try await run(args, configuration: privateFile(provider))
        }
        guard let readings = try? SubscriptionDecoder.readings(data), readings.count == 1,
              let reading = readings.first, reading.provider == provider else { throw Failure.invalidResponse }
        return reading
    }

    func configure(_ provider: String, kind: Credential, secret: String, supplemental: String = "",
                   region: SubscriptionRegion? = nil) async throws {
        guard SubscriptionAccess(provider) == .automatic else { throw Failure.invalidProvider }
        let item = try await requireBuiltin(provider)
        guard kind == .apiKey ? item.supportsAPIKey : item.supportsCookie,
              secret.utf8.count < 16_384, !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !secret.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              kind != .cookie || SubscriptionCredentialField.acceptsSession(secret, provider: provider) else {
            throw Failure.invalidCredential
        }
        try await replaceConfiguration(provider) { newFile in
            if provider == "deepseek" && kind == .apiKey {
                guard supplemental.isEmpty, region == nil else { throw Failure.invalidCredential }
                try SubscriptionCredentialField.seedDeepSeekKey(newFile, key: secret.trimmingCharacters(in: .whitespaces))
                _ = try await run(["config", "validate"], configuration: newFile)
                return
            }
            try SubscriptionCredentialField.seed(newFile, provider: provider, kind: kind, value: supplemental,
                                                 webSource: item.supportsWebSource, region: region)
            let command = kind == .apiKey ? "set-api-key" : "set-cookie"
            _ = try await run(["config", command, "--provider", provider, "--stdin"], configuration: newFile, secret: secret)
        }
    }

    private func replaceConfiguration(_ provider: String, browser: Bool = false,
                                      stageConfiguration: (URL) async throws -> Void) async throws {
        guard try privateFile(provider, browser: !browser) == nil else { throw Failure.configuration }
        _ = try privateFile(provider, browser: browser)
        let stage = accounts.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: accounts, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard try isPrivate(accounts, directory: true) else { throw Failure.configuration }
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw Failure.configuration
        }
        defer { try? FileManager.default.removeItem(at: stage) }
        // Publish only a successful write. A failed edit cannot discard an existing working login.
        let newFile = stage.appending(path: "config.json")
        try await stageConfiguration(newFile)
        try Task.checkCancellation()
        guard try isPrivate(newFile, directory: false),
              try privateFile(provider, browser: !browser) == nil,
              rename(newFile.path, accountFile(provider, browser: browser).path) == 0 else { throw Failure.configuration }
    }

    func usesPrivateConfiguration(_ provider: String) -> Bool {
        Self.validID(provider) && (try? privateFile(provider)) != nil
    }

    func forgetCredential(_ provider: String, browser: Bool = false) async throws {
        _ = try await requireBuiltin(provider)
        try Task.checkCancellation()
        // Pin the private directory for the entire removal. Never follow an alias or walk a directory tree.
        let folder = open(accounts.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else {
            if errno == ENOENT { return }
            throw Failure.configuration
        }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, Self.permitted(info, directory: true) else { throw Failure.configuration }
        let name = accountFile(provider, browser: browser).lastPathComponent
        if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return }
            throw Failure.configuration
        }
        guard Self.permitted(info, directory: false), unlinkat(folder, name, 0) == 0 else {
            throw Failure.configuration
        }
    }

    private func accountFile(_ provider: String, browser: Bool = false) -> URL {
        accounts.appending(path: provider + (browser ? ".browser.json" : ".json"))
    }

    // Distinguish a missing file from an unsafe one. Never silently switch accounts after a permissions failure.
    private func privateFile(_ provider: String, browser: Bool = false) throws -> URL? {
        guard try isPrivate(accounts, directory: true) else { return nil }
        let file = accountFile(provider, browser: browser)
        return try isPrivate(file, directory: false) ? file : nil
    }

    private func isPrivate(_ url: URL, directory: Bool) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return false }
            throw Failure.configuration
        }
        guard Self.permitted(info, directory: directory) else { throw Failure.configuration }
        return true
    }

    private static func permitted(_ info: stat, directory: Bool) -> Bool {
        info.st_uid == geteuid() && info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG)
            && info.st_mode & 0o777 == (directory ? 0o700 : 0o600) && (directory || info.st_nlink == 1)
    }

    private static func validID(_ id: String) -> Bool {
        id != "all" && id != "both" && !id.hasPrefix("-") && (1...64).contains(id.utf8.count)
            && id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    private func requireBuiltin(_ id: String) async throws -> SubscriptionProvider {
        guard Self.validID(id), let item = try await builtinProviders().first(where: { $0.provider == id }) else {
            throw Failure.invalidProvider
        }
        return item
    }

    private static var emptyConfiguration: URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/config.json")
    }

    func builtinProviders() async throws -> [SubscriptionProvider] {
        if let providers = inventory.builtins.withLock({ $0 }) { return providers }
        // The live catalog may contain user-installed plugins. Get the signed inventory from a clean config.
        let data = try await run(["config", "providers"], configuration: Self.emptyConfiguration)
        guard let list = try? SubscriptionDecoder.catalog(data).filter({ Self.validID($0.provider) }),
              !list.isEmpty else { throw Failure.invalidResponse }
        inventory.builtins.withLock { $0 = list }
        return list
    }

    private enum Event: Sendable { case drained, exited(Int32) }

    // A developer shell can set provider endpoints, API keys or source overrides. Respect these only for
    // automatic login. An explicit credential must go to the site shown in the sheet.
    static func isolatedEnvironment(_ inherited: [String: String], configuration: URL) -> [String: String] {
        let allowed: Set<String> = ["HOME", "PATH", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TZ",
                                    "__CF_USER_TEXT_ENCODING", "CODEXBAR_DISABLE_KEYCHAIN_ACCESS"]
        var result = inherited.filter { allowed.contains($0.key) || $0.key.hasPrefix("LC_") }
        result["CODEXBAR_CONFIG"] = configuration.path
        return result
    }

    private func run(_ arguments: [String], configuration: URL? = nil, secret: String? = nil) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = helper
        process.arguments = arguments + ["--json-only"]
        if let configuration {
            process.environment = Self.isolatedEnvironment(ProcessInfo.processInfo.environment, configuration: configuration)
        }
        process.standardError = FileHandle.nullDevice
        process.standardInput = try secret.map(Self.secretInput) ?? FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let retainOutput = secret == nil
        let result = Mutex(Data())
        let (events, sink) = AsyncThrowingStream<Event, Error>.makeStream()
        let output = pipe.fileHandleForReading
        output.readabilityHandler = { handle in
            do {
                guard let bytes = try handle.read(upToCount: 65_536), !bytes.isEmpty else {
                    handle.readabilityHandler = nil
                    sink.yield(.drained)
                    return
                }
                guard retainOutput else { return }
                let accepted = result.withLock { data in
                    guard data.count + bytes.count <= 4 * 1024 * 1024 else { return false }
                    data.append(bytes)
                    return true
                }
                if !accepted {
                    handle.readabilityHandler = nil
                    sink.finish(throwing: Failure.oversized)
                }
            } catch {
                handle.readabilityHandler = nil
                sink.finish(throwing: Failure.failed)
            }
        }
        process.terminationHandler = { sink.yield(.exited($0.terminationStatus)) }
        defer {
            output.readabilityHandler = nil
            sink.finish()
            if process.isRunning {
                process.terminate()
                // Only this invocation's child can be terminated, never a pre-existing CLI or app.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        do { try process.run() } catch { throw Failure.unavailable }
        let timer = Task {
            try await Task.sleep(for: timeout)
            sink.finish(throwing: Failure.timedOut)
        }
        defer { timer.cancel() }
        // Wait for both events in either order. The OS can signal process exit before the last bytes drain.
        var complete = 0
        for try await event in events {
            try Task.checkCancellation()
            if case .exited(let status) = event, status != 0 { throw Failure.failed }
            complete += 1
            if complete == 2 { return result.withLock { $0 } }
        }
        throw CancellationError()
    }

    // Fill a bounded, nonblocking pipe before launch. An early child exit cannot block a writer or send SIGPIPE.
    private static func secretInput(_ secret: String) throws -> FileHandle {
        let input = Pipe()
        let writer = input.fileHandleForWriting
        let bytes = Data((secret + "\n").utf8)
        guard fcntl(writer.fileDescriptor, F_SETFL, O_NONBLOCK) == 0,
              bytes.withUnsafeBytes({ Darwin.write(writer.fileDescriptor, $0.baseAddress, $0.count) }) == bytes.count else {
            throw Failure.invalidCredential
        }
        try? writer.close()
        return input.fileHandleForReading
    }
}

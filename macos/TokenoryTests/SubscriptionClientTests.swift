// [INPUT]: An isolated stand-in for the bundled collector. No accounts, network or system logins.
// [OUTPUT]: Covers provider selection, explicit browser profiles, login isolation, pipe bounds and cancellation.
// [POS]: These process-boundary tests do not depend on an installation of CodexBar.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class SubscriptionClientTests: XCTestCase {
    private typealias Failure = SubscriptionClient.Failure

    private struct Fixture {
        let root: URL
        let client: SubscriptionClient
        var accounts: URL { root.appending(path: "SubscriptionAccounts") }
        var file: URL { accounts.appending(path: "alpha.json") }

        init(timeout: Duration = .seconds(5)) throws {
            root = FileManager.default.temporaryDirectory.appending(path: "Quota test " + UUID().uuidString)
            let helper = root.appending(path: "Test collector")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Self.sh.write(to: helper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
            client = SubscriptionClient(directory: root, helper: helper, timeout: timeout)
        }

        func mode(_ value: String) throws {
            try value.write(to: root.appending(path: "mode"), atomically: true, encoding: .utf8)
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }

        private static let sh = #"""
        #!/bin/sh
        set -eu
        root=${0%/*}
        mode=normal
        if [ -e "$root/mode" ]; then mode=$(/bin/cat "$root/mode"); fi
        case "$*" in
          "config providers --json-only")
            if [ "$mode" = "browser" ] || [ "$mode" = "reject-browser" ]; then
              echo '[{"provider":"langdock","enabled":false,"authentication":{"sourceModes":["auto","web"]}},{"provider":"qwencloud","enabled":false,"authentication":{"sourceModes":["auto","web"]}},{"provider":"kimi","enabled":false,"authentication":{"sourceModes":["auto","web"],"supportsConfigCookieHeader":true}}]'
              exit 0
            fi
            if [ "$mode" = "policy" ]; then
              echo '[{"provider":"azureopenai","displayName":"Azure OpenAI","enabled":true,"authentication":{"supportsConfigAPIKey":true}},{"provider":"doubao","displayName":"Doubao","enabled":true,"authentication":{"supportsConfigAPIKey":true}},{"provider":"bedrock","displayName":"Bedrock","enabled":true},{"provider":"claude","displayName":"Claude","enabled":true,"authentication":{"sourceModes":["web"]}}]'
              exit 0
            fi
            case "${CODEXBAR_CONFIG:-}" in
              */????????-????-????-????-????????????/config.json)
                [ ! -e "$CODEXBAR_CONFIG" ]
                echo '[{"provider":"alpha","displayName":"Alpha","enabled":false,"authentication":{"supportsConfigAPIKey":true,"supportsConfigCookieHeader":true}},{"provider":"beta","displayName":"Beta","enabled":false},{"provider":"all","enabled":true}]'
                ;;
              *)
                if [ "$mode" = "broken" ]; then exit 1; fi
                echo '[{"provider":"beta","displayName":"Beta live","enabled":true},{"provider":"user-plugin","displayName":"Do not call","enabled":true}]'
                ;;
            esac
            ;;
          "config set-api-key --provider alpha --stdin --json-only"|"config set-cookie --provider alpha --stdin --json-only")
            case "$CODEXBAR_CONFIG" in "$root"/SubscriptionAccounts/*/config.json) ;; *) exit 3 ;; esac
            [ ! -e "$CODEXBAR_CONFIG" ]
            IFS= read -r value
            umask 077
            printf '%s' "$2" > "$CODEXBAR_CONFIG"
            [ "$value" = 'dummy $pending ; text' ] || exit 2
            echo '{"ignored":"test-only"}'
            ;;
          "usage --provider alpha --json-only")
            value=10
            if [ "${CODEXBAR_CONFIG:-}" = "$root/SubscriptionAccounts/alpha.json" ]; then value=30; fi
            case "$mode" in
              sleep) : > "$root/running"; exec /bin/sleep 10 ;;
              error) echo 'sensitive diagnostic' >&2; echo 'secret data'; exit 1 ;;
              another) echo '[{"provider":"beta","usage":{"updatedAt":"2026-12-30T12:00:00Z","primary":{"usedPercent":10}}}]'; exit ;;
              overflow) /bin/dd if=/dev/zero bs=1048576 count=5 2>/dev/null; exit ;;
              large) /bin/dd if=/dev/zero bs=1048576 count=1 2>/dev/null | /usr/bin/tr '\000' ' ';;
            esac
            printf '[{"provider":"alpha","usage":{"updatedAt":"2026-12-30T12:00:00Z","primary":{"windowMinutes":10080,"usedPercent":%d}}}]' "$value"
            ;;
          "usage --provider doubao --source cli --json-only")
            case "${CODEXBAR_CONFIG:-}" in
              */????????-????-????-????-????????????/config.json) [ ! -e "$CODEXBAR_CONFIG" ] ;;
              *) exit 5 ;;
            esac
            echo '[{"provider":"doubao","usage":{"updatedAt":"2026-12-30T12:00:00Z","primary":{"usedPercent":10}}}]'
            ;;
          "usage --provider bedrock --json-only")
            : > "$root/paid"
            echo '[{"provider":"bedrock","usage":{"updatedAt":"2026-12-30T12:00:00Z","primary":{"usedPercent":10}}}]'
            ;;
          "cookie refresh --provider claude --allow-keychain-prompt --json-only")
            : > "$root/authorized"
            echo '[{"provider":"claude","status":"refreshed"}]'
            ;;
          "cookie refresh --provider langdock --allow-keychain-prompt --json-only")
            case "$CODEXBAR_CONFIG" in "$root"/SubscriptionAccounts/*/config.json) ;; *) exit 3 ;; esac
            /usr/bin/grep -q 'browserProfileID' "$CODEXBAR_CONFIG"
            if [ "$mode" = "reject-browser" ]; then exit 4; fi
            echo '[{"provider":"langdock","status":"refreshed"}]'
            ;;
          "cookie refresh --provider qwencloud --allow-keychain-prompt --json-only")
            echo '[{"provider":"qwen-cloud","status":"refreshed"}]'
            ;;
          "usage --provider langdock --source web --json-only")
            [ "$CODEXBAR_CONFIG" = "$root/SubscriptionAccounts/langdock.browser.json" ]
            echo '[{"provider":"langdock","usage":{"updatedAt":"2026-12-30T12:00:00Z","primary":{"usedPercent":42}}}]'
            ;;
          "usage --provider kimi --source web --json-only")
            if [ "$mode" = "reject-browser" ]; then
              echo '[{"provider":"kimi","usage":{"updatedAt":"2002-01-01T00:00:00Z","primary":{"usedPercent":90}}}]'
              exit 0
            fi
            /usr/bin/grep -q '"region":"international"' "$CODEXBAR_CONFIG"
            /usr/bin/printf '[{"provider":"kimi","usage":{"updatedAt":"%s","primary":{"usedPercent":21}}}]' "$(/bin/date -u +%FT%TZ)"
            ;;
          *) : > "$root/unexpected"; exit 4 ;;
        esac
        """#
    }

    func testKimiUsesItsOwnWebStrategyAndKeepsTheLastWorkingRegionOnFailure() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try f.mode("browser")
        let sites = SubscriptionRegion.options(for: "kimi", login: .browser)
        try await f.client.refreshBrowserLogin("kimi", region: sites.last)
        let reading = try await f.client.read("kimi")
        XCTAssertEqual(reading.windows.first?.usedPercent, 21)
        let config = f.accounts.appending(path: "kimi.browser.json")
        let saved = try Data(contentsOf: config)
        try f.mode("reject-browser")
        await expect(.failed) { try await f.client.refreshBrowserLogin("kimi", region: sites.first) }
        XCTAssertEqual(try Data(contentsOf: config), saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appending(path: "unexpected").path))
    }

    func testPrivateLoginCannotInheritAConflictingEndpointOrCredential() {
        let file = URL(fileURLWithPath: "/tmp/Tokenory.json")
        let env = SubscriptionClient.isolatedEnvironment([
            "PATH": "/bin", "HOME": "/Users/Test", "CODEXBAR_CONFIG": "/shared",
            "ALIBABA_CODING_PLAN_HOST": "invalid.example", "KIMI_CODE_BASE_URL": "https://example.invalid",
            "Z_AI_QUOTA_URL": "https://example.invalid", "MIMO_API_KEY": "dummy", "CODEXBAR_DISABLE_KEYCHAIN_ACCESS": "1"
        ], configuration: file)
        XCTAssertEqual(env, ["PATH": "/bin", "HOME": "/Users/Test", "CODEXBAR_CONFIG": file.path,
                             "CODEXBAR_DISABLE_KEYCHAIN_ACCESS": "1"])
    }

    func testBrowserRefreshKeepsTheChosenSourceAndProfileAcrossRelaunch() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try f.mode("browser")
        let before = try await f.client.catalog()
        XCTAssertEqual(before.filter(\.supportsBrowserLogin).map(\.provider), ["langdock", "qwencloud", "kimi"])
        XCTAssertTrue(try XCTUnwrap(before.last).supportsWebSource)
        await expect(.invalidProvider) { try await f.client.refreshBrowserLogin("langdock") }
        let url = f.root.appending(path: "Profile 1", directoryHint: .isDirectory)
        let profile = try XCTUnwrap(SubscriptionBrowserProfile(browser: .edge, url: url))
        await expect(.invalidProvider) { try await f.client.refreshBrowserLogin("qwencloud", profile: profile) }
        try await f.client.refreshBrowserLogin("qwencloud")
        try await f.client.refreshBrowserLogin("langdock", profile: profile)
        let config = f.accounts.appending(path: "langdock.browser.json")
        let saved = try Data(contentsOf: config)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        let rows = try XCTUnwrap(object["providers"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["browserProfileID"] as? String, url.path)
        XCTAssertEqual(rows.first?["browserID"] as? String, "edge")
        XCTAssertEqual(rows.first?["source"] as? String, "web")
        let fresh = SubscriptionClient(directory: f.root, helper: f.root.appending(path: "Test collector"))
        let catalog = try await fresh.catalog()
        XCTAssertTrue(try XCTUnwrap(catalog.first).browserLoginSelected)
        let read = try await fresh.read("langdock")
        XCTAssertEqual(read.windows.first?.usedPercent, 42)
        try f.mode("reject-browser")
        let replace = try XCTUnwrap(SubscriptionBrowserProfile(browser: .chrome, url: url))
        await expect(.failed) { try await fresh.refreshBrowserLogin("langdock", profile: replace) }
        XCTAssertEqual(try Data(contentsOf: config), saved)
        try await fresh.forgetCredential("langdock", browser: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appending(path: "unexpected").path))
    }

    private func expect(_ expected: Failure, action: () async throws -> Void) async {
        do {
            try await action()
            XCTFail("Expected \(expected)")
        } catch {
            XCTAssertEqual(error as? Failure, expected)
        }
    }

    func testNoInferenceOrCostExplorerProbeAndNoPromptOnOrdinaryReads() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try f.mode("policy")
        let catalog = try await f.client.catalog()
        XCTAssertFalse(catalog.contains(where: \.supportsAPIKey))
        XCTAssertEqual(catalog.filter(\.supportsBrowserLogin).map(\.provider), ["claude"])
        for provider in ["azureopenai", "bedrock"] {
            await expect(.invalidProvider) { _ = try await f.client.read(provider) }
        }
        await expect(.invalidProvider) { _ = try await f.client.readAfterConfirmation("azureopenai") }
        await expect(.invalidProvider) { try await f.client.refreshBrowserLogin("doubao") }
        let quota = try await f.client.read("doubao")
        XCTAssertEqual(quota.provider, "doubao")
        func called(_ file: String) -> Bool { FileManager.default.fileExists(atPath: f.root.appending(path: file).path) }
        XCTAssertFalse(called("paid"))
        XCTAssertFalse(called("authorized"))
        _ = try await f.client.readAfterConfirmation("bedrock")
        XCTAssertTrue(called("paid"))
        try await f.client.refreshBrowserLogin("claude")
        XCTAssertTrue(called("authorized"))
        XCTAssertFalse(called("unexpected"))
    }

    func testCatalogRespectsBuiltinsAndDoesNotTrustSelectionsFromSharedConfig() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let list = try await f.client.catalog()
        XCTAssertEqual(list.map(\.provider), ["alpha", "beta"])
        XCTAssertEqual(list.map(\.enabled), [false, true])
        XCTAssertEqual(list.last?.displayName, "Beta live")
        XCTAssertEqual(list.first?.supportsCookie, true)
        try f.mode("broken")
        let fallback = try await f.client.catalog()
        XCTAssertEqual(fallback.map(\.displayName), ["Alpha", "Beta"])
        for id in ["", "../alpha", "--all-accounts", "all", "both", "a,b", "a\nb", "user-plugin"] {
            await expect(.invalidProvider) { _ = try await f.client.read(id) }
            await expect(.invalidProvider) { try await f.client.forgetCredential(id) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appending(path: "unexpected").path))
    }

    func testPrivateInputAndRemovalAreScopedAndFailedEditKeepsPreviousLogin() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let sentinel = f.root.appending(path: "shared.json")
        try Data("unchanged".utf8).write(to: sentinel)
        let initial = try await f.client.read("alpha")
        XCTAssertEqual(initial.windows.first?.usedPercent, 10)
        let secret = "dummy $pending ; text"
        try await f.client.configure("alpha", kind: .apiKey, secret: secret)
        XCTAssertTrue(f.client.usesPrivateConfiguration("alpha"))
        XCTAssertEqual(try String(contentsOf: f.file, encoding: .utf8), "set-api-key")
        for (url, expected) in [(f.accounts, 0o700), (f.file, 0o600)] {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attrs[.posixPermissions] as? Int, expected)
        }
        let configured = try await f.client.read("alpha")
        XCTAssertEqual(configured.windows.first?.usedPercent, 30)
        await expect(.failed) { try await f.client.configure("alpha", kind: .apiKey, secret: "reject") }
        XCTAssertEqual(try String(contentsOf: f.file, encoding: .utf8), "set-api-key")
        try await f.client.configure("alpha", kind: .cookie, secret: secret)
        XCTAssertEqual(try String(contentsOf: f.file, encoding: .utf8), "set-cookie")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.accounts.path), ["alpha.json"])
        for value in ["", " ", "a\nb", "key\0two", String(repeating: "a", count: 16_384)] {
            await expect(.invalidCredential) { try await f.client.configure("alpha", kind: .cookie, secret: value) }
        }
        await expect(.invalidCredential) { try await f.client.configure("beta", kind: .apiKey, secret: secret) }
        try await f.client.forgetCredential("alpha")
        try await f.client.forgetCredential("alpha")
        XCTAssertFalse(f.client.usesPrivateConfiguration("alpha"))
        let restored = try await f.client.read("alpha")
        XCTAssertEqual(restored.windows.first?.usedPercent, 10)
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "unchanged")
    }

    func testRejectsLinksAndInsecurePermissionsWithoutFallingBackToDefaultAccount() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let files = FileManager.default
        let shared = f.root.appending(path: "shared")
        try files.createDirectory(at: shared, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let other = shared.appending(path: "alpha.json")
        try Data("another user configuration".utf8).write(to: other)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: other.path)
        try files.createSymbolicLink(at: f.accounts, withDestinationURL: shared)
        await expect(.configuration) { _ = try await f.client.read("alpha") }
        await expect(.configuration) { try await f.client.forgetCredential("alpha") }
        await expect(.configuration) { try await f.client.configure("alpha", kind: .apiKey, secret: "dummy") }
        try files.removeItem(at: f.accounts)
        try files.createDirectory(at: f.accounts, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try files.createSymbolicLink(at: f.file, withDestinationURL: other)
        await expect(.configuration) { _ = try await f.client.read("alpha") }
        await expect(.configuration) { try await f.client.forgetCredential("alpha") }
        try files.removeItem(at: f.file)
        try files.linkItem(at: other, to: f.file)
        await expect(.configuration) { try await f.client.forgetCredential("alpha") }
        try files.removeItem(at: f.file)
        try files.copyItem(at: other, to: f.file)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.file.path)
        XCTAssertFalse(f.client.usesPrivateConfiguration("alpha"))
        await expect(.configuration) { try await f.client.forgetCredential("alpha") }
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "another user configuration")
    }

    func testBoundedPipesAndSanitizedFailuresAllowRetry() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        for (mode, expected) in [("overflow", Failure.oversized), ("error", .failed), ("another", .invalidResponse)] {
            try f.mode(mode)
            await expect(expected) { _ = try await f.client.read("alpha") }
        }
        try f.mode("large")
        let result = try await f.client.read("alpha")
        XCTAssertEqual(result.provider, "alpha")
    }

    func testTimeoutAndCancellationReturnPromptly() async throws {
        let f = try Fixture(timeout: .milliseconds(600))
        defer { f.cleanup() }
        try f.mode("sleep")
        let start = ContinuousClock.now
        await expect(.timedOut) { _ = try await f.client.read("alpha") }
        XCTAssertLessThan(start.duration(to: .now), .seconds(4))
        let marker = f.root.appending(path: "running")
        try FileManager.default.removeItem(at: marker)
        let task = Task { try await f.client.read("alpha") }
        while !FileManager.default.fileExists(atPath: marker.path), start.duration(to: .now) < .seconds(3) {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        try f.mode("normal")
        let recovered = try await f.client.read("alpha")
        XCTAssertEqual(recovered.provider, "alpha")
    }
}

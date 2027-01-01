// [INPUT]: Synthetic API keys, provider IDs, self-hosted addresses and a temporary collector.
// [OUTPUT]: Pinned collector inventory, session formats, mandatory fields, private staging and failed replacement.
// [POS]: Offline fixtures mirror the built-in plugin settings, without reading any real login.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class SubscriptionCredentialsTests: XCTestCase {
    private typealias Field = SubscriptionCredentialField
    private typealias Failure = SubscriptionClient.Failure

    func testBundledCatalogAndManualSessionsWithAnEmptyConfiguration() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = SubscriptionClient(directory: folder)
        let services = try await client.builtinProviders()
        XCTAssertEqual(Set(services.map(\.provider)).count, 120)
        XCTAssertEqual(services.filter(\.supportsBrowserLogin).count, 44)
        for id in ["sakana", "lumo", "deepseek"] {
            let item = try XCTUnwrap(services.first { $0.provider == id })
            XCTAssertTrue(item.supportsCookie)
            XCTAssertFalse(item.supportsBrowserLogin)
            let session = id == "lumo" ? "AUTH-TEST=example" : "synthetic-test"
            try await client.configure(id, kind: .cookie, secret: session)
            let url = folder.appending(path: "SubscriptionAccounts/\(id).json")
            let data = try Data(contentsOf: url)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let rows = try XCTUnwrap(json["providers"] as? [[String: Any]])
            let row = try XCTUnwrap(rows.first { $0["id"] as? String == id })
            XCTAssertEqual(row["cookieHeader"] as? String, session)
            XCTAssertEqual(row["source"] as? String, "web")
        }
        try await client.configure("deepseek", kind: .apiKey, secret: "test-only")
        let url = folder.appending(path: "SubscriptionAccounts/deepseek.json")
        let data = try Data(contentsOf: url)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entry = try XCTUnwrap((json["providers"] as? [[String: Any]])?.first)
        XCTAssertNil(entry["cookieHeader"])
        XCTAssertEqual(entry["source"] as? String, "api")
        let accounts = try XCTUnwrap(entry["tokenAccounts"] as? [String: Any])
        XCTAssertEqual(accounts["activeIndex"] as? Int, 0)
        XCTAssertEqual((accounts["accounts"] as? [[String: Any]])?.first?["token"] as? String, "test-only")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
    }

    func testSingleSessionNeverAcceptsExtraCookiesOrHeaders() {
        for invalid in ["AUTH-a=a; extra=b", "a=b", "AUTH-uid==", "AUTH-a=ab\r\nextra", "AUTH-x="] {
            XCTAssertFalse(Field.acceptsSession(invalid, provider: "lumo"))
        }
        XCTAssertTrue(Field.acceptsSession("AUTH-test=abc+/123==", provider: "lumo"))
        XCTAssertFalse(Field.acceptsSession("userToken=a; id=b", provider: "deepseek"))
        XCTAssertFalse(Field.acceptsSession("Bearer TOKEN", provider: "deepseek"))
    }

    func testOnlyRequiredCompanionsAreOffered() {
        for (id, field) in ["futureagi": Field.secret, "cosmic": .projectID, "exa": .keyID, "flora": .workspaceID,
                            "xai": .teamID, "sub2api": .baseURL, "llmproxy": .baseURL, "litellm": .baseURL,
                            "bifrost": .baseURL] {
            XCTAssertEqual(Field.required(for: id, kind: .apiKey), field, id)
            XCTAssertNil(Field.required(for: id, kind: .cookie), id)
        }
        for id in ["codex", "openai", "fireworks", "deepgram", "vercel", "wayfinder", "llmman", "aixy", "other"] {
            XCTAssertNil(Field.required(for: id, kind: .apiKey), id)
        }
    }

    func testPlainIdentifiersAndMaskedSecondarySecret() {
        for field in [Field.projectID, .keyID, .teamID] {
            XCTAssertTrue(field.valid("team_01.A-b"))
            for bad in ["", ".", "..", "../foo", "abc def", "abc#0", "a/b", "a\\b", "abc\n", "a\u{0}", "a%2Fb"] {
                XCTAssertFalse(field.valid(bad))
            }
        }
        XCTAssertTrue(Field.workspaceID.valid("ws_a30B"))
        for bad in ["ws_", "ws_a-b", "ws_0_1", "team_abc", "ws_中文"] { XCTAssertFalse(Field.workspaceID.valid(bad)) }
        XCTAssertTrue(Field.secret.valid("demo+/=._"))
        for bad in ["", "   ", "Demo\r\nOther: value", String(repeating: "a", count: 16_384)] {
            XCTAssertFalse(Field.secret.valid(bad))
        }
    }

    func testDestinationsHaveAnUnambiguousAuthorityAndNoCredentials() {
        for (url, host) in ["https://gateway.example.org:9000/v1/": "gateway.example.org:9000",
                            "http://127.0.0.1:80": "127.0.0.1:80", "http://[::1]:3000/local": "[::1]:3000",
                            "http://localhost": "localhost", "https://api.example.invalid": "api.example.invalid"] {
            XCTAssertEqual(Field.destination(url), host)
        }
        let invalid = [
            "http://example.org", "http://localhost.remote.test", "http://127.0.0.1@other.test",
            "http://10.0.0.1", "http://[::2]", "https://user@host", "https://user:pass@host",
            "https://host?key=abc", "https://host#secret", "https://host/../api", "https://host/%2e%2e",
            "https://example%2eorg", "https://host//other", "https://host\\@other", "https://host:65536",
            "https://host:0", "https://host:", "https://-host.test", "https://host/a\nb", "https://host/ a",
            "file:///tmp/config", "gateway.example", "//gateway.example", "ftp://host", "https:///missing",
        ]
        for url in invalid { XCTAssertNil(Field.destination(url), url) }
    }

    func testFreshConfigUsesOnlyTheSelectedPluginFields() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ids = ["cosmic": "project_1", "exa": "key_1", "flora": "ws_10", "xai": "team_1"]
        for id in Array(ids.keys) + ["futureagi", "sub2api", "llmproxy", "litellm", "bifrost"] {
            let file = folder.appending(path: id)
            let value = ids[id] ?? (id == "futureagi" ? "fixture-secret" : "https://gateway.example.org/v1")
            try Field.seed(file, provider: id, kind: .apiKey, value: value)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
            let raw = try Data(contentsOf: file)
            let config = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            XCTAssertEqual(Set(config.keys), ["version", "providers"])
            let rows = try XCTUnwrap(config["providers"] as? [[String: Any]])
            XCTAssertEqual(rows.count, 1)
            let row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row["id"] as? String, id)
            XCTAssertEqual(row.count, 2)
            if id == "futureagi" {
                XCTAssertEqual(row["pluginSecrets"] as? [String: String], ["FI_SECRET_KEY": value])
            } else {
                // PluginProviderSpec.workspaceField consumes this, even though the v0.88.3 CLI
                // validator warns workspace_unused for Cosmic, Exa and FLORA.
                XCTAssertEqual(row[ids[id] == nil ? "enterpriseHost" : "workspaceID"] as? String, value)
            }
            XCTAssertThrowsError(try Field.seed(file, provider: id, kind: .apiKey, value: value)) {
                XCTAssertEqual($0 as? Failure, .configuration)
            }
            XCTAssertEqual(try Data(contentsOf: file), raw)
        }
    }

    func testConfigureUsesPrivateStagingAndRetainsLastWorkingPair() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = root.appending(path: "collector")
        let script = #"""
        #!/bin/sh
        set -eu
        case "$*" in
          "config providers --json-only")
            echo '[{"provider":"futureagi","displayName":"Future AGI","enabled":false,"authentication":{"supportsConfigAPIKey":true}},{"provider":"other","displayName":"Other","enabled":false,"authentication":{"supportsConfigAPIKey":true}}]'
            ;;
          "config set-api-key --provider futureagi --stdin --json-only")
            case "$CODEXBAR_CONFIG" in */SubscriptionAccounts/*/config.json) ;; *) exit 3 ;; esac
            [ -s "$CODEXBAR_CONFIG" ]
            IFS= read -r key
            [ "$key" = "fixture-primary" ] || exit 4
            ;;
          *) exit 2 ;;
        esac
        """#
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let client = SubscriptionClient(directory: root, helper: helper)
        try await client.configure("futureagi", kind: .apiKey, secret: "fixture-primary", supplemental: "fixture-extra")
        let accounts = root.appending(path: "SubscriptionAccounts")
        let file = accounts.appending(path: "futureagi.json")
        let original = try Data(contentsOf: file)
        for (id, key, value, expected) in [
            ("futureagi", "fixture-primary", "", Failure.invalidCredential),
            ("other", "fixture-primary", "unsupported-field", .invalidCredential),
            ("futureagi", "rejected", "rejected-other", .failed),
        ] {
            do {
                try await client.configure(id, kind: .apiKey, secret: key, supplemental: value)
                XCTFail("Invalid configuration was accepted")
            } catch {
                XCTAssertEqual(error as? Failure, expected)
            }
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: accounts.path), ["futureagi.json"])
        }
    }
}

// Verify navigation, the confirmation panel and the exact payload without opening apps or loading a ledger.
import AppKit
import XCTest
@testable import Tokenory

final class TokenoryLinkTests: XCTestCase {
    private let id = "83F43E26-7C4C-4795-93B4-1F62E8058CC1"

    private func request(_ action: String, _ fields: [URLQueryItem] = []) throws -> URL {
        var url = try XCTUnwrap(URLComponents(string: "tokenory://x-callback-url/\(action)"))
        url.queryItems = fields.isEmpty ? nil : fields
        return try XCTUnwrap(url.url)
    }

    private func callbacks(extra: String = "") -> [URLQueryItem] {
        ["success", "error", "cancel"].map { name in
            URLQueryItem(name: "x-\(name)", value: "gcontrol://callback/\(name)?id=\(id)\(extra)")
        }
    }

    func testDirectAndCallbackRoutesDoNotRequireReturnAddresses() throws {
        for (path, action) in [("", TokenoryLink.Action.open), ("open", .open), ("settings", .settings), ("overview", .overview)] {
            let direct = try XCTUnwrap(URL(string: "tokenory://" + path))
            for url in [direct, try request(action.rawValue)] {
                let link = try XCTUnwrap(TokenoryLink(url))
                XCTAssertEqual(link.action, action)
                var navigation = TokenoryNavigation()
                XCTAssertNil(navigation.begin(link))
                XCTAssertEqual(navigation.startIfReady(true)?.action, action)
                XCTAssertNil(navigation.finish(link.id, .shown))
                XCTAssertNil(navigation.pending)
            }
        }
    }

    func testColdLaunchWaitsForReadinessAndAcknowledgesOnlyOnce() throws {
        let url = try XCTUnwrap(URL(string: "tokenory://x-callback-url/overview?x-source=Ground%20Control&x-success=gcontrol%3A%2F%2Fcallback%2Fsuccess%3Fid%3D" + id))
        let link = try XCTUnwrap(TokenoryLink(url))
        var navigation = TokenoryNavigation()
        XCTAssertNil(navigation.begin(link))
        XCTAssertNil(navigation.startIfReady(false))
        XCTAssertNil(navigation.finish(link.id, .shown))
        XCTAssertEqual(navigation.startIfReady(true)?.action, .overview)
        XCTAssertNil(navigation.startIfReady(true))
        XCTAssertNil(navigation.finish(UUID(), .shown))
        XCTAssertEqual(navigation.finish(link.id, .shown)?.absoluteString, "gcontrol://callback/success?id=" + id)
        XCTAssertNil(navigation.finish(link.id, .shown))
        XCTAssertNil(navigation.finish(link.id, .cancelled))
        XCTAssertNil(navigation.pending)
    }

    func testEncodedQueryAndNoUsagePayload() throws {
        let suffix = "&state=a%26b%3Dc%2B%2F%25%20%E5%AD%97"
        for (result, path, error) in [
            (TokenoryLink.Result.shown, "success", ""),
            (.cancelled, "cancel", ""),
            (.unavailable, "error", "&errorCode=503&errorMessage=Page%20unavailable")
        ] {
            let link = try XCTUnwrap(TokenoryLink(request("settings", callbacks(extra: suffix))))
            var navigation = TokenoryNavigation()
            XCTAssertNil(navigation.begin(link))
            XCTAssertEqual(navigation.startIfReady(true)?.action, .settings)
            XCTAssertEqual(navigation.finish(link.id, result)?.absoluteString,
                           "gcontrol://callback/\(path)?id=\(id)\(suffix)\(error)")
            XCTAssertNil(navigation.finish(link.id, .shown))
        }
    }

    func testWarmRequestsCannotAcknowledgeAnOlderWindow() throws {
        let first = try XCTUnwrap(TokenoryLink(request("settings", callbacks())))
        let second = try XCTUnwrap(TokenoryLink(request("overview", callbacks())))
        var navigation = TokenoryNavigation()
        XCTAssertNil(navigation.begin(first))
        XCTAssertEqual(navigation.startIfReady(true)?.id, first.id)
        XCTAssertEqual(navigation.begin(second)?.absoluteString,
                       "gcontrol://callback/error?id=\(id)&errorCode=409&errorMessage=Navigation%20superseded")
        XCTAssertEqual(navigation.startIfReady(true)?.id, second.id)
        XCTAssertNil(navigation.finish(first.id, .shown))
        XCTAssertEqual(navigation.finish(second.id, .shown)?.absoluteString, "gcontrol://callback/success?id=" + id)
    }

    func testUnknownActionCanOnlyReturnFixedError() throws {
        let link = try XCTUnwrap(TokenoryLink(request("export", callbacks())))
        XCTAssertNil(link.action)
        var navigation = TokenoryNavigation()
        XCTAssertNil(navigation.begin(link))
        _ = navigation.startIfReady(true)
        XCTAssertEqual(navigation.finish(link.id, .shown)?.absoluteString,
                       "gcontrol://callback/error?id=\(id)&errorCode=404&errorMessage=Unsupported%20action")
        XCTAssertNil(navigation.finish(link.id, .unsupported))
    }

    func testRejectsAmbiguousURLsAndActions() throws {
        for path in ["open?x-success=bad", "settings?delete=1", "overview#fragment", "open:443",
                     "a@settings", "/settings", "overview%2Fweek", "x-callback-url/../settings",
                     "x-callback-url/open/x", "x-callback-url/%6fpen", "x-callback-url/open?x-source=a&x-%73ource=b",
                     "x-callback-url/open?x-source=bad%0Aname", "x-callback-url/open?x-source=",
                     "x-callback-url/open?source=all", "x-callback-url/open?x-source=" + String(repeating: "a", count: 8192)] {
            let url = try XCTUnwrap(URL(string: "tokenory://" + path))
            XCTAssertNil(TokenoryLink(url), String(path.prefix(100)))
        }
        XCTAssertNil(TokenoryLink(try XCTUnwrap(URL(string: "other://overview"))))
        for key in ["success", "cancel", "error"] {
            let duplicate = URLQueryItem(name: "x-" + key, value: "gcontrol://callback/\(key)?id=\(id)")
            XCTAssertNil(TokenoryLink(try request("open", callbacks() + [duplicate])))
        }
    }

    func testUntrustedOrMismatchedReturnEndpointsFailClosed() throws {
        let target = "gcontrol://callback/success?id=\(id)"
        for value in [
            "tokenory://open", "file:///tmp/file", "https://example.org", "javascript:alert(1)",
            "unrelated://open", "gcontrol://open", "gcontrol://callback/error?id=" + id,
            "gcontrol://user@callback/success?id=" + id, "gcontrol://callback:123/success?id=" + id,
            "gcontrol://callback/success", "gcontrol://callback/success?id=bogus",
            target + "#fragment", target + "&id=" + id, target + "&%69d=" + id, target + "&ID=" + id,
            target + "&errorCode=0", target + "&ErrorMessage=done", target + "&x-success=tokenory://open",
            target + "&context=%0D", target + "&context=%ZZ", target + "&a=1&a=2"
        ] {
            let items = [URLQueryItem(name: "x-success", value: value)] + callbacks().dropFirst()
            XCTAssertNil(TokenoryLink(try request("overview", Array(items))), value)
        }
    }

    func testThirdPartyNeedsConsentForEveryOutcomeAndKeepsExistingQuery() throws {
        let fields: [URLQueryItem] = [
            .init(name: "x-source", value: "Ground Control"),
            .init(name: "x-success", value: "caller://done?state=123"),
            .init(name: "x-error", value: "caller://result/error?state=a%2Bb%26b%3Dc"),
            .init(name: "x-cancel", value: "caller://cancel")
        ]
        for (result, expected) in [
            (TokenoryLink.Result.shown, "caller://done?state=123"),
            (.unavailable, "caller://result/error?state=a%2Bb%26b%3Dc&errorCode=503&errorMessage=Page%20unavailable"),
            (.cancelled, "caller://cancel")
        ] {
            var navigation = TokenoryNavigation()
            let link = try XCTUnwrap(TokenoryLink(request("overview", fields)))
            XCTAssertNil(navigation.begin(link))
            XCTAssertNil(navigation.confirmation)
            _ = navigation.startIfReady(true)
            XCTAssertNil(navigation.finish(link.id, result))
            let prompt = try XCTUnwrap(navigation.confirmation)
            XCTAssertEqual(prompt.scheme, "caller")
            XCTAssertEqual(prompt.address, expected)
            XCTAssertNil(navigation.answer(UUID(), open: true))
            XCTAssertEqual(navigation.answer(prompt.id, open: true)?.absoluteString, expected)
            XCTAssertNil(navigation.answer(prompt.id, open: true))
            XCTAssertNil(navigation.confirmation)
        }
    }

    func testBusyWindowDoesNotQueueOrOpenThirdPartyErrors() throws {
        var navigation = TokenoryNavigation()
        for action in ["settings", "unknown"] {
            let link = try XCTUnwrap(TokenoryLink(request(action, [.init(name: "x-error", value: "caller://error")])))
            XCTAssertNil(navigation.begin(link))
            XCTAssertEqual(navigation.startIfReady(true)?.id, link.id)
            XCTAssertNil(navigation.finish(link.id, .unavailable, allowConfirmation: false))
            XCTAssertNil(navigation.confirmation)
            XCTAssertNil(navigation.pending)
        }

        let trusted = try XCTUnwrap(TokenoryLink(request("settings", callbacks())))
        XCTAssertNil(navigation.begin(trusted))
        XCTAssertEqual(navigation.startIfReady(true)?.id, trusted.id)
        let response = navigation.finish(trusted.id, .unavailable, allowConfirmation: false)
        XCTAssertEqual(response?.absoluteString, "gcontrol://callback/error?id=" + id + "&errorCode=503&errorMessage=Page%20unavailable")
        XCTAssertNil(navigation.confirmation)
    }

    @MainActor
    func testLongErrorAddressScrollsWithoutMovingTheConfirmationControls() throws {
        let target = "caller://error?state=" + String(repeating: "a", count: 7900)
        let link = try XCTUnwrap(TokenoryLink(request("unknown", [.init(name: "x-error", value: target)])))
        var navigation = TokenoryNavigation()
        XCTAssertNil(navigation.begin(link))
        _ = navigation.startIfReady(true)
        XCTAssertNil(navigation.finish(link.id, .unsupported))
        let prompt = try XCTUnwrap(navigation.confirmation)
        var decisions: [Bool] = []
        let panel = LinkConfirmationPanel(prompt) { decisions.append($0) }
        let content = try XCTUnwrap(panel.contentView)
        content.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(content.subviews.compactMap { $0 as? NSScrollView }.first)
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertTrue(scroll.hasVerticalScroller)
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.isEditable)
        XCTAssertEqual(text.string, target + "&errorCode=404&errorMessage=Unsupported%20action")
        XCTAssertLessThan(panel.frame.height, 400)
        let buttons = content.subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.count, 2)
        XCTAssertTrue(buttons.allSatisfy { content.bounds.contains($0.frame) && !$0.frame.intersects(scroll.frame) })
        XCTAssertEqual(panel.defaultButtonCell?.title, L("action.cancel"))
        XCTAssertTrue(decisions.isEmpty)
        panel.cancelOperation(nil)
        XCTAssertEqual(decisions, [false])

        let accepted = LinkConfirmationPanel(prompt) { decisions.append($0) }
        let open = try XCTUnwrap(accepted.contentView?.subviews.compactMap { $0 as? NSButton }
            .first { $0.title == L("link.confirm.open") })
        open.performClick(nil)
        XCTAssertEqual(decisions, [false, true])
    }

    func testDecliningIsTerminalAndCannotOpenCancelOrReplaceThePrompt() throws {
        let link = try XCTUnwrap(TokenoryLink(request("settings", [
            .init(name: "x-success", value: "my.app-v2://done"),
            .init(name: "x-cancel", value: "my.app-v2://cancel")
        ])))
        var navigation = TokenoryNavigation()
        XCTAssertNil(navigation.begin(link))
        _ = navigation.startIfReady(true)
        XCTAssertNil(navigation.finish(link.id, .shown))
        let prompt = try XCTUnwrap(navigation.confirmation)
        let replacement = try XCTUnwrap(TokenoryLink(request("open", callbacks())))
        XCTAssertNil(navigation.begin(replacement))
        XCTAssertNil(navigation.startIfReady(true))
        XCTAssertEqual(navigation.confirmation?.address, "my.app-v2://done")
        XCTAssertNil(navigation.answer(prompt.id, open: false))
        XCTAssertNil(navigation.answer(prompt.id, open: true))
        XCTAssertNil(navigation.finish(link.id, .cancelled))
        XCTAssertNil(navigation.confirmation)
        XCTAssertNil(navigation.pending)
        XCTAssertNil(navigation.begin(replacement))
        XCTAssertEqual(navigation.startIfReady(true)?.action, .open)
        XCTAssertEqual(navigation.finish(replacement.id, .shown)?.absoluteString, "gcontrol://callback/success?id=" + id)
        XCTAssertNil(navigation.confirmation)
    }

    func testNoQueryAndCustomErrorCannotBecomeSuccess() throws {
        let link = try XCTUnwrap(TokenoryLink(request("delete", [.init(name: "x-error", value: "caller://oops")])))
        var navigation = TokenoryNavigation()
        XCTAssertNil(navigation.begin(link))
        _ = navigation.startIfReady(true)
        XCTAssertNil(navigation.finish(link.id, .shown))
        XCTAssertEqual(navigation.confirmation?.address, "caller://oops?errorCode=404&errorMessage=Unsupported%20action")
    }

    func testRejectsMixedOwnersAndUncorrelatedGroundControlEndpoints() throws {
        for (success, error) in [
            ("caller://done", "gcontrol://callback/error?id=" + id),
            ("gcontrol://callback/success?id=" + id, "caller://error"),
            ("gcontrol://callback/success?id=" + id, "gcontrol://callback/error?id=" + UUID().uuidString),
            ("caller://done", "different://error")
        ] {
            XCTAssertNil(TokenoryLink(try request("open", [
                .init(name: "x-success", value: success), .init(name: "x-error", value: error)
            ])))
        }
        for (index, key) in ["success", "error", "cancel"].enumerated() {
            var fields = callbacks()
            fields[index] = .init(name: "x-" + key, value: "gcontrol://callback/\(key)?id=\(UUID())")
            XCTAssertNil(TokenoryLink(try request("open", fields)))
        }
    }

    func testInvalidSingleCallbackCannotBecomeAnInteractiveFallback() throws {
        for value in [
            "GCONTROL://open", "gcontrol://other/success?id=" + id, "gcontrol://callback/success",
            "gcontrol://callback/error?id=" + id, "gcontrol://callback/success?id=bad",
            "gcontrol://callback/success?id=\(id)&id=\(id)", "gcontrol://callback/success?id=\(id)&x-error=x",
            "TOKENORY://settings", "file://host/path", "HTTPS://example.com", "data://text", "javascript://eval",
            "tel://123", "sms://123", "mailto://example", "shortcuts://run-shortcut", "x-apple.systempreferences://open",
            "itms-apps://apps", "ftp://file", "facetime://name", "app-prefs://privacy", "ssh://host",
            "CIFS://host/share", "nwnode://host", "macAppStores://apps",
            "caller:done", "caller://", "caller://name@done", "caller://a:b@host", "caller://done:443",
            "caller://done:", "caller://done#other", "caller://done/../admin", "caller://done//other",
            "caller://done/%2E%2E", "caller://done/%0A", "caller://done?state=x&%73tate=y",
            "caller://done?state=%0D%0Aevil", "caller://done?state=%E2%80%AEevil", "caller://done?state=%00",
            "caller://done?errorCode=0", "caller://done?x-success=tokenory://open", "caller://done?x=X&X=Y",
            "caller://done?state=a&STATE=b", "caller://done?state=%ZZ"
        ] {
            XCTAssertNil(TokenoryLink(try request("settings", [.init(name: "x-success", value: value)])), value)
        }
    }
}

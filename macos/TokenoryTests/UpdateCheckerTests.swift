// [INPUT]: An isolated Sparkle bundle, a local appcast and the menu bar update button.
// [OUTPUT]: Check busy button contrast, probe feedback, retry, skip, cancellation, preferences and feed selection.
// [POS]: Native update lifecycle regressions.
import AppKit
import XCTest
import Sparkle
@testable import Tokenory

@MainActor
private final class LocalUpdateDriver: SPUStandardUserDriver {
    var cancelDuringCheck: (() -> Void)?
    var offeredBuilds: [String] = []

    override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        if let cancelDuringCheck {
            cancelDuringCheck()
            cancellation()
        }
    }

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        offeredBuilds.append(appcastItem.versionString)
        reply(.skip)
    }

    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        XCTFail(error.localizedDescription)
        acknowledgement()
    }

    override func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        XCTFail("An inline check presented a native no-update alert")
        acknowledgement()
    }
}

final class UpdateCheckerTests: XCTestCase {
    @MainActor
    private func makeBundle(serveFeed: Bool = false) throws -> Bundle {
        let domain = "ee.ryek.tokenory.tests.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(domain).appendingPathExtension("app")
        let contents = root.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: root)
        }
        let feedURL = try serveFeed ? serveLocalFeed(in: root) : "http://127.0.0.1:1/updates.xml"
        let info: [String: Any] = [
            "CFBundleIdentifier": domain,
            "CFBundleName": "Tokenory Test",
            "CFBundleVersion": "5",
            "CFBundleShortVersionString": "0.1.3",
            "SUDefaultsDomain": domain,
            "SUFeedURL": feedURL,
            "SUPublicEDKey": "RY7yf0+Hmmt5t4CaNLRZ0yxE/IyZ2cfkL9nZxt9G/0g=",
            "SUEnableAutomaticChecks": true,
            "SUScheduledCheckInterval": 86400,
            "SUAllowsAutomaticUpdates": false
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        return try XCTUnwrap(Bundle(url: root))
    }

    // Sparkle only accepts HTTP(S) feeds. Bind a random loopback port and serve the isolated fixture.
    private func serveLocalFeed(in root: URL) throws -> String {
        let server = Process()
        let output = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-c", """
        import http.server, signal
        signal.alarm(60)
        with http.server.HTTPServer(('127.0.0.1', 0), http.server.SimpleHTTPRequestHandler) as server:
            print(server.server_port, flush=True)
            server.serve_forever()
        """]
        server.currentDirectoryURL = root
        server.standardOutput = output
        server.standardError = FileHandle.nullDevice
        try server.run()
        addTeardownBlock { if server.isRunning { server.terminate() } }
        let port = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        return "http://127.0.0.1:\(try XCTUnwrap(Int(port.trimmingCharacters(in: .newlines))))/updates.xml"
    }

    @MainActor
    func testUpdaterSettingsPersistAndManualChecksRemainAvailableWhenAutomaticChecksAreOff() throws {
        let bundle = try makeBundle()
        let checker = UpdateChecker(bundle: bundle)
        XCTAssertEqual(checker.updater.httpHeaders?["Accept"], "application/octet-stream")
        XCTAssertTrue(checker.automaticallyChecksForUpdates)
        XCTAssertEqual(checker.checkIntervalHours, 24)
        checker.setAutomaticChecks(false)
        XCTAssertFalse(checker.automaticallyChecksForUpdates)
        for hours in UpdateChecker.intervalHours {
            checker.setIntervalHours(hours)
            XCTAssertEqual(checker.updater.updateCheckInterval, Double(hours * 3600))
            XCTAssertEqual(checker.checkIntervalHours, hours)
        }
        let reopened = UpdateChecker(bundle: bundle)
        XCTAssertFalse(reopened.automaticallyChecksForUpdates)
        XCTAssertEqual(reopened.checkIntervalHours, 168)
        // Starting with automatic checks disabled must still enable the manual action.
        reopened.start()
        XCTAssertNil(reopened.startupError)
        XCTAssertTrue(reopened.canCheckForUpdates)
        reopened.setAutomaticChecks(true)
        XCTAssertTrue(reopened.automaticallyChecksForUpdates)
        reopened.setAutomaticChecks(false)
    }

    @MainActor
    private func finishCheck(_ checker: UpdateChecker) async throws {
        for _ in 0..<250 {
            if !checker.updater.sessionInProgress { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Local update check did not finish")
    }

    @MainActor
    func testBusyMenuButtonsKeepContrastOnWhiteAndBlack() async throws {
        let bundle = try makeBundle(serveFeed: true)
        let checker = UpdateChecker(bundle: bundle, userDriver: LocalUpdateDriver(hostBundle: bundle, delegate: nil))
        checker.setAutomaticChecks(false)
        let store = UsageStore(directory: bundle.bundleURL)
        store.connected = true
        store.scanning = true
        let menu = MenuBarView(store: store, updater: checker)
        let window = NSWindow(contentRect: menu.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = menu
        defer { menu.endPresentation(); window.close() }
        window.orderFrontRegardless()
        checker.start()
        menu.beginPresentation()
        XCTAssertFalse(checker.checkInline())
        XCTAssertEqual(checker.inlineStatus, .checking)
        menu.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        func luminance(_ color: NSColor) throws -> CGFloat {
            let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
            func linear(_ v: CGFloat) -> CGFloat {
                v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        for id in ["menu-refresh-status", "menu-check-updates"] {
            let button = try XCTUnwrap(menu.subviews.first { $0.accessibilityIdentifier() == id })
            let layer = try XCTUnwrap(button.layer)
            let icon = try XCTUnwrap(layer.sublayers?.first { $0.mask?.contents != nil })
            let key = id == "menu-refresh-status" ? "tokenory.refresh.spin" : "tokenory.spin"
            XCTAssertEqual(icon.animation(forKey: key) != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            XCTAssertFalse(icon.isHidden)
            XCTAssertEqual(icon.opacity, 1)
            let tint = try XCTUnwrap(NSColor(cgColor: XCTUnwrap(icon.backgroundColor)))
            XCTAssertEqual(tint.alphaComponent, 1)
            let ink = try luminance(tint)
            for backdrop in [NSColor.white, .black] {
                let bitmap = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: button.bounds))
                let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphics
                backdrop.setFill()
                button.bounds.fill()
                button.draw(button.bounds)
                NSGraphicsContext.restoreGraphicsState()
                let fill = try luminance(XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)))
                let ratio = (max(ink, fill) + 0.05) / (min(ink, fill) + 0.05)
                print("contrast ratio", id, backdrop, ratio)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, id)
            }
        }
        try await finishCheck(checker)
    }

    @MainActor
    func testInlineMenuTracksProbeRetryInstallAndSkipWithoutUsageRefresh() async throws {
        let bundle = try makeBundle(serveFeed: true)
        let feed = bundle.bundleURL.appendingPathComponent("updates.xml")
        let driver = LocalUpdateDriver(hostBundle: bundle, delegate: nil)
        let checker = UpdateChecker(bundle: bundle, userDriver: driver)
        checker.setAutomaticChecks(false)
        let menu = MenuBarView(store: UsageStore(directory: bundle.bundleURL), updater: checker)
        let button = try XCTUnwrap(menu.subviews.compactMap { $0 as? ActionButton }.first {
            $0.accessibilityIdentifier() == "menu-check-updates"
        })
        XCTAssertFalse(button.isEnabled)
        checker.start()
        XCTAssertTrue(button.isEnabled)
        button.invoke()
        XCTAssertEqual(button.toolTip, L("menubar.update_checking"))
        XCTAssertFalse(button.isEnabled)
        try await finishCheck(checker)
        guard case .failed(let message) = checker.inlineStatus else { return XCTFail("Missing feed should fail") }
        XCTAssertEqual(button.toolTip, message)
        XCTAssertTrue(button.isEnabled)

        try """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
          <channel><title>Test</title><item>
            <sparkle:version>6</sparkle:version><sparkle:shortVersionString>0.1.4</sparkle:shortVersionString>
            <enclosure url="https://example.invalid/test.zip" length="100" type="application/octet-stream"/>
          </item></channel>
        </rss>
        """.write(to: feed, atomically: true, encoding: .utf8)
        button.invoke()
        try await finishCheck(checker)
        XCTAssertEqual(checker.inlineStatus, .available(version: "0.1.4"))
        XCTAssertEqual(button.toolTip, LF("menubar.update_available", "0.1.4"))
        XCTAssertEqual(driver.offeredBuilds, [])
        var dismissed = false
        menu.dismiss = { dismissed = true }
        button.invoke()
        XCTAssertTrue(dismissed)
        try await finishCheck(checker)
        XCTAssertEqual(driver.offeredBuilds, ["6"])
        XCTAssertEqual(checker.inlineStatus, .idle)
        XCTAssertEqual(button.toolTip, L("update.check"))
        button.invoke()
        try await finishCheck(checker)
        XCTAssertEqual(checker.inlineStatus, .upToDate)
        XCTAssertEqual(button.toolTip, L("menubar.update_up_to_date"))
        try await Task.sleep(for: .seconds(3.7))
        XCTAssertEqual(button.toolTip, L("update.check"))
        XCTAssertTrue(button.isEnabled)
    }

    @MainActor
    func testCancellingManualCheckKeepsInlineCheckAvailable() async throws {
        let bundle = try makeBundle()
        let driver = LocalUpdateDriver(hostBundle: bundle, delegate: nil)
        let checker = UpdateChecker(bundle: bundle, userDriver: driver)
        checker.setAutomaticChecks(false)
        checker.start()
        var sawManualCheck = false
        driver.cancelDuringCheck = { [weak checker] in
            guard let checker else { return }
            sawManualCheck = true
            XCTAssertTrue(checker.canCheckForUpdates)
            XCTAssertFalse(checker.canCheckInline)
            XCTAssertFalse(checker.checkInline())
            XCTAssertEqual(checker.inlineStatus, .idle)
        }
        checker.check()
        try await finishCheck(checker)
        XCTAssertTrue(sawManualCheck)
        XCTAssertTrue(checker.canCheckInline)
        XCTAssertEqual(checker.inlineStatus, .idle)
    }

    func testReleaseConfigurationSupportsSignedGitHubUpdates() throws {
        let bundle = Bundle.main
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
                       "https://raw.githubusercontent.com/ryekee/tokenory/updates/appcast.xml")
        let key = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)
        XCTAssertEqual(Data(base64Encoded: key)?.count, 32)
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool, true)
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "SUAllowsAutomaticUpdates") as? Bool, false)
    }

    @MainActor
    func testFeedFollowsAppLanguageAtCheckTime() {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "appLanguage")
        defer { defaults.set(original, forKey: "appLanguage") }
        let checker = UpdateChecker()

        defaults.set(AppLanguage.english.rawValue, forKey: "appLanguage")
        XCTAssertEqual(checker.updater.feedURL?.lastPathComponent, "appcast.en.xml")
        defaults.set(AppLanguage.simplifiedChinese.rawValue, forKey: "appLanguage")
        XCTAssertEqual(checker.updater.feedURL?.lastPathComponent, "appcast.zh-Hans.xml")
        defaults.set(AppLanguage.system.rawValue, forKey: "appLanguage")
        XCTAssertEqual(checker.updater.feedURL?.lastPathComponent, "appcast.xml")
    }
}

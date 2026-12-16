// [INPUT]: Settings navigation, a native scroll view and the inline mobile panel.
// [OUTPUT]: Verify mobile navigation, responsive centering and QR teardown on page exit.
// [POS]: Settings must remain accessible independently of the dismissible dashboard link.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class MobileSettingsTests: XCTestCase {
    func testMobileSettingsShowInlineAndLeaveNoQRMonitorOnExit() throws {
        let defaults = UserDefaults.standard
        let originalLanguage = defaults.object(forKey: "appLanguage")
        defer { defaults.set(originalLanguage, forKey: "appLanguage") }
        let store = UsageStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let controller = SettingsView(store: store)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 780, height: 520),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = controller
        window.orderBack(nil)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        for (language, appearance) in [("zh-Hans", NSAppearance.Name.darkAqua), ("en", .aqua)] {
            defaults.set(language, forKey: "appLanguage")
            NotificationCenter.default.post(name: .init("TokenoryLanguageChanged"), object: nil)
            window.appearance = NSAppearance(named: appearance)
            let nav = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? PrefButton }
                .first { $0.identifier?.rawValue == "settings-mobile" })
            nav.performClick(nil)
            controller.view.layoutSubtreeIfNeeded()
            let panel = try XCTUnwrap(descendants(document).compactMap { $0 as? MobileDownloadPanel }.first)
            XCTAssertTrue(panel.window === window)
            XCTAssertNil(panel.qr)
            XCTAssertFalse(descendants(document).contains { $0 is MobileDownloadRow })
            for width: CGFloat in [780, 1100] {
                window.setContentSize(.init(width: width, height: 560))
                controller.view.layoutSubtreeIfNeeded()
                let frame = panel.convert(panel.bounds, to: document)
                XCTAssertEqual(frame.midX, document.bounds.midX, accuracy: 1)
                XCTAssertGreaterThanOrEqual(frame.minX, 24)
                XCTAssertEqual(frame.width, 424)
                XCTAssertEqual(frame.height, 336)
            }
            panel.setCodeVisible(true)
            XCTAssertNotNil(panel.qr)
            XCTAssertTrue(panel.showingCode)
            controller.show(.hud)
            XCTAssertFalse(panel.showingCode)
            XCTAssertNil(panel.window)
        }
    }
}

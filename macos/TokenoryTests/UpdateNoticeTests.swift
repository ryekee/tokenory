// [INPUT]: The built notice, appearance-aware assets and native notice panels.
// [OUTPUT]: Coverage of the subscription dials, frame strips, nonactivating presentation, long scrolling, recovery and dismissal.
// [POS]: Check the shipped notice in the same panel as first launch and Settings.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class UpdateNoticeTests: XCTestCase {
    func testShippedItemsHaveBothLanguagesAndPlayableIcons() throws {
        let notice = try XCTUnwrap(UpdateNotice.load())
        XCTAssertFalse(notice.items.isEmpty)
        XCTAssertEqual(Set(notice.items.map(\.icon)).count, notice.items.count)
        for example in NoticeHero.examples {
            XCTAssertNotNil(NSImage(named: "Brand-" + example.brand))
            XCTAssertTrue((0...1).contains(example.remaining))
        }
        for item in notice.items {
            XCTAssertFalse(item.chinese.title.isEmpty || item.chinese.body.isEmpty)
            XCTAssertFalse(item.english.title.isEmpty || item.english.body.isEmpty)
            XCTAssertNotNil(NSImage(named: "Duo-" + item.icon))
            let image = try XCTUnwrap(NSImage(named: "Motion-Duo-" + item.icon))
            let bitmap = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            XCTAssertEqual(bitmap.width, bitmap.height * 20)
        }
    }

    func testNoticeAndRecoveryPanels() async throws {
        let controller = UpdateNoticeController()
        let defaults = UserDefaults.standard
        let language = defaults.object(forKey: "appLanguage")
        defer {
            defaults.set(language, forKey: "appLanguage")
            controller.dismiss()
        }
        for (key, name, width) in [("zh-Hans", NSAppearance.Name.darkAqua, 418), ("en", .aqua, 324),
                                    ("en", .darkAqua, 418), ("zh-Hans", .aqua, 324)] {
            defaults.set(key, forKey: "appLanguage")
            let policy = NSApp.activationPolicy()
            let previousKey = NSApp.keyWindow
            let pointer = NSEvent.mouseLocation
            controller.present(.success)
            let panel = try XCTUnwrap(controller.panel)
            XCTAssertEqual(NSApp.activationPolicy(), policy)
            XCTAssertTrue(NSApp.keyWindow === previousKey)
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(panel.hidesOnDeactivate)
            XCTAssertFalse(panel.isKeyWindow)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
                XCTAssertEqual(panel.frame.midX, screen.visibleFrame.midX, accuracy: 1)
                XCTAssertEqual(panel.frame.midY, screen.visibleFrame.midY, accuracy: 1)
            }
            panel.appearance = NSAppearance(named: name)
            panel.setContentSize(NSSize(width: CGFloat(width), height: panel.frame.height))
            // A panel opening under the pointer can already be playing its 440 ms
            // hover animation. Capture the resting image only after it finishes.
            try await Task.sleep(for: .milliseconds(650))
            XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(panel.frame.width <= 418)
            let content = try XCTUnwrap(panel.contentView)
            func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap { descendants($0) }
            }
            let views = descendants(content)
            let scroll = try XCTUnwrap(views.compactMap { $0 as? NSScrollView }.first)
            let document = try XCTUnwrap(scroll.documentView)
            XCTAssertEqual(L("subscription.title"), key == "zh-Hans" ? "订阅额度" : "Subscriptions")
            XCTAssertGreaterThan(document.frame.height, 0)
            if width == 418 {
                XCTAssertLessThanOrEqual(scroll.contentSize.height - document.frame.height, 1)
                if panel.frame.height < 600, (panel.screen?.visibleFrame.height ?? 0) >= 624 {
                    XCTAssertEqual(scroll.contentSize.height, document.frame.height, accuracy: 1)
                }
            }
            let icons = views.compactMap { $0 as? NSImageView }.filter { $0.frame.width == 25 }
            let icon = try XCTUnwrap(icons.first)
            let original = try XCTUnwrap(icon.image)
            IconMotion.play(icon)
            try await Task.sleep(for: .milliseconds(120))
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                XCTAssertFalse(icon.image === original)
            }
            try await Task.sleep(for: .milliseconds(450))
            XCTAssertTrue(icon.image === original)
            if document.frame.height > scroll.contentSize.height {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: document.frame.height - scroll.contentSize.height))
                try await Task.sleep(for: .milliseconds(150))
                XCTAssertGreaterThan(scroll.contentView.bounds.minY, 0)
            }
            controller.present(.incomplete("0.6.0"))
            XCTAssertFalse(panel.isVisible)
            let failure = try XCTUnwrap(controller.panel)
            failure.appearance = NSAppearance(named: name)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertTrue(failure.isVisible)
            XCTAssertTrue(failure.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(failure.hidesOnDeactivate)
            XCTAssertFalse(failure.isKeyWindow)
            XCTAssertEqual(NSApp.activationPolicy(), policy)
            failure.cancelOperation(nil)
            XCTAssertNil(controller.panel)
        }
        controller.review()
        XCTAssertTrue(controller.panel?.isVisible == true)
        XCTAssertFalse(try XCTUnwrap(controller.panel).styleMask.contains(.nonactivatingPanel))
    }
}

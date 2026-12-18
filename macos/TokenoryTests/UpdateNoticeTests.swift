// [INPUT]: The built notice, appearance-aware assets and native notice panels.
// [OUTPUT]: Coverage of bilingual content, frame strips, long scrolling, recovery and dismissal.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class UpdateNoticeTests: XCTestCase {
    func testShippedItemsHaveBothLanguagesAndPlayableIcons() throws {
        let notice = try XCTUnwrap(UpdateNotice.load())
        XCTAssertFalse(notice.items.isEmpty)
        XCTAssertEqual(Set(notice.items.map(\.icon)).count, notice.items.count)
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
        for (key, name) in [("zh-Hans", NSAppearance.Name.darkAqua), ("en", .aqua)] {
            defaults.set(key, forKey: "appLanguage")
            controller.present(.success)
            let panel = try XCTUnwrap(controller.panel)
            panel.appearance = NSAppearance(named: name)
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(panel.frame.width <= 418)
            let content = try XCTUnwrap(panel.contentView)
            func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap { descendants($0) }
            }
            let views = descendants(content)
            let scroll = try XCTUnwrap(views.compactMap { $0 as? NSScrollView }.first)
            let document = try XCTUnwrap(scroll.documentView)
            let face = try XCTUnwrap(views.compactMap { $0 as? MechanicalSpeedView }.first)
            XCTAssertGreaterThan(face.frame.width, 100)
            XCTAssertLessThan(face.frame.width, panel.frame.width)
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
            controller.present(.incomplete("0.5.0"))
            XCTAssertFalse(panel.isVisible)
            let failure = try XCTUnwrap(controller.panel)
            failure.appearance = NSAppearance(named: name)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertTrue(failure.isVisible)
            failure.cancelOperation(nil)
            XCTAssertNil(controller.panel)
        }
        controller.review()
        XCTAssertTrue(controller.panel?.isVisible == true)
    }
}

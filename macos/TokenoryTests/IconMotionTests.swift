// [INPUT]: Bundled Kubai strips, actual buttons and a native window.
// [OUTPUT]: Click-only playback including the subscription ring, static layout, interruption and teardown checks.
// [POS]: Motion contracts shared by toolbar, sidebar, settings and overview.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class IconMotionTests: XCTestCase {
    func testAllControlStripsContainDistinctPoses() throws {
        let names = DesktopLineGlyph.allCases.map(\.assetName)
            + DashboardSection.allCases.map { $0.icon.assetName }
            + SettingsSection.allCases.map { $0.icon.assetName }
            + [DesktopGlyph.globalSettings.assetName, DesktopGlyph.subscriptions.assetName]
        for name in names {
            let image = try XCTUnwrap(NSImage(named: "Motion-" + name), name)
            let strip = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            XCTAssertEqual(strip.width, strip.height * 20)
            var poses = Set<Data>()
            for index in 0..<20 {
                let frame = try XCTUnwrap(strip.cropping(to: CGRect(x: index * strip.height, y: 0,
                                                                   width: strip.height, height: strip.height)))
                let rep = NSBitmapImageRep(cgImage: frame)
                poses.insert(try XCTUnwrap(rep.representation(using: .png, properties: [:])))
            }
            XCTAssertGreaterThan(poses.count, 1, name)
        }
    }

    func testButtonAndNestedIconPlayAndRestoreWithoutChangingLayout() async throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 320, height: 140),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var clicks = 0
        let button = ActionButton("Filter") { clicks += 1 }
        button.frame = NSRect(x: 12, y: 12, width: 100, height: 32)
        button.image = UI.line(.filter)
        button.imagePosition = .imageLeading
        let nested = DesktopSymbol(.overview)
        let pref = PrefButton("") { _ in clicks += 1 }
        pref.frame = NSRect(x: 12, y: 60, width: 160, height: 36)
        Pref.pin(Pref.row([nested]), in: pref)
        window.contentView?.addSubview(button)
        window.contentView?.addSubview(pref)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = button.frame
        let original = try XCTUnwrap(button.image)
        let originalDuo = try XCTUnwrap(nested.image)
        button.performClick(nil)
        pref.performClick(nil)
        XCTAssertEqual(clicks, 2)
        try await Task.sleep(for: .milliseconds(110))
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        XCTAssertEqual(button.image === original, reduced)
        XCTAssertEqual(nested.image === originalDuo, reduced)
        XCTAssertEqual(button.frame, frame)
        XCTAssertEqual(button.image?.size, original.size)
        XCTAssertTrue(button.image?.isTemplate == true)
        button.performClick(nil)
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertTrue(button.image === original)
        XCTAssertTrue(nested.image === originalDuo)
        button.performClick(nil)
        let replacement = UI.line(.check)
        button.image = replacement
        try await Task.sleep(for: .milliseconds(70))
        XCTAssertTrue(button.image === replacement)
    }
}

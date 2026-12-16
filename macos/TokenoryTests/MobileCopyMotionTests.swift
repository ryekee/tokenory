// [INPUT]: A native mobile download panel with an isolated pasteboard.
// [OUTPUT]: Verify copy motion, its confirmation interval and cancellation on close.
// [POS]: The mobile copy button owns its path transition independently of click effects.
import AppKit
import XCTest
@testable import Tokenory

@MainActor
final class MobileCopyMotionTests: XCTestCase {
    func testCopyAndRestoreUseTheSameButtonAndStopOnClose() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let panel = MobileDownloadPanel(pasteboard: board) { _ in false }
        let window = NSWindow(contentRect: panel.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        window.orderBack(nil)
        defer { window.close() }
        let button = try XCTUnwrap(panel.subviews.flatMap(\.subviews).compactMap { $0 as? ActionButton }
            .first { $0.toolTip == L("mobile.copy") })
        let frame = button.frame
        XCTAssertFalse(button.playsIconMotion)
        button.invoke()
        XCTAssertEqual(button.imagePosition, NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .imageOnly : .noImage)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertEqual(button.image?.tiffRepresentation, UI.line(.check, size: 19).tiffRepresentation)
        button.invoke()
        XCTAssertEqual(button.imagePosition, .imageOnly)
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertEqual(button.image?.tiffRepresentation, UI.line(.copy, size: 19).tiffRepresentation)
        button.invoke()
        panel.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertEqual(button.image?.tiffRepresentation, UI.line(.copy, size: 19).tiffRepresentation)
        XCTAssertEqual(button.frame, frame)
    }
}

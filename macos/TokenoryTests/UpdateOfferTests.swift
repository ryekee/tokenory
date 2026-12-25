// [INPUT]: Markdown and plain-text Sparkle appcast descriptions in English and Simplified Chinese.
// [OUTPUT]: Verification of UpdateOfferNotesParser section grouping and bullet normalization.
// [POS]: Native unit tests for the custom Sparkle update offer sheet.
import XCTest
@testable import Tokenory

final class UpdateOfferTests: XCTestCase {
    func testParsesBilingualMarkdownSections() {
        let zh = """
        ## 新功能

        - 全新工程点阵 .dmg 安装页
        - 支持浅色与深色升级弹窗

        ## 修复

        - 修复关闭窗口后唤回延迟
        """
        let zhSections = UpdateOfferNotesParser.parse(zh)
        XCTAssertEqual(zhSections, [
            UpdateOfferSection(heading: "新功能", kind: .features, items: [
                "全新工程点阵 .dmg 安装页",
                "支持浅色与深色升级弹窗"
            ]),
            UpdateOfferSection(heading: "修复", kind: .fixes, items: [
                "修复关闭窗口后唤回延迟"
            ])
        ])

        let en = """
        ## New Features

        - Blueprint DMG installer

        ## Fixes

        - Faster window restore
        """
        let enSections = UpdateOfferNotesParser.parse(en)
        XCTAssertEqual(enSections, [
            UpdateOfferSection(heading: "New Features", kind: .features, items: ["Blueprint DMG installer"]),
            UpdateOfferSection(heading: "Fixes", kind: .fixes, items: ["Faster window restore"])
        ])
    }

    func testParsesPlainBulletsWithoutHeadings() {
        let plain = """
        • First change
        * Second change
        Third line
        """
        let sections = UpdateOfferNotesParser.parse(plain)
        XCTAssertEqual(sections, [
            UpdateOfferSection(heading: nil, kind: .features, items: [
                "First change",
                "Second change",
                "Third line"
            ])
        ])
    }

    func testIgnoresEmptyInputAndEmptySections() {
        XCTAssertTrue(UpdateOfferNotesParser.parse("   \n\n  ").isEmpty)
        XCTAssertTrue(UpdateOfferNotesParser.parse("## Empty\n\n## Also Empty").isEmpty)
    }
}

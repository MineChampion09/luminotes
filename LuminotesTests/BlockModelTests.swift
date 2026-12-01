import XCTest
@testable import Luminotes

final class BlockModelTests: XCTestCase {
    func testBlockTypeClassification() {
        for type in BlockType.allCases where type.isHeading {
            XCTAssertTrue((1...6).contains(headingLevel(type)), "\(type) should be a heading")
        }
        XCTAssertFalse(BlockType.paragraph.isHeading)
        XCTAssertFalse(BlockType.quote.isHeading)
    }

    func testListTypes() {
        XCTAssertTrue(BlockType.bulletedList.isList)
        XCTAssertTrue(BlockType.numberedList.isList)
        XCTAssertTrue(BlockType.todo.isList)
        XCTAssertFalse(BlockType.paragraph.isList)
        XCTAssertFalse(BlockType.toggle.isList)
    }

    func testTextEditorSupport() {
        for type in [BlockType.divider, .table, .pdf, .mermaid, .database, .image] {
            XCTAssertFalse(type.hasTextEditor, "\(type) should not host a text editor")
        }
        for type in [BlockType.paragraph, .heading1, .code, .math, .todo] {
            XCTAssertTrue(type.hasTextEditor, "\(type) should host a text editor")
        }
    }

    func testParagraphPlaceholder() {
        XCTAssertEqual(BlockType.paragraph.placeholder, "Type '/' for commands")
        XCTAssertEqual(BlockType.image.placeholder, "")
    }

    func testIndentIsClampedToSupportedRange() {
        XCTAssertEqual(Block(type: .paragraph, indent: 99).indent, 8)
        XCTAssertEqual(Block(type: .paragraph, indent: -4).indent, 0)
        XCTAssertEqual(Block(type: .paragraph, indent: 3).indent, 3)
    }

    func testDecodingEmptyObjectFallsBackToDefaults() throws {
        let block = try JSONDecoder().decode(Block.self, from: Data("{}".utf8))
        XCTAssertEqual(block.type, .paragraph)
        XCTAssertEqual(block.indent, 0)
        XCTAssertFalse(block.checked)
        XCTAssertTrue(block.text.isEmpty)
        XCTAssertEqual(block.calloutIcon, "💡")
    }

    func testDecodingUnknownTypeFailsInsteadOfGuessing() {
        let json = Data(#"{"type":"notABlockType"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(Block.self, from: json))
    }

    func testCodableRoundTripPreservesFields() throws {
        let original = Block(
            type: .todo,
            text: RichText("Buy milk"),
            checked: true,
            indent: 2,
            calloutIcon: "⚠️"
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(Block.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func testMakeBuildsTableAndCalloutDefaults() {
        XCTAssertNotNil(Block.make(.table).table)
        XCTAssertNil(Block.make(.paragraph).table)
        XCTAssertEqual(Block.make(.callout).calloutIcon, "💡")
    }

    private func headingLevel(_ type: BlockType) -> Int {
        switch type {
        case .heading1: return 1
        case .heading2: return 2
        case .heading3: return 3
        case .heading4: return 4
        case .heading5: return 5
        case .heading6: return 6
        default: return 0
        }
    }
}

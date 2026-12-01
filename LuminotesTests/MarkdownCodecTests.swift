import XCTest
@testable import Luminotes

final class MarkdownCodecTests: XCTestCase {
    func testParagraphRendersWithTrailingNewline() {
        XCTAssertEqual(MarkdownCodec.renderBlocks([Block(text: RichText("Hello"))]), "Hello\n")
    }

    func testParagraphsAreSeparatedByBlankLine() {
        let blocks = [Block(text: RichText("A")), Block(text: RichText("B"))]
        XCTAssertEqual(MarkdownCodec.renderBlocks(blocks), "A\n\nB\n")
    }

    func testHeadingsUseHashPrefix() {
        XCTAssertEqual(
            MarkdownCodec.renderBlocks([Block(type: .heading2, text: RichText("Sub"))]),
            "## Sub\n"
        )
        XCTAssertEqual(
            MarkdownCodec.renderBlocks([Block(type: .heading6, text: RichText("Deep"))]),
            "###### Deep\n"
        )
    }

    func testIndentedBlocksAreNestedWithTwoSpaces() {
        let block = Block(type: .bulletedList, text: RichText("nested"), indent: 2)
        XCTAssertEqual(MarkdownCodec.renderBlocks([block]), "    - nested\n")
    }

    func testTodoCheckboxState() {
        let open = Block(type: .todo, text: RichText("a"), checked: false)
        let done = Block(type: .todo, text: RichText("b"), checked: true)
        XCTAssertEqual(MarkdownCodec.renderBlocks([open, done]), "- [ ] a\n- [x] b\n")
    }

    func testNumberedListNumbersSequentiallyAndResets() {
        let items = [
            Block(type: .numberedList, text: RichText("one")),
            Block(type: .numberedList, text: RichText("two")),
            Block(type: .paragraph, text: RichText("break")),
            Block(type: .numberedList, text: RichText("again"))
        ]
        let rendered = MarkdownCodec.renderBlocks(items)
        XCTAssertTrue(rendered.contains("1. one\n2. two"))
        XCTAssertTrue(rendered.contains("1. again"))
    }

    func testCodeBlockLowercasesLanguage() {
        let block = Block(type: .code, text: RichText("let x = 1"), codeLanguage: "Swift")
        XCTAssertEqual(MarkdownCodec.renderBlocks([block]), "```swift\nlet x = 1\n```\n")
    }

    func testMathBlockUsesDoubleDollarFence() {
        let block = Block(type: .math, text: RichText("a^2 + b^2"))
        XCTAssertEqual(MarkdownCodec.renderBlocks([block]), "$$\na^2 + b^2\n$$\n")
    }

    func testCalloutKeywordFollowsIcon() {
        let warning = Block(type: .callout, text: RichText("Careful"), calloutIcon: "⚠️")
        XCTAssertEqual(MarkdownCodec.renderBlocks([warning]), "> [!WARNING]\n> Careful\n")

        let unknown = Block(type: .callout, text: RichText("Note"), calloutIcon: "🙂")
        XCTAssertTrue(MarkdownCodec.renderBlocks([unknown]).hasPrefix("> [!NOTE]"))
    }

    func testTableRendersHeaderSeparatorAndEscapesPipes() {
        let table = TableData(rows: [["A", "B"], ["1|2", "x"]])
        let block = Block(type: .table, table: table)
        XCTAssertEqual(
            MarkdownCodec.renderBlocks([block]),
            "| A | B |\n| --- | --- |\n| 1\\|2 | x |\n"
        )
    }

    func testImageWithSpacesInPathIsWrappedInAngles() {
        let block = Block(type: .image, text: RichText("cap"), imagePath: "my image.png")
        XCTAssertEqual(MarkdownCodec.renderBlocks([block]), "![cap](<my image.png>)\n")
    }

    func testDatabaseBlockWritesFenceWithFolderAndView() {
        let block = Block(type: .database, databasePath: "DB", databaseViewID: "view-1")
        XCTAssertEqual(
            MarkdownCodec.renderBlocks([block]),
            "```luminotes-db\nfolder: DB\nview: view-1\n```\n"
        )
    }

    func testExportAddsTitleHeadingButBodyDoesNot() {
        let note = Note(title: "My Note", blocks: [Block(text: RichText("Body"))])
        XCTAssertEqual(MarkdownCodec.export(note), "# My Note\n\nBody\n")
        XCTAssertEqual(MarkdownCodec.body(for: note), "Body\n")
    }

    func testFrontmatterIsKeptAndSeparated() {
        let note = Note(
            title: "T",
            blocks: [Block(text: RichText("Body"))],
            frontmatter: "---\ntags: a\n---"
        )
        let exported = MarkdownCodec.export(note)
        XCTAssertTrue(exported.hasPrefix("---\ntags: a\n---\n"))
        XCTAssertTrue(exported.contains("# T"))
    }

    func testBlankFrontmatterIsDropped() {
        let note = Note(title: "T", blocks: [Block(text: RichText("Body"))], frontmatter: "   \n")
        XCTAssertFalse(MarkdownCodec.export(note).hasPrefix("---"))
    }
}

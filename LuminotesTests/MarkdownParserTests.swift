import XCTest
@testable import Luminotes

final class MarkdownParserTests: XCTestCase {
    func testEmptyDocumentProducesOneParagraph() {
        let document = MarkdownParser.parse("")
        XCTAssertEqual(document.blocks.count, 1)
        XCTAssertEqual(document.blocks[0].type, .paragraph)
        XCTAssertNil(document.frontmatter)
    }

    func testHeadingAndParagraph() {
        let document = MarkdownParser.parse("# Hello\n\nWorld")
        XCTAssertEqual(document.blocks.count, 2)
        XCTAssertEqual(document.blocks[0].type, .heading1)
        XCTAssertEqual(document.blocks[0].text.plainText, "Hello")
        XCTAssertEqual(document.blocks[1].type, .paragraph)
        XCTAssertEqual(document.blocks[1].text.plainText, "World")
    }

    func testHeadingClosesTrailingHashes() {
        let document = MarkdownParser.parse("## Title ##")
        XCTAssertEqual(document.blocks[0].text.plainText, "Title")
    }

    func testSixHashesIsHeadingSixAndSevenFallsBack() {
        XCTAssertEqual(MarkdownParser.parse("###### Deep").blocks[0].type, .heading6)
        XCTAssertEqual(MarkdownParser.parse("####### Too deep").blocks[0].type, .paragraph)
    }

    func testTodoCheckboxStates() {
        let document = MarkdownParser.parse("- [ ] open\n- [x] done")
        XCTAssertEqual(document.blocks.count, 2)
        XCTAssertEqual(document.blocks[0].type, .todo)
        XCTAssertFalse(document.blocks[0].checked)
        XCTAssertEqual(document.blocks[1].type, .todo)
        XCTAssertTrue(document.blocks[1].checked)
        XCTAssertEqual(document.blocks[1].text.plainText, "done")
    }

    func testBulletedAndNumberedLists() {
        let document = MarkdownParser.parse("- bullet\n\n1. numbered")
        XCTAssertEqual(document.blocks[0].type, .bulletedList)
        XCTAssertEqual(document.blocks[1].type, .numberedList)
    }

    func testListIndentUsesTwoSpacesPerLevel() {
        let document = MarkdownParser.parse("    - deep")
        XCTAssertEqual(document.blocks[0].type, .bulletedList)
        XCTAssertEqual(document.blocks[0].indent, 2)
    }

    func testCodeFenceKeepsLanguageAndBody() {
        let document = MarkdownParser.parse("```swift\nlet x = 1\n```")
        XCTAssertEqual(document.blocks.count, 1)
        XCTAssertEqual(document.blocks[0].type, .code)
        XCTAssertEqual(document.blocks[0].codeLanguage, "Swift")
        XCTAssertEqual(document.blocks[0].text.plainText, "let x = 1")
    }

    func testMermaidFenceBecomesMermaidBlock() {
        let document = MarkdownParser.parse("```mermaid\ngraph TD;\n```")
        XCTAssertEqual(document.blocks[0].type, .mermaid)
        XCTAssertEqual(document.blocks[0].text.plainText, "graph TD;")
    }

    func testDatabaseFenceBecomesDatabaseBlock() {
        let document = MarkdownParser.parse("```luminotes-db\nfolder: Notes/DB\nview: table\n```")
        XCTAssertEqual(document.blocks[0].type, .database)
        XCTAssertEqual(document.blocks[0].databasePath, "Notes/DB")
        XCTAssertEqual(document.blocks[0].databaseViewID, "table")
    }

    func testDividerAndMathAndQuote() {
        XCTAssertEqual(MarkdownParser.parse("---").blocks[0].type, .divider)
        XCTAssertEqual(MarkdownParser.parse("$$\nx^2\n$$").blocks[0].type, .math)
        XCTAssertEqual(MarkdownParser.parse("> quoted").blocks[0].type, .quote)
        XCTAssertEqual(MarkdownParser.parse("> quoted").blocks[0].text.plainText, "quoted")
    }

    func testTableIsParsedWithHeaderAndBody() throws {
        let document = MarkdownParser.parse("| A | B |\n| --- | --- |\n| 1 | 2 |")
        XCTAssertEqual(document.blocks.count, 1)
        XCTAssertEqual(document.blocks[0].type, .table)
        let table = try XCTUnwrap(document.blocks[0].table)
        XCTAssertEqual(table.rowCount, 2)
        XCTAssertEqual(table.cell(row: 0, column: 0), "A")
        XCTAssertEqual(table.cell(row: 1, column: 1), "2")
    }

    func testFrontmatterIsSeparatedFromBody() {
        let document = MarkdownParser.parse("---\ntags: a\n---\n\nBody")
        XCTAssertNotNil(document.frontmatter)
        XCTAssertEqual(document.blocks.count, 1)
        XCTAssertEqual(document.blocks[0].text.plainText, "Body")
    }

    func testInlineStylesBecomeRuns() {
        let text = MarkdownParser.parseInline("a **b** c")
        XCTAssertEqual(text.plainText, "a b c")
        XCTAssertTrue(text.runs.contains { $0.bold && $0.text == "b" })
    }

    func testInlineMathAndWikiLink() {
        let math = MarkdownParser.parseInline("$x^2$")
        XCTAssertEqual(math.plainText, "$x^2$")

        let wiki = MarkdownParser.parseInline("[[Target]]")
        XCTAssertEqual(wiki.plainText, "Target")
        XCTAssertTrue(wiki.runs.first?.link?.hasPrefix("luminotes://open") == true)
    }

    func testCRLFIsNormalized() {
        let document = MarkdownParser.parse("# A\r\n\r\nB")
        XCTAssertEqual(document.blocks.count, 2)
        XCTAssertEqual(document.blocks[0].type, .heading1)
    }

    func testParseExportRoundTripKeepsBlockShape() {
        let note = Note(
            title: "",
            blocks: [
                Block(type: .heading1, text: RichText("Title")),
                Block(text: RichText("Body text")),
                Block(type: .todo, text: RichText("task"), checked: true)
            ]
        )
        let exported = MarkdownCodec.export(note)
        let reparsed = MarkdownParser.parse(exported)
        XCTAssertEqual(reparsed.blocks.count, 3)
        XCTAssertEqual(reparsed.blocks.map(\.type), [.heading1, .paragraph, .todo])
        XCTAssertEqual(reparsed.blocks[0].text.plainText, "Title")
        XCTAssertEqual(reparsed.blocks[2].checked, true)
    }
}

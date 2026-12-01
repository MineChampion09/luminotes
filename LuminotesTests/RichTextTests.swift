import XCTest
@testable import Luminotes

final class RichTextTests: XCTestCase {
    func testPlainTextAndEmptiness() {
        XCTAssertEqual(RichText("Hello").plainText, "Hello")
        XCTAssertTrue(RichText().isEmpty)
        XCTAssertTrue(RichText("").isEmpty)
        XCTAssertFalse(RichText("x").isEmpty)
    }

    func testAppendCoalescesRunsWithSameStyle() {
        var text = RichText("a")
        text.append(RichText.Run(text: "b"))
        XCTAssertEqual(text.runs.count, 1)
        XCTAssertEqual(text.plainText, "ab")
    }

    func testAppendKeepsRunsWithDifferentStyle() {
        var text = RichText("a")
        text.append(RichText.Run(text: "b", bold: true))
        XCTAssertEqual(text.runs.count, 2)
        XCTAssertEqual(text.plainText, "ab")
    }

    func testEmptyRunIsIgnoredUnlessItIsMath() {
        var text = RichText("a")
        text.append(RichText.Run(text: ""))
        XCTAssertEqual(text.plainText, "a")
        text.append(RichText.Run(text: "", math: "x^2"))
        XCTAssertEqual(text.plainText, "a$x^2$")
    }

    func testMarkdownForStyles() {
        XCTAssertEqual(RichText.Run(text: "x", bold: true).markdownIfAlone, "**x**")
        XCTAssertEqual(RichText.Run(text: "x", italic: true).markdownIfAlone, "*x*")
        XCTAssertEqual(RichText.Run(text: "x", strikethrough: true).markdownIfAlone, "~~x~~")
        XCTAssertEqual(RichText.Run(text: "x", code: true).markdownIfAlone, "`x`")
        XCTAssertEqual(RichText.Run(text: "x", underline: true).markdownIfAlone, "<u>x</u>")
    }

    func testMarkdownForLinkAndMath() {
        let link = RichText(runs: [RichText.Run(text: "here", link: "https://example.com")])
        XCTAssertEqual(link.markdown, "[here](https://example.com)")

        let math = RichText(runs: [RichText.Run(text: "", math: "E = mc^2")])
        XCTAssertEqual(math.markdown, "$E = mc^2$")
    }

    func testUTF16CountUsesOneUnitForMathRuns() {
        XCTAssertEqual(RichText("abc").utf16Count, 3)
        XCTAssertEqual(RichText(runs: [RichText.Run(text: "", math: "x")]).utf16Count, 1)
    }

    func testUTF16CountCountsEmojiAsTwoUnits() {
        XCTAssertEqual(RichText("👋").utf16Count, 2)
    }

    func testReplaceAllDropsStyles() {
        var text = RichText(runs: [RichText.Run(text: "x", bold: true)])
        text.replaceAll(with: "plain")
        XCTAssertEqual(text.runs.count, 1)
        XCTAssertFalse(text.runs[0].bold)
        XCTAssertEqual(text.plainText, "plain")
    }

    func testAppendingIsNonMutating() {
        let base = RichText("a")
        let combined = base.appending(RichText("b"))
        XCTAssertEqual(base.plainText, "a")
        XCTAssertEqual(combined.plainText, "ab")
    }
}

private extension RichText.Run {
    /// Markdown for a lone run, via the owning type, so the test stays on public surface.
    var markdownIfAlone: String {
        RichText(runs: [self]).markdown
    }
}

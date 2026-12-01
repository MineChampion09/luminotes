import XCTest
@testable import Luminotes

final class DatabaseFormulaTests: XCTestCase {
    func testEmptyFormulaIsValid() {
        XCTAssertNil(DatabaseFormula.validate(""))
        XCTAssertNil(DatabaseFormula.validate("   \n"))
    }

    func testArithmeticFormulaIsValid() {
        XCTAssertNil(DatabaseFormula.validate("1 + 1"))
        XCTAssertNil(DatabaseFormula.validate("round(2.5) * 2"))
    }

    func testBrokenFormulaIsRejected() {
        XCTAssertNotNil(DatabaseFormula.validate("1 +"))
        XCTAssertNotNil(DatabaseFormula.validate("("))
        XCTAssertNotNil(DatabaseFormula.validate("\"unterminated"))
    }

    func testEmptyFormulaEvaluatesToEmptyString() {
        XCTAssertEqual(evaluate(""), "")
    }

    func testArithmeticResults() {
        XCTAssertEqual(evaluate("1 + 1"), "2")
        XCTAssertEqual(evaluate("6 * 7"), "42")
        XCTAssertEqual(evaluate("10 - 3.5"), "6.5")
    }

    func testDivisionIsRoundedToTwoDecimalsAndStripsZeros() {
        XCTAssertEqual(evaluate("10 / 4"), "2.5")
        XCTAssertEqual(evaluate("1 / 3"), "0.33")
        XCTAssertEqual(evaluate("9 / 3"), "3")
    }

    func testDivisionByZeroIsEmpty() {
        XCTAssertEqual(evaluate("1 / 0"), "")
    }

    func testComparisonRendersAsYesNo() {
        XCTAssertEqual(evaluate("2 > 1"), "Yes")
        XCTAssertEqual(evaluate("2 < 1"), "No")
    }

    func testStringFunctions() {
        XCTAssertEqual(evaluate("upper(\"abc\")"), "ABC")
        XCTAssertEqual(evaluate("lower(\"ABC\")"), "abc")
        XCTAssertEqual(evaluate("concat(\"a\", \"b\")"), "ab")
        XCTAssertEqual(evaluate("length(\"abc\")"), "3")
    }

    func testConditionalFunction() {
        XCTAssertEqual(evaluate("if(1 > 0, \"yes\", \"no\")"), "yes")
        XCTAssertEqual(evaluate("if(1 < 0, \"yes\", \"no\")"), "no")
    }

    func testInvalidFormulaEvaluatesToError() {
        XCTAssertEqual(evaluate("1 +"), "#ERROR")
    }

    // MARK: - Helpers

    private func evaluate(_ source: String) -> String {
        let property = DatabaseProperty(name: "Calc", type: .formula, formula: source)
        let config = DatabaseConfig(properties: [property], views: [])
        return DatabaseFormula.evaluate(property: property, row: makeRow(), config: config)
    }

    private func makeRow() -> DatabaseRow {
        DatabaseRow(
            id: "row-1",
            url: URL(fileURLWithPath: "/tmp/row-1.md"),
            relativePath: "row-1.md",
            title: "Row",
            fileExtension: "md",
            isMarkdown: true,
            createdAt: Date(timeIntervalSince1970: 0),
            modifiedAt: Date(timeIntervalSince1970: 0),
            values: [:]
        )
    }
}

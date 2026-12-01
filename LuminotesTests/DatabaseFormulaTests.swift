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

    func testFormatNumberUsesIntegerForWholeValues() {
        XCTAssertEqual(DatabaseFormula.formatNumber(42), "42")
        XCTAssertEqual(DatabaseFormula.formatNumber(-7), "-7")
        XCTAssertEqual(DatabaseFormula.formatNumber(0), "0")
    }

    func testFormatNumberTrimsTrailingZeros() {
        XCTAssertEqual(DatabaseFormula.formatNumber(3.14159), "3.14")
        XCTAssertEqual(DatabaseFormula.formatNumber(2.5), "2.5")
        XCTAssertEqual(DatabaseFormula.formatNumber(1.10), "1.1")
    }

    func testFormatNumberRejectsNonFiniteValues() {
        XCTAssertEqual(DatabaseFormula.formatNumber(.infinity), "")
        XCTAssertEqual(DatabaseFormula.formatNumber(.nan), "")
    }
}

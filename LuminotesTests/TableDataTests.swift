import XCTest
@testable import Luminotes

final class TableDataTests: XCTestCase {
    func testDefaultTableShape() {
        let table = TableData()
        XCTAssertEqual(table.rowCount, 2)
        XCTAssertEqual(table.columnCount, 2)
        XCTAssertEqual(table.cell(row: 0, column: 0), "Column 1")
    }

    func testInitNormalizesRaggedRows() {
        let table = TableData(rows: [["a", "b", "c"], ["d"]])
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.rows[1], ["d", "", ""])
    }

    func testEmptyRowsBecomeOneCell() {
        let table = TableData(rows: [])
        XCTAssertEqual(table.rowCount, 1)
        XCTAssertEqual(table.columnCount, 1)
    }

    func testAddRowKeepsWidth() {
        var table = TableData(rows: [["a", "b"]])
        table.addRow()
        XCTAssertEqual(table.rowCount, 2)
        XCTAssertEqual(table.rows[1], ["", ""])
    }

    func testAddColumnKeepsHeight() {
        var table = TableData(rows: [["a"], ["b"]])
        table.addColumn()
        XCTAssertEqual(table.columnCount, 2)
        XCTAssertEqual(table.rows, [["a", ""], ["b", ""]])
    }

    func testRemoveLastColumnStopsAtOneColumn() {
        var table = TableData(rows: [["a", "b"]])
        table.removeLastColumn()
        XCTAssertEqual(table.columnCount, 1)
        table.removeLastColumn()
        XCTAssertEqual(table.columnCount, 1)
    }

    func testRemoveLastRowStopsAtOneRow() {
        var table = TableData(rows: [["a"]])
        table.removeLastRow()
        XCTAssertEqual(table.rowCount, 1)
    }

    func testOutOfBoundsCellAndSetCellAreSafe() {
        var table = TableData(rows: [["a"]])
        XCTAssertEqual(table.cell(row: 9, column: 9), "")
        table.setCell(row: 9, column: 9, value: "x")
        XCTAssertEqual(table.rows, [["a"]])
    }

    func testSetCellWritesValue() {
        var table = TableData(rows: [["a", "b"]])
        table.setCell(row: 0, column: 1, value: "changed")
        XCTAssertEqual(table.cell(row: 0, column: 1), "changed")
    }
}

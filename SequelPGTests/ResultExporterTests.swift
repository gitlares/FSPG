import XCTest
@testable import SequelPG

final class ResultExporterTests: XCTestCase {
    private func export(_ format: ResultExportFormat, columns: [String], rows: [[CellValue]]) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("previous contents".utf8).write(to: url)
        try ResultExporter.write(columns: columns, rows: rows, format: format, to: url)
        return try Data(contentsOf: url)
    }

    func testMultipleBuffersPreserveRowOrderAndUnicode() throws {
        let values = (0..<4000).map { "México, \($0) 🚲" }
        let rows = values.map { [CellValue.text($0)] }
        let csv = try export(.csv, columns: ["name"], rows: rows)
        XCTAssertEqual(String(decoding: csv, as: UTF8.self), "name\n" + values.map { "\"\($0)\"\n" }.joined())
        let json = try decode(export(.json, columns: ["name"], rows: rows))
        XCTAssertEqual(json.compactMap { $0["name"] as? String }, values)
    }

    // MARK: - CSV

    func testCSVSimpleRows() throws {
        let data = try export(.csv,
            columns: ["id", "name"],
            rows: [
                [.text("1"), .text("alice")],
                [.text("2"), .text("bob")],
            ]
        )
        XCTAssertEqual(String(data: data, encoding: .utf8), "id,name\n1,alice\n2,bob\n")
    }

    func testCSVQuotesFieldsWithCommaQuoteAndNewline() throws {
        let data = try export(.csv,
            columns: ["a"],
            rows: [
                [.text("has,comma")],
                [.text("has \"quote\"")],
                [.text("has\nnewline")],
            ]
        )
        XCTAssertEqual(
            String(data: data, encoding: .utf8),
            "a\n\"has,comma\"\n\"has \"\"quote\"\"\"\n\"has\nnewline\"\n"
        )
    }

    func testCSVQuotesHeaderWhenNeeded() throws {
        let data = try export(.csv, columns: ["weird,col"], rows: [])
        XCTAssertEqual(String(data: data, encoding: .utf8), "\"weird,col\"\n")
    }

    func testCSVNullBecomesEmptyField() throws {
        let data = try export(.csv,
            columns: ["a", "b", "c"],
            rows: [[.text("x"), .null, .text("z")]]
        )
        XCTAssertEqual(String(data: data, encoding: .utf8), "a,b,c\nx,,z\n")
    }

    func testCSVEmptyResultIsHeaderOnly() throws {
        let data = try export(.csv, columns: ["only"], rows: [])
        XCTAssertEqual(String(data: data, encoding: .utf8), "only\n")
    }

    // MARK: - JSON

    private func decode(_ data: Data) throws -> [[String: Any]] {
        let any = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(any as? [[String: Any]])
    }

    func testJSONRowsAreObjectsKeyedByColumn() throws {
        let data = try export(.json,
            columns: ["id", "name"],
            rows: [
                [.text("1"), .text("alice")],
                [.text("2"), .text("bob")],
            ]
        )
        let objects = try decode(data)
        XCTAssertEqual(objects.count, 2)
        XCTAssertEqual(objects[0]["id"] as? String, "1")
        XCTAssertEqual(objects[0]["name"] as? String, "alice")
        XCTAssertEqual(objects[1]["name"] as? String, "bob")
    }

    func testJSONNullCellEncodesAsNull() throws {
        let data = try export(.json,
            columns: ["a", "b"],
            rows: [[.null, .text("x")]]
        )
        let objects = try decode(data)
        XCTAssertEqual(objects.count, 1)
        XCTAssertTrue(objects[0]["a"] is NSNull)
        XCTAssertEqual(objects[0]["b"] as? String, "x")
    }

    func testJSONEmptyResultIsEmptyArray() throws {
        let data = try export(.json, columns: ["a"], rows: [])
        XCTAssertEqual(try decode(data).count, 0)
    }

    func testJSONEscapesSpecialCharacters() throws {
        let nasty = "line1\nline2 \"quoted\" \\backslash"
        let data = try export(.json, columns: ["v"], rows: [[.text(nasty)]])
        let objects = try decode(data)
        XCTAssertEqual(objects[0]["v"] as? String, nasty)
    }

    // MARK: - Duplicate column names

    func testDedupedKeysSuffixesDuplicates() {
        XCTAssertEqual(
            ResultExporter.dedupedKeys(["id", "name", "id", "id"]),
            ["id", "name", "id_2", "id_3"]
        )
    }

    func testJSONDuplicateColumnsKeepAllCells() throws {
        let data = try export(.json,
            columns: ["id", "id"],
            rows: [[.text("left"), .text("right")]]
        )
        let objects = try decode(data)
        XCTAssertEqual(objects[0]["id"] as? String, "left")
        XCTAssertEqual(objects[0]["id_2"] as? String, "right")
    }

    // MARK: - Format metadata

    func testFormatFileExtensions() {
        XCTAssertEqual(ResultExportFormat.csv.fileExtension, "csv")
        XCTAssertEqual(ResultExportFormat.json.fileExtension, "json")
    }
}

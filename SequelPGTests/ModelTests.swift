import AppKit
import XCTest
@testable import SequelPG

final class CellValueTests: XCTestCase {

    func testNullDisplayString() {
        XCTAssertEqual(CellValue.null.displayString, "NULL")
    }

    func testTextDisplayString() {
        XCTAssertEqual(CellValue.text("hello").displayString, "hello")
    }

    func testLargeTextDisplayString() {
        // Truncation now happens at decode time in PostgresClient, not in displayString.
        // CellValue.displayString returns the stored text as-is.
        let largeText = String(repeating: "x", count: 15_000)
        let display = CellValue.text(largeText).displayString
        XCTAssertEqual(display.count, 15_000)
    }

    func testIsNull() {
        XCTAssertTrue(CellValue.null.isNull)
        XCTAssertFalse(CellValue.text("").isNull)
    }

    func testEquality() {
        XCTAssertEqual(CellValue.null, CellValue.null)
        XCTAssertEqual(CellValue.text("a"), CellValue.text("a"))
        XCTAssertNotEqual(CellValue.null, CellValue.text(""))
    }
}

final class AppErrorTests: XCTestCase {

    func testConnectionFailedMessage() {
        let error = AppError.connectionFailed("refused")
        XCTAssertTrue(error.userMessage.contains("Connection failed"))
        XCTAssertTrue(error.userMessage.contains("refused"))
    }

    func testQueryTimeoutMessage() {
        let error = AppError.queryTimeout
        XCTAssertTrue(error.userMessage.contains("timed out"))
    }

    func testValidationFailedMessage() {
        let error = AppError.validationFailed(["Name is required.", "Host is required."])
        let message = error.userMessage
        XCTAssertTrue(message.contains("Name is required."))
        XCTAssertTrue(message.contains("Host is required."))
    }

    func testNotConnectedMessage() {
        let error = AppError.notConnected
        XCTAssertTrue(error.userMessage.contains("Not connected"))
    }

    func testForeignKeyViolationErrorDescription() {
        let error = AppError.foreignKeyViolation("Key (id)=(1) is still referenced from table \"orders\"")
        XCTAssertEqual(
            error.errorDescription,
            "Foreign key violation: Key (id)=(1) is still referenced from table \"orders\""
        )
    }

    func testForeignKeyViolationUserMessage() {
        let error = AppError.foreignKeyViolation("referenced row")
        XCTAssertEqual(error.userMessage, "Foreign key violation: referenced row")
    }

    func testForeignKeyViolationUserMessageContainsForeignKey() {
        let error = AppError.foreignKeyViolation("detail text")
        XCTAssertTrue(error.userMessage.contains("Foreign key violation"))
        XCTAssertTrue(error.userMessage.contains("detail text"))
    }

    func testForeignKeyViolationWithEmptyMessage() {
        let error = AppError.foreignKeyViolation("")
        XCTAssertEqual(error.errorDescription, "Foreign key violation: ")
    }

    func testUnderlyingErrorMessage() {
        let error = AppError.underlying("something went wrong")
        XCTAssertEqual(error.userMessage, "something went wrong")
    }

    func testKeychainErrorMessage() {
        let error = AppError.keychainError("access denied")
        XCTAssertTrue(error.userMessage.contains("Keychain error"))
        XCTAssertTrue(error.userMessage.contains("access denied"))
    }

    func testQueryFailedMessage() {
        let error = AppError.queryFailed("syntax error")
        XCTAssertTrue(error.userMessage.contains("Query failed"))
        XCTAssertTrue(error.userMessage.contains("syntax error"))
    }
}

final class SSLModeTests: XCTestCase {

    func testAllCases() {
        XCTAssertEqual(SSLMode.allCases.count, 5)
    }

    func testDisplayNames() {
        XCTAssertEqual(SSLMode.off.displayName, "Off")
        XCTAssertEqual(SSLMode.prefer.displayName, "Prefer")
        XCTAssertEqual(SSLMode.require.displayName, "Require")
        XCTAssertEqual(SSLMode.verifyCa.displayName, "Verify CA")
        XCTAssertEqual(SSLMode.verifyFull.displayName, "Verify Full")
    }

    func testCodable() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for mode in SSLMode.allCases {
            let data = try encoder.encode(mode)
            let decoded = try decoder.decode(SSLMode.self, from: data)
            XCTAssertEqual(decoded, mode)
        }
    }
}

final class ConnectionFailureTests: XCTestCase {

    private let hbaPrefix = #"no pg_hba.conf entry for host "10.0.0.5", user "app", database "db""#
    private var hbaNoEncryption: String { hbaPrefix + ", no encryption" }
    private var hbaSSLEncryption: String { hbaPrefix + ", SSL encryption" }

    func testSSLUnsupportedSuggestsPreferOrOff() {
        let message = ConnectionFailure.sslUnsupported.message(sslMode: .require, endpoint: "localhost:5432")
        XCTAssertTrue(message.contains("localhost:5432"))
        XCTAssertTrue(message.contains("Set SSL Mode to Prefer or Off"))
    }

    func testCertificateRejectedSuggestsCAFileOrSkippingVerification() {
        let message = ConnectionFailure.certificateRejected("CERTIFICATE_VERIFY_FAILED")
            .message(sslMode: .verifyFull, endpoint: "db:5432")
        XCTAssertTrue(message.contains("CERTIFICATE_VERIFY_FAILED"))
        XCTAssertTrue(message.contains("CA certificate"))
        XCTAssertTrue(message.contains("Don't verify server certificate"))
    }

    func testHandshakeHintOnlyWhenSSLIsRequired() {
        let failure = ConnectionFailure.tlsHandshakeFailed("WRONG_VERSION_NUMBER")
        XCTAssertTrue(failure.message(sslMode: .require, endpoint: "db:5432").contains("Try SSL Mode Prefer or Off"))
        XCTAssertFalse(failure.message(sslMode: .prefer, endpoint: "db:5432").contains("Try SSL Mode"))
    }

    func testServerMessageIsShownAsIs() {
        let failure = ConnectionFailure.server(
            message: #"password authentication failed for user "dbo""#, sqlState: "28P01"
        )
        XCTAssertEqual(
            failure.message(sslMode: .prefer, endpoint: "localhost:5432"),
            #"password authentication failed for user "dbo""#
        )
    }

    func testHbaRequiringSSLSuggestsRequire() {
        let failure = ConnectionFailure.server(message: hbaNoEncryption, sqlState: "28000")
        XCTAssertTrue(failure.message(sslMode: .off, endpoint: "db:5432").contains("Set SSL Mode to Require"))
        XCTAssertFalse(failure.message(sslMode: .require, endpoint: "db:5432").contains("Set SSL Mode"))
    }

    func testHbaRejectingSSLSuggestsPreferOrOff() {
        let failure = ConnectionFailure.server(message: hbaSSLEncryption, sqlState: "28000")
        XCTAssertTrue(
            failure.message(sslMode: .verifyFull, endpoint: "db:5432").contains("Set SSL Mode to Prefer or Off")
        )
        XCTAssertFalse(failure.message(sslMode: .off, endpoint: "db:5432").contains("Set SSL Mode"))
    }

    func testUnreachableNamesEndpoint() {
        let message = ConnectionFailure.unreachable("Connection refused")
            .message(sslMode: .prefer, endpoint: "localhost:5433")
        XCTAssertTrue(message.contains("Could not reach localhost:5433 (Connection refused)"))
    }

    func testPlaintextRetryOnlyForSSLNegotiationFailures() {
        XCTAssertTrue(ConnectionFailure.certificateRejected("x").allowsPlaintextRetry)
        XCTAssertTrue(ConnectionFailure.tlsHandshakeFailed("x").allowsPlaintextRetry)
        XCTAssertTrue(ConnectionFailure.server(message: hbaSSLEncryption, sqlState: "28000").allowsPlaintextRetry)

        XCTAssertFalse(ConnectionFailure.server(message: hbaNoEncryption, sqlState: "28000").allowsPlaintextRetry)
        XCTAssertFalse(ConnectionFailure.server(message: "password authentication failed", sqlState: "28P01")
            .allowsPlaintextRetry)
        XCTAssertFalse(ConnectionFailure.sslUnsupported.allowsPlaintextRetry)
        XCTAssertFalse(ConnectionFailure.unreachable("Connection refused").allowsPlaintextRetry)
    }
}

final class DBObjectTests: XCTestCase {

    func testIdentity() {
        let obj = DBObject(schema: "public", name: "users", type: .table)
        XCTAssertEqual(obj.id, "public\0users\0table")
    }

    func testEquality() {
        let a = DBObject(schema: "public", name: "users", type: .table)
        let b = DBObject(schema: "public", name: "users", type: .table)
        XCTAssertEqual(a, b)
    }

    func testInequality() {
        let a = DBObject(schema: "public", name: "users", type: .table)
        let b = DBObject(schema: "public", name: "posts", type: .table)
        XCTAssertNotEqual(a, b)
    }
}

final class ColumnInfoTests: XCTestCase {
    func testTypePickerModifierBoundsAndCatalogRoundTrip() {
        for sql in ["varchar(1)", "character varying(10485760)", "numeric(1000,-1000)",
                    "decimal(1,1000)", "timestamp(0) with time zone", "time(6) without time zone",
                    "numeric", "boolean", "myschema.custom_type[]"] {
            XCTAssertEqual(ColumnTypeDraft(sql).sql, sql)
        }
        for sql in ["varchar(0)", "varchar(10485761)", "numeric(1001)", "numeric(2,-1001)", "time(7)"] {
            XCTAssertNil(ColumnTypeDraft(sql).sql)
        }
        XCTAssertEqual(ColumnTypeDraft("character varying(64)").displayType, "varchar")
        XCTAssertEqual(ColumnTypeDraft("character varying(64)").displayParameter, "64")
        XCTAssertEqual(ColumnTypeDraft("numeric(2,-3)").displayParameter, "2, -3")
        XCTAssertEqual(ColumnTypeDraft("integer").displayParameter, "")
        XCTAssertEqual(ColumnTypeDraft("numeric(10,2)").replacingParameters(with: "12, -3"), "numeric(12,-3)")
        XCTAssertNil(ColumnTypeDraft("numeric").replacingParameters(with: "12,"))
        XCTAssertNil(ColumnTypeDraft("integer").replacingParameters(with: "10"))
        XCTAssertNil(ColumnTypeDraft("varchar").replacingParameters(with: "0"))
        XCTAssertEqual(ColumnTypeDraft("varchar(64)").replacingParameters(with: ""), "varchar")
        XCTAssertTrue(isValidTypeName("numeric(2,-3)"))
        XCTAssertFalse(isValidTypeName("numeric(2,--3)"))
    }


    func testIdentity() {
        let col = ColumnInfo(
            name: "id",
            ordinalPosition: 1,
            dataType: "integer",
            isNullable: false,
            columnDefault: nil,
            characterMaximumLength: nil
        )
        XCTAssertEqual(col.id, "1_id")
    }

    func testNullableColumn() {
        let col = ColumnInfo(
            name: "email",
            ordinalPosition: 3,
            dataType: "character varying",
            isNullable: true,
            columnDefault: nil,
            characterMaximumLength: 255
        )
        XCTAssertTrue(col.isNullable)
        XCTAssertEqual(col.characterMaximumLength, 255)
    }

    func testTypedDefaultLiteralsAndExpressions() {
        for (type, expression, display) in [
            ("integer", "'-2'::integer", "-2"),
            ("boolean", "false", "false"),
            ("date", "'2026-12-07'::date", "2026-12-07"),
            ("jsonb", "'{}'::jsonb", "{}"),
            ("public.status", "'active'::public.status", "active"),
            ("timestamp with time zone", "CURRENT_TIMESTAMP", "CURRENT_TIMESTAMP"),
            ("numeric", "'1.6'::integer", "'1.6'::integer"),
        ] {
            let column = ColumnInfo(name: "v", ordinalPosition: 1, dataType: type, isNullable: true,
                                    columnDefault: expression, characterMaximumLength: nil)
            XCTAssertEqual(column.displayedDefault, display)
            XCTAssertEqual(column.columnDefault, expression)
        }
    }

    func testDefaultDisplaySimplifiesLiteralWithoutChangingCatalogExpression() {
        let examples: [(String?, String?)] = [
            ("'pending'::character varying", "pending"),
            ("'it''s ready'::character varying", "it's ready"),
            ("''::character varying", "''"),
            ("nextval('items_id_seq'::regclass)", "nextval('items_id_seq'::regclass)"),
            ("now()", "now()"),
            ("'pending'::text", "pending"),
            ("'NULL'::text", "'NULL'"),
            ("'pending'::varchar(2)", "'pending'::varchar(2)"),
            ("'pre'::text || 'fix'::text", "'pre'::text || 'fix'::text"),
            ("true", "true"),
            (nil, nil),
        ]
        for (expression, display) in examples {
            let column = ColumnInfo(
                name: "status", ordinalPosition: 1, dataType: "character varying", isNullable: false,
                columnDefault: expression, characterMaximumLength: 32, formattedDataType: "character varying(32)"
            )
            XCTAssertEqual(column.displayedDefault, display)
            XCTAssertEqual(column.columnDefault, expression)
        }
    }

}

final class QueryResultTests: XCTestCase {

    func testRowAndColumnCount() {
        let result = QueryResult(
            columns: ["a", "b"],
            rows: [[.text("1"), .text("2")], [.text("3"), .text("4")]],
            executionTime: 0.5,
            rowsAffected: nil,
            isTruncated: false
        )
        XCTAssertEqual(result.rowCount, 2)
        XCTAssertEqual(result.columnCount, 2)
    }

    func testTruncatedResult() {
        let result = QueryResult(
            columns: ["x"],
            rows: [],
            executionTime: 1.0,
            rowsAffected: nil,
            isTruncated: true
        )
        XCTAssertTrue(result.isTruncated)
    }
}

final class PostgresArrayTextTests: XCTestCase {

    // MARK: - Serialize

    func testSerializeKeepsControlCharactersRawInsideQuotes() {
        let text = serializePostgresArray([ArrayItem(value: "a\nb"), ArrayItem(value: "c\td")])
        XCTAssertEqual(text, "{\"a\nb\",\"c\td\"}")
    }

    func testSerializeEscapesBackslashAndQuote() {
        let text = serializePostgresArray([ArrayItem(value: "x\\y\"z")])
        XCTAssertEqual(text, "{\"x\\\\y\\\"z\"}")
    }

    func testSerializeQuotesStringNullAndEmitsBareNull() {
        let text = serializePostgresArray([ArrayItem(value: "NULL"), ArrayItem(value: "", isNull: true)])
        XCTAssertEqual(text, "{\"NULL\",NULL}")
    }

    // MARK: - Parse

    func testParseQuotedNullIsAString() {
        let items = parsePostgresArray("{\"NULL\",NULL,null}")
        XCTAssertEqual(items.map(\.value), ["NULL", "", ""])
        XCTAssertEqual(items.map(\.isNull), [false, true, true])
    }

    func testParseQuotedElementKeepsSurroundingSpaces() {
        let items = parsePostgresArray("{\" a \",b}")
        XCTAssertEqual(items.map(\.value), [" a ", "b"])
    }

    func testParseQuotedEmptyString() {
        let items = parsePostgresArray("{\"\",x}")
        XCTAssertEqual(items.map(\.value), ["", "x"])
        XCTAssertFalse(items[0].isNull)
    }

    func testParseIgnoresWhitespaceAroundQuotedElements() {
        let items = parsePostgresArray("{ \"a\" , b}")
        XCTAssertEqual(items.map(\.value), ["a", "b"])
    }

    func testParseEscapedQuoteAndBackslashInsideQuotes() {
        let items = parsePostgresArray("{\"a\\\"b\",\"c\\\\d\"}")
        XCTAssertEqual(items.map(\.value), ["a\"b", "c\\d"])
    }

    func testParseUnquotedNullIsCaseInsensitiveAndTrimmed() {
        let items = parsePostgresArray("{ NuLl , x }")
        XCTAssertEqual(items.map(\.isNull), [true, false])
        XCTAssertEqual(items[1].value, "x")
    }

    func testSerializeQuotesVerticalTabAndFormFeed() {
        XCTAssertEqual(serializePostgresArray([ArrayItem(value: "\u{0B}x\u{0C}")]), "{\"\u{0B}x\u{0C}\"}")
    }

    // MARK: - Round trip

    func testRoundTripPreservesTrickyValues() {
        let values = ["a\nb", "tab\there", " padded ", "NULL", "", "q\"uote", "back\\slash", "{brace}", "a,b", "\u{0C}ff"]
        let parsed = parsePostgresArray(serializePostgresArray(values.map { ArrayItem(value: $0) }))
        XCTAssertEqual(parsed.map(\.value), values)
        XCTAssertTrue(parsed.allSatisfy { !$0.isNull })
    }
}

final class ConnectionProfileDisplayNameTests: XCTestCase {

    func testDisplayNameFallsBackToUntitled() {
        XCTAssertEqual(ConnectionProfile(name: "", host: "h", port: 5432, database: "d", username: "u").displayName, "Untitled")
        XCTAssertEqual(ConnectionProfile(name: "Prod", host: "h", port: 5432, database: "d", username: "u").displayName, "Prod")
    }
}

final class LightweightClientTests: XCTestCase {
    func testBudgetAccountsForUTF8AndCellStorageWithoutAcceptingPartialRows() {
        let bytes = MemoryLayout<[CellValue]>.stride + 2 * MemoryLayout<CellValue>.stride + 2
        var budget = ResultBudget(bytes: bytes)
        XCTAssertFalse(budget.accept([.null, .text("猫")]))
        XCTAssertEqual(budget.remaining, bytes)
        XCTAssertTrue(budget.accept([.null, .text("é")]))
        XCTAssertEqual(budget.remaining, 0)
        XCTAssertFalse(budget.accept([.null]))
    }

    func testPagingKeepsOrderEditsAndFullValues() throws {
        var builder = QueryRowBuilder(bytes: 100)
        try builder.append([.text("first")], preview: true)
        let text = String(repeating: "🐘", count: 5000)
        try builder.append([.text(text), .null, .text("")], preview: true)
        try builder.append([.text("last")], preview: true)
        let rows = try builder.finish()
        var sorted = rows.ordered(by: [2, 1, 0])
        XCTAssertTrue(rows.usesDisk)
        XCTAssertEqual(sorted[0], [.text("last")])
        XCTAssertEqual(sorted[2], [.text("first")])
        XCTAssertEqual(sorted[1], [.text(PostgresTypeDecoder.truncate(text)), .null, .text("")])
        XCTAssertEqual(sorted.cell(1, 0, full: true), .text(text))
        sorted.replace(row: 1, column: 0, value: .text("edited"))
        XCTAssertFalse(sorted.hasFullText(row: 1, column: 0))
        XCTAssertEqual(sorted[1][0], .text("edited"))
        XCTAssertEqual(rows.cell(1, 0, full: true), .text(text))
    }

    func testUTF8PreviewAndUnsafeKey() {
        let prefix = String(repeating: "x", count: 9999)
        let text = PostgresTypeDecoder.truncate(prefix + "🐘" + String(repeating: "é", count: 6000))
        XCTAssertEqual(text, prefix + "🐘…")
        XCTAssertEqual(PostgresTypeDecoder.truncate(prefix + "🐘"), prefix + "🐘")
        for key in [[CellValue.text(text)], [.text("<binary>")], []] {
            XCTAssertNil(RowMutationSQL.buildUpdateSQL(schema: "public", table: "t", columnName: "v",
                newValue: .text("new"), originalRow: key, resultColumns: ["id"], pkColumnNames: ["id"]))
        }
    }

    func testCSVChunksPreserveQuotedUTF8AndCheckMalformedInput() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = String(repeating: "a", count: 65_535) + "🐘"
        try Data("\"\(text)\"\"x\nz\",,\"\"\r\nok".utf8).write(to: url)
        let reader = try CSVRecordReader(url: url, delimiter: .comma)
        XCTAssertEqual(try reader.nextRecord(), [text + "\"x\nz", nil, ""])
        XCTAssertEqual(try reader.nextRecord(), ["ok"])
        XCTAssertNil(try reader.nextRecord())
        try Data(("\"" + text).utf8).write(to: url)
        XCTAssertThrowsError(try CSVRecordReader(url: url, delimiter: .comma).nextRecord())
    }

    func testStripPNGPreservesOrientationAndScale() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let pdf = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 40, height: 30)
        let consumer = try XCTUnwrap(CGDataConsumer(data: pdf as CFMutableData))
        let ctx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 15, width: 40, height: 15))
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 15))
        ctx.endPDFPage()
        ctx.closePDF()
        try DiagramPNG.write(pdf: pdf as Data, scale: 2, to: output, stripBytes: 2240)
        let image = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: output)))
        XCTAssertEqual(image.pixelsWide, 80)
        XCTAssertEqual(image.pixelsHigh, 60)
        for y in 0..<60 {
            let color = try XCTUnwrap(image.colorAt(x: 10, y: y)?.usingColorSpace(.deviceRGB))
            XCTAssertGreaterThan(y < 30 ? color.redComponent : color.blueComponent, 0.9)
        }
    }

    @MainActor
    func testRasterBudgetIncludesScaleAndRejectsInvalidDimensions() {
        let size = CGSize(width: 4096, height: 2048)
        XCTAssertTrue(ERDImageExporter.fitsSingleBitmap(size: size, scale: 2))
        XCTAssertFalse(ERDImageExporter.fitsSingleBitmap(size: size, scale: 3))
        XCTAssertFalse(ERDImageExporter.fitsSingleBitmap(size: .zero, scale: 1))
        XCTAssertFalse(ERDImageExporter.fitsSingleBitmap(size: size, scale: .infinity))
    }
}

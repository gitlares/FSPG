import Foundation
import NIOCore
import PostgresNIO

enum CSVImportService {
    static func run(_ request: CSVImportRequest, on connection: PostgresConnection) async throws -> CSVImportResult {
        let logger = connection.logger
        let database = try await PostgresSession.firstString(connection.query("SELECT current_database()", logger: logger))
        guard database == request.database else {
            throw AppError.importFailed("The connection switched databases. Open CSV Import again from the target table.")
        }

        if !request.useTransaction {
            return try await Self.applyCSVRowByRow(request, on: connection)
        }

        return try await PostgresSession.withTransaction(
            on: connection, begin: "BEGIN ISOLATION LEVEL REPEATABLE READ"
        ) {
            try await Self.applyCSV(request, on: connection)
        }
    }

    private static func openCSV(_ request: CSVImportRequest) throws -> CSVRecordReader {
        let reader = try CSVRecordReader(url: request.file, delimiter: request.delimiter)
        if let expected = request.expectedHeader, try reader.nextRecord() != expected {
            throw AppError.importFailed("The CSV header changed. Select the file again to review its columns.")
        }
        return reader
    }

    private static func applyCSV(_ request: CSVImportRequest, on connection: PostgresConnection) async throws -> CSVImportResult {
        let reader = try openCSV(request)
        let logger = connection.logger
        let target = quoteIdent(request.table.schema) + "." + quoteIdent(request.table.name)
        let stageName = "sequelpg_csv_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let stage = "pg_temp." + quoteIdent(stageName)
        let columns = request.destinationColumns
        let projection = columns.map(quoteIdent).joined(separator: ", ")
        try await connection.query(
            PostgresQuery(unsafeSQL: "CREATE TEMP TABLE \(quoteIdent(stageName)) ON COMMIT DROP AS SELECT \(projection) FROM \(target) WITH NO DATA"),
            logger: logger
        )

        // PostgresNIO quotes the COPY table parameter as a single identifier.
        // Give COPY a fixed lookup path, then restore the connection's path
        // before the destination's triggers or defaults run.
        let originalPath = try await PostgresSession.firstString(connection.query("SHOW search_path", logger: logger)) ?? ""
        try await connection.query("SET LOCAL search_path = pg_temp, pg_catalog", logger: logger)
        var inputRows = 0
        try await connection.copyFrom(table: stageName, logger: logger) { writer in
            inputRows = try await stream(reader, request: request, to: writer)
        }
        let restored = try await connection.query("SELECT pg_catalog.set_config('search_path', \(originalPath), true)", logger: logger)
        for try await _ in restored {}

        let sql: String
        var unmatchedRows = 0
        if request.mode == .update {
            let keys = request.matchColumns.map(quoteIdent)
            let match = keys.map { "t.\($0) = s.\($0)" }.joined(separator: " AND ")
            let nullKey = keys.map { "\($0) IS NULL" }.joined(separator: " OR ")
            let sourceKeys = keys.map { "s.\($0)" }.joined(separator: ", ")
            let validation = try await connection.query(PostgresQuery(unsafeSQL: """
                SELECT EXISTS (SELECT 1 FROM \(stage) WHERE \(nullKey)),
                       EXISTS (SELECT 1 FROM \(stage) GROUP BY \(keys.joined(separator: ", ")) HAVING count(*) > 1),
                       EXISTS (SELECT 1 FROM \(stage) s JOIN \(target) t ON \(match) GROUP BY \(sourceKeys) HAVING count(*) > 1),
                       (SELECT count(*) FROM \(stage) s WHERE NOT EXISTS (SELECT 1 FROM \(target) t WHERE \(match)))
                """), logger: logger)
            for try await row in validation {
                let (hasNullKey, repeatedSourceKey, multipleTargets, unmatched) = try row.decode((Bool, Bool, Bool, Int).self)
                unmatchedRows = unmatched
                if hasNullKey { throw AppError.importFailed("The matching columns must have values in every CSV row.") }
                if repeatedSourceKey { throw AppError.importFailed("More than one CSV row uses the same matching key.") }
                if multipleTargets { throw AppError.importFailed("A CSV row matches more than one destination row. Choose columns that identify a single row.") }
            }
            let assignments = columns.filter { !request.matchColumns.contains($0) }
                .map { "\(quoteIdent($0)) = s.\(quoteIdent($0))" }.joined(separator: ", ")
            sql = "UPDATE \(target) t SET \(assignments) FROM \(stage) s WHERE \(match)"
        } else {
            sql = "INSERT INTO \(target) (\(projection)) SELECT \(projection) FROM \(stage)"
        }
        let affected = try await connection.query(
            PostgresQuery(unsafeSQL: "WITH applied AS (\(sql) RETURNING 1) SELECT count(*) FROM applied"),
            logger: logger
        )
        var affectedRows = 0
        for try await row in affected { affectedRows = try row.decode(Int.self) }
        return CSVImportResult(inputRows: inputRows, affectedRows: affectedRows, unmatchedRows: unmatchedRows)
    }

    /// Feed COPY incrementally, even when a single quoted value spans many
    /// buffers. The optional prefix is the small-row fast path's lookahead.
    private static func stream(_ reader: CSVRecordReader, request: CSVImportRequest,
                               to writer: PostgresCopyFromWriter, prefix: [CSVRecordReader.Part] = []) async throws -> Int {
        var buffer = ByteBuffer()
        var rows = 0
        var index = 0
        let last = request.mapping.lastIndex { $0 != nil }
        while true {
            let part: CSVRecordReader.Part
            if index < prefix.count {
                part = prefix[index]
                index += 1
            } else if let next = try reader.nextPart() { part = next }
            else { break }
            try validate(part, request, reader)
            if request.mapping[part.column] != nil {
                if let text = part.text { writeCopyField(text, into: &buffer) }
                else { buffer.writeString("\\N") }
                if part.endsField && part.column != last { buffer.writeInteger(UInt8(9)) }
            }
            if part.endsRecord {
                buffer.writeInteger(UInt8(10))
                rows += 1
            }
            if buffer.readableBytes >= 65_536 {
                try await writer.write(buffer)
                buffer.clear()
            }
            if part.endsRecord && !prefix.isEmpty { break }
        }
        if buffer.readableBytes > 0 { try await writer.write(buffer) }
        return rows
    }

    private static func validate(_ part: CSVRecordReader.Part, _ request: CSVImportRequest, _ reader: CSVRecordReader) throws {
        guard request.mapping.indices.contains(part.column),
              !part.endsRecord || part.column + 1 == request.mapping.count else {
            let record = reader.recordNumber + (part.endsRecord ? 0 : 1)
            throw AppError.importFailed("CSV record \(record) has \(part.column + 1) fields. Expected \(request.mapping.count).")
        }
    }

    private static func applyCSVRowByRow(
        _ request: CSVImportRequest, on connection: PostgresConnection
    ) async throws -> CSVImportResult {
        let reader = try openCSV(request)
        let logger = connection.logger
        let target = quoteIdent(request.table.schema) + "." + quoteIdent(request.table.name)
        let columns = request.destinationColumns
        let projection = columns.map(quoteIdent).joined(separator: ", ")

        // Resolve types on the same connection that will parse the text inputs.
        // Leave type modifiers to the destination assignment: an explicit
        // varchar(n) cast could truncate an overlong value instead of rejecting it.
        let metadata = try await connection.query("""
            SELECT attname::text, pg_catalog.format_type(atttypid, NULL)
            FROM pg_catalog.pg_attribute
            WHERE attrelid = \(target)::regclass AND attnum > 0 AND NOT attisdropped
            """, logger: logger)
        var types: [String: String] = [:]
        for try await row in metadata {
            let (column, type) = try row.decode((String, String).self)
            types[column] = type
        }
        let values = try columns.enumerated().map { index, column in
            guard let type = types[column] else {
                throw AppError.importFailed("Column \(column) no longer exists. Open CSV Import again to review the mapping.")
            }
            return "$\(index + 1)::text::\(type)"
        }.joined(separator: ", ")

        let seenName = "sequelpg_csv_seen_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let seen = "pg_temp." + quoteIdent(seenName)
        let sourceSQL: (String) -> String
        if request.mode == .update {
            let keys = request.matchColumns.map(quoteIdent)
            let keyProjection = keys.joined(separator: ", ")
            do {
                try await connection.query(PostgresQuery(unsafeSQL: """
                    CREATE TEMP TABLE \(quoteIdent(seenName)) AS SELECT \(keyProjection) FROM \(target) WITH NO DATA
                    """), logger: logger)
                try await connection.query(PostgresQuery(unsafeSQL: """
                    ALTER TABLE \(seen) ADD UNIQUE (\(keyProjection))
                    """), logger: logger)
            } catch {
                await dropCSVSeenTable(seen, on: connection)
                throw error
            }
            let match = keys.map { "t.\($0) = s.\($0)" }.joined(separator: " AND ")
            let missingKey = keys.map { "s.\($0) IS NULL" }.joined(separator: " OR ")
            let assignments = columns.filter { !request.matchColumns.contains($0) }
                .map { "\(quoteIdent($0)) = s.\(quoteIdent($0))" }.joined(separator: ", ")
            sourceSQL = { source in """
                WITH source (\(projection)) AS MATERIALIZED (\(source)),
                candidates AS MATERIALIZED (
                    SELECT t.tableoid, t.ctid FROM \(target) t, source s WHERE \(match) LIMIT 2
                ),
                matches AS (SELECT count(*) FROM candidates),
                accepted AS (
                    INSERT INTO \(seen) (\(keyProjection))
                    SELECT \(keyProjection) FROM source s WHERE NOT (\(missingKey))
                    ON CONFLICT DO NOTHING RETURNING 1
                ),
                applied AS (
                    UPDATE \(target) t SET \(assignments)
                    FROM source s, candidates c
                    WHERE t.tableoid = c.tableoid AND t.ctid = c.ctid AND \(match)
                      AND (SELECT count FROM matches) = 1 AND EXISTS (SELECT 1 FROM accepted)
                    RETURNING 1
                )
                SELECT \(missingKey), EXISTS (SELECT 1 FROM accepted),
                       (SELECT count FROM matches), (SELECT count(*) FROM applied)
                FROM source s
                """ }
        } else {
            sourceSQL = { source in """
                WITH applied AS (INSERT INTO \(target) (\(projection)) \(source) RETURNING 1)
                SELECT false, true, 1::bigint, count(*) FROM applied
                """ }
        }

        var inputRows = 0
        var affectedRows = 0
        var unmatchedRows = 0
        do {
            let smallSQL = sourceSQL("VALUES (\(values))")
            while let first = try reader.nextPart() {
                try Task.checkCancellation()
                var prefix = [first]
                var size = first.text?.utf8.count ?? 0
                while prefix.last?.endsRecord == false, size < 65_536, let part = try reader.nextPart() {
                    try validate(part, request, reader)
                    prefix.append(part)
                    size += part.text?.utf8.count ?? 0
                }
                try validate(first, request, reader)
                let large = size >= 65_536
                var binds = PostgresBindings()
                if !large {
                    for part in prefix where request.mapping[part.column] != nil {
                        if let value = part.text { binds.append(value) } else { binds.appendNull() }
                    }
                }
                let stageName = "sequelpg_one_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
                let source = "SELECT \(projection) FROM pg_temp.\(quoteIdent(stageName))"
                let query = PostgresQuery(unsafeSQL: large ? sourceSQL(source) : smallSQL, binds: binds)
                let initial = prefix
                // Commit each record independently and count it only after COMMIT succeeds.
                // Deferred constraints can fail at COMMIT after the query returns its rows.
                let (missingKey, accepted, matches, affected) = try await Task.detached {
                    try await PostgresSession.withTransaction(on: connection, begin: "BEGIN") {
                        if large {
                            try await streamOne(initial, reader: reader, request: request, table: target,
                                                projection: projection, name: stageName, on: connection)
                        }
                        let rows = try await connection.query(query, logger: logger)
                        var summary = (false, true, 0, 0)
                        for try await row in rows { summary = try row.decode((Bool, Bool, Int, Int).self) }
                        return summary
                    }
                }.value
                if missingKey { throw AppError.importFailed("The matching columns must have values in every CSV row.") }
                if !accepted { throw AppError.importFailed("More than one CSV row uses the same matching key.") }
                if matches > 1 { throw AppError.importFailed("A CSV row matches more than one destination row. Choose columns that identify a single row.") }
                inputRows += 1
                affectedRows += affected
                if matches == 0 { unmatchedRows += 1 }
            }
        } catch {
            if request.mode == .update { await dropCSVSeenTable(seen, on: connection) }
            throw CSVPartialImportError(
                progress: CSVImportResult(inputRows: inputRows, affectedRows: affectedRows, unmatchedRows: unmatchedRows),
                recordNumber: inputRows + (request.expectedHeader == nil ? 1 : 2),
                reason: error
            )
        }
        if request.mode == .update { await dropCSVSeenTable(seen, on: connection) }
        return CSVImportResult(inputRows: inputRows, affectedRows: affectedRows, unmatchedRows: unmatchedRows)
    }

    private static func streamOne(_ prefix: [CSVRecordReader.Part], reader: CSVRecordReader,
                                  request: CSVImportRequest, table: String, projection: String,
                                  name: String, on connection: PostgresConnection) async throws {
        let logger = connection.logger
        try await connection.query(PostgresQuery(unsafeSQL: """
            CREATE TEMP TABLE \(quoteIdent(name)) ON COMMIT DROP AS SELECT \(projection) FROM \(table) WITH NO DATA
            """), logger: logger)
        let path = try await PostgresSession.firstString(connection.query("SHOW search_path", logger: logger)) ?? ""
        try await connection.query("SET LOCAL search_path = pg_temp, pg_catalog", logger: logger)
        try await connection.copyFrom(table: name, logger: logger) { writer in
            _ = try await stream(reader, request: request, to: writer, prefix: prefix)
        }
        let restored = try await connection.query("SELECT pg_catalog.set_config('search_path', \(path), true)", logger: logger)
        for try await _ in restored {}
    }

    private static func dropCSVSeenTable(_ table: String, on connection: PostgresConnection) async {
        if !connection.isClosed, !(await PostgresSession.runCleanup("DROP TABLE IF EXISTS \(table)", on: connection)) {
            try? await connection.close()
        }
    }

    private static func writeCopyField(_ value: String, into buffer: inout ByteBuffer) {
        // COPY's text wire format. CSV quoting was decoded by the reader.
        for byte in value.utf8 {
            switch byte {
            case 9: buffer.writeString("\\t")
            case 10: buffer.writeString("\\n")
            case 13: buffer.writeString("\\r")
            case 92: buffer.writeString("\\\\")
            default: buffer.writeInteger(byte)
            }
        }
    }
}

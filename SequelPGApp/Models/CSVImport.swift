import Foundation

enum CSVImportMode: String, CaseIterable, Identifiable, Sendable {
    case insert = "Insert Rows"
    case update = "Update Rows"

    var id: Self { self }
}

enum CSVDelimiter: String, CaseIterable, Identifiable, Sendable {
    case comma = ","
    case semicolon = ";"
    case tab = "\t"

    var id: Self { self }

    var title: String {
        switch self {
        case .comma: "Comma"
        case .semicolon: "Semicolon"
        case .tab: "Tab"
        }
    }

    var byte: UInt8 { rawValue.utf8.first! }
}

struct CSVImportTarget: Identifiable {
    let id = UUID()
    let database: String
    let table: DBObject
    let columns: [ColumnInfo]
}

struct CSVImportRequest: Sendable {
    let file: URL
    let delimiter: CSVDelimiter
    let expectedHeader: [String?]?
    let database: String
    let table: DBObject
    let mode: CSVImportMode
    /// One entry in file order. A nil entry skips the corresponding CSV field.
    let mapping: [String?]
    let matchColumns: [String]

    var useTransaction = true

    var destinationColumns: [String] { mapping.compactMap { $0 } }

    func validate() throws {
        let columns = destinationColumns
        guard table.type == .table, !columns.isEmpty, columns.count == Set(columns).count else {
            throw AppError.importFailed("Choose an existing table and map at least one column. Each destination column can be used once.")
        }
        if mode == .update {
            let keys = Set(matchColumns)
            guard !keys.isEmpty, keys.isSubset(of: columns), columns.contains(where: { !keys.contains($0) }) else {
                throw AppError.importFailed("Select at least one matching column and one column to update.")
            }
        }
    }
}

struct CSVImportResult: Sendable, Equatable {
    let inputRows: Int
    let affectedRows: Int
    let unmatchedRows: Int
}

struct CSVPartialImportError: LocalizedError {
    let progress: CSVImportResult
    let recordNumber: Int
    var reason: any Error

    var errorDescription: String? {
        let summary = "Rows saved before stopping: \(progress.affectedRows.formatted())."
        if reason is CancellationError { return "CSV operation cancelled. \(summary)" }
        return "CSV operation stopped at record \(recordNumber.formatted()). \(summary) \(reason.localizedDescription)"
    }
}

/// Reads UTF-8 CSV one logical record at a time. Unquoted empty fields are
/// NULL, while quoted empty fields remain empty strings.
final class CSVRecordReader {
    private enum FieldState {
        case start, unquoted, quoted, afterQuote
    }

    private let file: FileHandle
    private let delimiter: UInt8
    private var buffer = Data()
    private var offset = 0
    private var skipLineFeed = false
    private(set) var recordNumber = 0

    init(url: URL, delimiter: CSVDelimiter) throws {
        file = try FileHandle(forReadingFrom: url)
        self.delimiter = delimiter.byte
        if try file.read(upToCount: 3) != Data([0xEF, 0xBB, 0xBF]) {
            try file.seek(toOffset: 0)
        }
    }

    deinit { try? file.close() }

    func nextRecord() throws -> [String?]? {
        var fields: [String?] = []
        var bytes: [UInt8] = []
        var state = FieldState.start
        var started = false

        func finishField() throws {
            if state == .start {
                fields.append(nil)
            } else {
                guard let value = String(bytes: bytes, encoding: .utf8), !bytes.contains(0) else {
                    throw malformed("Fields must be valid UTF-8 text.")
                }
                fields.append(value)
            }
            bytes.removeAll(keepingCapacity: true)
            state = .start
        }

        while let byte = try nextByte() {
            if skipLineFeed {
                skipLineFeed = false
                if byte == 10 { continue }
            }
            started = true
            if state == .quoted {
                if byte == 34 {
                    state = .afterQuote
                } else {
                    bytes.append(byte)
                }
            } else if state == .afterQuote, byte == 34 {
                bytes.append(byte)
                state = .quoted
            } else if byte == delimiter {
                try finishField()
            } else if byte == 10 || byte == 13 {
                try finishField()
                skipLineFeed = byte == 13
                recordNumber += 1
                return fields
            } else if state == .start, byte == 34 {
                state = .quoted
            } else {
                guard state != .afterQuote, byte != 34 else { throw malformed("Unexpected quote or characters after a closing quote.") }
                state = .unquoted
                bytes.append(byte)
            }
        }

        guard started else { return nil }
        guard state != .quoted else { throw malformed("A quoted field is missing its closing quote.") }
        try finishField()
        recordNumber += 1
        return fields
    }

    private func nextByte() throws -> UInt8? {
        if offset == buffer.count {
            try Task.checkCancellation()
            buffer = try file.read(upToCount: 64 * 1024) ?? Data()
            offset = 0
            if buffer.isEmpty { return nil }
        }
        defer { offset += 1 }
        return buffer[offset]
    }

    private func malformed(_ detail: String) -> AppError {
        AppError.importFailed("CSV record \(recordNumber + 1). \(detail)")
    }
}

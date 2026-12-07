import Foundation
import UniformTypeIdentifiers

/// File formats the result grid can be exported to.
enum ResultExportFormat: String, Sendable, CaseIterable, Identifiable {
    case csv
    case json

    var id: String { rawValue }

    var label: String {
        switch self {
        case .csv: return "CSV"
        case .json: return "JSON"
        }
    }

    var fileExtension: String { rawValue }

    var contentType: UTType {
        switch self {
        case .csv: return .commaSeparatedText
        case .json: return .json
        }
    }
}

/// Writes a result snapshot incrementally, publishing the file only after the last write succeeds.
enum ResultExporter {
    static func write(columns: [String], rows: [[CellValue]], format: ResultExportFormat, to url: URL) throws {
        let manager = FileManager.default
        let directory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: url, create: true)
        defer { try? manager.removeItem(at: directory) }
        let temporary = directory.appendingPathComponent("result")
        try Data().write(to: temporary)
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            try serialize(columns: columns, rows: rows, format: format) { try handle.write(contentsOf: $0) }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: url)
        }
    }

    private static func serialize(columns: [String], rows: [[CellValue]], format: ResultExportFormat,
                                  write: (Data) throws -> Void) throws {
        var buffer = Data()
        switch format {
        case .csv:
            buffer.append(contentsOf: columns.map(csvField).joined(separator: ",").utf8)
            buffer.append(0x0A)
            for row in rows {
                for (index, cell) in row.enumerated() {
                    if index > 0 { buffer.append(0x2C) }
                    if case let .text(value) = cell { buffer.append(contentsOf: csvField(value).utf8) }
                }
                buffer.append(0x0A)
                if buffer.count >= 65536 {
                    try write(buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
        case .json:
            let keys = dedupedKeys(columns)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            buffer.append(contentsOf: "[\n".utf8)
            for (index, row) in rows.enumerated() {
                if index > 0 { buffer.append(contentsOf: ",\n".utf8) }
                let object = JSONRow(pairs: Array(zip(keys, row)))
                buffer.append(try encoder.encode(object))
                if buffer.count >= 65536 {
                    try write(buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            buffer.append(contentsOf: "\n]".utf8)
        }
        if !buffer.isEmpty { try write(buffer) }
    }

    private static func csvField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return value
        }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func dedupedKeys(_ columns: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return columns.map { name in
            let count = (seen[name] ?? 0) + 1
            seen[name] = count
            return count == 1 ? name : "\(name)_\(count)"
        }
    }

    /// Encodes one row as a JSON object with per-row dynamic keys.
    private struct JSONRow: Encodable {
        let pairs: [(String, CellValue)]

        struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue _: Int) { nil }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Key.self)
            for (name, cell) in pairs {
                let key = Key(stringValue: name)
                switch cell {
                case .null: try container.encodeNil(forKey: key)
                case let .text(value): try container.encode(value, forKey: key)
                }
            }
        }
    }
}

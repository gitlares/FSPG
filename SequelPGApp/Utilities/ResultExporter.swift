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
    static func write(columns: [String], rows: some Sequence<[CellValue]>, format: ResultExportFormat, to url: URL) throws {
        let writer = try Writer(format: format, to: url)
        writer.setColumns(columns)
        for row in rows { try writer.append(row) }
        try writer.finish()
    }

    /// One producer writes rows in order. The destination is replaced only
    /// after the entire stream has been received and the file has closed.
    final class Writer {
        private let format: ResultExportFormat
        private let destination: URL
        private let directory: URL
        private let temporary: URL
        private let handle: FileHandle
        private let encoder = JSONEncoder()
        private var buffer = Data()
        private var keys: [String] = []
        private(set) var rowCount = 0

        init(format: ResultExportFormat, to destination: URL) throws {
            self.format = format
            self.destination = destination
            let manager = FileManager.default
            let directory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                            appropriateFor: destination, create: true)
            let temporary = directory.appendingPathComponent("result")
            do {
                try Data().write(to: temporary)
                handle = try FileHandle(forWritingTo: temporary)
            } catch {
                try? manager.removeItem(at: directory)
                throw error
            }
            self.directory = directory
            self.temporary = temporary
            if format == .json {
                encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
                buffer.append(contentsOf: "[\n".utf8)
            }
        }

        deinit {
            try? handle.close()
            try? FileManager.default.removeItem(at: directory)
        }

        func setColumns(_ columns: [String]) {
            switch format {
            case .csv:
                buffer.append(contentsOf: columns.map(ResultExporter.csvField).joined(separator: ",").utf8)
                buffer.append(0x0A)
            case .json:
                keys = ResultExporter.dedupedKeys(columns)
            }
        }

        func append(_ row: [CellValue]) throws {
            switch format {
            case .csv:
                for (index, cell) in row.enumerated() {
                    if index > 0 { buffer.append(0x2C) }
                    if case let .text(value) = cell {
                        buffer.append(contentsOf: ResultExporter.csvField(value).utf8)
                    }
                }
                buffer.append(0x0A)
            case .json:
                if rowCount > 0 { buffer.append(contentsOf: ",\n".utf8) }
                buffer.append(try encoder.encode(JSONRow(pairs: Array(zip(keys, row)))))
            }
            rowCount += 1
            if buffer.count >= 65536 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }

        func finish() throws {
            if format == .json { buffer.append(contentsOf: "\n]".utf8) }
            if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
            try handle.close()
            try Task.checkCancellation()

            let manager = FileManager.default
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try manager.moveItem(at: temporary, to: destination)
            }
        }
    }

    private static func csvField(_ value: String) -> String {
        guard value.isEmpty || value.utf8.contains(where: { $0 == 0x2C || $0 == 0x22 || $0 == 0x0A || $0 == 0x0D }) else {
            return value
        }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func dedupedKeys(_ columns: [String]) -> [String] {
        let originalNames = Set(columns)
        var nextSuffix: [String: Int] = [:]
        return columns.map { name in
            guard var suffix = nextSuffix[name] else {
                nextSuffix[name] = 2
                return name
            }
            while originalNames.contains("\(name)_\(suffix)") { suffix += 1 }
            nextSuffix[name] = suffix + 1
            return "\(name)_\(suffix)"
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

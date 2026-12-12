import Foundation

/// Approximate retained payload. Driver buffers and temporary conversions are separate.
struct ResultBudget {
    static let previewBytes = 32 * 1024 * 1024
    private(set) var remaining: Int

    init(bytes: Int = previewBytes) { remaining = bytes }

    mutating func accept(_ row: [CellValue]) -> Bool {
        var available = remaining - MemoryLayout<[CellValue]>.stride - row.count * MemoryLayout<CellValue>.stride
        guard available >= 0 else { return false }
        for case let .text(text) in row {
            available -= text.utf8.count
            if available < 0 { return false }
        }
        remaining = available
        return true
    }
}

/// One private anonymous file per result, created only when needed. Unlink
/// immediately so closing the final mapping (or quitting) releases the data.
final class ResultSpool {
    private let handle: FileHandle
    private var length = 0

    init() throws {
        var path = FileManager.default.temporaryDirectory.appendingPathComponent("fspg-XXXXXX").path.utf8CString
        let fd = path.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw AppError.queryFailed("Cannot create temporary storage for the result.") }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard path.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0 else {
            throw AppError.queryFailed("Cannot secure temporary result storage.")
        }
    }

    func write(_ text: String) throws -> Range<Int> {
        let start = length
        try text.utf8.withContiguousStorageIfAvailable { bytes in
            try writeBytes(UnsafeRawBufferPointer(bytes))
        } ?? Data(text.utf8).withUnsafeBytes { try writeBytes($0) }
        length += text.utf8.count
        return start..<length
    }

    private func writeBytes(_ bytes: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < bytes.count {
            let count = Darwin.write(handle.fileDescriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw AppError.queryFailed("Cannot write temporary results. Check available disk space.") }
            offset += count
        }
    }

    func snapshot() throws -> ResultPages {
        try ResultPages(handle: handle, length: length)
    }
}

/// Keep one sliding read window per result. Readers take a strong reference
/// while decoding so a concurrent scroll or export can safely evict it.
final class ResultPages: @unchecked Sendable {
    private let handle: FileHandle
    private let length: Int
    private let lock = NSLock()
    private var cached: (offset: Int, data: Data)?
    private let fallback: Data

    init(handle: FileHandle, length: Int) throws {
        self.handle = handle
        self.length = length
        // Reserve a read-only virtual mapping before publishing the result.
        // Only fault it in if a later window allocation fails, since grid
        // subscripts cannot throw or silently substitute a missing value.
        guard let mapping = Self.map(handle, offset: 0, count: length) else {
            throw AppError.queryFailed("Cannot map temporary results.")
        }
        fallback = mapping
    }

    private static func map(_ file: FileHandle, offset: Int, count: Int) -> Data? {
        guard count > 0 else { return Data() }
        guard let address = mmap(nil, count, PROT_READ, MAP_PRIVATE, file.fileDescriptor, off_t(offset)),
              address != MAP_FAILED else { return nil }
        return Data(bytesNoCopy: address, count: count, deallocator: .unmap)
    }

    func text(_ range: Range<Int>, full: Bool) -> String {
        if range.isEmpty { return "" }
        let size = full ? range.count : min(range.count, 10_004)
        let start = range.lowerBound
        let (offset, data): (Int, Data) = lock.withLock {
            if let cached, cached.offset <= start, start + size <= cached.offset + cached.data.count { return cached }
            let offset = start - start % Int(getpagesize())
            let count = min(length - offset, max(1_048_576, start - offset + size))
            guard let window = Self.map(handle, offset: offset, count: count) else { return (0, fallback) }
            if count <= 1_048_576 { cached = (offset, window) }
            return (offset, window)
        }
        let lo = start - offset
        var end = lo + (full ? size : min(size, 10_000))
        while end < lo + size && data[end] & 0xC0 == 0x80 { end += 1 }
        let text = String(decoding: data[lo..<end], as: UTF8.self)
        return end - lo < range.count ? text + "…" : text
    }
}

/// Indexes remain in memory. macOS pages in the backing bytes as the grid
/// scrolls. A sort changes only the order, never the underlying snapshot.
struct QueryRows: RandomAccessCollection, Sendable {
    typealias Index = Int
    typealias Element = [CellValue]
    typealias Locations = [Range<Int>?]
    private let memory: [[CellValue]]
    private let disk: [Locations]
    private let pages: ResultPages?
    private var order: [Int]?
    private var changes: [Int: [Int: CellValue]] = [:]
    let startIndex = 0
    var endIndex: Int { memory.count + disk.count }
    var usesDisk: Bool { !disk.isEmpty }

    init(_ rows: [[CellValue]], disk: [Locations] = [], pages: ResultPages? = nil) {
        memory = rows
        self.disk = disk
        self.pages = pages
    }

    private func index(_ row: Int) -> Int { order?[row] ?? row }

    func hasFullText(row: Int, column: Int) -> Bool {
        let i = index(row)
        guard i >= memory.count, changes[i]?[column] == nil,
              let range = disk[i - memory.count][column] else { return false }
        return range.count > 10_000
    }

    func cell(_ row: Int, _ column: Int, full: Bool = false) -> CellValue {
        let i = index(row)
        if let value = changes[i]?[column] { return value }
        if i < memory.count { return memory[i][column] }
        guard let range = disk[i - memory.count][column] else { return .null }
        return .text(pages!.text(range, full: full))
    }

    subscript(position: Int) -> [CellValue] {
        let i = index(position)
        if i < memory.count && changes[i] == nil { return memory[i] }
        let count = i < memory.count ? memory[i].count : disk[i - memory.count].count
        return (0..<count).map { cell(position, $0) }
    }

    mutating func replace(row: Int, column: Int, value: CellValue) {
        let i = index(row)
        changes[i, default: [:]][column] = value
    }

    func ordered(by indices: [Int]) -> Self {
        var copy = self
        copy.order = indices.map(index)
        return copy
    }
}

struct QueryRowBuilder {
    private var memory: [[CellValue]] = []
    private var disk: [QueryRows.Locations] = []
    private var file: ResultSpool?
    private var budget: ResultBudget
    var count: Int { memory.count + disk.count }

    init(bytes: Int = ResultBudget.previewBytes) { budget = ResultBudget(bytes: bytes) }

    mutating func append(_ row: [CellValue], preview: Bool) throws {
        // EXPLAIN requires intact JSON. Long values in interactive results
        // are spooled from the original query, never fetched by re-running SQL.
        if !preview || (file == nil && !row.contains(where: { !$0.isNull && $0.displayString.utf8.count > 10_000 }) && budget.accept(row)) {
            memory.append(row)
            return
        }
        let spool = try file ?? ResultSpool()
        file = spool
        disk.append(try row.map { $0.isNull ? nil : try spool.write($0.displayString) })
    }

    func finish() throws -> QueryRows {
        QueryRows(memory, disk: disk, pages: try file?.snapshot())
    }
}

/// Result of a SQL query execution.
///
/// `revision` is a stable identity that's regenerated on each new result and
/// on each `replacingCell` mutation. UI code (AppKit-backed table grids,
/// caches, diffing) uses it as a cheap "have I already drawn this?" check —
/// without it, distinguishing "same result re-shown" from "same shape but
/// edited" would require hashing every cell. Existing call sites that use
/// the memberwise-style init don't need to pass `revision`; it defaults to a
/// fresh UUID on each construction.
struct QueryResult: Sendable {
    let columns: [String]
    let rows: QueryRows
    let executionTime: TimeInterval
    let rowsAffected: Int?
    let isTruncated: Bool
    let revision: UUID

    init(
        columns: [String],
        rows: [[CellValue]],
        executionTime: TimeInterval,
        rowsAffected: Int?,
        isTruncated: Bool,
        revision: UUID = UUID()
    ) {
        self.init(columns: columns, snapshot: QueryRows(rows), executionTime: executionTime,
                  rowsAffected: rowsAffected, isTruncated: isTruncated, revision: revision)
    }

    init(columns: [String], snapshot: QueryRows, executionTime: TimeInterval,
         rowsAffected: Int?, isTruncated: Bool, revision: UUID = UUID()) {
        self.columns = columns
        self.rows = snapshot
        self.executionTime = executionTime
        self.rowsAffected = rowsAffected
        self.isTruncated = isTruncated
        self.revision = revision
    }

    var rowCount: Int { rows.count }
    var columnCount: Int { columns.count }

    /// Up to 12 object tabs can be open. Bound each inactive page to roughly
    /// 2 MiB of cell storage, stopping the scan as soon as it exceeds budget.
    var fitsInactiveTabCache: Bool {
        guard !rows.usesDisk else { return false }
        var budget = ResultBudget(bytes: 2 * 1024 * 1024)
        return rows.allSatisfy { budget.accept($0) }
    }

    /// Returns a copy with the cell at the given position replaced. The result
    /// gets a fresh `revision` so downstream observers (the AppKit grid) can
    /// tell this apart from the pre-edit value without diffing every row.
    func replacingCell(row: Int, column: Int, with value: CellValue) -> QueryResult {
        var newRows = rows
        newRows.replace(row: row, column: column, value: value)
        return QueryResult(
            columns: columns,
            snapshot: newRows,
            executionTime: executionTime,
            rowsAffected: rowsAffected,
            isTruncated: isTruncated
        )
    }
}

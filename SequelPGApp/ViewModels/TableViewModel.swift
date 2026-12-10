import Foundation

/// Adopted by every view model that surfaces a per-row delete confirmation prompt.
/// The shared property keeps both content-tab and query-tab views using the same
/// binding shape: setting an `Int?` opens the confirmation alert; nil dismisses it.
@MainActor
protocol RowDeleteConfirming: AnyObject {
    var deleteConfirmationRowIndex: Int? { get set }
}

/// A single filter condition for the content tab.
struct ContentFilter: Identifiable {
    let id = UUID()
    var column: String = ""    // empty = "Any Column"
    var op: FilterOperator = .contains
    var value: String = ""

    var upperValue: String = ""
    var usesExactValue = false

    var hasOperand: Bool {
        op == .isNull || op == .isNotNull || usesExactValue
            || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasIncompleteOperands: Bool {
        if op == .between {
            return [value, upperValue].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        if op == .inList || op == .notInOrNull {
            return value.components(separatedBy: ",").contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return false
    }

    mutating func clear() {
        column = ""
        op = .contains
        value = ""
        upperValue = ""
        usesExactValue = false
    }
}

/// Filter comparison operators.
enum FilterOperator: String, CaseIterable {
    case equals = "="
    case notEquals = "≠"
    case greaterThan = ">"
    case lessThan = "<"
    case greaterOrEqual = "≥"
    case lessOrEqual = "≤"
    case inList = "IN"
    case notInOrNull = "NOT IN … OR NULL"
    case like = "LIKE"
    case ilike = "ILIKE"
    case between = "BETWEEN"
    case isNull = "IS NULL"
    case isNotNull = "IS NOT NULL"
    case contains = "contains"
    case startsWith = "starts with"
    case endsWith = "ends with"

    /// Whether this operator needs a value text field.
    var needsValue: Bool {
        switch self {
        case .isNull, .isNotNull: return false
        default: return true
        }
    }
}

/// Manages structure and content tab state for a selected table/view.
@MainActor
@Observable final class TableViewModel {
    private(set) var columnsRevision = UUID()
    var columns: [ColumnInfo] = [] { didSet { columnsRevision = UUID() } }
    var contentResult: QueryResult?
    var isLoadingContent = false
    var currentPage = 0
    var contentPageLimitReached = false
    var pageSize = 50
    var approximateRowCount: Int64? = 0
    var selectedObjectName: String?
    var selectedObjectColumnCount = 0
    var selectedRowIndex: Int?
    var selectedRowData: [(column: String, value: CellValue)]?
    var sortColumn: String?
    var sortAscending: Bool = true
    var isInsertingRow = false
    var newRowValues: [String: String] = [:]

    // Per-table metadata populated alongside columns on object selection.
    private(set) var indexesRevision = UUID()
    var indexes: [IndexInfo] = [] { didSet { indexesRevision = UUID() } }
    var constraints: [ConstraintInfo] = []
    var triggers: [TriggerInfo] = []
    var partitions: [DBObject] = []

    // Filter state
    var filterFocusRequest = 0
    var filters: [ContentFilter] = [ContentFilter()]
    var activeFilterSQL: String?

    var totalPages: Int {
        guard pageSize > 0 else { return 0 }
        if contentPageLimitReached { return currentPage + 1 }
        guard let approximateRowCount else {
            return currentPage + (contentResult?.rowCount == pageSize ? 2 : 1)
        }
        return max(currentPage + 1, Int(ceil(Double(approximateRowCount) / Double(pageSize))))
    }

    var rowCountLabel: String {
        approximateRowCount.map { "≈ \($0.formatted()) rows" } ?? "— rows"
    }

    var pageSizeOptions: [Int] { [50, 100, 200] }

    /// Whether any column is a primary key (cached on setColumns).
    private(set) var hasPrimaryKey = false

    func setColumns(_ cols: [ColumnInfo]) {
        columns = cols
        hasPrimaryKey = cols.contains { $0.isPrimaryKey }
    }

    /// First FK constraint whose source columns include `columnName`. Composite
    /// FKs are reported on every member column so an affordance can be rendered
    /// on each one; the caller reads referenced values out of the row by name.
    func foreignKey(forColumn columnName: String) -> ConstraintInfo? {
        constraints.first { $0.kind == .foreignKey && $0.columns.contains(columnName) }
    }

    func setContentResult(_ result: QueryResult) {
        contentResult = result
    }

    /// Resets every field back to its default. Written as a transactional
    /// reset so observers (SwiftUI views) redraw at most once per call even
    /// though @Observable coalesces most mutations on the same run loop.
    func clear() {
        let defaults = TableViewModel.defaults
        columns = defaults.columns
        contentResult = defaults.contentResult
        isLoadingContent = defaults.isLoadingContent
        currentPage = defaults.currentPage
        contentPageLimitReached = false
        approximateRowCount = defaults.approximateRowCount
        selectedObjectName = defaults.selectedObjectName
        selectedObjectColumnCount = defaults.selectedObjectColumnCount
        selectedRowIndex = defaults.selectedRowIndex
        selectedRowData = defaults.selectedRowData
        sortColumn = defaults.sortColumn
        sortAscending = defaults.sortAscending
        isInsertingRow = defaults.isInsertingRow
        newRowValues = defaults.newRowValues
        filters = [ContentFilter()]
        activeFilterSQL = defaults.activeFilterSQL
        indexes = []
        constraints = []
        triggers = []
        partitions = []
        hasPrimaryKey = false
    }

    /// Canonical "empty" defaults. Centralizing them keeps `clear()` and the
    /// stored-property defaults from drifting apart.
    private struct Defaults {
        let columns: [ColumnInfo] = []
        let contentResult: QueryResult? = nil
        let isLoadingContent = false
        let currentPage = 0
        let approximateRowCount: Int64 = 0
        let selectedObjectName: String? = nil
        let selectedObjectColumnCount = 0
        let selectedRowIndex: Int? = nil
        let selectedRowData: [(column: String, value: CellValue)]? = nil
        let sortColumn: String? = nil
        let sortAscending = true
        let isInsertingRow = false
        let newRowValues: [String: String] = [:]
        let activeFilterSQL: String? = nil
    }

    private static let defaults = Defaults()
}

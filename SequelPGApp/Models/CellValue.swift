import Foundation

/// Represents a single cell value from a query result.
enum CellValue: Sendable, Equatable {
    case null
    case text(String)

    var displayString: String {
        switch self {
        case .null:
            return "NULL"
        case let .text(value):
            return value
        }
    }

    /// Values rendered as grid previews cannot be copied into executable SQL.
    var isCompleteForSQL: Bool {
        guard case let .text(text) = self else { return true }
        return text != "<binary>" && !(text.utf8.count > 10_000 && text.last == "…")
    }

    var isNull: Bool {
        switch self {
        case .null: return true
        case .text: return false
        }
    }
}

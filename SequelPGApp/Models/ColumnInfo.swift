import Foundation

/// PostgreSQL column metadata used by Structure and data editing.
struct ColumnInfo: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let ordinalPosition: Int
    let dataType: String
    let formattedDataType: String
    let isNullable: Bool
    let columnDefault: String?
    let characterMaximumLength: Int?
    let isPrimaryKey: Bool
    let udtName: String?
    let numericPrecision: Int?
    let numericScale: Int?
    let isIdentity: Bool
    let identityGeneration: String?

    /// Show the content of a plain string literal with a redundant type cast.
    /// Keep the catalog expression for editing and for defaults that need evaluation.
    var displayedDefault: String? {
        guard let columnDefault else { return nil }
        guard let literal = columnDefault.wholeMatch(of: Self.stringDefaultPattern) else { return columnDefault }
        if let cast = literal.output.2, cast != dataType, cast != formattedDataType {
            return columnDefault
        }
        let value = literal.output.1.replacingOccurrences(of: "''", with: "'")
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "'\(literal.output.1)'" : value
    }

    private static let stringDefaultPattern = #/'((?:[^'\\]|'')*)'(?:\s*::\s*(.+))?/#

    init(
        name: String,
        ordinalPosition: Int,
        dataType: String,
        isNullable: Bool,
        columnDefault: String?,
        characterMaximumLength: Int?,
        isPrimaryKey: Bool = false,
        udtName: String? = nil,
        numericPrecision: Int? = nil,
        numericScale: Int? = nil,
        isIdentity: Bool = false,
        identityGeneration: String? = nil,
        formattedDataType: String? = nil
    ) {
        self.id = "\(ordinalPosition)_\(name)"
        self.name = name
        self.ordinalPosition = ordinalPosition
        self.dataType = dataType
        self.formattedDataType = formattedDataType ?? dataType
        self.isNullable = isNullable
        self.columnDefault = columnDefault
        self.characterMaximumLength = characterMaximumLength
        self.isPrimaryKey = isPrimaryKey
        self.udtName = udtName
        self.numericPrecision = numericPrecision
        self.numericScale = numericScale
        self.isIdentity = isIdentity
        self.identityGeneration = identityGeneration
    }
}

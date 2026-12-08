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
    let isGenerated: Bool

    var hasAutomaticID: Bool {
        isIdentity || (columnDefault?.hasPrefix("nextval(") == true)
    }

    /// Show the content of a plain string literal with a redundant type cast.
    /// Keep the catalog expression for editing and for defaults that need evaluation.
    var displayedDefault: String? {
        guard let columnDefault else { return nil }
        guard let literal = columnDefault.wholeMatch(of: Self.stringDefaultPattern) else { return columnDefault }
        if let cast = literal.output.2 {
            // ALTER TYPE can leave a text literal as the default of a varchar
            // column. A length-qualified cast, by contrast, can truncate it.
            let sameType = cast == dataType || cast == formattedDataType
            let compatibleText = Self.textTypes.contains(String(cast)) && Self.textTypes.contains(dataType)
            guard !cast.contains("("), sameType || compatibleText else { return columnDefault }
        }
        let value = literal.output.1.replacingOccurrences(of: "''", with: "'")
        let needsQuotes = value.trimmingCharacters(in: .whitespacesAndNewlines) != value
            || value.isEmpty || value == "—" || value.uppercased() == "NULL"
        return needsQuotes ? "'\(literal.output.1)'" : value
    }

    private static let textTypes: Set<String> = ["text", "varchar", "character varying"]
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
        formattedDataType: String? = nil,
        isGenerated: Bool = false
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
        self.isGenerated = isGenerated
    }
}

/// Type modifiers exposed by the Structure picker. Keep unrecognized type
/// expressions intact so domains, arrays and extension types still round-trip.
struct ColumnTypeDraft: Equatable {
    var base: String
    var parameter = ""
    var scale = ""

    enum Modifier { case length, numeric, fractionalSeconds }

    var modifier: Modifier? {
        switch base.lowercased() {
        case "char", "character", "varchar", "character varying": .length
        case "numeric", "decimal": .numeric
        case "time", "timetz", "timestamp", "timestamptz", "interval",
             "time with time zone", "time without time zone",
             "timestamp with time zone", "timestamp without time zone": .fractionalSeconds
        default: nil
        }
    }

    init(_ sql: String) {
        base = sql
        guard let match = sql.wholeMatch(of: /^([a-z ]+)\(\s*(\d+)\s*(?:,\s*(-?\d+)\s*)?\)( with time zone| without time zone)?$/) else { return }
        base = String(match.1) + (match.4.map(String.init) ?? "")
        guard modifier != nil else { base = sql; return }
        parameter = String(match.2)
        scale = match.3.map(String.init) ?? ""
    }

    var parameterHint: String? {
        switch modifier {
        case .length: "Length: 1–10,485,760 characters"
        case .numeric: "Precision: 1–1,000; optional scale: −1,000–1,000 (PostgreSQL 15+)"
        case .fractionalSeconds: "Fractional precision: 0–6"
        case nil: nil
        }
    }

    func replacingParameters(with text: String) -> String? {
        guard modifier != nil else { return nil }
        let parts = text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 1 || (modifier == .numeric && parts.count == 2 && !parts[1].isEmpty) else { return nil }
        var changed = self
        changed.parameter = parts[0]
        changed.scale = parts.count == 2 ? parts[1] : ""
        return changed.sql
    }

    var displayType: String { base == "character varying" ? "varchar" : base }

    var displayParameter: String {
        scale.isEmpty ? parameter : parameter + ", " + scale
    }

    var sql: String? {
        guard let modifier else { return base }
        if parameter.isEmpty { return scale.isEmpty ? base : nil }
        guard let value = Int(parameter) else { return nil }
        switch modifier {
        case .length:
            guard (1...10_485_760).contains(value), scale.isEmpty else { return nil }
        case .numeric:
            guard (1...1000).contains(value) else { return nil }
            if !scale.isEmpty {
                guard let digits = Int(scale), (-1000...1000).contains(digits) else { return nil }
                return "\(base)(\(value),\(digits))"
            }
        case .fractionalSeconds:
            guard (0...6).contains(value), scale.isEmpty else { return nil }
            if let suffix = base.firstIndex(of: " ") {
                return "\(base[..<suffix])(\(value))\(base[suffix...])"
            }
        }
        return "\(base)(\(value))"
    }
}

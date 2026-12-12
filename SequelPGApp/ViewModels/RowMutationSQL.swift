enum RowMutationSQL {
    static func buildDeleteSQL(
        schema: String,
        table: String,
        originalRow: [CellValue],
        resultColumns: [String],
        pkColumnNames: [String]
    ) -> String? {
        guard let predicate = keyPredicate(
            originalRow: originalRow, resultColumns: resultColumns, pkColumnNames: pkColumnNames
        ) else { return nil }
        return "DELETE FROM \(quoteIdent(schema)).\(quoteIdent(table)) WHERE \(predicate)"
    }

    static func keyPredicate(
        originalRow: [CellValue], resultColumns: [String], pkColumnNames: [String]
    ) -> String? {
        guard !pkColumnNames.isEmpty else { return nil }
        var conditions: [String] = []
        for name in pkColumnNames {
            guard let index = resultColumns.firstIndex(of: name), originalRow.indices.contains(index),
                  originalRow[index].isCompleteForSQL else { return nil }
            let value = originalRow[index]
            let field = quoteIdent(name)
            conditions.append(value.isNull ? "\(field) IS NULL" : "\(field) = \(quoteLiteral(value))")
        }
        return conditions.joined(separator: " AND ")
    }

    static func buildUpdateSQL(
        schema: String,
        table: String,
        columnName: String,
        newValue: CellValue,
        originalRow: [CellValue],
        resultColumns: [String],
        pkColumnNames: [String],
        columnInfo: [ColumnInfo] = []
    ) -> String? {
        let targetType = columnInfo.first { $0.name == columnName }?.dataType
        let setClause: String
        if let dataType = targetType {
            setClause = "\(quoteIdent(columnName)) = \(quoteLiteralTyped(newValue, dataType: dataType))"
        } else {
            setClause = "\(quoteIdent(columnName)) = \(quoteLiteral(newValue))"
        }

        guard let whereClause = keyPredicate(
            originalRow: originalRow, resultColumns: resultColumns, pkColumnNames: pkColumnNames
        ) else { return nil }
        return "UPDATE \(quoteIdent(schema)).\(quoteIdent(table)) SET \(setClause) WHERE \(whereClause)"
    }
}

import AppKit
import SwiftUI

/// SQL editor on top, results below. The toolbar holds the run/explain actions
/// (also in the Query menu with their shortcuts); the results pane switches
/// between the data grid, the message transcript, and the EXPLAIN visualizer.
struct QueryTabView: View {
    @Environment(AppViewModel.self) var appVM
    @Environment(QueryViewModel.self) var queryVM
    @Environment(NavigatorViewModel.self) var navigatorVM
    @Environment(TableViewModel.self) var tableVM
    @Environment(EditorPreference.self) var editorPreference

    var body: some View {
        // NSSplitView (behind VSplitView) treats each pane's intrinsic width as
        // a compression floor. Pinning a modest idealWidth keeps the pane's
        // intrinsic width small, so the sidebar and inspector aren't squeezed
        // when the editor toolbar or an empty-state view would rather be wide.
        VSplitView {
            editorArea
                .frame(minWidth: 0, idealWidth: 480, maxWidth: .infinity, minHeight: 120)

            resultsArea
                .frame(minWidth: 0, idealWidth: 480, maxWidth: .infinity, minHeight: 120)
        }
        .alert(
            "Delete Row?",
            isPresented: Binding<Bool>(
                get: { queryVM.deleteConfirmationRowIndex != nil },
                set: { if !$0 { queryVM.deleteConfirmationRowIndex = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) {
                queryVM.deleteConfirmationRowIndex = nil
            }
            Button("Delete", role: .destructive) {
                if let idx = queryVM.deleteConfirmationRowIndex {
                    queryVM.deleteConfirmationRowIndex = nil
                    Task { await appVM.deleteQueryRow(rowIndex: idx) }
                }
            }
        } message: {
            Text("This row will be permanently deleted from the database.")
        }
        .alert(
            "Foreign Key Conflict",
            isPresented: Binding<Bool>(
                get: { appVM.cascadeDeleteContext?.source == .query },
                set: { if !$0 { appVM.cascadeDeleteContext = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) {
                appVM.cascadeDeleteContext = nil
            }
            Button("Delete All", role: .destructive) {
                Task { await appVM.executeCascadeDelete() }
            }
        } message: {
            Text(appVM.cascadeDeleteContext?.errorMessage
                ?? "This row is referenced by other tables. Delete all referencing rows too?")
        }
    }

    // MARK: - Editor

    private var queryIsEmpty: Bool {
        queryVM.queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var editorArea: some View {
        @Bindable var queryVM = queryVM
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if queryVM.isExecuting {
                    Button {
                        appVM.cancelRunningQuery()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .frame(minWidth: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Cancel the running statement (⌘.)")
                    .accessibilityIdentifier(A11yID.Query.stop)
                } else {
                    Button {
                        appVM.runQueryAction(queryVM.queryText)
                    } label: {
                        Label("Run", systemImage: "play.fill")
                            .frame(minWidth: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(queryIsEmpty)
                    .help("Run the query (⌘↩)")
                    .accessibilityIdentifier(A11yID.Query.run)
                }

                Button {
                    appVM.runExplainAction(queryVM.queryText, analyze: false)
                } label: {
                    Label("Explain", systemImage: "list.bullet.indent")
                }
                .disabled(queryVM.isExecuting || queryIsEmpty)
                .help("Show the planner's predicted plan without running the query (⌥⌘E)")
                .accessibilityIdentifier(A11yID.Query.explain)

                Button {
                    appVM.runExplainAction(queryVM.queryText, analyze: true)
                } label: {
                    Label("Analyze", systemImage: "stopwatch")
                }
                .disabled(queryVM.isExecuting || queryIsEmpty)
                .help("Run the query and report what actually happened (⌥⇧⌘E)")
                .accessibilityIdentifier(A11yID.Query.analyze)

                Divider().frame(height: 14)

                Button {
                    queryVM.beautify()
                } label: {
                    Label("Beautify", systemImage: "wand.and.stars")
                }
                .disabled(queryIsEmpty)
                .help("Reformat the SQL (⇧⌘F)")

                Button {
                    appVM.clearQuery()
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .disabled(queryIsEmpty && queryVM.result == nil && queryVM.plan == nil)
                .help("Clear the editor and results (⌘K)")
                .accessibilityIdentifier(A11yID.Query.clear)

                Spacer(minLength: 8)

                if queryVM.isExecuting {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.bar)

            Divider()

            SQLEditorView(
                text: $queryVM.queryText,
                completionMetadata: SQLCompletionProvider.Metadata(
                    schemas: navigatorVM.schemas(for: navigatorVM.connectedDatabase),
                    tables: navigatorVM.allLoadedTables,
                    columns: tableVM.columns
                ),
                autocompleteWhileTyping: editorPreference.autocompleteWhileTyping,
                font: editorPreference.editorFont
            )
        }
    }

    private func exportQuery(_ format: ResultExportFormat) {
        let sql = queryVM.queryText
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "query-result.\(format.fileExtension)"
        guard let url = FilePanels.chooseSaveURL(panel) else { return }
        appVM.runQueryExportAction(sql, format: format, to: url)
    }

    // MARK: - Results

    private var resultsArea: some View {
        @Bindable var queryVM = queryVM
        @Bindable var tableVM = tableVM
        return VStack(spacing: 0) {
            HStack {
                Picker("Results", selection: $queryVM.activeResultsTab) {
                    Text("Results").tag(ResultsTabKind.results)
                    Text("Messages").tag(ResultsTabKind.messages)
                    Text("Explain").tag(ResultsTabKind.explain)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier(A11yID.Query.resultsTabs)
                Spacer()
                Menu {
                    ForEach(ResultExportFormat.allCases) { format in
                        Button("Run & Export All as \(format.label)…") { exportQuery(format) }
                    }
                } label: {
                    Label("Run & Export All", systemImage: "square.and.arrow.up")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(queryIsEmpty || queryVM.isExecuting)
                .help("Run the current SQL as a single read-only statement and export every row")
            }
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.bar)

            Divider()

            if let message = queryVM.exportMessage {
                InlineBanner(kind: .info, message: message) {
                    queryVM.exportMessage = nil
                }
            }

            if let error = queryVM.errorMessage, queryVM.activeResultsTab != .messages {
                InlineBanner(kind: .error, message: error) {
                    queryVM.errorMessage = nil
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(A11yID.Query.errorBanner)
            }

            switch queryVM.activeResultsTab {
            case .messages:
                QueryMessagesView(
                    result: queryVM.result,
                    plan: queryVM.plan,
                    errorMessage: queryVM.errorMessage,
                    isExecuting: queryVM.isExecuting
                )
            case .explain:
                if queryVM.isExecuting, queryVM.plan == nil {
                    runningState
                } else if let plan = queryVM.plan {
                    QueryPlanView(plan: plan)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier(A11yID.Query.planView)
                } else {
                    QueryPlanEmptyView()
                }
            case .results:
                if queryVM.isExecuting, queryVM.sortedResult == nil {
                    runningState
                } else if let result = queryVM.sortedResult {
                    if result.columns.isEmpty {
                        ContentUnavailableView {
                            Label("Command Completed", systemImage: "checkmark.circle")
                        } description: {
                            Text(commandSummary(result))
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(A11yID.Query.commandCompleted)
                    } else {
                        VStack(spacing: 0) {
                            ResultsGridView(
                                result: result,
                                columns: queryVM.editableColumns,
                                isEditable: queryVM.editableTableContext != nil,
                                onRowSelected: { rowIdx in
                                    appVM.navigatorVM.inspectedContainer = nil
                                    appVM.selectRow(index: rowIdx, columns: result.columns, values: result.rows[rowIdx])
                                },
                                onCellEdited: { row, col, text in
                                    Task { await appVM.updateQueryCell(rowIndex: row, columnIndex: col, newText: text) }
                                },
                                sortColumn: queryVM.sortColumn,
                                sortAscending: queryVM.sortAscending,
                                onColumnHeaderTapped: { column in
                                    appVM.toggleQuerySort(column: column)
                                },
                                onDeleteRow: appVM.canDeleteQueryRow ? { rowIdx in
                                    queryVM.deleteConfirmationRowIndex = rowIdx
                                } : nil,
                                selectedRowIndex: $tableVM.selectedRowIndex,
                                gridIdentifier: A11yID.Query.grid
                            )

                            BottomBar {
                                Text("\(result.rowCount) row\(result.rowCount == 1 ? "" : "s")")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .accessibilityIdentifier(A11yID.Query.rowCount)
                                if result.isTruncated {
                                    Label("Showing the first \(AppViewModel.maxQueryRows.formatted()) rows", systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(.orange)
                                        .accessibilityIdentifier(A11yID.Query.truncated)
                                }
                                if queryVM.editableTableContext != nil {
                                    Text("Editable — double-click a cell")
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                ResultExportButton(result: result, defaultFileName: "query-result", label: "Export Preview")
                                Text("\(Int(result.executionTime * 1000)) ms")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                } else {
                    ContentUnavailableView {
                        Label("No Results", systemImage: "play.circle")
                    } description: {
                        Text("Run a query (⌘↩) to see its rows here. Explain and Analyze show the plan in the Explain tab.")
                    }
                }
            }
        }
        .background(Theme.bg)
    }

    private func commandSummary(_ result: QueryResult) -> String {
        var parts: [String] = []
        if let affected = result.rowsAffected {
            parts.append("\(affected) row\(affected == 1 ? "" : "s") affected")
        }
        parts.append("\(Int(result.executionTime * 1000)) ms")
        return parts.joined(separator: " · ")
    }

    /// Shown while a statement is executing and there's nothing prior to display.
    private var runningState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text("Running query…")
                .font(.headline)
            Text("Executing against \(appVM.connectedProfileName ?? "the database"). Press ⌘. to stop.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Transcript of the last execution: status, row counts, timing, and the
/// full error text (unclipped, selectable).
private struct QueryMessagesView: View {
    let result: QueryResult?
    let plan: QueryPlan?
    let errorMessage: String?
    let isExecuting: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if isExecuting {
                    Label("Executing…", systemImage: "hourglass")
                }
                if let errorMessage {
                    Label {
                        Text(errorMessage)
                            .textSelection(.enabled)
                    } icon: {
                        Image(systemName: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                    }
                }
                if let result {
                    if result.columns.isEmpty {
                        Label {
                            Text(commandLine(result))
                        } icon: {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    } else {
                        Label {
                            Text(selectLine(result))
                        } icon: {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }
                }
                if let plan {
                    Label {
                        Text(planLine(plan))
                    } icon: {
                        Image(systemName: "list.bullet.indent")
                            .foregroundStyle(.secondary)
                    }
                }
                if !isExecuting, errorMessage == nil, result == nil, plan == nil {
                    Text("No messages yet. Run a query to see its status here.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(.callout, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }

    private func commandLine(_ result: QueryResult) -> String {
        var line = "Command completed"
        if let affected = result.rowsAffected {
            line += " — \(affected) row\(affected == 1 ? "" : "s") affected"
        }
        return line + " in \(Int(result.executionTime * 1000)) ms."
    }

    private func selectLine(_ result: QueryResult) -> String {
        var line = "Returned \(result.rowCount) row\(result.rowCount == 1 ? "" : "s")"
        if result.isTruncated {
            line += " (capped at \(AppViewModel.maxQueryRows))"
        }
        return line + " in \(Int(result.executionTime * 1000)) ms."
    }

    private func planLine(_ plan: QueryPlan) -> String {
        if plan.didAnalyze, let exec = plan.executionTime {
            return "EXPLAIN ANALYZE completed — execution \(Int(exec)) ms."
        }
        return plan.didAnalyze ? "EXPLAIN ANALYZE completed." : "EXPLAIN completed (plan only, query not executed)."
    }
}

/// Per-column metadata derived once when a `ResultsGridView` is constructed.
/// Caching here means `cellView` doesn't redo the `String.lowercased()` /
/// type-class lookups for every visible row × column on every reload.
private struct GridColumnMeta {
    let id: Int
    let name: String
    let info: ColumnInfo?
    let headerTitle: String
    let editorKind: FieldEditorKindResolved
    let renderKind: CellRenderKind
    let foreignKey: ConstraintInfo?
}

/// `FieldEditorKind` derives from a cell's value (specifically the long-text
/// branch which inspects character count). For pre-computed column metadata
/// we resolve everything *except* the value-dependent fallback; cells then
/// pick the final kind by checking their own length on the long-text edge.
private enum FieldEditorKindResolved {
    case json
    case array
    case boolean
    /// Plain text: may degrade to `.longText` per cell on the cell's own
    /// length / multi-line content.
    case plainOrLong

    func resolved(forValue value: String) -> FieldEditorKind {
        switch self {
        case .json: return .json
        case .array: return .array
        case .boolean: return .boolean
        case .plainOrLong:
            return value.utf16.count > FieldEditorKind.longTextThreshold || value.contains("\n")
                ? .longText
                : .plain
        }
    }

    init(udtName: String?, dataType: String) {
        if let udt = udtName?.lowercased(), udt.hasPrefix("_") {
            self = .array
            return
        }
        let normalized = dataType.lowercased().trimmingCharacters(in: .whitespaces)
        if normalized == "json" || normalized == "jsonb" {
            self = .json
        } else if normalized == "boolean" || normalized == "bool" {
            self = .boolean
        } else if normalized.hasSuffix("[]") || normalized == "array" || normalized.hasPrefix("_") {
            self = .array
        } else {
            self = .plainOrLong
        }
    }
}

enum GridClipboard {
    static func tabSeparated(_ rows: [[CellValue]], header: [String] = []) -> String {
        func field(_ value: String) -> String {
            if value.contains(where: { $0 == "\t" || $0 == "\"" || $0.isNewline }) {
                return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return value
        }
        let records = rows.map { $0.map { field($0.isNull ? "" : $0.displayString) }.joined(separator: "\t") }
        return ((header.isEmpty ? [] : [header.map(field).joined(separator: "\t")]) + records).joined(separator: "\n")
    }

    static func prepareInsert(
        rows: [[CellValue]], columnNames: [String], metadata: [ColumnInfo], table: DBObject,
        omitAutomaticKeys: Bool = false
    ) -> (() -> String)? {
        let byName = Dictionary(uniqueKeysWithValues: metadata.map { ($0.name, $0) })
        let mapped = columnNames.compactMap { byName[$0] }
        guard !rows.isEmpty, mapped.count == columnNames.count,
              rows.allSatisfy({ $0.count == mapped.count }) else { return nil }

        let included = mapped.indices.filter { !mapped[$0].isGenerated && (!omitAutomaticKeys || !mapped[$0].hasAutomaticID) }
        let relation = "\(quoteIdent(table.schema)).\(quoteIdent(table.name))"
        guard !included.isEmpty else {
            return { rows.map { _ in "INSERT INTO \(relation) DEFAULT VALUES;" }.joined(separator: "\n") }
        }
        guard rows.allSatisfy({ row in included.allSatisfy { row[$0].isCompleteForSQL } }) else { return nil }
        let names = included.map { quoteIdent(mapped[$0].name) }.joined(separator: ", ")
        let override = included.contains { mapped[$0].identityGeneration == "ALWAYS" } ? " OVERRIDING SYSTEM VALUE" : ""
        return {
            let values = rows.map { row in
                "(" + included.map { quoteLiteral(row[$0]) }.joined(separator: ", ") + ")"
            }.joined(separator: ",\n")
            return "INSERT INTO \(relation) (\(names))\(override) VALUES\n\(values);"
        }
    }
}

/// Native macOS table-based grid for displaying query results with dynamic columns.
struct ResultsGridView: View {
    let result: QueryResult
    var columns: [ColumnInfo]
    var isEditable: Bool
    var onRowSelected: ((Int) -> Void)?
    var onCellEdited: ((Int, Int, String) -> Void)?
    var sortColumn: String?
    var sortAscending: Bool
    var onColumnHeaderTapped: ((String) -> Void)?
    var onDeleteRow: ((Int) -> Void)?
    var contentActions: ContentActions?

    struct ContentActions {
        let table: DBObject?
        let addRow: (() -> Void)?
        let duplicateRow: ((Int) -> Void)?
        let deleteRows: ((IndexSet) -> Void)?
        let filter: (String, CellValue, FilterOperator) -> Void
        let selectionChanged: (IndexSet) -> Void
    }
    /// Resolves a column name to the FK constraint it participates in, if any.
    /// Drives the inline arrow affordance, the "Jump to <table>" context-menu
    /// item, and Cmd-click navigation. Pass nil to disable FK navigation
    /// entirely (e.g., from the Query tab where FK metadata isn't loaded).
    var foreignKeyForColumn: ((String) -> ConstraintInfo?)?
    /// Invoked when the user activates FK navigation on a cell (via Cmd-click
    /// or the context-menu item). Receives the displayed row and column index.
    var onFKJump: ((Int, Int) -> Void)?
    @Binding var selectedRowIndex: Int?
    @State private var fieldEditorCell: (row: Int, col: Int)?
    /// Accessibility identifier for the underlying NSTableView (UI tests).
    private let gridIdentifier: String?
    private let columnMinWidth: CGFloat = 100
    /// Per-column derived metadata. Indexed by display column position (i.e.
    /// the same index passed to `cellContent(rowIdx:colIdx:)`). Computed once at
    /// init so each cell render is a single subscript instead of repeated
    /// `dataType.lowercased()` / set lookups / FK-by-name dictionary walks.
    private let columnMeta: [GridColumnMeta]

    init(
        result: QueryResult,
        columns: [ColumnInfo] = [],
        isEditable: Bool = false,
        onRowSelected: ((Int) -> Void)? = nil,
        onCellEdited: ((Int, Int, String) -> Void)? = nil,
        sortColumn: String? = nil,
        sortAscending: Bool = true,
        onColumnHeaderTapped: ((String) -> Void)? = nil,
        onDeleteRow: ((Int) -> Void)? = nil,
        selectedRowIndex: Binding<Int?> = .constant(nil),
        foreignKeyForColumn: ((String) -> ConstraintInfo?)? = nil,
        onFKJump: ((Int, Int) -> Void)? = nil,
        gridIdentifier: String? = nil,
        contentActions: ContentActions? = nil
    ) {
        self.gridIdentifier = gridIdentifier
        self.contentActions = contentActions
        self.result = result
        self.columns = columns
        self.isEditable = isEditable
        self.onRowSelected = onRowSelected
        self.onCellEdited = onCellEdited
        self.sortColumn = sortColumn
        self.sortAscending = sortAscending
        self.onColumnHeaderTapped = onColumnHeaderTapped
        self.onDeleteRow = onDeleteRow
        _selectedRowIndex = selectedRowIndex
        self.foreignKeyForColumn = foreignKeyForColumn
        self.onFKJump = onFKJump
        let byName = Dictionary(columns.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        columnMeta = result.columns.enumerated().map { idx, name in
            let info = byName[name]
            let headerTitle: String
            if let info {
                let short = ColumnInfo.shortTypeName(dataType: info.dataType, udtName: info.udtName)
                headerTitle = short.isEmpty ? name : "\(name)  ·  \(short)"
            } else {
                headerTitle = name
            }
            return GridColumnMeta(
                id: idx,
                name: name,
                info: info,
                headerTitle: headerTitle,
                editorKind: info.map { FieldEditorKindResolved(udtName: $0.udtName, dataType: $0.dataType) } ?? .plainOrLong,
                renderKind: CellRenderKind.from(column: info),
                foreignKey: foreignKeyForColumn?(name)
            )
        }
    }

    var body: some View {
        DataGridView(
            accessibilityIdentifier: gridIdentifier,
            rowCount: result.rows.count,
            resultRevision: result.revision,
            columns: columnMeta.map { meta in
                DataGridView.Column(
                    id: meta.id,
                    title: meta.headerTitle,
                    rawName: meta.name,
                    minWidth: columnMinWidth
                )
            },
            selectedRowIndex: $selectedRowIndex,
            sortColumnName: sortColumn,
            sortAscending: sortAscending,
            onSelectionChanged: { idx in
                if let idx { onRowSelected?(idx) }
            },
            onColumnHeaderClicked: { colName in
                onColumnHeaderTapped?(colName)
            },
            onDoubleClick: { rowIdx, colIdx in
                handleCellDoubleClick(row: rowIdx, col: colIdx)
            },
            onDeleteSelected: {
                if let onDeleteRow, let idx = selectedRowIndex {
                    onDeleteRow(idx)
                }
            },
            contextMenuItems: { _ in [] },
            cellContent: cellContent,
            onCmdClick: contentActions == nil ? { rowIdx, colIdx in
                handleCmdClick(row: rowIdx, col: colIdx)
            } : nil,
            selectionMenuItems: buildContextMenuItems,
            onCopyRows: { copyRows($0, withHeader: false) },
            onDeleteRows: { rows in
                if let delete = contentActions?.deleteRows {
                    delete(rows)
                } else if rows.count == 1, let row = rows.first {
                    onDeleteRow?(row)
                }
            },
            onForeignKeyIconClick: { row, column in handleCmdClick(row: row, col: column) },
            onSelectionSetChanged: contentActions?.selectionChanged
        )
        // Single sheet hosting the rich field editor. Lifted out of the cell
        // view so we don't pay the per-cell popover allocation that froze
        // SwiftUI when there were dozens of columns visible.
        .sheet(isPresented: Binding(
            get: { fieldEditorCell != nil },
            set: { if !$0 { fieldEditorCell = nil } }
        )) {
            if let editing = fieldEditorCell,
               editing.row < result.rows.count,
               editing.col < result.rows[editing.row].count
            {
                fieldEditorSheet(rowIdx: editing.row, colIdx: editing.col, cell: result.rows[editing.row][editing.col])
            }
        }
    }

    /// Cmd-click handler. Returns true only when the click landed on a non-null
    /// FK cell — for any other cell we let NSTableView's default Cmd-click
    /// multi-select behavior run.
    private func handleCmdClick(row: Int, col: Int) -> Bool {
        guard let onFKJump, foreignKeyForColumn != nil,
              row < result.rows.count, col < result.columns.count
        else { return false }
        let colName = result.columns[col]
        guard foreignKeyForColumn?(colName) != nil else { return false }
        let cell = result.rows[row][col]
        guard !cell.isNull else { return false }
        onFKJump(row, col)
        return true
    }

    private func buildContextMenuItems(row: Int, column: Int?, selection: IndexSet) -> [DataGridView.MenuItem] {
        guard result.rows.indices.contains(row), !selection.isEmpty else { return [] }
        let selectedRows = selection.map { result.rows[$0] }
        var items: [DataGridView.MenuItem] = [
            .init(title: "Copy", isDestructive: false) { copyRows(selection, withHeader: false) },
            .init(title: "Copy with Column Names", isDestructive: false) { copyRows(selection, withHeader: true) },
        ]

        if let table = contentActions?.table,
           let insert = GridClipboard.prepareInsert(rows: selectedRows, columnNames: result.columns, metadata: columns, table: table)
        {
            items.append(.init(title: "Copy as SQL INSERT", isDestructive: false) { copyToPasteboard(insert()) })
        }
        if let table = contentActions?.table, columns.contains(where: \.hasAutomaticID),
           let withoutIDs = GridClipboard.prepareInsert(
               rows: selectedRows, columnNames: result.columns, metadata: columns, table: table, omitAutomaticKeys: true
           ) {
            items.append(.init(title: "Copy as SQL INSERT Without Generated IDs", isDestructive: false) {
                copyToPasteboard(withoutIDs())
            })
        }

        var filters: [DataGridView.MenuItem] = []
        if let column, result.columns.indices.contains(column),
           selectedRows.allSatisfy({ $0.indices.contains(column) }) {
            let name = result.columns[column]
            let values = selectedRows.map { $0[column] }
            items.append(.init(title: "Copy \(name) Values", isDestructive: false) {
                copyToPasteboard(GridClipboard.tabSeparated(values.map { [$0] }))
            })
            if values.allSatisfy(\.isCompleteForSQL) {
                items.append(.init(title: "Copy \(name) Values as SQL", isDestructive: false) {
                    copyToPasteboard(values.map(quoteLiteral).joined(separator: ", "))
                })
            }
            if let filter = contentActions?.filter,
               let value = result.rows[row].indices.contains(column) ? result.rows[row][column] : nil,
               value.isCompleteForSQL {
                if value.isNull {
                    filters = [
                        .init(title: "Is NULL", isDestructive: false) { filter(name, value, .isNull) },
                        .init(title: "Is Not NULL", isDestructive: false) { filter(name, value, .isNotNull) },
                    ]
                } else {
                    filters = [
                        .init(title: "Equals", isDestructive: false) { filter(name, value, .equals) },
                        .init(title: "Does Not Equal", isDestructive: false) { filter(name, value, .notEquals) },
                    ]
                }
            }
        }

        var actions: [DataGridView.MenuItem] = []
        if let add = contentActions?.addRow {
            actions.append(.init(title: "Add Row…", isDestructive: false, action: add))
        }
        if selection.count == 1, let duplicate = contentActions?.duplicateRow {
            actions.append(.init(title: "Duplicate Row…", isDestructive: false) { duplicate(row) })
        }
        if let delete = contentActions?.deleteRows {
            let title = selection.count == 1 ? "Delete Row…" : "Delete \(selection.count) Rows…"
            actions.append(.init(title: title, isDestructive: true) { delete(selection) })
        } else if selection.count == 1, let onDeleteRow {
            actions.append(.init(title: "Delete Row…", isDestructive: true) { onDeleteRow(row) })
        }
        if !actions.isEmpty { items += [.separator] + actions }

        if selection.count == 1, let onFKJump {
            let jumps: [DataGridView.MenuItem] = result.columns.indices.compactMap { col in
                let name = result.columns[col]
                guard result.rows[row].indices.contains(col), !result.rows[row][col].isNull,
                      let target = foreignKeyForColumn?(name)?.referencedTable else { return nil }
                return .init(title: "Jump to \(target) via \(name)", isDestructive: false) { onFKJump(row, col) }
            }
            if !jumps.isEmpty { items += [.separator] + jumps }
        }
        if !filters.isEmpty {
            items += [.separator, .init(title: "Filter by Selected Value", submenu: filters)]
        }
        return items
    }

    private func copyRows(_ selection: IndexSet, withHeader: Bool) {
        let rows = selection.map { result.rows[$0] }
        copyToPasteboard(GridClipboard.tabSeparated(rows, header: withHeader ? result.columns : []))
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func handleCellDoubleClick(row: Int, col: Int) {
        guard isEditable, row < result.rows.count, col < result.rows[row].count else { return }
        // All edits route through the field-editor sheet: cells don't capture
        // mouse input (so first-click selection works), so they can't host an
        // inline TextField anyway.
        fieldEditorCell = (row: row, col: col)
    }

    private func cellContent(rowIdx: Int, colIdx: Int) -> DataGridView.Cell? {
        guard result.rows.indices.contains(rowIdx), result.rows[rowIdx].indices.contains(colIdx),
              columnMeta.indices.contains(colIdx) else { return nil }
        let cell = result.rows[rowIdx][colIdx]
        let meta = columnMeta[colIdx]
        let value = cell.isNull ? "" : cell.displayString
        return DataGridView.Cell(
            text: cell.isNull ? "‹NULL›" : value,
            kind: cell.isNull ? .null : meta.renderKind,
            badge: meta.editorKind.resolved(forValue: value),
            foreignTable: cell.isNull ? nil : meta.foreignKey?.referencedTable
        )
    }

    @ViewBuilder
    private func fieldEditorSheet(rowIdx: Int, colIdx: Int, cell: CellValue) -> some View {
        let meta = colIdx < columnMeta.count ? columnMeta[colIdx] : nil
        let colName = meta?.name ?? "Column"
        let info = meta?.info
        FieldEditorView(
            columnName: colName,
            dataType: info?.dataType ?? "text",
            isNullable: info?.isNullable ?? true,
            initialValue: cell,
            onSave: { newText in
                fieldEditorCell = nil
                onCellEdited?(rowIdx, colIdx, newText)
            },
            onCancel: {
                fieldEditorCell = nil
            }
        )
    }
}

// MARK: - Cell Render Classification

/// Classifies a cell for *display* (alignment, typography, color), as opposed
/// to `FieldEditorKind`, which classifies it for choosing an *editor* widget.
enum CellRenderKind {
    case null, boolean, number, uuid, date, timestamp, json, binary, network, text

    static func from(column: ColumnInfo?) -> CellRenderKind {
        guard let info = column else { return .text }
        let dt = info.dataType.lowercased().trimmingCharacters(in: .whitespaces)
        let udt = info.udtName?.lowercased() ?? ""
        switch dt {
        case "boolean", "bool": return .boolean
        case "uuid": return .uuid
        case "date": return .date
        case "json", "jsonb": return .json
        case "bytea": return .binary
        case "inet", "cidr", "macaddr", "macaddr8": return .network
        default: break
        }
        if dt.contains("timestamp") || dt.hasPrefix("time ") || dt == "time" { return .timestamp }
        let numerics: Set<String> = [
            "smallint", "integer", "bigint", "decimal", "numeric",
            "real", "double precision", "smallserial", "serial", "bigserial", "money",
        ]
        let udtNumerics: Set<String> = ["int2", "int4", "int8", "float4", "float8", "numeric"]
        if numerics.contains(dt) || udtNumerics.contains(udt) { return .number }
        return .text
    }
}

extension ColumnInfo {
    /// Returns the compact form of a PostgreSQL type name used in column
    /// headers (e.g. "integer" → "int4", "character varying" → "varchar",
    /// "timestamp without time zone" → "timestamp"). Prefers the catalog-level
    /// `udtName` when it's already short, otherwise falls back to a curated
    /// map of long names; returns the original on no match.
    static func shortTypeName(dataType: String, udtName: String?) -> String {
        let dt = dataType.lowercased().trimmingCharacters(in: .whitespaces)
        let udt = udtName?.lowercased() ?? ""
        if !udt.isEmpty, udt != dt {
            let aliases: [String: String] = [
                "int2": "int2", "int4": "int4", "int8": "int8",
                "float4": "float4", "float8": "float8",
                "bpchar": "char", "varchar": "varchar",
                "timestamptz": "timestamptz", "timetz": "timetz",
            ]
            if let mapped = aliases[udt] { return mapped }
        }
        let longMap: [String: String] = [
            "smallint": "int2",
            "integer": "int4",
            "bigint": "int8",
            "real": "float4",
            "double precision": "float8",
            "character varying": "varchar",
            "character": "char",
            "timestamp without time zone": "timestamp",
            "timestamp with time zone": "timestamptz",
            "time without time zone": "time",
            "time with time zone": "timetz",
            "boolean": "bool",
        ]
        return longMap[dt] ?? dt
    }
}

// MARK: - DataGridView (AppKit-backed)

/// Native AppKit data grid wrapping NSScrollView + NSTableView. Replaces
/// SwiftUI's `Table` so we get reliable first-click row selection, hardware-
/// accelerated scrolling on large result sets, and native vertical column
/// dividers via `gridStyleMask` that always line up with the header.
///
/// The table recycles lightweight AppKit cells as rows and columns scroll.
struct DataGridView: NSViewRepresentable {
    struct Column {
        let id: Int
        let title: String
        let rawName: String
        let minWidth: CGFloat
        var initialWidth: CGFloat? = nil
    }

    struct Cell {
        let text: String
        let kind: CellRenderKind
        let badge: FieldEditorKind
        let foreignTable: String?
        var isPrimaryKey = false
    }

    struct MenuItem {
        let title: String
        let isDestructive: Bool
        let action: (() -> Void)?
        let submenu: [MenuItem]

        init(title: String, isDestructive: Bool, action: @escaping () -> Void) {
            self.title = title
            self.isDestructive = isDestructive
            self.action = action
            submenu = []
        }

        init(title: String, submenu: [MenuItem]) {
            self.title = title
            self.submenu = submenu
            isDestructive = false
            action = nil
        }

        static let separator = MenuItem(title: "", submenu: [])
    }

    /// Set on the NSTableView so UI tests can find the grid.
    var accessibilityIdentifier: String?
    let rowCount: Int
    /// Stable identity of the underlying result. Bumped whenever rows change
    /// (new query, inline cell edit, etc.). The Coordinator uses this to skip
    /// the expensive `reloadData()` pass when only selection or unrelated
    /// SwiftUI inputs changed.
    let resultRevision: UUID
    let columns: [Column]
    @Binding var selectedRowIndex: Int?
    var sortColumnName: String?
    var sortAscending: Bool
    var onSelectionChanged: (Int?) -> Void
    var onColumnHeaderClicked: (String) -> Void
    var onDoubleClick: (Int, Int) -> Void
    var onDeleteSelected: () -> Void
    var contextMenuItems: (Int) -> [MenuItem]
    var cellContent: (Int, Int) -> Cell?
    /// Cmd-click handler. Returns true to consume the event (suppressing the
    /// default multi-select toggle), false to fall through to normal handling.
    var onCmdClick: ((Int, Int) -> Bool)? = nil
    var selectionMenuItems: ((Int, Int?, IndexSet) -> [MenuItem])? = nil
    var onCopyRows: ((IndexSet) -> Void)? = nil
    var onDeleteRows: ((IndexSet) -> Void)? = nil
    var onForeignKeyIconClick: ((Int, Int) -> Bool)? = nil
    var onSelectionSetChanged: ((IndexSet) -> Void)? = nil

    struct InlineEdit {
        let value: String
        var hint: String? = nil
        var isValid: (String) -> Bool = { _ in true }
        let save: (String) -> Void
    }

    struct Control {
        let title: String
        let accessibilityLabel: String
        let checked: Bool?
        let action: (NSButton) -> Void
    }

    var allowsMultipleSelection = true
    var allowsSorting = true
    var inlineEdit: ((Int, Int) -> InlineEdit?)?
    var control: ((Int, Int) -> Control?)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true

        let tableView = FocusableTableView()
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.gridStyleMask = [.solidVerticalGridLineMask]
        tableView.gridColor = NSColor.separatorColor
        tableView.style = .fullWidth
        tableView.allowsEmptySelection = true
        // Multi-selection enabled — Shift-click extends to a contiguous range,
        // Cmd-click toggles individual rows in/out of the selection.
        tableView.allowsMultipleSelection = allowsMultipleSelection
        tableView.allowsColumnSelection = false
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = true
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = 22
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.target = context.coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))
        tableView.menu = NSMenu()
        tableView.menu?.delegate = context.coordinator
        tableView.headerView?.menu = nil

        // Initial column install. We rebuild on column-shape changes in update().
        for col in columns {
            tableView.addTableColumn(makeColumn(for: col))
        }

        if let accessibilityIdentifier {
            tableView.setAccessibilityIdentifier(accessibilityIdentifier)
        }
        scrollView.documentView = tableView
        context.coordinator.tableView = tableView

        let coordinator = context.coordinator
        tableView.onCmdClick = { [weak coordinator] row, col in
            coordinator?.parent.onCmdClick?(row, col) ?? false
        }
        return scrollView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: NSScrollView, context _: Context) -> CGSize? {
        // The document can be arbitrarily large. Use the viewport proposal so
        // SwiftUI does not run Auto Layout through every attached table cell.
        let size = proposal.replacingUnspecifiedDimensions()
        return CGSize(
            width: size.width.isFinite ? size.width : 10,
            height: size.height.isFinite ? size.height : 10
        )
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let tableView = scrollView.documentView as? FocusableTableView else { return }
        let coordinator = context.coordinator
        coordinator.parent = self

        // Rebuild columns only if the column set actually changed — column
        // identity is the column index in the result.
        let currentIDs = tableView.tableColumns.compactMap { Int($0.identifier.rawValue) }
        let desiredIDs = columns.map(\.id)
        let columnsChanged = currentIDs != desiredIDs ||
            zip(tableView.tableColumns, columns).contains { $0.0.title != $0.1.title }

        if columnsChanged {
            for c in tableView.tableColumns { tableView.removeTableColumn(c) }
            for col in columns { tableView.addTableColumn(makeColumn(for: col)) }
        }

        // SwiftUI calls updateNSView whenever any observed property the parent
        // reads changes — selection, loading flags, filter SQL, etc. Reloading
        // every cell on every one of those was the dominant cost of the grid.
        // Skip reloadData when neither the columns nor the underlying result
        // revision changed; selection/sort sync below still runs.
        let dataChanged = columnsChanged
            || coordinator.lastReloadRowCount != rowCount
            || coordinator.lastReloadResultRevision != resultRevision
            || coordinator.lastReloadSortKey != (sortColumnName ?? "")
            || coordinator.lastReloadSortAscending != sortAscending
        if dataChanged {
            coordinator.endEdit()
            tableView.reloadData()
            coordinator.lastReloadRowCount = rowCount
            coordinator.lastReloadResultRevision = resultRevision
            coordinator.lastReloadSortKey = sortColumnName ?? ""
            coordinator.lastReloadSortAscending = sortAscending
        }

        // Sync selection from the binding into the table. The flag suppresses
        // the resulting tableViewSelectionDidChange callback so we don't write
        // back into the SwiftUI binding during a view update.
        let desiredSelection = selectedRowIndex.flatMap { ($0 >= 0 && $0 < rowCount) ? IndexSet(integer: $0) : nil } ?? IndexSet()
        let activeRow = tableView.selectedRow >= 0 ? tableView.selectedRow : nil
        if activeRow != desiredSelection.first || (dataChanged && tableView.selectedRowIndexes != desiredSelection) {
            coordinator.isSyncingFromSwiftUI = true
            tableView.selectRowIndexes(desiredSelection, byExtendingSelection: false)
            coordinator.isSyncingFromSwiftUI = false
        }

        // Sort indicator on the header. Cheap to refresh unconditionally — it
        // touches a handful of NSTableColumn objects, not the row body.
        if columnsChanged || dataChanged {
            for col in tableView.tableColumns {
                tableView.setIndicatorImage(nil, in: col)
            }
            if let name = sortColumnName,
               let col = tableView.tableColumns.first(where: {
                   coordinator.rawName(forColumnId: Int($0.identifier.rawValue) ?? -1) == name
               })
            {
                let indicator = NSImage(named: sortAscending ? "NSAscendingSortIndicator" : "NSDescendingSortIndicator")
                tableView.setIndicatorImage(indicator, in: col)
                tableView.highlightedTableColumn = col
            }
        }
    }

    private func makeColumn(for col: Column) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(rawValue: String(col.id)))
        column.title = col.title
        column.minWidth = col.minWidth
        column.width = col.initialWidth ?? max(col.minWidth, 140)
        column.resizingMask = .userResizingMask
        // Sort descriptor key uses the raw column name so we can map it back
        // to the caller's sort callback (which expects the SQL column name).
        if allowsSorting { column.sortDescriptorPrototype = NSSortDescriptor(key: col.rawName, ascending: true) }
        return column
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
        var parent: DataGridView
        weak var tableView: NSTableView?
        private let cellIdentifier = NSUserInterfaceItemIdentifier(rawValue: "DataGridCell")
        // Set true while updateNSView is syncing SwiftUI → NSTableView so the
        // resulting tableViewSelectionDidChange notification doesn't bounce
        // back through the binding mid-view-update.
        var isSyncingFromSwiftUI = false

        // Last-reload signature. updateNSView compares against the new values
        // and only invokes `reloadData()` when the *data* actually changed —
        // selection/binding-only edits skip the expensive cell rebuild.
        var lastReloadRowCount: Int = -1
        var lastReloadResultRevision: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        var lastReloadSortKey: String = ""
        var lastReloadSortAscending: Bool = true

        init(_ parent: DataGridView) {
            self.parent = parent
        }

        func rawName(forColumnId id: Int) -> String? {
            parent.columns.first(where: { $0.id == id })?.rawName
        }

        // MARK: NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            parent.rowCount
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let key = tableView.sortDescriptors.first?.key else { return }
            parent.onColumnHeaderClicked(key)
        }

        // MARK: NSTableViewDelegate

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn,
                  let colId = Int(tableColumn.identifier.rawValue),
                  row >= 0, row < parent.rowCount
            else { return nil }

            if let control = parent.control?(row, colId) {
                let id = NSUserInterfaceItemIdentifier(control.checked == nil ? "GridAction" : "GridCheckbox")
                let button = tableView.makeView(withIdentifier: id, owner: self) as? CellButton ?? CellButton()
                button.identifier = id
                button.configure(control)
                return button
            }

            let cellView = tableView.makeView(withIdentifier: cellIdentifier, owner: self) as? GridCellView
                ?? GridCellView()
            cellView.identifier = cellIdentifier
            cellView.update(parent.cellContent(row, colId))
            return cellView
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            // Skip the bounce when the change came from updateNSView pushing
            // the SwiftUI binding into the table.
            if isSyncingFromSwiftUI { return }
            guard let tv = notification.object as? NSTableView else { return }
            // For multi-selection, expose the most recently clicked row to
            // the single-Int? binding. Multi-row context-menu / delete picks
            // up the full set via NSTableView.selectedRowIndexes directly.
            parent.onSelectionSetChanged?(tv.selectedRowIndexes)
            let newIdx: Int? = tv.selectedRow >= 0 ? tv.selectedRow : nil
            if parent.selectedRowIndex != newIdx {
                endEdit()
                parent.selectedRowIndex = newIdx
                parent.onSelectionChanged(newIdx)
            }
        }

        @objc func handleDoubleClick(_ sender: Any?) {
            guard let tv = tableView else { return }
            let row = tv.clickedRow
            let col = tv.clickedColumn
            guard row >= 0, col >= 0,
                  let colId = Int(tv.tableColumns[col].identifier.rawValue) else { return }
            parent.onDoubleClick(row, colId)
        }

        func beginInlineEdit(in tv: NSTableView, row: Int, column: Int) -> Bool {
            guard row >= 0, row < parent.rowCount, tv.tableColumns.indices.contains(column),
                  let colId = Int(tv.tableColumns[column].identifier.rawValue),
                  let edit = parent.inlineEdit?(row, colId),
                  let cell = tv.view(atColumn: column, row: row, makeIfNecessary: true) as? GridCellView else { return false }
            if tv.selectedRow != row { tv.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            endEdit()
            let field = NSTextField(string: edit.value)
            field.font = GridCellView.valueFont
            field.frame = cell.bounds.insetBy(dx: 2, dy: 0)
            field.autoresizingMask = [.width, .height]
            field.delegate = self
            cell.addSubview(field)
            activeField = field
            inlineEdit = edit
            field.toolTip = edit.hint
            field.setAccessibilityHelp(edit.hint)
            if tv.window?.makeFirstResponder(field) == true {
                field.currentEditor()?.selectAll(nil)
            } else {
                endEdit()
            }
            return true
        }

        private weak var activeField: NSTextField?
        private var inlineEdit: InlineEdit?
        private var validationPopover: NSPopover?

        func endEdit() {
            let field = activeField
            activeField = nil
            validationPopover?.close()
            validationPopover = nil
            inlineEdit = nil
            field?.delegate = nil
            field?.removeFromSuperview()
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, field === activeField else { return }
            endEdit()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard control === activeField else { return false }
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                guard let inlineEdit, let field = activeField else { return false }
                let value = textView.string
                guard inlineEdit.isValid(value) else {
                    validationPopover?.close()
                    let popover = NSPopover()
                    popover.animates = false
                    popover.behavior = .semitransient
                    popover.contentViewController = NSHostingController(rootView: Text(inlineEdit.hint ?? "Invalid value").padding(8))
                    validationPopover = popover
                    popover.show(relativeTo: field.bounds, of: field, preferredEdge: .maxY)
                    return true
                }
                let save = inlineEdit.save
                endEdit()
                tableView?.window?.makeFirstResponder(tableView)
                save(value)
            case #selector(NSResponder.cancelOperation(_:)):
                endEdit()
                tableView?.window?.makeFirstResponder(tableView)
            default: return false
            }
            return true
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tv = tableView else { return }
            let row = tv.clickedRow >= 0 ? tv.clickedRow : tv.selectedRow
            if let selectionMenuItems = parent.selectionMenuItems {
                guard row >= 0, row < parent.rowCount else { return }
                let selected = tv.selectedRowIndexes.contains(row) ? tv.selectedRowIndexes : IndexSet(integer: row)
                let selection = selected.intersection(IndexSet(integersIn: 0 ..< parent.rowCount))
                let col = tv.tableColumns.indices.contains(tv.clickedColumn)
                    ? Int(tv.tableColumns[tv.clickedColumn].identifier.rawValue) : nil
                for item in selectionMenuItems(row, col, selection) { menu.addItem(makeMenuItem(item)) }
            } else if row >= 0 {
                for item in parent.contextMenuItems(row) { menu.addItem(makeMenuItem(item)) }
            }
        }

        private func makeMenuItem(_ item: MenuItem) -> NSMenuItem {
            if item.title.isEmpty { return .separator() }
            let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            if !item.submenu.isEmpty {
                let submenu = NSMenu(title: item.title)
                for child in item.submenu { submenu.addItem(makeMenuItem(child)) }
                menuItem.submenu = submenu
            } else {
                menuItem.action = #selector(menuItemClicked(_:))
                menuItem.target = self
                menuItem.representedObject = item.action
                if item.isDestructive {
                    menuItem.attributedTitle = NSAttributedString(
                        string: item.title, attributes: [.foregroundColor: NSColor.systemRed]
                    )
                }
            }
            return menuItem
        }

        @objc private func menuItemClicked(_ sender: NSMenuItem) {
            (sender.representedObject as? () -> Void)?()
        }
    }

    private final class CellButton: NSButton {
        var performAction: ((NSButton) -> Void)?
        func configure(_ control: Control) {
            setButtonType(control.checked == nil ? .momentaryPushIn : .switch)
            isBordered = false
            image = control.checked == nil ? NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil) : nil
            if control.checked == nil { imagePosition = .imageTrailing }
            title = control.title
            font = GridCellView.valueFont
            alignment = .left
            if let checked = control.checked { state = checked ? .on : .off }
            setAccessibilityLabel(control.accessibilityLabel)
            toolTip = control.accessibilityLabel
            performAction = control.action
            target = self
            action = #selector(activate)
        }
        @objc private func activate() { performAction?(self) }
    }

    private final class GridCellView: NSTableCellView {
        static let valueFont = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        private static let labelHeight = ceil(valueFont.ascender - valueFont.descender + valueFont.leading) + 2
        private static let symbols = Dictionary(uniqueKeysWithValues:
            ["key.fill", "curlybraces", "list.bullet.rectangle", "switch.2", "text.alignleft", "circle.fill", "arrow.up.right.square"].compactMap { name in
                NSImage(systemSymbolName: name, accessibilityDescription: nil).map { (name, $0) }
            })

        private let label = NSTextField(labelWithString: "")
        private let badge = NSImageView()
        private let indicator = NSImageView()
        private let foreignKey = NSImageView()

        init() {
            super.init(frame: .zero)
            label.font = Self.valueFont
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            textField = label
            for icon in [badge, indicator, foreignKey] {
                icon.imageScaling = .scaleProportionallyDown
                icon.setAccessibilityElement(false)
                addSubview(icon)
            }
            addSubview(label)
            indicator.image = Self.symbols["circle.fill"]
            foreignKey.image = Self.symbols["arrow.up.right.square"]
            foreignKey.contentTintColor = .secondaryLabelColor
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        func update(_ content: Cell?) {
            let kind = content?.kind ?? .text
            let isTrue = content?.text == "true"
            label.stringValue = kind == .boolean ? (isTrue ? "true" : "false") : content?.text ?? ""
            label.alignment = kind == .number ? .right : .left
            switch kind {
            case .null, .binary: label.textColor = .tertiaryLabelColor
            case .uuid: label.textColor = .secondaryLabelColor
            default: label.textColor = .labelColor
            }
            let badgeKind = content?.badge ?? .plain
            badge.image = badgeKind == .plain ? nil : Self.symbols[badgeKind.badgeIcon]
            if content?.isPrimaryKey == true { badge.image = Self.symbols["key.fill"] }
            badge.isHidden = badge.image == nil
            if !badge.isHidden { badge.contentTintColor = content?.isPrimaryKey == true ? .systemOrange : NSColor(badgeKind.badgeColor).withAlphaComponent(0.7) }
            indicator.isHidden = kind != .boolean
            if !indicator.isHidden { indicator.contentTintColor = isTrue ? .systemGreen : .tertiaryLabelColor }
            foreignKey.isHidden = content?.foreignTable == nil
            toolTip = (content?.foreignTable).map { "Foreign key → \($0). Click the arrow or use the context menu." }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            var leading: CGFloat = 6
            var trailing = bounds.maxX - 6
            if !foreignKey.isHidden {
                foreignKey.frame = NSRect(x: trailing - 10, y: bounds.midY - 5, width: 10, height: 10)
                trailing -= 14
            }
            if !badge.isHidden {
                let x = label.alignment == .right
                    ? max(leading, trailing - ceil(label.cell?.cellSize.width ?? 0) - 14)
                    : leading
                badge.frame = NSRect(x: x, y: bounds.midY - 5, width: 10, height: 10)
                leading = x + 14
            }
            if !indicator.isHidden {
                indicator.frame = NSRect(x: leading, y: bounds.midY - 3.5, width: 7, height: 7)
                leading += 12
            }
            label.frame = NSRect(x: leading, y: bounds.midY - Self.labelHeight / 2,
                                 width: max(0, trailing - leading), height: Self.labelHeight)
        }

        func hitForeignKeyIcon(_ point: NSPoint) -> Bool {
            !foreignKey.isHidden && foreignKey.frame.insetBy(dx: -4, dy: -4).contains(point)
        }

        // Labels are display-only; let NSTableView handle selection and edits.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let editor = subviews.last as? NSTextField, editor !== label {
                return super.hitTest(point)
            }
            return frame.contains(point) ? self : nil
        }

        // Required so the first click on the table — even when the table
        // isn't yet first responder — registers as a real selection click
        // rather than getting consumed by window activation.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        // Forward the mouseDown up to the host NSTableView so its built-in
        // selection logic runs. Walking via superview chain (rather than
        // nextResponder) is more reliable here because NSTableRowView's
        // default mouseDown silently consumes the event.
        override func mouseDown(with event: NSEvent) {
            var view: NSView? = superview
            while let v = view {
                if let table = v as? NSTableView {
                    table.mouseDown(with: event)
                    return
                }
                view = v.superview
            }
        }
    }

    // MARK: - FocusableTableView

    /// NSTableView subclass that accepts the first mouse click as a real
    /// click — both becomes-first-responder AND selects the row in one
    /// gesture.
    final class FocusableTableView: NSTableView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var acceptsFirstResponder: Bool { true }

        /// Optional Cmd-click sink. Returns true to consume the click; false
        /// (or nil) lets NSTableView run its default Cmd-click multi-select.
        var onCmdClick: ((Int, Int) -> Bool)?

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2, let coordinator = delegate as? Coordinator {
                let point = convert(event.locationInWindow, from: nil)
                if coordinator.beginInlineEdit(in: self, row: row(at: point), column: column(at: point)) { return }
            }
            if event.clickCount == 1, event.modifierFlags.intersection([.command, .shift]).isEmpty,
               let coordinator = delegate as? Coordinator, let jump = coordinator.parent.onForeignKeyIconClick {
                let point = convert(event.locationInWindow, from: nil)
                let row = row(at: point)
                let column = column(at: point)
                if row >= 0, tableColumns.indices.contains(column),
                   let col = Int(tableColumns[column].identifier.rawValue),
                   let cell = view(atColumn: column, row: row, makeIfNecessary: false) as? GridCellView,
                   cell.hitForeignKeyIcon(cell.convert(event.locationInWindow, from: nil)), jump(row, col) { return }
            }
            if event.modifierFlags.contains(.command), let onCmdClick {
                let point = convert(event.locationInWindow, from: nil)
                let r = row(at: point)
                let c = column(at: point)
                if r >= 0, c >= 0, c < tableColumns.count,
                   let colId = Int(tableColumns[c].identifier.rawValue),
                   onCmdClick(r, colId)
                {
                    return
                }
            }
            super.mouseDown(with: event)
        }

        @objc func copy(_ sender: Any?) {
            guard let coordinator = delegate as? Coordinator, let copy = coordinator.parent.onCopyRows else { return }
            let rows = selectedRowIndexes.intersection(IndexSet(integersIn: 0 ..< numberOfRows))
            if !rows.isEmpty { copy(rows) }
        }

        // Forward delete / backspace to the bound delete callback when a
        // row is selected, matching SwiftUI Table's onDeleteCommand behavior.
        override func keyDown(with event: NSEvent) {
            let chars = event.charactersIgnoringModifiers ?? ""
            if chars == "\u{7F}" || chars == "\u{8}", selectedRow >= 0 {
                if let coord = delegate as? Coordinator {
                    if let delete = coord.parent.onDeleteRows {
                        delete(selectedRowIndexes)
                    } else {
                        coord.parent.onDeleteSelected()
                    }
                    return
                }
            }
            super.keyDown(with: event)
        }
    }
}

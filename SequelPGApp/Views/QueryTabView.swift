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

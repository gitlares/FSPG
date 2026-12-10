import Charts
import SwiftUI

/// Trailing inspector: facts about the selected object and, when a row is
/// selected in the Content or Query grid, every column of that row with a
/// type-aware value preview and in-place editing.
struct InspectorView: View {
    @Environment(AppViewModel.self) var appVM
    @Environment(TableViewModel.self) var tableVM
    @State private var editingColumn: String?
    @State private var editingText: String = ""
    @State private var showDeleteConfirmation = false
    @State private var fieldEditorColumn: EditingColumn?
    @State private var columnInfoIndex: [String: ColumnInfo] = [:]
    @FocusState private var editFieldFocused: Bool

    var body: some View {
        Group {
            if let container = appVM.navigatorVM.inspectedContainer {
                ScrollView {
                    containerSummary(container)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            } else if appVM.selectedTab == .diagram, let relationship = appVM.erdVM.selectedRelationship {
                RelationshipInspector(relationship: relationship)
            } else if (appVM.selectedTab == .diagram && appVM.erdVM.selectedNodeID == nil)
                        || (tableVM.selectedObjectName == nil && tableVM.selectedRowData == nil) {
                ContentUnavailableView {
                    Label("No Selection", systemImage: "info.circle")
                } description: {
                    Text(appVM.selectedTab == .diagram
                         ? "Select a table or connector to see its details."
                         : "Select an object in the sidebar, or a row in a results grid, to inspect it.")
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let name = tableVM.selectedObjectName {
                            objectSummary(name: name)
                                .padding(.bottom, 16)
                        }

                        if appVM.selectedTab == .diagram, let diagram = appVM.erdVM.diagram,
                           let nodeID = appVM.erdVM.selectedNodeID {
                            diagramRelationships(diagram, selectedNodeID: nodeID)
                        }

                        if let rowData = tableVM.selectedRowData, let rowIndex = tableVM.selectedRowIndex {
                            rowHeader(index: rowIndex)
                                .padding(.bottom, 6)
                            ForEach(rowData.indices, id: \.self) { index in
                                rowField(column: rowData[index].column, value: rowData[index].value)
                                    .padding(.vertical, 4)
                            }
                            if appVM.isInspectorEditable {
                                Text("Double-click a value to edit it.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 8)
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
        // Rebuild the O(1) column lookup only when the columns array actually
        // changes; the Inspector body fires for many unrelated `tableVM`
        // mutations (selection, page, sort).
        .onAppear { rebuildColumnIndexIfNeeded() }
        .onChange(of: tableVM.columns.count) { _, _ in rebuildColumnIndexIfNeeded() }
        .onChange(of: tableVM.selectedObjectName) { _, _ in rebuildColumnIndexIfNeeded() }
        .onChange(of: tableVM.selectedRowIndex) { _, _ in cancelInspectorEdit() }
        // Match the results grid by presenting one sheet for rich editors.
        .sheet(item: $fieldEditorColumn) { editing in
            let column = editing.name
            let colInfo = columnInfoIndex[column]
            let value = tableVM.selectedRowData?.first { $0.column == column }?.value ?? .null
            FieldEditorView(
                columnName: column,
                dataType: colInfo?.dataType ?? "text",
                isNullable: colInfo?.isNullable ?? true,
                initialValue: value,
                onSave: { newText in
                    fieldEditorColumn = nil
                    Task {
                        await appVM.updateInspectorCell(columnName: column, newText: newText)
                    }
                },
                onCancel: {
                    fieldEditorColumn = nil
                }
            )
        }
        .alert("Delete Row?", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task { await appVM.deleteInspectorRow() }
            }
        } message: {
            Text("This row will be permanently deleted from the database.")
        }
    }

    private func objectSummary(name: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Object")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Name")
                    Text(name)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
                GridRow {
                    Text("Rows")
                    Text(tableVM.approximateRowCount.map { "≈ \($0.formatted())" } ?? "—")
                }
                GridRow {
                    Text("Columns")
                    Text(appVM.isLoadingStructure && tableVM.columns.isEmpty ? "—" : tableVM.selectedObjectColumnCount.formatted())
                }
            }
            if appVM.showInspector, tableVM.selectedRowData == nil,
               let object = appVM.navigatorVM.selectedObject, object.name == name,
               object.type == .table || object.type == .materializedView {
                storageSummary(.object(database: appVM.navigatorVM.connectedDatabase, object: object))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(A11yID.Inspector.objectSummary)
    }

    private func diagramRelationships(_ diagram: ERDDiagram, selectedNodeID: String) -> some View {
        let outgoing = diagram.edges.filter { $0.sourceNodeID == selectedNodeID }
        let incoming = diagram.edges.filter { $0.targetNodeID == selectedNodeID && $0.sourceNodeID != selectedNodeID }
        let tableNames = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.id, $0.name) })

        return LazyVStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Diagram Relationships")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if outgoing.isEmpty, incoming.isEmpty {
                Text("No relationships in this diagram.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !outgoing.isEmpty {
                relationshipGroup("References", edges: outgoing, tableNames: tableNames, incoming: false)
            }
            if !incoming.isEmpty {
                relationshipGroup("Referenced by", edges: incoming, tableNames: tableNames, incoming: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(A11yID.Inspector.diagramRelationships)
        .padding(.bottom, 16)
    }

    private func relationshipGroup(
        _ title: LocalizedStringKey, edges: [ERDEdge], tableNames: [String: String], incoming: Bool
    ) -> some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(edges) { edge in
                let otherID = incoming ? edge.sourceNodeID : edge.targetNodeID
                let source = edge.sourceColumns.joined(separator: ", ")
                let target = edge.targetColumns.joined(separator: ", ")
                VStack(alignment: .leading, spacing: 2) {
                    Label(tableNames[otherID] ?? otherID, systemImage: "link")
                        .font(.callout.weight(.medium))
                    if !source.isEmpty, !target.isEmpty {
                        Text("\(source) → \(target)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .help(edge.constraintName)
            }
        }
    }

    @ViewBuilder
    private func containerSummary(_ selection: NavigatorSelection) -> some View {
        switch selection {
        case let .database(name):
            containerSummary("Database", name: name, selection: selection)
        case let .schema(database, name):
            containerSummary("Schema", name: name, database: database, selection: selection)
        case .object:
            EmptyView()
        }
    }

    private func containerSummary(
        _ title: LocalizedStringKey, name: String, database: String? = nil, selection: NavigatorSelection
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Name")
                    Text(name)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
                if let database {
                    GridRow {
                        Text("Database")
                        Text(database).textSelection(.enabled)
                    }
                }
            }
            if appVM.showInspector { storageSummary(selection) }
        }
    }

    private func storageSummary(_ selection: NavigatorSelection) -> some View {
        InspectorStorageView(selection: selection)
            .id(selection)
            .padding(.top, 12)
    }

    private func rowHeader(index: Int) -> some View {
        HStack {
            Text("Row \(index + 1)")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if inspectorCanDelete {
                Button {
                    showDeleteConfirmation = true
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete row")
                .help("Delete this row")
            }
            Button {
                appVM.clearSelectedRow()
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss row detail")
            .help("Deselect the row")
        }
    }

    // MARK: - Row field

    @ViewBuilder
    private func rowField(column: String, value: CellValue) -> some View {
        let colInfo = columnInfoIndex[column]
        let kind = inspectorEditorKind(colInfo: colInfo, value: value)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(column)
                    .font(.system(.callout, design: .monospaced).weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let dt = colInfo?.dataType {
                    Tag(ColumnInfo.shortTypeName(dataType: dt, udtName: colInfo?.udtName), color: kind.badgeColor)
                }
                Spacer()
            }

            if editingColumn == column {
                TextField("", text: $editingText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .focused($editFieldFocused)
                    .onSubmit {
                        commitInspectorEdit(column: column)
                    }
                    .onExitCommand {
                        cancelInspectorEdit()
                    }
            } else if appVM.isInspectorEditable {
                inspectorValueView(value: value, kind: kind)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if needsRichInspectorEditor(kind: kind) {
                            fieldEditorColumn = EditingColumn(name: column)
                        } else {
                            editingText = value.isNull ? "NULL" : value.displayString
                            editingColumn = column
                            editFieldFocused = true
                        }
                    }
            } else {
                inspectorValueView(value: value, kind: kind)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 2)
    }

    private func rebuildColumnIndexIfNeeded() {
        let cols = tableVM.columns
        if columnInfoIndex.count == cols.count,
           cols.allSatisfy({ columnInfoIndex[$0.name]?.dataType == $0.dataType })
        {
            return
        }
        columnInfoIndex = Dictionary(cols.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var inspectorCanDelete: Bool {
        if appVM.selectedTab == .content {
            return appVM.canDeleteContentRow
        } else if appVM.selectedTab == .query {
            return appVM.canDeleteQueryRow
        }
        return false
    }

    private func commitInspectorEdit(column: String) {
        let text = editingText
        editingColumn = nil
        editingText = ""
        Task { await appVM.updateInspectorCell(columnName: column, newText: text) }
    }

    private func cancelInspectorEdit() {
        editingColumn = nil
        editingText = ""
    }

    // MARK: - Rich Editor Helpers

    private func inspectorEditorKind(colInfo: ColumnInfo?, value: CellValue) -> FieldEditorKind {
        guard let info = colInfo else { return .plain }
        let raw = value.isNull ? "" : value.displayString
        return FieldEditorKind(udtName: info.udtName, dataType: info.dataType, value: raw)
    }

    private func needsRichInspectorEditor(kind: FieldEditorKind) -> Bool {
        switch kind {
        case .json, .array, .boolean, .longText: return true
        case .plain: return false
        }
    }

    @ViewBuilder
    private func inspectorValueView(value: CellValue, kind: FieldEditorKind) -> some View {
        switch kind {
        case .json:
            jsonPreview(value: value)
        case .array:
            arrayPreview(value: value)
        case .boolean:
            boolPreview(value: value)
        default:
            Text(value.isNull ? "NULL" : value.displayString)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(value.isNull ? .tertiary : .primary)
                .lineLimit(6)
        }
    }

    @ViewBuilder
    private func jsonPreview(value: CellValue) -> some View {
        nullOr(value) {
            InspectorJSONPreview(raw: value.displayString)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(6)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 5))
        }
    }

    @ViewBuilder
    private func arrayPreview(value: CellValue) -> some View {
        nullOr(value) {
            let items = parsePostgresArray(value.displayString)
            if items.isEmpty {
                Text("{}")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(items.prefix(5).enumerated()), id: \.offset) { idx, item in
                        HStack(spacing: 6) {
                            Text("\(idx)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 16, alignment: .trailing)
                            if item.isNull {
                                Text("NULL")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            } else {
                                Text(item.value)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                            }
                        }
                    }
                    if items.count > 5 {
                        Text("… \(items.count - 5) more")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    @ViewBuilder
    private func boolPreview(value: CellValue) -> some View {
        nullOr(value) {
            let isTrue = value.displayString.lowercased() == "true"
                || value.displayString == "t"
                || value.displayString == "1"
            Label(isTrue ? "true" : "false", systemImage: isTrue ? "checkmark.circle.fill" : "xmark.circle")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(isTrue ? Color.green : Color.secondary)
        }
    }

    /// Renders the shared "NULL" placeholder for null cells, otherwise the caller's view.
    @ViewBuilder
    private func nullOr<Content: View>(_ value: CellValue, @ViewBuilder _ content: () -> Content) -> some View {
        if value.isNull {
            Text("NULL")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.tertiary)
        } else {
            content()
        }
    }

}

/// Identifiable wrapper so a column name can drive `.sheet(item:)`.
private struct InspectorStorageView: View {
    @Environment(AppViewModel.self) private var appVM
    @State private var breakdown: StorageBreakdown?
    @State private var isLoading = true

    let selection: NavigatorSelection

    private static let colors: [Color] = [.accentColor, .blue, .purple, .orange, .teal]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Disk size")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading disk size")
                } else if let breakdown {
                    Text(breakdown.totalBytes.formatted(.byteCount(style: .binary)))
                        .monospacedDigit()
                        .textSelection(.enabled)
                        .help("\(breakdown.totalBytes.formatted()) bytes on disk")
                } else {
                    Text("Unavailable").foregroundStyle(.secondary)
                }
            }

            if let breakdown, !breakdown.slices.isEmpty {
                chart(breakdown.slices)
            }
        }
        .task {
            // Skip intermediate selections when moving quickly through the sidebar.
            do {
                try await Task.sleep(for: .milliseconds(120))
                let storage = try await appVM.inspectorStorageBreakdown(for: selection)
                try Task.checkCancellation()
                breakdown = storage
                isLoading = false
            } catch {
                if !Task.isCancelled { isLoading = false }
            }
        }
    }

    private func chart(_ slices: [StorageBreakdown.Slice]) -> some View {
        let total = slices.reduce(0.0) { $0 + Double($1.bytes) }
        return VStack(spacing: 12) {
            Chart {
                ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                    SectorMark(
                        angle: .value("Bytes", slice.bytes),
                        innerRadius: .ratio(0.64)
                    )
                    .foregroundStyle(color(for: slice, at: index))
                }
            }
            .chartLegend(.hidden)
            .frame(width: 132, height: 132)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)

            VStack(spacing: 7) {
                ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                    let name = title(for: slice)
                    let size = slice.bytes.formatted(.byteCount(style: .binary))
                    let share = Double(slice.bytes) / total
                    let percent = share < 0.001
                        ? String(localized: "<0.1%")
                        : share.formatted(.percent.precision(.fractionLength(0 ... 1)))
                    HStack(spacing: 7) {
                        Circle()
                            .fill(color(for: slice, at: index))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 3)
                        Text(size).monospacedDigit()
                        Text(percent)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 41, alignment: .trailing)
                    }
                    .font(.callout)
                    .help("\(name) · \(slice.bytes.formatted()) bytes · \(percent)")
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func title(for slice: StorageBreakdown.Slice) -> String {
        switch slice.kind {
        case let .named(name): return name
        case .other:
            if case .database = selection { return String(localized: "Other schemas") }
            return String(localized: "Other objects")
        case .system: return String(localized: "System & other")
        }
    }

    private func color(for slice: StorageBreakdown.Slice, at index: Int) -> Color {
        switch slice.kind {
        case .named: return Self.colors[index]
        case .other: return .secondary.opacity(0.65)
        case .system: return .secondary.opacity(0.34)
        }
    }
}

private struct EditingColumn: Identifiable {
    let name: String
    var id: String { name }
}

private struct InspectorJSONPreview: View {
    let raw: String
    @State private var preview = "…"

    var body: some View {
        Text(preview)
            .task(id: raw) {
                preview = "…"
                if let formatted = await InspectorJSONFormatter.shared.preview(raw), !Task.isCancelled {
                    preview = formatted
                }
            }
    }
}

/// Serialize expensive Foundation work outside MainActor. Scrolling cancels
/// obsolete requests before they take a turn on this actor.
actor InspectorJSONFormatter {
    static let shared = InspectorJSONFormatter()

    func preview(_ raw: String) -> String? {
        guard !Task.isCancelled else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { return raw }
        guard !Task.isCancelled else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return raw }
        var lines = 0
        for i in data.indices where data[i] == 10 {
            lines += 1
            if lines == 6 { return String(decoding: data[..<i], as: UTF8.self) + "\n…" }
        }
        return String(decoding: data, as: UTF8.self)
    }
}

private struct RelationshipInspector: View {
    let relationship: ERDEdge

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Relationship")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(relationship.constraintName)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }

                detail("Cardinality") {
                    Text(relationship.cardinality == .oneToOne ? "One to one" : "Many to one")
                }
                detail("Referenced row") {
                    Text(relationship.isTargetOptional ? "Optional" : "Required")
                    if relationship.isTargetOptional {
                        Text("The foreign key allows a missing reference.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                detail("From · Foreign key") {
                    endpoint(relationship.sourceNodeID, columns: relationship.sourceColumns)
                }
                detail("To · Referenced key") {
                    endpoint(relationship.targetNodeID, columns: relationship.targetColumns)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .accessibilityIdentifier("diagram.relationshipInspector")
    }

    private func detail<Content: View>(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func endpoint(_ name: String, columns: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
                .font(.system(.body, design: .monospaced, weight: .medium))
            ForEach(columns, id: \.self) { column in
                Text(column)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)
    }
}

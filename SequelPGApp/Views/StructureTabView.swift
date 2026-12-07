import SwiftUI

/// Columns, indexes, constraints, triggers, and partitions of the selected
/// relation. Tables are editable: double-click a column's name, type, or
/// default to change it; the checkbox toggles NOT NULL; the bottom bar adds
/// and drops columns.
struct StructureTabView: View {
    @Environment(AppViewModel.self) var appVM
    @Environment(TableViewModel.self) var tableVM
    @Environment(NavigatorViewModel.self) var navigatorVM

    @State private var typePickerColumn: String?
    @State private var selectedColumnId: String?
    @State private var showAddColumn = false
    @State private var showCreateIndex = false
    @State private var dropConfirmColumn: ColumnInfo?
    @State private var dropConfirmIndex: IndexInfo?
    @State private var dropConfirmConstraint: ConstraintInfo?
    @State private var dropConfirmTrigger: TriggerInfo?

    @State private var editTrigger: TriggerInfo?
    @State private var triggerDatabase = ""
    @State private var triggerDraft = ""
    @State private var triggerError: String?
    @State private var savingTrigger = false
    @State private var savedTriggerID: String?

    private enum MetadataSection: String, CaseIterable {
        case indexes = "Indexes", constraints = "Constraints", triggers = "Triggers", partitions = "Partitions"
    }

    @State private var metadataSection = MetadataSection.indexes
    @State private var selectedIndexID: IndexInfo.ID?
    private let cellFont = Font.system(size: 12, weight: .regular, design: .monospaced)

    // Inline editing state
    @State private var editingField: CellEdit?

    private enum EditableField {
        case name, defaultValue, indexName
    }

    private struct CellEdit {
        let id = UUID()
        let tabID: UUID?
        let rowID: String
        let field: EditableField
    }

    private var isTable: Bool {
        navigatorVM.selectedObject?.type == .table
    }

    var body: some View {
        VStack(spacing: 0) {
            if let obj = navigatorVM.selectedObject, !tableVM.columns.isEmpty {
                header(for: obj)
                Divider()
                if isTable {
                    VSplitView {
                        VStack(spacing: 0) {
                            columnsSection
                            bottomBar
                        }
                        .frame(minHeight: 145, idealHeight: 340)
                        metadataPanel
                            .frame(minHeight: 100, idealHeight: 180)
                    }
                } else {
                    columnsSection
                }
            } else if appVM.isLoadingStructure {
                ProgressView("Loading Structure…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let obj = navigatorVM.selectedObject {
                ContentUnavailableView {
                    Label(obj.name, systemImage: obj.type.symbolName)
                } description: {
                    Text("A \(obj.type.displayName.lowercased()) has no columns to show. Open the Definition tab to see its source.")
                } actions: {
                    Button("Show Definition") { appVM.selectedTab = .definition }
                }
            } else {
                ContentUnavailableView {
                    Label("No Table Selected", systemImage: "tablecells")
                } description: {
                    Text("Choose a table or view in the sidebar to see its columns, indexes, constraints, and triggers.")
                }
            }
        }
        .disabled(appVM.structureChangeStatus == .applying)
        .background(Theme.bg)
        .onChange(of: appVM.activeTabId) { _, _ in
            cancelFieldEdit()
            typePickerColumn = nil
            selectedColumnId = nil
            selectedIndexID = nil
        }
        .onChange(of: selectedColumnId) { _, selection in
            if let edit = editingField, edit.field != .indexName, edit.rowID != selection {
                cancelFieldEdit(edit.id)
            }
        }
        .onChange(of: selectedIndexID) { _, selection in
            if let edit = editingField, edit.field == .indexName, edit.rowID != selection {
                cancelFieldEdit(edit.id)
            }
        }
        .onChange(of: metadataSection) { _, _ in cancelFieldEdit() }
        .sheet(isPresented: $showAddColumn) {
            AddColumnSheet { name, dataType, nullable, defaultValue, catalog in
                Task { await appVM.addColumn(name: name, dataType: dataType, nullable: nullable, defaultValue: defaultValue, catalogType: catalog) }
            }
        }
        .sheet(isPresented: $showCreateIndex) {
            if let object = navigatorVM.selectedObject {
                IndexCreateSheet(
                    schema: object.schema,
                    table: object.name,
                    availableColumns: tableVM.columns.map(\.name),
                    onCreate: { sql in
                        Task { await appVM.createIndex(sql: sql) }
                    }
                )
            }
        }
        .alert("Drop Column?", isPresented: .init(
            get: { dropConfirmColumn != nil },
            set: { if !$0 { dropConfirmColumn = nil } }
        )) {
            Button("Cancel", role: .cancel) { dropConfirmColumn = nil }
            Button("Drop", role: .destructive) {
                if let col = dropConfirmColumn {
                    dropConfirmColumn = nil
                    Task { await appVM.dropColumn(col.name) }
                }
            }
        } message: {
            Text("Column \u{201C}\(dropConfirmColumn?.name ?? "")\u{201D} and all its data will be permanently removed.")
        }
        .alert("Drop Index?", isPresented: .init(
            get: { dropConfirmIndex != nil },
            set: { if !$0 { dropConfirmIndex = nil } }
        )) {
            Button("Cancel", role: .cancel) { dropConfirmIndex = nil }
            Button("Drop", role: .destructive) {
                if let idx = dropConfirmIndex {
                    dropConfirmIndex = nil
                    Task { await appVM.dropIndex(idx) }
                }
            }
        } message: {
            Text("Index \u{201C}\(dropConfirmIndex?.name ?? "")\u{201D} will be permanently removed.")
        }
        .alert("Drop Constraint?", isPresented: .init(
            get: { dropConfirmConstraint != nil },
            set: { if !$0 { dropConfirmConstraint = nil } }
        )) {
            Button("Cancel", role: .cancel) { dropConfirmConstraint = nil }
            Button("Drop", role: .destructive) {
                if let c = dropConfirmConstraint {
                    dropConfirmConstraint = nil
                    Task { await appVM.dropConstraint(c) }
                }
            }
        } message: {
            Text("Constraint \u{201C}\(dropConfirmConstraint?.name ?? "")\u{201D} will be dropped.")
        }
        .sheet(item: $editTrigger) { trigger in
            DefinitionEditorSheet(title: "Edit Trigger", subtitle: triggerDatabase + " · " + trigger.schema + "." + trigger.table + " · " + trigger.name,
                                  database: triggerDatabase, original: trigger.actionStatement, draft: $triggerDraft,
                                  saving: savingTrigger, saveError: triggerError, cancel: { editTrigger = nil },
                                  save: { await saveTrigger(trigger) })
        }
        .alert("Drop Trigger?", isPresented: .init(
            get: { dropConfirmTrigger != nil },
            set: { if !$0 { dropConfirmTrigger = nil } }
        )) {
            Button("Cancel", role: .cancel) { dropConfirmTrigger = nil }
            Button("Drop", role: .destructive) {
                if let t = dropConfirmTrigger {
                    dropConfirmTrigger = nil
                    Task { await appVM.dropTrigger(t) }
                }
            }
        } message: {
            Text("Trigger \u{201C}\(dropConfirmTrigger?.name ?? "")\u{201D} will be dropped.")
        }
    }

    // MARK: - Header

    private func header(for obj: DBObject) -> some View {
        HStack(spacing: 10) {
            Image(systemName: obj.type.symbolName)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(obj.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(obj.type.displayName) in \(obj.schema)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 12) {
                if obj.type.hasQueryableContent {
                    Text(tableVM.rowCountLabel)
                }
                Text("\(tableVM.columns.count) columns")
                if !tableVM.partitions.isEmpty {
                    Text("partitioned")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Columns Section

    private var columnsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Columns", count: tableVM.columns.count) {
                if appVM.structureChangeTab == appVM.activeTabId, let status = appVM.structureChangeStatus {
                    HStack(spacing: 5) {
                        switch status {
                        case .applying:
                            ProgressView().controlSize(.small)
                            Text("Applying change…")
                        case .applied: Label("Change applied", systemImage: "checkmark.circle")
                        case .failed: Label("Change failed", systemImage: "exclamationmark.circle")
                        case .refreshFailed: Text("Applied · refresh failed")
                        }
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                } else if isTable {
                    Text("Double-click to edit · Return to save · Esc to cancel")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            Table(tableVM.columns, selection: $selectedColumnId) {
                TableColumn("#") { col in
                    Text("\(col.ordinalPosition)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .width(min: 28, ideal: 36, max: 44)

                TableColumn("Name") { col in
                    HStack(spacing: 4) {
                        if col.isPrimaryKey {
                            Image(systemName: "key.fill")
                                .font(.caption2)
                                .foregroundStyle(Theme.amber)
                                .help("Primary key")
                        }
                        editableCell(column: col, field: .name, value: col.name)
                    }
                }
                .width(min: 120, ideal: 200)

                TableColumn("Type") { col in
                    if isTable {
                        Button {
                            cancelFieldEdit()
                            selectedColumnId = col.id
                            typePickerColumn = col.id
                        } label: {
                            HStack(spacing: 4) {
                                Text(col.formattedDataType).font(cellFont).lineLimit(1)
                                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Choose type for " + col.name)
                        .help("Choose a PostgreSQL type")
                        .popover(isPresented: Binding(get: { typePickerColumn == col.id }, set: { if !$0 { typePickerColumn = nil } })) {
                            StructureTypePicker(current: col.formattedDataType, load: appVM.columnTypeCatalog) { type, custom in
                                let tab = appVM.activeTabId
                                typePickerColumn = nil
                                Task {
                                    guard appVM.activeTabId == tab else { return }
                                    await appVM.changeColumnType(columnName: col.name, newType: type, catalogType: custom)
                                }
                            }
                        }
                    } else {
                        Text(col.formattedDataType).font(cellFont)
                    }
                }
                .width(min: 100, ideal: 150)

                TableColumn("Nullable") { col in
                    if isTable {
                        Toggle("Nullable", isOn: Binding(
                            get: { col.isNullable },
                            set: { newValue in
                                Task { await appVM.toggleColumnNullable(columnName: col.name, nullable: newValue) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .help(col.isNullable ? "Allows NULL — click to add NOT NULL" : "NOT NULL — click to allow NULL")
                    } else {
                        Text(col.isNullable ? "Yes" : "No")
                            .foregroundStyle(.secondary)
                    }
                }
                .width(min: 56, ideal: 64, max: 80)

                TableColumn("Default") { col in
                    editableCell(column: col, field: .defaultValue, value: col.columnDefault ?? "",
                                 displayValue: col.displayedDefault)
                        .help(col.columnDefault ?? "")
                }
                .width(min: 100, ideal: 180)

                TableColumn("Length") { col in
                    if let len = col.characterMaximumLength {
                        Text("\(len)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else {
                        Text("")
                    }
                }
                .width(min: 50, ideal: 60, max: 80)
            }
            .font(cellFont)
            .tableStyle(.bordered(alternatesRowBackgrounds: true))
            .contextMenu(forSelectionType: String.self) { ids in
                if isTable, let id = ids.first, let col = tableVM.columns.first(where: { $0.id == id }) {
                    Button("Drop Column \u{201C}\(col.name)\u{201D}…", role: .destructive) {
                        dropConfirmColumn = col
                    }
                }
            }
        }
    }

    // MARK: - Indexes

    private func sectionLabel(_ section: MetadataSection) -> String {
        let count: Int
        switch section {
        case .indexes: count = tableVM.indexes.count
        case .constraints: count = tableVM.constraints.count
        case .triggers: count = tableVM.triggers.count
        case .partitions: count = tableVM.partitions.count
        }
        return "\(section.rawValue) (\(count))"
    }

    private func sectionPicker(_ sections: [MetadataSection]) -> some View {
        Picker("Table details", selection: $metadataSection) {
            ForEach(sections, id: \.self) { section in
                Text(sectionLabel(section)).tag(section)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
    }

    private var metadataPanel: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                sectionPicker(MetadataSection.allCases)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                    GridRow { sectionButton(.indexes); sectionButton(.constraints) }
                    GridRow { sectionButton(.triggers); sectionButton(.partitions) }
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
            Divider()
            if metadataSection == .indexes {
                Table(tableVM.indexes, selection: $selectedIndexID) {
                    TableColumn("Name") { index in
                        editorCell(rowID: index.id, field: .indexName, value: index.name,
                                   select: { selectedIndexID = index.id }) { name in
                            await appVM.renameIndex(index, to: name)
                            if selectedIndexID == index.id,
                               let renamed = tableVM.indexes.first(where: { $0.name == name && $0.table == index.table && $0.schema == index.schema }) {
                                selectedIndexID = renamed.id
                            }
                        }
                        .help("Double-click to rename index")
                    }
                    .width(min: 160, ideal: 260)
                    TableColumn("Columns") { Text($0.columns.joined(separator: ", ")) }
                    TableColumn("Method") { Text($0.method) }
                    .width(min: 65, ideal: 85, max: 110)
                    TableColumn("Attributes") { index in
                        Text([index.isPrimary ? "Primary" : (index.isUnique ? "Unique" : ""), index.isPartial ? "Partial" : ""]
                            .filter { !$0.isEmpty }.joined(separator: ", "))
                    }
                }
                .font(cellFont)
                .tableStyle(.bordered(alternatesRowBackgrounds: true))
                .overlay {
                    if tableVM.indexes.isEmpty { emptyNote("No indexes.") }
                }
                if let index = tableVM.indexes.first(where: { $0.id == selectedIndexID }) {
                    Divider()
                    ScrollView(.horizontal) {
                        Text(index.definition)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize()
                            .padding(6)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                BottomBar {
                    Button { showCreateIndex = true } label: { Image(systemName: "plus") }
                        .help("Create a new index")
                        .accessibilityLabel("New Index")
                    let selected = tableVM.indexes.first { $0.id == selectedIndexID }
                    Button { dropConfirmIndex = selected } label: { Image(systemName: "minus") }
                        .disabled(selected?.isPrimary != false)
                        .help("Drop the selected index")
                        .accessibilityLabel("Drop index")
                    Spacer()
                    if let index = tableVM.indexes.first(where: { $0.id == selectedIndexID }) {
                        Button("Copy SQL") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(index.definition, forType: .string)
                        }
                    }
                }
                .buttonStyle(.borderless)
            } else {
                ScrollView {
                    VStack(alignment: .leading) {
                        switch metadataSection {
                        case .constraints: constraintsSection
                        case .triggers: triggersSection
                        case .partitions: partitionsSection
                        case .indexes: EmptyView()
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func sectionButton(_ section: MetadataSection) -> some View {
        Button(sectionLabel(section)) { metadataSection = section }
            .buttonStyle(.borderless)
            .foregroundStyle(metadataSection == section ? Color.accentColor : .secondary)
            .accessibilityAddTraits(metadataSection == section ? .isSelected : [])
    }

    // MARK: - Constraints

    private var constraintsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader("Constraints", count: tableVM.constraints.count)
            if tableVM.constraints.isEmpty {
                emptyNote("No constraints.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(tableVM.constraints) { c in
                        detailRow(
                            icon: constraintIcon(c.kind),
                            iconColor: constraintColor(c.kind),
                            title: c.name,
                            subtitle: c.definition,
                            tags: { Tag(c.kind.rawValue, color: constraintColor(c.kind)) },
                            trailing: {
                                if c.kind != .primaryKey {
                                    dropButton("Drop constraint") { dropConfirmConstraint = c }
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Triggers

    private var triggersSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader("Triggers", count: tableVM.triggers.count)
            if tableVM.triggers.isEmpty {
                emptyNote("No triggers.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(tableVM.triggers) { t in
                        detailRow(
                            icon: t.isDisabled ? "bolt.slash" : "bolt.fill",
                            iconColor: t.isDisabled ? .secondary : Theme.amber,
                            title: t.name,
                            subtitle: t.actionStatement,
                            tags: {
                                Tag(t.timing, color: .secondary)
                                Tag(t.event, color: Theme.rose)
                                if t.isDisabled { Tag("disabled", color: .secondary) }
                            },
                            trailing: {
                                if savedTriggerID == t.id { Image(systemName: "checkmark.circle").help("Trigger saved") }
                                Button {
                                    triggerDatabase = navigatorVM.connectedDatabase
                                    triggerDraft = t.actionStatement
                                    triggerError = nil
                                    savedTriggerID = nil
                                    editTrigger = t
                                } label: {
                                    Label("Edit Trigger", systemImage: "pencil")
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .disabled(!t.canReplace)
                                .help(t.canReplace ? "Edit trigger definition" : "Editing requires an ordinary trigger on its owning table and PostgreSQL 14 or later.")
                                Button {
                                    Task { await appVM.setTriggerEnabled(t, enabled: t.isDisabled) }
                                } label: {
                                    Image(systemName: t.isDisabled ? "play.fill" : "pause.fill")
                                }
                                .buttonStyle(.borderless)
                                .help(t.isDisabled ? "Enable trigger" : "Disable trigger")
                                dropButton("Drop trigger") { dropConfirmTrigger = t }
                            }
                        )
                    }
                }
            }
        }
    }

    private func saveTrigger(_ trigger: TriggerInfo) async {
        guard !savingTrigger else { return }
        savingTrigger = true
        defer { savingTrigger = false }
        do {
            try await appVM.dbClient.replaceTrigger(trigger, inDatabase: triggerDatabase, definition: triggerDraft)
        } catch {
            triggerError = error.localizedDescription
            return
        }
        editTrigger = nil
        do {
            let updated = try await appVM.dbClient.listTriggers(schema: trigger.schema, table: trigger.table)
            if navigatorVM.connectedDatabase == triggerDatabase, navigatorVM.selectedObject?.schema == trigger.schema,
               navigatorVM.selectedObject?.name == trigger.table {
                tableVM.triggers = updated
                savedTriggerID = trigger.id
            }
        } catch {
            appVM.errorMessage = "Trigger saved. Could not reload triggers: " + error.localizedDescription
        }
    }

    // MARK: - Partitions

    private var partitionsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader("Partitions", count: tableVM.partitions.count)
            LazyVStack(spacing: 0) {
                ForEach(tableVM.partitions) { p in
                    detailRow(
                        icon: "rectangle.split.3x1",
                        iconColor: .secondary,
                        title: p.name,
                        subtitle: nil,
                        tags: { EmptyView() },
                        trailing: { EmptyView() }
                    )
                }
            }
        }
    }

    // MARK: - Row helpers

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
    }

    private func detailRow<Tags: View, Trailing: View>(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String?,
        @ViewBuilder tags: () -> Tags,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .font(.system(size: 12))
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(.body, design: .monospaced).weight(.medium))
                        .textSelection(.enabled)
                    tags()
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                trailing()
            }
            .controlSize(.small)
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func dropButton(_ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    private func constraintIcon(_ kind: ConstraintInfo.Kind) -> String {
        switch kind {
        case .primaryKey: return "key.fill"
        case .foreignKey: return "link"
        case .unique: return "lock.fill"
        case .check: return "checkmark.shield"
        case .exclude: return "nosign"
        }
    }

    private func constraintColor(_ kind: ConstraintInfo.Kind) -> Color {
        switch kind {
        case .primaryKey: return Theme.amber
        case .foreignKey: return Theme.cyan
        case .unique: return Theme.amber
        case .check: return .green
        case .exclude: return Theme.rose
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        BottomBar {
            Button {
                showAddColumn = true
            } label: {
                Image(systemName: "plus")
            }
            .help("Add a column")
            .accessibilityLabel("Add column")

            Button {
                if let id = selectedColumnId,
                   let col = tableVM.columns.first(where: { $0.id == id })
                {
                    dropConfirmColumn = col
                }
            } label: {
                Image(systemName: "minus")
            }
            .disabled(selectedColumnId == nil)
            .help("Drop the selected column")
            .accessibilityLabel("Drop column")

            Spacer()
        }
        .buttonStyle(.borderless)
    }

    // MARK: - Inline Editing

    @ViewBuilder
    private func editableCell(
        column: ColumnInfo, field: EditableField, value: String, displayValue: String? = nil
    ) -> some View {
        editorCell(rowID: column.id, field: field, value: value, displayValue: displayValue,
                   select: { selectedColumnId = column.id }) { newValue in
            switch field {
            case .name: await appVM.renameColumn(oldName: column.name, newName: newValue)
            case .defaultValue: await appVM.changeColumnDefault(columnName: column.name, newDefault: newValue)
            case .indexName: break
            }
        }
    }

    @ViewBuilder
    private func editorCell(rowID: String, field: EditableField, value: String, displayValue: String? = nil,
                            select: @escaping () -> Void, save: @escaping (String) async -> Void) -> some View {
        if isTable,
           let edit = editingField,
           edit.rowID == rowID,
           edit.field == field {
            StructureCellEditor(value: value, submit: { draft in
                guard edit.id == editingField?.id, edit.tabID == appVM.activeTabId else { return }
                let newValue = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                cancelFieldEdit(edit.id)
                guard newValue != value, !newValue.isEmpty || field == .defaultValue else { return }
                Task { @MainActor in
                    guard edit.tabID == appVM.activeTabId else { return }
                    await save(newValue)
                }
            }, cancel: { cancelFieldEdit(edit.id) })
            .id(edit.id)
        } else {
            Text(displayValue ?? (value.isEmpty ? "—" : value))
                .font(cellFont)
                .foregroundStyle(value.isEmpty ? .tertiary : .primary)
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard isTable else { return }
                    select()
                    editingField = CellEdit(tabID: appVM.activeTabId, rowID: rowID, field: field)
                }
        }
    }

    private func cancelFieldEdit(_ id: UUID? = nil) {
        if let id, editingField?.id != id {
            return
        }
        editingField = nil
    }
}

private struct StructureTypePicker: View {
    let current: String
    let creating: Bool
    let load: () async throws -> [DBObject]
    let apply: (String, DBObject?) -> Void
    @State private var search = ""
    @State private var draft: String
    @State private var custom: DBObject?
    @State private var catalog: [DBObject] = []
    @State private var catalogError: String?
    @Environment(\.dismiss) private var dismiss

    init(current: String, creating: Bool = false, load: @escaping () async throws -> [DBObject], apply: @escaping (String, DBObject?) -> Void) {
        self.creating = creating
        self.current = current
        self.load = load
        self.apply = apply
        _draft = State(initialValue: current)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search types", text: $search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(PGTypeSuggestions.column.filter {
                        (creating || ($0 != "serial" && $0 != "bigserial")) && (search.isEmpty || $0.localizedCaseInsensitiveContains(search))
                    }, id: \.self) { type in
                        option(type, object: nil)
                    }
                    ForEach(catalog.filter { search.isEmpty || ($0.schema + "." + $0.name).localizedCaseInsensitiveContains(search) }) { type in
                        option(type.schema + "." + type.name, object: type)
                    }
                }
            }
            .frame(height: 165)
            if let catalogError { Text(catalogError).font(.caption).foregroundStyle(.secondary) }
            Divider()
            TextField("Type and optional parameters", text: Binding(get: { draft }, set: { draft = $0; custom = nil }))
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(creating ? "Choose" : "Apply") { apply(draft, custom) }
                    .keyboardShortcut(.defaultAction)
                    .disabled((custom == nil && !isValidTypeName(draft)) || draft == current)
            }
        }
        .padding(12)
        .frame(width: 288)
        .task {
            do { catalog = try await load() }
            catch { if !Task.isCancelled { catalogError = error.localizedDescription } }
        }
    }

    private func option(_ name: String, object: DBObject?) -> some View {
        Button { draft = name; custom = object } label: {
            HStack {
                Text(name)
                Spacer()
                if name == draft { Image(systemName: "checkmark") }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A field exists only for the cell being edited. Let AppKit keep the draft
/// until Return, so typing does not invalidate the two tables.
private struct StructureCellEditor: NSViewRepresentable {
    let value: String
    let submit: (String) -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = Field(string: value)
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.editor = self
    }

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
                self.selectText(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var editor: StructureCellEditor
        init(_ editor: StructureCellEditor) { self.editor = editor }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)): editor.submit(textView.string)
            case #selector(NSResponder.cancelOperation(_:)): editor.cancel()
            default: return false
            }
            return true
        }
    }
}

// MARK: - Add Column Sheet

struct AddColumnSheet: View {
    @Environment(AppViewModel.self) private var appVM
    let onAdd: (String, String, Bool, String, DBObject?) -> Void
    @State private var chooseType = false
    @State private var catalogType: DBObject?
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var dataType = "text"
    @State private var nullable = true
    @State private var defaultValue = ""

    private var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !dataType.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Add Column")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 18)

            Form {
                TextField("Name", text: $name)
                    .font(.system(.body, design: .monospaced))
                LabeledContent("Type") {
                    Button { chooseType = true } label: {
                        HStack { Text(dataType).font(.system(.body, design: .monospaced)); Image(systemName: "chevron.down") }
                    }
                    .accessibilityLabel("Choose column type")
                    .popover(isPresented: $chooseType) {
                        StructureTypePicker(current: dataType, creating: true, load: appVM.columnTypeCatalog) { type, custom in
                            dataType = type
                            catalogType = custom
                            chooseType = false
                        }
                    }
                }
                Toggle("Allows NULL", isOn: $nullable)
                TextField("Default", text: $defaultValue, prompt: Text("expression, e.g. now()"))
                    .font(.system(.body, design: .monospaced))
            }
            .formStyle(.grouped)
            .frame(height: 210)

            SheetButtonBar(confirmTitle: "Add", confirmDisabled: !canAdd) {
                dismiss()
            } onConfirm: {
                onAdd(
                    name.trimmingCharacters(in: .whitespaces),
                    dataType.trimmingCharacters(in: .whitespaces),
                    nullable,
                    defaultValue.trimmingCharacters(in: .whitespaces), catalogType
                )
                dismiss()
            }
        }
        .frame(width: 440)
    }
}

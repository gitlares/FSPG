import SwiftUI

/// Source/DDL of the selected object with syntax highlighting. Tables
/// reconstruct their CREATE TABLE; views, functions, types, and the rest show
/// their catalog definition.
struct ObjectDefinitionView: View {
    @Environment(AppViewModel.self) var appVM
    @Environment(NavigatorViewModel.self) var navigatorVM
    @Environment(EditorPreference.self) var editorPreference

    @State private var ddlText: String = ""
    @State private var isLoading = false

    @State private var loadedObject: DBObject?
    @State private var editTarget: DBObject?
    @State private var editDatabase = ""
    @State private var draft = ""
    @State private var original = ""
    @State private var saving = false
    @State private var saveError: String?
    @State private var saved = false

    var body: some View {
        VStack(spacing: 0) {
            if let obj = navigatorVM.selectedObject {
                header(for: obj)
                Divider()

                if isLoading {
                    ProgressView("Loading definition…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if ddlText.isEmpty {
                    ContentUnavailableView {
                        Label("No Definition", systemImage: "doc.text")
                    } description: {
                        Text("PostgreSQL did not return a definition for this object.")
                    }
                } else {
                    SQLSyntaxView(text: ddlText, font: editorPreference.editorFont)
                }
            } else {
                ContentUnavailableView {
                    Label("No Object Selected", systemImage: "doc.text")
                } description: {
                    Text("Choose a table, view, function, or any other object in the sidebar to see its definition.")
                }
            }
        }
        .background(Theme.bg)
        .sheet(item: $editTarget) { object in
            DefinitionEditorSheet(title: "Edit " + object.type.displayName, subtitle: editDatabase + " · " + object.schema + "." + object.name,
                                  database: editDatabase, original: original, draft: $draft, saving: saving, saveError: saveError,
                                  cancel: { editTarget = nil }, save: { await save(object) })
        }
        .task(id: [navigatorVM.connectedDatabase, navigatorVM.selectedObject?.id ?? ""]) {
            await loadDDL()
        }
    }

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

            HStack(spacing: 8) {
                Button {
                    Task { await loadDDL() }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .labelStyle(.iconOnly)
                .disabled(isLoading)
                .help("Reload the definition")

                if saved { Label("Saved", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                if [.function, .triggerFunction, .procedure].contains(obj.type) {
                    Button("Edit…") {
                        original = ddlText
                        draft = ddlText
                        editDatabase = navigatorVM.connectedDatabase
                        saveError = nil
                        editTarget = obj
                    }
                    .disabled(isLoading || loadedObject != obj || !ddlText.hasPrefix("CREATE OR REPLACE "))
                }
                if appVM.isRunnable(obj) {
                    Button {
                        appVM.functionRunTarget = obj
                    } label: {
                        Label(obj.type == .procedure ? "Call…" : "Run…", systemImage: "play.fill")
                    }
                    .help(obj.type == .procedure ? "Call this procedure" : "Run this function")
                }

                Button("Open in Query Editor") {
                    editInQuery()
                }
                .disabled(ddlText.isEmpty || isLoading)
                .help("Copy the definition into the SQL editor")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func loadDDL() async {
        loadedObject = nil
        saved = false
        let database = navigatorVM.connectedDatabase
        guard let obj = navigatorVM.selectedObject else {
            ddlText = ""
            return
        }
        isLoading = true
        let result: String
        do {
            result = try await appVM.dbClient.getObjectDDL(schema: obj.schema, name: obj.name, type: obj.type)
        } catch {
            result = "-- Error loading definition: \(error.localizedDescription)"
        }
        guard !Task.isCancelled, database == navigatorVM.connectedDatabase, obj == navigatorVM.selectedObject else { return }
        ddlText = result
        loadedObject = obj
        isLoading = false
    }

    private func save(_ object: DBObject) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let definition = try await appVM.dbClient.replaceRoutine(object, inDatabase: editDatabase, original: original, draft: draft)
            if navigatorVM.selectedObject == object, navigatorVM.connectedDatabase == editDatabase {
                ddlText = definition
                saved = true
            }
            editTarget = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func editInQuery() {
        appVM.queryVM.queryText = ddlText
        appVM.selectedTab = .query
    }
}


struct DefinitionEditorSheet: View {
    @Environment(NavigatorViewModel.self) private var navigatorVM
    @Environment(EditorPreference.self) private var editorPreference
    let title: String
    let subtitle: String
    let database: String
    let original: String
    @Binding var draft: String
    let saving: Bool
    let saveError: String?
    let cancel: () -> Void
    let save: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Text(subtitle).foregroundStyle(.secondary)
            SQLEditorView(text: $draft, completionMetadata: .init(schemas: navigatorVM.schemas(for: database), tables: navigatorVM.allLoadedTables, columns: []),
                          autocompleteWhileTyping: editorPreference.autocompleteWhileTyping, font: editorPreference.editorFont)
                .disabled(saving)
            if let saveError { Text(saveError).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if saving { ProgressView().controlSize(.small); Text("Saving…") }
                Spacer()
                Button("Cancel") { cancel() }.disabled(saving)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(saving || draft == original || draft.isEmpty)
            }
        }
        .padding().frame(minWidth: 620, minHeight: 380)
        .interactiveDismissDisabled(saving || draft != original)
    }
}

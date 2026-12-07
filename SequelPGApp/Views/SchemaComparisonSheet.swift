import SwiftUI

struct SchemaComparisonSheet: View {
    private struct Endpoint: Equatable {
        var id: UUID?
        var database = ""
        var schema = "public"
    }

    @Environment(AppViewModel.self) private var appVM
    @Environment(ConnectionListViewModel.self) private var connections
    @Environment(\.dismiss) private var dismiss
    @State private var source = Endpoint()
    @State private var destination = Endpoint()
    @State private var differences: [SchemaDifference]?
    @State private var expanded: Set<SchemaDifference.ID> = []
    @State private var expected: [String: ComparedTable] = [:]
    @State private var selection: Set<SchemaDifference.ID> = []
    @State private var busy = false
    @State private var confirming = false
    @State private var message = ""

    private var profiles: [ConnectionProfile] { appVM.transferProfiles(connections) }
    private var selected: [SchemaDifference] { (differences ?? []).filter { selection.contains($0.id) } }

    private var canApply: Bool { !selected.isEmpty && selected.allSatisfy { $0.canApply(with: selection) } }

    private var planStatus: String {
        guard !selection.isEmpty else { return "Draft · No changes selected" }
        let missing = Set(selected.flatMap(\.requiredReferences)).subtracting(selection).count
        let manual = selected.contains { !$0.manualReferences.isEmpty }
        if missing > 0 {
            return "Draft · \(missing) missing " + (missing == 1 ? "dependency" : "dependencies")
                + (manual ? " · Manual migration required" : "")
        }
        if manual { return "Draft · Manual migration required" }
        return "Ready to apply · \(selection.count) " + (selection.count == 1 ? "change" : "changes")
    }

    private var preview: String {
        let statements = SchemaDifference.migrationSQL(for: selected)
        guard !statements.isEmpty else { return "Select changes to preview their SQL." }
        let path = "SET LOCAL search_path = pg_catalog, " + quoteIdent(destination.schema) + ", pg_temp"
        return (["BEGIN", path] + statements + ["COMMIT"]).map { $0 + ";" }.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Compare Schemas").font(.headline)
            HStack(alignment: .top, spacing: 20) {
                endpoint("Source", $source)
                endpoint("Destination", $destination)
            }
            .disabled(busy)
            Text("Compares tables, columns, indexes and table constraints. Other objects, physical settings and row data are outside this comparison.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            if let differences {
                if differences.isEmpty {
                    Text("No differences in the compared definitions.").frame(maxHeight: .infinity)
                } else {
                    VSplitView {
                        List(differences) { change in
                            HStack(alignment: .top) {
                                Toggle("Include " + change.id.table + "." + change.id.name, isOn: Binding(get: { selection.contains(change.id) }, set: { on in
                                    if on {
                                        selection.insert(change.id)
                                        if change.sourceKey != nil || change.destinationKey != nil { expanded.insert(change.id) }
                                    } else { selection.remove(change.id) }
                                })).labelsHidden().toggleStyle(.checkbox).disabled(change.statements.isEmpty)
                                VStack(alignment: .leading, spacing: 4) {
                                    Button {
                                        if expanded.contains(change.id) { expanded.remove(change.id) }
                                        else { expanded.insert(change.id) }
                                    } label: {
                                        HStack {
                                            Image(systemName: expanded.contains(change.id) ? "chevron.down" : "chevron.right")
                                                .font(.caption)
                                            Text(change.id.kind + " · " + (change.id.kind == "Table" ? change.id.table : change.id.table + "." + change.id.name))
                                            Spacer()
                                            Text(change.status).foregroundStyle(.secondary)
                                        }.frame(maxWidth: .infinity, minHeight: 24, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    if expanded.contains(change.id) {
                                        if let before = change.destinationKey?.columns, let after = change.sourceKey?.columns, before != after {
                                            Text(before.map(quoteIdent).joined(separator: ", ") + " → " + after.map(quoteIdent).joined(separator: ", "))
                                                .font(.system(.body, design: .monospaced).bold()).textSelection(.enabled)
                                        }
                                        Text("Current destination: " + (change.destination ?? "Absent")).textSelection(.enabled)
                                        Text("Proposed from source: " + (change.source ?? "Absent")).textSelection(.enabled)
                                        if change.sourceKey != nil || change.destinationKey != nil { keyReferences(change) }
                                        if change.statements.isEmpty { Text("Manual migration required.").foregroundStyle(.secondary) }
                                    }
                                }
                            }
                        }.frame(minHeight: 90)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(planStatus).font(.headline)
                            Text("Destination: " + label(destination)).font(.caption).foregroundStyle(.secondary)
                            Divider()
                            ScrollView([.vertical, .horizontal]) {
                                Text(preview).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            }
                        }.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .frame(minHeight: 95)

                    }
                }
            } else { Spacer() }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Close") { dismiss() }
                Button("Compare") { run(apply: false) }
                    .disabled(source.id == nil || destination.id == nil || [source.database, destination.database, source.schema, destination.schema].contains(""))
                Button("Apply Selected…") { confirming = true }.disabled(!canApply)
            }
        }
        .padding().frame(minWidth: 700, idealWidth: 800, minHeight: 520, idealHeight: 620)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear {
            if let profile = appVM.liveConnection?.profile ?? profiles.first {
                source.id = profile.id
                destination.id = profile.id
            }
        }
        .onChange(of: source) { _, _ in reset() }
        .onChange(of: destination) { _, _ in reset() }
        .alert("Apply \(selected.count) changes to the destination?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Apply", role: .destructive) { run(apply: true) }
        } message: {
            Text("\(label(destination))\nThe reviewed statements run in one transaction.")
        }
    }

    @ViewBuilder
    private func keyReferences(_ change: SchemaDifference) -> some View {
        let refs = change.destinationKey?.references ?? []
        let incoming = change.sourceKey?.references ?? []
        if refs.isEmpty && incoming.isEmpty {
            Text("No referencing foreign keys.").foregroundStyle(.secondary)
        } else {
            ForEach(Array(refs.enumerated()), id: \.offset) { _, ref in
                Text("Destination reference: " + ref.label(schema: destination.schema)).textSelection(.enabled)
            }
            ForEach(Array(incoming.enumerated()), id: \.offset) { _, ref in
                Text("Source reference: " + ref.label(schema: source.schema)).textSelection(.enabled)
            }
        }
        ForEach(Array(change.manualReferences.enumerated()), id: \.offset) { _, ref in
            Text("Manual migration required for " + ref.label(schema: destination.schema))
                .foregroundStyle(.orange)
        }
        if !change.requiredReferences.isSubset(of: selection) {
            Text("Include the dependent foreign key changes before applying.").foregroundStyle(.secondary)
        }
        if !change.related.isEmpty {
            let pending = change.related.subtracting(selection)
            let names = pending.map { $0.table + "." + $0.name }.sorted()
            if let first = names.first {
                Button(names.count == 1 ? "Include " + first : "Include \(names.count) related changes") {
                    selection.insert(change.id)
                    selection.formUnion(pending)
                }.disabled(change.statements.isEmpty)
                if names.count > 1 {
                    Text(names.joined(separator: ", ")).font(.caption).textSelection(.enabled)
                }
            } else {
                Text("Related changes included").foregroundStyle(.secondary)
            }
        }
    }

    private func endpoint(_ title: String, _ value: Binding<Endpoint>) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            Picker("Connection", selection: value.id) {
                Text("Choose…").tag(nil as UUID?)
                ForEach(profiles) { profile in
                    Text("\(profile.name) (\(profile.host):\(profile.port))").tag(Optional(profile.id))
                }
            }.onChange(of: value.wrappedValue.id) { _, id in
                value.wrappedValue.database = profiles.first { $0.id == id }?.database ?? ""
            }
            LabeledContent("Database") { TextField("Database name", text: value.database) }
            LabeledContent("Schema") {
                TextField("Schema name", text: value.schema)
                SchemaChooser(selection: value.schema) {
                    guard let profile = profiles.first(where: { $0.id == value.wrappedValue.id }) else { return [] }
                    let connection = appVM.transferConnection(profile, database: value.wrappedValue.database, connections: connections)
                    return try await appVM.comparisonSchemas(connection)
                }.disabled(value.wrappedValue.database.isEmpty)
            }
        }
    }

    private func label(_ endpoint: Endpoint) -> String {
        let profile = profiles.first { $0.id == endpoint.id }
        return "\(profile?.host ?? ""):\(profile?.port ?? 5432) / \(endpoint.database) / \(endpoint.schema)"
    }

    private func reset() {
        differences = nil
        expected = [:]
        selection.removeAll()
        expanded.removeAll()
        message = ""
    }

    private func run(apply: Bool) {
        guard !busy, let src = profiles.first(where: { $0.id == source.id }),
              let dst = profiles.first(where: { $0.id == destination.id }) else { return }
        let target = appVM.transferConnection(dst, database: destination.database, connections: connections)
        let origin = appVM.transferConnection(src, database: source.database, connections: connections)
        let planned = selected
        busy = true
        message = ""
        Task {
            do {
                if apply {
                    try await appVM.applyComparison(planned, to: target, schema: destination.schema, expected: expected)
                    reset()
                    message = "Applied \(planned.count) changes. Compare again to refresh."
                } else {
                    reset()
                    async let left = appVM.comparisonCatalog(origin, schema: source.schema)
                    async let right = appVM.comparisonCatalog(target, schema: destination.schema)
                    let (a, b) = try await (left, right)
                    expected = b
                    let schema = destination.schema
                    differences = await Task.detached(priority: .userInitiated) {
                        SchemaDifference.compare(source: a, destination: b, schema: schema)
                    }.value
                }
            } catch {
                reset()
                message = error.localizedDescription
            }
            busy = false
        }
    }
}

private struct SchemaChooser: View {
    @Binding var selection: String
    let load: () async throws -> [String]
    @State private var open = false
    @State private var schemas: [String]?
    @State private var error: String?

    var body: some View {
        Button { open = true } label: { Image(systemName: "list.bullet") }
            .accessibilityLabel("Choose schema").help("List schemas in this database")
            .popover(isPresented: $open) {
                Group {
                    if let error { Text(error) }
                    else if let schemas {
                        if schemas.isEmpty { Text("No schemas available.") }
                        else {
                            List(schemas, id: \.self) { name in
                                Button(name) { selection = name; open = false }.buttonStyle(.plain)
                            }
                        }
                    } else { ProgressView() }
                }
                .padding(8).frame(width: 240, height: 180)
                .task {
                    schemas = nil
                    error = nil
                    do { schemas = try await load() }
                    catch { self.error = error.localizedDescription }
                }
            }
    }
}

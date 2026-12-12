import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CSVImportSheet: View {
    @Environment(AppViewModel.self) private var appVM
    @Environment(\.dismiss) private var dismiss

    let target: CSVImportTarget

    @State private var file: URL?
    @State private var delimiter = CSVDelimiter.comma
    @State private var hasHeader = true
    @State private var useTransaction = true
    @State private var mode = CSVImportMode.insert
    @State private var preview: Preview?
    @State private var mapping: [String?] = []
    @State private var matchColumns: Set<String> = []
    @State private var importTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var result: CSVImportResult?
    @State private var isCancelling = false

    private struct PreviewInput: Equatable {
        let file: URL
        let delimiter: CSVDelimiter
        let hasHeader: Bool
    }

    private struct Preview {
        let input: PreviewInput
        let header: [String?]?
        let sample: [String?]?
        var fieldCount: Int { header?.count ?? sample?.count ?? 0 }
    }

    private var previewInput: PreviewInput? {
        file.map { PreviewInput(file: $0, delimiter: delimiter, hasHeader: hasHeader) }
    }

    private var request: CSVImportRequest? {
        guard let preview, previewInput == preview.input, !mapping.isEmpty else { return nil }
        return CSVImportRequest(
            file: preview.input.file,
            delimiter: preview.input.delimiter,
            expectedHeader: preview.header,
            database: target.database,
            table: target.table,
            mode: mode,
            mapping: mapping,
            matchColumns: mapping.compactMap { $0 }.filter { matchColumns.contains($0) },
            useTransaction: useTransaction
        )
    }

    private var requestError: String? {
        guard let request else { return nil }
        do {
            try request.validate()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Import CSV").font(.headline)
                    Text("\(target.database) / \(target.table.schema).\(target.table.name)")
                        .font(.subheadline.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
            }
            .padding(16)
            Divider()

            if let result {
                completionView(result)
            } else {
                options
                    .disabled(importTask != nil)
                mappingView
                    .disabled(importTask != nil)
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], 16)
            }

            Divider()
            footer
                .padding(16)
        }
        .frame(width: 700, height: 540)
        .task(id: previewInput) { await loadPreview() }
        .onDisappear { importTask?.cancel() }
    }

    private var options: some View {
        Form {
            LabeledContent("File") {
                HStack {
                    Text(file?.lastPathComponent ?? "No file selected")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button("Choose…", action: chooseFile)
                }
            }
            Picker("Mode", selection: $mode) {
                ForEach(CSVImportMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Delimiter", selection: $delimiter) {
                ForEach(CSVDelimiter.allCases) { Text($0.title).tag($0) }
            }
            Toggle("First row contains column names", isOn: $hasHeader)
            LabeledContent {
                Toggle("Use a single transaction", isOn: $useTransaction)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
            } label: {
                Text("Use a single transaction")
                Text(useTransaction
                     ? "Roll back all changes if any row fails."
                     : "Rows saved before an error or cancellation are kept.")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var mappingView: some View {
        if let preview, preview.input == previewInput {
            VStack(alignment: .leading, spacing: 8) {
                Text(mode == .update
                     ? "Mark the columns that identify an existing row. CSV rows without a match are skipped."
                     : "Match CSV fields to destination columns.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(mapping.indices, id: \.self) { index in
                            mappingRow(at: index, preview: preview)
                            Divider()
                        }
                    }
                }
                .border(.separator)
                if let requestError {
                    Text(requestError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        } else {
            Spacer(minLength: 0)
        }
    }

    private func mappingRow(at index: Int, preview: Preview) -> some View {
        let title = preview.header?[index] ?? "Column \(index + 1)"
        let sample = preview.sample.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? "NULL"
        let selection = Binding(
            get: { mapping.indices.contains(index) ? mapping[index] : nil },
            set: { column in
                guard mapping.indices.contains(index) else { return }
                mapping[index] = column
                matchColumns.formIntersection(mapping.compactMap { $0 })
            }
        )
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if preview.sample != nil {
                    Text(sample)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Picker("Destination for \(title)", selection: selection) {
                Text("Skip").tag(nil as String?)
                ForEach(target.columns) { column in
                    Text(column.name).tag(Optional(column.name))
                }
            }
            .labelsHidden()
            .frame(width: 200)

            if mode == .update {
                Toggle("Match", isOn: Binding(
                    get: { selection.wrappedValue.map { matchColumns.contains($0) } ?? false },
                    set: { isMatch in
                        guard let column = selection.wrappedValue else { return }
                        if isMatch { matchColumns.insert(column) } else { matchColumns.remove(column) }
                    }
                ))
                .toggleStyle(.checkbox)
                .disabled(selection.wrappedValue == nil)
                .accessibilityLabel("Use \(title) to match existing rows")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func completionView(_ result: CSVImportResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(mode == .insert ? "CSV Imported" : "CSV Update Complete", systemImage: "checkmark.circle")
                .font(.headline)
                .foregroundStyle(.green)

            LabeledContent("CSV rows processed", value: result.inputRows.formatted())
            if mode == .insert {
                LabeledContent("Rows inserted", value: result.affectedRows.formatted())
            } else {
                LabeledContent("Rows updated", value: result.affectedRows.formatted())
                LabeledContent("Rows without a match", value: result.unmatchedRows.formatted())
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack {
            if importTask != nil {
                ProgressView().controlSize(.small)
                Text(isCancelling ? "Cancelling…" : "Applying changes…")
                Spacer()
                Button("Cancel") {
                    isCancelling = true
                    importTask?.cancel()
                }
                .disabled(isCancelling)
            } else if result != nil {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(mode == .insert ? "Import" : "Update") { startImport() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(request == nil || requestError != nil)
            }
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose CSV File"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        if let url = FilePanels.chooseOpenURL(panel) { file = url }
    }

    private func loadPreview() async {
        preview = nil
        mapping = []
        matchColumns = []
        errorMessage = nil
        guard let input = previewInput else { return }
        do {
            let loaded = try await Task.detached {
                let reader = try CSVRecordReader(url: input.file, delimiter: input.delimiter)
                guard let first = try reader.nextRecord(sample: !input.hasHeader) else { throw AppError.importFailed("The CSV file is empty.") }
                return try Preview(input: input, header: input.hasHeader ? first : nil,
                                   sample: input.hasHeader ? reader.nextRecord(sample: true) : first)
            }.value
            guard !Task.isCancelled, previewInput == input else { return }

            if let sample = loaded.sample, sample.count != loaded.fieldCount {
                throw AppError.importFailed("The first data row does not have the same number of fields as the header.")
            }

            let names = Set(target.columns.map(\.name))
            var usedNames: Set<String> = []
            if let header = loaded.header {
                mapping = header.map { name in
                    guard let name, names.contains(name), usedNames.insert(name).inserted else { return nil }
                    return name
                }
            } else {
                mapping = (0..<loaded.fieldCount).map { index in
                    target.columns.indices.contains(index) ? target.columns[index].name : nil
                }
            }
            let primaryKeys = Set(target.columns.filter(\.isPrimaryKey).map(\.name))
            if primaryKeys.isSubset(of: mapping.compactMap({ $0 })) { matchColumns = primaryKeys }
            preview = loaded
        } catch {
            guard !Task.isCancelled, previewInput == input else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func startImport() {
        guard let request, requestError == nil else { return }
        errorMessage = nil
        isCancelling = false
        importTask = Task {
            defer {
                importTask = nil
                isCancelling = false
            }
            do {
                result = try await appVM.importCSV(request)
            } catch is CancellationError {
                errorMessage = "CSV import cancelled."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

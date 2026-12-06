import SwiftUI

struct CloneDatabaseSheet: View {
    @Environment(AppViewModel.self) private var appVM
    @Environment(ConnectionListViewModel.self) private var connections
    @Environment(\.dismiss) private var dismiss

    @State private var sourceID: UUID?
    @State private var destinationID: UUID?
    @State private var sourceDatabase = ""
    @State private var maintenanceDatabase = ""
    @State private var newDatabase = ""
    @State private var preserveAccess = false

    @State private var service: DatabaseTransferService?
    @State private var isCancelling = false
    @State private var status: String?
    @State private var errorMessage: String?
    @State private var completed = false
    @State private var lines: [ProgressLine] = []
    @State private var nextLineID = 0

    private var profiles: [ConnectionProfile] {
        var saved = connections.profiles
        if let active = appVM.liveConnection?.profile {
            if let index = saved.firstIndex(where: { $0.id == active.id }) {
                saved[index] = active
            } else {
                saved.append(active)
            }
        }
        return saved
    }

    private var isRunning: Bool { service != nil }

    var body: some View {
        VStack(spacing: 0) {
            Text("Clone Database").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            Divider()
            if let status {
                progressView(status)
            } else {
                options
            }
            Divider()
            footer.padding(16)
        }
        .frame(width: 620, height: 520)
        .interactiveDismissDisabled(isRunning)
        .onAppear {
            let initial = appVM.liveConnection?.profile ?? profiles.first
            sourceID = initial?.id
            destinationID = initial?.id
            sourceDatabase = initial?.database ?? ""
            maintenanceDatabase = initial?.database ?? ""
        }
        .onDisappear { cancel() }
    }

    private var options: some View {
        Form {
            Section("Source") {
                connectionPicker("Source connection", selection: $sourceID)
                    .onChange(of: sourceID) { _, id in sourceDatabase = profile(id)?.database ?? "" }
                HStack {
                    TextField("Source database", text: $sourceDatabase)
                    if sourceID == appVM.connectedProfileID && !appVM.navigatorVM.databases.isEmpty {
                        Menu("Choose Database") {
                            ForEach(appVM.navigatorVM.databases, id: \.self) { database in
                                Button(database) { sourceDatabase = database }
                            }
                        }
                        .fixedSize()
                    }
                }
            }
            Section {
                connectionPicker("Destination connection", selection: $destinationID)
                    .onChange(of: destinationID) { _, id in maintenanceDatabase = profile(id)?.database ?? "" }
                TextField("Connect through database", text: $maintenanceDatabase)
                TextField("New database name", text: $newDatabase, prompt: Text("A name that does not exist on the destination"))
                Toggle("Preserve object owners and grants", isOn: $preserveAccess)
                    .toggleStyle(.checkbox)
            } header: {
                Text("Destination")
            } footer: {
                Text(preserveAccess
                     ? "The source roles must already exist on the destination."
                     : "The destination user owns the copied objects. Source grants are skipped.")
            }
        }
        .formStyle(.grouped)
    }

    private func connectionPicker(_ title: String, selection: Binding<UUID?>) -> some View {
        Picker(title, selection: selection) {
            Text("Choose Connection…").tag(nil as UUID?)
            ForEach(profiles) { profile in
                let endpoint = "\(profile.host):\(profile.port)"
                Text("\(profile.name) (\(endpoint))").tag(Optional(profile.id))
            }
        }
    }

    private func progressView(_ status: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if isRunning { ProgressView().controlSize(.small) }
                Text(isCancelling ? "Cancelling…" : status).font(.headline)
            }
            Text("\(sourceDatabase) → \(newDatabase)").foregroundStyle(.secondary)
            TransferLogView(lines: lines)
            if let errorMessage {
                ScrollView {
                    Text(errorMessage)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 110)
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var footer: some View {
        HStack {
            Spacer()
            if isRunning {
                Button("Cancel Clone", role: .cancel, action: cancel)
                    .disabled(isCancelling)
            } else if status != nil {
                if !completed {
                    Button("Back") { status = nil }
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Clone Database", action: start)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(sourceID == nil || destinationID == nil || sourceDatabase.isEmpty
                              || maintenanceDatabase.isEmpty || newDatabase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func profile(_ id: UUID?) -> ConnectionProfile? {
        profiles.first { $0.id == id }
    }

    private func connection(_ profile: ConnectionProfile, database: String) -> CloneConnection {
        var selected = profile
        selected.database = database
        if let live = appVM.liveConnection, live.profile.id == profile.id {
            return CloneConnection(profile: selected, password: live.password, sshPassword: live.sshPassword)
        }
        let password = connections.loadPasswordForProfile(profile)
        let ssh = profile.useSSHTunnel ? connections.loadSSHPasswordForProfile(profile) : nil
        return CloneConnection(profile: selected, password: password.isEmpty ? nil : password, sshPassword: ssh)
    }

    private func start() {
        guard let source = profile(sourceID), let destination = profile(destinationID), !isRunning else { return }
        newDatabase = newDatabase.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = DatabaseCloneRequest(
            source: connection(source, database: sourceDatabase),
            destination: connection(destination, database: maintenanceDatabase),
            newDatabase: newDatabase,
            preserveAccess: preserveAccess
        )
        let transfer = DatabaseTransferService()
        service = transfer
        status = DatabaseCloneProgress.connecting.title
        errorMessage = nil
        lines = []
        nextLineID = 0
        Task {
            defer {
                isCancelling = false
                service = nil
            }
            do {
                try await transfer.clone(request) { event in
                    switch event {
                    case let .line(text):
                        lines.append(ProgressLine(id: nextLineID, text: text))
                        nextLineID += 1
                        if lines.count > 550 { lines.removeFirst(50) }
                    default:
                        status = event.title
                    }
                }
                completed = true
                status = "Database Cloned"
                if destination.id == appVM.connectedProfileID {
                    try? await appVM.refreshDatabaseList()
                }
            } catch is CancellationError {
                status = "Clone Cancelled"
            } catch {
                status = isCancelling ? "Clone Cancelled" : "Clone Failed"
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cancel() {
        guard let service, !isCancelling else { return }
        isCancelling = true
        Task { await service.cancel() }
    }
}

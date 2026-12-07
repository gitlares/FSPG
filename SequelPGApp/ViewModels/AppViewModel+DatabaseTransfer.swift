import Foundation

extension AppViewModel {
    func transferProfiles(_ connections: ConnectionListViewModel) -> [ConnectionProfile] {
        var saved = connections.profiles
        if let active = liveConnection?.profile {
            if let index = saved.firstIndex(where: { $0.id == active.id }) {
                saved[index] = active
            } else {
                saved.append(active)
            }
        }
        return saved
    }

    func transferConnection(_ profile: ConnectionProfile, database: String, connections: ConnectionListViewModel) -> CloneConnection {
        var selected = profile
        selected.database = database
        if let live = liveConnection, live.profile.id == profile.id {
            return CloneConnection(profile: selected, password: live.password, sshPassword: live.sshPassword)
        }
        let password = connections.loadPasswordForProfile(profile)
        let ssh = profile.useSSHTunnel ? connections.loadSSHPasswordForProfile(profile) : nil
        return CloneConnection(profile: selected, password: password.isEmpty ? nil : password, sshPassword: ssh)
    }

    func comparisonSchemas(_ connection: CloneConnection) async throws -> [String] {
        try await withComparisonClient(connection) { try await $0.listSchemas() }
    }

    func comparisonCatalog(_ connection: CloneConnection, schema: String) async throws -> [String: ComparedTable] {
        try await withComparisonClient(connection) { try await $0.comparisonSnapshot(schema: schema) }
    }

    func applyComparison(_ changes: [SchemaDifference], to connection: CloneConnection, schema: String,
                         expected: [String: ComparedTable]) async throws {
        try await withComparisonClient(connection) { client in
            try await client.applySchemaChanges(changes, schema: schema, expected: expected)
        }
        if connectedProfileID == connection.profile.id && navigatorVM.connectedDatabase == connection.profile.database {
            await refreshNavigator()
        }
    }

    private func withComparisonClient<T: Sendable>(_ connection: CloneConnection,
                                                  operation: (DatabaseClient) async throws -> T) async throws -> T {
        let client = DatabaseClient()
        do {
            try await client.connect(profile: connection.profile, password: connection.password, sshPassword: connection.sshPassword)
            let result = try await operation(client)
            await client.disconnect()
            return result
        } catch {
            await client.disconnect()
            throw error
        }
    }
}

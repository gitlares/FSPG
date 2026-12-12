import XCTest
@testable import SequelPG

/// Database export (`pg_dump`) and SQL import (`psql`) through
/// `DatabaseTransferService` — real binaries against real servers.
final class TransferIntegrationTests: IntegrationTestCase {
    private var workDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        workDir = FileManager.default.temporaryDirectory.appendingPathComponent("it-transfer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: workDir)
        try await super.tearDown()
    }

    private func tool(_ tool: PGTool) throws -> String {
        guard let path = PGToolchain.locate(tool) else {
            throw XCTSkip("\(tool.rawValue) not installed (brew install libpq or postgresql@18)")
        }
        return path
    }

    private func connection(_ server: TestCluster.Server, database: String? = nil) -> PGToolConnection {
        PGToolConnection(
            host: TestCluster.host,
            port: TestCluster.port(server),
            database: database ?? TestCluster.database,
            username: TestCluster.user(.scram),
            sslMode: .prefer
        )
    }

    /// Drains a transfer stream, returning its output lines.
    @discardableResult
    private func drain(_ stream: AsyncThrowingStream<String, Error>) async throws -> [String] {
        var lines: [String] = []
        for try await line in stream {
            lines.append(line)
        }
        return lines
    }

    func testExportSchemaThenImportIntoFreshDatabaseOnEveryServer() async throws {
        let pgDump = try tool(.pgDump)
        let psql = try tool(.psql)
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let schema = try await makeScratchSchema(on: client)
            let s = quoteIdent(schema)
            try await client.exec("CREATE TABLE \(s).items (id int PRIMARY KEY, label text)")
            try await client.exec("INSERT INTO \(s).items VALUES (1, 'it''s'), (2, 'юникод'), (3, NULL)")

            let dump = workDir.appendingPathComponent("\(server).sql").path
            var options = ExportOptions()
            options.selectedSchemas = [schema]
            options.noOwner = true
            options.noPrivileges = true
            try await drain(DatabaseTransferService().export(
                options: options, connection: connection(server),
                password: TestCluster.password(.scram), toolPath: pgDump, outputPath: dump
            ))
            let sql = try String(contentsOfFile: dump, encoding: .utf8)
            XCTAssertTrue(sql.contains("CREATE TABLE \(schema).items") || sql.contains("CREATE TABLE \(s).items"), "\(server)")

            let target = "it_restore_" + UUID().uuidString.prefix(6).lowercased()
            try await client.exec("CREATE DATABASE \(quoteIdent(target))")
            addTeardownBlock { _ = try? await client.exec("DROP DATABASE IF EXISTS \(quoteIdent(target)) WITH (FORCE)") }

            do {
                try await drain(DatabaseTransferService().runImport(
                    options: ImportOptions(), connection: connection(server, database: target),
                    password: TestCluster.password(.scram), toolPath: psql, inputPath: dump
                ))
            } catch {
                XCTFail("\(server): import failed: \(message(of: error))")
                continue
            }

            let restored = try await connect(server, database: target)
            let rows = try await restored.exec("SELECT label FROM \(s).items ORDER BY id")
            XCTAssertEqual(rows.column("label"), ["it's", "юникод", nil], "\(server)")
            await restored.disconnect()
        }
    }

    func testCustomFormatArchiveIsWritten() async throws {
        let pgDump = try tool(.pgDump)
        try TestCluster.require([.pg18])
        var options = ExportOptions()
        options.format = .custom
        options.selectedSchemas = ["qa"]
        let out = workDir.appendingPathComponent("qa.dump").path
        try await drain(DatabaseTransferService().export(
            options: options, connection: connection(.pg18),
            password: TestCluster.password(.scram), toolPath: pgDump, outputPath: out
        ))
        let header = try FileHandle(forReadingFrom: URL(fileURLWithPath: out)).readData(ofLength: 5)
        XCTAssertEqual(String(data: header, encoding: .ascii), "PGDMP")
    }

    func testImportStopsAndRollsBackOnError() async throws {
        let psql = try tool(.psql)
        let client = try await connect(.pg18)
        let schema = try await makeScratchSchema(on: client)
        let s = quoteIdent(schema)
        let file = workDir.appendingPathComponent("bad.sql")
        try """
        CREATE TABLE \(s).ok (id int);
        INSERT INTO \(s).ok VALUES (1);
        THIS IS NOT SQL;
        INSERT INTO \(s).ok VALUES (2);
        """.write(to: file, atomically: true, encoding: .utf8)

        let error = await assertThrowsAsync {
            try await self.drain(DatabaseTransferService().runImport(
                options: ImportOptions(), connection: self.connection(.pg18),
                password: TestCluster.password(.scram), toolPath: psql, inputPath: file.path
            ))
        }
        guard case .importFailed? = error as? AppError else {
            return XCTFail("Expected importFailed, got \(String(describing: error))")
        }
        await client.invalidateCache()
        let tables = try await client.listTables(schema: schema)
        XCTAssertTrue(tables.isEmpty, "--single-transaction must roll back the CREATE TABLE")
    }

    func testLargeCSVStreamingInBothTransactionModes() async throws {
        let client = try await connect()
        let schema = try await makeScratchSchema(on: client)
        let table = DBObject(schema: schema, name: "large", type: .table)
        let target = "\(quoteIdent(schema)).large"
        try await client.exec("CREATE TABLE \(target) (id int PRIMARY KEY, body text, extra text)")
        let file = workDir.appendingPathComponent("large.csv")
        let text = String(repeating: "é", count: 4_500_000)
        for (id, transaction) in [true, false].enumerated() {
            try "\(id),\"\(text)\"\"a\nb\",skip,\(text)\n\(id+10),small,,\n".write(to: file, atomically: true, encoding: .utf8)
            let result = try await client.importCSV(CSVImportRequest(
                file: file, delimiter: .comma, expectedHeader: nil, database: TestCluster.database,
                table: table, mode: .insert, mapping: ["id", "body", nil, "extra"], matchColumns: [],
                useTransaction: transaction))
            XCTAssertEqual(result.affectedRows, 2)
            let row = try await client.exec("SELECT octet_length(body), right(body, 4), octet_length(extra) FROM \(target) WHERE id = \(id)")
            XCTAssertEqual(row.rows.first, [.text("9000004"), .text("\"a\nb"), .text("9000000")])
        }
    }

    func testCSVInsertAndUpdateExistingRows() async throws {
        let client = try await connect(.pg16)
        let schema = try await makeScratchSchema(on: client)
        let table = DBObject(schema: schema, name: "CSV Items", type: .table)
        let target = "\(quoteIdent(schema)).\(quoteIdent(table.name))"
        try await client.exec("CREATE TABLE \(target) (id int PRIMARY KEY, name text, category text DEFAULT 'general')")

        let file = workDir.appendingPathComponent("items.csv")
        try "name;ignore;id\r\n\"Ana; Díaz\";x;1\r\n\"\";x;2\r\n;x;3\r\n"
            .write(to: file, atomically: true, encoding: .utf8)
        let inserted = try await client.importCSV(CSVImportRequest(
            file: file, delimiter: .semicolon, expectedHeader: ["name", "ignore", "id"],
            database: TestCluster.database, table: table, mode: .insert,
            mapping: ["name", nil, "id"], matchColumns: []
        ))
        XCTAssertEqual(inserted, CSVImportResult(inputRows: 3, affectedRows: 3, unmatchedRows: 0))
        let initial = try await client.exec("SELECT name, category FROM \(target) ORDER BY id")
        XCTAssertEqual(initial.column("name"), ["Ana; Díaz", "", nil])
        XCTAssertEqual(initial.column("category"), ["general", "general", "general"])

        try "id,name\n1,\"Updated\nname\"\n9,unmatched\n"
            .write(to: file, atomically: true, encoding: .utf8)
        let updated = try await client.importCSV(CSVImportRequest(
            file: file, delimiter: .comma, expectedHeader: ["id", "name"],
            database: TestCluster.database, table: table, mode: .update,
            mapping: ["id", "name"], matchColumns: ["id"]
        ))
        XCTAssertEqual(updated, CSVImportResult(inputRows: 2, affectedRows: 1, unmatchedRows: 1))
        let rows = try await client.exec("SELECT id, name FROM \(target) ORDER BY id")
        XCTAssertEqual(rows.column("id"), ["1", "2", "3"])
        XCTAssertEqual(rows.column("name"), ["Updated\nname", "", nil])
    }

    func testCSVRejectsDuplicateMatchesAndRollsBackConstraintFailures() async throws {
        let client = try await connect(.pg16)
        let schema = try await makeScratchSchema(on: client)
        let table = DBObject(schema: schema, name: "items", type: .table)
        let target = "\(quoteIdent(schema)).items"
        try await client.exec("CREATE TABLE \(target) (id int PRIMARY KEY, label text NOT NULL)")
        try await client.exec("INSERT INTO \(target) VALUES (1, 'original')")
        let file = workDir.appendingPathComponent("items.csv")

        try "id,label\n1,first\n1,second\n".write(to: file, atomically: true, encoding: .utf8)
        let duplicate = await assertThrowsAsync {
            try await client.importCSV(CSVImportRequest(
                file: file, delimiter: .comma, expectedHeader: ["id", "label"],
                database: TestCluster.database, table: table, mode: .update,
                mapping: ["id", "label"], matchColumns: ["id"]
            ))
        }
        XCTAssertTrue(message(of: duplicate).contains("same matching key"), message(of: duplicate))

        try "id,label\n2,valid\n3,\n".write(to: file, atomically: true, encoding: .utf8)
        await assertThrowsAsync {
            try await client.importCSV(CSVImportRequest(
                file: file, delimiter: .comma, expectedHeader: ["id", "label"],
                database: TestCluster.database, table: table, mode: .insert,
                mapping: ["id", "label"], matchColumns: []
            ))
        }
        let rows = try await client.exec("SELECT id, label FROM \(target) ORDER BY id")
        XCTAssertEqual(rows.column("id"), ["1"])
        XCTAssertEqual(rows.column("label"), ["original"])
    }

    func testCSVWithoutTransactionKeepsRowsBeforeInsertFailure() async throws {
        let client = try await connect(.pg16)
        let schema = try await makeScratchSchema(on: client)
        let table = DBObject(schema: schema, name: "items", type: .table)
        let target = "\(quoteIdent(schema)).items"
        try await client.exec("CREATE TABLE \(target) (id int PRIMARY KEY DEFERRABLE INITIALLY DEFERRED, label varchar(10) NOT NULL)")
        let file = workDir.appendingPathComponent("items.csv")
        try "id,label\n1,valid\n2,text too long\n3,unreached\n".write(to: file, atomically: true, encoding: .utf8)

        let failure = await assertThrowsAsync {
            try await client.importCSV(CSVImportRequest(
                file: file, delimiter: .comma, expectedHeader: ["id", "label"],
                database: TestCluster.database, table: table, mode: .insert,
                mapping: ["id", "label"], matchColumns: [], useTransaction: false
            ))
        }
        let partial = try XCTUnwrap(failure as? CSVPartialImportError)
        XCTAssertEqual(partial.recordNumber, 3)
        XCTAssertEqual(partial.progress, CSVImportResult(inputRows: 1, affectedRows: 1, unmatchedRows: 0))
        let rows = try await client.exec("SELECT id, label FROM \(target) ORDER BY id")
        XCTAssertEqual(rows.column("id"), ["1"])
        XCTAssertEqual(rows.column("label"), ["valid"])

        try "id,label\n2,saved\n1,duplicate\n3,unreached\n".write(to: file, atomically: true, encoding: .utf8)
        let commitFailure = await assertThrowsAsync {
            try await client.importCSV(CSVImportRequest(
                file: file, delimiter: .comma, expectedHeader: ["id", "label"],
                database: TestCluster.database, table: table, mode: .insert,
                mapping: ["id", "label"], matchColumns: [], useTransaction: false
            ))
        }
        let failedCommit = try XCTUnwrap(commitFailure as? CSVPartialImportError)
        XCTAssertEqual(failedCommit.recordNumber, 3)
        XCTAssertEqual(failedCommit.progress.affectedRows, 1)
        let saved = try await client.exec("SELECT id, label FROM \(target) ORDER BY id")
        XCTAssertEqual(saved.column("id"), ["1", "2"])
        XCTAssertEqual(saved.column("label"), ["valid", "saved"])
    }

    func testCSVUpdateTransactionCanKeepOrRollBackRowsBeforeFailure() async throws {
        let client = try await connect(.pg16)
        let schema = try await makeScratchSchema(on: client)
        let table = DBObject(schema: schema, name: "items", type: .table)
        let target = "\(quoteIdent(schema)).items"
        try await client.exec("CREATE TABLE \(target) (id int PRIMARY KEY, label text NOT NULL)")
        try await client.exec("INSERT INTO \(target) VALUES (1, 'one'), (2, 'two'), (3, 'three')")
        let file = workDir.appendingPathComponent("items.csv")
        try "id,label\n9,no match\n1,changed\n2,\n3,unreached\n".write(to: file, atomically: true, encoding: .utf8)
        var request = CSVImportRequest(
            file: file, delimiter: .comma, expectedHeader: ["id", "label"],
            database: TestCluster.database, table: table, mode: .update,
            mapping: ["id", "label"], matchColumns: ["id"]
        )

        let atomicRequest = request
        await assertThrowsAsync { try await client.importCSV(atomicRequest) }
        let original = try await client.exec("SELECT label FROM \(target) ORDER BY id")
        XCTAssertEqual(original.column("label"), ["one", "two", "three"])

        request.useTransaction = false
        let rowByRowRequest = request
        let failure = await assertThrowsAsync { try await client.importCSV(rowByRowRequest) }
        let partial = try XCTUnwrap(failure as? CSVPartialImportError)
        XCTAssertEqual(partial.recordNumber, 4)
        XCTAssertEqual(partial.progress, CSVImportResult(inputRows: 2, affectedRows: 1, unmatchedRows: 1))
        let changed = try await client.exec("SELECT label FROM \(target) ORDER BY id")
        XCTAssertEqual(changed.column("label"), ["changed", "two", "three"])

        try "id,label\n1,once\n01,twice\n".write(to: file, atomically: true, encoding: .utf8)
        let duplicate = await assertThrowsAsync { try await client.importCSV(rowByRowRequest) }
        XCTAssertTrue(message(of: duplicate).contains("same matching key"), message(of: duplicate))
        let updatedOnce = try await client.exec("SELECT label FROM \(target) WHERE id = 1")
        XCTAssertEqual(updatedOnce.column("label"), ["once"])
    }

    @MainActor
    func testCloneAcrossServersWithProgressAndExistingDestinationProtection() async throws {
        _ = try tool(.pgDump)
        _ = try tool(.psql)
        let sourceAdmin = try await connect(.pg16)
        let destinationAdmin = try await connect(.pg18)
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let sourceName = "it_clone_\(suffix)"
        let destinationName = "it clone=\(suffix)"
        try await sourceAdmin.exec("CREATE DATABASE \(quoteIdent(sourceName)) TEMPLATE template0")
        addTeardownBlock {
            try await sourceAdmin.exec("DROP DATABASE IF EXISTS \(quoteIdent(sourceName)) WITH (FORCE)")
            try await destinationAdmin.exec("DROP DATABASE IF EXISTS \(quoteIdent(destinationName)) WITH (FORCE)")
        }

        let source = try await connect(.pg16, database: sourceName)
        try await source.exec("""
            CREATE SCHEMA sample;
            CREATE TYPE sample.state AS ENUM ('new', 'ready');
            CREATE TABLE sample.parent (id int GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY);
            CREATE TABLE sample.child (
                id int PRIMARY KEY, parent_id int REFERENCES sample.parent(id),
                state sample.state NOT NULL, payload bytea
            );
            INSERT INTO sample.parent DEFAULT VALUES;
            INSERT INTO sample.child VALUES (10, 1, 'ready', decode('00ff', 'hex'));
            CREATE VIEW sample.ready AS SELECT id FROM sample.child WHERE state = 'ready';
            """)
        let largeObject = try await source.scalar("SELECT lo_from_bytea(0, decode('0102ff', 'hex'))")
        let objectID = try XCTUnwrap(largeObject.flatMap(Int.init))

        // These databases live on different server instances, even under Docker's shared host.
        let request = DatabaseCloneRequest(
            source: CloneConnection(profile: TestCluster.profile(.pg16, database: sourceName),
                                    password: TestCluster.password(.scram), sshPassword: nil),
            destination: CloneConnection(profile: TestCluster.profile(.pg18),
                                         password: TestCluster.password(.scram), sshPassword: nil),
            newDatabase: destinationName,
            preserveAccess: false
        )
        var phases: [String] = []
        var loggedLines = 0
        try await DatabaseTransferService().clone(request) { event in
            if case .line = event { loggedLines += 1 } else { phases.append(event.title) }
        }
        XCTAssertEqual(phases, [
            DatabaseCloneProgress.connecting.title, DatabaseCloneProgress.exporting.title,
            DatabaseCloneProgress.creating.title, DatabaseCloneProgress.restoring.title,
        ])
        XCTAssertGreaterThan(loggedLines, 0)

        let clone = try await connect(.pg18, database: destinationName)
        let copied = try await clone.exec("SELECT id, parent_id, state, encode(payload, 'hex') AS payload FROM sample.child")
        XCTAssertEqual(copied.column("id"), ["10"])
        XCTAssertEqual(copied.column("parent_id"), ["1"])
        XCTAssertEqual(copied.column("state"), ["ready"])
        XCTAssertEqual(copied.column("payload"), ["00ff"])
        let viewID = try await clone.scalar("SELECT id FROM sample.ready")
        XCTAssertEqual(viewID, "10")
        let nextID = try await clone.scalar("INSERT INTO sample.parent DEFAULT VALUES RETURNING id")
        XCTAssertEqual(nextID, "2")
        let copiedObject = try await clone.scalar("SELECT encode(lo_get(\(objectID)), 'hex')")
        XCTAssertEqual(copiedObject, "0102ff")

        let collision = await assertThrowsAsync {
            try await DatabaseTransferService().clone(request) { _ in }
        }
        XCTAssertTrue(message(of: collision).contains("already exists"), message(of: collision))
        let afterCollision = try await clone.scalar("SELECT count(*) FROM sample.parent")
        XCTAssertEqual(afterCollision, "2")

        let cancelledRequest = DatabaseCloneRequest(
            source: request.source, destination: request.destination,
            newDatabase: "it_cancelled_\(suffix)", preserveAccess: false
        )
        let transfer = DatabaseTransferService()
        let cancelled = await assertThrowsAsync {
            try await transfer.clone(cancelledRequest) { event in
                if case .creating = event { await transfer.cancel() }
            }
        }
        XCTAssertTrue(cancelled is CancellationError)
        let exists = try await destinationAdmin.scalar("""
            SELECT EXISTS (SELECT 1 FROM pg_database WHERE datname::text = \(quoteLiteral(.text(cancelledRequest.newDatabase))))::text
            """)
        XCTAssertEqual(exists, "false")
    }

    func testBundledCloneToolPairs() throws {
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        guard FileManager.default.fileExists(atPath: helpers.appendingPathComponent("pg_dump-16").path) else {
            throw XCTSkip("Package the client tools into the test host to exercise this matrix.")
        }
        let saved = PGToolchain.configuredDirectory
        PGToolchain.configuredDirectory = nil
        defer { PGToolchain.configuredDirectory = saved }
        for source in 15...19 {
            for destination in source...19 {
                let tools = try PGToolchain.cloneTools(source: source, destination: destination)
                XCTAssertEqual(tools.dump, helpers.appendingPathComponent("pg_dump-\(source)").path)
                XCTAssertEqual(tools.psql, helpers.appendingPathComponent("psql-\(source)").path)
            }
        }
    }

    @MainActor
    func testCloneWithTLSModesAndRollbackDuringRestore() async throws {
        let admin = try await connect(.pg18)
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let sourceName = "it_tls_\(suffix)"
        try await admin.exec("CREATE DATABASE \(quoteIdent(sourceName)) TEMPLATE template0")
        addTeardownBlock { try await admin.exec("DROP DATABASE \(quoteIdent(sourceName)) WITH (FORCE)") }
        let source = try await connect(.pg18, database: sourceName)
        try await source.exec("""
            CREATE TABLE items (id int PRIMARY KEY);
            INSERT INTO items VALUES (42);
            CREATE FUNCTION slow_index(int) RETURNS int LANGUAGE plpgsql IMMUTABLE AS $$
            BEGIN
                IF current_database() LIKE 'it_abort%' THEN PERFORM pg_sleep(4); END IF;
                RETURN $1;
            END $$;
            CREATE INDEX items_slow ON items(slow_index(id));
            """)
        for (index, mode) in [SSLMode.prefer, .require, .verifyCa, .verifyFull, .verifyFull].enumerated() {
            let abort = index == 4
            let database = "\(abort ? "it_abort" : "it_copy")_\(index)_\(suffix)"
            addTeardownBlock { try await admin.exec("DROP DATABASE IF EXISTS \(quoteIdent(database)) WITH (FORCE)") }
            func connection(_ name: String) -> CloneConnection {
                let profile = TestCluster.profile(.pg18, sslMode: mode, database: name, host: "localhost",
                                                  verifyCertificate: true, caCertPath: TestCluster.caCertPath)
                return CloneConnection(profile: profile, password: TestCluster.password(.scram), sshPassword: nil)
            }
            let request = DatabaseCloneRequest(source: connection(sourceName), destination: connection(TestCluster.database),
                                               newDatabase: database, preserveAccess: false)
            let transfer = DatabaseTransferService()
            var monitor: Task<Void, Error>?
            do {
                try await transfer.clone(request) { event in
                    if case .restoring = event, abort {
                        monitor = Task {
                            for _ in 0..<80 {
                                let active = try await admin.scalar("""
                                    SELECT count(*) FROM pg_stat_activity
                                    WHERE datname=\(quoteLiteral(.text(database))) AND wait_event='PgSleep'
                                    """)
                                if active == "1" {
                                    await transfer.cancel()
                                    return
                                }
                                try await Task.sleep(for: .milliseconds(50))
                            }
                            XCTFail("Restore never reached the index build")
                        }
                    }
                }
                XCTAssertFalse(abort, "Expected cancellation during restore")
            } catch {
                guard abort else { throw error }
                XCTAssertTrue(error.localizedDescription.contains("cancelled"), error.localizedDescription)
            }
            try await monitor?.value
            let copy = try await connect(.pg18, database: database)
            let result = try await copy.scalar(abort ? "SELECT (to_regclass('items') IS NULL)::text" : "SELECT id FROM items")
            XCTAssertEqual(result, abort ? "true" : "42")
        }
    }

    func testWrongPasswordFailsExport() async throws {
        let pgDump = try tool(.pgDump)
        try TestCluster.require([.pg18])
        let error = await assertThrowsAsync {
            try await self.drain(DatabaseTransferService().export(
                options: ExportOptions(), connection: self.connection(.pg18),
                password: "wrong", toolPath: pgDump,
                outputPath: self.workDir.appendingPathComponent("x.sql").path
            ))
        }
        guard case .exportFailed? = error as? AppError else {
            return XCTFail("Expected exportFailed, got \(String(describing: error))")
        }
        XCTAssertTrue(message(of: error).contains("password authentication failed"), message(of: error))
    }
}

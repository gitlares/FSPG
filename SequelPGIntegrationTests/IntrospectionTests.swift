import XCTest
@testable import SequelPG

/// Catalog introspection behind the navigator, Structure tab and ERD, run on
/// every server version — `pg_catalog` differs between majors (prokind,
/// postfix operators, partitioning columns…), so each query must hold on all.
final class IntrospectionTests: IntegrationTestCase {
    private func names(_ objects: [DBObject]) -> Set<String> { Set(objects.map(\.name)) }

    func testStorageSizesCountPartitionsAndIndexesOnce() async throws {
        let client = try await connect()
        let schema = try await makeScratchSchema(on: client)
        let other = try await makeScratchSchema(on: client)
        let database = TestCluster.database
        let emptySize = try await client.storageBreakdown(for: .schema(database: database, name: schema))
        XCTAssertEqual(emptySize?.totalBytes, 0)
        XCTAssertEqual(emptySize?.slices.count, 0)

        try await client.exec("CREATE TABLE \(schema).items (id integer PRIMARY KEY, payload text) PARTITION BY RANGE (id)")
        try await client.exec("CREATE TABLE \(schema).local_items PARTITION OF \(schema).items FOR VALUES FROM (0) TO (10)")
        try await client.exec("CREATE TABLE \(other).remote_items PARTITION OF \(schema).items FOR VALUES FROM (10) TO (20)")
        try await client.exec("INSERT INTO \(schema).items VALUES (1, 'local'), (11, 'remote')")
        try await client.exec("""
            UPDATE \(schema).items SET payload = (
                SELECT string_agg(md5(g::text), '') FROM generate_series(1, 3000) AS g
            ) WHERE id = 1
            """)
        try await client.exec("CREATE VIEW \(schema).item_view AS SELECT * FROM \(schema).items")

        let local = try await client.storageBreakdown(for: .object(database: database,
            object: DBObject(schema: schema, name: "local_items", type: .table)))
        let remote = try await client.storageBreakdown(for: .object(database: database,
            object: DBObject(schema: other, name: "remote_items", type: .table)))
        let parent = try await client.storageBreakdown(for: .object(database: database,
            object: DBObject(schema: schema, name: "items", type: .table)))
        let schemaSize = try await client.storageBreakdown(for: .schema(database: database, name: schema))
        let quotedSize = try await client.scalar("SELECT pg_total_relation_size('\(schema).local_items')")
        let expectedLocal = try XCTUnwrap(quotedSize.flatMap(Int64.init))
        XCTAssertGreaterThan(expectedLocal, 0)
        XCTAssertEqual(local?.totalBytes, expectedLocal)
        XCTAssertEqual(parent?.totalBytes, expectedLocal + (try XCTUnwrap(remote)).totalBytes)
        XCTAssertEqual(schemaSize?.totalBytes, expectedLocal)
        XCTAssertEqual(schemaSize?.slices.first?.kind, .named("local_items"))
        let slices = try XCTUnwrap(parent?.slices)
        XCTAssertEqual(slices.reduce(Int64(0)) { $0 + $1.bytes }, parent?.totalBytes)
        XCTAssertGreaterThan(try XCTUnwrap(slices.first { $0.kind == .named("Indexes") }).bytes, 0)
        XCTAssertGreaterThan(try XCTUnwrap(slices.first { $0.kind == .named("TOAST") }).bytes, 0)

        let view = try await client.storageBreakdown(for: .object(database: database,
            object: DBObject(schema: schema, name: "item_view", type: .view)))
        let databaseSize = try await client.storageBreakdown(for: .database(database))
        XCTAssertNil(view)
        let databaseBreakdown = try XCTUnwrap(databaseSize)
        XCTAssertGreaterThan(databaseBreakdown.totalBytes, expectedLocal)
        XCTAssertEqual(databaseBreakdown.slices.reduce(Int64(0)) { $0 + $1.bytes }, databaseBreakdown.totalBytes)
        XCTAssertNotNil(databaseBreakdown.slices.first { $0.kind == .system })
    }

    func testCompareAndApplyAcrossServers() async throws {
        let source = try await connect(.pg18), dest = try await connect(.pg16)
        let a = try await makeScratchSchema(on: source), b = try await makeScratchSchema(on: dest)
        try await source.exec("CREATE TABLE \(a).parent (id integer PRIMARY KEY)")
        try await source.exec("CREATE TABLE \(a).child (pid integer REFERENCES \(a).parent, \"a'b\" text DEFAULT 'ready')")
        try await source.exec("CREATE INDEX lookup ON \(a).child (lower(\"a'b\")) WHERE pid IS NOT NULL")
        try await dest.exec("CREATE TABLE \(b).child (pid smallint)")
        let origin = try await source.comparisonSnapshot(schema: a)
        let before = try await dest.comparisonSnapshot(schema: b)
        let changes = SchemaDifference.compare(source: origin, destination: before, schema: b)
        XCTAssertFalse(changes.isEmpty)
        XCTAssertTrue(changes.allSatisfy { !$0.statements.isEmpty })
        let previewed = try await dest.comparisonSnapshot(schema: b)
        XCTAssertEqual(before, previewed)
        try await dest.applySchemaChanges(changes, schema: b, expected: before)
        let after = try await dest.comparisonSnapshot(schema: b)
        XCTAssertTrue(SchemaDifference.compare(source: origin, destination: after, schema: b).isEmpty)
    }

    func testChangedKeysPreviewAndApplyTogether() async throws {
        let client = try await connect()
        let a = try await makeScratchSchema(on: client), b = try await makeScratchSchema(on: client)
        for (schema, key) in [(a, "uuid"), (b, "id")] {
            try await client.exec("CREATE TABLE \(schema).parent (id integer NOT NULL, uuid integer NOT NULL, CONSTRAINT pk PRIMARY KEY (\(key)))")
            try await client.exec("CREATE TABLE \(schema).child (ref integer CONSTRAINT fk REFERENCES \(schema).parent(\(key)))")
        }
        let source = try await client.comparisonSnapshot(schema: a)
        let before = try await client.comparisonSnapshot(schema: b)
        let changes = SchemaDifference.compare(source: source, destination: before, schema: b)
        let primary = try XCTUnwrap(changes.first { $0.id.name == "pk" })
        XCTAssertEqual(primary.destinationKey?.columns, ["id"])
        XCTAssertEqual(primary.sourceKey?.columns, ["uuid"])
        XCTAssertEqual(primary.sourceKey?.references.first?.table, "child")
        XCTAssertEqual(primary.destinationKey?.references.first?.columns, ["ref"])
        let fk = try XCTUnwrap(changes.first { $0.id.name == "fk" })
        XCTAssertEqual(primary.related, [fk.id])
        XCTAssertFalse(primary.canApply(with: [primary.id]))
        let included = primary.related.union([primary.id])
        XCTAssertTrue(primary.canApply(with: included))
        let sql = SchemaDifference.migrationSQL(for: changes.filter { included.contains($0.id) })
        XCTAssertEqual(sql.count, 4)
        XCTAssertTrue(sql.first?.contains("DROP CONSTRAINT \"fk\" RESTRICT") == true)
        await assertThrowsAsync { try await client.applySchemaChanges([primary], schema: b, expected: before) }
        let afterFailure = try await client.comparisonSnapshot(schema: b)
        XCTAssertEqual(afterFailure, before)
        try await client.applySchemaChanges(changes, schema: b, expected: before)
        let after = try await client.comparisonSnapshot(schema: b)
        XCTAssertEqual(after, source)
    }

    func testKeyReferencesDistinguishIndexesAndExternalSchemas() async throws {
        let client = try await connect()
        let src = try await makeScratchSchema(on: client), dst = try await makeScratchSchema(on: client)
        let external = try await makeScratchSchema(on: client)
        for schema in [src, dst] {
            try await client.exec("CREATE TABLE \(schema).parent (a int, b int, x int UNIQUE, CONSTRAINT pair UNIQUE (a,b))")
            try await client.exec("CREATE TABLE \(schema).other (v int REFERENCES \(schema).parent(x))")
        }
        try await client.exec("ALTER TABLE \(src).parent DROP CONSTRAINT pair, ADD CONSTRAINT pair UNIQUE (b,a)")
        try await client.exec("CREATE TABLE \(external).child (f int,g int, CONSTRAINT same_name FOREIGN KEY(f,g) REFERENCES \(dst).parent(a,b))")
        let a = try await client.comparisonSnapshot(schema: src), b = try await client.comparisonSnapshot(schema: dst)
        let changes = SchemaDifference.compare(source: a, destination: b, schema: dst)
        let key = try XCTUnwrap(changes.first { $0.id.name == "pair" })
        XCTAssertEqual(key.destinationKey?.references.count, 1)
        XCTAssertEqual(key.manualReferences.first?.externalSchema, external)
        XCTAssertEqual(key.manualReferences.first?.columns, ["f", "g"])
        XCTAssertEqual(key.sourceKey?.columns, ["b", "a"])
        XCTAssertTrue(key.related.isEmpty)
        XCTAssertFalse(key.canApply(with: [key.id]))
    }

    func testSchemaApplyRejectsDriftAndRollsBack() async throws {
        let client = try await connect()
        let a = try await makeScratchSchema(on: client), b = try await makeScratchSchema(on: client)
        try await client.exec("CREATE TABLE \(a).items (id integer, first_added text, required integer NOT NULL)")
        try await client.exec("CREATE TABLE \(b).items (id integer)")
        try await client.exec("INSERT INTO \(b).items VALUES (1)")
        let origin = try await client.comparisonSnapshot(schema: a)
        let before = try await client.comparisonSnapshot(schema: b)
        let plan = SchemaDifference.compare(source: origin, destination: before, schema: b)
        XCTAssertEqual(plan.count, 2)
        await assertThrowsAsync { try await client.applySchemaChanges(plan, schema: b, expected: before) }
        let afterFailure = try await client.comparisonSnapshot(schema: b)
        XCTAssertEqual(before, afterFailure)
        try await client.exec("ALTER TABLE \(b).items ADD COLUMN concurrent text")
        await assertThrowsAsync { try await client.applySchemaChanges([plan[0]], schema: b, expected: before) }
        let final = try await client.comparisonSnapshot(schema: b)
        XCTAssertEqual(final["items"]?.columns.map(\.name), ["id", "concurrent"])
    }

    func testEditTriggerIsAtomicAndPreservesFiringMode() async throws {
        let client = try await connect()
        let schema = try await makeScratchSchema(on: client)
        let table = "\(schema).items"
        try await client.exec("CREATE TABLE \(table) (amount integer)")
        for name in ["first_fn", "second_fn"] {
            try await client.exec("CREATE FUNCTION \(schema).\(name)() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END $$")
        }
        try await client.exec("CREATE TRIGGER track BEFORE INSERT ON \(table) FOR EACH ROW EXECUTE FUNCTION \(schema).first_fn()")
        try await client.exec("ALTER TABLE \(table) DISABLE TRIGGER track")
        func load() async throws -> TriggerInfo {
            let triggers = try await client.listTriggers(schema: schema, table: "items")
            XCTAssertEqual(triggers.count, 1)
            return try XCTUnwrap(triggers.first)
        }
        let original = try await load()
        let draft = "CREATE TRIGGER track AFTER UPDATE ON \(table) FOR EACH ROW WHEN (NEW.amount > 0) EXECUTE FUNCTION \(schema).second_fn()"
        try await client.replaceTrigger(original, inDatabase: TestCluster.database, definition: draft)
        let updated = try await load()
        XCTAssertEqual(updated.timing, "AFTER")
        XCTAssertEqual(updated.event, "UPDATE")
        XCTAssertTrue(updated.isDisabled)
        XCTAssertTrue(updated.actionStatement.contains("WHEN"))
        XCTAssertTrue(updated.actionStatement.contains("second_fn"))
        for (snapshot, invalid) in [(original, draft), (updated, draft.replacingOccurrences(of: "second_fn", with: "missing_fn")),
                                    (updated, draft.replacingOccurrences(of: "TRIGGER track", with: "TRIGGER other"))] {
            await assertThrowsAsync { try await client.replaceTrigger(snapshot, inDatabase: TestCluster.database, definition: invalid) }
            let after = try await load()
            XCTAssertEqual(after, updated)
        }
    }

    func testEditRoutinePreservesOverloadsAndRejectsStaleOrInvalidChanges() async throws {
        let client = try await connect()
        let schema = try await makeScratchSchema(on: client)
        try await client.exec("CREATE FUNCTION \(schema).example() RETURNS integer LANGUAGE sql AS 'SELECT 7'")
        try await client.exec("CREATE FUNCTION \(schema).example(integer) RETURNS integer LANGUAGE sql AS 'SELECT 9'")
        try await client.exec("CREATE PROCEDURE \(schema).example(text) LANGUAGE sql AS 'SELECT 4'")
        for (type, signature, body) in [(DBObjectType.function, "example()", "SELECT 7"), (.procedure, "example(text)", "SELECT 4")] {
            let object = DBObject(schema: schema, name: signature, type: type)
            let original = try await client.getObjectDDL(schema: schema, name: signature, type: type)
            let edited = original.replacingOccurrences(of: body, with: "SELECT 11")
            let saved = try await client.replaceRoutine(object, inDatabase: TestCluster.database, original: original, draft: edited)
            XCTAssertTrue(saved.contains("SELECT 11"))
            await assertThrowsAsync { try await client.replaceRoutine(object, inDatabase: TestCluster.database, original: original, draft: original) }
            await assertThrowsAsync { try await client.replaceRoutine(object, inDatabase: TestCluster.database, original: saved, draft: saved.replacingOccurrences(of: "SELECT 11", with: "SELECT FROM")) }
            let actual = try await client.getObjectDDL(schema: schema, name: signature, type: type)
            XCTAssertEqual(actual, saved)
        }
        let sibling = try await client.getObjectDDL(schema: schema, name: "example(integer)", type: .function)
        XCTAssertTrue(sibling.contains("SELECT 9"))
    }

    func testSchemasOnEveryServer() async throws {
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let schemas = try await client.listSchemas()
            XCTAssertTrue(schemas.contains("qa"), "\(server): \(schemas)")
            XCTAssertTrue(schemas.contains("public"), "\(server)")
            XCTAssertFalse(schemas.contains("pg_toast"), "\(server): system schemas must be hidden")
        }
    }

    func testRelationsOnEveryServer() async throws {
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let tables = names(try await client.listTables(schema: "qa"))
            for expected in ["people", "big_numbers", "Weird Table", "type_samples", "parent", "child",
                             "editable", "no_pk", "measurements"]
            {
                XCTAssertTrue(tables.contains(expected), "\(server): table \(expected) missing from \(tables)")
            }
            let views = names(try await client.listViews(schema: "qa"))
            XCTAssertEqual(views, ["adults"], "\(server)")
            let matviews = names(try await client.listMaterializedViews(schema: "qa"))
            XCTAssertEqual(matviews, ["mood_counts"], "\(server)")
            let sequences = names(try await client.listSequences(schema: "qa"))
            XCTAssertTrue(sequences.contains("ticket_seq"), "\(server): \(sequences)")
        }
    }

    func testRoutinesAndTypesOnEveryServer() async throws {
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let functions = names(try await client.listFunctions(schema: "qa"))
            XCTAssertTrue(functions.contains("add(integer, integer)"), "\(server): \(functions)")
            XCTAssertTrue(functions.contains("add(numeric, numeric)"), "\(server): overloads must be distinct")
            XCTAssertTrue(functions.contains("slow(double precision)"), "\(server)")
            XCTAssertFalse(functions.contains { $0.hasPrefix("audit_trigger") }, "\(server): trigger functions listed separately")

            let all = try await client.listAllSchemaObjects(schema: "qa")
            XCTAssertTrue(names(all.procedures).contains { $0.hasPrefix("touch_people") }, "\(server): \(names(all.procedures))")
            XCTAssertTrue(names(all.aggregates).contains { $0.hasPrefix("sum_sq") }, "\(server): \(names(all.aggregates))")
            XCTAssertTrue(names(all.operators).contains { $0.hasPrefix("===") }, "\(server): \(names(all.operators))")
            XCTAssertTrue(names(all.triggerFunctions).contains { $0.hasPrefix("audit_trigger") }, "\(server)")
            XCTAssertTrue(names(all.domains).contains("positive_int"), "\(server): \(names(all.domains))")

            let types = names(try await client.listTypes(schema: "qa"))
            XCTAssertTrue(types.contains("mood"), "\(server): \(types)")
            XCTAssertTrue(types.contains("point2"), "\(server): \(types)")
        }
    }

    func testColumnsAndKeysOnEveryServer() async throws {
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let columns = try await client.getColumns(schema: "qa", table: "people")
            XCTAssertEqual(columns.map(\.name), ["id", "name", "email", "age", "mood", "created_at"], "\(server)")
            let id = try XCTUnwrap(columns.first { $0.name == "id" })
            XCTAssertTrue(id.isPrimaryKey, "\(server)")
            XCTAssertNotNil(id.columnDefault, "\(server): serial default")
            XCTAssertFalse(try XCTUnwrap(columns.first { $0.name == "name" }).isNullable, "\(server)")
            XCTAssertTrue(try XCTUnwrap(columns.first { $0.name == "age" }).isNullable, "\(server)")

            let pk = try await client.getPrimaryKeys(schema: "qa", table: "people")
            XCTAssertEqual(pk, ["id"], "\(server)")
            let noPK = try await client.getPrimaryKeys(schema: "qa", table: "no_pk")
            XCTAssertEqual(noPK, [], "\(server)")

            let weird = try await client.getColumns(schema: "qa", table: "Weird Table")
            XCTAssertEqual(weird.map(\.name), ["Mixed Case", "with space", "quote\"d", "кириллица"], "\(server)")
        }
    }

    func testStructureFormatsPostgresTypesAndIncludesMaterializedViewColumns() async throws {
        let client = try await connect(.pg16)
        let schema = try await makeScratchSchema(on: client)
        let name = quoteIdent(schema)
        try await client.exec("""
            CREATE TYPE \(name).status AS ENUM ('ready', 'done');
            CREATE DOMAIN \(name).short_code AS varchar(7);
            CREATE TABLE \(name).items (
                id int GENERATED ALWAYS AS IDENTITY PRIMARY KEY, title varchar(24),
                amount numeric(10,2), states \(name).status[], code \(name).short_code
            );
            CREATE MATERIALIZED VIEW \(name).summary AS SELECT title, amount FROM \(name).items;
            """)
        let columns = try await client.getColumns(schema: schema, table: "items")
        XCTAssertEqual(columns.map(\.formattedDataType), [
            "integer", "character varying(24)", "numeric(10,2)", "\(schema).status[]", "\(schema).short_code",
        ])
        XCTAssertEqual(columns.map(\.dataType), ["integer", "character varying", "numeric", "ARRAY", "character varying"])
        XCTAssertTrue(columns.first?.isIdentity == true)
        XCTAssertTrue(columns.first?.isPrimaryKey == true)
        let summary = try await client.getColumns(schema: schema, table: "summary")
        XCTAssertEqual(summary.map(\.name), ["title", "amount"])
        XCTAssertEqual(summary.map(\.formattedDataType), ["character varying(24)", "numeric(10,2)"])
    }

    func testApproximateRowCount() async throws {
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let approx = try await client.getApproximateRowCount(schema: "qa", table: "big_numbers")
            XCTAssertEqual(Double(approx), 100_000, accuracy: 10_000, "\(server)")
        }
    }

    func testIndexesConstraintsTriggersPartitionsOnEveryServer() async throws {
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let indexes = try await client.listIndexes(schema: "qa", table: "people")
            let indexNames = Set(indexes.map(\.name))
            XCTAssertTrue(indexNames.isSuperset(of: ["people_pkey", "people_email_key", "people_age_idx"]), "\(server): \(indexNames)")
            XCTAssertTrue(indexes.first { $0.name == "people_pkey" }?.isPrimary == true, "\(server)")
            XCTAssertTrue(indexes.first { $0.name == "people_email_key" }?.isUnique == true, "\(server)")

            let constraints = try await client.listConstraints(schema: "qa", table: "child")
            let fk = constraints.first { $0.kind == .foreignKey }
            XCTAssertNotNil(fk, "\(server)")
            XCTAssertEqual(fk?.columns, ["parent_id"], "\(server)")
            XCTAssertEqual(fk?.referencedColumns, ["id"], "\(server)")

            let triggers = try await client.listTriggers(schema: "qa", table: "people")
            XCTAssertEqual(triggers.map(\.name), ["people_audit"], "\(server)")

            let partitions = try await client.listPartitions(schema: "qa", table: "measurements")
            XCTAssertEqual(Set(partitions.map(\.name)), ["qa.measurements_2026_h1", "qa.measurements_2026_h2"], "\(server)")

            let fks = try await client.listForeignKeys(schema: "qa")
            XCTAssertTrue(fks.contains { $0.table == "child" && $0.kind == .foreignKey }, "\(server)")
        }
    }

    func testDatabaseWideMetadataOnEveryServer() async throws {
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let databases = try await client.listDatabases()
            XCTAssertTrue(Set(databases).isSuperset(of: [TestCluster.database, TestCluster.otherDatabase]), "\(server): \(databases)")
            XCTAssertFalse(databases.contains("template0"), "\(server): templates hidden")

            let extensions = try await client.listExtensions()
            XCTAssertTrue(extensions.contains { $0.name == "plpgsql" && $0.isInstalled }, "\(server)")
            let available = try await client.listAvailableExtensions()
            XCTAssertFalse(available.isEmpty, "\(server)")

            let roles = try await client.listRoles()
            let readonly = roles.first { $0.name == TestCluster.user(.readonly) }
            XCTAssertNotNil(readonly, "\(server)")
            XCTAssertEqual(readonly?.isSuperuser, false, "\(server)")
            XCTAssertEqual(readonly?.canLogin, true, "\(server)")
        }
    }

    func testObjectDefinitionsOnEveryServer() async throws {
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let table = try await client.getObjectDDL(schema: "qa", name: "people", type: .table)
            XCTAssertTrue(table.contains("CREATE TABLE"), "\(server): \(table)")
            XCTAssertTrue(table.contains("email"), "\(server)")

            let view = try await client.getObjectDDL(schema: "qa", name: "adults", type: .view)
            XCTAssertTrue(view.localizedCaseInsensitiveContains("select"), "\(server): \(view)")

            let function = try await client.getObjectDDL(schema: "qa", name: "add(numeric, numeric)", type: .function)
            XCTAssertTrue(function.contains("FUNCTION"), "\(server): \(function)")
            XCTAssertTrue(function.contains("numeric"), "\(server): must resolve the right overload")

            let sequence = try await client.getObjectDDL(schema: "qa", name: "ticket_seq", type: .sequence)
            XCTAssertFalse(sequence.hasPrefix("-- Error"), "\(server): \(sequence)")

            let weird = try await client.getObjectDDL(schema: "qa", name: "Weird Table", type: .table)
            XCTAssertFalse(weird.hasPrefix("-- Error"), "\(server): \(weird)")

            for object in [DBObject(schema: "qa", name: "mood", type: .type),
                           DBObject(schema: "qa", name: "mood_counts", type: .materializedView)]
            {
                let ddl = try await client.getObjectDDL(schema: object.schema, name: object.name, type: object.type)
                XCTAssertFalse(ddl.hasPrefix("-- Error"), "\(server) \(object.name): \(ddl)")
            }
        }
    }

    func testFunctionMetadataForRunSheet() async throws {
        for server in TestCluster.Server.allCases {
            let client = try await connect(server)
            let meta = try await client.getFunctionMetadata(schema: "qa", name: "add(integer, integer)")
            XCTAssertEqual(meta.parameters.count, 2, "\(server)")
        }
    }

    func testCacheIsInvalidatedAfterDDL() async throws {
        let client = try await connect()
        let schema = try await makeScratchSchema(on: client)
        let before = try await client.listTables(schema: schema)
        XCTAssertTrue(before.isEmpty)
        try await client.exec("CREATE TABLE \(quoteIdent(schema)).fresh (id int)")
        let cached = try await client.listTables(schema: schema)
        XCTAssertTrue(cached.isEmpty, "Listing is cached until invalidated")
        await client.invalidateCache()
        let after = try await client.listTables(schema: schema)
        XCTAssertEqual(after.map(\.name), ["fresh"])
    }
}

import Foundation
import PostgresNIO

enum SchemaComparisonService {
    static func snapshot(schema: String, on connection: PostgresConnection) async throws -> [String: ComparedTable] {
        try await PostgresSession.withTransaction(on: connection, begin: "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY") {
            try await Self.configureComparison(schema, on: connection)
            return try await Self.readComparison(on: connection, schema: schema)
        }
    }

    static func apply(_ changes: [SchemaDifference], schema: String, expected: [String: ComparedTable], on connection: PostgresConnection) async throws {
        try await PostgresSession.withTransaction(on: connection, begin: "BEGIN ISOLATION LEVEL READ COMMITTED") {
            try await Self.configureComparison(schema, on: connection)
            let names = Set(changes.map { $0.id.table })
            for name in names.sorted() where expected[name] != nil {
                let table = quoteIdent(schema) + "." + quoteIdent(name)
                try await connection.query(PostgresQuery(unsafeSQL: "LOCK TABLE ONLY " + table + " IN ACCESS EXCLUSIVE MODE"), logger: connection.logger)
            }
            let current = try await Self.readComparison(on: connection, schema: schema, tables: Array(names))
            guard names.allSatisfy({ current[$0] == expected[$0] }) else {
                throw AppError.validationFailed(["Destination changed since comparison. Compare again."])
            }
            for statement in SchemaDifference.migrationSQL(for: changes) {
                let rows = try await connection.query(PostgresQuery(unsafeSQL: statement), logger: connection.logger)
                for try await _ in rows {}
            }
        }
    }

    private static func configureComparison(_ schema: String, on connection: PostgresConnection) async throws {
        let logger = connection.logger
        try await connection.query("SET LOCAL statement_timeout = '30s'", logger: logger)
        try await connection.query("SET LOCAL standard_conforming_strings = on", logger: logger)
        try await connection.query("SET LOCAL lock_timeout = '3s'", logger: logger)
        let rows = try await connection.query("""
            SELECT pg_catalog.set_config('search_path', 'pg_catalog, ' || pg_catalog.quote_ident(nspname) || ', pg_temp', true)
            FROM pg_catalog.pg_namespace WHERE nspname = \(schema) AND pg_catalog.has_schema_privilege(oid, 'USAGE')
            """, logger: logger)
        for try await _ in rows { return }
        throw AppError.validationFailed(["Schema does not exist or is inaccessible: " + schema])
    }

    private static func readComparison(on connection: PostgresConnection, schema: String, tables: [String]? = nil) async throws -> [String: ComparedTable] {
        let rows = try await connection.query("""
            SELECT c.relname::text, json_build_object(
                'ordinary', c.relkind = 'r' AND c.relpersistence = 'p'
                    AND NOT EXISTS (SELECT FROM pg_inherits WHERE inhparent = c.oid OR inhrelid = c.oid),
                'columns', COALESCE((SELECT json_agg(json_build_object(
                    'name', a.attname, 'type', format_type(a.atttypid, a.atttypmod),
                    'required', a.attnotnull, 'expression', pg_get_expr(d.adbin, d.adrelid),
                    'identity', a.attidentity, 'generated', a.attgenerated,
                    'collation', CASE WHEN a.attcollation <> t.typcollation THEN a.attcollation::regcollation::text END
                ) ORDER BY a.attnum) FROM pg_attribute a JOIN pg_type t ON t.oid = a.atttypid
                LEFT JOIN pg_attrdef d ON d.adrelid = c.oid AND d.adnum = a.attnum
                WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped), '[]'::json),
                'keys', COALESCE((SELECT json_object_agg(idx.relname, json_build_object(
                    'columns', ARRAY(SELECT a.attname FROM unnest(ix.indkey) WITH ORDINALITY k(num, pos)
                        JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = k.num
                        WHERE k.pos <= ix.indnkeyatts ORDER BY k.pos),
                    'references', COALESCE((SELECT json_agg(json_build_object(
                        'externalSchema', CASE WHEN cn.oid <> n.oid THEN cn.nspname END,
                        'table', child.relname, 'name', fk.conname,
                        'columns', ARRAY(SELECT a.attname FROM unnest(fk.conkey) WITH ORDINALITY k(num, pos)
                            JOIN pg_attribute a ON a.attrelid = child.oid AND a.attnum = k.num ORDER BY k.pos))
                        ORDER BY cn.nspname, child.relname, fk.conname)
                        FROM pg_constraint fk JOIN pg_class child ON child.oid = fk.conrelid
                        JOIN pg_namespace cn ON cn.oid = child.relnamespace
                        WHERE fk.contype = 'f' AND fk.confrelid = c.oid AND fk.conindid = idx.oid), '[]'::json)))
                    FROM pg_index ix JOIN pg_class idx ON idx.oid = ix.indexrelid
                    WHERE ix.indrelid = c.oid AND ix.indisunique), '{}'::json),
                'indexes', COALESCE((SELECT json_object_agg(ic.relname, json_build_object(
                    'unique', ix.indisunique, 'valid', ix.indisvalid,
                    'definition', CASE WHEN starts_with(def.sql, def.prefix || ' USING ')
                        THEN substr(def.sql, length(def.prefix) + 1) ELSE def.sql END))
                    FROM pg_index ix JOIN pg_class ic ON ic.oid = ix.indexrelid
                    CROSS JOIN LATERAL (SELECT pg_get_indexdef(ic.oid) AS sql,
                        format('CREATE %sINDEX %I ON %I.%I', CASE WHEN ix.indisunique THEN 'UNIQUE ' ELSE '' END,
                               ic.relname, n.nspname, c.relname) AS prefix) def
                    WHERE ix.indrelid = c.oid AND NOT EXISTS (SELECT FROM pg_constraint k
                        WHERE k.conindid = ic.oid AND k.contype IN ('p','u','x'))), '{}'::json),
                'constraints', COALESCE((SELECT json_object_agg(conname, pg_get_constraintdef(oid))
                    FROM pg_constraint WHERE conrelid = c.oid AND contype IN ('p','u','f','c','x')), '{}'::json)
            )::text
            FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = \(schema) AND c.relkind IN ('r','p')
              AND (\(tables == nil) OR c.relname::text = ANY(\(tables ?? [])::text[]))
            """, logger: connection.logger)
        var result: [String: ComparedTable] = [:]
        let decoder = JSONDecoder()
        for try await row in rows {
            let (name, json) = try row.decode((String, String).self)
            result[name] = try decoder.decode(ComparedTable.self, from: Data(json.utf8))
        }
        return result
    }
}

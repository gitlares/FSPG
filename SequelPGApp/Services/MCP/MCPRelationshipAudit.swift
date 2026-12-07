import Foundation

/// Catalog findings are observations or candidates. Optional data checks return
/// counts only and use the same read-only transaction path as MCP queries.
enum MCPRelationshipAudit {
    private static let pageSize = 40
    private static let sampleBudget = 5
    private static let sampleTypeOIDs = "('pg_catalog.int2'::pg_catalog.regtype, 'pg_catalog.int4'::pg_catalog.regtype, 'pg_catalog.int8'::pg_catalog.regtype, 'pg_catalog.uuid'::pg_catalog.regtype)"

    static func run(
        on client: any PostgresClientProtocol,
        schema: String,
        table: String?,
        offset: Int,
        sampleRows: Int
    ) async throws -> String {
        let result = try await client.runReadOnlyQuery(
            catalogSQL(schema: schema, table: table, offset: offset),
            maxRows: pageSize + 2, timeout: 8
        )
        var records = try result.rows.map { row in
            guard case let .text(json)? = row.first else {
                throw AppError.validationFailed(["The relationship catalog returned an unexpected result."])
            }
            return try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
        }
        let sourceCount = records.first?["source_tables"]?.intValue ?? 0
        if !records.isEmpty { records.removeFirst() }
        let hasMore = records.count > pageSize
        if hasMore { records.removeLast() }
        var remainingSamples = sampleBudget
        if sampleRows > 0 {
            for index in records.indices {
                try Task.checkCancellation()
                guard remainingSamples > 0 else {
                    records[index]["row_check"] = ["status": "not_checked_page_budget"]
                    continue
                }
                if let sample = try await sample(
                    records[index], on: client, rowLimit: sampleRows, remaining: &remainingSamples
                ) {
                    records[index]["row_check"] = sample
                }
            }
        }
        return JSONValue.object([
            "schema": .string(schema),
            "table": table.map(JSONValue.string) ?? .null,
            "visible_source_tables": .int(sourceCount),
            "findings": .array(records.map(JSONValue.object)),
            "next_offset": hasMore ? .int(offset + pageSize) : .null,
            "scope": "Readable tables in this schema. Existing foreign keys may reference other readable schemas. Missing-key candidates use same-schema, single-column, name-and-type matches. Exact duplicate definitions are flagged for review.",
            "row_check_scope": sampleRows > 0
                ? "Counts cover a bounded, unordered set of visible rows per relationship. Redundancy and business intent require independent review."
                : "Catalog only. Pass sample_rows to check a bounded set of eligible rows.",
        ]).encodedString
    }

    /// Candidate discovery is intentionally conservative. Exact catalog type
    /// and collation are required, and target keys must be valid, unconditional,
    /// immediate single-column unique indexes. Derive target table names from
    /// the source column so lookups can use the catalogs' name indexes.
    private static func catalogSQL(schema: String, table: String?, offset: Int) -> String {
        let schemaValue = quoteLiteral(.text(schema))
        let sourceFilter = table.map { "WHERE relname = \(quoteLiteral(.text($0)))" } ?? ""
        return """
        WITH relations AS (
            SELECT c.oid, c.relnamespace, n.nspname, c.relname, c.relrowsecurity
            FROM pg_catalog.pg_class c
            JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
            WHERE c.relkind IN ('r', 'p')
              AND pg_catalog.has_schema_privilege(n.oid, 'USAGE')
              AND pg_catalog.has_table_privilege(c.oid, 'SELECT')
        ), schema_tables AS (
            SELECT * FROM relations WHERE nspname = \(schemaValue)
        ), sources AS (
            SELECT * FROM schema_tables \(sourceFilter)
        ), foreign_keys AS (
            SELECT c.*, src.nspname AS source_schema, src.relname AS source_table,
                   dst.nspname AS target_schema, dst.relname AS target_table,
                   src.relrowsecurity OR dst.relrowsecurity AS has_rls,
                   pg_catalog.pg_get_constraintdef(c.oid) AS definition
            FROM pg_catalog.pg_constraint c
            JOIN sources src ON src.oid = c.conrelid
            JOIN relations dst ON dst.oid = c.confrelid
            WHERE c.contype = 'f' AND c.conparentid = 0
        ), existing AS (
            SELECT 'existing' AS kind, c.source_schema, c.source_table, c.target_schema, c.target_table,
                   cols.source_columns, cols.target_columns, cols.data_type, cols.sample_supported,
                   c.has_rls, c.conname AS constraint_name, c.definition,
                   c.convalidated AS validated,
                   coalesce((pg_catalog.to_jsonb(c)->>'conenforced')::boolean, true) AS enforced,
                   CASE WHEN c.confmatchtype = 'f' THEN cols.all_nullable ELSE cols.any_nullable END AS optional,
                   count(*) OVER (
                       PARTITION BY c.conrelid, c.confrelid, c.conkey, c.confkey, c.conpfeqop,
                                    c.definition, c.convalidated, pg_catalog.to_jsonb(c)->>'conenforced'
                   ) > 1 AS possible_duplicate,
                   NULL::bigint AS candidate_targets
            FROM foreign_keys c
            CROSS JOIN LATERAL (
                SELECT array_agg(sa.attname::text ORDER BY k.ordinality) AS source_columns,
                       array_agg(ta.attname::text ORDER BY k.ordinality) AS target_columns,
                       CASE WHEN count(*) = 1 AND bool_and(sa.atttypid = ta.atttypid
                            AND sa.attcollation = ta.attcollation)
                            THEN min(pg_catalog.format_type(sa.atttypid, NULL)) END AS data_type,
                       count(*) = 1 AND bool_and(sa.atttypid = ta.atttypid
                            AND sa.atttypid IN \(sampleTypeOIDs)) AS sample_supported,
                       bool_and(NOT sa.attnotnull) AS all_nullable,
                       bool_or(NOT sa.attnotnull) AS any_nullable
                FROM unnest(c.conkey, c.confkey) WITH ORDINALITY AS k(source_attnum, target_attnum, ordinality)
                JOIN pg_catalog.pg_attribute sa ON sa.attrelid = c.conrelid AND sa.attnum = k.source_attnum
                JOIN pg_catalog.pg_attribute ta ON ta.attrelid = c.confrelid AND ta.attnum = k.target_attnum
            ) cols
        ), candidates AS (
            SELECT 'possible_missing' AS kind,
                   src.nspname AS source_schema, src.relname AS source_table,
                   src.nspname AS target_schema, dst.relname AS target_table,
                   ARRAY[a.attname::text] AS source_columns, ARRAY[dst.attname::text] AS target_columns,
                   pg_catalog.format_type(a.atttypid, NULL) AS data_type,
                   a.atttypid IN \(sampleTypeOIDs) AS sample_supported,
                   src.relrowsecurity OR dst.relrowsecurity AS has_rls,
                   NULL::name AS constraint_name, NULL::text AS definition,
                   NULL::boolean AS validated, NULL::boolean AS enforced,
                   NOT a.attnotnull AS optional, false AS possible_duplicate,
                   count(*) OVER (PARTITION BY src.oid, a.attnum) AS candidate_targets
            FROM sources src
            JOIN pg_catalog.pg_attribute a ON a.attrelid = src.oid AND a.attnum > 0 AND NOT a.attisdropped
            CROSS JOIN LATERAL pg_catalog.regexp_match(a.attname::text, '^(.*)_(id|uuid)$') AS name_parts(parts)
            CROSS JOIN LATERAL (
                SELECT DISTINCT d.relname, d.relrowsecurity, key.attname
                FROM pg_catalog.pg_class d
                JOIN pg_catalog.pg_attribute key ON key.attrelid = d.oid
                    AND key.attname = name_parts.parts[2]::name
                JOIN pg_catalog.pg_index i ON i.indrelid = d.oid AND i.indkey[0] = key.attnum
                WHERE d.relnamespace = src.relnamespace
                  AND d.relname IN (name_parts.parts[1]::name, (name_parts.parts[1] || 's')::name)
                  AND d.oid <> src.oid AND d.relkind IN ('r', 'p')
                  AND pg_catalog.has_table_privilege(d.oid, 'SELECT')
                  AND key.atttypid = a.atttypid AND key.attcollation = a.attcollation AND NOT key.attisdropped
                  AND i.indisunique AND i.indisvalid AND i.indimmediate
                  AND i.indnkeyatts = 1 AND i.indpred IS NULL AND i.indexprs IS NULL
            ) dst
            WHERE NOT EXISTS (
                SELECT 1 FROM pg_catalog.pg_constraint f
                WHERE f.conrelid = src.oid AND f.contype = 'f' AND a.attnum = ANY(f.conkey)
            )
        ), findings AS (
            SELECT * FROM existing
            UNION ALL
            SELECT * FROM candidates
        ), page AS (
            SELECT * FROM findings
            ORDER BY kind, source_table, source_columns, target_schema, target_table, target_columns, constraint_name
            LIMIT \(pageSize + 1) OFFSET \(offset)
        )
        SELECT item FROM (
            SELECT 0 AS position, pg_catalog.jsonb_build_object('source_tables', (SELECT count(*) FROM sources))::text AS item
            UNION ALL
            SELECT row_number() OVER (
                ORDER BY kind, source_table, source_columns, target_schema, target_table, target_columns, constraint_name
            ), pg_catalog.to_jsonb(page)::text
            FROM page
        ) ordered
        ORDER BY position
        """
    }

    private static func sample(
        _ finding: [String: JSONValue],
        on client: any PostgresClientProtocol,
        rowLimit: Int,
        remaining: inout Int
    ) async throws -> JSONValue? {
        if finding["has_rls"]?.boolValue == true { return ["status": "not_checked_row_level_security"] }
        guard finding["sample_supported"]?.boolValue == true,
              case let .array(sourceColumns)? = finding["source_columns"], sourceColumns.count == 1,
              case let .array(targetColumns)? = finding["target_columns"], targetColumns.count == 1,
              let sourceColumn = sourceColumns.first?.stringValue, let targetColumn = targetColumns.first?.stringValue,
              let sourceSchema = finding["source_schema"]?.stringValue, let sourceTable = finding["source_table"]?.stringValue,
              let targetSchema = finding["target_schema"]?.stringValue, let targetTable = finding["target_table"]?.stringValue
        else { return ["status": "not_checked_composite_or_unsupported_type"] }
        remaining -= 1
        let source = "\(quoteIdent(sourceSchema)).\(quoteIdent(sourceTable))"
        let target = "\(quoteIdent(targetSchema)).\(quoteIdent(targetTable))"
        let sql = """
        SELECT count(*) AS rows_checked,
               count(*) FILTER (WHERE sampled.fk IS NULL) AS null_keys,
               count(*) FILTER (WHERE sampled.fk IS NOT NULL AND NOT EXISTS (
                   SELECT 1 FROM \(target) t WHERE t.\(quoteIdent(targetColumn)) OPERATOR(pg_catalog.=) sampled.fk
               )) AS unmatched
        FROM (SELECT \(quoteIdent(sourceColumn)) AS fk FROM \(source) LIMIT \(rowLimit)) sampled
        """
        do {
            let result = try await client.runReadOnlyQuery(sql, maxRows: 1, timeout: 2)
            guard let row = result.rows.first, row.count == 3,
                  case let .text(checked) = row[0], let checkedCount = Int(checked),
                  case let .text(nulls) = row[1], let nullCount = Int(nulls),
                  case let .text(unmatched) = row[2], let unmatchedCount = Int(unmatched)
            else { return ["status": "not_checked_unexpected_result"] }
            return [
                "status": "checked_visible_rows", "rows_checked": .int(checkedCount), "null_keys": .int(nullCount),
                "matched": .int(checkedCount - nullCount - unmatchedCount), "unmatched": .int(unmatchedCount),
            ]
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            return ["status": "check_failed", "reason": .string(error.localizedDescription)]
        }
    }
}

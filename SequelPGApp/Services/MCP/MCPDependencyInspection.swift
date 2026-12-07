import Foundation

/// Reports direct PostgreSQL catalog dependencies without reading user rows.
enum MCPDependencyInspection {
    private static let pageSize = 40

    enum Target {
        case table
        case column(String)
        case key(String)
    }

    static func run(
        on client: any PostgresClientProtocol, schema: String, table: String, target: Target, offset: Int
    ) async throws -> String {
        let result = try await client.runReadOnlyQuery(
            sql(schema: schema, table: table, target: target, offset: offset), maxRows: 1, timeout: 8
        )
        guard case let .text(report)? = result.rows.first?.first else {
            throw ToolError("The requested table, column, or key was not found or is not visible to the shared role.")
        }
        return report
    }

    private static func sql(schema: String, table: String, target: Target, offset: Int) -> String {
        let (kind, name): (String, String) = switch target {
        case .table: ("table", "NULL")
        case let .column(column): ("column", quoteLiteral(.text(column)))
        case let .key(key): ("key", quoteLiteral(.text(key)))
        }
        return """
        WITH selected_table AS (
            SELECT c.oid, n.nspname, c.relname
            FROM pg_catalog.pg_class c
            JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = \(quoteLiteral(.text(schema))) AND c.relname = \(quoteLiteral(.text(table)))
              AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
              AND pg_catalog.has_schema_privilege(n.oid, 'USAGE')
              AND pg_catalog.has_table_privilege(c.oid, 'SELECT')
        ), focus AS MATERIALIZED (
            SELECT t.*, input.kind, input.name, a.attnum,
                   k.oid AS constraint_oid,
                   CASE WHEN k.contype <> 'f' THEN nullif(k.conindid, 0)
                        WHEN k.oid IS NULL THEN i.indexrelid END AS index_oid
            FROM selected_table t
            CROSS JOIN (VALUES ('\(kind)', \(name)::text)) input(kind, name)
            LEFT JOIN pg_catalog.pg_attribute a ON input.kind = 'column' AND a.attrelid = t.oid
                AND a.attname::text = input.name AND a.attnum > 0 AND NOT a.attisdropped
            LEFT JOIN pg_catalog.pg_constraint k ON input.kind = 'key' AND k.conrelid = t.oid
                AND k.conname::text = input.name AND k.contype IN ('p', 'u', 'f', 'x')
            LEFT JOIN pg_catalog.pg_class idx ON input.kind = 'key' AND idx.relname::text = input.name
                AND idx.relkind IN ('i', 'I') AND idx.relnamespace =
                    (SELECT relnamespace FROM pg_catalog.pg_class WHERE oid = t.oid)
            LEFT JOIN pg_catalog.pg_index i ON i.indexrelid = idx.oid AND i.indrelid = t.oid AND i.indisunique
            WHERE input.kind = 'table' OR a.attnum IS NOT NULL OR k.oid IS NOT NULL OR i.indexrelid IS NOT NULL
        ), catalog_edges AS (
            SELECT d.classid, d.objid, d.objsubid, d.deptype::text AS reason
            FROM focus f
            JOIN pg_catalog.pg_depend d ON d.refclassid = 'pg_catalog.pg_class'::regclass
                AND d.refobjid = f.oid AND (f.kind = 'table' OR d.refobjsubid = f.attnum)
            UNION ALL
            SELECT d.classid, d.objid, d.objsubid, d.deptype::text
            FROM focus f
            JOIN pg_catalog.pg_depend d ON d.refclassid = 'pg_catalog.pg_constraint'::regclass
                AND d.refobjid = f.constraint_oid
            UNION ALL
            SELECT d.classid, d.objid, d.objsubid, d.deptype::text
            FROM focus f
            JOIN pg_catalog.pg_depend d ON d.refclassid = 'pg_catalog.pg_class'::regclass
                AND d.refobjid = f.index_oid
            WHERE d.classid <> 'pg_catalog.pg_constraint'::regclass OR d.objid IS DISTINCT FROM f.constraint_oid
            UNION ALL
            SELECT 'pg_catalog.pg_constraint'::regclass::oid, c.oid, 0,
                   CASE WHEN c.confrelid = f.oid AND (f.kind <> 'column' OR f.attnum = ANY(c.confkey))
                        THEN 'referencing_foreign_key' ELSE 'local_foreign_key' END
            FROM focus f
            JOIN pg_catalog.pg_constraint c ON c.contype = 'f' AND (
                (f.kind = 'table' AND (c.confrelid = f.oid OR c.conrelid = f.oid))
                OR (f.kind = 'column' AND ((c.confrelid = f.oid AND f.attnum = ANY(c.confkey))
                    OR (c.conrelid = f.oid AND f.attnum = ANY(c.conkey))))
                OR (f.kind = 'key' AND c.confrelid = f.oid AND c.conindid = f.index_oid)
            )
            WHERE c.oid IS DISTINCT FROM f.constraint_oid
        ), objects AS (
            SELECT CASE WHEN rewrite.rulename = '_RETURN' THEN 'pg_catalog.pg_class'::regclass::oid
                        ELSE e.classid END AS classid,
                   CASE WHEN rewrite.rulename = '_RETURN' THEN rewrite.ev_class ELSE e.objid END AS objid,
                   e.objsubid, e.reason,
                   coalesce(i.indrelid, relation.oid, rewrite.ev_class, k.conrelid,
                            trigger.tgrelid, attribute.adrelid, policy.polrelid) AS owner_oid,
                   routine.oid AS routine_oid, routine.pronamespace, k.confrelid
            FROM catalog_edges e
            LEFT JOIN pg_catalog.pg_class relation ON e.classid = 'pg_catalog.pg_class'::regclass AND relation.oid = e.objid
            LEFT JOIN pg_catalog.pg_index i ON i.indexrelid = relation.oid
            LEFT JOIN pg_catalog.pg_rewrite rewrite ON e.classid = 'pg_catalog.pg_rewrite'::regclass AND rewrite.oid = e.objid
            LEFT JOIN pg_catalog.pg_constraint k ON e.classid = 'pg_catalog.pg_constraint'::regclass AND k.oid = e.objid
            LEFT JOIN pg_catalog.pg_trigger trigger ON e.classid = 'pg_catalog.pg_trigger'::regclass AND trigger.oid = e.objid
            LEFT JOIN pg_catalog.pg_attrdef attribute ON e.classid = 'pg_catalog.pg_attrdef'::regclass AND attribute.oid = e.objid
            LEFT JOIN pg_catalog.pg_policy policy ON e.classid = 'pg_catalog.pg_policy'::regclass AND policy.oid = e.objid
            LEFT JOIN pg_catalog.pg_proc routine ON e.classid = 'pg_catalog.pg_proc'::regclass AND routine.oid = e.objid
            WHERE trigger.tgisinternal IS DISTINCT FROM true
        ), visible AS (
            SELECT o.classid, o.objid, o.objsubid, array_agg(DISTINCT o.reason ORDER BY o.reason) AS evidence
            FROM objects o
            CROSS JOIN focus f
            LEFT JOIN pg_catalog.pg_class owner ON owner.oid = o.owner_oid
            LEFT JOIN pg_catalog.pg_class referenced ON referenced.oid = o.confrelid
            WHERE ((owner.oid IS NOT NULL AND pg_catalog.has_schema_privilege(owner.relnamespace, 'USAGE')
                    AND pg_catalog.has_table_privilege(owner.oid, 'SELECT'))
                OR (o.routine_oid IS NOT NULL AND pg_catalog.has_schema_privilege(o.pronamespace, 'USAGE')
                    AND pg_catalog.has_function_privilege(o.routine_oid, 'EXECUTE')))
              AND (referenced.oid IS NULL OR (pg_catalog.has_schema_privilege(referenced.relnamespace, 'USAGE')
                    AND pg_catalog.has_table_privilege(referenced.oid, 'SELECT')))
              AND NOT (o.classid = 'pg_catalog.pg_class'::regclass AND o.objid = f.oid
                    AND (o.objsubid = 0 OR o.objsubid = f.attnum))
            GROUP BY o.classid, o.objid, o.objsubid
        ), page AS (
            SELECT CASE WHEN 'referencing_foreign_key' = ANY(v.evidence) THEN 0
                        WHEN 'n' = ANY(v.evidence) THEN 1 ELSE 2 END AS priority,
                   identified.type, identified.identity, v.evidence,
                   CASE WHEN v.classid = 'pg_catalog.pg_constraint'::regclass
                        THEN pg_catalog.pg_get_constraintdef(v.objid) END AS definition
            FROM visible v
            CROSS JOIN LATERAL pg_catalog.pg_identify_object(v.classid, v.objid, v.objsubid) identified
            ORDER BY priority, identified.type, identified.identity, v.classid, v.objid, v.objsubid
            LIMIT \(pageSize) OFFSET \(offset)
        )
        SELECT pg_catalog.jsonb_build_object(
            'target', pg_catalog.jsonb_build_object('schema', f.nspname, 'table', f.relname, 'kind', f.kind, 'name', f.name),
            'total', (SELECT count(*) FROM visible),
            'dependencies', coalesce((SELECT jsonb_agg(to_jsonb(p) - 'priority' ORDER BY p.priority, p.type, p.identity) FROM page p), '[]'),
            'next_offset', CASE WHEN (SELECT count(*) FROM visible) > \(offset + pageSize) THEN \(offset + pageSize) END,
            'scope', 'Direct catalog dependencies visible to this role. Evidence includes PostgreSQL pg_depend codes (n = normal, a = automatic, i = internal). Follow dependent objects for indirect impact. Dynamic SQL, string-body routines without recorded dependencies, and external code require separate review.'
        )::text
        FROM focus f
        """
    }
}

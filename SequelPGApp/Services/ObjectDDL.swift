import PostgresNIO

extension DatabaseClient {
    /// Splits a signature like "my_func(integer, text)" into ("my_func", "integer, text").
    /// Returns (name, "") when no parentheses are present.
    func splitFunctionSignature(_ name: String) -> (base: String, args: String) {
        guard let parenIdx = name.firstIndex(of: "("), name.hasSuffix(")") else {
            return (name, "")
        }
        let base = String(name[name.startIndex ..< parenIdx])
        let argsStart = name.index(after: parenIdx)
        let argsEnd = name.index(before: name.endIndex)
        let args = argsStart < argsEnd ? String(name[argsStart ..< argsEnd]) : ""
        return (base, args)
    }

    /// Builds the parameterized lookup query for each DDL object type.
    /// Schema/name are always bound as parameters — both in WHERE filters
    /// and in the `CREATE …` string reconstructions, where text parameters
    /// concatenate into the output just like string literals did.
    func makeObjectDDLQuery(schema: String, name: String, type: DBObjectType) -> PostgresQuery {
        switch type {
        case .function, .procedure, .triggerFunction:
            // A scalar subquery rejects ambiguous legacy bare names.
            return """
                SELECT (SELECT pg_get_functiondef(p.oid)
                        FROM pg_proc p JOIN pg_namespace n ON p.pronamespace = n.oid
                        WHERE n.nspname = \(schema)
                          AND (\(unescaped: CatalogSignature.routine) = \(name) OR p.proname = \(name)))
                """
        case .aggregate:
            // pg_get_functiondef errors on aggregate OIDs ("is an aggregate
            // function"), so reconstruct CREATE AGGREGATE from pg_aggregate
            // ourselves: state transition function (SFUNC), state type (STYPE),
            // optional final function and initial value.
            let (baseName, _) = splitFunctionSignature(name)
            return """
                SELECT 'CREATE AGGREGATE ' || n.nspname || '.' || p.proname
                    || '(' || COALESCE(pg_get_function_identity_arguments(p.oid), '') || ') ('
                    || chr(10) || '  SFUNC = ' || a.aggtransfn::regproc::text
                    || ',' || chr(10) || '  STYPE = ' || pg_catalog.format_type(a.aggtranstype, NULL)
                    || CASE WHEN a.aggfinalfn <> 0
                            THEN ',' || chr(10) || '  FINALFUNC = ' || a.aggfinalfn::regproc::text
                            ELSE '' END
                    || CASE WHEN a.agginitval IS NOT NULL
                            THEN ',' || chr(10) || '  INITCOND = ' || quote_literal(a.agginitval)
                            ELSE '' END
                    || chr(10) || ');'
                FROM pg_aggregate a
                JOIN pg_proc p ON p.oid = a.aggfnoid
                JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = \(schema) AND p.proname = \(baseName)
                LIMIT 1
                """
        case .view:
            return """
                SELECT 'CREATE OR REPLACE VIEW ' || \(schema) || '.' || \(name) || ' AS ' || chr(10) || pg_get_viewdef(c.oid, true)
                FROM pg_class c
                JOIN pg_namespace n ON c.relnamespace = n.oid
                WHERE n.nspname = \(schema) AND c.relname = \(name) AND c.relkind = 'v'
                """
        case .materializedView:
            return """
                SELECT 'CREATE MATERIALIZED VIEW ' || \(schema) || '.' || \(name) || ' AS ' || chr(10) || pg_get_viewdef(c.oid, true)
                FROM pg_class c
                JOIN pg_namespace n ON c.relnamespace = n.oid
                WHERE n.nspname = \(schema) AND c.relname = \(name) AND c.relkind = 'm'
                """
        case .sequence:
            return """
                SELECT 'CREATE SEQUENCE ' || \(schema) || '.' || \(name) || chr(10)
                    || '  INCREMENT ' || increment_by || chr(10)
                    || '  MINVALUE ' || min_value || chr(10)
                    || '  MAXVALUE ' || max_value || chr(10)
                    || '  START ' || start_value || chr(10)
                    || '  CACHE ' || cache_size
                    || CASE WHEN cycle THEN chr(10) || '  CYCLE' ELSE '' END || ';'
                FROM pg_sequences
                WHERE schemaname = \(schema) AND sequencename = \(name)
                """
        case .type:
            return """
                SELECT CASE t.typtype
                    WHEN 'e' THEN 'CREATE TYPE ' || \(schema) || '.' || \(name) || ' AS ENUM (' || chr(10)
                        || string_agg('  ' || quote_literal(e.enumlabel), ',' || chr(10) ORDER BY e.enumsortorder)
                        || chr(10) || ');'
                    WHEN 'c' THEN 'CREATE TYPE ' || \(schema) || '.' || \(name) || ' AS (' || chr(10)
                        || (SELECT string_agg('  ' || a.attname || ' ' || pg_catalog.format_type(a.atttypid, a.atttypmod), ',' || chr(10) ORDER BY a.attnum)
                            FROM pg_attribute a WHERE a.attrelid = t.typrelid AND a.attnum > 0 AND NOT a.attisdropped)
                        || chr(10) || ');'
                    WHEN 'd' THEN pg_catalog.format_type(t.oid, NULL)
                    ELSE '-- Type definition not available'
                END AS ddl
                FROM pg_type t
                JOIN pg_namespace n ON t.typnamespace = n.oid
                LEFT JOIN pg_enum e ON t.typtype = 'e' AND e.enumtypid = t.oid
                WHERE n.nspname = \(schema) AND t.typname = \(name)
                GROUP BY t.typtype, t.typrelid, t.oid
                """
        case .domain:
            return """
                SELECT 'CREATE DOMAIN ' || \(schema) || '.' || \(name) || ' AS '
                    || pg_catalog.format_type(t.typbasetype, t.typtypmod)
                    || COALESCE(' DEFAULT ' || t.typdefault, '')
                    || COALESCE(chr(10) || string_agg('  CONSTRAINT ' || con.conname || ' ' || pg_get_constraintdef(con.oid), chr(10)), '')
                    || ';'
                FROM pg_type t
                JOIN pg_namespace n ON t.typnamespace = n.oid
                LEFT JOIN pg_constraint con ON con.contypid = t.oid
                WHERE n.nspname = \(schema) AND t.typname = \(name)
                GROUP BY t.typbasetype, t.typtypmod, t.typdefault
                """
        case .collation:
            return """
                SELECT 'CREATE COLLATION ' || \(schema) || '.' || \(name) || ' ('
                    || 'LOCALE = ' || quote_literal(COALESCE(c.collcollate, ''))
                    || ');'
                FROM pg_collation c
                JOIN pg_namespace n ON c.collnamespace = n.oid
                WHERE n.nspname = \(schema) AND c.collname = \(name)
                """
        case .foreignTable:
            return """
                SELECT 'CREATE FOREIGN TABLE ' || \(schema) || '.' || \(name) || ' (' || chr(10)
                    || string_agg('  ' || a.attname || ' ' || pg_catalog.format_type(a.atttypid, a.atttypmod), ',' || chr(10) ORDER BY a.attnum)
                    || chr(10) || ') SERVER ' || s.srvname || ';'
                FROM pg_class c
                JOIN pg_namespace n ON c.relnamespace = n.oid
                JOIN pg_foreign_table ft ON ft.ftrelid = c.oid
                JOIN pg_foreign_server s ON ft.ftserver = s.oid
                JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
                WHERE n.nspname = \(schema) AND c.relname = \(name)
                GROUP BY s.srvname
                """
        case .ftsConfiguration:
            return "SELECT '-- FTS Configuration: ' || \(name) || chr(10) || '-- Use pg_ts_config_map for details'"
        case .ftsDictionary:
            return "SELECT '-- FTS Dictionary: ' || \(name) || chr(10) || '-- Use pg_ts_dict for details'"
        case .ftsParser:
            return "SELECT '-- FTS Parser: ' || \(name) || chr(10) || '-- Use pg_ts_parser for details'"
        case .ftsTemplate:
            return "SELECT '-- FTS Template: ' || \(name) || chr(10) || '-- Use pg_ts_template for details'"
        case .operator:
            return """
                SELECT '-- Operator: ' || o.oprname || chr(10)
                    || '-- Left type: ' || COALESCE(lt.typname, 'NONE') || chr(10)
                    || '-- Right type: ' || COALESCE(rt.typname, 'NONE') || chr(10)
                    || '-- Result type: ' || res.typname || chr(10)
                    || '-- Function: ' || p.proname
                FROM pg_operator o
                JOIN pg_namespace n ON o.oprnamespace = n.oid
                LEFT JOIN pg_type lt ON o.oprleft = lt.oid
                LEFT JOIN pg_type rt ON o.oprright = rt.oid
                JOIN pg_type res ON o.oprresult = res.oid
                JOIN pg_proc p ON o.oprcode = p.oid
                WHERE n.nspname = \(schema) AND \(unescaped: CatalogSignature.operator) = \(name)
                LIMIT 1
                """
        case .table:
            // Reconstruct CREATE TABLE from pg_catalog. PostgreSQL has no built-in
            // pg_get_tabledef(), so we compose:
            //   - column definitions (type, default, NOT NULL, generated/identity)
            //   - table-level constraints (PK, UNIQUE, FK, CHECK, EXCLUDE)
            //   - PARTITION BY clause for partitioned parents (relkind 'p')
            //   - secondary CREATE INDEX statements (skip the ones backing constraints)
            //   - table and column comments
            return """
                WITH t AS (
                    SELECT c.oid AS reloid, n.nspname AS schema, c.relname AS name, c.relkind
                    FROM pg_class c
                    JOIN pg_namespace n ON c.relnamespace = n.oid
                    WHERE n.nspname = \(schema) AND c.relname = \(name) AND c.relkind IN ('r', 'p')
                ),
                cols AS (
                    SELECT
                        a.attnum,
                        quote_ident(a.attname) AS col_name,
                        pg_catalog.format_type(a.atttypid, a.atttypmod) AS col_type,
                        CASE WHEN a.attnotnull THEN ' NOT NULL' ELSE '' END AS null_clause,
                        CASE
                            WHEN a.attidentity = 'a' THEN ' GENERATED ALWAYS AS IDENTITY'
                            WHEN a.attidentity = 'd' THEN ' GENERATED BY DEFAULT AS IDENTITY'
                            WHEN a.attgenerated = 's' THEN ' GENERATED ALWAYS AS (' || pg_get_expr(d.adbin, d.adrelid) || ') STORED'
                            WHEN d.adbin IS NOT NULL THEN ' DEFAULT ' || pg_get_expr(d.adbin, d.adrelid)
                            ELSE ''
                        END AS def_clause
                    FROM pg_attribute a
                    JOIN t ON a.attrelid = t.reloid
                    LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
                    WHERE a.attnum > 0 AND NOT a.attisdropped
                ),
                column_lines AS (
                    SELECT string_agg('    ' || col_name || ' ' || col_type || def_clause || null_clause,
                                      E',\n' ORDER BY attnum) AS list
                    FROM cols
                ),
                cons AS (
                    SELECT
                        con.conname,
                        pg_get_constraintdef(con.oid) AS def,
                        CASE con.contype
                            WHEN 'p' THEN 1 WHEN 'u' THEN 2 WHEN 'f' THEN 3
                            WHEN 'c' THEN 4 WHEN 'x' THEN 5 ELSE 6
                        END AS sort_order
                    FROM pg_constraint con
                    JOIN t ON con.conrelid = t.reloid
                    -- PG17+ stores NOT NULL as named constraints (contype 'n').
                    -- They're already covered by the per-column "NOT NULL" we
                    -- emit, so skip them to avoid duplicate CONSTRAINT lines.
                    WHERE con.contype <> 'n'
                ),
                constraint_lines AS (
                    SELECT string_agg('    CONSTRAINT ' || quote_ident(conname) || ' ' || def,
                                      E',\n' ORDER BY sort_order, conname) AS list
                    FROM cons
                ),
                partition_clause AS (
                    SELECT ' PARTITION BY ' || pg_get_partkeydef(t.reloid) AS clause
                    FROM t
                    WHERE t.relkind = 'p' AND pg_get_partkeydef(t.reloid) IS NOT NULL
                ),
                indexes_def AS (
                    SELECT string_agg(pg_get_indexdef(i.indexrelid) || ';',
                                      E'\n' ORDER BY ic.relname) AS list
                    FROM pg_index i
                    JOIN pg_class ic ON ic.oid = i.indexrelid
                    JOIN t ON i.indrelid = t.reloid
                    WHERE NOT EXISTS (
                        SELECT 1 FROM pg_constraint cn WHERE cn.conindid = i.indexrelid
                    )
                ),
                table_comment AS (
                    SELECT 'COMMENT ON TABLE ' || quote_ident(t.schema) || '.' || quote_ident(t.name)
                        || ' IS ' || quote_literal(obj_description(t.reloid, 'pg_class')) || ';' AS line
                    FROM t
                    WHERE obj_description(t.reloid, 'pg_class') IS NOT NULL
                ),
                column_comments AS (
                    SELECT string_agg(
                        'COMMENT ON COLUMN ' || quote_ident(t.schema) || '.' || quote_ident(t.name)
                        || '.' || quote_ident(a.attname) || ' IS '
                        || quote_literal(col_description(a.attrelid, a.attnum)) || ';',
                        E'\n' ORDER BY a.attnum
                    ) AS list
                    FROM pg_attribute a
                    JOIN t ON a.attrelid = t.reloid
                    WHERE a.attnum > 0 AND NOT a.attisdropped
                      AND col_description(a.attrelid, a.attnum) IS NOT NULL
                )
                SELECT 'CREATE TABLE ' || quote_ident(t.schema) || '.' || quote_ident(t.name) || E' (\n'
                    || (SELECT list FROM column_lines)
                    || COALESCE(E',\n' || (SELECT list FROM constraint_lines WHERE list IS NOT NULL), '')
                    || E'\n)'
                    || COALESCE((SELECT clause FROM partition_clause), '')
                    || ';'
                    || COALESCE(E'\n\n' || (SELECT list FROM indexes_def WHERE list IS NOT NULL), '')
                    || COALESCE(E'\n\n' || (SELECT line FROM table_comment), '')
                    || COALESCE(E'\n\n' || (SELECT list FROM column_comments WHERE list IS NOT NULL), '')
                FROM t
                """
        }
    }
}

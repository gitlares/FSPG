<div align="center">

<img src="docs/branding/FSPG.svg" width="128" height="128" alt="FS Postgree elephant and database icon">

<h1>FS Postgree</h1>

<p><strong>Fast &amp; Simple</strong> · A native PostgreSQL workspace for the Mac</p>

<p>
  <img alt="macOS 14.4 or later" src="https://img.shields.io/badge/macOS-14.4%2B-30363d?logo=apple&amp;logoColor=white">
  <img alt="Apple Silicon M1 or later" src="https://img.shields.io/badge/Apple_Silicon-M1%2B-73A822">
  <img alt="Bundled PostgreSQL tools 15 to 19" src="https://img.shields.io/badge/PostgreSQL_tools-15%E2%80%9319-416681?logo=postgresql&amp;logoColor=white">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-476918"></a>
</p>

<p><a href="https://gitlares.github.io/FSPG/">Website</a> · <a href="https://github.com/gitlares/FSPG/releases/tag/v0.1.0-beta.10">Download Beta 10</a> · <a href="#requirements">Build from source</a> · <a href="#comparing-schemas">Compare schemas</a> · <a href="CHANGELOG.fork.md">Changelog</a> · <a href="https://github.com/gitlares/FSPG/issues">Report an issue</a></p>

</div>

FSPG is a free, open-source PostgreSQL client for Apple Silicon Macs and an independently maintained fork of [SequelPG](https://github.com/mihailShumilov/SequelPG). Use it to browse and edit data, prepare schema changes, or investigate relationships from an assistant you connect through MCP.

| Working with data | Working with schemas |
| --- | --- |
| **Browse and edit** rows in a native grid. Follow a foreign key to its referenced row. | **Compare two schemas** across servers. Inspect changed keys and their dependencies before applying SQL. |
| **[Import a CSV](#importing-csv)** to insert or update rows. Use a transaction to roll back on error. | **[Clone a database](#cloning-a-database)** into a new destination and watch the copy progress. |
| **[Audit relationships](#ai-assistants-mcp)** for missing or duplicate key candidates. Verify candidates with bounded row counts. | **[Inspect dependencies](#ai-assistants-mcp)** on a table, column or key before changing it. |

## Install or update Beta 10

**New install.** Download and unzip [Beta 10](https://github.com/gitlares/FSPG/releases/tag/v0.1.0-beta.10), then move FSPG.app to Applications. It requires Apple Silicon and macOS 14.4 or later. The app is signed ad hoc and has no Apple notarization, so macOS may require an extra approval on first launch. See [Apple’s installation guidance](https://support.apple.com/en-us/102445).

**Already on a beta.** Choose **Check for Updates…** from the FSPG app menu. Sparkle verifies the signed update. Automatic checks can be turned off in Settings.

Beta 10 (build 53) takes about 40% less disk space than Beta 9. Double-click a shortened value to see the full text without rerunning SQL. Large CSV fields stream in chunks, and large PNG diagrams render in strips. See the [fork changelog](CHANGELOG.fork.md#010-beta10--build-53).

## Why this fork exists

We use PostgreSQL every day and want opening a table, editing a column and browsing large results to feel immediate on the Mac. The initials began as *Fucking Simple*, our reminder to keep common tasks straightforward. We use *Fast & Simple* publicly to express the same goal.

Thank you to Mihail Shumilov and the original SequelPG contributors for the foundation they shared under the [MIT license](LICENSE). We aim to contribute focused improvements upstream where they fit.

## Project status and contributions

We maintain FSPG for our team’s daily PostgreSQL work on macOS. The [source code](https://github.com/gitlares/FSPG) and [beta releases](https://github.com/gitlares/FSPG/releases) are public.

Bug reports and focused pull requests are welcome. Use the [fork's issue tracker](https://github.com/gitlares/FSPG/issues) for reproduction steps or to discuss a larger change. For performance changes, include the workload and before-and-after measurements. See the [contribution guide](CONTRIBUTING.md) for the build, test and pull request workflow.

See the [fork changelog](CHANGELOG.fork.md) for our changes and the [upstream changelog](docs/upstream-changelog.md) for the inherited release history.

## Requirements

- A Mac with Apple Silicon (M1 or later) running macOS 14.4 (Sonoma) or later. Liquid Glass requires macOS 26 or later.
- To build from source, Xcode with the macOS 26.1 SDK or later. Local builds have been verified with Xcode 27.2.

The self-contained build includes PostgreSQL 15–19 client tools. Cloning works without installing PostgreSQL or Homebrew on the Mac. The plain Xcode development build can also use external client tools.

## Build & Run

```bash
# Clone the repository
git clone https://github.com/gitlares/FSPG.git && cd FSPG

# Open in Xcode
open SequelPG.xcodeproj

# Or build from command line
xcodebuild -project SequelPG.xcodeproj -scheme SequelPG -configuration Debug build
```

For a self-contained Release app, run `Scripts/build-local-app.sh`. The first build downloads the pinned sources and requires CMake, pkg-config, Python 3 and the Xcode build tools. The locally signed app and its size and linkage reports are written to `build/pg-tools-local/`. See the [packaging and verification guide](docs/postgresql-client-tools.md).

Select the **SequelPG** scheme and press **Cmd+R** to run.

## Running Tests

```bash
xcodebuild test -project SequelPG.xcodeproj -scheme SequelPG -destination 'platform=macOS'
```

Or use **Cmd+U** in Xcode.

## Feature Checklist

- [x] Connection management (add, edit, delete, connect, disconnect)
- [x] Test connection without disturbing the active session
- [x] Keychain-backed password storage with in-memory caching
- [x] SSL mode toggle (Off / Prefer / Require / Verify-CA / Verify-Full)
- [x] SSH tunnel support (key file or password auth)
- [x] Hierarchical tree navigator (databases, schemas, 17 object categories) with a filter field
- [x] PG version-adaptive object categories (e.g., Procedures for PG 11+)
- [x] Multi-database browsing (expand any database to see its schemas)
- [x] Native window tabs (⌘T) and windows (⌘N) for multiple connections
- [x] Connections toolbar menu and File menu to open saved connections in new tabs and edit the live connection
- [x] Cross-server schema comparison with foreign-key dependency selection, SQL preview and transactional apply
- [x] [Clone a database](#cloning-a-database) to a new database locally or across servers, with a live log and bundled PostgreSQL 15–19 client tools
- [x] [Import or update from CSV](#importing-csv) with column mapping, match keys and a transaction enabled by default
- [x] Structure tab with column, index, constraint, trigger, and partition sections
- [x] Content tab with pagination (50 / 100 / 200 rows), a persistent first filter, and a background row count
- [x] Multi-row selection and copying in the native grid, including headers, PostgreSQL INSERT statements and column values
- [x] Double-click cell editing through a type-aware editor sheet, saved immediately
- [x] Insert (form with per-column type/default hints) and delete records (with cascade-delete prompt for FK violations)
- [x] Schema editing (add/drop/rename columns, change types, toggle nullable — double-click to edit)
- [x] Enable, disable or drop a trigger from Structure → Triggers
- [x] Edit trigger timing, events, conditions and function calls in Structure → Triggers
- [x] Index creation sheet
- [x] SQL editor with syntax highlighting, autocompletion, native find bar, query formatter, and a configurable font
- [x] Query history log of every system- and user-issued query
- [x] Query timeout (10s default, server-side `statement_timeout`)
- [x] Query result row cap (2000 rows)
- [x] Execution time display
- [x] AppKit `DataGridView` results grid: type-aware cell rendering, vertical dividers, column sorting, multi-select
- [x] Native inspector panel (⌥⌘I): object facts and the selected row with type-aware editing
- [x] Create database, schema, table, view, function, sequence, type, and domain from navigator
- [x] Drop any database object from navigator context menu
- [x] Edit and save function and procedure definitions, including trigger functions, with ⌘S
- [x] Object Definition tab (DDL/source viewer for views, functions, sequences, types, etc.)
- [x] Inspect role attributes and memberships, and grant or revoke object privileges in Roles & Privileges
- [x] Manage PostgreSQL extensions and browse the SQL Function Library
- [x] Content filter bar (Cmd+F) with column/operator/value filtering and SQL preview
- [x] Type-aware field editor (JSON, array, boolean, long text) in Inspector
- [x] Connection status indicators
- [x] Database and Query menus with shortcuts (Refresh ⌘R, Disconnect ⇧⌘W, Run ⌘↩, Stop ⌘., Explain ⌥⌘E, Beautify ⇧⌘F)
- [x] Structure / Content / Definition / Query / Diagram mode switcher in the fixed workspace toolbar (⌘1–⌘5)
- [x] [Relationship diagram](#diagramming-a-schema) with column-level connectors, composite keys, one-to-one and one-to-many cardinality, and optional links
- [x] Pointer-centered diagram zoom, saved layouts and PNG, PDF or SVG export
- [x] Resizable sidebar and inspector with remembered inspector width
- [x] Signed beta updates with Sparkle and an opt-out for automatic checks
- [x] Light and Dark appearance with system colors and the user's accent color
- [x] MCP server for AI assistants (Claude Code, Claude Desktop, Cursor): schema browsing and read-only queries on the connections you share

## Diagramming a schema

Open the **Diagram** view (⌘5) and choose a schema. Foreign-key connectors run between the referencing and referenced columns. Composite keys show each column pair. The diagram shows one-to-one and one-to-many relationships, including optional links, and recognizes foreign keys backed by an unconditional unique key.

Select a table in the diagram to open the same inspector details you get from the navigator, including row count, column count, and storage breakdown. Its incoming and outgoing foreign-key connectors and directly related tables are highlighted in blue. Click a connector to inspect the foreign-key constraint, its columns, cardinality, and optionality.

Arrange tables manually or use Auto Layout. Pinch with a trackpad or use Command-scroll to zoom around the pointer. Layouts are saved per schema, and the diagram can be exported as PNG, PDF or SVG. Large PNG exports render in horizontal strips at the selected scale. You can cancel while the strips are being written.

## Comparing schemas

Choose **File → Compare Schemas…** in a connected window. Pick a connection, database and schema for each side. The connections can point to different servers. Use the list button next to a schema name to browse that database.

Click a difference to inspect the destination definition and the proposed source definition. Select its checkbox to include it in the migration. For primary and unique keys, the detail shows which foreign keys reference them. Use the dependency button to include related changes.

Review the destination and SQL above **Apply Selected…**. The preview flags missing dependencies and references that require manual work. Confirm to run the selected changes in one transaction. If a selected destination table has changed since the comparison, compare again. After applying, run **Compare** to check the result.

## Cloning a database

Choose **File → Clone Database…**, select the source and destination connections, and enter a new database name. The connections may point to different PostgreSQL servers. The destination connection uses an existing database to run `CREATE DATABASE` and needs permission to create databases. The destination must run the same major PostgreSQL version or a newer one.

FSPG reads both server versions before it creates the destination. It checks **Settings → Tools → PostgreSQL Client Tools** first, then its bundled clients (preferring the source major), then Homebrew, Postgres.app, the EDB installer and PATH. It selects a matching `pg_dump` and `psql` pair whose major falls between the source and destination, inclusive. An incompatible pair stops the clone before database creation. The window shows the current phase and live output for the schema and data being copied. The restore runs in a transaction. An error or cancellation after database creation may leave an empty database, which the result identifies. Existing databases cannot be used as the clone target.

For password authentication, FSPG gives `pg_dump` the source password and `psql` the destination password through each child process’s own `PGPASSWORD` environment variable. It starts each process with an explicit environment. For verified TLS, the tools use the profile’s CA file or the bundled Mozilla CA roots. The passwords are absent from the command-line arguments. The temporary SQL dump is stored in an owner-only directory (mode `0700`), which the app cleans up when the operation returns.

The clone copies the source encoding, locale, schema, data, sequences, and large objects. Install any required extensions and locales on the destination server first. Object owners and grants are optional and require the corresponding destination roles. The destination uses its default tablespace. Server roles, database-level grants and settings, and replication publications and subscriptions are outside the scope of the copy.

## Importing CSV

Select a table and choose **File → Import CSV…**. Choose a UTF-8 file, set the delimiter, and map the file's fields to destination columns. Fields marked **Skip** are ignored. Large data fields stream to PostgreSQL in UTF-8 chunks, including quoted multiline values. The mapping sheet displays a short sample. Header names are read in full.

- **Insert Rows** adds the CSV rows to the table. Omitted columns use their PostgreSQL defaults.
- **Update Rows** changes rows identified by the columns marked **Match**. The app reports CSV rows with no match and stops if a match is ambiguous.

**Use a single transaction** is on by default in both modes. An error rolls back all changes. Turn it off to save each row as it is processed. The operation stops at the first error and reports how many rows were saved.

## Exporting SQL results

The SQL editor's **Run** action previews up to 2,000 rows. The grid keeps up to roughly 32 MiB of decoded rows in memory per result. Additional rows and large text values use private temporary storage on the Mac. Scroll to read them without rerunning SQL. Double-click a long text preview or choose **Open Full Value…** to load that value. Temporary storage is released when the result and its views are discarded. **Export Preview** saves the displayed previews (including any shortened text) in their current grid order. Use **Run & Export All** to execute a single read-only statement and stream its full result to CSV or JSON. The export uses the SQL currently in the editor, including its ordering and any explicit limit. Use **Stop** to cancel an export in progress.

## AI Assistants (MCP)

FSPG can serve the connections you choose to AI assistants that support the [Model Context Protocol](https://modelcontextprotocol.io).

1. Choose **MCP → Start Server** in the menu bar, or turn on **Enable MCP server** in **Settings → MCP**.
2. Edit each connection the assistant may use and set **MCP Access** to **Read-only**. Other connections stay invisible.
3. In **Settings → MCP → Connect a Client**, click **Add** next to Claude Code, Claude Desktop or Cursor. For other stdio clients, use **MCP → Copy JSON Config**. **MCP → Server Status & Connection…** shows the exact executable path and argument. With the app in Applications, the command is `/Applications/FSPG.app/Contents/MacOS/SequelPG --mcp-stdio`. The local connection uses a Unix socket and has no TCP port.
4. The first time a client calls a tool, FSPG asks whether to allow it. Allowed clients are listed in Settings, where you can revoke them.

Tools: `list_connections`, `list_databases`, `list_schemas`, `list_objects`, `describe_table`, `get_ddl`, `run_query`, `explain_query`, `audit_relationships`, `inspect_dependencies`.

`audit_relationships` reports existing foreign keys, their validation status, exact duplicate candidates, and possible missing single-column foreign keys inferred from names, compatible types and unique targets in the selected schema. Pass `table` to scope the referencing table or `sample_rows` to check up to 500 rows per eligible relationship. Row checks report counts only, skip row-level security and unsupported key types, and check up to five relationships per page. Use `next_offset` to fetch more findings. Treat missing keys and redundancy as review candidates.

`inspect_dependencies` checks a table before a schema change. Pass `column` or `key` (the PostgreSQL constraint or unique index name) to narrow the inspection. It returns direct catalog dependencies visible to the shared role, with foreign key definitions where available. Follow `next_offset` when present. Review indirect dependencies, dynamic SQL and application code separately.

The [relationship audit skill](.agents/skills/fspg-relationship-audit/SKILL.md) guides compatible agents through discovery, pagination, catalog verification, and bounded sampling. MCP clients that support prompts can select **Audit PostgreSQL relationships** (`fspg-relationship-audit`). The prompt returns the workflow bundled with FSPG.

How it works:
- The client starts the SequelPG executable with `--mcp-stdio`. That process only forwards messages to the running app over a private Unix socket (`~/Library/Application Support/SequelPG/mcp.sock`), and opens FSPG in the background when it isn't running. Passwords, SSH tunnels and connections stay inside the app.
- MCP queries use separate PostgreSQL sessions and read-only transactions. They run independently of queries in your app windows.
- `run_query` runs exactly one `SELECT`, `WITH`, `VALUES`, `TABLE`, `SHOW` or `EXPLAIN` statement in a `READ ONLY` transaction that is always rolled back, with a 30-second `statement_timeout` and up to 1000 rows. Everything else (`DO`, `CALL`, `COPY`, `SET`, maintenance commands, several statements at once) is rejected, and advisory locks a query takes are released afterwards.
- Up to 4 tool calls run at once, and at most 6 database sessions stay open; idle ones close after 5 minutes.
- The server switch, allowed clients and which connections are shared are stored in the Keychain, so another program can't turn them on by editing FSPG's preferences.

Security notes:
- FSPG sends MCP results to the client you approve. Depending on how you configure that client, it may send those results to a model provider. Share only data that client is allowed to process.
- A read-only transaction is not a sandbox: functions with side effects (`pg_terminate_backend`, `dblink_exec`…) still run. Share connections that use a role with only the privileges the assistant needs, such as `SELECT` on your schemas. FSPG refuses superusers and members of `pg_execute_server_program`, `pg_write_server_files` and `pg_read_server_files`, unless you set the connection's MCP Access to **Read-only, allow superuser**. That option is meant for local development databases: an assistant can then do anything the role can.
- The approval prompt uses the name the client reports about itself; it guards against surprises, not against software already running under your user account.

## Architecture Overview

FSPG uses **MVVM** with SwiftUI for the workspace, AppKit for the data grid, and PostgresNIO for database connections. The PostgreSQL service includes modules for sessions, type decoding, CSV imports and schema comparison.

```
Views (SwiftUI and AppKit)
  |
ViewModels (@MainActor, @Observable)
  |
Services (PostgresClient, ConnectionStore, KeychainService)
  |
PostgresNIO (database driver)
```

### Key Modules

| Module             | Responsibility                                    |
| ------------------ | ------------------------------------------------- |
| `Models/`          | Data types: ConnectionProfile, QueryResult, etc.  |
| `Services/`        | Database access, persistence, Keychain, MCP server |
| `ViewModels/`      | UI state management, business logic               |
| `Views/`           | SwiftUI views and AppKit components |
| `Utilities/`       | Pure helpers: identifier quoting, logging          |

### Performance Choices

- **Single PostgresNIO client** with connection pooling (max 4 connections).
- **Schema/table/column caching** to avoid redundant introspection queries.
- **Pagination** with LIMIT/OFFSET for content browsing (50/100/200 rows).
- **Approximate row counts** via `pg_class.reltuples` instead of COUNT(*), with fallback to COUNT(*) when `reltuples = -1`.
- **Hard cap of 2000 rows** on query results to prevent memory issues.
- **10-second query timeout** with server-side `statement_timeout` and client-side Task cancellation.
- **Bounded previews** for large text fields (approximately 10,000 UTF-8 bytes per cell).
- **AppKit `DataGridView`** results grid: type-aware cell rendering, vertical cell dividers, native single-click selection and multi-select, and binary-wire decoding of numeric / money / inet / cidr / macaddr / jsonb / composite types.
- **Per-property @Observable tracking** eliminates unnecessary view re-renders (no Combine dependency).
- **Memoized sort results** with lazy cache and O(1) row index lookups.

## Code Style

SwiftFormat is used for consistent formatting. See [CONTRIBUTING.md](CONTRIBUTING.md) for details.

```bash
./Scripts/format.sh
```

## Known Limitations

- No custom SSL certificate management (verify-ca and verify-full modes available).
- CSV import targets existing tables.
- Roles & Privileges lists roles and memberships and supports granting and revoking object privileges. Creating roles and editing role attributes or memberships still require SQL.
- Editing trigger definitions requires PostgreSQL 14 or later. Constraint triggers and inherited partition triggers are read-only in the editor.
- Schema comparison covers tables, column definitions, indexes and table constraints. Views, routines, triggers, privileges, sequence settings and physical storage options are outside its scope.

## Troubleshooting

### Connection Refused
- Verify PostgreSQL is running on the specified host and port.
- Check `pg_hba.conf` allows connections from your machine.

### Authentication Failed
- Double-check username and password.
- Ensure the user has access to the specified database.

### SSL Errors
SSL modes follow `psql`'s `sslmode`:
- **Prefer** (the default) uses SSL when the server offers it and connects without SSL otherwise.
- **Require** always encrypts but does not verify the server certificate, so self-signed certificates work.
- **Verify CA** and **Verify Full** also check the certificate against the system's trusted roots (Verify Full checks the host name too).

When a connection fails, the error names the cause and which SSL Mode to try.

### Timeout Errors
- The default query timeout is 10 seconds.
- Long-running queries will be cancelled automatically.

## License

MIT. See [LICENSE](LICENSE).

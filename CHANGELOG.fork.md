# FS Postgree Changelog

Changes specific to [FS Postgree (FSPG)](https://github.com/gitlares/FSPG). For inherited releases, see the [upstream changelog](docs/upstream-changelog.md).

## 0.1.0-beta.13 · Build 56

- **Developer ID signing.** Daniel Lares now signs FSPG, its updater and the bundled PostgreSQL 15–19 tools with an Apple Developer ID Application certificate. The signatures include a secure timestamp.
- **Updates.** Sparkle continues to verify downloads with the same update key. Beta 12 users can get the signed build from **Check for Updates…** in the FSPG menu.
- **Installation.** Apple has not notarized this beta. macOS may block the first launch. See [Apple’s installation guidance](https://support.apple.com/en-us/102445).

This release changes how FSPG is signed. It includes all Beta 12 fixes and requires Apple Silicon and macOS 14.4 or later.

## 0.1.0-beta.12 · Build 55

- **Tabs and drafts.** Switch tabs while a row is being saved or deleted. When you return, the original table shows the updated rows. Your selection and unfinished insert in the other tab stay intact.
- **Faster deletes.** The table refreshes as soon as PostgreSQL confirms a deletion, even while the new row count is still loading.
- **Maintenance history.** A successful maintenance command appears once as successful, even if the follow-up row count times out.
- **Pagination.** After reaching an empty page, inserting a row can now take you to the new last page.
- **Structure.** If one metadata query fails, the other indexes, constraints, triggers and partitions remain visible.
- **Copying rows.** Command-C works after clicking a row, and Copy is disabled when nothing is selected. JSON stays readable. Fields with tabs, line breaks or a leading quote remain escaped.

## 0.1.0-beta.11 · Build 54

- **Schema navigator.** Opening a schema now reads all 17 object categories in one catalog query on one connection. This reduces connection use and speeds up browsing over high-latency connections.
- **Inserting rows.** Once PostgreSQL saves a row, the insert form closes even if the row count times out. This prevents a misleading error that could lead you to insert the same row twice.
- **Deleting rows.** The table refreshes after a successful delete, including a cascading delete, even if the row count fails.
- **Pagination.** If the count is unavailable after an insert, FSPG stays on the current page and leaves the total unknown.

## 0.1.0-beta.10 · Build 53

- **Smaller download.** The Mac app takes about 69 MiB on disk, down from 114 MiB in Beta 9. It still includes `pg_dump` and `psql` for PostgreSQL 15 through 19.
- **Large query results.** Scroll through wide results without rerunning SQL. FSPG uses private temporary storage for large values and rows beyond its in-memory budget. The SQL preview still shows up to 2,000 rows.
- **Full cell values.** Double-click a shortened text cell or choose **Open Full Value…** to read the original. **Export Preview** includes shortened text. Use **Run & Export All** for the full result of a read-only query.
- **CSV imports.** Stream large fields in chunks, including quoted values with line breaks. Choose a single transaction for the whole import or commit one row at a time.
- **Diagram exports.** Save large PNGs at the selected scale. FSPG renders them in strips and lets you cancel before replacing the destination file.
- **Editing fixes.** Formatting JSON in the background preserves edits you have already made. Updates and deletes reject incomplete primary keys.

## 0.1.0-beta.9 · Build 52

- Open schema diagrams at 50% zoom. Keep table columns and their foreign-key connections visible when zooming out. Use **Fit** to frame the whole schema.
- Select a table in the diagram to expand its branch, scroll to it, and select it in the left navigator.
- Show the selected table’s incoming and outgoing diagram relationships and their column mappings alongside its row count, column count, and disk usage in the inspector.

## 0.1.0-beta.8 · Build 51

- Simplify diagram zoom controls with minus, plus, and Fit. Use the zoom percentage to return to 100%. Fit can go below 10% for very large schemas, and zooming from an empty margin keeps the diagram in view.
- In dense overviews, show compact table headers and the selected table’s relationships. Turn on **Show all relationships** to see the full graph.
- Improve contrast in Dark appearance. The selected table uses the accent color, directly related tables and connectors are blue, and other connectors recede when a selection is active.

## 0.1.0-beta.7 · Build 50

- Keep the diagram in sync when you select a schema or a table in the navigator. Keep the schema picker at the top when there are no tables to show.
- Show tables before animating relationship lines. Dense diagrams draw only the visible area and use a short sweep. Reduce Motion shows the lines immediately.
- Place the connection filter above the saved connections in the start window.

## 0.1.0-beta.6 · Build 49

### Diagram

- Select a table to see its name, row count, column count and disk usage in the usual inspector.
- Highlight incoming and outgoing foreign-key connectors and the directly related tables in blue. The selected table keeps its accent-colored outline.

### Content

- Keep row counts with their tabs when switching between tables. Limit the exact fallback count to 10 seconds.
- Preserve foreign-key filters when column metadata fails to load.
- Keep the last loaded page visible when the next page is empty or the query fails. Ignore repeated navigation clicks while a page is loading.

## 0.1.0-beta.5 · Build 48

### Storage inspector

- Show disk size when selecting a database, schema, table, or materialized view in the sidebar. Table totals include indexes, TOAST and attached partitions. Schema totals count storage in that schema once.
- Show a donut chart with sizes and percentages in the inspector. Compare schemas at the database level, objects at the schema level, and table data, indexes, and TOAST at the table level.
- Fetch sizes in the background. Use the disclosure arrows to expand the database and schema while inspecting their sizes.

### SQL exports

- Add **Run & Export All** to the SQL editor. Execute one read-only statement and stream every returned row to CSV or JSON, including long values.
- Keep the editor preview capped at 2,000 rows. **Export Preview** saves the rows shown in the grid.
- Cancel an export with **Stop**. The destination is replaced only after the export succeeds.

### Repository

- Remove inherited assistant configuration, an outdated ownership file, and a generated coverage profile. Preserve the upstream release history in [docs/upstream-changelog.md](docs/upstream-changelog.md).

## 0.1.0-beta.4 · Build 47

- Keep multiple rows selected in the native Content and Query grids. Use Shift-click for ranges and Command-click to toggle rows. Command-C and the context menu copy the selected rows.
- Copy rows with column names, copy the clicked column as text or SQL literals, and copy PostgreSQL INSERT statements with an option to omit sequence or identity values.
- In Content, add or duplicate rows, filter by the clicked value, and delete selected rows with confirmation. A multi-row delete runs as one PostgreSQL statement. Use the foreign-key arrow or the context menu to follow a reference.

## 0.1.0-beta.3 · Build 46

### MCP

- Add `inspect_dependencies` for tables, columns, and keys. It reports direct PostgreSQL catalog dependencies visible to the shared role, including referencing foreign keys and views, with pagination for large results.
- Speed up `audit_relationships` by looking up candidate target tables by name. In a 473-table schema, the original tool reached its eight-second timeout. The optimized SQL returned the first page through MCP in about 0.78 seconds and matched an independent catalog review.
- Add a relationship audit skill and a bundled MCP prompt. The workflow walks the assistant through discovery, pagination, catalog verification, and bounded row counts in read-only transactions.

### Website

- Explain the MCP tools and illustrate the round trip between the assistant, FSPG, and PostgreSQL. The animation can be replayed with the keyboard and respects Reduce Motion.
- Use the original green background with a black symbol and rounded corners in the header and favicon.

## 0.1.0-beta.2 · Build 45

- Audit PostgreSQL relationships from MCP. The read-only report identifies existing foreign keys, their validation status, equivalent constraints for review, and candidates for missing single-column foreign keys. Optional row checks return counts of matches, missing references and nulls.
- Start or stop the local MCP server, check its status, and copy the executable path or JSON configuration from the MCP menu.
- Click a diagram connector to see the constraint, participating columns, cardinality and optionality in the inspector. Connectors have more contrast in Dark appearance, and cardinality labels no longer crowd the diagram.
- Place the Database tools menu to the left of the connection name.

## 0.1.0-beta.1 · Build 44

First FS Postgree beta under the fork’s own version numbering. The feature set includes the schema comparison, cloning and editing workflows documented below through build 43. This Apple Silicon beta is signed ad hoc and uses Sparkle to verify signed updates. Automatic checks can be turned off in Settings. Content keeps the filter and pagination in place while loading or browsing empty tables.

## 2026-12-07 · 0.4.0 build 43 · Schema comparison

- Compare tables, columns, indexes and table constraints across two schemas, including schemas on different PostgreSQL servers. Inspect each difference and choose the changes to include in the destination SQL.
- Review foreign keys affected by a primary or unique key change. The preview identifies missing dependencies, names the destination and orders the selected operations. Applying checks the destination again and runs the migration in one transaction.
- Verified the macOS confirmation flow on a local PostgreSQL database by changing a primary key from ID to UUID together with its referencing foreign key. Comparing again found no remaining differences.
- The Database tools menu now sits beside the connection name on the left of the workspace toolbar.

## 2026-12-07 · 0.4.0 build 42 · Structure grid and inline editing

- Structure now shares the AppKit table and system font used for data results. The separate Structure implementation could leave a row unselected or take focus away when a double-click should open an editor. Sharing the table gives selection and editing one event path to maintain. Double-click an editable cell, press Return to save, or Escape to cancel.
- Type and Length sit side by side. Edit character length, numeric precision and scale, or fractional-second precision with validation for the selected type. Custom type expressions are preserved.
- Default shows simple text values such as `pending` while retaining significant casts, expressions and quotes that distinguish an empty string or the literal text `NULL`. Editing opens the stored SQL expression.
- In a local Debug test on an M3 Pro, build 41 did not report the selected column through macOS Accessibility within two seconds. Build 42 registered all 20 column-name clicks (16 ms median, 30 ms p95) and opened the index editor on double-click. The test measured Structure selection latency only.

## 2026-12-07 · 0.4.0 build 41 · PostgreSQL 15 cloning

- Bundle pg_dump and psql 15.20 and prefer them for PostgreSQL 15 sources. The five client pairs cover majors 15–19 and occupy an additional 9.23 MiB over build 40. The packaged app totals 109.87 MiB.
- Verified client selection for all fifteen compatible pairs and copied rows and foreign keys from PostgreSQL 15 to both 15 and 18 using the bundled clients.

## 2026-12-07 · 0.4.0 build 40 · Self-contained database cloning

- The Apple Silicon build includes pg_dump and psql for PostgreSQL 16, 17, 18 and 19. Clone checks both servers and selects compatible clients before creating the destination.
- Client processes receive separate credentials and explicit TLS roots. The app menu includes the bundled client acknowledgments.
- The locally signed Release app grew from 60.60 MiB to 100.63 MiB on disk. See the [build measurements and clean-Mac verification steps](docs/postgresql-client-tools.md).

## 2026-12-07 · Structure editing and workspace performance

### PostgreSQL editing

- Edit functions, procedures and trigger functions in Definition with the SQL editor and save with ⌘S. Overloaded routines are identified by signature. A rejected save keeps the draft and displays the server error.
- Edit an ordinary trigger’s timing, events, condition and function call in Structure → Triggers on PostgreSQL 14 or later. Saving checks for a stale definition and runs in a transaction that preserves the trigger’s firing mode.
- Resize the Columns and metadata panels independently of the window height. The lower panel has sections for indexes, constraints, triggers and partitions. Index names support inline renaming. Double-click focus on an already-selected index can still be unreliable.
- Choose column types with a searchable picker that includes user-defined types from the current database. Structure reports when a schema change is in progress, succeeds or fails.

### Browsing and export

- Highlight the active workspace mode in the toolbar. Refresh the schema tree from the navigator footer or refresh the current table page beside Export.
- Keep the first Content filter visible. Clear it in place and add or remove further conditions, including PostgreSQL operators such as ILIKE, IN and BETWEEN.
- Write CSV and JSON result exports incrementally and replace the destination after serialization succeeds.

### Performance and verification

- Start the first Content page once its columns and filters are ready. Indexes, constraints, triggers and partitions load alongside the page. With a simulated 150 ms index delay, first rows reached the model in 2.2 ms versus 152 ms previously.
- Format visible JSON previews off the main thread and discard obsolete queued work. On an M3 Pro, formatting a 1.06 MB document took a median 36.3 ms versus 55.5 ms previously (seven samples, same six-line output).
- Keep small inactive pages cached and refetch pages exceeding an estimated 2 MiB on return. Tabs retain their filters, sort and page. In a synthetic 12-tab test with 200 large text rows per page, additional heap allocation fell from 112.7 MiB to 9.5 MiB. These figures measure the model, not the whole window.
- Passed 763 macOS unit tests. Focused PostgreSQL 18.7 integration tests covered routine overloads, trigger replacement and rollback, and the Content edit/insert/delete round trip.

## 0.4.0 · Internal build 35 · 2026-12-06

Adds CSV import and updates, database cloning, and macOS workspace fixes.

### Data transfer

- Clone a PostgreSQL database into a new database on the same or a different server. Choose the saved source and destination connections and follow the export, creation, and restore stages in a live log. Existing database names are rejected. The restore runs in a transaction.
- Import UTF-8 CSV into an existing table. Map fields automatically by matching headers, or adjust the mapping and skip fields before submitting.
- Insert new rows or update rows by the selected match columns. Update reports unmatched rows and rejects ambiguous matches.
- Keep CSV changes in one transaction by default. With the option disabled, rows already saved are kept if an error stops processing, and the result reports how many were saved.

### Workspace and Structure

- The fork retains the upstream actions to enable, disable or drop a trigger in Structure, and to inspect roles and grant or revoke object privileges in Roles & Privileges.

- Keep the connected toolbar fixed above a full-width separator. Drag each divider independently while the opposite panel stays anchored and the center keeps a usable minimum width.
- Fade the sidebar on the connections screen without repeatedly resizing the form. Keep the selected profile and unsaved edits while toggling it.
- Fix a sidebar crash when collapsing, filtering, or refreshing the object tree. Move the navigator filter above the tree.
- Open tables in their own database even when two databases share a table name and schema. Keep the current selection when switching databases fails, and reload table metadata on refresh.
- Show declared PostgreSQL types and materialized-view columns in Structure. Display simple defaults as values and preserve their SQL expressions for editing.
- Focus the column editor on double-click, including on an already-selected row. Return saves and Escape discards the draft.

### Local validation

- Passed 758 unit tests on macOS. Focused PostgreSQL integration tests covered CSV, cloning, and structure metadata.
- Verified sidebar filtering and refresh, column editing, and dragging each divider to both limits in the macOS app.
- Verified from the macOS app that CSV updates skip unmatched rows and that a clone made through two independent PostgreSQL instances contains the expected data.

## Initial fork changes · 2026-12-06

### Performance

- Load the first Content page once per table opening and load the row count independently. The page can appear while its count is still pending.
- Reuse native AppKit result cells in Content and Query. Build inspector fields as they come into view.
- Fetch diagram columns for the selected schema in one query. Restore complete saved layouts directly and use a grid with simpler routing for large schemas. Some connectors can pass behind other cards in large diagrams.

### macOS workspace

- Use one compact window toolbar that stays fixed as the sidebar and inspector open or close. Center the view modes, keep the inspector control on the right, and use small icons and a single translucent Liquid Glass backdrop on supported systems.
- Animate the side panels when Reduce Motion is off. Retain the inspector width across toggles and constrain resizing to its supported range.
- Add editor line numbers and bold SQL keywords. Correct text storage bookkeeping for Unicode edits.
- Separate single-click column selection from double-click editing in Structure and bound the columns grid's height.

### Diagrams

- Attach foreign-key connectors to their source and target columns, including each pair in composite keys.
- Label one-to-one, one-to-many, and optional relationships. Recognize foreign keys constrained by an unconditional unique key and account for PostgreSQL's composite key matching rules.
- Keep diagram controls on one line. Use icons and move secondary actions into an overflow menu as space runs out.
- Zoom around the pointer with a trackpad pinch or Command-scroll. Keep export labels consistent across PNG, PDF, and SVG.

### Local validation

- The test suite passed 753 tests on macOS.
- In a local test with 50,000 rows, 65 columns, and 200 loaded rows per page, median synthetic grid jumps went from 393 ms to 24 ms with the inspector closed and from 395 ms to 171 ms with it open.
- In a synthetic diagram with 400 tables and 399 relationships, layout and routing went from about 16.9 s to 3 ms using the large-schema path. That measurement excludes database queries and drawing. An independent PostgreSQL test measured 232 ms for the previous per-table column requests and 53 ms for the grouped query.

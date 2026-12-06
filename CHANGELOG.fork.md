# Fork Changelog

Changes specific to the [gitlares/SequelPG fork](https://github.com/gitlares/SequelPG). For inherited releases, see the [upstream changelog](CHANGELOG.md).

## 0.4.0 · Build 35 · 2026-12-06

Adds CSV import and updates, database cloning, and macOS workspace fixes.

### Data transfer

- Clone a PostgreSQL database into a new database on the same or a different server. Choose the saved source and destination connections and follow the export, creation, and restore stages in a live log. Existing database names are rejected. The restore runs in a transaction.
- Import UTF-8 CSV into an existing table. Map fields automatically by matching headers, or adjust the mapping and skip fields before submitting.
- Insert new rows or update rows by the selected match columns. Update reports unmatched rows and rejects ambiguous matches.
- Keep CSV changes in one transaction by default. With the option disabled, rows already saved are kept if an error stops processing, and the result reports how many were saved.

### Workspace and Structure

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

## Initial development snapshot · 2026-12-06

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

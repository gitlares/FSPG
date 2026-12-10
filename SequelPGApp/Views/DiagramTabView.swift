import SwiftUI

/// The "Diagram" main tab: a schema picker and toolbar above the interactive
/// ERD canvas. Schema-scoped and connection-gated (like the Query tab). All
/// data loading goes through `AppViewModel`; this view only drives intent.
struct DiagramTabView: View {
    @Environment(AppViewModel.self) private var appVM
    @Environment(ERDViewModel.self) private var erdVM
    @State private var showExportSheet = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: appVM.navigatorVM.selectedObject) { _, object in
            if let object, appVM.navigatorVM.inspectedContainer == nil {
                erdVM.selectedSchema = object.schema
            }
            erdVM.selectTable(object)
        }
        .onChange(of: appVM.navigatorVM.inspectedContainer) { _, selection in
            guard case let .schema(database, name) = selection,
                  database == appVM.navigatorVM.connectedDatabase else { return }
            erdVM.selectedSchema = name
            erdVM.selectNode(nil)
        }
        .onChange(of: appVM.navigatorVM.schemas(for: appVM.navigatorVM.connectedDatabase)) { _, schemas in
            appVM.setDiagramSchemas(schemas)
        }
        .task(id: appVM.navigatorVM.connectedDatabase) { await appVM.refreshDiagramSchemas() }
        .task(id: erdVM.selectedSchema) { await loadSelectedSchema() }
        .sheet(isPresented: $showExportSheet) {
            ERDExportSheet()
                .environment(erdVM)
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarRow(schemaWidth: 144)
                .labelStyle(.titleAndIcon)
            toolbarRow(schemaWidth: 96)
                .labelStyle(.iconOnly)
            compactToolbar(showZoomButtons: true)
            compactToolbar(showZoomButtons: false)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func compactToolbar(showZoomButtons: Bool) -> some View {
        HStack(spacing: 8) {
            schemaPicker(width: 80)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                if showZoomButtons { zoomOutButton }
                zoomMenu(showSteps: !showZoomButtons)
                if showZoomButtons { zoomInButton }
            }
            .labelStyle(.iconOnly)
            .disabled(!canZoom)
            Menu {
                autoLayoutButton
                if erdVM.hasHiddenNodes { showAllButton }
                Divider()
                reloadButton
                exportButton
            } label: {
                Label("Diagram Actions", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .help("Diagram actions")
        }
    }

    private func toolbarRow(schemaWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            schemaPicker(width: schemaWidth)
            Divider().frame(width: 1, height: 16)
            autoLayoutButton
            HStack(spacing: 6) {
                zoomOutButton
                zoomMenu()
                zoomInButton
            }
            .labelStyle(.iconOnly)
            .disabled(!canZoom)
            fitButton
                .disabled(!canZoom)
            if erdVM.hasHiddenNodes { showAllButton }
            Spacer(minLength: 0)
            reloadButton.labelStyle(.iconOnly)
            exportButton
        }
        // The fit check uses the full width of a label, without line wrapping.
        .lineLimit(1)
    }

    private func schemaPicker(width: CGFloat) -> some View {
        Picker("Schema", selection: schemaSelection) {
            ForEach(erdVM.availableSchemas, id: \.self) { schema in
                Text(schema).tag(Optional(schema))
            }
        }
        .labelsHidden()
        .frame(width: width)
        .accessibilityIdentifier(A11yID.Diagram.schemaPicker)
        .disabled(erdVM.availableSchemas.isEmpty)
    }

    private var autoLayoutButton: some View {
        Button("Auto Layout", systemImage: "rectangle.3.offgrid", action: applyAutoLayout)
            .help("Re-arrange tables automatically")
            .disabled(erdVM.diagram == nil)
    }

    private var showAllButton: some View {
        Button("Show All", systemImage: "eye") {
            erdVM.showAllNodes()
            appVM.saveDiagramLayout()
        }
        .help("Reveal hidden tables")
    }

    private var reloadButton: some View {
        Button("Reload Diagram", systemImage: "arrow.clockwise", action: reload)
            .help("Reload diagram")
            .disabled(erdVM.selectedSchema == nil || erdVM.isLoading)
    }

    private var exportButton: some View {
        Button("Export…", systemImage: "square.and.arrow.up") { showExportSheet = true }
            .help("Export as PNG, SVG, or PDF")
            .disabled(erdVM.diagram == nil || erdVM.visibleNodes.isEmpty)
    }

    private var canZoom: Bool { !erdVM.isLoading && !erdVM.visibleNodes.isEmpty }

    private func zoomMenu(showSteps: Bool = false) -> some View {
        let percentage = Double(erdVM.scale).formatted(.percent.precision(.fractionLength(0...1)))
        return Menu {
            if showSteps {
                zoomOutButton
                zoomInButton
                Divider()
            }
            fitButton
            resetButton
        } label: {
            Text(percentage)
                .font(.caption.monospacedDigit())
                .frame(minWidth: 36)
        }
        .fixedSize()
        .accessibilityLabel("Zoom")
        .accessibilityValue(percentage)
        .accessibilityIdentifier(A11yID.Diagram.zoom)
        .help("Zoom options")
    }

    private var zoomOutButton: some View {
        Button("Zoom Out", systemImage: "minus") { setZoom(erdVM.scale / ERDViewModel.zoomStep) }
            .accessibilityIdentifier(A11yID.Diagram.zoomOut)
            .disabled(!erdVM.canZoomOut)
            .help("Zoom out")
    }

    private var zoomInButton: some View {
        Button("Zoom In", systemImage: "plus") { setZoom(erdVM.scale * ERDViewModel.zoomStep) }
            .accessibilityIdentifier(A11yID.Diagram.zoomIn)
            .disabled(erdVM.scale >= ERDViewModel.maxScale)
            .help("Zoom in")
    }

    private var fitButton: some View {
        Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") {
            erdVM.fitToViewport()
            appVM.saveDiagramLayout()
        }
        .accessibilityLabel("Fit Diagram to Window")
        .accessibilityIdentifier(A11yID.Diagram.zoomFit)
        .help("Fit diagram to window")
    }

    private var resetButton: some View {
        Button("Actual Size (100%)") { setZoom(1) }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if erdVM.isLoading {
            centered {
                ProgressView("Loading diagram…")
                    .controlSize(.small)
            }
        } else if let error = erdVM.errorMessage {
            ContentUnavailableView {
                Label("Could Not Load Diagram", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") { reload() }
            }
        } else if erdVM.diagram == nil || erdVM.visibleNodes.isEmpty {
            ContentUnavailableView {
                Label(erdVM.hasHiddenNodes ? "All Tables Hidden" : "No Tables to Diagram",
                      systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text(emptyMessage)
            } actions: {
                if erdVM.hasHiddenNodes {
                    Button("Show All Tables") {
                        erdVM.showAllNodes()
                        appVM.saveDiagramLayout()
                    }
                }
            }
        } else {
            ERDCanvasView()
        }
    }

    private var emptyMessage: String {
        if erdVM.hasHiddenNodes { return "All tables are hidden." }
        if let schema = erdVM.selectedSchema { return "The \(schema) schema has no tables. Choose another schema to view its diagram." }
        return "Choose a schema to view its diagram."
    }

    private func centered(@ViewBuilder _ inner: () -> some View) -> some View {
        inner()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
    }

    // MARK: - Actions

    private var schemaSelection: Binding<String?> {
        Binding(
            get: { erdVM.selectedSchema },
            set: { schema in
                guard schema != erdVM.selectedSchema else { return }
                appVM.navigatorVM.inspectedContainer = nil
                erdVM.selectedSchema = schema
            }
        )
    }

    private func loadSelectedSchema() async {
        guard let schema = erdVM.selectedSchema else {
            appVM.saveDiagramLayout()
            erdVM.clearDiagram()
            return
        }
        if erdVM.diagram?.schema != schema || erdVM.errorMessage != nil {
            await appVM.loadDiagram(schema: schema)
        } else if erdVM.selectedRelationship == nil, appVM.navigatorVM.inspectedContainer == nil {
            erdVM.selectTable(appVM.navigatorVM.selectedObject)
        }
    }

    private func reload() {
        guard let schema = erdVM.selectedSchema else { return }
        Task {
            guard erdVM.selectedSchema == schema else { return }
            await appVM.loadDiagram(schema: schema)
        }
    }

    private func applyAutoLayout() {
        erdVM.applyAutoLayout()
        erdVM.fitToViewport()
        appVM.saveDiagramLayout()
    }

    private func setZoom(_ scale: CGFloat) {
        erdVM.zoom(to: scale)
        appVM.saveDiagramLayout()
    }
}

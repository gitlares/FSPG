import AppKit
import SwiftUI

/// The interactive diagram workspace. Wraps the shared edge layer and table
/// cards in a zoom/pan viewport and adds per-node dragging, selection, collapse,
/// and hide. View state lives on `ERDViewModel`; persistence is delegated to
/// `AppViewModel.saveDiagramLayout()` after each gesture or edit so Views never
/// touch storage directly.
struct ERDCanvasView: View {
    @Environment(AppViewModel.self) private var appVM
    @Environment(ERDViewModel.self) private var erdVM
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let space = "erdCanvas"

    // Gesture anchors captured on first change, mirroring the SidebarResizeHandle
    // pattern (start value + delta) used elsewhere in the app.
    @State private var panStart: CGPoint?
    @State private var nodeDragStart: [String: CGPoint] = [:]
    /// Relationship line currently under the cursor.
    @State private var hoveredEdgeID: String?
    @State private var lineReveal: CGFloat = 0
    @State private var showsAllOverviewRelationships = false

    private var isDraggingNode: Bool { !nodeDragStart.isEmpty }
    private var limitsOverviewRelationships: Bool { erdVM.showsOverview && !showsAllOverviewRelationships }
    private var cachedRoutes: [String: [ERDGeometry.Route]] {
        erdVM.showsOverview ? erdVM.overviewRoutes : erdVM.routes
    }

    var body: some View {
        // GeometryReader pins the canvas to exactly the available area; the
        // (potentially huge) diagram is drawn inside and clipped, so it never
        // inflates the layout or pushes the toolbar/tab bar off-screen.
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Theme.bg
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .named(Self.space)) { location in
                        selectRelationship(at: location)
                    }
                    .gesture(panGesture)

                diagramContent(viewport: geo.size)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .coordinateSpace(name: Self.space)
            .background {
                CanvasZoomInput(onZoom: { factor, anchor in
                    erdVM.zoom(to: erdVM.scale * factor, around: anchor)
                }, onPan: { delta in
                    erdVM.offset.x += delta.x
                    erdVM.offset.y += delta.y
                })
            }
            .overlay(alignment: .bottomTrailing) {
                if erdVM.showsOverview && !erdVM.overviewRoutes.isEmpty {
                    Toggle("Show all relationships", isOn: $showsAllOverviewRelationships)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .padding(12)
                        .help("The overview shows the selected table’s relationships by default.")
                }
            }
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                switch phase {
                case let .active(location):
                    hoveredEdgeID = isDraggingNode ? nil : edge(at: diagramPoint(location))
                case .ended:
                    hoveredEdgeID = nil
                }
            }
            .onAppear {
                erdVM.viewportSize = geo.size
                autoFitIfDefault()
            }
            .onChange(of: geo.size) { _, newSize in
                erdVM.viewportSize = newSize
                autoFitIfDefault()
            }
            .onDisappear { appVM.saveDiagramLayout() }
            .task(id: reduceMotion) { await revealLines() }
        }
    }

    /// Fits the diagram to the viewport only when the viewport is still at its
    /// default (i.e. no saved or user-set pan/zoom), so opening the tab frames
    /// the whole diagram without overriding a deliberate zoom.
    private func autoFitIfDefault() {
        guard erdVM.scale == 1, erdVM.offset == .zero, !erdVM.visibleNodes.isEmpty else { return }
        erdVM.fitToViewport()
    }

    private func diagramContent(viewport: CGSize) -> some View {
        let nodes = erdVM.visibleNodes
        let edges = erdVM.visibleEdges
        let largeDiagram = erdVM.isDenseDiagram
        let geometry = ERDEdgesCanvas.Viewport(size: viewport, offset: erdVM.offset, scale: erdVM.scale)
        let showColumns = !erdVM.showsOverview
        let drawnNodes = largeDiagram ? visibleCards(in: geometry, from: nodes, showColumns: showColumns) : nodes
        let connections = erdVM.highlightedConnections(in: edges)
        let drawnEdges = limitsOverviewRelationships
            ? edges.filter { connections.edgeIDs.contains($0.id) || $0.id == erdVM.selectedRelationship?.id }
            : edges
        let contentSize = ERDGeometry.contentBounds(of: nodes)
        return ZStack(alignment: .topLeading) {
            connectorLayer(nodes: nodes, edges: drawnEdges, related: connections.edgeIDs,
                           geometry: geometry, largeDiagram: largeDiagram)

            ZStack(alignment: .topLeading) {
                ForEach(drawnNodes) { node in
                    interactiveNode(node, isRelated: connections.nodeIDs.contains(node.id), showColumns: showColumns)
                }
            }
            .frame(width: contentSize.width, height: contentSize.height, alignment: .topLeading)
            .scaleEffect(erdVM.scale, anchor: .topLeading)
            .offset(x: erdVM.offset.x, y: erdVM.offset.y)
        }
        .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
    }

    private func connectorLayer(
        nodes: [ERDNode], edges: [ERDEdge], related: Set<String>,
        geometry: ERDEdgesCanvas.Viewport, largeDiagram: Bool
    ) -> some View {
        let routes = connectorRoutes(nodes: nodes, edges: edges)
        let progress = reduceMotion || isDraggingNode ? 1 : lineReveal
        let sweep = largeDiagram || edges.count > 180 || routes.values.reduce(0) { $0 + $1.count } > 180
        return ERDEdgesCanvas(
            nodes: nodes, edges: edges, routes: routes,
            highlightedEdgeID: erdVM.selectedRelationship?.id ?? hoveredEdgeID,
            relatedEdgeIDs: related, minimumLineWidth: (erdVM.showsOverview ? 0.45 : 0.8) / geometry.scale,
            showsCardinality: false, revealProgress: progress, viewport: geometry, sweepsConnectors: sweep
        )
    }

    private func connectorRoutes(nodes: [ERDNode], edges: [ERDEdge]) -> [String: [ERDGeometry.Route]] {
        guard isDraggingNode else { return cachedRoutes }
        let movingEdges = edges.filter { nodeDragStart[$0.sourceNodeID] != nil || nodeDragStart[$0.targetNodeID] != nil }
        let endpointIDs = Set(movingEdges.flatMap { [$0.sourceNodeID, $0.targetNodeID] })
        let movingEndpoints = nodes.filter { endpointIDs.contains($0.id) }
        let direct = ERDRouter.routes(nodes: movingEndpoints, edges: movingEdges, avoidingObstacles: false,
                                      usingHeaders: erdVM.showsOverview)
        return cachedRoutes.merging(direct) { _, moved in moved }
    }

    private func revealLines() async {
        guard lineReveal == 0 else { return }
        if reduceMotion {
            lineReveal = 1
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(100))
            withAnimation(.easeOut(duration: 0.45)) { lineReveal = 1 }
        } catch {
            return
        }
    }

    private func visibleCards(in viewport: ERDEdgesCanvas.Viewport, from nodes: [ERDNode], showColumns: Bool) -> [ERDNode] {
        let margin = 48 / viewport.scale
        let bounds = viewport.diagramBounds.insetBy(dx: -margin, dy: -margin)
        return nodes.filter { node in
            var frame = ERDGeometry.frame(for: node)
            if !showColumns { frame.size.height = ERDMetrics.headerHeight }
            return nodeDragStart[node.id] != nil || bounds.intersects(frame)
        }
    }

    private func interactiveNode(_ node: ERDNode, isRelated: Bool, showColumns: Bool) -> some View {
        let isSelected = node.id == erdVM.selectedNodeID
        return ERDTableNodeView(node: node, isSelected: isSelected, isRelated: isRelated,
                                showsColumns: showColumns,
                                onSelect: { selectTable(node.id) })
            .offset(x: node.position.x, y: node.position.y)
            .gesture(nodeDrag(node))
            .onTapGesture(count: 2) { toggleCollapse(node) }
            .onTapGesture { selectTable(node.id) }
            .contextMenu {
                Button(node.isCollapsed ? "Expand" : "Collapse") { toggleCollapse(node) }
                Button("Hide Table") {
                    erdVM.hideNode(id: node.id)
                    appVM.saveDiagramLayout()
                }
            }
    }

    // MARK: - Edits

    private func selectTable(_ id: String) {
        Task { await appVM.selectDiagramTable(id) }
    }

    private func toggleCollapse(_ node: ERDNode) {
        erdVM.toggleCollapse(id: node.id)
        appVM.saveDiagramLayout()
    }

    // MARK: - Gestures

    private func nodeDrag(_ node: ERDNode) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let start = nodeDragStart[node.id] ?? node.position
                if nodeDragStart[node.id] == nil { nodeDragStart[node.id] = start }
                // Translation is in screen points; divide by scale to convert to
                // diagram coordinates. Clamp to the positive quadrant so the
                // content bounds (and exports) stay anchored at the origin.
                let moved = CGPoint(
                    x: max(0, start.x + value.translation.width / erdVM.scale),
                    y: max(0, start.y + value.translation.height / erdVM.scale)
                )
                erdVM.moveNode(id: node.id, to: moved)
            }
            .onEnded { _ in
                nodeDragStart[node.id] = nil
                erdVM.recomputeRoutes() // re-run obstacle routing for the settled layout
                appVM.saveDiagramLayout()
            }
    }

    private func diagramPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(
            x: (location.x - erdVM.offset.x) / erdVM.scale,
            y: (location.y - erdVM.offset.y) / erdVM.scale
        )
    }

    private func selectRelationship(at location: CGPoint) {
        guard let id = edge(at: diagramPoint(location)) else {
            erdVM.selectNode(nil)
            return
        }
        appVM.navigatorVM.inspectedContainer = nil
        erdVM.selectRelationship(id)
        appVM.showInspector = true
    }

    /// The relationship line nearest the given diagram-space point, within a
    /// small (zoom-independent) tolerance, or nil.
    private func edge(at point: CGPoint) -> String? {
        let tolerance = (erdVM.showsOverview ? 4 : 8) / erdVM.scale
        let routes = cachedRoutes
        let visibleIDs: Set<String>?
        if limitsOverviewRelationships {
            var related = erdVM.highlightedConnections(in: erdVM.visibleEdges).edgeIDs
            if let selected = erdVM.selectedRelationship { related.insert(selected.id) }
            guard !related.isEmpty else { return nil }
            visibleIDs = related
        } else {
            visibleIDs = nil
        }
        var bestID: String?
        var bestDistance = tolerance
        for (id, paths) in routes where visibleIDs?.contains(id) ?? true {
            for route in paths {
                guard route.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { continue }
                let distance = ERDGeometry.distance(from: point, toPolyline: route.points)
                guard distance < tolerance else { continue }
                if distance < bestDistance || (distance == bestDistance && bestID.map { id < $0 } == true) {
                    bestDistance = distance
                    bestID = id
                }
            }
        }
        return bestID
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let start = panStart ?? erdVM.offset
                if panStart == nil { panStart = start }
                erdVM.offset = CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height)
            }
            .onEnded { _ in
                panStart = nil
                appVM.saveDiagramLayout()
            }
    }
}

/// Read native magnification events over the viewport, including over draggable
/// tables. The view never intercepts mouse clicks or drags.
private struct CanvasZoomInput: NSViewRepresentable {
    var onZoom: (CGFloat, CGPoint) -> Void
    var onPan: (CGPoint) -> Void

    func makeNSView(context _: Context) -> EventView { EventView() }
    func updateNSView(_ view: EventView, context _: Context) {
        view.onZoom = onZoom
        view.onPan = onPan
    }

    static func dismantleNSView(_ view: EventView, coordinator _: ()) {
        view.removeMonitor()
    }

    final class EventView: NSView {
        var onZoom: ((CGFloat, CGPoint) -> Void)?
        var onPan: ((CGPoint) -> Void)?
        private var monitor: Any?
        private var pinchAnchor: CGPoint?

        override var isFlipped: Bool { true }

        override func hitTest(_: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return event }
                    return self.handle(event)
                }
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            pinchAnchor = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window else { return event }
            let location: CGPoint
            if let eventWindow = event.window {
                guard eventWindow === window else { return event }
                location = event.locationInWindow
            } else {
                guard window.isKeyWindow else { return event }
                location = window.convertPoint(fromScreen: event.locationInWindow)
            }
            let point = convert(location, from: nil)

            if event.type == .magnify {
                if event.phase == .began { pinchAnchor = nil }
                guard let anchor = pinchAnchor ?? (bounds.contains(point) ? point : nil) else { return event }
                if event.phase != .cancelled { onZoom?(1 + event.magnification, anchor) }
                pinchAnchor = event.phase == .ended || event.phase == .cancelled ? nil : anchor
                return nil
            }

            guard bounds.contains(point) else { return event }
            if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
                let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.deltaY * 0.15
                onZoom?(exp(-delta), point)
            } else {
                onPan?(CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY))
            }
            return nil
        }
    }
}

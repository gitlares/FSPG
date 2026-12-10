import SwiftUI

/// The whole diagram drawn at natural (un-zoomed) size: an edge layer behind a
/// set of table cards positioned in diagram coordinates. Deliberately free of
/// viewport transforms and gestures so it renders identically whether shown
/// inside the interactive canvas or handed to `ImageRenderer` for export.
struct ERDDiagramContentView: View {
    let nodes: [ERDNode]
    let edges: [ERDEdge]
    var selectedNodeID: String?
    /// Filled behind the diagram. Opaque for export; the interactive canvas can
    /// pass a matching background so on-screen and exported output agree.
    var background: Color = Theme.bg

    private var contentSize: CGSize {
        ERDGeometry.contentBounds(of: nodes)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            background

            ERDEdgesCanvas(nodes: nodes, edges: edges)

            ForEach(nodes) { node in
                ERDTableNodeView(node: node, isSelected: node.id == selectedNodeID)
                    .offset(x: node.position.x, y: node.position.y)
            }
        }
        .frame(width: contentSize.width, height: contentSize.height, alignment: .topLeading)
    }
}

/// Connectors with an arrow at the parent end, a dot at the child end and
/// both multiplicities on the corresponding foreign-key branch.
struct ERDEdgesCanvas: View {
    let nodes: [ERDNode]
    let edges: [ERDEdge]
    /// Precomputed routes. When nil, routes are computed internally (one-shot —
    /// used by export). An empty dictionary forces cheap direct routing, used
    /// while a node is being dragged.
    var routes: [String: [ERDGeometry.Route]]?
    /// Selected or hovered edge, drawn on top in the accent color.
    var highlightedEdgeID: String?
    /// Connections of the selected table, between the normal layer and the
    /// individually selected or hovered connector.
    var relatedEdgeIDs: Set<String> = []
    var minimumLineWidth: CGFloat = 0
    var showsCardinality = true

    private var contentSize: CGSize {
        ERDGeometry.contentBounds(of: nodes)
    }

    var body: some View {
        Canvas { context, _ in
            let resolved = routes.flatMap { $0.isEmpty ? nil : $0 }
                ?? ERDRouter.routes(nodes: nodes, edges: edges, avoidingObstacles: routes == nil)
            for edge in edges where edge.id != highlightedEdgeID && !relatedEdgeIDs.contains(edge.id) {
                drawEdge(context: context, edge: edge, routes: resolved[edge.id] ?? [], emphasis: nil)
            }
            for edge in edges where edge.id != highlightedEdgeID && relatedEdgeIDs.contains(edge.id) {
                drawEdge(context: context, edge: edge, routes: resolved[edge.id] ?? [], emphasis: Theme.blue)
            }
            if let edge = edges.first(where: { $0.id == highlightedEdgeID }) {
                let emphasis = relatedEdgeIDs.contains(edge.id) ? Theme.blue : Theme.accent
                drawEdge(context: context, edge: edge, routes: resolved[edge.id] ?? [], emphasis: emphasis)
            }
        }
        .frame(width: contentSize.width, height: contentSize.height)
        .allowsHitTesting(false)
    }

    private func drawEdge(context: GraphicsContext, edge: ERDEdge, routes: [ERDGeometry.Route], emphasis: Color?) {
        let lineColor = emphasis ?? Theme.diagramConnector
        let markerColor = emphasis ?? Theme.ink2
        let lineWidth = max(emphasis == nil ? 1.5 : 2.5, minimumLineWidth * (emphasis == nil ? 1 : 1.8))
        for route in routes {
            guard let from = route.points.first, let to = route.points.last, route.points.count >= 2 else { continue }
            context.stroke(Path(route.path), with: .color(lineColor),
                           style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))

            let childDot = Path(ellipseIn: CGRect(x: from.x - 3, y: from.y - 3, width: 6, height: 6))
            context.fill(childDot, with: .color(emphasis ?? Theme.blue))

            let incoming = route.points[route.points.count - 2]
            let angle = atan2(to.y - incoming.y, to.x - incoming.x)
            context.fill(arrowhead(at: to, angle: angle, length: 9, spread: .pi / 7), with: .color(markerColor))
        }

        if showsCardinality, let route = routes.first, let label = ERDGeometry.cardinalityLabel(for: edge, route: route) {
            context.draw(
                Text(label.text).font(Theme.mono(size: 11, weight: .semibold)).foregroundStyle(markerColor),
                at: label.position,
                anchor: label.extendsRight ? .leading : .trailing
            )
        }
    }

    private func arrowhead(at tip: CGPoint, angle: CGFloat, length: CGFloat, spread: CGFloat) -> Path {
        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: tip.x - length * cos(angle - spread), y: tip.y - length * sin(angle - spread)))
        path.addLine(to: CGPoint(x: tip.x - length * cos(angle + spread), y: tip.y - length * sin(angle + spread)))
        path.closeSubpath()
        return path
    }
}

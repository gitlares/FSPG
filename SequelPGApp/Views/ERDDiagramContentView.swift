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
struct ERDEdgesCanvas: View, Animatable {
    struct Viewport {
        let size: CGSize
        let offset: CGPoint
        let scale: CGFloat

        var diagramBounds: CGRect {
            CGRect(x: -offset.x / scale, y: -offset.y / scale,
                   width: size.width / scale, height: size.height / scale)
        }
    }

    let nodes: [ERDNode]
    let edges: [ERDEdge]
    /// Interactive diagrams provide cached routes. Export computes them once.
    var routes: [String: [ERDGeometry.Route]]?
    /// Selected or hovered edge, drawn on top in the accent color.
    var highlightedEdgeID: String?
    /// Connections of the selected table, between the normal layer and the
    /// individually selected or hovered connector.
    var relatedEdgeIDs: Set<String> = []
    var minimumLineWidth: CGFloat = 0
    var showsCardinality = true
    var revealProgress: CGFloat = 1
    var viewport: Viewport?
    var sweepsConnectors = false

    var animatableData: CGFloat {
        get { revealProgress }
        set { revealProgress = newValue }
    }

    private var contentSize: CGSize {
        viewport?.size ?? ERDGeometry.contentBounds(of: nodes)
    }

    var body: some View {
        Canvas { context, size in
            guard revealProgress > 0 else { return }
            let resolved = routes ?? ERDRouter.routes(nodes: nodes, edges: edges)
            var layer = context
            var visibleBounds = viewport?.diagramBounds
            // Sweep one clip over the viewport for dense diagrams, keeping
            // their paths cached and skipping connectors outside the reveal.
            if sweepsConnectors && revealProgress < 1 {
                layer.clip(to: Path(CGRect(x: 0, y: 0, width: size.width * revealProgress, height: size.height)))
                if let bounds = visibleBounds {
                    visibleBounds = CGRect(origin: bounds.origin,
                                           size: CGSize(width: bounds.width * revealProgress, height: bounds.height))
                }
            }
            if let viewport {
                layer.translateBy(x: viewport.offset.x, y: viewport.offset.y)
                layer.scaleBy(x: viewport.scale, y: viewport.scale)
            }
            let margin = 12 / min(viewport?.scale ?? 1, 1)
            visibleBounds = visibleBounds?.insetBy(dx: -margin, dy: -margin)
            for edge in edges where edge.id != highlightedEdgeID && !relatedEdgeIDs.contains(edge.id) {
                drawEdge(context: layer, edge: edge, routes: resolved[edge.id] ?? [], emphasis: nil, visibleBounds: visibleBounds)
            }
            for edge in edges where edge.id != highlightedEdgeID && relatedEdgeIDs.contains(edge.id) {
                drawEdge(context: layer, edge: edge, routes: resolved[edge.id] ?? [], emphasis: Theme.diagramRelated, visibleBounds: visibleBounds)
            }
            if let edge = edges.first(where: { $0.id == highlightedEdgeID }) {
                let emphasis = relatedEdgeIDs.contains(edge.id) ? Theme.diagramRelated : Theme.accent
                drawEdge(context: layer, edge: edge, routes: resolved[edge.id] ?? [], emphasis: emphasis, visibleBounds: visibleBounds)
            }
        }
        .frame(width: contentSize.width, height: contentSize.height)
        .allowsHitTesting(false)
    }

    private func drawEdge(
        context: GraphicsContext, edge: ERDEdge, routes: [ERDGeometry.Route], emphasis: Color?, visibleBounds: CGRect?
    ) {
        let hasFocus = highlightedEdgeID != nil || !relatedEdgeIDs.isEmpty
        let neutral = Theme.diagramConnector.opacity(hasFocus ? 0.5 : 1)
        let lineColor = emphasis ?? neutral
        let markerColor = emphasis ?? neutral
        let lineWidth = max(emphasis == nil ? 1.5 : 2.5, minimumLineWidth * (emphasis == nil ? 1 : 1.8))
        let progress = sweepsConnectors ? 1 : revealProgress
        for route in routes {
            if let visibleBounds, !visibleBounds.intersects(route.bounds) { continue }
            guard let from = route.points.first, let to = route.points.last, route.points.count >= 2 else { continue }
            let path = Path(route.path)
            let stroke = progress < 1 ? path.trimmedPath(from: 0, to: progress) : path
            context.stroke(stroke, with: .color(lineColor),
                           style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))

            let childDot = Path(ellipseIn: CGRect(x: from.x - 3, y: from.y - 3, width: 6, height: 6))
            context.fill(childDot, with: .color(markerColor))

            guard progress >= 1 else { continue }
            let incoming = route.points[route.points.count - 2]
            let angle = atan2(to.y - incoming.y, to.x - incoming.x)
            context.fill(arrowhead(at: to, angle: angle, length: 9, spread: .pi / 7), with: .color(markerColor))
        }

        if progress >= 1, showsCardinality, let route = routes.first,
           let label = ERDGeometry.cardinalityLabel(for: edge, route: route) {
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

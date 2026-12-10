import CoreGraphics
import XCTest
@testable import SequelPG

@MainActor
final class ERDViewModelTests: XCTestCase {

    private func sampleDiagram() -> ERDDiagram {
        ERDDiagram.build(
            schema: "public",
            tables: [
                DBObject(schema: "public", name: "users", type: .table),
                DBObject(schema: "public", name: "orders", type: .table),
            ],
            columnsByTable: [
                "users": [pkColumn("id")],
                "orders": [pkColumn("id"), plainColumn("user_id")],
            ],
            foreignKeys: [
                ConstraintInfo(
                    schema: "public",
                    table: "orders",
                    name: "fk",
                    kind: .foreignKey,
                    definition: "",
                    columns: ["user_id"],
                    referencedTable: "public.users",
                    referencedColumns: ["id"]
                ),
            ]
        )
    }

    private func pkColumn(_ name: String) -> ColumnInfo {
        ColumnInfo(
            name: name,
            ordinalPosition: 1,
            dataType: "int4",
            isNullable: false,
            columnDefault: nil,
            characterMaximumLength: nil,
            isPrimaryKey: true
        )
    }

    private func plainColumn(_ name: String) -> ColumnInfo {
        ColumnInfo(
            name: name,
            ordinalPosition: 2,
            dataType: "int4",
            isNullable: true,
            columnDefault: nil,
            characterMaximumLength: nil
        )
    }

    func testSetDiagramClearsSelection() {
        let vm = ERDViewModel()
        vm.selectedNodeID = "stale"
        vm.setDiagram(sampleDiagram())
        XCTAssertNil(vm.selectedNodeID)
        XCTAssertEqual(vm.diagram?.nodes.count, 2)
    }

    func testRelationshipSelectionClearsWhenSelectingTableOrHidingEndpoint() throws {
        let vm = ERDViewModel()
        vm.setDiagram(sampleDiagram())
        let relationship = try XCTUnwrap(vm.visibleEdges.first)

        vm.selectNode(relationship.sourceNodeID)
        vm.selectRelationship(relationship.id)
        XCTAssertEqual(vm.selectedRelationship, relationship)
        XCTAssertNil(vm.selectedNodeID)

        vm.selectNode(relationship.targetNodeID)
        XCTAssertNil(vm.selectedRelationship)

        vm.selectRelationship(relationship.id)
        vm.hideNode(id: relationship.targetNodeID)
        XCTAssertNil(vm.selectedRelationship)
    }

    func testSelectedTableHighlightsItsDirectConnectionsInBothDirections() throws {
        let vm = ERDViewModel()
        var diagram = sampleDiagram()
        let relationship = try XCTUnwrap(diagram.edges.first)
        diagram.edges.append(ERDEdge(id: "self", constraintName: "self", sourceNodeID: "public.users",
                                     sourceColumns: ["id"], targetNodeID: "public.users", targetColumns: ["id"],
                                     cardinality: .oneToOne))
        vm.setDiagram(diagram)

        vm.selectTable(DBObject(schema: "public", name: "orders", type: .table))
        var connections = vm.highlightedConnections(in: vm.visibleEdges)
        XCTAssertEqual(connections.edgeIDs, [relationship.id])
        XCTAssertEqual(connections.nodeIDs, ["public.users"])

        vm.selectTable(DBObject(schema: "public", name: "users", type: .table))
        connections = vm.highlightedConnections(in: vm.visibleEdges)
        XCTAssertEqual(connections.edgeIDs, [relationship.id, "self"])
        XCTAssertEqual(connections.nodeIDs, ["public.orders"])

        vm.hideNode(id: "public.orders")
        connections = vm.highlightedConnections(in: vm.visibleEdges)
        XCTAssertEqual(connections.edgeIDs, ["self"])
        XCTAssertTrue(connections.nodeIDs.isEmpty)

        vm.selectRelationship("self")
        XCTAssertTrue(vm.highlightedConnections(in: vm.visibleEdges).edgeIDs.isEmpty)
    }

    func testMoveNode() {
        let vm = ERDViewModel()
        vm.setDiagram(sampleDiagram())
        vm.moveNode(id: "public.users", to: CGPoint(x: 120, y: 240))
        XCTAssertEqual(vm.diagram?.node(id: "public.users")?.position, CGPoint(x: 120, y: 240))
    }

    func testToggleCollapse() {
        let vm = ERDViewModel()
        vm.setDiagram(sampleDiagram())
        vm.toggleCollapse(id: "public.users")
        XCTAssertEqual(vm.diagram?.node(id: "public.users")?.isCollapsed, true)
        vm.toggleCollapse(id: "public.users")
        XCTAssertEqual(vm.diagram?.node(id: "public.users")?.isCollapsed, false)
    }

    func testHideNodeRemovesItAndItsEdges() {
        let vm = ERDViewModel()
        vm.setDiagram(sampleDiagram())
        XCTAssertEqual(vm.visibleNodes.count, 2)
        XCTAssertEqual(vm.visibleEdges.count, 1)

        vm.hideNode(id: "public.users")
        XCTAssertEqual(vm.visibleNodes.count, 1)
        XCTAssertTrue(vm.hasHiddenNodes)
        XCTAssertEqual(vm.visibleEdges.count, 0, "Edge with a hidden endpoint should not be drawn")
    }

    func testShowAllNodes() {
        let vm = ERDViewModel()
        vm.setDiagram(sampleDiagram())
        vm.hideNode(id: "public.users")
        vm.showAllNodes()
        XCTAssertFalse(vm.hasHiddenNodes)
        XCTAssertEqual(vm.visibleNodes.count, 2)
    }

    func testGestureZoomKeepsPointUnderCursorWhenClamped() {
        let vm = ERDViewModel()
        vm.offset = CGPoint(x: 20, y: 10)
        let anchor = CGPoint(x: 120, y: 60)

        vm.zoom(to: 4, around: anchor)
        XCTAssertEqual(vm.scale, ERDViewModel.maxScale)
        XCTAssertEqual(vm.offset, CGPoint(x: -130, y: -65))

        vm.zoom(to: 0.5, around: anchor)
        XCTAssertEqual(vm.scale, 0.5)
        XCTAssertEqual(vm.offset.x, 70, accuracy: 0.001)
        XCTAssertEqual(vm.offset.y, 35, accuracy: 0.001)
    }

    func testZoomIsClamped() {
        let vm = ERDViewModel()
        vm.zoom(to: 99)
        XCTAssertEqual(vm.scale, ERDViewModel.maxScale)
        vm.zoom(to: 0.0001)
        XCTAssertEqual(vm.scale, ERDViewModel.minScale)
    }

    func testFitKeepsFarawayTablesInsideViewportAndCanZoomBackOut() {
        let vm = ERDViewModel()
        var diagram = sampleDiagram()
        diagram.nodes[0].position = CGPoint(x: 25_000, y: 15_000)
        vm.setDiagram(diagram)
        vm.viewportSize = CGSize(width: 800, height: 600)

        vm.fitToViewport()
        let fit = vm.scale
        let bounds = ERDGeometry.contentBounds(of: vm.visibleNodes)
        XCTAssertLessThan(fit, ERDViewModel.minScale)
        XCTAssertFalse(vm.canZoomOut)
        XCTAssertLessThanOrEqual(vm.offset.x + bounds.width * fit, vm.viewportSize.width - 23)
        XCTAssertLessThanOrEqual(vm.offset.y + bounds.height * fit, vm.viewportSize.height - 23)

        let center = CGPoint(x: vm.viewportSize.width / 2, y: vm.viewportSize.height / 2)
        let point = CGPoint(x: (center.x - vm.offset.x) / fit, y: (center.y - vm.offset.y) / fit)
        vm.zoom(to: fit * ERDViewModel.zoomStep)
        XCTAssertGreaterThan(vm.scale, fit)
        XCTAssertTrue(vm.canZoomOut)
        XCTAssertEqual(vm.offset.x + point.x * vm.scale, center.x, accuracy: 0.001)
        XCTAssertEqual(vm.offset.y + point.y * vm.scale, center.y, accuracy: 0.001)
        vm.zoom(to: fit / ERDViewModel.zoomStep)
        XCTAssertEqual(vm.scale, fit, accuracy: 0.001)
    }

    func testZoomInFromBlankGutterKeepsDiagramInView() {
        let vm = ERDViewModel()
        var diagram = sampleDiagram()
        diagram.nodes[0].position = CGPoint(x: 0, y: 3_000)
        vm.setDiagram(diagram)
        vm.viewportSize = CGSize(width: 900, height: 600)
        vm.fitToViewport()
        let originalLeft = vm.offset.x
        XCTAssertGreaterThan(originalLeft, 100)

        vm.zoom(to: 0.75, around: CGPoint(x: 100, y: 120))
        XCTAssertEqual(vm.offset.x, originalLeft, accuracy: 0.001)
        XCTAssertEqual(vm.scale, 0.75)
    }

    func testDenseOverviewRoutesAttachToHeadersAndRefreshWhenMoved() throws {
        let vm = ERDViewModel()
        var diagram = sampleDiagram()
        diagram.nodes += (0..<100).map { ERDNode(schema: "public", name: "table_\($0)", columns: []) }
        diagram.nodes[0].position = CGPoint(x: 300, y: 150)
        vm.setDiagram(diagram)
        vm.zoom(to: 0.3)

        XCTAssertTrue(vm.showsOverview)
        let edge = try XCTUnwrap(diagram.edges.first)
        let original = try XCTUnwrap(diagram.node(id: edge.sourceNodeID))
        let route = try XCTUnwrap(vm.overviewRoutes[edge.id]?.first)
        XCTAssertEqual(route.points.first?.y, original.position.y + ERDMetrics.headerHeight / 2)

        vm.moveNode(id: edge.sourceNodeID, to: CGPoint(x: 800, y: 450))
        vm.recomputeRoutes()
        XCTAssertEqual(vm.overviewRoutes[edge.id]?.first?.points.first?.y, 450 + ERDMetrics.headerHeight / 2)
        vm.zoom(to: 0.5)
        XCTAssertFalse(vm.showsOverview)
    }

    func testApplyAutoLayoutAssignsPositions() {
        let vm = ERDViewModel()
        vm.setDiagram(sampleDiagram())
        vm.moveNode(id: "public.users", to: .zero)
        vm.moveNode(id: "public.orders", to: .zero)
        vm.applyAutoLayout()
        // Distinct, non-negative positions after layout.
        let positions = vm.diagram?.nodes.map(\.position) ?? []
        XCTAssertEqual(Set(positions.map { "\($0.x),\($0.y)" }).count, positions.count)
    }

    func testCurrentLayoutAndApplyRoundTrip() {
        let source = ERDViewModel()
        source.setDiagram(sampleDiagram())
        source.moveNode(id: "public.users", to: CGPoint(x: 50, y: 60))
        source.toggleCollapse(id: "public.orders")
        source.hideNode(id: "public.users")
        source.scale = 1.25
        source.offset = CGPoint(x: 7, y: 8)
        let layout = source.currentLayout()

        let restored = ERDViewModel()
        restored.setDiagram(sampleDiagram())
        restored.apply(layout: layout)

        // The node arrangement is restored…
        XCTAssertEqual(restored.diagram?.node(id: "public.users")?.position, CGPoint(x: 50, y: 60))
        XCTAssertEqual(restored.diagram?.node(id: "public.orders")?.isCollapsed, true)
        XCTAssertEqual(restored.diagram?.node(id: "public.users")?.isHidden, true)
        // …but the viewport is intentionally NOT restored (it's reframed on open),
        // so it stays at the default that setDiagram reset it to.
        XCTAssertEqual(restored.scale, 1)
        XCTAssertEqual(restored.offset, .zero)
    }

    func testClearResetsState() {
        let vm = ERDViewModel()
        vm.setDiagram(sampleDiagram())
        vm.scale = 2
        vm.offset = CGPoint(x: 10, y: 10)
        vm.clear()
        XCTAssertNil(vm.diagram)
        XCTAssertNil(vm.selectedSchema)
        XCTAssertEqual(vm.scale, 1)
        XCTAssertEqual(vm.offset, .zero)
    }
}

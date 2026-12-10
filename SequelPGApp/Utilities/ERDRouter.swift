import CoreGraphics
import Foundation

/// Obstacle-avoiding orthogonal edge router for the ERD. Routes every foreign-key
/// connector through the corridors *between* table cards using A* on a coordinate
/// grid, keeping the routes outside of table cards. Each paired column
/// has its own route. A turn penalty and deterministic routing order reduce
/// line-to-line crossings.
///
/// Pure and deterministic — no SwiftUI, no database — so it is unit-testable and
/// shared by the on-screen Canvas and the SVG/PDF exporters.
enum ERDRouter {
    /// Distance kept between routed lines and card edges. Also the corridor
    /// half-width; the layout engine leaves larger gaps than this so corridors
    /// always exist.
    static let clearance: CGFloat = 16
    private static let turnPenalty: CGFloat = 60
    /// Cost added per already-routed line a candidate segment would cross.
    private static let crossingPenalty: CGFloat = 200
    /// Shared limit on the obstacle and crossing checks for one diagram.
    private static let routingBudget = 2_000_000

    /// Routes each pair in a foreign key. The routes share the constraint ID
    /// so hovering any pair can highlight the entire relationship.
    static func routes(
        nodes: [ERDNode], edges: [ERDEdge], avoidingObstacles: Bool = true, usingHeaders: Bool = false
    ) -> [String: [ERDGeometry.Route]] {
        let nodesByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let frames = nodesByID.mapValues(ERDGeometry.frame(for:))
        let mayRouteAroundObstacles = avoidingObstacles && nodes.count <= 96 && edges.count <= 180
        let orderedEdges = mayRouteAroundObstacles
            ? edges.sorted { lhs, rhs in
                let dl = centerDistance(lhs, frames)
                let dr = centerDistance(rhs, frames)
                return dl == dr ? lhs.id < rhs.id : dl < dr
            }
            : edges
        let connections = orderedEdges.flatMap { attachments(for: $0, nodes: nodesByID, frames: frames, usingHeaders: usingHeaders) }
        guard !connections.isEmpty else { return [:] }

        // Dense diagrams use direct connectors to bound routing cost. Both
        // modes retain the same column attachments and relationship labels.
        let useObstacleRouting = mayRouteAroundObstacles && connections.count <= 180
        let obstacles = useObstacleRouting ? nodes.map(ERDGeometry.frame(for:)) : []
        var xs: [CGFloat] = []
        var ys: [CGFloat] = []
        if useObstacleRouting {
            var xValues = Set<CGFloat>()
            var yValues = Set<CGFloat>()
            for rect in obstacles {
                xValues.formUnion([rect.minX - clearance, rect.maxX + clearance])
                yValues.formUnion([rect.minY - clearance, rect.maxY + clearance])
            }
            for connection in connections {
                xValues.formUnion([connection.source.stub.x, connection.target.stub.x])
                yValues.formUnion([connection.source.stub.y, connection.target.stub.y])
            }
            xs = withLanes(xValues.sorted())
            ys = withLanes(yValues.sorted())
        }

        var result: [String: [ERDGeometry.Route]] = [:]
        var used: [(CGPoint, CGPoint)] = []
        var remainingChecks = routingBudget
        for connection in connections {
            if Task.isCancelled { break }
            let source = connection.source
            let target = connection.target
            let interior = useObstacleRouting && remainingChecks > 0 && source.stub != target.stub ? astar(
                from: source.stub, to: target.stub, xs: xs, ys: ys, obstacles: obstacles, used: used,
                remainingChecks: &remainingChecks
            ) : nil
            let points = simplify([source.attach] + (interior ?? directInterior(connection)) + [target.attach])
            let route = ERDGeometry.Route(
                points: points,
                path: ERDGeometry.roundedPath(points, radius: ERDMetrics.edgeCornerRadius)
            )
            result[connection.edgeID, default: []].append(route)
            if useObstacleRouting && remainingChecks > 0 {
                used.append(contentsOf: zip(points, points.dropFirst()))
            }
        }
        return result
    }

    private static func centerDistance(_ edge: ERDEdge, _ frames: [String: CGRect]) -> CGFloat {
        guard let s = frames[edge.sourceNodeID], let t = frames[edge.targetNodeID] else {
            return .greatestFiniteMagnitude
        }
        return abs(s.midX - t.midX) + abs(s.midY - t.midY)
    }

    /// Inserts a lane line in the middle of every wide gap between adjacent grid
    /// coordinates, giving the router parallel channels to spread lines across.
    private static func withLanes(_ coords: [CGFloat]) -> [CGFloat] {
        guard coords.count > 1 else { return coords }
        var out: [CGFloat] = []
        for index in 0 ..< coords.count {
            out.append(coords[index])
            if index < coords.count - 1 {
                let gap = coords[index + 1] - coords[index]
                if gap > 4 * clearance {
                    out.append((coords[index] + coords[index + 1]) / 2)
                }
            }
        }
        return out
    }

    // MARK: - Attach points

    private struct Anchor {
        let attach: CGPoint
        let stub: CGPoint
        let exitsRight: Bool
    }

    private struct Attachment {
        let edgeID: String
        let source: Anchor
        let target: Anchor
    }

    private static func attachments(
        for edge: ERDEdge,
        nodes: [String: ERDNode],
        frames: [String: CGRect],
        usingHeaders: Bool
    ) -> [Attachment] {
        guard let source = nodes[edge.sourceNodeID], let target = nodes[edge.targetNodeID],
              let sourceFrame = frames[source.id], let targetFrame = frames[target.id]
        else { return [] }

        let sourceRight = targetFrame.maxX > sourceFrame.minX
        let targetRight = sourceFrame.maxX > targetFrame.minX
        let pairs: [(String?, String?)] = usingHeaders ? [] : zip(edge.sourceColumns, edge.targetColumns).map { ($0, $1) }
        let columns = pairs.isEmpty ? [(nil, nil)] : pairs
        return columns.map { sourceColumn, targetColumn in
            Attachment(
                edgeID: edge.id,
                source: anchor(node: source, frame: sourceFrame, column: sourceColumn, right: sourceRight),
                target: anchor(node: target, frame: targetFrame, column: targetColumn, right: targetRight)
            )
        }
    }

    private static func anchor(node: ERDNode, frame: CGRect, column: String?, right: Bool) -> Anchor {
        let row = node.isCollapsed ? nil : node.columns.firstIndex { $0.name == column }
        let center = row.map(ERDMetrics.columnCenterY(at:)) ?? ERDMetrics.headerHeight / 2
        let x = right ? frame.maxX : frame.minX
        let y = frame.minY + center
        return Anchor(
            attach: CGPoint(x: x, y: y),
            stub: CGPoint(x: x + (right ? clearance : -clearance), y: y),
            exitsRight: right
        )
    }

    private static func directInterior(_ connection: Attachment) -> [CGPoint] {
        let source = connection.source
        let target = connection.target
        if source.attach == target.attach {
            let x = source.stub.x + (source.exitsRight ? clearance : -clearance)
            let y = source.stub.y + clearance
            return [CGPoint(x: x, y: source.stub.y), CGPoint(x: x, y: y), CGPoint(x: source.stub.x, y: y), source.stub]
        }
        let x: CGFloat
        if source.exitsRight == target.exitsRight {
            x = source.exitsRight ? max(source.stub.x, target.stub.x) : min(source.stub.x, target.stub.x)
        } else {
            x = (source.stub.x + target.stub.x) / 2
        }
        return [source.stub, CGPoint(x: x, y: source.stub.y), CGPoint(x: x, y: target.stub.y), target.stub]
    }

    // MARK: - A* on the coordinate grid

    private static func astar(
        from start: CGPoint,
        to goal: CGPoint,
        xs: [CGFloat],
        ys: [CGFloat],
        obstacles: [CGRect],
        used: [(CGPoint, CGPoint)],
        remainingChecks: inout Int
    ) -> [CGPoint]? {
        guard
            let startI = index(of: start.x, in: xs), let startJ = index(of: start.y, in: ys),
            let goalI = index(of: goal.x, in: xs), let goalJ = index(of: goal.y, in: ys)
        else {
            return nil
        }

        let columns = xs.count
        let rows = ys.count
        // State = grid cell + entry direction (0 none, 1 horizontal, 2 vertical),
        // so the turn penalty can be charged correctly.
        func key(_ i: Int, _ j: Int, _ dir: Int) -> Int { (i * rows + j) * 3 + dir }

        var gScore: [Int: CGFloat] = [:]
        var cameFrom: [Int: Int] = [:]
        var heap = MinHeap()
        var counter = 0
        // Each expanded cell can check four neighbors against the obstacles
        // and segments routed so far. Reserve that work before expanding.
        let checksPerCell = 4 * (obstacles.count + used.count)

        let startKey = key(startI, startJ, 0)
        gScore[startKey] = 0
        heap.push(.init(
            priority: heuristic(startI, startJ, goalI, goalJ, xs, ys),
            order: counter, i: startI, j: startJ, dir: 0, g: 0
        ))
        counter += 1

        while let current = heap.pop() {
            if current.i == goalI, current.j == goalJ {
                return reconstruct(cameFrom: cameFrom, lastKey: key(current.i, current.j, current.dir), xs: xs, ys: ys, rows: rows)
            }
            let currentKey = key(current.i, current.j, current.dir)
            // Skip stale heap entries.
            if let best = gScore[currentKey], best < current.g { continue }
            guard remainingChecks >= checksPerCell, !Task.isCancelled else {
                remainingChecks = 0
                return nil
            }
            remainingChecks -= checksPerCell

            let neighbors = [(current.i - 1, current.j), (current.i + 1, current.j),
                             (current.i, current.j - 1), (current.i, current.j + 1)]
            for (ni, nj) in neighbors {
                guard ni >= 0, ni < columns, nj >= 0, nj < rows else { continue }
                let from = CGPoint(x: xs[current.i], y: ys[current.j])
                let to = CGPoint(x: xs[ni], y: ys[nj])
                if blocked(from, to, obstacles: obstacles) { continue }
                let newDir = ni == current.i ? 2 : 1
                let turn = current.dir != 0 && current.dir != newDir ? turnPenalty : 0
                let cross = crossingPenalty * CGFloat(crossings(from, to, used: used))
                let tentative = current.g + distance(from, to) + turn + cross
                let neighborKey = key(ni, nj, newDir)
                if let best = gScore[neighborKey], best <= tentative { continue }
                gScore[neighborKey] = tentative
                cameFrom[neighborKey] = currentKey
                let f = tentative + heuristic(ni, nj, goalI, goalJ, xs, ys)
                heap.push(.init(priority: f, order: counter, i: ni, j: nj, dir: newDir, g: tentative))
                counter += 1
            }
        }
        return nil
    }

    private static func reconstruct(
        cameFrom: [Int: Int],
        lastKey: Int,
        xs: [CGFloat],
        ys: [CGFloat],
        rows: Int
    ) -> [CGPoint] {
        var points: [CGPoint] = []
        var key: Int? = lastKey
        while let current = key {
            let cell = current / 3
            let i = cell / rows
            let j = cell % rows
            points.append(CGPoint(x: xs[i], y: ys[j]))
            key = cameFrom[current]
        }
        return points.reversed()
    }

    private static func heuristic(_ i: Int, _ j: Int, _ gi: Int, _ gj: Int, _ xs: [CGFloat], _ ys: [CGFloat]) -> CGFloat {
        abs(xs[i] - xs[gi]) + abs(ys[j] - ys[gj])
    }

    /// Number of already-routed segments the axis-aligned segment a→b crosses
    /// perpendicularly (interior intersections only). Parallel/collinear overlaps
    /// are ignored — only true crossings are penalized.
    private static func crossings(_ a: CGPoint, _ b: CGPoint, used: [(CGPoint, CGPoint)]) -> Int {
        let horizontal = abs(a.y - b.y) < 0.5
        var count = 0
        for (c, d) in used {
            let usedHorizontal = abs(c.y - d.y) < 0.5
            if horizontal == usedHorizontal { continue } // parallel — not a crossing
            if horizontal {
                let y = a.y
                let x0 = min(a.x, b.x), x1 = max(a.x, b.x)
                let vx = c.x
                let vy0 = min(c.y, d.y), vy1 = max(c.y, d.y)
                if vx > x0, vx < x1, y > vy0, y < vy1 { count += 1 }
            } else {
                let x = a.x
                let y0 = min(a.y, b.y), y1 = max(a.y, b.y)
                let hy = c.y
                let hx0 = min(c.x, d.x), hx1 = max(c.x, d.x)
                if hy > y0, hy < y1, x > hx0, x < hx1 { count += 1 }
            }
        }
        return count
    }

    /// True if the axis-aligned segment a→b passes through any card (inflated by
    /// just under `clearance`, so corridor lines exactly at ±clearance stay free).
    private static func blocked(_ a: CGPoint, _ b: CGPoint, obstacles: [CGRect]) -> Bool {
        let inset = clearance - 1
        let minX = min(a.x, b.x)
        let maxX = max(a.x, b.x)
        let minY = min(a.y, b.y)
        let maxY = max(a.y, b.y)
        for obstacle in obstacles {
            let r = obstacle.insetBy(dx: -inset, dy: -inset)
            if maxX > r.minX, minX < r.maxX, maxY > r.minY, minY < r.maxY {
                return true
            }
        }
        return false
    }

    // MARK: - Path cleanup

    private static func simplify(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var result: [CGPoint] = [points[0]]
        for index in 1 ..< points.count - 1 {
            guard let previous = result.last else { continue }
            let current = points[index]
            let next = points[index + 1]
            // Drop duplicates and collinear midpoints.
            if approx(previous, current) { continue }
            let collinearX = abs(previous.x - current.x) < 0.5 && abs(current.x - next.x) < 0.5
            let collinearY = abs(previous.y - current.y) < 0.5 && abs(current.y - next.y) < 0.5
            if collinearX || collinearY { continue }
            result.append(current)
        }
        if let last = points.last, !approx(result.last ?? last, last) {
            result.append(last)
        }
        return result
    }

    private static func approx(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5
    }

    private static func index(of value: CGFloat, in sorted: [CGFloat]) -> Int? {
        sorted.firstIndex { abs($0 - value) < 0.001 }
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        abs(a.x - b.x) + abs(a.y - b.y)
    }

    // MARK: - Min-heap

    private struct Element {
        let priority: CGFloat // f = g + heuristic, used for ordering
        let order: Int
        let i: Int
        let j: Int
        let dir: Int
        let g: CGFloat // running cost from start
    }

    private struct MinHeap {
        private var storage: [Element] = []

        var isEmpty: Bool { storage.isEmpty }

        mutating func push(_ element: Element) {
            storage.append(element)
            siftUp(storage.count - 1)
        }

        mutating func pop() -> HeapNode? {
            guard !storage.isEmpty else { return nil }
            storage.swapAt(0, storage.count - 1)
            let removed = storage.removeLast()
            if !storage.isEmpty { siftDown(0) }
            return HeapNode(element: removed)
        }

        private func lessThan(_ a: Element, _ b: Element) -> Bool {
            a.priority != b.priority ? a.priority < b.priority : a.order < b.order
        }

        private mutating func siftUp(_ start: Int) {
            var child = start
            while child > 0 {
                let parent = (child - 1) / 2
                if lessThan(storage[child], storage[parent]) {
                    storage.swapAt(child, parent)
                    child = parent
                } else {
                    break
                }
            }
        }

        private mutating func siftDown(_ start: Int) {
            var parent = start
            let count = storage.count
            while true {
                let left = parent * 2 + 1
                let right = parent * 2 + 2
                var candidate = parent
                if left < count, lessThan(storage[left], storage[candidate]) { candidate = left }
                if right < count, lessThan(storage[right], storage[candidate]) { candidate = right }
                if candidate == parent { break }
                storage.swapAt(parent, candidate)
                parent = candidate
            }
        }
    }

    /// Popped A* node with the running cost resolved from the heap element.
    private struct HeapNode {
        let i: Int
        let j: Int
        let dir: Int
        let g: CGFloat

        init(element: Element) {
            self.i = element.i
            self.j = element.j
            self.dir = element.dir
            self.g = element.g
        }
    }
}

import CoreGraphics
import Foundation

/// Picks a path for one arrow that avoids the shapes it does not connect, the labels already placed and the arrows
/// already drawn. Quick candidates come first: the straight line, one bend, or two bends through a gap or a free channel.
/// When every candidate still crosses a shape, an orthogonal search over the free space between shapes finds a path
/// that crosses none whenever one exists. The label goes on the free part of the path: Excalidraw draws a bound label at
/// the middle point of the path, so the router inserts the label position as that middle point when it has to move it.
enum ArrowRouter {
    struct Shape {
        let frame: CGRect
        let kind: String
    }

    struct Route {
        let points: [CGPoint]
        /// Where Excalidraw centres the arrow's label.
        let labelCenter: CGPoint
        /// Shapes the path still crosses; zero unless shapes enclose an end completely.
        let crossings: Int
    }

    /// Everything placed so far that a later arrow should stay clear of.
    struct Occupancy {
        var labels: [CGRect] = []
        var segments: [(CGPoint, CGPoint)] = []
    }

    /// Clearance kept between a searched path and the shapes around it.
    static let clearance: CGFloat = 24

    private struct Candidate {
        var points: [CGPoint]
        var cost: CGFloat
        var crossings: Int
        var label: CGPoint
        /// The segment the label sits on when it is not at Excalidraw's natural middle position.
        var labelSegment: Int?
    }

    static func route(from start: Shape, to end: Shape, obstacles: [CGRect], occupancy: Occupancy,
                      labelSize: CGSize, gap: CGFloat) -> Route {
        let a = CGPoint(x: start.frame.midX, y: start.frame.midY), b = CGPoint(x: end.frame.midX, y: end.frame.midY)
        let length = max(hypot(b.x - a.x, b.y - a.y), 1)
        let normal = CGPoint(x: -(b.y - a.y) / length, y: (b.x - a.x) / length)
        let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        var candidates: [[CGPoint]] = [[]]
        // Two bends through the gap between the ends: the usual orthogonal route between columns or rows.
        if end.frame.minX - start.frame.maxX > gap * 4 || start.frame.minX - end.frame.maxX > gap * 4 {
            let x = end.frame.minX > start.frame.maxX ? (start.frame.maxX + end.frame.minX) / 2 : (end.frame.maxX + start.frame.minX) / 2
            candidates.append([CGPoint(x: x, y: a.y), CGPoint(x: x, y: b.y)])
        }
        if end.frame.minY - start.frame.maxY > gap * 4 || start.frame.minY - end.frame.maxY > gap * 4 {
            let y = end.frame.minY > start.frame.maxY ? (start.frame.maxY + end.frame.minY) / 2 : (end.frame.maxY + start.frame.minY) / 2
            candidates.append([CGPoint(x: a.x, y: y), CGPoint(x: b.x, y: y)])
        }
        candidates += [[CGPoint(x: a.x, y: b.y)], [CGPoint(x: b.x, y: a.y)]]
        for step in 1...12 {
            let offset = CGFloat(step) * 48
            for sign: CGFloat in [1, -1] {
                candidates.append([CGPoint(x: middle.x + normal.x * offset * sign, y: middle.y + normal.y * offset * sign)])
            }
        }
        // Two bends through a free channel above, below, left or right of everything between the ends.
        let span = start.frame.union(end.frame)
        let around = obstacles.filter { $0.intersects(span.insetBy(dx: -40, dy: -40)) }.reduce(span) { $0.union($1) }
        for k in 0..<3 {
            let margin = 36 + CGFloat(k) * 36
            for y in [around.minY - margin, around.maxY + margin] { candidates.append([CGPoint(x: a.x, y: y), CGPoint(x: b.x, y: y)]) }
            for x in [around.minX - margin, around.maxX + margin] { candidates.append([CGPoint(x: x, y: a.y), CGPoint(x: x, y: b.y)]) }
        }
        var best: Candidate?
        for waypoints in candidates {
            let reach = start.frame.insetBy(dx: -gap, dy: -gap), target = end.frame.insetBy(dx: -gap, dy: -gap)
            if waypoints.contains(where: { reach.contains($0) || target.contains($0) }) { continue }
            let first = endpoint(start, toward: waypoints.first.map { CGRect(origin: $0, size: .zero) } ?? end.frame, gap: gap)
            let last = endpoint(end, toward: waypoints.last.map { CGRect(origin: $0, size: .zero) } ?? start.frame, gap: gap)
            if waypoints.isEmpty, hypot(last.x - first.x, last.y - first.y) < 4 { continue }
            let candidate = evaluate([first] + waypoints + [last], start: start, end: end, obstacles: obstacles,
                                     occupancy: occupancy, labelSize: labelSize, scale: length)
            if best == nil || candidate.cost < best!.cost { best = candidate }
            if waypoints.isEmpty, candidate.cost < 11 { break }   // a clear straight line is always preferred
        }
        if best?.crossings ?? 1 > 0,
           let points = searched(from: start, to: end, obstacles: obstacles, occupancy: occupancy, gap: gap) {
            let candidate = evaluate(points, start: start, end: end, obstacles: obstacles, occupancy: occupancy,
                                     labelSize: labelSize, scale: length)
            if best == nil || candidate.crossings < best!.crossings
                || (candidate.crossings == best!.crossings && candidate.cost < best!.cost) { best = candidate }
        }
        let chosen = best!
        return Route(points: placeLabel(chosen), labelCenter: chosen.label, crossings: chosen.crossings)
    }

    // MARK: Scoring

    private static func evaluate(_ points: [CGPoint], start: Shape, end: Shape, obstacles: [CGRect], occupancy: Occupancy,
                                 labelSize: CGSize, scale: CGFloat) -> Candidate {
        let segments = zip(points, points.dropFirst()).map { ($0, $1) }
        let crossings = obstacles.filter { box in segments.contains { intersects($0.0, $0.1, box.insetBy(dx: 2, dy: 2)) } }.count
        var cost = CGFloat(crossings) * 1000
        cost += CGFloat(occupancy.labels.filter { box in segments.contains { intersects($0.0, $0.1, box) } }.count) * 60
        cost += CGFloat(segments.reduce(0) { total, segment in total + occupancy.segments.filter { overlaps(segment, $0) }.count }) * 200
        cost += segments.reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) } / scale * 10 + CGFloat(points.count - 2) * 2
        let natural = middle(of: points)
        guard labelSize != .zero else { return Candidate(points: points, cost: cost, crossings: crossings, label: natural) }
        func labelCost(_ center: CGPoint) -> CGFloat {
            let box = CGRect(x: center.x - labelSize.width / 2, y: center.y - labelSize.height / 2, width: labelSize.width, height: labelSize.height)
            var cost = CGFloat(obstacles.filter { $0.intersects(box) }.count) * 400
            cost += CGFloat(occupancy.labels.filter { $0.intersects(box) }.count) * 300
            if start.frame.intersects(box) || end.frame.intersects(box) { cost += 300 }
            return cost
        }
        var label = (center: natural, segment: Int?.none, cost: labelCost(natural))
        if label.cost > 0 {
            for (k, segment) in segments.enumerated() {
                for fraction: CGFloat in [0.5, 0.35, 0.65, 0.2, 0.8] {
                    let center = CGPoint(x: segment.0.x + (segment.1.x - segment.0.x) * fraction,
                                         y: segment.0.y + (segment.1.y - segment.0.y) * fraction)
                    let moved = labelCost(center) + 4
                    if moved < label.cost { label = (center, k, moved) }
                }
            }
        }
        return Candidate(points: points, cost: cost + label.cost, crossings: crossings, label: label.center, labelSegment: label.segment)
    }

    /// Excalidraw's label position: the middle point, or the middle of the middle segment for an even point count.
    static func middle(of points: [CGPoint]) -> CGPoint {
        if points.count % 2 == 1 { return points[points.count / 2] }
        let left = points[points.count / 2 - 1], right = points[points.count / 2]
        return CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
    }

    /// Makes the chosen label position the path's middle point by inserting it and splitting segments on the shorter
    /// side; the added points lie on the path, so the drawn line does not change.
    private static func placeLabel(_ candidate: Candidate) -> [CGPoint] {
        guard let segment = candidate.labelSegment else { return candidate.points }
        var points = candidate.points
        points.insert(candidate.label, at: segment + 1)
        var index = segment + 1
        func split(_ range: Range<Int>) {
            let k = range.max { hypot(points[$0 + 1].x - points[$0].x, points[$0 + 1].y - points[$0].y)
                < hypot(points[$1 + 1].x - points[$1].x, points[$1 + 1].y - points[$1].y) }!
            points.insert(CGPoint(x: (points[k].x + points[k + 1].x) / 2, y: (points[k].y + points[k + 1].y) / 2), at: k + 1)
        }
        while index < points.count - 1 - index { split(0..<index); index += 1 }
        while points.count - 1 - index < index { split(index..<(points.count - 1)) }
        return points
    }

    // MARK: Orthogonal search

    /// A* over the grid formed by lines just outside every shape, so the path keeps `clearance` from shapes it does
    /// not connect. Bends and passing through earlier labels cost extra. Returns nil when the ends are enclosed.
    private static func searched(from start: Shape, to end: Shape, obstacles: [CGRect], occupancy: Occupancy, gap: CGFloat) -> [CGPoint]? {
        let m = clearance
        let all = obstacles + [start.frame, end.frame]
        let bounds = all.reduce(start.frame.union(end.frame)) { $0.union($1) }
        var xs: Set<CGFloat> = [start.frame.midX, end.frame.midX, bounds.minX - 3 * m, bounds.maxX + 3 * m]
        var ys: Set<CGFloat> = [start.frame.midY, end.frame.midY, bounds.minY - 3 * m, bounds.maxY + 3 * m]
        for r in all {
            xs.formUnion([r.minX - m, r.maxX + m])
            ys.formUnion([r.minY - m, r.maxY + m])
        }
        func withGapMiddles(_ values: Set<CGFloat>) -> [CGFloat] {
            let sorted = values.sorted()
            guard sorted.count < 140 else { return sorted }
            var result = sorted
            for (low, high) in zip(sorted, sorted.dropFirst()) where high - low > 4 * m { result.append((low + high) / 2) }
            return result.sorted()
        }
        let X = withGapMiddles(xs), Y = withGapMiddles(ys)
        let width = X.count, height = Y.count
        let solid = obstacles.map { $0.insetBy(dx: 1 - m, dy: 1 - m) }
        var blockedCache = [Int8](repeating: -1, count: width * height)
        func blocked(_ i: Int, _ j: Int) -> Bool {
            let key = j * width + i
            if blockedCache[key] < 0 {
                let p = CGPoint(x: X[i], y: Y[j])
                blockedCache[key] = solid.contains { $0.contains(p) } ? 1 : 0
            }
            return blockedCache[key] == 1
        }
        func free(_ p: CGPoint, _ q: CGPoint) -> Bool {
            !solid.contains { intersects(p, q, $0) }
        }
        // Axis-aligned earlier segments, bucketed by their line, so overlaps are cheap to find.
        var horizontal: [Int: [(CGFloat, CGFloat)]] = [:], vertical: [Int: [(CGFloat, CGFloat)]] = [:]
        for (p, q) in occupancy.segments {
            if abs(p.y - q.y) < 1 { horizontal[Int((p.y / 8).rounded()), default: []].append((min(p.x, q.x), max(p.x, q.x))) }
            if abs(p.x - q.x) < 1 { vertical[Int((p.x / 8).rounded()), default: []].append((min(p.y, q.y), max(p.y, q.y))) }
        }
        func penalty(_ p: CGPoint, _ q: CGPoint) -> CGFloat {
            var cost: CGFloat = 0
            if occupancy.labels.contains(where: { intersects(p, q, $0) }) { cost += 200 }
            let flat = abs(p.y - q.y) < 1
            let line = Int(((flat ? p.y : p.x) / 8).rounded())
            let low = flat ? min(p.x, q.x) : min(p.y, q.y), high = flat ? max(p.x, q.x) : max(p.y, q.y)
            let lines = flat ? horizontal : vertical
            for bucket in [line - 1, line, line + 1] {
                for (from, to) in lines[bucket] ?? [] where min(high, to) - max(low, from) > 8 { cost += 150 }
            }
            return cost
        }
        guard let si = X.firstIndex(of: start.frame.midX), let sj = Y.firstIndex(of: start.frame.midY),
              let ti = X.firstIndex(of: end.frame.midX), let tj = Y.firstIndex(of: end.frame.midY) else { return nil }
        let directions = [(1, 0), (-1, 0), (0, 1), (0, -1)]
        let states = width * height * 5
        var cost = [CGFloat](repeating: .infinity, count: states)
        var previous = [Int32](repeating: -1, count: states)
        var heap = Heap()
        let startState = (sj * width + si) * 5 + 4
        cost[startState] = 0
        heap.push(0, startState)
        func estimate(_ i: Int, _ j: Int) -> CGFloat { abs(X[i] - X[ti]) + abs(Y[j] - Y[tj]) }
        var reached: Int?
        while let (priority, state) = heap.pop() {
            let node = state / 5, direction = state % 5, i = node % width, j = node / width
            if priority > cost[state] + estimate(i, j) + 0.01 { continue }   // a stale entry
            if i == ti && j == tj { reached = state; break }
            for (d, step) in directions.enumerated() {
                let ni = i + step.0, nj = j + step.1
                guard ni >= 0, nj >= 0, ni < width, nj < height, !blocked(ni, nj) else { continue }
                let p = CGPoint(x: X[i], y: Y[j]), q = CGPoint(x: X[ni], y: Y[nj])
                guard free(p, q) else { continue }
                let next = (nj * width + ni) * 5 + d
                let bend: CGFloat = direction == 4 || direction == d ? 0 : 60
                let total = cost[state] + hypot(q.x - p.x, q.y - p.y) + bend + penalty(p, q)
                if total < cost[next] {
                    cost[next] = total
                    previous[next] = Int32(state)
                    heap.push(total + estimate(ni, nj), next)
                }
            }
        }
        guard var state = reached else { return nil }
        var nodes: [CGPoint] = []
        while state >= 0 {
            let node = state / 5
            nodes.insert(CGPoint(x: X[node % width], y: Y[node / width]), at: 0)
            state = Int(previous[state])
        }
        // Keep only the corners, then replace the centre ends with points on the outlines.
        var corners: [CGPoint] = []
        for p in nodes {
            if corners.count >= 2 {
                let a = corners[corners.count - 2], b = corners[corners.count - 1]
                if (abs(a.x - b.x) < 0.5 && abs(b.x - p.x) < 0.5) || (abs(a.y - b.y) < 0.5 && abs(b.y - p.y) < 0.5) { corners.removeLast() }
            }
            if corners.last != p { corners.append(p) }
        }
        let reach = start.frame.insetBy(dx: -gap, dy: -gap), target = end.frame.insetBy(dx: -gap, dy: -gap)
        var inner = Array(corners.dropFirst().dropLast())
        while let first = inner.first, reach.contains(first) { inner.removeFirst() }
        while let last = inner.last, target.contains(last) { inner.removeLast() }
        let from = endpoint(start, toward: inner.first.map { CGRect(origin: $0, size: .zero) } ?? end.frame, gap: gap)
        let to = endpoint(end, toward: inner.last.map { CGRect(origin: $0, size: .zero) } ?? start.frame, gap: gap)
        return [from] + inner + [to]
    }

    /// A binary min-heap of (priority, state).
    private struct Heap {
        private var items: [(CGFloat, Int)] = []
        mutating func push(_ priority: CGFloat, _ state: Int) {
            items.append((priority, state))
            var i = items.count - 1
            while i > 0, items[(i - 1) / 2].0 > items[i].0 { items.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
        }
        mutating func pop() -> (CGFloat, Int)? {
            guard !items.isEmpty else { return nil }
            items.swapAt(0, items.count - 1)
            let top = items.removeLast()
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var smallest = i
                if l < items.count, items[l].0 < items[smallest].0 { smallest = l }
                if r < items.count, items[r].0 < items[smallest].0 { smallest = r }
                if smallest == i { break }
                items.swapAt(i, smallest)
                i = smallest
            }
            return top
        }
    }

    // MARK: Geometry

    /// The point on `shape`'s outline facing `other`, pushed out by `gap`.
    static func endpoint(_ shape: Shape, toward other: CGRect, gap: CGFloat) -> CGPoint {
        let box = shape.frame
        let dx = other.midX - box.midX, dy = other.midY - box.midY
        let nx = abs(dx) / (box.width / 2), ny = abs(dy) / (box.height / 2)
        let scale: CGFloat
        switch shape.kind {
        case "ellipse": scale = hypot(nx, ny)
        case "diamond": scale = nx + ny
        default: scale = max(nx, ny)
        }
        guard scale > 0 else { return CGPoint(x: box.midX, y: box.midY) }
        let multiplier = 1 / scale + gap / hypot(dx, dy)
        return CGPoint(x: box.midX + dx * multiplier, y: box.midY + dy * multiplier)
    }

    /// Whether the segment from `p` to `q` touches the rectangle (Liang–Barsky clipping).
    static func intersects(_ p: CGPoint, _ q: CGPoint, _ rect: CGRect) -> Bool {
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return false }
        var t0: CGFloat = 0, t1: CGFloat = 1
        let dx = q.x - p.x, dy = q.y - p.y
        for (edge, distance) in [(-dx, p.x - rect.minX), (dx, rect.maxX - p.x), (-dy, p.y - rect.minY), (dy, rect.maxY - p.y)] {
            if edge == 0 {
                if distance < 0 { return false }
                continue
            }
            let t = distance / edge
            if edge < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
            if t0 > t1 { return false }
        }
        return true
    }

    /// Two segments that run along each other closely enough to read as one line.
    static func overlaps(_ s: (CGPoint, CGPoint), _ t: (CGPoint, CGPoint)) -> Bool {
        let u = CGPoint(x: s.1.x - s.0.x, y: s.1.y - s.0.y), v = CGPoint(x: t.1.x - t.0.x, y: t.1.y - t.0.y)
        let lu = hypot(u.x, u.y), lv = hypot(v.x, v.y)
        guard lu > 1, lv > 1, abs(u.x * v.y - u.y * v.x) / (lu * lv) < 0.08 else { return false }
        let distance = abs((t.0.x - s.0.x) * u.y - (t.0.y - s.0.y) * u.x) / lu
        guard distance < 14 else { return false }
        let project = { (p: CGPoint) in ((p.x - s.0.x) * u.x + (p.y - s.0.y) * u.y) / lu }
        let low = max(0, min(project(t.0), project(t.1))), high = min(lu, max(project(t.0), project(t.1)))
        return high - low > 24
    }
}

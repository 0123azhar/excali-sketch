import CoreGraphics
import Foundation

public struct DiagramBuilder: Decodable {
    public struct Node: Decodable {
        let id: String
        let label: String
        let shape: String?
        let x: Double?
        let y: Double?
        let color: String?
        /// Table placement: cells are sized to their largest node, so nodes placed by row and column never overlap.
        var row: Int? = nil
        var column: Int? = nil
        /// "cylinder" adds a cap that makes a rectangle read as a data store.
        var decoration: String? = nil
        /// "left" for code listings such as UML members.
        var textAlign: String? = nil
        /// "dashed" for elements drawn with a dashed outline, such as indirect neighbours.
        var strokeStyle: String? = nil
    }

    public struct Edge: Decodable {
        let from: String
        let to: String
        let label: String?
        let color: String?
        let style: String?
        var startArrowhead: String? = nil
        var endArrowhead: String? = nil
    }

    /// The node frames a build produced, keyed by node ID, in node order.
    struct Built {
        let elements: [[String: Any]]
        let frames: [(id: String, frame: CGRect)]
        /// Arrows that could not avoid every other shape.
        let crossings: [String]
    }

    public static let maximumLabelLength = 200
    public static let maximumEdgeLabelLength = 100
    /// Labels wrap at this many characters per line, so long labels grow a node's height rather than its width.
    public static let wrapColumn = 36
    /// Arrow labels wrap at this many characters per line so they need less room between nodes.
    public static let edgeWrapColumn = 30
    public static let arrowheads = ["arrow", "bar", "dot", "circle", "circle_outline", "triangle", "triangle_outline",
                                    "diamond", "diamond_outline", "none"]
    static let nodeFontSize: CGFloat = 20
    static let edgeFontSize: CGFloat = 16
    /// Approximate advance of one character of Excalifont, as a fraction of the font size.
    static let characterWidth: CGFloat = 0.6
    static let lineHeight: CGFloat = 1.25
    static let padding = CGSize(width: 40, height: 40)
    static let minimumSize = CGSize(width: 180, height: 80)
    static let spacing = CGSize(width: 80, height: 70)
    static let columns = 4
    static let arrowGap: CGFloat = 8
    static let capHeight: CGFloat = 12

    public let title: String
    let nodes: [Node]
    let edges: [Edge]?
    /// Move nodes whose given coordinates overlap instead of failing.
    var avoidOverlaps: Bool? = nil

    private struct Placement {
        let frame: CGRect
        let shape: String
        let id: String
        let elementIndex: Int
    }

    public func scene() throws -> Data {
        try Self.sceneData(try build().elements)
    }

    /// Lays the diagram out without saving: every node's frame and the warnings the saved scene would have.
    public func dryRun() throws -> [String: Any] {
        let built = try build()
        let nodes: [[String: Any]] = built.frames.map { item in
            ["id": item.id, "x": Int(item.frame.minX), "y": Int(item.frame.minY),
             "width": Int(item.frame.width), "height": Int(item.frame.height)]
        }
        return ["dryRun": true, "warnings": SceneLint.warnings(built.elements), "nodes": nodes]
    }

    static func sceneData(_ elements: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "type": "excalidraw", "version": 2, "source": "https://excalidraw.com",
            "elements": elements, "appState": ["viewBackgroundColor": "#ffffff"], "files": [:]
        ])
    }

    func elements(labelLimit: Int = Self.maximumLabelLength, layout: (([CGSize]) -> [CGPoint])? = nil,
                  nodeID: (String) -> String = { _ in UUID().uuidString }) throws -> [[String: Any]] {
        try build(labelLimit: labelLimit, layout: layout, nodeID: nodeID).elements
    }

    /// The size each node will have, in node order, before any placement.
    func sizes() -> [CGSize] {
        nodes.map { Self.size(of: Self.wrap($0.label), shape: $0.shape ?? "rectangle", decoration: $0.decoration) }
    }

    /// `reserved` areas, such as boundary captions, are kept free of arrow labels.
    func build(labelLimit: Int = Self.maximumLabelLength, layout: (([CGSize]) -> [CGPoint])? = nil, reserved: [CGRect] = [],
               nodeID: (String) -> String = { _ in UUID().uuidString }) throws -> Built {
        guard (1...80).contains(nodes.count), (edges?.count ?? 0) <= 150 else {
            throw DiagramError.invalid("Use 1 to 80 nodes and up to 150 arrows; this request has \(nodes.count) nodes and \(edges?.count ?? 0) arrows.")
        }
        let labels = try nodes.map { node -> [String] in
            try validate(node, labelLimit: labelLimit)
            return Self.wrap(node.label)
        }
        let sizes = self.sizes()
        let grid = layout?(sizes) ?? origins(sizes)

        var frames: [CGRect] = nodes.indices.map { index in
            CGRect(origin: CGPoint(x: nodes[index].x.map { CGFloat($0) } ?? grid[index].x,
                                   y: nodes[index].y.map { CGFloat($0) } ?? grid[index].y), size: sizes[index])
        }
        try resolveOverlaps(&frames)

        var placements: [String: Placement] = [:]
        var boxes: [[String: Any]] = []
        var arrows: [[String: Any]] = []

        for (index, node) in nodes.enumerated() {
            let frame = frames[index]
            let shape = node.shape ?? "rectangle"
            let elementID = nodeID(node.id)
            let cylinder = node.decoration == "cylinder"
            let box = cylinder ? CGRect(x: frame.minX, y: frame.minY + Self.capHeight, width: frame.width,
                                        height: frame.height - Self.capHeight) : frame
            placements[node.id] = Placement(frame: frame, shape: shape, id: elementID, elementIndex: boxes.count)
            var element = Self.base(shape, box, id: elementID)
            element["backgroundColor"] = node.color ?? "#e5dbff"
            if let stroke = node.strokeStyle { element["strokeStyle"] = stroke }
            if shape == "rectangle", !cylinder { element["roundness"] = ["type": 3] }
            let wrapped = labels[index].joined(separator: "\n")
            let textSize = Self.measure(labels[index], fontSize: Self.nodeFontSize)
            let left = node.textAlign == "left"
            let labelFrame = CGRect(x: left ? box.minX + Self.padding.width / 2 : box.midX - textSize.width / 2,
                                    y: box.midY - textSize.height / 2, width: textSize.width, height: textSize.height)
            var label = Self.text(wrapped, labelFrame, size: Self.nodeFontSize)
            if left { label["textAlign"] = "left" }
            label["containerId"] = elementID
            element["boundElements"] = [["id": label["id"]!, "type": "text"]]
            if cylinder {
                let group = UUID().uuidString
                element["groupIds"] = [group]
                label["groupIds"] = [group]
                var cap = Self.base("ellipse", CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: Self.capHeight * 2))
                cap["backgroundColor"] = node.color ?? "#e5dbff"
                cap["groupIds"] = [group]
                cap["customData"] = ["role": "decoration"]
                boxes.append(element)
                boxes.append(label)
                boxes.append(cap)
            } else {
                boxes.append(element)
                boxes.append(label)
            }
        }

        var occupancy = ArrowRouter.Occupancy(labels: reserved)
        var crossings: [String] = []
        for (index, edge) in (edges ?? []).enumerated() {
            guard edge.from != edge.to else {
                throw DiagramError.invalid("Arrow \(index) connects \"\(edge.from)\" to itself; connect two different nodes.")
            }
            guard let from = placements[edge.from], let to = placements[edge.to] else {
                let unknown = placements[edge.from] == nil ? edge.from : edge.to
                throw DiagramError.invalid("Arrow \(index) refers to \"\(unknown)\", which is not a node ID.")
            }
            let color = edge.color ?? "#202030"
            guard Self.isHexColor(color) else {
                throw DiagramError.invalid("Arrow \(index) color \"\(color)\" is not a six-digit hex color such as #e03131.")
            }
            let style = edge.style ?? "solid"
            guard ["solid", "dashed", "dotted"].contains(style) else {
                throw DiagramError.invalid("Arrow \(index) style \"\(style)\" must be solid, dashed, or dotted.")
            }
            for head in [edge.startArrowhead, edge.endArrowhead].compactMap({ $0 }) where !Self.arrowheads.contains(head) {
                throw DiagramError.invalid("Arrow \(index) arrowhead \"\(head)\" must be one of \(Self.arrowheads.joined(separator: ", ")).")
            }
            let caption = edge.label.flatMap { $0.isEmpty ? nil : $0 }
            if let caption, caption.count > Self.maximumEdgeLabelLength {
                throw DiagramError.invalid("Arrow \(index) label has \(caption.count) characters; the limit is \(Self.maximumEdgeLabelLength).")
            }
            let lines = caption.map { Self.wrap($0, column: Self.edgeWrapColumn) } ?? []
            let labelSize = caption == nil ? .zero : Self.measure(lines, fontSize: Self.edgeFontSize)
            let gap = Self.arrowGap
            guard from.frame.insetBy(dx: -gap, dy: -gap).intersects(to.frame.insetBy(dx: -gap, dy: -gap)) == false else {
                throw DiagramError.invalid("Nodes \"\(edge.from)\" \(Self.describe(from.frame)) and \"\(edge.to)\" \(Self.describe(to.frame)) are too close for an arrow. Leave at least \(Int(gap * 2) + 4) px between them.")
            }
            let obstacles = placements.values.filter { $0.id != from.id && $0.id != to.id }.map(\.frame)
            let route = ArrowRouter.route(from: .init(frame: from.frame, kind: from.shape), to: .init(frame: to.frame, kind: to.shape),
                                          obstacles: obstacles, occupancy: occupancy, labelSize: labelSize, gap: gap)
            if route.crossings > 0 { crossings.append("\(edge.from) → \(edge.to)") }
            let start = route.points[0]
            let xs = route.points.map(\.x), ys = route.points.map(\.y)
            let arrowID = UUID().uuidString
            var arrow = Self.base("arrow", CGRect(x: start.x, y: start.y, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!), id: arrowID)
            arrow["strokeColor"] = color
            arrow["strokeStyle"] = style
            arrow["points"] = route.points.map { [$0.x - start.x, $0.y - start.y] }
            arrow["startBinding"] = ["elementId": from.id, "focus": 0, "gap": gap]
            arrow["endBinding"] = ["elementId": to.id, "focus": 0, "gap": gap]
            arrow["lastCommittedPoint"] = NSNull()
            for placement in [from, to] {
                let index = placement.elementIndex
                var bindings = boxes[index]["boundElements"] as? [[String: String]] ?? []
                bindings.append(["id": arrowID, "type": "arrow"])
                boxes[index]["boundElements"] = bindings
            }
            arrow["startArrowhead"] = edge.startArrowhead.flatMap { $0 == "none" ? nil : $0 } ?? NSNull()
            arrow["endArrowhead"] = edge.endArrowhead.map { $0 == "none" ? NSNull() : $0 as Any } ?? "arrow"
            arrow["elbowed"] = false
            occupancy.segments += zip(route.points, route.points.dropFirst()).map { ($0, $1) }
            if let caption {
                let frame = CGRect(x: route.labelCenter.x - labelSize.width / 2, y: route.labelCenter.y - labelSize.height / 2,
                                   width: labelSize.width, height: labelSize.height)
                occupancy.labels.append(frame)
                var label = Self.text(lines.joined(separator: "\n"), frame, size: Self.edgeFontSize)
                label["originalText"] = caption
                label["containerId"] = arrowID
                arrow["boundElements"] = [["id": label["id"]!, "type": "text"]]
                arrows.append(arrow)
                arrows.append(label)
            } else {
                arrows.append(arrow)
            }
        }

        return Built(elements: arrows + boxes, frames: zip(nodes, frames).map { ($0.id, $1) }, crossings: crossings)
    }

    /// Default origins: a table for nodes with a row or column, an automatic grid for the rest below it.
    private func origins(_ sizes: [CGSize]) -> [CGPoint] {
        let placed = nodes.indices.filter { nodes[$0].row != nil || nodes[$0].column != nil }
        var result = Array(repeating: CGPoint.zero, count: nodes.count)
        var bottom: CGFloat = 0
        if !placed.isEmpty {
            let rows = (placed.map { nodes[$0].row ?? 0 }.max() ?? 0) + 1, cols = (placed.map { nodes[$0].column ?? 0 }.max() ?? 0) + 1
            var widths = [CGFloat](repeating: 0, count: cols), heights = [CGFloat](repeating: 0, count: rows)
            for i in placed {
                widths[nodes[i].column ?? 0] = max(widths[nodes[i].column ?? 0], sizes[i].width)
                heights[nodes[i].row ?? 0] = max(heights[nodes[i].row ?? 0], sizes[i].height)
            }
            let longest = CGFloat((edges ?? []).compactMap { $0.label.map { Self.wrap($0, column: Self.edgeWrapColumn).map(\.count).max() ?? 0 } }.max() ?? 0)
            let gapX = min(360, max(Self.spacing.width + 40, longest * Self.edgeFontSize * Self.characterWidth + 48))
            let gapY = max(Self.spacing.height + 30, (edges ?? []).isEmpty ? 0 : 3 * Self.edgeFontSize * Self.lineHeight + 40)
            for i in placed {
                let c = nodes[i].column ?? 0, r = nodes[i].row ?? 0
                let x = widths[..<c].reduce(0, +) + CGFloat(c) * gapX + (widths[c] - sizes[i].width) / 2
                let y = heights[..<r].reduce(0, +) + CGFloat(r) * gapY + (heights[r] - sizes[i].height) / 2
                result[i] = CGPoint(x: x, y: y)
            }
            bottom = heights.reduce(0, +) + CGFloat(rows) * gapY
        }
        let rest = nodes.indices.filter { !placed.contains($0) }
        for (k, point) in Self.gridOrigins(rest.map { sizes[$0] }).enumerated() {
            result[rest[k]] = CGPoint(x: point.x, y: point.y + bottom)
        }
        return result
    }

    /// Fails with every overlapping pair, or with `avoidOverlaps` moves later nodes right until they are clear.
    private func resolveOverlaps(_ frames: inout [CGRect]) throws {
        if avoidOverlaps == true {
            for i in frames.indices {
                var moved = true, attempts = 0
                while moved, attempts < 200 {
                    moved = false
                    attempts += 1
                    for j in 0..<i where frames[j].insetBy(dx: -Self.arrowGap * 2, dy: -Self.arrowGap * 2).intersects(frames[i]) {
                        frames[i].origin.x = frames[j].maxX + Self.spacing.width
                        moved = true
                    }
                }
            }
            return
        }
        var pairs: [String] = []
        for i in frames.indices {
            for j in 0..<i where frames[j].intersects(frames[i]) {
                pairs.append("\"\(nodes[j].id)\" \(Self.describe(frames[j])) and \"\(nodes[i].id)\" \(Self.describe(frames[i]))")
            }
        }
        guard !pairs.isEmpty else { return }
        let listed = pairs.prefix(12).joined(separator: "; ") + (pairs.count > 12 ? "; and \(pairs.count - 12) more" : "")
        throw DiagramError.invalid("Nodes \(listed) overlap. Nodes grow to fit their labels (an ellipse is about 1.4 times as wide as a rectangle with the same label), so move them, place them by row and column instead of x and y, or set avoidOverlaps to true. Use dryRun to see every node's size before saving.")
    }

    private func validate(_ node: Node, labelLimit: Int) throws {
        guard (1...64).contains(node.id.count) else {
            throw DiagramError.invalid("Node ID \"\(node.id.prefix(70))\" must have 1 to 64 characters.")
        }
        guard nodes.filter({ $0.id == node.id }).count == 1 else {
            throw DiagramError.invalid("Node ID \"\(node.id)\" is used more than once; give every node a unique ID.")
        }
        guard !node.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DiagramError.invalid("Node \"\(node.id)\" needs a label.")
        }
        guard node.label.count <= labelLimit else {
            throw DiagramError.invalid("Node \"\(node.id)\" label has \(node.label.count) characters; the limit is \(labelLimit).")
        }
        if let shape = node.shape, !["rectangle", "ellipse", "diamond"].contains(shape) {
            throw DiagramError.invalid("Node \"\(node.id)\" shape \"\(shape)\" must be rectangle, ellipse, or diamond.")
        }
        if let color = node.color, !Self.isHexColor(color) {
            throw DiagramError.invalid("Node \"\(node.id)\" color \"\(color)\" is not a six-digit hex color such as #e5dbff.")
        }
        for coordinate in [node.x, node.y].compactMap({ $0 }) where !coordinate.isFinite || abs(coordinate) > 100_000 {
            throw DiagramError.invalid("Node \"\(node.id)\" coordinates must stay within ±100,000.")
        }
    }

    /// Splits a label into lines of at most `wrapColumn` characters, keeping explicit line breaks and breaking at spaces.
    static func wrap(_ label: String, column wrapColumn: Int = Self.wrapColumn) -> [String] {
        label.components(separatedBy: "\n").flatMap { paragraph -> [String] in
            var lines: [String] = []
            var line = ""
            for word in paragraph.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
                var word = word
                while word.count > wrapColumn {
                    if !line.isEmpty { lines.append(line); line = "" }
                    lines.append(String(word.prefix(wrapColumn)))
                    word = String(word.dropFirst(wrapColumn))
                }
                if line.isEmpty { line = word } else if line.count + 1 + word.count <= wrapColumn { line += " " + word } else {
                    lines.append(line)
                    line = word
                }
            }
            lines.append(line)
            return lines
        }
    }

    static func measure(_ lines: [String], fontSize: CGFloat) -> CGSize {
        let longest = CGFloat(lines.map(\.count).max() ?? 0)
        return CGSize(width: ceil(longest * fontSize * characterWidth),
                      height: ceil(CGFloat(lines.count) * fontSize * lineHeight))
    }

    /// The node size that fits its label inside the shape: Excalidraw fits bound text in the inscribed rectangle
    /// of an ellipse (1/√2 of its width) and in half the width of a diamond.
    static func size(of lines: [String], shape: String, decoration: String? = nil) -> CGSize {
        let text = measure(lines, fontSize: nodeFontSize)
        let factor: CGFloat = shape == "ellipse" ? 2.squareRoot() : shape == "diamond" ? 2 : 1
        return CGSize(width: max(minimumSize.width, ceil(text.width * factor + padding.width)),
                      height: max(minimumSize.height, ceil(text.height * factor + padding.height))
                        + (decoration == "cylinder" ? capHeight : 0))
    }

    /// Grid origins for nodes without coordinates: each column is as wide as its widest node, each row as tall as its tallest.
    static func gridOrigins(_ sizes: [CGSize]) -> [CGPoint] {
        let rows = (sizes.count + columns - 1) / columns
        var widths = [CGFloat](repeating: 0, count: columns)
        var heights = [CGFloat](repeating: 0, count: rows)
        for (index, size) in sizes.enumerated() {
            widths[index % columns] = max(widths[index % columns], size.width)
            heights[index / columns] = max(heights[index / columns], size.height)
        }
        return sizes.indices.map { index in
            let column = index % columns, row = index / columns
            return CGPoint(x: widths[..<column].reduce(0, +) + CGFloat(column) * spacing.width,
                           y: heights[..<row].reduce(0, +) + CGFloat(row) * spacing.height)
        }
    }

    static func describe(_ frame: CGRect) -> String {
        "(x \(Int(frame.minX))…\(Int(frame.maxX)), y \(Int(frame.minY))…\(Int(frame.maxY)))"
    }

    static func isHexColor(_ value: String) -> Bool {
        value.range(of: "^#[a-fA-F0-9]{6}$", options: .regularExpression) != nil
    }

    static func base(_ type: String, _ box: CGRect, id: String = UUID().uuidString) -> [String: Any] {
        [
            "id": id, "type": type, "x": box.minX, "y": box.minY,
            "width": box.width, "height": box.height, "angle": 0,
            "strokeColor": "#202030", "backgroundColor": "transparent", "fillStyle": "solid",
            "strokeWidth": 2, "strokeStyle": "solid", "roughness": 1, "opacity": 100,
            "seed": Int.random(in: 1...Int(Int32.max)), "version": 1, "versionNonce": 0,
            "isDeleted": false, "groupIds": [], "frameId": NSNull(), "roundness": NSNull(),
            "boundElements": [], "updated": Int(Date().timeIntervalSince1970 * 1000),
            "link": NSNull(), "locked": false
        ]
    }

    static func text(_ label: String, _ frame: CGRect, size: CGFloat) -> [String: Any] {
        var element = Self.base("text", frame)
        element["fontSize"] = size
        element["fontFamily"] = 5
        element["text"] = label
        element["originalText"] = label
        element["textAlign"] = "center"
        element["verticalAlign"] = "middle"
        element["containerId"] = NSNull()
        element["autoResize"] = true
        element["lineHeight"] = Self.lineHeight
        return element
    }
}

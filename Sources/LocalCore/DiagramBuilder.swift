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
    }

    public struct Edge: Decodable {
        let from: String
        let to: String
        let label: String?
        let color: String?
        let style: String?
    }

    public static let maximumLabelLength = 200
    public static let maximumEdgeLabelLength = 100
    /// Labels wrap at this many characters per line, so long labels grow a node's height rather than its width.
    public static let wrapColumn = 36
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

    public let title: String
    let nodes: [Node]
    let edges: [Edge]?

    private struct Placement {
        let frame: CGRect
        let shape: String
        let id: String
        let elementIndex: Int
    }

    public func scene() throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "type": "excalidraw", "version": 2, "source": "https://excalidraw.com",
            "elements": try elements(), "appState": ["viewBackgroundColor": "#ffffff"], "files": [:]
        ])
    }

    func elements(labelLimit: Int = Self.maximumLabelLength, layout: (([CGSize]) -> [CGPoint])? = nil,
                  nodeID: (String) -> String = { _ in UUID().uuidString }) throws -> [[String: Any]] {
        guard (1...80).contains(nodes.count), (edges?.count ?? 0) <= 150 else {
            throw DiagramError.invalid("Use 1 to 80 nodes and up to 150 arrows; this request has \(nodes.count) nodes and \(edges?.count ?? 0) arrows.")
        }
        let labels = try nodes.map { node -> [String] in
            try validate(node, labelLimit: labelLimit)
            return Self.wrap(node.label)
        }
        let sizes = zip(nodes, labels).map { Self.size(of: $1, shape: $0.shape ?? "rectangle") }
        let grid = layout?(sizes) ?? Self.gridOrigins(sizes)

        var placements: [String: Placement] = [:]
        var order: [String] = []
        var boxes: [[String: Any]] = []
        var arrows: [[String: Any]] = []

        for (index, node) in nodes.enumerated() {
            let x = node.x.map { CGFloat($0) } ?? grid[index].x
            let y = node.y.map { CGFloat($0) } ?? grid[index].y
            let box = CGRect(origin: CGPoint(x: x, y: y), size: sizes[index])
            for other in order {
                if let placed = placements[other], placed.frame.intersects(box) {
                    throw DiagramError.invalid("Nodes \"\(other)\" \(Self.describe(placed.frame)) and \"\(node.id)\" \(Self.describe(box)) overlap. Nodes grow to fit their labels, so move one of them or omit both coordinates for an automatic grid.")
                }
            }
            let shape = node.shape ?? "rectangle"
            let elementID = nodeID(node.id)
            placements[node.id] = Placement(frame: box, shape: shape, id: elementID, elementIndex: boxes.count)
            order.append(node.id)
            var element = Self.base(shape, box, id: elementID)
            element["backgroundColor"] = node.color ?? "#e5dbff"
            if shape == "rectangle" { element["roundness"] = ["type": 3] }
            let wrapped = labels[index].joined(separator: "\n")
            let textSize = Self.measure(labels[index], fontSize: Self.nodeFontSize)
            let labelFrame = CGRect(x: box.midX - textSize.width / 2, y: box.midY - textSize.height / 2,
                                    width: textSize.width, height: textSize.height)
            var label = Self.text(wrapped, labelFrame, size: Self.nodeFontSize)
            label["containerId"] = elementID
            element["boundElements"] = [["id": label["id"]!, "type": "text"]]
            boxes.append(element)
            boxes.append(label)
        }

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
            let gap = Self.arrowGap
            let start = endpoint(from, toward: to.frame, gap: gap)
            let end = endpoint(to, toward: from.frame, gap: gap)
            let direction = (end.x - start.x) * (to.frame.midX - from.frame.midX)
                + (end.y - start.y) * (to.frame.midY - from.frame.midY)
            guard direction > 2 else {
                throw DiagramError.invalid("Nodes \"\(edge.from)\" \(Self.describe(from.frame)) and \"\(edge.to)\" \(Self.describe(to.frame)) are too close for an arrow. Leave at least \(Int(gap * 2) + 4) px between them.")
            }
            let arrowID = UUID().uuidString
            var arrow = Self.base("arrow", CGRect(x: start.x, y: start.y,
                                             width: abs(end.x - start.x), height: abs(end.y - start.y)), id: arrowID)
            arrow["strokeColor"] = color
            arrow["strokeStyle"] = style
            arrow["points"] = [[0, 0], [end.x - start.x, end.y - start.y]]
            arrow["startBinding"] = ["elementId": from.id, "focus": 0, "gap": gap]
            arrow["endBinding"] = ["elementId": to.id, "focus": 0, "gap": gap]
            arrow["lastCommittedPoint"] = NSNull()
            for placement in [from, to] {
                let index = placement.elementIndex
                var bindings = boxes[index]["boundElements"] as? [[String: String]] ?? []
                bindings.append(["id": arrowID, "type": "arrow"])
                boxes[index]["boundElements"] = bindings
            }
            arrow["startArrowhead"] = NSNull()
            arrow["endArrowhead"] = "arrow"
            arrow["elbowed"] = false
            if let caption = edge.label, !caption.isEmpty {
                guard caption.count <= Self.maximumEdgeLabelLength else {
                    throw DiagramError.invalid("Arrow \(index) label has \(caption.count) characters; the limit is \(Self.maximumEdgeLabelLength).")
                }
                let size = Self.measure([caption], fontSize: Self.edgeFontSize)
                let frame = CGRect(x: (start.x + end.x - size.width) / 2, y: (start.y + end.y - size.height) / 2,
                                   width: size.width, height: size.height)
                var label = Self.text(caption, frame, size: Self.edgeFontSize)
                label["containerId"] = arrowID
                arrow["boundElements"] = [["id": label["id"]!, "type": "text"]]
                arrows.append(arrow)
                arrows.append(label)
            } else {
                arrows.append(arrow)
            }
        }

        return arrows + boxes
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
    static func wrap(_ label: String) -> [String] {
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
    static func size(of lines: [String], shape: String) -> CGSize {
        let text = measure(lines, fontSize: nodeFontSize)
        let factor: CGFloat = shape == "ellipse" ? 2.squareRoot() : shape == "diamond" ? 2 : 1
        return CGSize(width: max(minimumSize.width, ceil(text.width * factor + padding.width)),
                      height: max(minimumSize.height, ceil(text.height * factor + padding.height)))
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

    private static func describe(_ frame: CGRect) -> String {
        "(x \(Int(frame.minX))…\(Int(frame.maxX)), y \(Int(frame.minY))…\(Int(frame.maxY)))"
    }

    private static func isHexColor(_ value: String) -> Bool {
        value.range(of: "^#[a-fA-F0-9]{6}$", options: .regularExpression) != nil
    }

    private func endpoint(_ placement: Placement, toward other: CGRect, gap: CGFloat) -> CGPoint {
        let box = placement.frame
        let dx = other.midX - box.midX
        let dy = other.midY - box.midY
        let nx = abs(dx) / (box.width / 2)
        let ny = abs(dy) / (box.height / 2)
        let scale: CGFloat
        switch placement.shape {
        case "ellipse": scale = hypot(nx, ny)
        case "diamond": scale = nx + ny
        default: scale = max(nx, ny)
        }
        guard scale > 0 else { return CGPoint(x: box.midX, y: box.midY) }
        let distance = hypot(dx, dy)
        let multiplier = 1 / scale + gap / distance
        return CGPoint(x: box.midX + dx * multiplier, y: box.midY + dy * multiplier)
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

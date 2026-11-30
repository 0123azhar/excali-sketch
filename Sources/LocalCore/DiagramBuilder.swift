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
    }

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
        guard (1...80).contains(nodes.count), (edges?.count ?? 0) <= 150 else {
            throw DiagramError.invalid("Use 1 to 80 nodes and up to 150 arrows.")
        }
        var placements: [String: Placement] = [:]
        var boxes: [[String: Any]] = []
        var arrows: [[String: Any]] = []

        for (index, node) in nodes.enumerated() {
            guard (1...64).contains(node.id.count), (1...100).contains(node.label.count),
                  placements[node.id] == nil else {
                throw DiagramError.invalid("Give every node a unique ID and a short label.")
            }
            let shape = node.shape ?? "rectangle"
            guard ["rectangle", "ellipse", "diamond"].contains(shape) else {
                throw DiagramError.invalid("Use rectangle, ellipse, or diamond for node shapes.")
            }
            let color = node.color ?? "#e5dbff"
            guard color.range(of: "^#[a-fA-F0-9]{6}$", options: .regularExpression) != nil else {
                throw DiagramError.invalid("Use a six-digit hex color such as #e5dbff.")
            }
            let x = CGFloat(node.x ?? Double(index % 4) * 340)
            let y = CGFloat(node.y ?? Double(index / 4) * 200)
            guard abs(x) <= 100_000, abs(y) <= 100_000 else {
                throw DiagramError.invalid("Keep node coordinates within ±100,000.")
            }
            let box = CGRect(x: x, y: y, width: 260, height: 130)
            let elementID = UUID().uuidString
            placements[node.id] = Placement(frame: box, shape: shape, id: elementID, elementIndex: boxes.count)
            var element = base(shape, box, id: elementID)
            element["backgroundColor"] = color
            if shape == "rectangle" { element["roundness"] = ["type": 3] }
            let labelFrame = CGRect(x: box.midX - 80, y: box.midY - 12, width: 160, height: 24)
            var label = text(node.label, labelFrame)
            label["containerId"] = element["id"]
            element["boundElements"] = [["id": label["id"]!, "type": "text"]]
            boxes.append(element)
            boxes.append(label)
        }

        for edge in edges ?? [] {
            guard edge.from != edge.to, let from = placements[edge.from], let to = placements[edge.to] else {
                throw DiagramError.invalid("Arrows must connect two different node IDs.")
            }
            let gap: CGFloat = 8
            let start = endpoint(from, toward: to.frame, gap: gap)
            let end = endpoint(to, toward: from.frame, gap: gap)
            let direction = (end.x - start.x) * (to.frame.midX - from.frame.midX)
                + (end.y - start.y) * (to.frame.midY - from.frame.midY)
            guard direction > 2 else {
                throw DiagramError.invalid("Leave more space between connected nodes.")
            }
            let arrowID = UUID().uuidString
            var arrow = base("arrow", CGRect(x: start.x, y: start.y,
                                             width: abs(end.x - start.x), height: abs(end.y - start.y)), id: arrowID)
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
                guard caption.count <= 100 else { throw DiagramError.invalid("Use shorter arrow labels.") }
                let x = (start.x + end.x) / 2 - 50
                let y = (start.y + end.y) / 2 - 10
                let frame = CGRect(x: x, y: y, width: 100, height: 20)
                var label = text(caption, frame, size: 16)
                label["containerId"] = arrow["id"]
                arrow["boundElements"] = [["id": label["id"]!, "type": "text"]]
                arrows.append(arrow)
                arrows.append(label)
            } else {
                arrows.append(arrow)
            }
        }

        return try JSONSerialization.data(withJSONObject: [
            "type": "excalidraw", "version": 2, "source": "https://excalidraw.com",
            "elements": arrows + boxes, "appState": ["viewBackgroundColor": "#ffffff"], "files": [:]
        ])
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

    private func base(_ type: String, _ box: CGRect, id: String = UUID().uuidString) -> [String: Any] {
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

    private func text(_ label: String, _ frame: CGRect, size: Int = 20) -> [String: Any] {
        var element = base("text", frame)
        element["fontSize"] = size
        element["fontFamily"] = 5
        element["text"] = label
        element["originalText"] = label
        element["textAlign"] = "center"
        element["verticalAlign"] = "middle"
        element["containerId"] = NSNull()
        element["autoResize"] = true
        element["lineHeight"] = 1.25
        return element
    }
}

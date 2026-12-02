import CoreGraphics
import Foundation

/// Structural problems the Excalidraw editor loads without complaint but draws wrongly: duplicate IDs, references to
/// elements that do not exist, bound arrows whose ends no longer reach the element they are bound to, and labels too big
/// for their shape. It also reports layout problems a reader would notice: arrows that run through shapes they do not
/// connect, arrow labels that overlap other labels or shapes, and shapes that partly overlap.
public enum SceneLint {
    public static let defaultLimit = 20
    /// How far, in scene units, a bound arrow end may sit from its element before it counts as detached.
    static let detachedDistance: CGFloat = 40

    public static func warnings(in scene: Data, limit: Int = defaultLimit) -> [String] {
        guard let root = (try? JSONSerialization.jsonObject(with: scene)) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else { return [] }
        return warnings(elements, limit: limit)
    }

    public static func warnings(_ all: [[String: Any]], limit: Int = defaultLimit) -> [String] {
        var found: [String] = []
        var seen: Set<String> = []
        var duplicates: [String] = []
        for (index, element) in all.enumerated() {
            guard let id = element["id"] as? String, !id.isEmpty else {
                found.append("Element \(index) has no id.")
                continue
            }
            if !seen.insert(id).inserted, !duplicates.contains(id) { duplicates.append(id) }
        }
        found += duplicates.map { "ID \"\($0)\" is used by more than one element." }

        let live = all.filter { ($0["isDeleted"] as? Bool) != true }
        let byID = Dictionary(live.compactMap { e in (e["id"] as? String).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
        for element in live {
            let id = element["id"] as? String ?? "?"
            let kind = (element["type"] as? String).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Element"
            for bound in element["boundElements"] as? [[String: Any]] ?? [] {
                if let target = bound["id"] as? String, byID[target] == nil {
                    found.append("\(kind) \"\(id)\" lists bound element \"\(target)\", which does not exist.")
                }
            }
            if let container = element["containerId"] as? String {
                if let box = byID[container] {
                    if let overflow = overflow(of: element, in: box) { found.append("Text \"\(id)\" \(overflow)") }
                } else {
                    found.append("Text \"\(id)\" belongs to container \"\(container)\", which does not exist.")
                }
            }
            if let frame = element["frameId"] as? String, byID[frame] == nil {
                found.append("\(kind) \"\(id)\" is in frame \"\(frame)\", which does not exist.")
            }
            guard element["type"] as? String == "arrow" else { continue }
            let points = SceneRenderer.points(of: element)
            let x = SceneRenderer.number(element["x"]) ?? 0, y = SceneRenderer.number(element["y"]) ?? 0
            for (key, end) in [("startBinding", "starts"), ("endBinding", "ends")] {
                guard let binding = element[key] as? [String: Any], let target = binding["elementId"] as? String else { continue }
                guard let other = byID[target] else {
                    found.append("Arrow \"\(id)\" is bound to \"\(target)\", which does not exist.")
                    continue
                }
                // With two elements sharing the ID, the distance would be measured to whichever one comes first: a
                // misleading number. Name the real cause instead.
                guard !duplicates.contains(target) else {
                    found.append("Arrow \"\(id)\" is bound to \"\(target)\", an ID more than one element uses; give each element its own ID.")
                    continue
                }
                guard let point = end == "starts" ? points.first : points.last,
                      let frame = SceneRenderer.bounds(of: other) else { continue }
                let tip = CGPoint(x: x + point.x, y: y + point.y)
                let dx = max(frame.minX - tip.x, 0, tip.x - frame.maxX), dy = max(frame.minY - tip.y, 0, tip.y - frame.maxY)
                let distance = (dx * dx + dy * dy).squareRoot()
                if distance > detachedDistance {
                    found.append("Arrow \"\(id)\" \(end) \(Int(distance.rounded())) units from its bound element \"\(target)\"; "
                                 + "move the arrow end to the element's edge.")
                }
            }
        }
        found += layoutWarnings(live, byID: byID)
        guard found.count > limit else { return found }
        return Array(found.prefix(limit)) + ["… and \(found.count - limit) more."]
    }

    static func layoutWarnings(_ live: [[String: Any]], byID: [String: [String: Any]]) -> [String] {
        let shapeTypes: Set<String> = ["rectangle", "ellipse", "diamond"]
        let shapes = live.compactMap { e -> (id: String, frame: CGRect, groups: Set<String>)? in
            guard shapeTypes.contains(e["type"] as? String ?? ""), let id = e["id"] as? String,
                  let frame = SceneRenderer.bounds(of: e), frame.width > 0, frame.height > 0 else { return nil }
            return (id, frame, Set(e["groupIds"] as? [String] ?? []))
        }
        // A shape that holds another shape is a boundary, such as a deployment node or a legend; arrows may cross it.
        let leaves = shapes.filter { outer in !shapes.contains { $0.id != outer.id && outer.frame.contains($0.frame) } }
        var names: [String: String] = [:]
        for e in live where e["type"] as? String == "text" {
            if let container = e["containerId"] as? String, let text = e["text"] as? String {
                names[container] = String((text.components(separatedBy: "\n").first ?? text).prefix(48))
            }
        }
        for shape in shapes where names[shape.id] == nil {
            if let sibling = shapes.first(where: { $0.id != shape.id && !$0.groups.isDisjoint(with: shape.groups) && names[$0.id] != nil }) {
                names[shape.id] = names[sibling.id]
            }
        }
        // A C4 arrow is named by the relationship it draws rather than by the first line of its caption.
        for e in live where e["type"] as? String == "arrow" {
            if let id = e["id"] as? String, let relationship = (e["customData"] as? [String: Any])?["c4Relationship"] as? String {
                names[id] = "relationship " + relationship
            }
        }
        func name(_ id: String) -> String { "\"\(names[id] ?? id)\"" }
        /// " in frame …" for an element inside a named frame, so a warning can be traced in a scene with many views.
        func place(_ id: String) -> String {
            guard let frame = byID[id]?["frameId"] as? String, let title = byID[frame]?["name"] as? String else { return "" }
            return " in frame \"\(title)\""
        }
        func related(_ a: Set<String>, _ b: Set<String>) -> Bool { !a.isDisjoint(with: b) }
        var found: [String] = []
        var labels: [(id: String, arrow: String, frame: CGRect)] = []
        for e in live where e["type"] as? String == "text" {
            guard let container = e["containerId"] as? String, let owner = byID[container], owner["type"] as? String == "arrow",
                  let frame = SceneRenderer.bounds(of: e), frame.width > 0 else { continue }
            labels.append((e["id"] as? String ?? "?", container, frame))
        }
        for arrow in live where arrow["type"] as? String == "arrow" {
            let id = arrow["id"] as? String ?? "?"
            let ends = [arrow["startBinding"], arrow["endBinding"]].compactMap { ($0 as? [String: Any])?["elementId"] as? String }
            guard ends.count == 2 else { continue }
            let endGroups = ends.reduce(into: Set<String>()) { all, end in all.formUnion(shapes.first { $0.id == end }?.groups ?? []) }
            let x = SceneRenderer.number(arrow["x"]) ?? 0, y = SceneRenderer.number(arrow["y"]) ?? 0
            let points = SceneRenderer.points(of: arrow).map { CGPoint(x: x + $0.x, y: y + $0.y) }
            let segments = zip(points, points.dropFirst()).map { ($0, $1) }
            for shape in leaves where !ends.contains(shape.id) && !related(shape.groups, endGroups) {
                guard segments.contains(where: { ArrowRouter.intersects($0.0, $0.1, shape.frame.insetBy(dx: 4, dy: 4)) }) else { continue }
                found.append("Arrow \(names[id].map { "\"\($0)\"" } ?? "\"\(id)\"") from \(name(ends[0])) to \(name(ends[1])) passes through \(name(shape.id))\(place(id)); "
                             + "move that shape or bend the arrow around it.")
            }
        }
        for (i, label) in labels.enumerated() {
            for other in labels[..<i] where other.frame.intersects(label.frame) {
                found.append("Arrow labels \(name(other.arrow)) and \(name(label.arrow)) overlap\(place(label.arrow)); move a node or bend one arrow.")
            }
            let ends = [byID[label.arrow]?["startBinding"], byID[label.arrow]?["endBinding"]]
                .compactMap { ($0 as? [String: Any])?["elementId"] as? String }
            for shape in leaves where shape.frame.insetBy(dx: 2, dy: 2).intersects(label.frame) {
                found.append("Arrow label \(name(label.arrow)) overlaps \(ends.contains(shape.id) ? "its own end " : "")shape \(name(shape.id))\(place(label.arrow)); "
                             + "leave more room between the nodes.")
            }
        }
        // Free text such as titles and boundary captions.
        let captions = live.filter { $0["type"] as? String == "text" && $0["containerId"] as? String == nil }
        for label in labels {
            for text in captions {
                guard let frame = SceneRenderer.bounds(of: text), frame.intersects(label.frame) else { continue }
                let words = String(((text["text"] as? String) ?? "").components(separatedBy: "\n").first?.prefix(48) ?? "")
                found.append("Arrow label \(name(label.arrow)) overlaps the text \"\(words)\"\(place(label.arrow)); move the text or a node.")
            }
        }
        for (i, shape) in leaves.enumerated() {
            for other in leaves[..<i] where !related(shape.groups, other.groups) && other.frame.insetBy(dx: 1, dy: 1).intersects(shape.frame) {
                found.append("Shapes \(name(other.id)) and \(name(shape.id)) overlap\(place(shape.id)); move one of them.")
            }
        }
        return found
    }

    /// Why a bound label spills out of its shape, or nil when it fits. Arrow labels have no box to fit and are skipped.
    /// Excalidraw does not grow a shape when a saved scene's label is too big, so the label is drawn across its edge.
    static func overflow(of text: [String: Any], in container: [String: Any]) -> String? {
        guard text["type"] as? String == "text", !SceneRenderer.isLinear(container),
              let box = SceneRenderer.bounds(of: container), box.width > 0, box.height > 0 else { return nil }
        let needed = SceneRenderer.textSize(text)
        let padding: CGFloat = 10                   // Excalidraw keeps 5 units of padding on each side of a bound label
        guard needed.width > box.width - padding + 1 || needed.height > box.height - padding + 1 else { return nil }
        let containerID = container["id"] as? String ?? "?"
        return "needs at least \(Int(needed.width.rounded(.up)) + Int(padding))×\(Int(needed.height.rounded(.up)) + Int(padding)) "
            + "but its container \"\(containerID)\" is \(Int(box.width.rounded()))×\(Int(box.height.rounded())); "
            + "enlarge the container or shorten the label."
    }
}

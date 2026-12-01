import CoreGraphics
import Foundation

/// Structural problems the Excalidraw editor loads without complaint but draws wrongly: duplicate IDs, references to
/// elements that do not exist, bound arrows whose ends no longer reach the element they are bound to, and labels too big
/// for their shape.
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
        guard found.count > limit else { return found }
        return Array(found.prefix(limit)) + ["… and \(found.count - limit) more."]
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

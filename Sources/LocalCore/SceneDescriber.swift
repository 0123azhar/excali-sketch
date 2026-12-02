import CoreGraphics
import Foundation

/// A compact, structured account of a scene for agents: frames, labelled shapes, free text and arrows with the labels of
/// the shapes they connect. It avoids sending raw Excalidraw JSON when only the content matters.
public enum SceneDescriber {
    public static func describe(_ scene: Data, frameID: String? = nil) throws -> [String: Any] {
        guard let root = (try? JSONSerialization.jsonObject(with: scene)) as? [String: Any],
              let all = root["elements"] as? [[String: Any]] else { throw DiagramError.invalid("The scene has no elements array.") }
        let live = all.filter { ($0["isDeleted"] as? Bool) != true }
        if let frameID, !live.contains(where: { $0["id"] as? String == frameID && ["frame", "magicframe"].contains($0["type"] as? String ?? "") }) {
            throw DiagramError.invalid("No frame has the ID \(frameID). Call describe_diagram without frameId to list the frames.")
        }
        let byID = Dictionary(live.compactMap { e in (e["id"] as? String).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
        var labels: [String: String] = [:]
        for e in live where e["type"] as? String == "text" {
            if let container = e["containerId"] as? String, let text = e["text"] as? String {
                labels[container] = (e["originalText"] as? String ?? text)
            }
        }
        func rect(_ e: [String: Any]) -> [String: Int] {
            guard let r = SceneRenderer.bounds(of: e) else { return [:] }
            return ["x": Int(r.minX.rounded()), "y": Int(r.minY.rounded()), "width": Int(r.width.rounded()), "height": Int(r.height.rounded())]
        }
        let inScope = live.filter { e in frameID == nil || e["frameId"] as? String == frameID || e["id"] as? String == frameID }
        var frames: [[String: Any]] = [], shapes: [[String: Any]] = [], texts: [[String: Any]] = [], arrows: [[String: Any]] = []
        var other: [String: Int] = [:]
        for e in inScope {
            let id = e["id"] as? String ?? "?", type = e["type"] as? String ?? "?"
            var item: [String: Any] = ["id": id]
            if let frame = e["frameId"] as? String { item["frame"] = frame }
            if let link = e["link"] as? String { item["link"] = link }
            if let data = e["customData"] as? [String: Any] {
                var copy = data
                if copy["c4Model"] != nil { copy["c4Model"] = "stored: read it with get_c4_model" }
                item["customData"] = copy
            }
            switch type {
            case "frame", "magicframe":
                item["name"] = e["name"] as? String ?? ""
                item["bounds"] = rect(e)
                frames.append(item)
            case "rectangle", "ellipse", "diamond", "image", "embeddable", "iframe":
                item["type"] = type
                if let label = labels[id] { item["label"] = label }
                item["bounds"] = rect(e)
                if let fill = e["backgroundColor"] as? String, fill != "transparent" { item["fill"] = fill }
                if let style = e["strokeStyle"] as? String, style != "solid" { item["stroke"] = style }
                if let groups = e["groupIds"] as? [String], !groups.isEmpty { item["groups"] = groups }
                shapes.append(item)
            case "text":
                guard e["containerId"] as? String == nil else { continue }
                item["text"] = e["text"] as? String ?? ""
                let r = rect(e)
                item["at"] = [r["x"] ?? 0, r["y"] ?? 0]
                texts.append(item)
            case "arrow", "line":
                item["type"] = type
                for (key, name) in [("startBinding", "from"), ("endBinding", "to")] {
                    if let target = (e[key] as? [String: Any])?["elementId"] as? String {
                        item[name] = target
                        if let label = labels[target] { item[name + "Label"] = label.components(separatedBy: "\n").first ?? label }
                        if byID[target] == nil { item[name + "Missing"] = true }
                    }
                }
                if let label = labels[id] { item["label"] = label }
                if let style = e["strokeStyle"] as? String, style != "solid" { item["stroke"] = style }
                if let color = e["strokeColor"] as? String, color != "#202030", color != "#1e1e1e" { item["color"] = color }
                for key in ["startArrowhead", "endArrowhead"] { if let head = e[key] as? String, !(key == "endArrowhead" && head == "arrow") { item[key] = head } }
                item["points"] = SceneRenderer.points(of: e).count
                arrows.append(item)
            default:
                other[type, default: 0] += 1
            }
        }
        var result: [String: Any] = ["elementCount": inScope.count, "frames": frames, "shapes": shapes, "texts": texts, "arrows": arrows]
        if !other.isEmpty { result["otherElements"] = other }
        result["hasC4Model"] = live.contains { ($0["customData"] as? [String: Any])?["c4Model"] != nil }
        return result
    }
}

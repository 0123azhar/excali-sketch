import CoreGraphics
import Foundation

/// One software system and its surroundings. Relationships are authored at the level where they are true.
public struct C4Model: Decodable {
    enum Kind: String, Decodable {
        case person, system, container, component, code

        var parentKind: Kind? {
            switch self {
            case .person, .system: nil
            case .container: .system
            case .component: .container
            case .code: .component
            }
        }

        var depth: Int {
            switch self {
            case .person, .system: 0
            case .container: 1
            case .component: 2
            case .code: 3
            }
        }

        var label: String { self == .system ? "Software system" : rawValue.capitalized }
    }

    struct Entity: Decodable {
        let id: String
        let kind: Kind
        let name: String
        let description: String
        let technology: String?
        let parent: String?
    }

    struct Relationship: Decodable {
        let from: String
        let to: String
        let label: String
        let technology: String?
    }

    public let title: String
    let system: String
    let elements: [Entity]
    let relationships: [Relationship]?

    public struct View {
        public let level: String
        public let scope: String
        public let frameID: String
        public let name: String
    }

    public func build(editorURL: URL) throws -> (scene: Data, views: [View]) {
        let catalog = try validatedCatalog()
        let focus = catalog[system]!
        let children = Dictionary(grouping: elements, by: \.parent)
        var views: [View] = []
        func add(_ level: String, _ scope: Entity, _ caption: String) {
            views.append(View(level: level, scope: scope.id, frameID: "c4:\(level):\(scope.id)", name: "\(caption) · \(scope.name)"))
        }
        add("context", focus, "1 · System context")
        if let containers = children[system] {
            add("container", focus, "2 · Containers")
            for container in containers {
                guard let components = children[container.id] else { continue }
                add("component", container, "3 · Components")
                for component in components where children[component.id] != nil {
                    add("code", component, "4 · Code")
                }
            }
        }
        let details = Dictionary(uniqueKeysWithValues: views.dropFirst().map { ($0.scope, $0.frameID) })
        let edges = relationships ?? []
        var drawn = Set<Int>()
        var sceneElements: [[String: Any]] = []
        var y: CGFloat = 0
        for view in views {
            let context = view.level == "context"
            let members = context ? [focus] : children[view.scope]!
            let owned = Set(members.map(\.id))
            var visible = owned
            var arrows: [DiagramBuilder.Edge] = []
            for (index, edge) in edges.enumerated() {
                guard owned.contains(edge.from) || owned.contains(edge.to) else { continue }
                let neighbor = owned.contains(edge.from) ? edge.to : edge.from
                // Include peers and external dependencies, but never show the scope as its own neighbor.
                guard neighbor != view.scope || context,
                      catalog[neighbor]!.kind.depth <= members[0].kind.depth,
                      !isAncestor(neighbor, of: view.scope, catalog: catalog) else { continue }
                visible.insert(neighbor)
                drawn.insert(index)
                let caption = [edge.label, edge.technology].compactMap { $0 }.joined(separator: " · ")
                arrows.append(.init(from: edge.from, to: edge.to, label: caption, color: nil, style: nil))
            }
            let neighbors = elements.filter { visible.contains($0.id) && !owned.contains($0.id) }
            let nodes: [DiagramBuilder.Node] = (members + neighbors).map { entity in
                let outside = !context && !owned.contains(entity.id)
                let type = (outside ? "Outside scope · " : "") + entity.kind.label
                let label = [entity.name, [type, entity.technology].compactMap { $0 }.joined(separator: " · "), entity.description].joined(separator: "\n")
                let color = entity.kind == .person ? "#fff3bf" : owned.contains(entity.id) ? "#d0ebff" : "#e9ecef"
                return .init(id: entity.id, label: label, shape: entity.kind == .person ? "ellipse" : "rectangle", x: nil, y: nil, color: color)
            }
            guard nodes.count <= 80, arrows.count <= 150 else {
                throw DiagramError.invalid("View \"\(view.name)\" (\(view.frameID)) has \(nodes.count) elements and \(arrows.count) relationships; a view allows 80 and 150. Split \(view.scope)'s children or remove relationships at that level.")
            }
            let diagram = DiagramBuilder(title: view.name, nodes: nodes, edges: arrows)
            var items = try diagram.elements(labelLimit: 500, layout: { sizes in
                Self.layout(nodes, sizes: sizes, arrows: arrows)
            }) {
                view.frameID + ":node:" + $0
            }
            let box = items.compactMap(SceneRenderer.bounds(of:)).reduce(CGRect.null) { $0.union($1) }
            let parentFrame = context ? nil : view.level == "container" ? views.first?.frameID : catalog[view.scope]?.parent.flatMap { details[$0] }
            let header: CGFloat = parentFrame == nil ? 0 : 30
            let frameBox = CGRect(x: 0, y: y, width: max(box.width + 96, CGFloat(view.name.count) * 10 + 96), height: box.height + 96 + header)
            let dx = frameBox.minX + 48 - box.minX, dy = frameBox.minY + 48 + header - box.minY
            for i in items.indices {
                items[i]["x"] = (items[i]["x"] as! CGFloat) + dx
                items[i]["y"] = (items[i]["y"] as! CGFloat) + dy
                items[i]["frameId"] = view.frameID
                if let id = items[i]["id"] as? String, id.hasPrefix(view.frameID + ":node:") {
                    let entity = String(id.dropFirst(view.frameID.count + ":node:".count))
                    items[i]["customData"] = ["c4Element": entity]
                    if let target = details[entity], target != view.frameID {
                        items[i]["customData"] = ["c4Element": entity, "c4Target": target]
                        items[i]["link"] = editorURL.appending(queryItems: [URLQueryItem(name: "element", value: target)]).absoluteString
                    }
                }
            }
            if let parentFrame {
                var back = DiagramBuilder.text("↑ Parent view", CGRect(x: 24, y: y + 12, width: 146, height: 25), size: 16)
                back["frameId"] = view.frameID
                back["customData"] = ["c4Target": parentFrame]
                back["link"] = editorURL.appending(queryItems: [.init(name: "element", value: parentFrame)]).absoluteString
                items.append(back)
            }
            var frame = DiagramBuilder.base("frame", frameBox, id: view.frameID)
            frame["name"] = view.name
            frame["customData"] = ["c4Level": view.level, "c4Scope": view.scope]
            sceneElements.append(contentsOf: items)
            sceneElements.append(frame)
            y = frameBox.maxY + 160
            guard sceneElements.count <= 20_000 else { throw DiagramError.tooLarge }
        }
        if let index = edges.indices.first(where: { !drawn.contains($0) }) {
            throw DiagramError.invalid("Relationship \(index) does not belong in a view. Connect a subject or one of its children to a peer or outside dependency.")
        }
        let scene: [String: Any] = ["type": "excalidraw", "version": 2, "source": "https://excalidraw.com",
                                    "elements": sceneElements, "appState": ["viewBackgroundColor": "#ffffff"], "files": [:]]
        return (try JSONSerialization.data(withJSONObject: scene), views)
    }

    // Rank sources before their targets. Break cycles in input order and keep independent peers in the same column.
    private static func layout(_ nodes: [DiagramBuilder.Node], sizes: [CGSize], arrows: [DiagramBuilder.Edge]) -> [CGPoint] {
        let incoming = Dictionary(grouping: arrows, by: \.to)
        let outgoing = Dictionary(grouping: arrows, by: \.from)
        var remaining = nodes.map(\.id)
        var ranks: [String: Int] = [:]
        while !remaining.isEmpty {
            let next = remaining.firstIndex { id in (incoming[id] ?? []).allSatisfy { ranks[$0.from] != nil } } ?? 0
            let id = remaining.remove(at: next)
            ranks[id] = (incoming[id] ?? []).compactMap { ranks[$0.from] }.max().map { $0 + 1 } ?? 0
        }
        var positions = Array(repeating: CGPoint.zero, count: nodes.count)
        var x: CGFloat = 0
        for rank in 0...ranks.values.max()! {
            let indices = nodes.indices.filter { ranks[nodes[$0].id] == rank }
            var y: CGFloat = 0, right = x
            for i in indices {
                positions[i] = CGPoint(x: x, y: y)
                let longest = (outgoing[nodes[i].id] ?? []).compactMap { $0.label?.count }.max() ?? 0
                right = max(right, x + sizes[i].width + max(120, CGFloat(longest) * 10 + 48))
                y += sizes[i].height + 100
            }
            x = right
        }
        return positions
    }

    private func isAncestor(_ id: String, of subject: String, catalog: [String: Entity]) -> Bool {
        var parent = catalog[subject]?.parent
        while let current = parent {
            if current == id { return true }
            parent = catalog[current]?.parent
        }
        return false
    }

    private func validatedCatalog() throws -> [String: Entity] {
        guard (1...250).contains(elements.count), (relationships?.count ?? 0) <= 500 else {
            throw DiagramError.invalid("Use 1 to 250 C4 elements and up to 500 relationships.")
        }
        func valid(_ text: String, limit: Int) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= limit
        }
        var catalog: [String: Entity] = [:]
        for e in elements {
            guard e.id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil,
                  catalog[e.id] == nil else { throw DiagramError.invalid("Invalid or duplicate C4 element ID: \(e.id).") }
            guard valid(e.name, limit: 80), valid(e.description, limit: 240), e.technology.map({ valid($0, limit: 64) }) ?? true else {
                throw DiagramError.invalid("Check name, description and technology lengths for \(e.id).")
            }
            catalog[e.id] = e
        }
        guard catalog[system]?.kind == .system else { throw DiagramError.invalid("system must identify a software system in elements.") }
        for e in elements {
            if let required = e.kind.parentKind {
                guard let parent = e.parent, catalog[parent]?.kind == required else {
                    throw DiagramError.invalid("\(e.id) requires a \(required.rawValue) parent.")
                }
                if e.kind == .container && parent != system {
                    throw DiagramError.invalid("Place containers under \(system). Model neighboring systems at context level.")
                }
            } else if e.parent != nil {
                throw DiagramError.invalid("\(e.kind.label) \(e.id) cannot have a parent.")
            }
        }
        var pairs: [Set<String>: Int] = [:]
        for (i, edge) in (relationships ?? []).enumerated() {
            guard catalog[edge.from] != nil, catalog[edge.to] != nil, edge.from != edge.to else {
                throw DiagramError.invalid("Relationship \(i) needs two distinct existing endpoints.")
            }
            // Arrows are straight, so a second relationship between the same pair would be drawn over the first.
            if let first = pairs.updateValue(i, forKey: [edge.from, edge.to]) {
                throw DiagramError.invalid("Relationships \(first) and \(i) both connect \(edge.from) and \(edge.to). Combine them into one relationship, for example \"Reads and writes\".")
            }
            guard valid(edge.label, limit: 100), edge.technology.map({ valid($0, limit: 64) }) ?? true,
                  edge.label.count + (edge.technology.map { 3 + $0.count } ?? 0) <= DiagramBuilder.maximumEdgeLabelLength else {
                throw DiagramError.invalid("Relationship \(i) needs a label, with at most 100 characters including its technology and separator.")
            }
        }
        return catalog
    }
}

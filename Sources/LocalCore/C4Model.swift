import CoreGraphics
import Foundation

/// A C4 model: people, software systems and the containers, components and code inside any of the systems, plus
/// optional dynamic and deployment views. One plan of views drives both the Excalidraw scene and the text exports
/// (Structurizr DSL, C4-PlantUML, Mermaid), so every format shows the same elements and relationships.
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

        var label: String { self == .system ? "Software System" : rawValue.capitalized }
    }

    struct Entity: Decodable {
        let id: String
        let kind: Kind
        let name: String
        let description: String
        let technology: String?
        let parent: String?
        /// Free-form classifiers shown as «tag» and exported as Structurizr tags.
        let tags: [String]?
        /// Owned by someone else; drawn grey in every view.
        let external: Bool?
        /// "box" (default), "person" or "database" (a cylinder).
        let shape: String?
        /// Code level: UML members such as "+run(spec: RunSpec) async throws -> RunResult".
        let members: [String]?
    }

    struct Relationship: Decodable {
        let from: String
        let to: String
        let label: String
        let technology: String?
        /// "sync" (default) or "async"; asynchronous relationships are dashed.
        let interaction: String?
        /// Code level: uses, depends, implements, extends, composes or aggregates.
        let uml: String?
    }

    struct Step: Decodable {
        let from: String
        let to: String
        let label: String
        let technology: String?
    }

    struct DynamicView: Decodable {
        let id: String
        let title: String
        /// A system or container whose elements are drawn as in scope.
        let scope: String?
        let steps: [Step]
    }

    struct DeploymentNode: Decodable {
        let id: String
        let name: String
        let technology: String?
        let description: String?
        let parent: String?
        /// Element IDs running on this node. A node with no instances and no child nodes is an infrastructure node.
        let instances: [String]?
    }

    struct Deployment: Decodable {
        let id: String
        let title: String
        let nodes: [DeploymentNode]
        /// Extra relationships between infrastructure nodes or deployed elements. Model relationships between deployed
        /// elements are drawn automatically.
        let relationships: [Relationship]?
    }

    public let title: String
    let system: String
    let elements: [Entity]
    let relationships: [Relationship]?
    /// true always adds a landscape view; it is also added when a relationship connects two people or systems that
    /// no other view shows together.
    let landscape: Bool?
    /// 2 (default) also shows, in a context view, the people and systems that a neighbour without a context view of its
    /// own relates to, dashed as indirect neighbours, so a chain such as system → agent CLIs → model APIs reads in one
    /// view. 1 shows direct neighbours only.
    let contextDepth: Int?
    let dynamicViews: [DynamicView]?
    let deployments: [Deployment]?

    public struct View {
        public let level: String
        public let scope: String
        public let frameID: String
        public let name: String
    }

    // MARK: Plan

    enum Role: String { case inScope, outside, person, infrastructure }

    struct Box {
        let key: String
        let entity: String?
        let kind: String           // C4 kind or "deployment node"
        let name: String
        let technology: String?
        let description: String
        let role: Role
        let shape: String          // rectangle or ellipse
        let cylinder: Bool
        let members: [String]?
        let tags: [String]
        let external: Bool
        let parentBoundary: String?
        /// Shown in a context view because a neighbour relates to it, not the system itself.
        var indirect: Bool = false
    }

    struct Arrow {
        let from: String
        let to: String
        let label: String
        let technology: String?
        let async: Bool
        let uml: String?
    }

    struct Boundary {
        let key: String
        let name: String
        let technology: String?
        let description: String?
        let parent: String?
    }

    struct Plan {
        let view: View
        let boxes: [Box]
        let arrows: [Arrow]
        let boundaries: [Boundary]
        let parentFrame: String?
    }

    static let umlKinds = ["uses", "depends", "implements", "extends", "composes", "aggregates"]

    func plan() throws -> [Plan] {
        let catalog = try validatedCatalog()
        let children = Dictionary(grouping: elements, by: \.parent)
        let edges = relationships ?? []
        var drawn = Set<Int>()
        var plans: [Plan] = []
        let systems = [catalog[system]!] + elements.filter { $0.kind == .system && $0.id != system && children[$0.id] != nil }

        func box(_ entity: Entity, role: Role) -> Box {
            Box(key: entity.id, entity: entity.id, kind: entity.kind.label, name: entity.name, technology: entity.technology,
                description: entity.description, role: entity.external == true && role == .inScope ? .outside : role,
                shape: entity.kind == .person || entity.shape == "person" ? "ellipse" : "rectangle",
                cylinder: entity.shape == "database", members: entity.members, tags: entity.tags ?? [],
                external: entity.external == true, parentBoundary: nil)
        }
        func arrow(_ edge: Relationship, label: String? = nil, from: String? = nil, to: String? = nil) -> Arrow {
            Arrow(from: from ?? edge.from, to: to ?? edge.to, label: label ?? edge.label, technology: edge.technology,
                  async: edge.interaction == "async", uml: edge.uml)
        }
        func role(_ entity: Entity, owned: Bool) -> Role { entity.kind == .person ? .person : owned ? .inScope : .outside }

        // Static views: context, containers, components and code for every system with children.
        var contextFrames: [String: String] = [:]
        var staticViews: [(view: View, members: [Entity], parent: String?)] = []
        for focus in systems {
            let context = View(level: "context", scope: focus.id, frameID: "c4:context:\(focus.id)", name: "1 · System context · \(focus.name)")
            contextFrames[focus.id] = context.frameID
            staticViews.append((context, [focus], focus.id == system ? nil : "c4:context:\(system)"))
            guard let containers = children[focus.id] else { continue }
            staticViews.append((View(level: "container", scope: focus.id, frameID: "c4:container:\(focus.id)", name: "2 · Containers · \(focus.name)"),
                                containers, context.frameID))
            for container in containers {
                guard let components = children[container.id] else { continue }
                staticViews.append((View(level: "component", scope: container.id, frameID: "c4:component:\(container.id)",
                                         name: "3 · Components · \(container.name)"), components, "c4:container:\(focus.id)"))
                for component in components {
                    guard let codes = children[component.id] else { continue }
                    staticViews.append((View(level: "code", scope: component.id, frameID: "c4:code:\(component.id)",
                                             name: "4 · Code · \(component.name)"), codes, "c4:component:\(container.id)"))
                }
            }
        }
        for (view, members, parent) in staticViews {
            let context = view.level == "context"
            let owned = Set(members.map(\.id))
            var visible = members.map(\.id)
            var shown: [Int] = []
            for (index, edge) in edges.enumerated() where owned.contains(edge.from) || owned.contains(edge.to) {
                let neighbor = owned.contains(edge.from) ? edge.to : edge.from
                // Include peers and outside dependencies, but never show the scope or its ancestors as neighbors.
                guard neighbor != view.scope || context, !owned.contains(neighbor),
                      catalog[neighbor]!.kind.depth <= members[0].kind.depth,
                      !isAncestor(neighbor, of: view.scope, catalog: catalog) else {
                    if owned.contains(edge.from) && owned.contains(edge.to) { shown.append(index) }
                    continue
                }
                if !visible.contains(neighbor) { visible.append(neighbor) }
                shown.append(index)
            }
            // Indirect neighbours: what a neighbour without its own context view relates to.
            var indirect = Set<String>()
            if context && (contextDepth ?? 2) >= 2 {
                let viewed = Set(systems.map(\.id))
                for neighbor in visible where neighbor != view.scope && !viewed.contains(neighbor) {
                    for edge in edges where edge.from == neighbor || edge.to == neighbor {
                        let other = edge.from == neighbor ? edge.to : edge.from
                        guard catalog[other]!.kind.depth == 0, !visible.contains(other), !indirect.contains(other) else { continue }
                        indirect.insert(other)
                    }
                }
                visible += elements.map(\.id).filter { indirect.contains($0) }
            }
            // Relationships between elements that are already in the view, such as two external systems.
            for (index, edge) in edges.enumerated() where !shown.contains(index) && visible.contains(edge.from) && visible.contains(edge.to) {
                shown.append(index)
            }
            shown.sort()
            drawn.formUnion(shown)
            let boxes = visible.map { id -> Box in
                var item = box(catalog[id]!, role: role(catalog[id]!, owned: owned.contains(id)))
                item.indirect = indirect.contains(id)
                return item
            }
            plans.append(Plan(view: view, boxes: boxes, arrows: shown.map { arrow(edges[$0]) }, boundaries: [], parentFrame: parent))
        }

        // Landscape: every person and system with the relationships between them.
        let topLevel = Set(elements.filter { $0.kind.depth == 0 }.map(\.id))
        let looseTop = edges.indices.filter { !drawn.contains($0) && topLevel.contains(edges[$0].from) && topLevel.contains(edges[$0].to) }
        if landscape == true || !looseTop.isEmpty {
            let shown = edges.indices.filter { topLevel.contains(edges[$0].from) && topLevel.contains(edges[$0].to) }
            drawn.formUnion(shown)
            let ids = elements.filter { $0.kind.depth == 0 }.map(\.id)
            let used = Set(shown.flatMap { [edges[$0].from, edges[$0].to] })
            let boxes = ids.filter { used.contains($0) || landscape == true }.map { id in
                box(catalog[id]!, role: catalog[id]!.kind == .person ? .person : catalog[id]!.external == true ? .outside : .inScope)
            }
            plans.append(Plan(view: View(level: "landscape", scope: "landscape", frameID: "c4:landscape", name: "0 · System landscape"),
                              boxes: boxes, arrows: shown.map { arrow(edges[$0]) }, boundaries: [], parentFrame: "c4:context:\(system)"))
        }
        if let index = edges.indices.first(where: { !drawn.contains($0) }) {
            let edge = edges[index]
            throw DiagramError.invalid("Relationship \(index) (\(edge.from) → \(edge.to)) fits no view: an element cannot relate to its own ancestor, and a lower-level element relates to a higher-level one only from its own view. Connect \(edge.from) to a peer or an outside element instead.")
        }

        // Dynamic views: numbered steps between any elements.
        for dynamic in dynamicViews ?? [] {
            var order: [String] = []
            for step in dynamic.steps { for id in [step.from, step.to] where !order.contains(id) { order.append(id) } }
            let boxes = order.map { id -> Box in
                let entity = catalog[id]!
                let inScope = dynamic.scope.map { $0 == id || isAncestor($0, of: id, catalog: catalog) } ?? true
                return box(entity, role: role(entity, owned: inScope))
            }
            let arrows = dynamic.steps.enumerated().map { n, step -> Arrow in
                let match = edges.first { $0.from == step.from && $0.to == step.to }
                return Arrow(from: step.from, to: step.to, label: "\(n + 1). \(step.label)", technology: step.technology ?? match?.technology,
                             async: match?.interaction == "async", uml: nil)
            }
            plans.append(Plan(view: View(level: "dynamic", scope: dynamic.scope ?? system, frameID: "c4:dynamic:\(dynamic.id)",
                                         name: "5 · Dynamic · \(dynamic.title)"),
                              boxes: boxes, arrows: arrows, boundaries: [], parentFrame: "c4:context:\(system)"))
        }

        // Deployment views: nested deployment nodes holding element instances and infrastructure nodes.
        for deployment in deployments ?? [] {
            var boxes: [Box] = [], boundaries: [Boundary] = [], arrows: [Arrow] = []
            var instancesOf: [String: [String]] = [:]
            let nested = Set(deployment.nodes.compactMap(\.parent))
            for node in deployment.nodes {
                let instances = node.instances ?? []
                if instances.isEmpty && !nested.contains(node.id) {
                    boxes.append(Box(key: "n:\(node.id)", entity: nil, kind: "Infrastructure node", name: node.name, technology: node.technology,
                                     description: node.description ?? "", role: .infrastructure, shape: "rectangle", cylinder: false,
                                     members: nil, tags: [], external: false, parentBoundary: node.parent.map { "b:\($0)" }))
                    continue
                }
                boundaries.append(Boundary(key: "b:\(node.id)", name: node.name, technology: node.technology,
                                           description: node.description, parent: node.parent.map { "b:\($0)" }))
                for id in instances {
                    let entity = catalog[id]!
                    let key = "i:\(node.id):\(id)"
                    let inScope = id == system || isAncestor(system, of: id, catalog: catalog)
                    let base = box(entity, role: role(entity, owned: inScope))
                    boxes.append(Box(key: key, entity: id, kind: base.kind, name: base.name, technology: base.technology,
                                     description: base.description, role: base.role, shape: base.shape, cylinder: base.cylinder,
                                     members: nil, tags: base.tags, external: base.external, parentBoundary: "b:\(node.id)"))
                    instancesOf[id, default: []].append(key)
                }
            }
            for edge in edges {
                for from in instancesOf[edge.from] ?? [] { for to in instancesOf[edge.to] ?? [] { arrows.append(arrow(edge, from: from, to: to)) } }
            }
            func keys(_ ref: String) -> [String] {
                deployment.nodes.contains { $0.id == ref } ? ["n:\(ref)"] : instancesOf[ref] ?? []
            }
            for edge in deployment.relationships ?? [] {
                for from in keys(edge.from) { for to in keys(edge.to) { arrows.append(arrow(edge, from: from, to: to)) } }
            }
            plans.append(Plan(view: View(level: "deployment", scope: deployment.id, frameID: "c4:deployment:\(deployment.id)",
                                         name: "6 · Deployment · \(deployment.title)"),
                              boxes: boxes, arrows: arrows, boundaries: boundaries, parentFrame: "c4:context:\(system)"))
        }
        for plan in plans where plan.boxes.count > 80 || plan.arrows.count > 150 {
            throw DiagramError.invalid("View \"\(plan.view.name)\" (\(plan.view.frameID)) has \(plan.boxes.count) elements and \(plan.arrows.count) relationships; a view allows 80 and 150. Split \(plan.view.scope)'s children or remove relationships at that level.")
        }
        return plans
    }

    // MARK: Scene

    /// Builds every view as a frame. `source` is the model JSON, stored on the first frame so it can be read back.
    public func build(editorURL: URL, source: Any? = nil) throws -> (scene: Data, views: [View]) {
        let plans = try plan()
        let details = Dictionary(plans.filter { ["container", "component", "code"].contains($0.view.level) }.map { plan in
            (plan.view.scope, plan.view.frameID)
        }, uniquingKeysWith: { first, _ in first })
        // An element links to the most detailed view of itself: its children, or for a system its context view.
        var targets = details
        for plan in plans where plan.view.level == "context" && targets[plan.view.scope] == nil { targets[plan.view.scope] = plan.view.frameID }
        var sceneElements: [[String: Any]] = []
        var y: CGFloat = 0
        for (index, plan) in plans.enumerated() {
            var items = try draw(plan)
            let box = items.compactMap(SceneRenderer.bounds(of:)).reduce(CGRect.null) { $0.union($1) }
            let header: CGFloat = plan.parentFrame == nil ? 64 : 94
            let frameBox = CGRect(x: 0, y: y, width: max(box.width + 96, CGFloat(plan.view.name.count) * 17 + 96),
                                  height: box.height + 96 + header)
            let dx = frameBox.minX + 48 - box.minX, dy = frameBox.minY + 48 + header - box.minY
            let entities = Dictionary(plan.boxes.map { ($0.key, $0.entity) }, uniquingKeysWith: { a, _ in a })
            let prefix = plan.view.frameID + ":node:"
            for i in items.indices {
                items[i]["x"] = (items[i]["x"] as! CGFloat) + dx
                items[i]["y"] = (items[i]["y"] as! CGFloat) + dy
                items[i]["frameId"] = plan.view.frameID
                guard let id = items[i]["id"] as? String, id.hasPrefix(prefix),
                      let entity = entities[String(id.dropFirst(prefix.count))] ?? nil else { continue }
                items[i]["customData"] = ["c4Element": entity]
                if let target = targets[entity], target != plan.view.frameID {
                    items[i]["customData"] = ["c4Element": entity, "c4Target": target]
                    items[i]["link"] = editorURL.appending(queryItems: [URLQueryItem(name: "element", value: target)]).absoluteString
                }
            }
            var heading = DiagramBuilder.text(plan.view.name, CGRect(x: 24, y: y + 18, width: CGFloat(plan.view.name.count) * 17, height: 35), size: 28)
            heading["textAlign"] = "left"
            heading["frameId"] = plan.view.frameID
            items.append(heading)
            if let parent = plan.parentFrame {
                var back = DiagramBuilder.text("↑ Parent view", CGRect(x: 24, y: y + 60, width: 146, height: 25), size: 16)
                back["frameId"] = plan.view.frameID
                back["customData"] = ["c4Target": parent]
                back["link"] = editorURL.appending(queryItems: [.init(name: "element", value: parent)]).absoluteString
                items.append(back)
            }
            var frame = DiagramBuilder.base("frame", frameBox, id: plan.view.frameID)
            frame["name"] = plan.view.name
            var data: [String: Any] = ["c4Level": plan.view.level, "c4Scope": plan.view.scope]
            if index == 0, let source { data["c4Model"] = source }
            frame["customData"] = data
            sceneElements.append(contentsOf: items)
            sceneElements.append(frame)
            y = frameBox.maxY + 160
            guard sceneElements.count <= 20_000 else { throw DiagramError.tooLarge }
        }
        return (try DiagramBuilder.sceneData(sceneElements), plans.map(\.view))
    }

    static func color(_ role: Role) -> String {
        switch role {
        case .person: "#fff3bf"
        case .inScope: "#d0ebff"
        case .outside: "#e9ecef"
        case .infrastructure: "#f8f9fa"
        }
    }

    static func typeLine(_ box: Box) -> String {
        let kind = box.external ? "External " + box.kind : box.kind
        let base = "[" + kind + (box.technology.map { ": " + $0 } ?? "") + "]"
        return box.tags.isEmpty ? base : base + " «" + box.tags.joined(separator: ", ") + "»"
    }

    static func caption(_ arrow: Arrow) -> String {
        arrow.label + (arrow.technology.map { "\n[" + $0 + "]" } ?? "")
    }

    private func draw(_ plan: Plan) throws -> [[String: Any]] {
        let ids = Dictionary(plan.boxes.enumerated().map { ($1.key, "n\($0)") }, uniquingKeysWith: { a, _ in a })
        let nodes: [DiagramBuilder.Node] = plan.boxes.map { box in
            let label: String
            if let members = box.members, !members.isEmpty {
                label = ([box.name, box.technology.map { "«" + $0 + "»" } ?? "«" + box.kind.lowercased() + "»", "──────────"] + members).joined(separator: "\n")
            } else {
                label = [box.name, Self.typeLine(box), box.description].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            return DiagramBuilder.Node(id: ids[box.key]!, label: label, shape: box.shape, x: nil, y: nil, color: Self.color(box.role),
                                       decoration: box.cylinder ? "cylinder" : nil,
                                       textAlign: box.members?.isEmpty == false ? "left" : nil,
                                       strokeStyle: box.indirect ? "dashed" : nil)
        }
        let edges: [DiagramBuilder.Edge] = plan.arrows.map { arrow in
            var style = arrow.async ? "dashed" : "solid"
            var start: String?, end: String? = "arrow"
            switch arrow.uml {
            case "implements": style = "dashed"; end = "triangle_outline"
            case "extends": end = "triangle_outline"
            case "composes": start = "diamond"; end = "none"
            case "aggregates": start = "diamond_outline"; end = "none"
            case "depends": style = "dashed"
            default: break
            }
            return DiagramBuilder.Edge(from: ids[arrow.from]!, to: ids[arrow.to]!, label: Self.caption(arrow), color: nil, style: style,
                                       startArrowhead: start, endArrowhead: end)
        }
        let builder = DiagramBuilder(title: plan.view.name, nodes: nodes, edges: edges)
        let sizes = builder.sizes()
        var boundaryFrames: [String: CGRect] = [:]
        let positions: [CGPoint]
        if plan.view.level == "deployment" {
            (positions, boundaryFrames) = Self.nestedLayout(plan, sizes: sizes)
        } else {
            positions = Self.layout(nodes, sizes: sizes, arrows: edges)
        }
        let keyOf = Dictionary(ids.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let captions = plan.boundaries.compactMap { boundaryFrames[$0.key] }.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: 60) }
        var items = try builder.build(labelLimit: 2400, layout: { _ in positions }, reserved: captions) { plan.view.frameID + ":node:" + (keyOf[$0] ?? $0) }.elements
        // Deployment boundaries go underneath everything else.
        var under: [[String: Any]] = []
        for boundary in plan.boundaries {
            guard let frame = boundaryFrames[boundary.key] else { continue }
            var rect = DiagramBuilder.base("rectangle", frame)
            rect["strokeStyle"] = "dashed"
            rect["strokeColor"] = "#495057"
            rect["roundness"] = ["type": 3]
            rect["customData"] = ["role": "boundary"]
            let kind: String = "[Deployment node" + (boundary.technology.map { ": " + $0 } ?? "") + "]"
            let characters: Int = max(boundary.name.count, kind.count)
            let captionFrame = CGRect(x: frame.minX + 16, y: frame.minY + 10, width: CGFloat(characters) * 10, height: 46)
            var caption = DiagramBuilder.text(boundary.name + "\n" + kind, captionFrame, size: 16)
            caption["textAlign"] = "left"
            under += [rect, caption]
        }
        items = under + items
        items += Self.legend(for: plan, below: items.compactMap(SceneRenderer.bounds(of:)).reduce(CGRect.null) { $0.union($1) })
        return items
    }

    /// A key listing the notation this view uses.
    static func legend(for plan: Plan, below box: CGRect) -> [[String: Any]] {
        var rows: [(String, (CGRect) -> [String: Any])] = []
        func swatch(_ shape: String, _ color: String, dashed: Bool = false) -> (CGRect) -> [String: Any] {
            { frame in
                var e = DiagramBuilder.base(shape, frame)
                e["backgroundColor"] = color
                if dashed { e["strokeStyle"] = "dashed"; e["backgroundColor"] = "transparent" }
                return e
            }
        }
        func line(_ style: String, start: String? = nil, end: String? = "arrow") -> (CGRect) -> [String: Any] {
            { frame in
                var e = DiagramBuilder.base("arrow", CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: 0))
                e["points"] = [[0, 0], [frame.width, 0]]
                e["strokeStyle"] = style
                e["startArrowhead"] = start.map { $0 as Any } ?? NSNull()
                e["endArrowhead"] = end.map { $0 as Any } ?? NSNull()
                return e
            }
        }
        let roles = Set(plan.boxes.map(\.role))
        if roles.contains(.person) { rows.append(("Person", swatch("ellipse", color(.person)))) }
        if roles.contains(.inScope) { rows.append((plan.view.level == "landscape" ? "Software system" : "In scope of this view", swatch("rectangle", color(.inScope)))) }
        if roles.contains(.outside) { rows.append(("Outside this view's scope or external", swatch("rectangle", color(.outside)))) }
        if plan.boxes.contains(where: \.indirect) {
            rows.append(("Indirect: related through a neighbour", { frame in
                var e = DiagramBuilder.base("rectangle", frame)
                e["backgroundColor"] = color(.outside)
                e["strokeStyle"] = "dashed"
                return e
            }))
        }
        if roles.contains(.infrastructure) { rows.append(("Infrastructure node", swatch("rectangle", color(.infrastructure)))) }
        if !plan.boundaries.isEmpty { rows.append(("Deployment node", swatch("rectangle", "#ffffff", dashed: true))) }
        if plan.boxes.contains(where: \.cylinder) { rows.append(("Data store (cylinder)", swatch("rectangle", color(.inScope)))) }
        rows.append(("Relationship: label [technology]" + (plan.view.level == "dynamic" ? ", numbered in order" : ""), line("solid")))
        if plan.arrows.contains(where: { $0.async && $0.uml == nil }) { rows.append(("Asynchronous", line("dashed"))) }
        for (kind, text) in [("implements", "Implements (UML realization)"), ("extends", "Extends (UML generalization)"),
                             ("composes", "Composes (UML composition)"), ("aggregates", "Aggregates (UML aggregation)"),
                             ("depends", "Depends on (UML dependency)")] where plan.arrows.contains(where: { $0.uml == kind }) {
            switch kind {
            case "implements": rows.append((text, line("dashed", end: "triangle_outline")))
            case "extends": rows.append((text, line("solid", end: "triangle_outline")))
            case "composes": rows.append((text, line("solid", start: "diamond", end: nil)))
            case "aggregates": rows.append((text, line("solid", start: "diamond_outline", end: nil)))
            default: rows.append((text, line("dashed")))
            }
        }
        let origin = CGPoint(x: box.minX, y: box.maxY + 60)
        let width: CGFloat = 470, rowHeight: CGFloat = 34
        var items: [[String: Any]] = []
        var container = DiagramBuilder.base("rectangle", CGRect(x: origin.x, y: origin.y, width: width, height: 52 + CGFloat(rows.count) * rowHeight))
        container["backgroundColor"] = "#ffffff"
        container["strokeColor"] = "#868e96"
        container["customData"] = ["role": "legend"]
        items.append(container)
        var heading = DiagramBuilder.text("Key", CGRect(x: origin.x + 16, y: origin.y + 10, width: 40, height: 25), size: 20)
        heading["textAlign"] = "left"
        items.append(heading)
        for (i, row) in rows.enumerated() {
            let top = origin.y + 44 + CGFloat(i) * rowHeight
            items.append(row.1(CGRect(x: origin.x + 16, y: top, width: 48, height: 24)))
            var text = DiagramBuilder.text(row.0, CGRect(x: origin.x + 80, y: top + 2, width: CGFloat(row.0.count) * 10, height: 20), size: 16)
            text["textAlign"] = "left"
            items.append(text)
        }
        return items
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
        // Order each column by the average row of its neighbours in earlier columns, which removes most crossings.
        var row: [String: Double] = [:]
        var columns: [[Int]] = []
        for rank in 0...(ranks.values.max() ?? 0) {
            let members = nodes.indices.filter { ranks[nodes[$0].id] == rank }
            let keyed = members.enumerated().map { offset, i -> (Int, Double) in
                let id = nodes[i].id
                let linked = ((incoming[id] ?? []).map(\.from) + (outgoing[id] ?? []).map(\.to)).compactMap { row[$0] }
                return (i, linked.isEmpty ? Double(offset) : linked.reduce(0, +) / Double(linked.count))
            }
            let ordered = rank == 0 ? members : keyed.sorted { $0.1 < $1.1 }.map(\.0)
            for (position, i) in ordered.enumerated() { row[nodes[i].id] = Double(position) }
            columns.append(ordered)
        }
        var positions = Array(repeating: CGPoint.zero, count: nodes.count)
        var x: CGFloat = 0
        for indices in columns {
            var y: CGFloat = 0, right = x
            for i in indices {
                positions[i] = CGPoint(x: x, y: y)
                let longest = (outgoing[nodes[i].id] ?? []).compactMap { edge in
                    edge.label.map { DiagramBuilder.wrap($0, column: DiagramBuilder.edgeWrapColumn).map(\.count).max() ?? 0 }
                }.max() ?? 0
                right = max(right, x + sizes[i].width + max(140, CGFloat(longest) * 10 + 80))
                y += sizes[i].height + 140
            }
            x = right
        }
        return positions
    }

    /// Lays deployment nodes out as nested boxes: each node holds its instances and child nodes in rows of three.
    private static func nestedLayout(_ plan: Plan, sizes: [CGSize]) -> ([CGPoint], [String: CGRect]) {
        let index = Dictionary(plan.boxes.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
        let pad: CGFloat = 40, header: CGFloat = 72, gapX: CGFloat = 220, gapY: CGFloat = 150, perRow = 3
        func items(in parent: String?) -> [String] {
            plan.boxes.filter { $0.parentBoundary == parent }.map(\.key) + plan.boundaries.filter { $0.parent == parent }.map(\.key)
        }
        var measured: [String: CGSize] = [:]
        func size(_ key: String) -> CGSize {
            if let i = index[key] { return sizes[i] }
            if let known = measured[key] { return known }
            let rows = stride(from: 0, to: items(in: key).count, by: perRow).map { Array(items(in: key)[$0..<min($0 + perRow, items(in: key).count)]) }
            let width = rows.map { row in row.map { size($0).width }.reduce(0, +) + CGFloat(row.count - 1) * gapX }.max() ?? 200
            let height = rows.map { row in row.map { size($0).height }.max() ?? 0 }.reduce(0, +) + CGFloat(max(rows.count - 1, 0)) * gapY
            let result = CGSize(width: max(width, 260) + pad * 2, height: height + header + pad)
            measured[key] = result
            return result
        }
        var positions = Array(repeating: CGPoint.zero, count: plan.boxes.count)
        var frames: [String: CGRect] = [:]
        func place(_ keys: [String], at origin: CGPoint) {
            var y = origin.y
            for start in stride(from: 0, to: keys.count, by: perRow) {
                let row = Array(keys[start..<min(start + perRow, keys.count)])
                var x = origin.x
                let height = row.map { size($0).height }.max() ?? 0
                for key in row {
                    let s = size(key)
                    if let i = index[key] {
                        positions[i] = CGPoint(x: x, y: y + (height - s.height) / 2)
                    } else {
                        frames[key] = CGRect(x: x, y: y, width: s.width, height: s.height)
                        place(items(in: key), at: CGPoint(x: x + pad, y: y + header))
                    }
                    x += s.width + gapX
                }
                y += height + gapY
            }
        }
        place(items(in: nil), at: .zero)
        return (positions, frames)
    }

    func isAncestor(_ id: String, of subject: String, catalog: [String: Entity]) -> Bool {
        var parent = catalog[subject]?.parent
        while let current = parent {
            if current == id { return true }
            parent = catalog[current]?.parent
        }
        return false
    }

    // MARK: Validation

    func validatedCatalog() throws -> [String: Entity] {
        guard (1...250).contains(elements.count), (relationships?.count ?? 0) <= 500 else {
            throw DiagramError.invalid("Use 1 to 250 C4 elements and up to 500 relationships.")
        }
        func valid(_ text: String, limit: Int) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= limit
        }
        func validID(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil }
        var catalog: [String: Entity] = [:]
        for e in elements {
            guard validID(e.id), catalog[e.id] == nil else { throw DiagramError.invalid("Invalid or duplicate C4 element ID: \(e.id).") }
            guard valid(e.name, limit: 80), valid(e.description, limit: 240), e.technology.map({ valid($0, limit: 64) }) ?? true else {
                throw DiagramError.invalid("Check name, description and technology lengths for \(e.id).")
            }
            if let shape = e.shape, !["box", "person", "database"].contains(shape) {
                throw DiagramError.invalid("\(e.id) shape \"\(shape)\" must be box, person or database.")
            }
            guard (e.tags ?? []).count <= 5, (e.tags ?? []).allSatisfy({ valid($0, limit: 32) }) else {
                throw DiagramError.invalid("\(e.id) may have up to 5 tags of at most 32 characters.")
            }
            guard (e.members ?? []).count <= 24, (e.members ?? []).allSatisfy({ valid($0, limit: 90) }) else {
                throw DiagramError.invalid("\(e.id) may list up to 24 members of at most 90 characters.")
            }
            catalog[e.id] = e
        }
        guard catalog[system]?.kind == .system else { throw DiagramError.invalid("system must identify a software system in elements.") }
        if let depth = contextDepth, ![1, 2].contains(depth) { throw DiagramError.invalid("contextDepth must be 1 or 2.") }
        for e in elements {
            if let required = e.kind.parentKind {
                guard let parent = e.parent, catalog[parent]?.kind == required else {
                    throw DiagramError.invalid("\(e.id) requires a \(required.rawValue) parent.")
                }
            } else if e.parent != nil {
                throw DiagramError.invalid("\(e.kind.label) \(e.id) cannot have a parent.")
            }
        }
        func check(_ edge: Relationship, _ name: String, endpoints: (String) -> Bool) throws {
            guard endpoints(edge.from), endpoints(edge.to), edge.from != edge.to else {
                throw DiagramError.invalid("\(name) (\(edge.from) → \(edge.to)) needs two distinct existing endpoints.")
            }
            guard valid(edge.label, limit: 100), edge.technology.map({ valid($0, limit: 64) }) ?? true,
                  edge.label.count + (edge.technology.map { 3 + $0.count } ?? 0) <= DiagramBuilder.maximumEdgeLabelLength else {
                throw DiagramError.invalid("\(name) (\(edge.from) → \(edge.to)) needs a label, with at most 100 characters including its technology and separator.")
            }
            if let interaction = edge.interaction, !["sync", "async"].contains(interaction) {
                throw DiagramError.invalid("\(name) interaction \"\(interaction)\" must be sync or async.")
            }
            if let uml = edge.uml, !Self.umlKinds.contains(uml) {
                throw DiagramError.invalid("\(name) uml \"\(uml)\" must be one of \(Self.umlKinds.joined(separator: ", ")).")
            }
        }
        var pairs: [Set<String>: Int] = [:]
        for (i, edge) in (relationships ?? []).enumerated() {
            try check(edge, "Relationship \(i)") { catalog[$0] != nil }
            // Two relationships between the same pair would be drawn on top of each other.
            if let first = pairs.updateValue(i, forKey: [edge.from, edge.to]) {
                throw DiagramError.invalid("Relationships \(first) and \(i) both connect \(edge.from) and \(edge.to). Combine them into one relationship, for example \"Reads and writes\".")
            }
        }
        var viewIDs = Set<String>()
        for view in dynamicViews ?? [] {
            guard validID(view.id), viewIDs.insert("d:" + view.id).inserted, valid(view.title, limit: 80) else {
                throw DiagramError.invalid("Dynamic view \(view.id) needs a unique ID and a title of at most 80 characters.")
            }
            if let scope = view.scope, ![.system, .container].contains(catalog[scope]?.kind) {
                throw DiagramError.invalid("Dynamic view \(view.id) scope \(scope) must be a system or container.")
            }
            guard (1...150).contains(view.steps.count) else { throw DiagramError.invalid("Dynamic view \(view.id) needs 1 to 150 steps.") }
            for (i, step) in view.steps.enumerated() {
                try check(Relationship(from: step.from, to: step.to, label: "\(i + 1). " + step.label, technology: step.technology,
                                       interaction: nil, uml: nil), "Dynamic view \(view.id) step \(i + 1)") { catalog[$0] != nil }
            }
        }
        for deployment in deployments ?? [] {
            guard validID(deployment.id), viewIDs.insert("p:" + deployment.id).inserted, valid(deployment.title, limit: 80),
                  (1...80).contains(deployment.nodes.count) else {
                throw DiagramError.invalid("Deployment \(deployment.id) needs a unique ID, a title of at most 80 characters and 1 to 80 nodes.")
            }
            var nodes: [String: DeploymentNode] = [:]
            for node in deployment.nodes {
                guard validID(node.id), nodes[node.id] == nil, valid(node.name, limit: 80),
                      node.technology.map({ valid($0, limit: 64) }) ?? true, node.description.map({ valid($0, limit: 240) }) ?? true else {
                    throw DiagramError.invalid("Deployment \(deployment.id) node \(node.id) needs a unique ID, a name, and short technology and description.")
                }
                nodes[node.id] = node
            }
            for node in deployment.nodes {
                if let parent = node.parent {
                    guard nodes[parent] != nil else { throw DiagramError.invalid("Deployment \(deployment.id) node \(node.id) has unknown parent \(parent).") }
                    var seen: Set<String> = [node.id], current: String? = parent
                    while let id = current {
                        guard seen.insert(id).inserted else { throw DiagramError.invalid("Deployment \(deployment.id) nodes \(node.id) and \(id) contain each other.") }
                        current = nodes[id]?.parent
                    }
                }
                for id in node.instances ?? [] where catalog[id] == nil || catalog[id]!.kind == .code {
                    throw DiagramError.invalid("Deployment \(deployment.id) node \(node.id) runs \(id), which is not a person, system, container or component.")
                }
            }
            let deployed = Set(deployment.nodes.flatMap { $0.instances ?? [] })
            for (i, edge) in (deployment.relationships ?? []).enumerated() {
                try check(edge, "Deployment \(deployment.id) relationship \(i)") { nodes[$0] != nil || deployed.contains($0) }
            }
        }
        return catalog
    }
}

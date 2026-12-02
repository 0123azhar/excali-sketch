import CoreGraphics
import Foundation

/// A C4 model: people, software systems and the containers, components and code inside any of the systems, plus
/// optional dynamic and deployment views and the documentation that explains them (summary, assumptions, decisions,
/// risks and notes). One plan of views drives both the Excalidraw scene and the text exports (Structurizr DSL,
/// C4-PlantUML, Mermaid and a Markdown document), so every format shows the same elements and relationships.
public struct C4Model: Decodable {
    /// Size limits. Drawn boxes and arrow captions show a shortened excerpt of longer text; every export keeps it whole.
    public enum Limits {
        public static let elements = 400
        public static let relationships = 1000
        public static let name = 120
        public static let description = 2000
        public static let technology = 120
        public static let label = 300
        public static let tags = 10
        public static let tag = 40
        public static let members = 40
        public static let member = 200
        public static let properties = 30
        public static let propertyKey = 64
        public static let propertyValue = 1000
        public static let owner = 120
        public static let url = 500
        public static let group = 80
        public static let summary = 20_000
        public static let assumptions = 200
        public static let assumption = 2000
        public static let decisions = 100
        public static let decisionText = 5000
        public static let risks = 200
        public static let notes = 50
        public static let noteBody = 50_000
        public static let instanceCount = 10_000
        /// Per view: what one Excalidraw frame can lay out.
        public static let viewElements = 80
        public static let viewRelationships = 150
        /// Drawn excerpts.
        static let drawnDescription = 280
        static let drawnMember = 110
        static let drawnMembers = 30
    }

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
        /// Who owns the element, such as a team or vendor.
        let owner: String?
        /// A link to the element's documentation or source.
        let url: String?
        /// Further facts such as port, protocol, auth, data owned or scaling.
        let properties: [String: String]?
        /// Siblings with the same group are drawn inside one dashed, named boundary.
        let group: String?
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
        /// Further facts such as port, payload format or frequency.
        let properties: [String: String]?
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
        /// How many identical nodes run, such as 3 replicas.
        let count: Int?
        let properties: [String: String]?
    }

    struct Deployment: Decodable {
        let id: String
        let title: String
        let nodes: [DeploymentNode]
        /// Extra relationships between infrastructure nodes or deployed elements. Model relationships between deployed
        /// elements are drawn automatically.
        let relationships: [Relationship]?
    }

    /// An architecture decision record.
    struct Decision: Decodable {
        let id: String
        let title: String
        /// proposed, accepted, superseded or deprecated.
        let status: String?
        let date: String?
        let context: String?
        let decision: String
        let consequences: String?
    }

    struct Risk: Decodable {
        let title: String
        let description: String
        /// low, medium or high.
        let severity: String?
        let recommendation: String?
    }

    struct Note: Decodable {
        let title: String
        let body: String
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
    let summary: String?
    let assumptions: [String]?
    let decisions: [Decision]?
    let risks: [Risk]?
    let notes: [Note]?

    public struct View {
        public let level: String
        public let scope: String
        public let frameID: String
        public let name: String
    }

    public static let indexFrameID = "c4:index"
    public static let notesFrameID = "c4:notes"

    var hasDocumentation: Bool {
        summary != nil || !(assumptions ?? []).isEmpty || !(decisions ?? []).isEmpty || !(risks ?? []).isEmpty || !(notes ?? []).isEmpty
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
        let group: String?
        /// Shown in a context view because a neighbour relates to it, not the system itself.
        var indirect: Bool = false
        /// One of the elements the view is about, drawn inside its boundary.
        var member: Bool = false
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
        var count: Int? = nil
    }

    struct Plan {
        let view: View
        let boxes: [Box]
        let arrows: [Arrow]
        let boundaries: [Boundary]
        let parentFrame: String?
        /// Caption of the boundary drawn around the view's own elements, such as "Studio\n[Software System]".
        var scopeCaption: String? = nil
    }

    static let umlKinds = ["uses", "depends", "implements", "extends", "composes", "aggregates"]

    /// The element with this ID; every ID is checked before views are planned, so a miss is reported, never trapped.
    static func entity(_ id: String, in catalog: [String: Entity]) throws -> Entity {
        guard let entity = catalog[id] else { throw DiagramError.invalid("The model refers to \(id), which is not an element ID.") }
        return entity
    }

    static func isInfrastructure(_ node: DeploymentNode, in deployment: Deployment) -> Bool {
        (node.instances ?? []).isEmpty && !deployment.nodes.contains { $0.parent == node.id }
    }

    func plan() throws -> [Plan] {
        let catalog = try validatedCatalog()
        let children = Dictionary(grouping: elements, by: \.parent)
        let edges = relationships ?? []
        var drawn = Set<Int>()
        var plans: [Plan] = []
        let systems = [try Self.entity(system, in: catalog)] + elements.filter { $0.kind == .system && $0.id != system && children[$0.id] != nil }

        func box(_ entity: Entity, role: Role) -> Box {
            Box(key: entity.id, entity: entity.id, kind: entity.kind.label, name: entity.name, technology: entity.technology,
                description: entity.description, role: entity.external == true && role == .inScope ? .outside : role,
                shape: entity.kind == .person || entity.shape == "person" ? "ellipse" : "rectangle",
                cylinder: entity.shape == "database", members: entity.members, tags: entity.tags ?? [],
                external: entity.external == true, parentBoundary: nil, group: entity.group)
        }
        func arrow(_ edge: Relationship, label: String? = nil, from: String? = nil, to: String? = nil) -> Arrow {
            Arrow(from: from ?? edge.from, to: to ?? edge.to, label: label ?? edge.label, technology: edge.technology,
                  async: edge.interaction == "async", uml: edge.uml)
        }
        func role(_ entity: Entity, owned: Bool) -> Role { entity.kind == .person ? .person : owned ? .inScope : .outside }
        func caption(_ entity: Entity) -> String {
            entity.name + "\n[" + entity.kind.label + (entity.technology.map { ": " + $0 } ?? "") + "]"
        }

        // Static views: context, containers, components and code for every system with children.
        var staticViews: [(view: View, members: [Entity], parent: String?, scope: Entity)] = []
        for focus in systems {
            let context = View(level: "context", scope: focus.id, frameID: "c4:context:\(focus.id)", name: "1 · System context · \(focus.name)")
            staticViews.append((context, [focus], focus.id == system ? nil : "c4:context:\(system)", focus))
            guard let containers = children[focus.id] else { continue }
            staticViews.append((View(level: "container", scope: focus.id, frameID: "c4:container:\(focus.id)", name: "2 · Containers · \(focus.name)"),
                                containers, context.frameID, focus))
            for container in containers {
                guard let components = children[container.id] else { continue }
                staticViews.append((View(level: "component", scope: container.id, frameID: "c4:component:\(container.id)",
                                         name: "3 · Components · \(container.name)"), components, "c4:container:\(focus.id)", container))
                for component in components {
                    guard let codes = children[component.id] else { continue }
                    staticViews.append((View(level: "code", scope: component.id, frameID: "c4:code:\(component.id)",
                                             name: "4 · Code · \(component.name)"), codes, "c4:component:\(container.id)", component))
                }
            }
        }
        for (view, members, parent, scope) in staticViews {
            let context = view.level == "context"
            let owned = Set(members.map(\.id))
            var visible = members.map(\.id)
            var shown: [Int] = []
            for (index, edge) in edges.enumerated() where owned.contains(edge.from) || owned.contains(edge.to) {
                let neighbor = owned.contains(edge.from) ? edge.to : edge.from
                // Include peers and outside dependencies, but never show the scope or its ancestors as neighbors.
                guard neighbor != view.scope || context, !owned.contains(neighbor),
                      try Self.entity(neighbor, in: catalog).kind.depth <= members[0].kind.depth,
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
                        guard catalog[other]?.kind.depth == 0, !visible.contains(other), !indirect.contains(other) else { continue }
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
            let boxes = try visible.map { id -> Box in
                let entity = try Self.entity(id, in: catalog)
                var item = box(entity, role: role(entity, owned: owned.contains(id)))
                item.indirect = indirect.contains(id)
                item.member = owned.contains(id)
                return item
            }
            var plan = Plan(view: view, boxes: boxes, arrows: shown.map { arrow(edges[$0]) }, boundaries: [], parentFrame: parent)
            if ["container", "component"].contains(view.level) { plan.scopeCaption = caption(scope) }
            plans.append(plan)
        }

        // Landscape: every person and system with the relationships between them.
        let topLevel = Set(elements.filter { $0.kind.depth == 0 }.map(\.id))
        let looseTop = edges.indices.filter { !drawn.contains($0) && topLevel.contains(edges[$0].from) && topLevel.contains(edges[$0].to) }
        if landscape == true || !looseTop.isEmpty {
            let shown = edges.indices.filter { topLevel.contains(edges[$0].from) && topLevel.contains(edges[$0].to) }
            drawn.formUnion(shown)
            let used = Set(shown.flatMap { [edges[$0].from, edges[$0].to] })
            let boxes = elements.filter { $0.kind.depth == 0 && (used.contains($0.id) || landscape == true) }.map { entity -> Box in
                var item = box(entity, role: entity.kind == .person ? .person : entity.external == true ? .outside : .inScope)
                item.member = true
                return item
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
            let boxes = try order.map { id -> Box in
                let entity = try Self.entity(id, in: catalog)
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
            for node in deployment.nodes {
                if Self.isInfrastructure(node, in: deployment) {
                    boxes.append(Box(key: "n:\(node.id)", entity: nil, kind: "Infrastructure node", name: node.name + Self.times(node.count),
                                     technology: node.technology, description: node.description ?? "", role: .infrastructure,
                                     shape: "rectangle", cylinder: false, members: nil, tags: [], external: false,
                                     parentBoundary: node.parent.map { "b:\($0)" }, group: nil))
                    continue
                }
                boundaries.append(Boundary(key: "b:\(node.id)", name: node.name, technology: node.technology,
                                           description: node.description, parent: node.parent.map { "b:\($0)" }, count: node.count))
                for id in node.instances ?? [] {
                    let entity = try Self.entity(id, in: catalog)
                    let key = "i:\(node.id):\(id)"
                    let inScope = id == system || isAncestor(system, of: id, catalog: catalog)
                    let base = box(entity, role: role(entity, owned: inScope))
                    boxes.append(Box(key: key, entity: id, kind: base.kind, name: base.name, technology: base.technology,
                                     description: base.description, role: base.role, shape: base.shape, cylinder: base.cylinder,
                                     members: nil, tags: base.tags, external: base.external, parentBoundary: "b:\(node.id)", group: nil))
                    instancesOf[id, default: []].append(key)
                }
            }
            for edge in edges {
                for from in instancesOf[edge.from] ?? [] { for to in instancesOf[edge.to] ?? [] { arrows.append(arrow(edge, from: from, to: to)) } }
            }
            // Validation allows only infrastructure nodes and deployed elements here, so every key names a drawn box.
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
        for plan in plans where plan.boxes.count > Limits.viewElements || plan.arrows.count > Limits.viewRelationships {
            throw DiagramError.invalid("View \"\(plan.view.name)\" (\(plan.view.frameID)) has \(plan.boxes.count) elements and \(plan.arrows.count) relationships; a view allows \(Limits.viewElements) and \(Limits.viewRelationships). Split \(plan.view.scope)'s children or remove relationships at that level.")
        }
        return plans
    }

    static func times(_ count: Int?) -> String { (count ?? 1) > 1 ? " ×\(count ?? 1)" : "" }

    func isAncestor(_ id: String, of subject: String, catalog: [String: Entity]) -> Bool {
        var parent = catalog[subject]?.parent
        var seen = Set<String>()
        while let current = parent, seen.insert(current).inserted {
            if current == id { return true }
            parent = catalog[current]?.parent
        }
        return false
    }

    // MARK: Validation

    func validatedCatalog() throws -> [String: Entity] {
        guard (1...Limits.elements).contains(elements.count), (relationships?.count ?? 0) <= Limits.relationships else {
            throw DiagramError.invalid("Use 1 to \(Limits.elements) C4 elements and up to \(Limits.relationships) relationships.")
        }
        func valid(_ text: String, limit: Int) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= limit
        }
        func validID(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil }
        func check(_ properties: [String: String]?, _ owner: String) throws {
            guard let properties else { return }
            guard properties.count <= Limits.properties,
                  properties.allSatisfy({ valid($0.key, limit: Limits.propertyKey) && $0.value.count <= Limits.propertyValue }) else {
                throw DiagramError.invalid("\(owner) may have up to \(Limits.properties) properties with keys of at most \(Limits.propertyKey) characters and values of at most \(Limits.propertyValue).")
            }
        }
        guard valid(title, limit: 100) else { throw DiagramError.invalid("title needs 1 to 100 characters.") }
        var catalog: [String: Entity] = [:]
        for e in elements {
            guard validID(e.id), catalog[e.id] == nil else { throw DiagramError.invalid("Invalid or duplicate C4 element ID: \(e.id).") }
            guard valid(e.name, limit: Limits.name), valid(e.description, limit: Limits.description),
                  e.technology.map({ valid($0, limit: Limits.technology) }) ?? true else {
                throw DiagramError.invalid("\(e.id) needs a name of at most \(Limits.name) characters, a description of at most \(Limits.description) and a technology of at most \(Limits.technology).")
            }
            if let shape = e.shape, !["box", "person", "database"].contains(shape) {
                throw DiagramError.invalid("\(e.id) shape \"\(shape)\" must be box, person or database.")
            }
            guard (e.tags ?? []).count <= Limits.tags, (e.tags ?? []).allSatisfy({ valid($0, limit: Limits.tag) && !$0.contains(",") }) else {
                throw DiagramError.invalid("\(e.id) may have up to \(Limits.tags) tags of at most \(Limits.tag) characters, without commas.")
            }
            guard (e.members ?? []).count <= Limits.members, (e.members ?? []).allSatisfy({ valid($0, limit: Limits.member) }) else {
                throw DiagramError.invalid("\(e.id) may list up to \(Limits.members) members of at most \(Limits.member) characters.")
            }
            guard e.owner.map({ valid($0, limit: Limits.owner) }) ?? true, e.group.map({ valid($0, limit: Limits.group) }) ?? true else {
                throw DiagramError.invalid("\(e.id) owner may have at most \(Limits.owner) characters and group at most \(Limits.group).")
            }
            if let url = e.url, url.count > Limits.url || !(url.hasPrefix("https://") || url.hasPrefix("http://")) {
                throw DiagramError.invalid("\(e.id) url must start with https:// or http:// and have at most \(Limits.url) characters.")
            }
            try check(e.properties, e.id)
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
            guard valid(edge.label, limit: Limits.label), edge.technology.map({ valid($0, limit: Limits.technology) }) ?? true else {
                throw DiagramError.invalid("\(name) (\(edge.from) → \(edge.to)) needs a label of at most \(Limits.label) characters and a technology of at most \(Limits.technology).")
            }
            if let interaction = edge.interaction, !["sync", "async"].contains(interaction) {
                throw DiagramError.invalid("\(name) interaction \"\(interaction)\" must be sync or async.")
            }
            if let uml = edge.uml, !Self.umlKinds.contains(uml) {
                throw DiagramError.invalid("\(name) uml \"\(uml)\" must be one of \(Self.umlKinds.joined(separator: ", ")).")
            }
            try check(edge.properties, name)
        }
        // A relationship has a direction: A → B and B → A are two facts (a request and a callback) and are both drawn.
        var pairs: [String: Int] = [:]
        for (i, edge) in (relationships ?? []).enumerated() {
            try check(edge, "Relationship \(i)") { catalog[$0] != nil }
            if let first = pairs.updateValue(i, forKey: edge.from + "\u{1}" + edge.to) {
                throw DiagramError.invalid("Relationships \(first) and \(i) both go from \(edge.from) to \(edge.to). Combine them into one relationship, for example \"Reads and writes\".")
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
            guard (1...Limits.viewRelationships).contains(view.steps.count) else {
                throw DiagramError.invalid("Dynamic view \(view.id) needs 1 to \(Limits.viewRelationships) steps.")
            }
            for (i, step) in view.steps.enumerated() {
                try check(Relationship(from: step.from, to: step.to, label: step.label, technology: step.technology,
                                       interaction: nil, uml: nil, properties: nil), "Dynamic view \(view.id) step \(i + 1)") { catalog[$0] != nil }
            }
        }
        for deployment in deployments ?? [] {
            guard validID(deployment.id), viewIDs.insert("p:" + deployment.id).inserted, valid(deployment.title, limit: 80),
                  (1...Limits.viewElements).contains(deployment.nodes.count) else {
                throw DiagramError.invalid("Deployment \(deployment.id) needs a unique ID, a title of at most 80 characters and 1 to \(Limits.viewElements) nodes.")
            }
            var nodes: [String: DeploymentNode] = [:]
            for node in deployment.nodes {
                guard validID(node.id), nodes[node.id] == nil, valid(node.name, limit: Limits.name),
                      node.technology.map({ valid($0, limit: Limits.technology) }) ?? true,
                      node.description.map({ valid($0, limit: Limits.description) }) ?? true else {
                    throw DiagramError.invalid("Deployment \(deployment.id) node \(node.id) needs a unique ID, a name, and a technology and description within the limits.")
                }
                if let count = node.count, !(1...Limits.instanceCount).contains(count) {
                    throw DiagramError.invalid("Deployment \(deployment.id) node \(node.id) count must be 1 to \(Limits.instanceCount).")
                }
                try check(node.properties, "Deployment \(deployment.id) node \(node.id)")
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
                for id in node.instances ?? [] where catalog[id] == nil || catalog[id]?.kind == .code {
                    throw DiagramError.invalid("Deployment \(deployment.id) node \(node.id) runs \(id), which is not a person, system, container or component.")
                }
            }
            let deployed = Set(deployment.nodes.flatMap { $0.instances ?? [] })
            for (i, edge) in (deployment.relationships ?? []).enumerated() {
                let name = "Deployment \(deployment.id) relationship \(i)"
                // A node that holds instances or other nodes is drawn as a boundary, which an arrow cannot attach to.
                for ref in [edge.from, edge.to] {
                    if let node = nodes[ref], !Self.isInfrastructure(node, in: deployment) {
                        let inside = (node.instances ?? []) + deployment.nodes.filter { $0.parent == ref }.map(\.id)
                        throw DiagramError.invalid("\(name) (\(edge.from) → \(edge.to)): \(ref) is a deployment node that holds \(inside.joined(separator: ", ")), so it is drawn as a boundary. Connect one of its instances or an infrastructure node (a node with no instances and no child nodes) instead.")
                    }
                    if nodes[ref] != nil && deployed.contains(ref) {
                        throw DiagramError.invalid("\(name) (\(edge.from) → \(edge.to)): \(ref) names both an infrastructure node and a deployed element. Rename the node.")
                    }
                    guard nodes[ref] != nil || deployed.contains(ref) else {
                        throw DiagramError.invalid("\(name) (\(edge.from) → \(edge.to)): \(ref) is neither an infrastructure node nor an element deployed in \(deployment.id). Use an infrastructure node ID or the ID of an element listed in instances.")
                    }
                }
                try check(edge, name) { _ in true }
            }
        }
        try validateDocumentation()
        return catalog
    }

    private func validateDocumentation() throws {
        func fits(_ text: String?, _ limit: Int) -> Bool { (text?.count ?? 0) <= limit }
        guard fits(summary, Limits.summary) else { throw DiagramError.invalid("summary may have at most \(Limits.summary) characters.") }
        guard (assumptions ?? []).count <= Limits.assumptions, (assumptions ?? []).allSatisfy({ !$0.isEmpty && fits($0, Limits.assumption) }) else {
            throw DiagramError.invalid("Give up to \(Limits.assumptions) assumptions of 1 to \(Limits.assumption) characters.")
        }
        var ids = Set<String>()
        guard (decisions ?? []).count <= Limits.decisions else { throw DiagramError.invalid("Give up to \(Limits.decisions) decisions.") }
        for d in decisions ?? [] {
            guard !d.id.isEmpty, d.id.count <= 64, ids.insert(d.id).inserted, !d.title.isEmpty, d.title.count <= 200,
                  [d.context, d.decision, d.consequences, d.date].allSatisfy({ fits($0, Limits.decisionText) }) else {
                throw DiagramError.invalid("Decision \(d.id) needs a unique ID, a title of at most 200 characters and texts of at most \(Limits.decisionText).")
            }
            if let status = d.status, !["proposed", "accepted", "superseded", "deprecated"].contains(status) {
                throw DiagramError.invalid("Decision \(d.id) status must be proposed, accepted, superseded or deprecated.")
            }
        }
        guard (risks ?? []).count <= Limits.risks else { throw DiagramError.invalid("Give up to \(Limits.risks) risks.") }
        for r in risks ?? [] {
            guard !r.title.isEmpty, r.title.count <= 200, fits(r.description, Limits.decisionText), fits(r.recommendation, Limits.decisionText) else {
                throw DiagramError.invalid("Risk \"\(r.title.prefix(40))\" needs a title of at most 200 characters and texts of at most \(Limits.decisionText).")
            }
            if let severity = r.severity, !["low", "medium", "high"].contains(severity) {
                throw DiagramError.invalid("Risk \"\(r.title.prefix(40))\" severity must be low, medium or high.")
            }
        }
        guard (notes ?? []).count <= Limits.notes else { throw DiagramError.invalid("Give up to \(Limits.notes) notes.") }
        var titles = Set<String>()
        for n in notes ?? [] {
            guard !n.title.isEmpty, n.title.count <= 200, titles.insert(n.title).inserted, fits(n.body, Limits.noteBody) else {
                throw DiagramError.invalid("Note \"\(n.title.prefix(40))\" needs a unique title of at most 200 characters and a body of at most \(Limits.noteBody).")
            }
        }
    }
}

import Foundation

/// Text versions of a C4 model. PlantUML and Mermaid are generated from the same view plan as the Excalidraw frames;
/// Structurizr DSL describes the model once and lets Structurizr derive the views; the document format combines every
/// view, catalog, decision, risk and note with the DSL and PlantUML in one Markdown file.
extension C4Model {
    public enum ExportFormat: String, CaseIterable, Sendable {
        case json, structurizr, plantuml, mermaid, document
    }

    public struct ExportedView {
        public let frameID: String
        public let name: String
        public let text: String
    }

    /// A dynamic view as Structurizr accepts it: the scope widened when a step names the scope itself, and every
    /// endpoint lifted to the nearest ancestor that the scope permits.
    struct DynamicExport {
        let view: DynamicView
        let scope: String
        let steps: [(from: String, to: String, label: String, technology: String?)]
        let notes: [String]
    }

    // MARK: Structurizr DSL

    public func structurizr() throws -> String {
        let plans = try plan()
        let catalog = try validatedCatalog()
        let children = Dictionary(grouping: elements, by: \.parent)
        let edges = relationships ?? []
        let dynamics = try dynamicExports(catalog)
        var out = ["workspace \(Self.dsl(title)) \(Self.dsl(summary.map { Self.excerpt($0, 1000) } ?? "")) {", "    !identifiers flat", "    model {"]

        func tags(_ e: Entity) -> [String] {
            (e.tags ?? []) + (e.external == true ? ["External"] : []) + (e.shape == "database" ? ["Database"] : [])
        }
        func properties(_ values: [(String, String)], _ pad: String) -> [String] {
            guard !values.isEmpty else { return [] }
            return ["\(pad)properties {"] + values.map { "\(pad)    \(Self.dsl($0.0)) \(Self.dsl($0.1))" } + ["\(pad)}"]
        }
        // Structurizr has no code level, so code elements and their relationships become properties of their component.
        func codeProperties(_ component: Entity) -> [(String, String)] {
            let codes = (children[component.id] ?? []).filter { $0.kind == .code }
            var values = codes.map { code -> (String, String) in
                var text = "\(code.name) [\(code.technology ?? "code")]: \(code.description)"
                if let members = code.members, !members.isEmpty { text += " | members: " + members.joined(separator: "; ") }
                return ("code." + code.id, text)
            }
            let ids = Set(codes.map(\.id))
            for (n, edge) in edges.enumerated() where ids.contains(edge.from) {
                values.append(("code.relationship.\(n)", "\(edge.from) \(edge.uml ?? "uses") \(edge.to): \(edge.label)"))
            }
            return values
        }
        func emit(_ e: Entity, _ depth: Int) {
            let pad = String(repeating: "    ", count: depth)
            let tagList = Self.dsl(tags(e).joined(separator: ","))
            let head: String
            switch e.kind {
            case .person: head = "\(e.id) = person \(Self.dsl(e.name)) \(Self.dsl(e.description)) \(tagList)"
            case .system: head = "\(e.id) = softwareSystem \(Self.dsl(e.name)) \(Self.dsl(e.description)) \(tagList)"
            case .container: head = "\(e.id) = container \(Self.dsl(e.name)) \(Self.dsl(e.description)) \(Self.dsl(e.technology ?? "")) \(tagList)"
            case .component: head = "\(e.id) = component \(Self.dsl(e.name)) \(Self.dsl(e.description)) \(Self.dsl(e.technology ?? "")) \(tagList)"
            case .code: return
            }
            var body: [String] = []
            if let url = e.url { body.append("\(pad)    url \(Self.dsl(url))") }
            var values: [(String, String)] = []
            if [.person, .system].contains(e.kind), let technology = e.technology { values.append(("technology", technology)) }
            if let owner = e.owner { values.append(("owner", owner)) }
            values += (e.properties ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            if e.kind == .component { values += codeProperties(e) }
            body += properties(values, pad + "    ")
            var kids: [String] = []
            let saved = out
            out = []
            emitGroups((children[e.id] ?? []).filter { $0.kind != .code }, depth + 1)
            kids = out
            out = saved
            if body.isEmpty && kids.isEmpty { out.append(pad + head); return }
            out.append(pad + head + " {")
            out += body + kids
            out.append(pad + "}")
        }
        func emitGroups(_ siblings: [Entity], _ depth: Int) {
            var order: [String?] = []
            for e in siblings where !order.contains(e.group) { order.append(e.group) }
            for group in order {
                let members = siblings.filter { $0.group == group }
                guard let group else { members.forEach { emit($0, depth) }; continue }
                let pad = String(repeating: "    ", count: depth)
                out.append("\(pad)group \(Self.dsl(group)) {")
                members.forEach { emit($0, depth + 1) }
                out.append(pad + "}")
            }
        }
        emitGroups(elements.filter { $0.parent == nil }, 2)

        func relationship(_ from: String, _ to: String, _ label: String, _ technology: String?, _ tag: String, _ values: [String: String]?) {
            let line = "        \(from) -> \(to) \(Self.dsl(label)) \(Self.dsl(technology ?? "")) \(Self.dsl(tag))"
            let extra = (values ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            if extra.isEmpty { out.append(line); return }
            out.append(line + " {")
            out += properties(extra, "            ")
            out.append("        }")
        }
        for edge in edges where catalog[edge.from]?.kind != .code && catalog[edge.to]?.kind != .code {
            relationship(edge.from, edge.to, edge.label, edge.technology, edge.interaction == "async" ? "Async" : "Sync", edge.properties)
        }
        // A dynamic view may only show relationships that exist (directly or implied by their children) in the model.
        func lineage(_ id: String) -> [String] {
            var chain = [id], current = catalog[id]?.parent
            while let parent = current { chain.append(parent); current = catalog[parent]?.parent }
            return chain
        }
        var known = Set<String>()
        for edge in edges { for a in lineage(edge.from) { for b in lineage(edge.to) { known.insert(a + ">" + b) } } }
        for dynamic in dynamics {
            for step in dynamic.steps where !known.contains(step.from + ">" + step.to) {
                known.insert(step.from + ">" + step.to)
                relationship(step.from, step.to, step.label, step.technology, "Dynamic", nil)
            }
        }

        for deployment in deployments ?? [] {
            out.append("        deploymentEnvironment \(Self.dsl(deployment.title)) {")
            var instanceIDs: [String: [String]] = [:]
            func node(_ n: DeploymentNode, _ depth: Int) {
                let pad = String(repeating: "    ", count: depth)
                let ident = Self.identifier("\(deployment.id)_\(n.id)")
                let values = (n.properties ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
                if Self.isInfrastructure(n, in: deployment) {
                    let head = "\(pad)\(ident) = infrastructureNode \(Self.dsl(n.name)) \(Self.dsl(n.description ?? "")) \(Self.dsl(n.technology ?? ""))"
                    if values.isEmpty { out.append(head) } else { out.append(head + " {"); out += properties(values, pad + "    "); out.append(pad + "}") }
                    return
                }
                let count = (n.count ?? 1) > 1 ? " \"\" \(n.count ?? 1)" : ""
                out.append("\(pad)\(ident) = deploymentNode \(Self.dsl(n.name)) \(Self.dsl(n.description ?? "")) \(Self.dsl(n.technology ?? ""))\(count) {")
                out += properties(values, pad + "    ")
                for id in n.instances ?? [] {
                    let instance = Self.identifier("\(deployment.id)_\(n.id)_\(id)")
                    switch catalog[id]?.kind {
                    case .container?:
                        out.append("\(pad)    \(instance) = containerInstance \(id)")
                        instanceIDs[id, default: []].append(instance)
                    case .system?:
                        out.append("\(pad)    \(instance) = softwareSystemInstance \(id)")
                        instanceIDs[id, default: []].append(instance)
                    default:
                        out.append("\(pad)    // \(id) is a \(catalog[id]?.kind.rawValue ?? "missing element"); Structurizr deploys only containers and software systems, so it appears in the Excalidraw, PlantUML and Mermaid deployment views only")
                    }
                }
                for child in deployment.nodes where child.parent == n.id { node(child, depth + 1) }
                out.append(pad + "}")
            }
            for n in deployment.nodes where n.parent == nil { node(n, 3) }
            for edge in deployment.relationships ?? [] {
                func refs(_ ref: String) -> [String] {
                    deployment.nodes.contains { $0.id == ref } ? [Self.identifier("\(deployment.id)_\(ref)")] : instanceIDs[ref] ?? []
                }
                let froms = refs(edge.from), tos = refs(edge.to)
                if froms.isEmpty || tos.isEmpty {
                    out.append("            // \(edge.from) → \(edge.to) (\(edge.label)) joins an element Structurizr cannot deploy")
                }
                for from in froms { for to in tos {
                    out.append("            \(from) -> \(to) \(Self.dsl(edge.label)) \(Self.dsl(edge.technology ?? "")) \(Self.dsl(edge.interaction == "async" ? "Async" : "Sync"))")
                } }
            }
            out.append("        }")
        }
        out += ["    }", "    views {"]
        for plan in plans {
            let key = Self.dsl(plan.view.frameID.replacingOccurrences(of: ":", with: "_"))
            let name = Self.dsl(plan.view.name)
            switch plan.view.level {
            case "landscape": out.append("        systemLandscape \(key) \(name) {\n            include *\n            autoLayout lr\n        }")
            case "context":
                let extra = plan.boxes.filter(\.indirect).compactMap(\.entity).map { "\n            include \($0)" }.joined()
                out.append("        systemContext \(plan.view.scope) \(key) \(name) {\n            include *\(extra)\n            autoLayout lr\n        }")
            case "container": out.append("        container \(plan.view.scope) \(key) \(name) {\n            include *\n            autoLayout lr\n        }")
            case "component": out.append("        component \(plan.view.scope) \(key) \(name) {\n            include *\n            autoLayout lr\n        }")
            case "code": out.append("        // \(plan.view.name): Structurizr has no code views; see the code.* properties of component \(plan.view.scope)")
            case "dynamic":
                guard let export = dynamics.first(where: { "c4:dynamic:\($0.view.id)" == plan.view.frameID }) else { continue }
                out.append("        dynamic \(export.scope) \(key) \(name) {")
                out += export.notes.map { "            // " + $0 }
                for step in export.steps {
                    out.append("            \(step.from) -> \(step.to) \(Self.dsl(step.label))" + (step.technology.map { " " + Self.dsl($0) } ?? ""))
                }
                out.append("            autoLayout lr\n        }")
            case "deployment":
                guard let deployment = deployments?.first(where: { "c4:deployment:\($0.id)" == plan.view.frameID }) else { continue }
                out.append("        deployment * \(Self.dsl(deployment.title)) \(key) \(name) {\n            include *\n            autoLayout lr\n        }")
            default: continue
            }
        }
        out.append("""
                styles {
                    element "Person" {
                        shape Person
                        background #08427b
                        color #ffffff
                    }
                    element "Software System" {
                        background #1168bd
                        color #ffffff
                    }
                    element "Container" {
                        background #438dd5
                        color #ffffff
                    }
                    element "Component" {
                        background #85bbf0
                        color #000000
                    }
                    element "External" {
                        background #999999
                        color #ffffff
                    }
                    element "Database" {
                        shape Cylinder
                    }
                    relationship "Async" {
                        dashed true
                    }
                    relationship "Sync" {
                        dashed false
                    }
                    relationship "Dynamic" {
                        dashed true
                    }
                }
            }
        }
        """)
        return out.joined(separator: "\n") + "\n"
    }

    /// Structurizr permits, in a dynamic view scoped to `*`, people and software systems; to a software system, people,
    /// other software systems and its own containers; to a container, people, software systems, other containers and
    /// its own components. A view never holds an element together with its parent.
    func dynamicExports(_ catalog: [String: Entity]) throws -> [DynamicExport] {
        func permitted(_ e: Entity, scope: Entity?) -> Bool {
            switch (scope?.kind, e.kind) {
            case (_, .person): true
            case (nil, .system): true
            case (nil, _): false
            case (.system?, .system): e.id != scope?.id
            case (.system?, .container): e.parent == scope?.id
            case (.system?, _): false
            case (.container?, .system): true
            case (.container?, .container): e.id != scope?.id
            case (.container?, .component): e.parent == scope?.id
            default: false
            }
        }
        func lift(_ id: String, scope: Entity?) throws -> String {
            var current = try Self.entity(id, in: catalog)
            while !permitted(current, scope: scope), let parent = current.parent {
                current = try Self.entity(parent, in: catalog)
            }
            return current.id
        }
        return try (dynamicViews ?? []).map { view in
            var scope = try view.scope.map { try Self.entity($0, in: catalog) }
            var notes: [String] = []
            // A step that names the scope itself needs the next wider scope.
            while let current = scope, view.steps.contains(where: { $0.from == current.id || $0.to == current.id }) {
                notes.append("scope widened from \(current.id) because a step names it")
                scope = try current.parent.map { try Self.entity($0, in: catalog) }
            }
            var steps: [(from: String, to: String, label: String, technology: String?)] = []
            var lifted: [(Int, String, String)] = []
            for (n, step) in view.steps.enumerated() {
                lifted.append((n, try lift(step.from, scope: scope), try lift(step.to, scope: scope)))
            }
            // Never show an element and its parent together: keep the parent.
            let shown = Set(lifted.flatMap { [$0.1, $0.2] })
            func top(_ id: String) -> String {
                var current = id
                while let parent = catalog[current]?.parent, shown.contains(parent) { current = parent }
                return current
            }
            for (n, from, to) in lifted {
                let step = view.steps[n]
                let a = top(from), b = top(to)
                if a != step.from || b != step.to { notes.append("step \(n + 1) \(step.from) → \(step.to) drawn as \(a) → \(b)") }
                guard a != b, !isAncestor(a, of: b, catalog: catalog), !isAncestor(b, of: a, catalog: catalog) else {
                    notes.append("step \(n + 1) \(step.from) → \(step.to) is inside \(a) at this scope and is left out")
                    continue
                }
                steps.append((a, b, step.label, step.technology))
            }
            return DynamicExport(view: view, scope: scope?.id ?? "*", steps: steps, notes: notes)
        }
    }

    // MARK: PlantUML and Mermaid

    public func plantuml() throws -> [ExportedView] {
        try plan().map { plan in ExportedView(frameID: plan.view.frameID, name: plan.view.name, text: Self.plantuml(plan)) }
    }

    public func mermaid() throws -> [ExportedView] {
        try plan().map { plan in ExportedView(frameID: plan.view.frameID, name: plan.view.name, text: Self.mermaid(plan)) }
    }

    /// One Markdown document with a key line and a Mermaid block per view.
    public func mermaidMarkdown() throws -> String {
        var out = ["# \(title)", ""]
        for (plan, view) in zip(try plan(), try mermaid()) {
            out += ["## \(view.name)", "", Self.key(for: plan), "", "```mermaid", view.text, "```", ""]
        }
        return out.joined(separator: "\n")
    }

    /// The notation of one view, for the formats that cannot draw a key inside the diagram.
    static func key(for plan: Plan) -> String {
        if plan.view.level == "code" {
            return "Key: `..|>` implements, `--|>` extends, `*--` composes, `o--` aggregates, `..>` depends on, `-->` uses; `+` public, `-` private, `~` internal."
        }
        var parts = ["Key: plain macro = in scope", "`_Ext` = outside this view's scope or external"]
        if plan.boxes.contains(where: { $0.role == .person }) { parts.insert("`Person` = person", at: 1) }
        if plan.boxes.contains(where: \.cylinder) { parts.append("`Db` = data store") }
        if plan.scopeCaption != nil { parts.append("`\(plan.view.level == "container" ? "System_Boundary" : "Container_Boundary")` = the view's own elements") }
        if !plan.boundaries.isEmpty { parts.append("`Deployment_Node` = deployment node (×N = identical nodes)") }
        if plan.boxes.contains(where: \.indirect) { parts.append("indirect neighbours are related through another neighbour") }
        parts.append(plan.view.level == "dynamic" ? "relationships are numbered steps `label` [technology]" : "relationships read `label` [technology]")
        if plan.arrows.contains(where: \.async) { parts.append("`(async)` = asynchronous") }
        return parts.joined(separator: "; ") + "."
    }

    static func plantuml(_ plan: Plan) -> String {
        let id = identifiers(plan)
        if plan.view.level == "code" { return plantumlClasses(plan, id) }
        let include = plan.view.level == "deployment" ? "C4_Deployment" : plan.view.level == "dynamic" ? "C4_Dynamic" : "C4_Component"
        var out = ["@startuml", "!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/\(include).puml",
                   "LAYOUT_LEFT_RIGHT()", "title \(plantText(plan.view.name))", "AddRelTag(\"async\", $lineStyle = DashedLine())",
                   "AddElementTag(\"indirect\", $borderStyle = DashedLine(), $legendText = \"indirect neighbour\")"]
        func element(_ box: Box) -> String {
            let text = macro(box)
            return box.indirect ? String(text.dropLast()) + ", $tags=\"indirect\")" : text
        }
        func macro(_ box: Box) -> String {
            let ext = box.role == .outside ? "_Ext" : ""
            let tech = plantQuote(box.technology ?? ""), desc = plantQuote(box.description), name = plantQuote(box.name)
            let key = id[box.key] ?? identifier(box.key)
            switch box.kind {
            case "Person": return "Person\(ext)(\(key), \(name), \(desc))"
            case "Software System": return "System\(box.cylinder ? "Db" : "")\(ext)(\(key), \(name), \(desc))"
            case "Container": return "Container\(box.cylinder ? "Db" : "")\(ext)(\(key), \(name), \(tech), \(desc))"
            case "Infrastructure node": return "Node(\(key), \(name), \(tech), \(desc))"
            default: return "Component\(box.cylinder ? "Db" : "")\(ext)(\(key), \(name), \(tech), \(desc))"
            }
        }
        if plan.view.level == "deployment" {
            func emit(_ parent: String?, _ depth: Int) {
                let pad = String(repeating: "  ", count: depth)
                for box in plan.boxes where box.parentBoundary == parent { out.append(pad + element(box)) }
                for b in plan.boundaries where b.parent == parent {
                    out.append("\(pad)Deployment_Node(\(identifier(b.key)), \(plantQuote(b.name + times(b.count))), \(plantQuote(b.technology ?? "")), \(plantQuote(b.description ?? ""))) {")
                    emit(b.key, depth + 1)
                    out.append(pad + "}")
                }
            }
            emit(nil, 0)
        } else if plan.scopeCaption != nil {
            for box in plan.boxes where !box.member { out.append(element(box)) }
            out.append("\(plan.view.level == "container" ? "System_Boundary" : "Container_Boundary")(boundary, \(plantQuote(plan.scopeCaption?.components(separatedBy: "\n").first ?? plan.view.name))) {")
            for box in plan.boxes where box.member { out.append("  " + element(box)) }
            out.append("}")
        } else {
            for box in plan.boxes { out.append(element(box)) }
        }
        for arrow in plan.arrows {
            out.append("Rel(\(id[arrow.from] ?? identifier(arrow.from)), \(id[arrow.to] ?? identifier(arrow.to)), \(plantQuote(arrow.label)), \(plantQuote(arrow.technology ?? ""))\(arrow.async ? ", $tags=\"async\"" : ""))")
        }
        out += ["SHOW_LEGEND()", "@enduml"]
        return out.joined(separator: "\n") + "\n"
    }

    static func plantumlClasses(_ plan: Plan, _ id: [String: String]) -> String {
        var out = ["@startuml", "title \(plantText(plan.view.name))", "skinparam classAttributeIconSize 0"]
        for box in plan.boxes {
            let stereotype = box.technology.map { " <<\(plantText($0))>>" } ?? ""
            out.append("class \"\(plantText(box.name))\" as \(id[box.key] ?? identifier(box.key))\(stereotype) {")
            for member in box.members ?? [] { out.append("  " + member.replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")) }
            out.append("}")
        }
        for arrow in plan.arrows {
            out.append("\(id[arrow.from] ?? identifier(arrow.from)) \(umlLink(arrow)) \(id[arrow.to] ?? identifier(arrow.to)) : \(plantText(arrow.label))")
        }
        out += ["legend right", "  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses", "endlegend", "@enduml"]
        return out.joined(separator: "\n") + "\n"
    }

    static func umlLink(_ arrow: Arrow) -> String {
        switch arrow.uml {
        case "implements": "..|>"
        case "extends": "--|>"
        case "composes": "*--"
        case "aggregates": "o--"
        case "depends": "..>"
        default: arrow.async ? "..>" : "-->"
        }
    }

    static func mermaid(_ plan: Plan) -> String {
        let id = identifiers(plan)
        if plan.view.level == "code" {
            var out = ["classDiagram"]
            for box in plan.boxes {
                out.append("class \(id[box.key] ?? identifier(box.key))[\"\(mermaidText(box.name))\"] {")
                if let tech = box.technology { out.append("  <<\(mermaidText(tech))>>") }
                for member in box.members ?? [] {
                    out.append("  " + mermaidText(member).replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")"))
                }
                out.append("}")
            }
            for arrow in plan.arrows {
                out.append("\(id[arrow.from] ?? identifier(arrow.from)) \(umlLink(arrow)) \(id[arrow.to] ?? identifier(arrow.to)) : \(mermaidText(arrow.label))")
            }
            return out.joined(separator: "\n")
        }
        let header: String
        switch plan.view.level {
        case "container": header = "C4Container"
        case "component": header = "C4Component"
        case "dynamic": header = "C4Dynamic"
        case "deployment": header = "C4Deployment"
        default: header = "C4Context"
        }
        var out = [header, "title \(mermaidText(plan.view.name))"]
        func element(_ box: Box) -> String {
            let ext = box.role == .outside ? "_Ext" : ""
            let name = mermaidQuote(box.name), desc = mermaidQuote(box.description), tech = mermaidQuote(box.technology ?? "")
            let key = id[box.key] ?? identifier(box.key)
            switch box.kind {
            case "Person": return "Person\(ext)(\(key), \(name), \(desc))"
            case "Software System": return "System\(box.cylinder ? "Db" : "")\(ext)(\(key), \(name), \(desc))"
            case "Container": return "Container\(box.cylinder ? "Db" : "")\(ext)(\(key), \(name), \(tech), \(desc))"
            case "Infrastructure node": return "Deployment_Node(\(key), \(name), \(tech))"
            default: return "Component\(box.cylinder ? "Db" : "")\(ext)(\(key), \(name), \(tech), \(desc))"
            }
        }
        if plan.view.level == "deployment" {
            func emit(_ parent: String?, _ depth: Int) {
                let pad = String(repeating: "  ", count: depth)
                for box in plan.boxes where box.parentBoundary == parent { out.append(pad + element(box)) }
                for b in plan.boundaries where b.parent == parent {
                    out.append("\(pad)Deployment_Node(\(identifier(b.key)), \(mermaidQuote(b.name + times(b.count))), \(mermaidQuote(b.technology ?? ""))) {")
                    emit(b.key, depth + 1)
                    out.append(pad + "}")
                }
            }
            emit(nil, 0)
        } else if plan.scopeCaption != nil {
            for box in plan.boxes where !box.member { out.append(element(box)) }
            out.append("\(plan.view.level == "container" ? "System_Boundary" : "Container_Boundary")(boundary, \(mermaidQuote(plan.scopeCaption?.components(separatedBy: "\n").first ?? plan.view.name))) {")
            for box in plan.boxes where box.member { out.append("  " + element(box)) }
            out.append("}")
        } else {
            for box in plan.boxes { out.append(element(box)) }
        }
        for arrow in plan.arrows {
            let tech = (arrow.technology ?? "") + (arrow.async ? " (async)" : "")
            out.append("Rel(\(id[arrow.from] ?? identifier(arrow.from)), \(id[arrow.to] ?? identifier(arrow.to)), \(mermaidQuote(arrow.label)), \(mermaidQuote(tech)))")
        }
        out.append("UpdateLayoutConfig($c4ShapeInRow=\"4\", $c4BoundaryInRow=\"1\")")
        return out.joined(separator: "\n")
    }

    // MARK: Text helpers

    static func identifiers(_ plan: Plan) -> [String: String] {
        var used = Set<String>(), result: [String: String] = [:]
        for box in plan.boxes {
            var name = identifier(box.entity.map { box.key.hasPrefix("i:") ? box.key : $0 } ?? box.key)
            while !used.insert(name).inserted { name += "_" }
            result[box.key] = name
        }
        return result
    }

    static func identifier(_ text: String) -> String {
        let mapped = String(text.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
        return mapped.first?.isNumber == true ? "_" + mapped : mapped
    }

    /// A Structurizr DSL string: everything is kept except the double quote that would end it and line breaks.
    static func dsl(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ") + "\""
    }

    /// PlantUML text: angle brackets become character references so they print instead of starting markup.
    static func plantText(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "<", with: "&#60;").replacingOccurrences(of: ">", with: "&#62;")
    }

    static func plantQuote(_ text: String) -> String { "\"" + plantText(text) + "\"" }

    /// Mermaid text: characters with a meaning in Mermaid become its entity codes, which it prints as the character.
    static func mermaidText(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "\n", "\r", "\r\n": out += " "
            case "#": out += "#35;"
            case "\"": out += "#quot;"
            case "<": out += "#lt;"
            case ">": out += "#gt;"
            case ";": out += "#59;"
            default: out.append(character)
            }
        }
        return out
    }

    static func mermaidQuote(_ text: String) -> String { "\"" + mermaidText(text) + "\"" }
}

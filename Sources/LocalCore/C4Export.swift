import Foundation

/// Text versions of a C4 model. PlantUML and Mermaid are generated from the same view plan as the Excalidraw frames;
/// Structurizr DSL describes the model once and lets Structurizr derive the views.
extension C4Model {
    public enum ExportFormat: String, CaseIterable, Sendable {
        case json, structurizr, plantuml, mermaid
    }

    public struct ExportedView {
        public let frameID: String
        public let name: String
        public let text: String
    }

    public func structurizr() throws -> String {
        let plans = try plan()
        let catalog = try validatedCatalog()
        let children = Dictionary(grouping: elements, by: \.parent)
        var out = ["workspace \(Self.quote(title)) {", "    !identifiers flat", "    model {"]
        func tags(_ e: Entity) -> [String] {
            (e.tags ?? []) + (e.external == true ? ["External"] : []) + (e.shape == "database" ? ["Database"] : [])
        }
        func emit(_ e: Entity, _ depth: Int) {
            let pad = String(repeating: "    ", count: depth)
            let tagList = Self.quote(tags(e).joined(separator: ","))
            let head: String
            switch e.kind {
            case .person: head = "\(e.id) = person \(Self.quote(e.name)) \(Self.quote(e.description)) \(tagList)"
            case .system: head = "\(e.id) = softwareSystem \(Self.quote(e.name)) \(Self.quote(e.description)) \(tagList)"
            case .container: head = "\(e.id) = container \(Self.quote(e.name)) \(Self.quote(e.description)) \(Self.quote(e.technology ?? "")) \(tagList)"
            case .component: head = "\(e.id) = component \(Self.quote(e.name)) \(Self.quote(e.description)) \(Self.quote(e.technology ?? "")) \(tagList)"
            case .code: out.append("\(pad)// code element \(e.id) (\(e.name)) is shown only in the PlantUML and Mermaid class diagrams"); return
            }
            let kids = (children[e.id] ?? []).filter { $0.kind != .code }
            let technology = [.person, .system].contains(e.kind) ? e.technology : nil
            if kids.isEmpty && technology == nil { out.append(pad + head); return }
            out.append(pad + head + " {")
            if let technology { out.append("\(pad)    properties {\n\(pad)        \"technology\" \(Self.quote(technology))\n\(pad)    }") }
            for kid in kids { emit(kid, depth + 1) }
            out.append(pad + "}")
        }
        for e in elements where e.parent == nil { emit(e, 2) }
        var pairs = Set<String>()
        for edge in relationships ?? [] where catalog[edge.from]!.kind != .code && catalog[edge.to]!.kind != .code {
            pairs.insert(edge.from + ">" + edge.to)
            out.append("        \(edge.from) -> \(edge.to) \(Self.quote(edge.label)) \(Self.quote(edge.technology ?? "")) \(Self.quote(edge.interaction == "async" ? "Async" : "Sync"))")
        }
        // Structurizr dynamic views may only use relationships that exist in the model.
        for view in dynamicViews ?? [] {
            for step in view.steps where !pairs.contains(step.from + ">" + step.to) && catalog[step.from]!.kind != .code && catalog[step.to]!.kind != .code {
                pairs.insert(step.from + ">" + step.to)
                out.append("        \(step.from) -> \(step.to) \(Self.quote(step.label)) \(Self.quote(step.technology ?? "")) \"Dynamic\"")
            }
        }
        for deployment in deployments ?? [] {
            out.append("        deploymentEnvironment \(Self.quote(deployment.title)) {")
            let nested = Set(deployment.nodes.compactMap(\.parent))
            func node(_ n: DeploymentNode, _ depth: Int) {
                let pad = String(repeating: "    ", count: depth)
                let ident = Self.identifier("\(deployment.id)_\(n.id)")
                let instances = n.instances ?? []
                if instances.isEmpty && !nested.contains(n.id) {
                    out.append("\(pad)\(ident) = infrastructureNode \(Self.quote(n.name)) \(Self.quote(n.description ?? "")) \(Self.quote(n.technology ?? ""))")
                    return
                }
                out.append("\(pad)\(ident) = deploymentNode \(Self.quote(n.name)) \(Self.quote(n.description ?? "")) \(Self.quote(n.technology ?? "")) {")
                for id in instances {
                    switch catalog[id]!.kind {
                    case .container: out.append("\(pad)    containerInstance \(id)")
                    case .system: out.append("\(pad)    softwareSystemInstance \(id)")
                    default: out.append("\(pad)    // \(id) is a \(catalog[id]!.kind.rawValue); Structurizr deploys only containers and systems")
                    }
                }
                for child in deployment.nodes where child.parent == n.id { node(child, depth + 1) }
                out.append(pad + "}")
            }
            for n in deployment.nodes where n.parent == nil { node(n, 3) }
            for edge in deployment.relationships ?? [] {
                let ids = [edge.from, edge.to].map { ref in
                    deployment.nodes.contains { $0.id == ref } ? Self.identifier("\(deployment.id)_\(ref)") : nil
                }
                guard let from = ids[0], let to = ids[1] else { continue }
                out.append("            \(from) -> \(to) \(Self.quote(edge.label)) \(Self.quote(edge.technology ?? ""))")
            }
            out.append("        }")
        }
        out += ["    }", "    views {"]
        for plan in plans {
            let key = Self.quote(plan.view.frameID.replacingOccurrences(of: ":", with: "_"))
            let name = Self.quote(plan.view.name)
            switch plan.view.level {
            case "landscape": out.append("        systemLandscape \(key) \(name) {\n            include *\n            autoLayout lr\n        }")
            case "context":
                let extra = plan.boxes.filter(\.indirect).compactMap(\.entity).map { "\n            include \($0)" }.joined()
                out.append("        systemContext \(plan.view.scope) \(key) \(name) {\n            include *\(extra)\n            autoLayout lr\n        }")
            case "container": out.append("        container \(plan.view.scope) \(key) \(name) {\n            include *\n            autoLayout lr\n        }")
            case "component": out.append("        component \(plan.view.scope) \(key) \(name) {\n            include *\n            autoLayout lr\n        }")
            case "dynamic":
                guard let view = dynamicViews?.first(where: { "c4:dynamic:\($0.id)" == plan.view.frameID }) else { continue }
                let scope = view.scope ?? "*"
                out.append("        dynamic \(scope) \(key) \(name) {")
                for step in view.steps where catalog[step.from]!.kind != .code && catalog[step.to]!.kind != .code {
                    out.append("            \(step.from) -> \(step.to) \(Self.quote(step.label))")
                }
                out.append("            autoLayout lr\n        }")
            case "deployment":
                guard let deployment = deployments?.first(where: { "c4:deployment:\($0.id)" == plan.view.frameID }) else { continue }
                out.append("        deployment * \(Self.quote(deployment.title)) \(key) \(name) {\n            include *\n            autoLayout lr\n        }")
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
                }
            }
        }
        """)
        return out.joined(separator: "\n") + "\n"
    }

    public func plantuml() throws -> [ExportedView] {
        try plan().map { plan in ExportedView(frameID: plan.view.frameID, name: plan.view.name, text: Self.plantuml(plan)) }
    }

    public func mermaid() throws -> [ExportedView] {
        try plan().map { plan in ExportedView(frameID: plan.view.frameID, name: plan.view.name, text: Self.mermaid(plan)) }
    }

    /// One Markdown document with a key line and a Mermaid block per view.
    public func mermaidMarkdown() throws -> String {
        var out = ["# \(title)", "",
                   "Key: Person = actor; in-scope elements use the plain macro, outside ones the `_Ext` macro; `Db` = data store; "
                   + "relationships read `label` with `[technology]`, and asynchronous ones say `(async)`.", ""]
        for view in try mermaid() { out += ["## \(view.name)", "", "```mermaid", view.text, "```", ""] }
        return out.joined(separator: "\n")
    }

    // MARK: PlantUML

    static func plantuml(_ plan: Plan) -> String {
        let id = identifiers(plan)
        if plan.view.level == "code" { return plantumlClasses(plan, id) }
        let include = plan.view.level == "deployment" ? "C4_Deployment" : "C4_Component"
        var out = ["@startuml", "!include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/\(include).puml",
                   "LAYOUT_LEFT_RIGHT()", "title \(clean(plan.view.name))", "AddRelTag(\"async\", $lineStyle = DashedLine())",
                   "AddElementTag(\"indirect\", $borderStyle = DashedLine(), $legendText = \"indirect neighbour\")"]
        func element(_ box: Box) -> String {
            let text = macro(box)
            return box.indirect ? String(text.dropLast()) + ", $tags=\"indirect\")" : text
        }
        func macro(_ box: Box) -> String {
            let ext = box.role == .outside ? "_Ext" : ""
            let tech = quote(box.technology ?? ""), desc = quote(box.description), name = quote(box.name)
            switch box.kind {
            case "Person": return "Person\(ext)(\(id[box.key]!), \(name), \(desc))"
            case "Software System": return "System\(box.cylinder ? "Db" : "")\(ext)(\(id[box.key]!), \(name), \(desc))"
            case "Container": return "Container\(box.cylinder ? "Db" : "")\(ext)(\(id[box.key]!), \(name), \(tech), \(desc))"
            case "Infrastructure node": return "Node(\(id[box.key]!), \(name), \(tech), \(desc))"
            default: return "Component\(box.cylinder ? "Db" : "")\(ext)(\(id[box.key]!), \(name), \(tech), \(desc))"
            }
        }
        if plan.view.level == "deployment" {
            func emit(_ parent: String?, _ depth: Int) {
                let pad = String(repeating: "  ", count: depth)
                for box in plan.boxes where box.parentBoundary == parent { out.append(pad + element(box)) }
                for b in plan.boundaries where b.parent == parent {
                    out.append("\(pad)Deployment_Node(\(identifier(b.key)), \(quote(b.name)), \(quote(b.technology ?? "")), \(quote(b.description ?? ""))) {")
                    emit(b.key, depth + 1)
                    out.append(pad + "}")
                }
            }
            emit(nil, 0)
        } else if ["container", "component"].contains(plan.view.level) {
            for box in plan.boxes where box.role != .inScope { out.append(element(box)) }
            out.append("\(plan.view.level == "container" ? "System_Boundary" : "Container_Boundary")(boundary, \(quote(plan.view.name))) {")
            for box in plan.boxes where box.role == .inScope { out.append("  " + element(box)) }
            out.append("}")
        } else {
            for box in plan.boxes { out.append(element(box)) }
        }
        for arrow in plan.arrows {
            out.append("Rel(\(id[arrow.from]!), \(id[arrow.to]!), \(quote(arrow.label)), \(quote(arrow.technology ?? ""))\(arrow.async ? ", $tags=\"async\"" : ""))")
        }
        out += ["SHOW_LEGEND()", "@enduml"]
        return out.joined(separator: "\n") + "\n"
    }

    static func plantumlClasses(_ plan: Plan, _ id: [String: String]) -> String {
        var out = ["@startuml", "title \(clean(plan.view.name))", "skinparam classAttributeIconSize 0"]
        for box in plan.boxes {
            let stereotype = box.technology.map { " <<\(clean($0))>>" } ?? ""
            out.append("class \"\(clean(box.name))\" as \(id[box.key]!)\(stereotype) {")
            for member in box.members ?? [] { out.append("  " + member.replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")) }
            out.append("}")
        }
        for arrow in plan.arrows {
            let link: String
            switch arrow.uml {
            case "implements": link = "..|>"
            case "extends": link = "--|>"
            case "composes": link = "*--"
            case "aggregates": link = "o--"
            case "depends": link = "..>"
            default: link = arrow.async ? "..>" : "-->"
            }
            out.append("\(id[arrow.from]!) \(link) \(id[arrow.to]!) : \(clean(arrow.label))")
        }
        out += ["legend right", "  ..|> implements, --|> extends, *-- composes, o-- aggregates, ..> depends or async, --> uses", "endlegend", "@enduml"]
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: Mermaid

    static func mermaid(_ plan: Plan) -> String {
        let id = identifiers(plan)
        if plan.view.level == "code" {
            var out = ["classDiagram"]
            for box in plan.boxes {
                out.append("class \(id[box.key]!)[\"\(clean(box.name))\"] {")
                if let tech = box.technology { out.append("  <<\(clean(tech))>>") }
                for member in box.members ?? [] { out.append("  " + clean(member).replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")) }
                out.append("}")
            }
            for arrow in plan.arrows {
                let link: String
                switch arrow.uml {
                case "implements": link = "..|>"
                case "extends": link = "--|>"
                case "composes": link = "*--"
                case "aggregates": link = "o--"
                case "depends": link = "..>"
                default: link = "-->"
                }
                out.append("\(id[arrow.from]!) \(link) \(id[arrow.to]!) : \(clean(arrow.label))")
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
        var out = [header, "title \(clean(plan.view.name))"]
        func element(_ box: Box) -> String {
            let ext = box.role == .outside ? "_Ext" : ""
            let name = quote(box.name, mermaid: true), desc = quote(box.description, mermaid: true), tech = quote(box.technology ?? "", mermaid: true)
            switch box.kind {
            case "Person": return "Person\(ext)(\(id[box.key]!), \(name), \(desc))"
            case "Software System": return "System\(box.cylinder ? "Db" : "")\(ext)(\(id[box.key]!), \(name), \(desc))"
            case "Container": return "Container\(box.cylinder ? "Db" : "")\(ext)(\(id[box.key]!), \(name), \(tech), \(desc))"
            case "Infrastructure node": return "Deployment_Node(\(id[box.key]!), \(name), \(tech))"
            default: return "Component\(box.cylinder ? "Db" : "")\(ext)(\(id[box.key]!), \(name), \(tech), \(desc))"
            }
        }
        if plan.view.level == "deployment" {
            func emit(_ parent: String?, _ depth: Int) {
                let pad = String(repeating: "  ", count: depth)
                for box in plan.boxes where box.parentBoundary == parent { out.append(pad + element(box)) }
                for b in plan.boundaries where b.parent == parent {
                    out.append("\(pad)Deployment_Node(\(identifier(b.key)), \(quote(b.name, mermaid: true)), \(quote(b.technology ?? "", mermaid: true))) {")
                    emit(b.key, depth + 1)
                    out.append(pad + "}")
                }
            }
            emit(nil, 0)
        } else if ["container", "component"].contains(plan.view.level) {
            for box in plan.boxes where box.role != .inScope { out.append(element(box)) }
            out.append("\(plan.view.level == "container" ? "System_Boundary" : "Container_Boundary")(boundary, \(quote(plan.view.name, mermaid: true))) {")
            for box in plan.boxes where box.role == .inScope { out.append("  " + element(box)) }
            out.append("}")
        } else {
            for box in plan.boxes { out.append(element(box)) }
        }
        for arrow in plan.arrows {
            let tech = (arrow.technology ?? "") + (arrow.async ? " (async)" : "")
            out.append("Rel(\(id[arrow.from]!), \(id[arrow.to]!), \(quote(arrow.label, mermaid: true)), \(quote(tech, mermaid: true)))")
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

    /// Removes characters that start markup in PlantUML and Mermaid labels.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
    }

    static func quote(_ text: String, mermaid: Bool = false) -> String {
        "\"" + (mermaid ? clean(text).replacingOccurrences(of: ";", with: ",") : clean(text)) + "\""
    }
}

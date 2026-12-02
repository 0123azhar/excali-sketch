import Foundation

/// The C4 model kept inside a diagram, and the single Markdown document generated from it.
extension C4Model {
    /// The model a `create_c4_model` scene was built from, with its JSON source.
    public static func stored(in scene: Data) throws -> (model: C4Model, source: [String: Any]) {
        guard let root = try JSONSerialization.jsonObject(with: scene) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]],
              let source = elements.lazy.compactMap({ ($0["customData"] as? [String: Any])?["c4Model"] as? [String: Any] }).first else {
            throw DiagramError.invalid("This diagram was not made by create_c4_model, or its model was removed. Use describe_diagram to read its content.")
        }
        let data = try JSONSerialization.data(withJSONObject: source, options: [.sortedKeys])
        return (try JSONDecoder().decode(C4Model.self, from: data), source)
    }

    /// Every format as text, keyed the way an app or tool offers them.
    public func text(_ format: ExportFormat, source: [String: Any]) throws -> String {
        switch format {
        case .json:
            let data = try JSONSerialization.data(withJSONObject: source, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self) + "\n"
        case .structurizr: return try structurizr()
        case .plantuml: return try plantuml().map(\.text).joined(separator: "\n")
        case .mermaid: return try mermaidMarkdown()
        case .document: return try document()
        }
    }

    public static func fileExtension(_ format: ExportFormat) -> String {
        switch format {
        case .json: "json"
        case .structurizr: "dsl"
        case .plantuml: "puml"
        case .mermaid, .document: "md"
        }
    }

    /// One Markdown file holding the whole architecture: summary, every view (Mermaid with a key), the element,
    /// relationship, dynamic and deployment catalogs, assumptions, decisions, risks and notes, and the Structurizr DSL
    /// and C4-PlantUML versions as appendices. It is the only file a repository needs.
    public func document() throws -> String {
        let plans = try plan()
        let catalog = try validatedCatalog()
        func cell(_ text: String?) -> String {
            guard let text, !text.isEmpty else { return "—" }
            return text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\r\n", with: "<br>").replacingOccurrences(of: "\n", with: "<br>")
        }
        func anchor(_ text: String) -> String {
            String(text.lowercased().compactMap { $0.isLetter || $0.isNumber ? $0 : $0 == " " || $0 == "-" ? "-" : nil })
        }
        func name(_ id: String) -> String { catalog[id].map { "\($0.name) (`\(id)`)" } ?? "`\(id)`" }
        func level(_ kind: Kind) -> String {
            switch kind {
            case .person, .system: "1 · Context"
            case .container: "2 · Container"
            case .component: "3 · Component"
            case .code: "4 · Code"
            }
        }
        func properties(_ values: [String: String]?) -> String {
            (values ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; ")
        }

        var sections: [(String, [String])] = []
        sections.append(("Views", plans.flatMap { plan -> [String] in
            ["### \(plan.view.name)", "", Self.key(for: plan), "", "```mermaid", Self.mermaid(plan), "```", ""]
        }))

        var elementRows = ["| ID | Name | Level | Type | Technology | Description | Owner | Group | Tags | Properties |",
                           "|---|---|---|---|---|---|---|---|---|---|"]
        for e in elements {
            let type = e.kind.label + (e.external == true ? " (external)" : "") + (e.shape == "database" ? ", data store" : "")
            let parent = e.parent.map { " in `\($0)`" } ?? ""
            let description = e.description + (e.members.map { $0.isEmpty ? "" : "<br>Members: " + $0.joined(separator: "; ") } ?? "")
                + (e.url.map { "<br>[Link](\($0))" } ?? "")
            elementRows.append("| `\(e.id)` | \(cell(e.name)) | \(level(e.kind)) | \(cell(type + parent)) | \(cell(e.technology)) | \(cell(description)) | \(cell(e.owner ?? (e.external == true ? "External" : nil))) | \(cell(e.group)) | \(cell((e.tags ?? []).joined(separator: ", "))) | \(cell(properties(e.properties))) |")
        }
        sections.append(("Element catalog", elementRows + [""]))

        var relationshipRows = ["| Source | Destination | Description | Technology | Interaction | Level | Properties |", "|---|---|---|---|---|---|---|"]
        for edge in relationships ?? [] {
            let depth = max(catalog[edge.from]?.kind.depth ?? 0, catalog[edge.to]?.kind.depth ?? 0)
            let interaction = edge.uml.map { "UML \($0)" } ?? (edge.interaction == "async" ? "Async" : "Sync")
            relationshipRows.append("| \(cell(name(edge.from))) | \(cell(name(edge.to))) | \(cell(edge.label)) | \(cell(edge.technology)) | \(interaction) | \(depth + 1) | \(cell(properties(edge.properties))) |")
        }
        sections.append(("Relationship catalog", relationshipRows + [""]))

        if let dynamicViews, !dynamicViews.isEmpty {
            sections.append(("Dynamic views", dynamicViews.flatMap { view -> [String] in
                ["### \(view.title)", "", "Scope: \(view.scope.map(name) ?? "whole model")", "", "| Step | From | To | Description | Technology |", "|---|---|---|---|---|"]
                    + view.steps.enumerated().map { "| \($0 + 1) | \(cell(name($1.from))) | \(cell(name($1.to))) | \(cell($1.label)) | \(cell($1.technology)) |" } + [""]
            }))
        }
        if let deployments, !deployments.isEmpty {
            sections.append(("Deployment", deployments.flatMap { deployment -> [String] in
                var rows = ["### \(deployment.title)", "", "| Node | Inside | Kind | Technology | Count | Runs | Description | Properties |", "|---|---|---|---|---|---|---|---|"]
                for node in deployment.nodes {
                    let kind = Self.isInfrastructure(node, in: deployment) ? "Infrastructure node" : "Deployment node"
                    rows.append("| \(cell(node.name)) (`\(node.id)`) | \(cell(node.parent.map { "`\($0)`" })) | \(kind) | \(cell(node.technology)) | \(node.count ?? 1) | \(cell((node.instances ?? []).map(name).joined(separator: ", "))) | \(cell(node.description)) | \(cell(properties(node.properties))) |")
                }
                if let extra = deployment.relationships, !extra.isEmpty {
                    rows += ["", "| From | To | Description | Technology |", "|---|---|---|---|"]
                    rows += extra.map { "| `\($0.from)` | `\($0.to)` | \(cell($0.label)) | \(cell($0.technology)) |" }
                }
                return rows + [""]
            }))
        }
        if let assumptions, !assumptions.isEmpty {
            sections.append(("Assumptions", assumptions.enumerated().map { "\($0 + 1). \($1)" } + [""]))
        }
        if let decisions, !decisions.isEmpty {
            var lines = ["| ID | Decision | Status | Date |", "|---|---|---|---|"]
            lines += decisions.map { "| \(cell($0.id)) | [\(cell($0.title))](#\(anchor("ADR \($0.id) " + $0.title))) | \($0.status ?? "accepted") | \(cell($0.date)) |" }
            lines.append("")
            for d in decisions {
                lines += ["### ADR \(d.id) \(d.title)", ""]
                if let context = d.context { lines += ["**Context.** " + context, ""] }
                lines += ["**Decision.** " + d.decision, ""]
                if let consequences = d.consequences { lines += ["**Consequences.** " + consequences, ""] }
            }
            sections.append(("Architecture decisions", lines))
        }
        if let risks, !risks.isEmpty {
            sections.append(("Risks and gaps", ["| Severity | Risk | Description | Recommendation |", "|---|---|---|---|"]
                + risks.map { "| \($0.severity ?? "medium") | \(cell($0.title)) | \(cell($0.description)) | \(cell($0.recommendation)) |" } + [""]))
        }
        if let notes, !notes.isEmpty {
            sections.append(("Notes", notes.flatMap { ["### \($0.title)", "", $0.body, ""] }))
        }
        sections.append(("Appendix A · Structurizr DSL", ["Paste into Structurizr (Lite, cloud or CLI) to render the same model with automatic layout.", "",
                                                          "```", try structurizr().trimmingCharacters(in: .newlines), "```", ""]))
        sections.append(("Appendix B · C4-PlantUML", try plantuml().flatMap { ["### \($0.name)", "", "```plantuml", $0.text.trimmingCharacters(in: .newlines), "```", ""] }))

        var out = ["# \(title)", ""]
        if let summary { out += [summary, ""] }
        out += ["> Generated from the C4 model stored in its Excalidraw diagram. Change the model with update_c4_model and regenerate this file with get_c4_model (format document); edits made here are not read back.", ""]
        out += ["## Contents", ""] + sections.map { "- [\($0.0)](#\(anchor($0.0)))" } + [""]
        for (heading, lines) in sections { out += ["## \(heading)", ""] + lines }
        return out.joined(separator: "\n")
    }
}

/// Changes to a stored C4 model: set top-level fields, upsert elements, relationships, views and documentation by
/// their keys, and remove them. Removing an element also removes its descendants and everything that refers to them,
/// so a large model can be built and edited in small calls without writing files.
public enum C4Patch {
    public struct Report {
        public var changed: [String] = []
        public var removed: [String] = []
    }

    public static func apply(set: [String: Any]?, upsert: [String: Any]?, remove: [String: Any]?, to source: [String: Any]) throws -> (model: [String: Any], report: Report) {
        var model = source
        var report = Report()
        let settable: Set<String> = ["title", "system", "landscape", "contextDepth", "summary"]
        for (key, value) in set ?? [:] {
            guard settable.contains(key) else { throw DiagramError.invalid("set accepts \(settable.sorted().joined(separator: ", ")); \(key) is not one of them.") }
            if value is NSNull { model.removeValue(forKey: key) } else { model[key] = value }
            report.changed.append(key)
        }

        func list(_ key: String) -> [[String: Any]] { model[key] as? [[String: Any]] ?? [] }
        func items(_ value: Any?, _ key: String) throws -> [[String: Any]] {
            guard let value else { return [] }
            guard let array = value as? [[String: Any]] else { throw DiagramError.invalid("\(key) must be a list of objects.") }
            return array
        }
        /// Merges objects into a list by key: listed fields replace, a null field is removed, new keys are appended.
        func merge(_ key: String, by identity: ([String: Any]) -> String?, replace: Bool = false) throws {
            var current = list(key)
            for item in try items((upsert ?? [:])[key], key) {
                guard let id = identity(item) else { throw DiagramError.invalid("Every item in upsert.\(key) needs its identifying fields.") }
                if let index = current.firstIndex(where: { identity($0) == id }) {
                    var merged = replace ? [:] : current[index]
                    for (field, value) in item { if value is NSNull { merged.removeValue(forKey: field) } else { merged[field] = value } }
                    current[index] = merged
                    report.changed.append("\(key) \(id)")
                } else {
                    current.append(item.filter { !($0.value is NSNull) })
                    report.changed.append("\(key) \(id) (new)")
                }
            }
            if !current.isEmpty || model[key] != nil { model[key] = current }
        }
        func string(_ item: [String: Any], _ field: String) -> String? { item[field] as? String }
        let pair: ([String: Any]) -> String? = { item in
            guard let from = item["from"] as? String, let to = item["to"] as? String else { return nil }
            return from + " → " + to
        }
        try merge("elements", by: { string($0, "id") })
        try merge("relationships", by: pair)
        try merge("dynamicViews", by: { string($0, "id") }, replace: true)
        try merge("deployments", by: { string($0, "id") }, replace: true)
        try merge("decisions", by: { string($0, "id") })
        try merge("risks", by: { string($0, "title") })
        try merge("notes", by: { string($0, "title") })
        if let added = (upsert ?? [:])["assumptions"] {
            guard let texts = added as? [String] else { throw DiagramError.invalid("upsert.assumptions must be a list of strings.") }
            var current = model["assumptions"] as? [String] ?? []
            for text in texts where !current.contains(text) { current.append(text); report.changed.append("assumption") }
            model["assumptions"] = current
        }

        // Removal.
        let removal = remove ?? [:]
        func ids(_ key: String) throws -> [String] {
            guard let value = removal[key] else { return [] }
            guard let array = value as? [String] else { throw DiagramError.invalid("remove.\(key) must be a list of strings.") }
            return array
        }
        var gone = Set(try ids("elements"))
        if !gone.isEmpty {
            // Descendants go with their ancestor.
            var grew = true
            while grew {
                grew = false
                for element in list("elements") {
                    if let id = string(element, "id"), let parent = string(element, "parent"), gone.contains(parent), gone.insert(id).inserted { grew = true }
                }
            }
            let before = list("elements").count
            model["elements"] = list("elements").filter { !gone.contains(string($0, "id") ?? "") }
            guard before - list("elements").count == gone.count else {
                let unknown = gone.subtracting(Set(list("elements").compactMap { string($0, "id") })).sorted()
                throw DiagramError.invalid("remove.elements names \(unknown.joined(separator: ", ")), which the model does not hold.")
            }
            report.removed += gone.sorted().map { "element \($0)" }
            let touching: ([String: Any]) -> Bool = { gone.contains(string($0, "from") ?? "") || gone.contains(string($0, "to") ?? "") }
            for relationship in list("relationships") where touching(relationship) { report.removed.append("relationship \(pair(relationship) ?? "?")") }
            model["relationships"] = list("relationships").filter { !touching($0) }
            model["dynamicViews"] = list("dynamicViews").compactMap { view -> [String: Any]? in
                var view = view
                let steps = (view["steps"] as? [[String: Any]] ?? [])
                let kept = steps.filter { !touching($0) }
                if kept.count != steps.count { report.removed.append("\(steps.count - kept.count) step(s) of dynamic view \(string(view, "id") ?? "?")") }
                if gone.contains(string(view, "scope") ?? "") { view.removeValue(forKey: "scope") }
                guard !kept.isEmpty else { report.removed.append("dynamic view \(string(view, "id") ?? "?") (no steps left)"); return nil }
                view["steps"] = kept
                return view
            }
            model["deployments"] = list("deployments").map { deployment in
                var deployment = deployment
                deployment["nodes"] = (deployment["nodes"] as? [[String: Any]] ?? []).map { node in
                    var node = node
                    if let instances = node["instances"] as? [String] { node["instances"] = instances.filter { !gone.contains($0) } }
                    return node
                }
                deployment["relationships"] = (deployment["relationships"] as? [[String: Any]] ?? []).filter { !touching($0) }
                return deployment
            }
        }
        if let pairs = removal["relationships"] {
            guard let array = pairs as? [[String: Any]] else { throw DiagramError.invalid("remove.relationships must be a list of {from, to} objects.") }
            let keys = Set(array.compactMap(pair))
            let current = list("relationships")
            let missing = keys.subtracting(Set(current.compactMap(pair)))
            guard missing.isEmpty else { throw DiagramError.invalid("remove.relationships names \(missing.sorted().joined(separator: ", ")), which the model does not hold.") }
            model["relationships"] = current.filter { !keys.contains(pair($0) ?? "") }
            report.removed += keys.sorted().map { "relationship \($0)" }
        }
        for (key, field) in [("dynamicViews", "id"), ("deployments", "id"), ("decisions", "id"), ("risks", "title"), ("notes", "title")] {
            let names = Set(try ids(key))
            guard !names.isEmpty else { continue }
            let current = list(key)
            let missing = names.subtracting(Set(current.compactMap { string($0, field) }))
            guard missing.isEmpty else { throw DiagramError.invalid("remove.\(key) names \(missing.sorted().joined(separator: ", ")), which the model does not hold.") }
            model[key] = current.filter { !names.contains(string($0, field) ?? "") }
            report.removed += names.sorted().map { "\(key) \($0)" }
        }
        let assumptions = Set(try ids("assumptions"))
        if !assumptions.isEmpty {
            model["assumptions"] = (model["assumptions"] as? [String] ?? []).filter { !assumptions.contains($0) }
            report.removed += assumptions.sorted().map { "assumption \($0.prefix(40))" }
        }
        for key in ["relationships", "dynamicViews", "deployments", "decisions", "risks", "notes", "assumptions"] {
            if let array = model[key] as? [Any], array.isEmpty { model.removeValue(forKey: key) }
        }
        return (model, report)
    }
}

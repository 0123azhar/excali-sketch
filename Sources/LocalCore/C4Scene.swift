import CoreGraphics
import Foundation

/// Draws a C4 model as one Excalidraw scene: an index frame that links to every view, one frame per view (arranged in a
/// grid with one row per C4 level), and a notes frame with the model's summary, assumptions, decisions, risks and notes.
/// The scene is self-contained: the model it was built from is stored on the index frame, so every text format can be
/// produced from the diagram alone.
extension C4Model {
    enum UnderlayKind { case scope, group, deployment }

    /// A dashed boundary drawn beneath the boxes it holds, with a caption in its top-left corner.
    struct Underlay {
        let frame: CGRect
        let caption: String
        let kind: UnderlayKind
    }

    private struct PendingFrame {
        let id: String
        let name: String
        let level: String
        let scope: String
        let parent: String?
        let items: [[String: Any]]
        let entities: [String: String]
    }

    /// Builds every view as a frame. `source` is the model JSON, stored on the index frame so it can be read back.
    public func build(editorURL: URL, source: Any? = nil) throws -> (scene: Data, views: [View]) {
        let plans = try plan()
        let details = Dictionary(plans.filter { ["container", "component", "code"].contains($0.view.level) }.map { plan in
            (plan.view.scope, plan.view.frameID)
        }, uniquingKeysWith: { first, _ in first })
        // An element links to the most detailed view of itself: its children, or for a system its context view.
        var targets = details
        for plan in plans where plan.view.level == "context" && targets[plan.view.scope] == nil { targets[plan.view.scope] = plan.view.frameID }
        func link(_ frame: String) -> String {
            editorURL.appending(queryItems: [URLQueryItem(name: "element", value: frame)]).absoluteString
        }

        var pending = [PendingFrame(id: Self.indexFrameID, name: "C4 model · \(title)", level: "index", scope: "index", parent: nil,
                                    items: indexItems(plans, link: link), entities: [:])]
        for plan in plans {
            var entities: [String: String] = [:]
            for box in plan.boxes { if let entity = box.entity { entities[box.key] = entity } }
            pending.append(PendingFrame(id: plan.view.frameID, name: plan.view.name, level: plan.view.level, scope: plan.view.scope,
                                        parent: plan.parentFrame ?? Self.indexFrameID, items: try draw(plan), entities: entities))
        }
        if hasDocumentation {
            pending.append(PendingFrame(id: Self.notesFrameID, name: "Notes · \(title)", level: "notes", scope: "notes",
                                        parent: Self.indexFrameID, items: notesItems(), entities: [:]))
        }

        // One row of frames per level, so the scene reads as a grid rather than one very tall column.
        func band(_ level: String) -> Int {
            switch level {
            case "index": 0
            case "landscape", "context": 1
            case "container": 2
            case "component": 3
            case "code": 4
            case "dynamic": 5
            case "deployment": 6
            default: 7
            }
        }
        var sceneElements: [[String: Any]] = []
        var rowY: CGFloat = 0
        for row in 0...7 {
            var x: CGFloat = 0, rowHeight: CGFloat = 0
            for frame in pending where band(frame.level) == row {
                var items = frame.items
                let box = items.compactMap(SceneRenderer.bounds(of:)).reduce(CGRect.null) { $0.union($1) }
                let header: CGFloat = frame.parent == nil ? 64 : 94
                let size = CGSize(width: max(box.width + 96, CGFloat(frame.name.count) * 17 + 96), height: box.height + 96 + header)
                if x > 0 && x + size.width > 24_000 {
                    rowY += rowHeight + 300
                    x = 0
                    rowHeight = 0
                }
                let frameBox = CGRect(x: x, y: rowY, width: size.width, height: size.height)
                let dx = frameBox.minX + 48 - box.minX, dy = frameBox.minY + 48 + header - box.minY
                let prefix = frame.id + ":node:"
                for i in items.indices {
                    items[i]["x"] = (SceneRenderer.number(items[i]["x"]) ?? 0) + dx
                    items[i]["y"] = (SceneRenderer.number(items[i]["y"]) ?? 0) + dy
                    items[i]["frameId"] = frame.id
                    guard let id = items[i]["id"] as? String, id.hasPrefix(prefix),
                          let entity = frame.entities[String(id.dropFirst(prefix.count))] else { continue }
                    items[i]["customData"] = ["c4Element": entity]
                    if let target = targets[entity], target != frame.id {
                        items[i]["customData"] = ["c4Element": entity, "c4Target": target]
                        items[i]["link"] = link(target)
                    }
                }
                var heading = DiagramBuilder.text(frame.name, CGRect(x: frameBox.minX + 24, y: frameBox.minY + 18,
                                                                     width: CGFloat(frame.name.count) * 17, height: 35), size: 28)
                heading["textAlign"] = "left"
                heading["frameId"] = frame.id
                items.append(heading)
                if let parent = frame.parent {
                    let text = parent == Self.indexFrameID ? "↑ Index of views" : "↑ Parent view"
                    var back = DiagramBuilder.text(text, CGRect(x: frameBox.minX + 24, y: frameBox.minY + 60, width: CGFloat(text.count) * 10, height: 25), size: 16)
                    back["frameId"] = frame.id
                    back["customData"] = ["c4Target": parent]
                    back["link"] = link(parent)
                    items.append(back)
                }
                var element = DiagramBuilder.base("frame", frameBox, id: frame.id)
                element["name"] = frame.name
                var data: [String: Any] = ["c4Level": frame.level, "c4Scope": frame.scope]
                if frame.id == Self.indexFrameID, let source { data["c4Model"] = source }
                element["customData"] = data
                sceneElements.append(contentsOf: items)
                sceneElements.append(element)
                x += size.width + 300
                rowHeight = max(rowHeight, size.height)
                guard sceneElements.count <= 20_000 else { throw DiagramError.tooLarge }
            }
            if rowHeight > 0 { rowY += rowHeight + 400 }
        }
        return (try DiagramBuilder.sceneData(sceneElements), plans.map(\.view))
    }

    // MARK: Index and notes

    private static func textBlock(_ text: String, at y: CGFloat, size: CGFloat, column: Int = 110) -> [String: Any] {
        let lines = DiagramBuilder.wrap(text, column: column)
        let measured = DiagramBuilder.measure(lines, fontSize: size)
        var element = DiagramBuilder.text(lines.joined(separator: "\n"), CGRect(x: 0, y: y, width: max(measured.width, 10), height: measured.height), size: size)
        element["textAlign"] = "left"
        element["verticalAlign"] = "top"
        return element
    }

    private func indexItems(_ plans: [Plan], link: (String) -> String) -> [[String: Any]] {
        var items: [[String: Any]] = []
        var y: CGFloat = 0
        func add(_ text: String, size: CGFloat, target: String? = nil, gap: CGFloat = 10) {
            var element = Self.textBlock(text, at: y, size: size)
            if let target {
                element["link"] = link(target)
                element["customData"] = ["c4Target": target]
            }
            items.append(element)
            y += (SceneRenderer.number(element["height"]) ?? 20) + gap
        }
        add("Every view of this model. Follow a line's link to open its view; every view links back here.", size: 18, gap: 24)
        let headings = [("landscape", "System landscape"), ("context", "Level 1 · System context"), ("container", "Level 2 · Containers"),
                        ("component", "Level 3 · Components"), ("code", "Level 4 · Code"), ("dynamic", "Dynamic views"),
                        ("deployment", "Deployment views")]
        for (level, heading) in headings {
            let shown = plans.filter { $0.view.level == level }
            guard !shown.isEmpty else { continue }
            add(heading, size: 22)
            for plan in shown {
                add("→ \(plan.view.name)   (\(plan.boxes.count) elements, \(plan.arrows.count) relationships)", size: 18, target: plan.view.frameID, gap: 6)
            }
            y += 18
        }
        if hasDocumentation {
            add("Documentation", size: 22)
            add("→ Notes: summary, assumptions, decisions, risks and notes", size: 18, target: Self.notesFrameID)
            y += 18
        }
        add("Text versions come from this diagram alone: get_c4_model with format document (one Markdown file with every view, catalog, decision, risk and note), structurizr, plantuml, mermaid or json.", size: 16)
        return items
    }

    private func notesItems() -> [[String: Any]] {
        var items: [[String: Any]] = []
        var y: CGFloat = 0
        func section(_ heading: String, _ body: String) {
            let title = Self.textBlock(heading, at: y, size: 24)
            items.append(title)
            y += (SceneRenderer.number(title["height"]) ?? 30) + 10
            let text = Self.textBlock(body, at: y, size: 18)
            items.append(text)
            y += (SceneRenderer.number(text["height"]) ?? 20) + 40
        }
        if let summary { section("Summary", summary) }
        if let assumptions, !assumptions.isEmpty {
            section("Assumptions", assumptions.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n"))
        }
        if let decisions, !decisions.isEmpty {
            section("Architecture decisions", decisions.map { d in
                ["ADR \(d.id) · \(d.title) [\(d.status ?? "accepted")\(d.date.map { ", " + $0 } ?? "")]",
                 d.context.map { "Context: " + $0 }, "Decision: " + d.decision, d.consequences.map { "Consequences: " + $0 }]
                    .compactMap { $0 }.joined(separator: "\n")
            }.joined(separator: "\n\n"))
        }
        if let risks, !risks.isEmpty {
            section("Risks and gaps", risks.map { r in
                "[\(r.severity ?? "medium")] \(r.title): \(r.description)" + (r.recommendation.map { "\n   Recommendation: " + $0 } ?? "")
            }.joined(separator: "\n\n"))
        }
        for note in notes ?? [] { section(note.title, note.body) }
        return items
    }

    // MARK: Views

    static func color(_ role: Role) -> String {
        switch role {
        case .person: "#fff3bf"
        case .inScope: "#d0ebff"
        case .outside: "#e9ecef"
        case .infrastructure: "#f8f9fa"
        }
    }

    static func excerpt(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(max(limit - 1, 1))) + "…"
    }

    static func typeLine(_ box: Box) -> String {
        let kind = box.external ? "External " + box.kind : box.kind
        let base = "[" + kind + (box.technology.map { ": " + $0 } ?? "") + "]"
        return box.tags.isEmpty ? base : base + " «" + box.tags.joined(separator: ", ") + "»"
    }

    /// The drawn label: long descriptions and member lists are shortened; every export keeps the full text.
    static func nodeLabel(_ box: Box) -> String {
        if let members = box.members, !members.isEmpty {
            var lines = members.prefix(Limits.drawnMembers).map { excerpt($0, Limits.drawnMember) }
            if members.count > Limits.drawnMembers { lines.append("… \(members.count - Limits.drawnMembers) more") }
            return ([box.name, box.technology.map { "«" + $0 + "»" } ?? "«" + box.kind.lowercased() + "»", "──────────"] + lines)
                .joined(separator: "\n")
        }
        return [box.name, typeLine(box), excerpt(box.description, Limits.drawnDescription)].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The drawn arrow caption, shortened to what an arrow label can hold.
    static func caption(_ arrow: Arrow) -> String {
        let technology = arrow.technology.map { excerpt($0, 40) }
        let room = DiagramBuilder.maximumEdgeLabelLength - (technology.map { $0.count + 3 } ?? 0)
        return excerpt(arrow.label, room) + (technology.map { "\n[" + $0 + "]" } ?? "")
    }

    func draw(_ plan: Plan) throws -> [[String: Any]] {
        var ids: [String: String] = [:]
        for (index, box) in plan.boxes.enumerated() where ids[box.key] == nil { ids[box.key] = "n\(index)" }
        let nodes: [DiagramBuilder.Node] = plan.boxes.enumerated().map { index, box in
            DiagramBuilder.Node(id: "n\(index)", label: Self.nodeLabel(box), shape: box.shape, x: nil, y: nil, color: Self.color(box.role),
                                decoration: box.cylinder ? "cylinder" : nil,
                                textAlign: box.members?.isEmpty == false ? "left" : nil,
                                strokeStyle: box.indirect ? "dashed" : nil)
        }
        var links: [(Int, Int, String?)] = []
        let edges: [DiagramBuilder.Edge] = try plan.arrows.map { arrow in
            guard let from = ids[arrow.from], let to = ids[arrow.to], let a = Int(from.dropFirst()), let b = Int(to.dropFirst()) else {
                throw DiagramError.invalid("View \"\(plan.view.name)\" has a relationship \(arrow.from) → \(arrow.to) whose end is not drawn in it.")
            }
            links.append((a, b, Self.caption(arrow)))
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
            return DiagramBuilder.Edge(from: from, to: to, label: Self.caption(arrow), color: nil, style: style,
                                       startArrowhead: start, endArrowhead: end)
        }
        let builder = DiagramBuilder(title: plan.view.name, nodes: nodes, edges: edges)
        let sizes = builder.sizes()
        let positions: [CGPoint]
        var underlays: [Underlay] = []
        switch plan.view.level {
        case "deployment":
            let (placed, frames) = Self.nestedLayout(plan, sizes: sizes)
            positions = placed
            underlays = plan.boundaries.compactMap { boundary in
                frames[boundary.key].map {
                    Underlay(frame: $0, caption: boundary.name + Self.times(boundary.count) + "\n[Deployment node" + (boundary.technology.map { ": " + $0 } ?? "") + "]",
                             kind: .deployment)
                }
            }
        case "dynamic":
            let placed = Self.rankLayout(Array(plan.boxes.indices), sizes: sizes, edges: links)
            positions = plan.boxes.indices.map { placed[$0] ?? .zero }
        default:
            (positions, underlays) = Self.scopedLayout(plan, sizes: sizes, edges: links)
        }
        let captions = underlays.map { CGRect(x: $0.frame.minX, y: $0.frame.minY, width: $0.frame.width, height: 60) }
        let keyOf = Dictionary(ids.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var items = try builder.build(labelLimit: 8000, layout: { _ in positions }, reserved: captions) { plan.view.frameID + ":node:" + (keyOf[$0] ?? $0) }.elements
        // Name every arrow by the relationship it draws, so warnings and descriptions point back to the model.
        let entityOf = Dictionary(plan.boxes.map { ($0.key, $0.entity ?? String($0.key.drop { $0 != ":" }.dropFirst())) }, uniquingKeysWith: { a, _ in a })
        var drawnArrow = 0
        for i in items.indices where items[i]["type"] as? String == "arrow" && drawnArrow < plan.arrows.count {
            let arrow = plan.arrows[drawnArrow]
            let name = "\(entityOf[arrow.from] ?? arrow.from) → \(entityOf[arrow.to] ?? arrow.to)"
            items[i]["customData"] = ["c4Relationship": plan.view.level == "dynamic" ? "step \(drawnArrow + 1): \(name)" : name]
            drawnArrow += 1
        }
        // Boundaries go underneath everything else.
        var under: [[String: Any]] = []
        for underlay in underlays {
            var rect = DiagramBuilder.base("rectangle", underlay.frame)
            rect["strokeStyle"] = "dashed"
            rect["strokeColor"] = underlay.kind == .group ? "#868e96" : "#495057"
            rect["roundness"] = ["type": 3]
            rect["customData"] = ["role": underlay.kind == .group ? "group" : "boundary"]
            let lines = underlay.caption.components(separatedBy: "\n")
            let size: CGFloat = underlay.kind == .scope ? 18 : 16
            let measured = DiagramBuilder.measure(lines, fontSize: size)
            var caption = DiagramBuilder.text(underlay.caption, CGRect(x: underlay.frame.minX + 16, y: underlay.frame.minY + 10,
                                                                         width: measured.width, height: measured.height), size: size)
            caption["textAlign"] = "left"
            under += [rect, caption]
        }
        items = under + items
        let content = items.compactMap(SceneRenderer.bounds(of:)).reduce(CGRect.null) { $0.union($1) }
        items += Self.legend(for: plan, underlays: underlays, below: content)
        return items
    }

    /// A key listing the notation this view uses.
    static func legend(for plan: Plan, underlays: [Underlay], below box: CGRect) -> [[String: Any]] {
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
        if underlays.contains(where: { $0.kind == .scope }) {
            rows.append((plan.view.level == "container" ? "Software system boundary" : "Container boundary", swatch("rectangle", "#ffffff", dashed: true)))
        }
        if underlays.contains(where: { $0.kind == .group }) { rows.append(("Group of related elements", swatch("rectangle", "#ffffff", dashed: true))) }
        if roles.contains(.infrastructure) { rows.append(("Infrastructure node", swatch("rectangle", color(.infrastructure)))) }
        if !plan.boundaries.isEmpty { rows.append(("Deployment node (×N: identical nodes)", swatch("rectangle", "#ffffff", dashed: true))) }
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

    // MARK: Layout

    /// Ranks sources before their targets, breaking cycles in input order, and orders each column by the average row of
    /// its neighbours in earlier columns, which removes most crossings. Columns longer than six wrap into a second column.
    static func rankLayout(_ members: [Int], sizes: [CGSize], edges: [(Int, Int, String?)]) -> [Int: CGPoint] {
        let set = Set(members)
        let local = edges.filter { set.contains($0.0) && set.contains($0.1) && $0.0 != $0.1 }
        let incoming = Dictionary(grouping: local, by: \.1), outgoing = Dictionary(grouping: local, by: \.0)
        var remaining = members
        var ranks: [Int: Int] = [:]
        while !remaining.isEmpty {
            let next = remaining.firstIndex { i in (incoming[i] ?? []).allSatisfy { ranks[$0.0] != nil } } ?? 0
            let i = remaining.remove(at: next)
            ranks[i] = (incoming[i] ?? []).compactMap { ranks[$0.0] }.max().map { $0 + 1 } ?? 0
        }
        var row: [Int: Double] = [:]
        var columns: [[Int]] = []
        for rank in 0...(ranks.values.max() ?? 0) {
            let inRank = members.filter { ranks[$0] == rank }
            guard !inRank.isEmpty else { continue }
            let keyed = inRank.enumerated().map { offset, i -> (Int, Double) in
                let linked = ((incoming[i] ?? []).map(\.0) + (outgoing[i] ?? []).map(\.1)).compactMap { row[$0] }
                return (i, linked.isEmpty ? Double(offset) : linked.reduce(0, +) / Double(linked.count))
            }
            let ordered = rank == 0 ? inRank : keyed.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)
            for (position, i) in ordered.enumerated() { row[i] = Double(position) }
            columns += stride(from: 0, to: ordered.count, by: 6).map { Array(ordered[$0..<min($0 + 6, ordered.count)]) }
        }
        var positions: [Int: CGPoint] = [:]
        var x: CGFloat = 0
        for column in columns {
            var y: CGFloat = 0, right = x
            for i in column {
                positions[i] = CGPoint(x: x, y: y)
                let longest = (outgoing[i] ?? []).compactMap { edge in
                    edge.2.map { DiagramBuilder.wrap($0, column: DiagramBuilder.edgeWrapColumn).map(\.count).max() ?? 0 }
                }.max() ?? 0
                right = max(right, x + sizes[i].width + max(160, CGFloat(longest) * 10 + 100))
                y += sizes[i].height + 140
            }
            x = right
        }
        return positions
    }

    /// The view's own elements sit together inside a boundary (container and component views) and named groups; people
    /// and callers stand to the left, dependencies to the right, and what only a neighbour relates to further right.
    static func scopedLayout(_ plan: Plan, sizes: [CGSize], edges: [(Int, Int, String?)]) -> ([CGPoint], [Underlay]) {
        let count = plan.boxes.count
        var positions = Array(repeating: CGPoint.zero, count: count)
        var underlays: [Underlay] = []
        let inner = (0..<count).filter { plan.boxes[$0].member }
        let innerSet = Set(inner)

        // Named groups become clusters, laid out side by side after the ungrouped elements.
        var order: [String?] = []
        var clusters: [String?: [Int]] = [:]
        for i in inner {
            let group = plan.boxes[i].group
            if clusters[group] == nil { order.append(group) }
            clusters[group, default: []].append(i)
        }
        order = order.filter { $0 == nil } + order.filter { $0 != nil }
        let groupPad: CGFloat = 40, groupHeader: CGFloat = 60, clusterGap: CGFloat = 220
        var x: CGFloat = 0
        var block = CGRect.null
        for group in order {
            let members = clusters[group] ?? []
            let placed = rankLayout(members, sizes: sizes, edges: edges)
            let box = members.reduce(CGRect.null) { $0.union(CGRect(origin: placed[$1] ?? .zero, size: sizes[$1])) }
            let inset: CGFloat = group == nil ? 0 : groupPad
            let top: CGFloat = group == nil ? 0 : groupHeader
            for i in members {
                let point = placed[i] ?? .zero
                positions[i] = CGPoint(x: point.x - box.minX + x + inset, y: point.y - box.minY + top)
            }
            let frame = CGRect(x: x, y: 0, width: box.width + inset * 2, height: box.height + top + inset)
            if let group { underlays.append(Underlay(frame: frame, caption: group, kind: .group)) }
            block = block.union(frame)
            x = frame.maxX + clusterGap
        }
        if let caption = plan.scopeCaption, !block.isNull {
            let lines = CGFloat(caption.components(separatedBy: "\n").count)
            let frame = CGRect(x: block.minX - 60, y: block.minY - 60 - lines * 24, width: block.width + 120, height: block.height + 120 + lines * 24)
            underlays.append(Underlay(frame: frame, caption: caption, kind: .scope))
            block = frame
        }
        if block.isNull { block = .zero }

        var left: [Int] = [], right: [Int] = [], far: [Int] = []
        for i in 0..<count where !innerSet.contains(i) {
            let toInner = edges.contains { $0.0 == i && innerSet.contains($0.1) }
            let fromInner = edges.contains { innerSet.contains($0.0) && $0.1 == i }
            if !toInner && !fromInner {
                far.append(i)
            } else if plan.boxes[i].role == .person || !fromInner {
                left.append(i)
            } else {
                right.append(i)
            }
        }
        var placedSet = innerSet
        func anchor(_ i: Int) -> CGFloat {
            let ys = edges.compactMap { edge -> CGFloat? in
                let other = edge.0 == i ? edge.1 : edge.1 == i ? edge.0 : -1
                guard other >= 0, placedSet.contains(other) else { return nil }
                return positions[other].y + sizes[other].height / 2
            }
            return ys.isEmpty ? .greatestFiniteMagnitude : ys.reduce(0, +) / CGFloat(ys.count)
        }
        let sideGap: CGFloat = 440, columnGap: CGFloat = 440, rowGap: CGFloat = 150
        func place(_ side: [Int], leftward: Bool, from start: CGFloat) -> CGFloat {
            guard !side.isEmpty else { return start }
            let sorted = side.enumerated().map { ($0.element, anchor($0.element), $0.offset) }
                .sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
            let limit = max(block.height + 300, 1400)
            var columns: [[Int]] = [[]]
            var height: CGFloat = 0
            for i in sorted {
                if !(columns.last ?? []).isEmpty && height + sizes[i].height > limit {
                    columns.append([])
                    height = 0
                }
                columns[columns.count - 1].append(i)
                height += sizes[i].height + rowGap
            }
            var edge = start
            for column in columns {
                let width = column.map { sizes[$0].width }.max() ?? 0
                let total = column.map { sizes[$0].height }.reduce(0, +) + CGFloat(column.count - 1) * rowGap
                var y = block.midY - total / 2
                for i in column {
                    positions[i] = CGPoint(x: leftward ? edge - sizes[i].width : edge, y: y)
                    y += sizes[i].height + rowGap
                }
                edge = leftward ? edge - width - columnGap : edge + width + columnGap
            }
            placedSet.formUnion(side)
            return edge
        }
        _ = place(left, leftward: true, from: block.minX - sideGap)
        let next = place(right, leftward: false, from: block.maxX + sideGap)
        _ = place(far, leftward: false, from: right.isEmpty ? block.maxX + sideGap : next)
        return (positions, underlays)
    }

    /// Lays deployment nodes out as nested boxes: each node holds its instances and child nodes in rows of three.
    static func nestedLayout(_ plan: Plan, sizes: [CGSize]) -> ([CGPoint], [String: CGRect]) {
        let index = Dictionary(plan.boxes.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
        let pad: CGFloat = 40, header: CGFloat = 72, gapX: CGFloat = 220, gapY: CGFloat = 150, perRow = 3
        func items(in parent: String?) -> [String] {
            plan.boxes.filter { $0.parentBoundary == parent }.map(\.key) + plan.boundaries.filter { $0.parent == parent }.map(\.key)
        }
        var measured: [String: CGSize] = [:]
        func size(_ key: String) -> CGSize {
            if let i = index[key] { return sizes[i] }
            if let known = measured[key] { return known }
            let keys = items(in: key)
            let rows = stride(from: 0, to: keys.count, by: perRow).map { Array(keys[$0..<min($0 + perRow, keys.count)]) }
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
}

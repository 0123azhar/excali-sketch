import CoreGraphics
import Foundation
@testable import LocalCore
@testable import LocalMCP
import MCP
import Testing

/// One test per problem an agent met while turning a 100-element architecture drawing into a C4 model, and for the
/// self-contained diagram that replaced the files it had to write by hand.
struct C4StandaloneTests {
    private func call(_ tools: DiagramTools, _ name: String, _ arguments: [String: Value]) async -> (json: [String: Any], text: String, failed: Bool) {
        let result = await tools.call(.init(name: name, arguments: arguments))
        let text = result.content.compactMap { item -> String? in
            if case .text(let text, _, _) = item { return text }
            return nil
        }.first ?? ""
        let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        return (json, text, result.isError == true)
    }

    private func setup() -> (Workspace, DiagramTools) {
        let workspace = temporaryWorkspace()
        return (workspace, DiagramTools(workspace: workspace, port: 3077, editorVersion: "test"))
    }

    private func elements(_ workspace: Workspace, _ id: String) throws -> [[String: Any]] {
        let record = try DiagramLibrary(workspace).load(try #require(UUID(uuidString: id)))
        let scene = try #require(JSONSerialization.jsonObject(with: record.scene) as? [String: Any])
        return try #require(scene["elements"] as? [[String: Any]])
    }

    private func value(_ json: String) throws -> [String: Value] {
        try JSONDecoder().decode([String: Value].self, from: Data(json.utf8))
    }

    /// A shop with groups, a callback in each direction, code, a dynamic view that crosses containers, metadata,
    /// documentation and a deployment with replicas and an infrastructure node.
    private func shop() throws -> [String: Value] {
        try value(#"""
        {"title": "Shop", "system": "shop",
         "summary": "Sells things online.",
         "assumptions": ["Payments settle within a day."],
         "decisions": [{"id": "1", "title": "Use SQLite", "status": "accepted", "context": "One host.", "decision": "Keep state in SQLite.", "consequences": "No replicas of the database."}],
         "risks": [{"title": "Single host", "description": "The host is a single point of failure.", "severity": "high", "recommendation": "Back up nightly."}],
         "notes": [{"title": "Security", "body": "OAuth 2.1 at the edge; TLS in transit."}],
         "elements": [
          {"id": "user", "kind": "person", "name": "Shopper", "description": "Buys things"},
          {"id": "shop", "kind": "system", "name": "Shop", "description": "Online shop", "owner": "Shop team", "url": "https://example.com/shop"},
          {"id": "pay", "kind": "system", "name": "Payments", "description": "Card processor", "external": true, "owner": "Vendor"},
          {"id": "web", "kind": "container", "parent": "shop", "name": "Web app", "description": "Pages", "technology": "SwiftUI", "group": "Frontend"},
          {"id": "api", "kind": "container", "parent": "shop", "name": "API", "description": "Orders", "technology": "Swift", "group": "Backend",
           "properties": {"port": "8080", "auth": "OAuth 2.1"}},
          {"id": "db", "kind": "container", "parent": "shop", "name": "Orders DB", "description": "Orders", "technology": "SQLite", "shape": "database", "group": "Backend"},
          {"id": "worker", "kind": "container", "parent": "shop", "name": "Worker", "description": "Sends receipts", "technology": "Swift"},
          {"id": "ctrl", "kind": "component", "parent": "api", "name": "Controller", "description": "Routes <project> requests -> handlers", "technology": "Swift"},
          {"id": "repo", "kind": "component", "parent": "api", "name": "Repository", "description": "Stores orders", "technology": "Swift"},
          {"id": "job", "kind": "component", "parent": "worker", "name": "Receipt job", "description": "Mails receipts", "technology": "Swift"},
          {"id": "iface", "kind": "code", "parent": "ctrl", "name": "Handler", "description": "Handles a request", "technology": "protocol", "members": ["+handle(_ request: Request) async throws -> Response"]},
          {"id": "impl", "kind": "code", "parent": "ctrl", "name": "OrderHandler", "description": "Creates orders", "technology": "struct"}
         ],
         "relationships": [
          {"from": "user", "to": "shop", "label": "Buys with"},
          {"from": "shop", "to": "pay", "label": "Charges cards with", "technology": "HTTPS"},
          {"from": "pay", "to": "shop", "label": "Confirms payments to", "technology": "Webhook", "interaction": "async"},
          {"from": "user", "to": "web", "label": "Uses"},
          {"from": "web", "to": "api", "label": "Calls", "technology": "JSON/HTTPS", "properties": {"port": "8080"}},
          {"from": "api", "to": "db", "label": "Reads and writes", "technology": "SQLite"},
          {"from": "api", "to": "pay", "label": "Charges", "technology": "HTTPS"},
          {"from": "pay", "to": "api", "label": "Calls back", "technology": "Webhook", "interaction": "async"},
          {"from": "worker", "to": "db", "label": "Reads orders"},
          {"from": "ctrl", "to": "repo", "label": "Saves through"},
          {"from": "repo", "to": "db", "label": "Writes"},
          {"from": "job", "to": "repo", "label": "Reads orders through"},
          {"from": "impl", "to": "iface", "label": "Implements", "uml": "implements"}
         ],
         "dynamicViews": [{"id": "checkout", "title": "Checkout", "scope": "api", "steps": [
          {"from": "user", "to": "web", "label": "Checks out"},
          {"from": "web", "to": "ctrl", "label": "POST <order> -> create"},
          {"from": "ctrl", "to": "repo", "label": "Save"},
          {"from": "job", "to": "repo", "label": "Read the new order"}
         ]}],
         "deployments": [{"id": "prod", "title": "Production", "nodes": [
          {"id": "cloud", "name": "Cloud region", "technology": "eu-west-1"},
          {"id": "lb", "name": "Load balancer", "parent": "cloud", "technology": "ALB"},
          {"id": "cluster", "name": "Cluster", "parent": "cloud", "technology": "Kubernetes", "instances": ["web", "api"], "count": 3},
          {"id": "dbhost", "name": "Database host", "parent": "cloud", "instances": ["db"]}
         ], "relationships": [{"from": "lb", "to": "web", "label": "Routes traffic to", "technology": "HTTPS"}]}]
        }
        """#)
    }

    @Test func deploymentNodeEndpointsFailCleanlyInsteadOfCrashing() async throws {
        let (workspace, tools) = setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        var model = try shop()
        // A node that holds instances is drawn as a boundary; it used to crash the server with a force-unwrap.
        model["deployments"] = try value(#"""
        {"d": [{"id": "prod", "title": "Production", "nodes": [
          {"id": "edge", "name": "Edge", "instances": ["pay"]}, {"id": "proxy", "name": "Proxy"},
          {"id": "host", "name": "Host", "instances": ["api"]}],
          "relationships": [{"from": "edge", "to": "proxy", "label": "Tunnels to"}]}]}
        """#)["d"]
        for dryRun in [true, false] {
            model["dryRun"] = .bool(dryRun)
            let result = await call(tools, "create_c4_model", model)
            #expect(result.failed && result.text.contains("edge is a deployment node that holds pay") && result.text.contains("infrastructure node"), "\(result.text)")
        }
        #expect(try DiagramLibrary(workspace).list().items.isEmpty)
        // Endpoints that name neither a node nor a deployed element are named, too.
        model["deployments"] = try value(#"{"d": [{"id": "prod", "title": "P", "nodes": [{"id": "host", "name": "Host", "instances": ["api"]}], "relationships": [{"from": "host2", "to": "api", "label": "x"}]}]}"#)["d"]
        let unknown = await call(tools, "create_c4_model", model)
        #expect(unknown.failed && unknown.text.contains("host2 is neither"), "\(unknown.text)")
    }

    @Test func oppositeRelationshipsAreBothDrawnAndNamed() async throws {
        let (workspace, tools) = setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let created = await call(tools, "create_c4_model", try shop())
        #expect(!created.failed && created.json["warnings"] == nil, "\(created.text)")
        let all = try elements(workspace, try #require(created.json["id"] as? String))
        let names = all.filter { $0["frameId"] as? String == "c4:context:shop" && $0["type"] as? String == "arrow" }
            .compactMap { ($0["customData"] as? [String: Any])?["c4Relationship"] as? String }
        #expect(names.contains("shop → pay") && names.contains("pay → shop"), "\(names)")
    }

    @Test func structurizrKeepsDeploymentRelationshipsCodeAndTextAndValidDynamicScopes() throws {
        let model = try JSONDecoder().decode(C4Model.self, from: JSONEncoder().encode(try shop()))
        let dsl = try model.structurizr()
        for fragment in [
            "prod_cluster_api = containerInstance api", "prod_lb -> prod_cluster_web \"Routes traffic to\"",
            "deploymentNode \"Cluster\" \"\" \"Kubernetes\" \"\" 3 {",
            "\"code.iface\" \"Handler [protocol]: Handles a request | members: +handle(_ request: Request) async throws -> Response\"",
            "\"code.relationship.12\" \"impl implements iface: Implements\"",
            "\"Routes <project> requests -> handlers\"", "group \"Backend\" {", "url \"https://example.com/shop\"",
            "\"owner\" \"Shop team\"", "\"port\" \"8080\"", "shop -> pay \"Charges cards with\"", "pay -> shop \"Confirms payments to\"",
            // job is a component of another container: in a view scoped to api it is drawn as its container.
            "dynamic api \"c4_dynamic_checkout\"", "worker -> repo \"Read the new order\"", "step 4 job → repo drawn as worker → repo",
            "relationship \"Dynamic\""
        ] {
            #expect(dsl.contains(fragment), "DSL lacks \(fragment)")
        }
        #expect(!dsl.contains("‹") && !dsl.contains("Structurizr deploys only"))
        #expect(dsl.filter { $0 == "{" }.count == dsl.filter { $0 == "}" }.count)
        // worker → repo is not in the model (job → repo implies worker → repo, which Structurizr derives), so no extra line.
        #expect(!dsl.contains("worker -> repo \"Read the new order\" \"\" \"Dynamic\""))
        #expect(dsl.contains("web -> ctrl \"POST <order> -> create\" \"\" \"Dynamic\""))
        let puml = try model.plantuml().map(\.text).joined()
        #expect(puml.contains("&#60;project&#62; requests -&#62; handlers") && !puml.contains("‹"))
        let mermaid = try model.mermaidMarkdown()
        #expect(mermaid.contains("#lt;project#gt; requests -#gt; handlers") && mermaid.components(separatedBy: "Key: ").count > 5)
    }

    @Test func containerViewsDrawTheirBoundaryAndGroupsWithoutWarnings() async throws {
        let (workspace, tools) = setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let created = await call(tools, "create_c4_model", try shop())
        let all = try elements(workspace, try #require(created.json["id"] as? String))
        let container = all.filter { $0["frameId"] as? String == "c4:container:shop" }
        let roles = container.compactMap { ($0["customData"] as? [String: Any])?["role"] as? String }
        #expect(roles.filter { $0 == "boundary" }.count == 1 && roles.filter { $0 == "group" }.count == 2, "\(roles)")
        let texts = container.compactMap { $0["text"] as? String }
        #expect(texts.contains("Shop\n[Software System]") && texts.contains("Backend") && texts.contains("Frontend"))
        // The boundary holds the system's containers and no outside element.
        let boundaryElement = container.first { ($0["customData"] as? [String: Any])?["role"] as? String == "boundary" }
        let boundary = try #require(boundaryElement.flatMap { SceneRenderer.bounds(of: $0) })
        for element in container {
            guard let entity = (element["customData"] as? [String: Any])?["c4Element"] as? String, element["type"] as? String == "rectangle" || element["type"] as? String == "ellipse",
                  let frame = SceneRenderer.bounds(of: element) else { continue }
            #expect(boundary.contains(frame) == ["web", "api", "db", "worker"].contains(entity), "\(entity)")
        }
        #expect(created.json["warnings"] == nil, "\(created.text)")
    }

    @Test func documentationLivesInTheDiagramAndComesBackAsOneDocument() async throws {
        let (workspace, tools) = setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let created = await call(tools, "create_c4_model", try shop())
        let id = try #require(created.json["id"] as? String)
        #expect((created.json["indexURL"] as? String)?.contains("element=c4:index") == true)
        let all = try elements(workspace, id)
        let frames = all.filter { $0["type"] as? String == "frame" }.compactMap { $0["id"] as? String }
        #expect(frames.first == C4Model.indexFrameID && frames.contains(C4Model.notesFrameID))
        let notes = all.filter { $0["frameId"] as? String == C4Model.notesFrameID }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        for text in ["Sells things online.", "Payments settle within a day.", "ADR 1 · Use SQLite [accepted]", "[high] Single host", "OAuth 2.1 at the edge"] {
            #expect(notes.contains(text), "notes lack \(text)")
        }
        // Every view links back to the index, and the index links to every view.
        let links = Set(all.compactMap { ($0["customData"] as? [String: Any])?["c4Target"] as? String })
        #expect(links.isSuperset(of: frames.filter { $0 != C4Model.indexFrameID }) && links.contains(C4Model.indexFrameID))
        // Frames sit in one row per level instead of one tall column.
        func top(_ frame: String) -> CGFloat { all.first { $0["id"] as? String == frame }.flatMap(SceneRenderer.bounds(of:))?.minY ?? -1 }
        #expect(top("c4:context:shop") < top("c4:container:shop") && top("c4:container:shop") < top("c4:component:api"))

        let document = await call(tools, "get_c4_model", ["id": .string(id), "format": "document"])
        let text = try #require(document.json["text"] as? String)
        for fragment in ["# Shop", "Sells things online.", "## Views", "```mermaid\nC4Container", "## Element catalog",
                         "| `api` | API | 2 · Container | Container in `shop` | Swift | Orders | — | Backend | — | auth: OAuth 2.1; port: 8080 |",
                         "## Relationship catalog", "| Payments (`pay`) | Shop (`shop`) | Confirms payments to | Webhook | Async | 1 |",
                         "## Dynamic views", "## Deployment", "| Cluster (`cluster`) | `cloud` | Deployment node | Kubernetes | 3 |",
                         "## Assumptions", "1. Payments settle within a day.", "## Architecture decisions", "### ADR 1 Use SQLite",
                         "## Risks and gaps", "| high | Single host |", "## Notes", "### Security",
                         "## Appendix A · Structurizr DSL", "workspace \"Shop\"", "## Appendix B · C4-PlantUML", "@startuml"] {
            #expect(text.contains(fragment), "document lacks \(fragment)")
        }
    }

    @Test func updateBuildsAModelInPartsWithoutFiles() async throws {
        let (workspace, tools) = setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let created = await call(tools, "create_c4_model", try value(#"""
        {"title": "Parts", "system": "s", "elements": [{"id": "s", "kind": "system", "name": "S", "description": "Starts small"}]}
        """#))
        let id = try #require(created.json["id"] as? String)
        let first = try #require(created.json["revision"] as? String)
        var update = try value(#"""
        {"upsert": {"elements": [{"id": "u", "kind": "person", "name": "User", "description": "Uses S"},
                                 {"id": "c", "kind": "container", "parent": "s", "name": "C", "description": "Does work"},
                                 {"id": "k", "kind": "component", "parent": "c", "name": "K", "description": "Part of C"}],
                    "relationships": [{"from": "u", "to": "s", "label": "Uses"}, {"from": "u", "to": "c", "label": "Calls"}],
                    "decisions": [{"id": "7", "title": "Grow in parts", "decision": "Add elements with update_c4_model."}]},
         "set": {"summary": "Built in parts."}}
        """#)
        update["id"] = .string(id)
        let grown = await call(tools, "update_c4_model", update)
        #expect(!grown.failed && (grown.json["views"] as? [Any])?.count == 3, "\(grown.text)")
        #expect((grown.json["changed"] as? [String])?.contains("elements c (new)") == true)
        // A stale revision is refused with the current one, so no update is lost.
        var stale = try value(#"{"set": {"title": "Stale"}}"#)
        stale["id"] = .string(id)
        stale["revision"] = .string(first)
        let refused = await call(tools, "update_c4_model", stale)
        let current = try #require(grown.json["revision"] as? String)
        #expect(refused.failed && refused.text.contains(current), "\(refused.text)")
        // Merge one field; null removes a field.
        var edit = try value(#"{"upsert": {"elements": [{"id": "c", "description": "Does all the work", "technology": "Swift"}]}}"#)
        edit["id"] = .string(id)
        let edited = await call(tools, "update_c4_model", edit)
        #expect(!edited.failed, "\(edited.text)")
        // Removing a container removes its component and every relationship that refers to them.
        var removal = try value(#"{"remove": {"elements": ["c"], "decisions": ["7"]}, "dryRun": true}"#)
        removal["id"] = .string(id)
        let preview = await call(tools, "update_c4_model", removal)
        #expect(!preview.failed && preview.json["dryRun"] as? Bool == true, "\(preview.text)")
        removal["dryRun"] = false
        let removed = await call(tools, "update_c4_model", removal)
        #expect(Set(removed.json["removed"] as? [String] ?? []).isSuperset(of: ["element c", "element k", "relationship u → c", "decisions 7"]), "\(removed.text)")
        let read = await call(tools, "get_c4_model", ["id": .string(id)])
        let model = try #require(read.json["model"] as? [String: Any])
        #expect((model["elements"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["s", "u"])
        #expect(model["summary"] as? String == "Built in parts." && model["decisions"] == nil)
        let invalid = await call(tools, "update_c4_model", ["id": .string(id), "upsert": ["relationships": [["from": "u", "to": "missing", "label": "x"]]]])
        #expect(invalid.failed && invalid.text.contains("u → missing"), "\(invalid.text)")
    }

    @Test func longTextIsKeptWholeAndDrawnShort() async throws {
        let (workspace, tools) = setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let long = String(repeating: "Responsibility and data it owns. ", count: 45)
        var model = try shop()
        var catalog = try #require(model["elements"]?.arrayValue)
        catalog[3] = .object((try #require(catalog[3].objectValue)).merging(["description": .string(long)]) { $1 })
        model["elements"] = .array(catalog)
        var edges = try #require(model["relationships"]?.arrayValue)
        edges[4] = .object((try #require(edges[4].objectValue)).merging(["label": .string(String(repeating: "Calls the API ", count: 15))]) { $1 })
        model["relationships"] = .array(edges)
        let created = await call(tools, "create_c4_model", model)
        #expect(!created.failed, "\(created.text)")
        let id = try #require(created.json["id"] as? String)
        let drawn = try elements(workspace, id).compactMap { $0["text"] as? String }
        #expect(drawn.contains { $0.contains("Responsibility") && $0.contains("…") } && !drawn.contains { $0.contains(long) })
        let exported = await call(tools, "get_c4_model", ["id": .string(id), "format": "structurizr"])
        let dsl = try #require(exported.json["text"] as? String)
        #expect(dsl.contains(long.trimmingCharacters(in: .whitespaces)))
    }

    @Test func lintNamesTheRelationshipAndFrameOfAnArrow() {
        func box(_ id: String, _ x: CGFloat, label: String) -> [[String: Any]] {
            var shape = DiagramBuilder.base("rectangle", CGRect(x: x, y: 0, width: 100, height: 60), id: id)
            shape["frameId"] = "f"
            var text = DiagramBuilder.text(label, CGRect(x: x + 10, y: 20, width: 80, height: 20), size: 16)
            text["containerId"] = id
            text["frameId"] = "f"
            shape["boundElements"] = [["id": text["id"]!, "type": "text"]]
            return [shape, text]
        }
        var arrow = DiagramBuilder.base("arrow", CGRect(x: 100, y: 30, width: 300, height: 0), id: "arrow")
        arrow["points"] = [[0, 0], [300, 0]]
        arrow["startBinding"] = ["elementId": "a", "focus": 0, "gap": 8]
        arrow["endBinding"] = ["elementId": "c", "focus": 0, "gap": 8]
        arrow["customData"] = ["c4Relationship": "api → db"]
        arrow["frameId"] = "f"
        var frame = DiagramBuilder.base("frame", CGRect(x: -50, y: -50, width: 600, height: 200), id: "f")
        frame["name"] = "2 · Containers · Shop"
        let scene = box("a", 0, label: "API") + box("b", 200, label: "Cache") + box("c", 400, label: "DB") + [arrow, frame]
        let warnings = SceneLint.warnings(scene)
        #expect(warnings.contains { $0.contains("\"relationship api → db\"") && $0.contains("passes through \"Cache\" in frame \"2 · Containers · Shop\"") }, "\(warnings)")
    }
}

import Foundation
@testable import LocalCore
@testable import LocalMCP
import MCP
import Testing

/// One test per problem an agent met while converting a free-form architecture drawing into a C4 model.
struct AgentFeedbackTests {
    private func call(_ tools: DiagramTools, _ name: String, _ arguments: [String: Value]) async -> (json: [String: Any], text: String, failed: Bool) {
        let result = await tools.call(.init(name: name, arguments: arguments))
        let text = result.content.compactMap { item -> String? in
            if case .text(let text, _, _) = item { return text }
            return nil
        }.first ?? ""
        let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        return (json, text, result.isError == true)
    }

    private func setup() throws -> (Workspace, DiagramTools, URL) {
        let workspace = temporaryWorkspace()
        let shared = workspace.root.appending(path: "Shared", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        _ = try FolderAccess(workspace: workspace).add(shared)
        return (workspace, DiagramTools(workspace: workspace, port: 3077, editorVersion: "test"), shared)
    }

    private func elements(_ workspace: Workspace, _ id: String) throws -> [[String: Any]] {
        let record = try DiagramLibrary(workspace).load(try #require(UUID(uuidString: id)))
        let scene = try #require(JSONSerialization.jsonObject(with: record.scene) as? [String: Any])
        return try #require(scene["elements"] as? [[String: Any]])
    }

    /// Two systems with containers, externals related to each other, people, async and UML relationships,
    /// a database, tags, code members, a dynamic view and a deployment.
    private var model: [String: Value] {
        [
            "title": "Studio", "system": "studio",
            "elements": [
                ["id": "owner", "kind": "person", "name": "Owner", "description": "Queues work"],
                ["id": "studio", "kind": "system", "name": "Studio", "description": "Runs work", "technology": "Swift"],
                ["id": "lib", "kind": "system", "name": "Library", "description": "Agent framework", "technology": "SwiftPM"],
                ["id": "clis", "kind": "system", "name": "Agent CLIs", "description": "Vendor CLIs", "external": true],
                ["id": "clouds", "kind": "system", "name": "Model clouds", "description": "Hosted models", "external": true],
                ["id": "dev", "kind": "person", "name": "Contributor", "description": "Changes the library"],
                ["id": "github", "kind": "system", "name": "GitHub", "description": "CI and releases", "external": true],
                ["id": "runner", "kind": "container", "parent": "studio", "name": "Runner", "description": "Drains work", "technology": "Swift", "tags": ["worker"]],
                ["id": "db", "kind": "container", "parent": "studio", "name": "studio.db", "description": "State", "technology": "SQLite", "shape": "database"],
                ["id": "core", "kind": "container", "parent": "lib", "name": "Core", "description": "Protocols", "technology": "Swift library"],
                ["id": "sched", "kind": "component", "parent": "runner", "name": "Scheduler", "description": "Picks work"],
                ["id": "graph", "kind": "component", "parent": "runner", "name": "Graph", "description": "Runs steps"],
                ["id": "llm", "kind": "code", "parent": "graph", "name": "LLM", "description": "Model seam", "technology": "protocol",
                 "members": ["+complete(request) async throws -> Completion"]],
                ["id": "mock", "kind": "code", "parent": "graph", "name": "MockLLM", "description": "Fixture", "technology": "struct"]
            ],
            "relationships": [
                ["from": "owner", "to": "studio", "label": "Queues work"],
                ["from": "studio", "to": "clis", "label": "Spawns", "technology": "Process", "interaction": "async"],
                ["from": "clis", "to": "clouds", "label": "Calls models", "technology": "HTTPS"],
                ["from": "owner", "to": "clis", "label": "Signs in"],
                ["from": "dev", "to": "github", "label": "Pushes", "technology": "git"],
                ["from": "owner", "to": "runner", "label": "Starts"],
                ["from": "runner", "to": "db", "label": "Reads and writes", "technology": "SQLite"],
                ["from": "runner", "to": "clis", "label": "Spawns", "technology": "Process", "interaction": "async"],
                ["from": "runner", "to": "core", "label": "Links", "technology": "SwiftPM"],
                ["from": "sched", "to": "graph", "label": "Runs"],
                ["from": "graph", "to": "db", "label": "Checkpoints", "technology": "SQLite"],
                ["from": "mock", "to": "llm", "label": "Implements", "uml": "implements"]
            ],
            "dynamicViews": [[
                "id": "work", "title": "One work item", "scope": "runner",
                "steps": [["from": "owner", "to": "runner", "label": "Queue"], ["from": "sched", "to": "graph", "label": "Run"],
                          ["from": "graph", "to": "db", "label": "Checkpoint"], ["from": "db", "to": "graph", "label": "Resume"]]
            ]],
            "deployments": [[
                "id": "prod", "title": "Owner Mac",
                "nodes": [["id": "mac", "name": "Mac", "technology": "macOS"],
                          ["id": "session", "name": "User session", "parent": "mac", "instances": ["runner", "db"]],
                          ["id": "keychain", "name": "Keychain", "parent": "mac", "technology": "Security"],
                          ["id": "cloud", "name": "Vendor cloud", "instances": ["clouds"]]],
                "relationships": [["from": "runner", "to": "keychain", "label": "Reads token"]]
            ]]
        ]
    }

    @Test func modelWithEveryViewKindBuildsCleanFramesWithKeys() async throws {
        let (workspace, tools, _) = try setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let created = await call(tools, "create_c4_model", model)
        #expect(!created.failed, "\(created.text)")
        #expect(created.json["warnings"] == nil, "\(created.text)")
        let views = try #require(created.json["views"] as? [[String: String]])
        let frames = views.compactMap { $0["frameId"] }
        // Several systems, plus landscape (the contributor and GitHub relate to no system with a context view), dynamic and deployment.
        for frame in ["c4:context:studio", "c4:container:studio", "c4:component:runner", "c4:code:graph", "c4:context:lib",
                      "c4:container:lib", "c4:landscape", "c4:dynamic:work", "c4:deployment:prod"] {
            #expect(frames.contains(frame), "missing \(frame) in \(frames)")
        }
        let all = try elements(workspace, try #require(created.json["id"] as? String))
        for frame in frames {
            let inside = all.filter { $0["frameId"] as? String == frame }
            #expect(inside.contains { ($0["customData"] as? [String: Any])?["role"] as? String == "legend" }, "no key in \(frame)")
            #expect(inside.contains { $0["type"] as? String == "text" && $0["fontSize"] as? Double == 28 }, "no title in \(frame)")
        }
        // Neighbours related to each other are drawn in the context view (Owner → Agent CLIs), and so is what a neighbour
        // without its own context view relates to (Agent CLIs → Model clouds, dashed). Relationships no context view can
        // hold (Contributor → GitHub) appear in the landscape.
        func arrows(_ frame: String) -> Int {
            all.filter { $0["frameId"] as? String == frame && $0["type"] as? String == "arrow" && $0["startBinding"] != nil }.count
        }
        #expect(arrows("c4:context:studio") == 4)
        #expect(all.contains { $0["frameId"] as? String == "c4:context:studio" && $0["strokeStyle"] as? String == "dashed"
                    && ($0["customData"] as? [String: Any])?["c4Element"] as? String == "clouds" })
        #expect(arrows("c4:landscape") == 5)
        // Async relationships are dashed, UML realization uses a hollow triangle, a database gets a cylinder cap.
        #expect(all.contains { $0["type"] as? String == "arrow" && $0["strokeStyle"] as? String == "dashed" && $0["startBinding"] != nil })
        #expect(all.contains { $0["endArrowhead"] as? String == "triangle_outline" && $0["startBinding"] != nil })
        #expect(all.contains { ($0["customData"] as? [String: Any])?["role"] as? String == "decoration" })
        #expect(all.contains { ($0["text"] as? String)?.contains("+complete(request)") == true && $0["textAlign"] as? String == "left" })
        #expect(all.contains { ($0["text"] as? String)?.contains("«worker»") == true })
        // Deployment nodes are dashed boundaries around their instances.
        let deployment = all.filter { $0["frameId"] as? String == "c4:deployment:prod" }
        #expect(deployment.filter { ($0["customData"] as? [String: Any])?["role"] as? String == "boundary" }.count == 3)
        #expect(deployment.contains { ($0["customData"] as? [String: Any])?["c4Element"] as? String == "runner" })
        for view in views {
            let render = await tools.call(.init(name: "render_diagram", arguments: ["id": .string(created.json["id"] as! String), "frameId": .string(view["frameId"]!), "maxSize": 256]))
            guard case .image = render.content.first else { Issue.record("no PNG for \(view)"); continue }
        }
    }

    @Test func dryRunValidatesWithoutSavingAndErrorsNameEndpoints() async throws {
        let (workspace, tools, _) = try setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        var dry = model
        dry["dryRun"] = true
        let checked = await call(tools, "create_c4_model", dry)
        #expect(!checked.failed && checked.json["dryRun"] as? Bool == true && (checked.json["views"] as? [Any])?.count == 9, "\(checked.text)")
        #expect(try DiagramLibrary(workspace).list().items.isEmpty)
        var strict = model
        strict["contextDepth"] = 1
        strict["dryRun"] = true
        let direct = await call(tools, "create_c4_model", strict)
        #expect(!direct.failed && (direct.json["warnings"] as? [Any])?.isEmpty == true, "\(direct.text)")
        var broken = model
        broken["relationships"] = .array((model["relationships"]?.arrayValue ?? []) + [["from": "sched", "to": "studio", "label": "Belongs"]])
        let failure = await call(tools, "create_c4_model", broken)
        #expect(failure.failed && failure.text.contains("(sched → studio)"), "\(failure.text)")
    }

    @Test func modelReadsBackInEveryFormatAndFromAFile() async throws {
        let (workspace, tools, shared) = try setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let file = shared.appending(path: "model.json")
        try JSONEncoder().encode(model).write(to: file)
        let created = await call(tools, "create_c4_model", ["path": .string(file.path), "title": "From file"])
        #expect(!created.failed && created.json["title"] as? String == "From file", "\(created.text)")
        let id = try #require(created.json["id"] as? String)

        let json = await call(tools, "get_c4_model", ["id": .string(id)])
        let stored = try #require(json.json["model"] as? [String: Any])
        #expect((stored["elements"] as? [Any])?.count == model["elements"]?.arrayValue?.count && stored["path"] == nil)
        let dsl = await call(tools, "get_c4_model", ["id": .string(id), "format": "structurizr"])
        let text = try #require(dsl.json["text"] as? String)
        for fragment in ["workspace \"From file\"", "studio = softwareSystem", "lib = softwareSystem", "= containerInstance runner",
                         "deploymentEnvironment \"Owner Mac\"", "dynamic studio", "scope widened from runner", "systemLandscape", "\"Async\"", "shape Cylinder"] {
            #expect(text.contains(fragment), "DSL lacks \(fragment)")
        }
        #expect(text.filter { $0 == "{" }.count == text.filter { $0 == "}" }.count)
        let puml = await call(tools, "get_c4_model", ["id": .string(id), "format": "plantuml"])
        let pumlViews = try #require(puml.json["views"] as? [[String: String]])
        #expect(pumlViews.count == 9 && pumlViews.allSatisfy { $0["text"]!.hasPrefix("@startuml") && $0["text"]!.contains("@enduml") })
        #expect(pumlViews.contains { $0["text"]!.contains("..|>") } && pumlViews.contains { $0["text"]!.contains("Deployment_Node(") })
        #expect(pumlViews.filter { !$0["frameId"]!.hasPrefix("c4:code") }.allSatisfy { $0["text"]!.contains("SHOW_LEGEND()") })
        let out = shared.appending(path: "docs/c4/model.md")
        let written = await call(tools, "get_c4_model", ["id": .string(id), "format": "mermaid", "path": .string(out.path)])
        #expect(!written.failed, "\(written.text)")
        let markdown = try String(contentsOf: out, encoding: .utf8)
        #expect(markdown.contains("```mermaid\nC4Context") && markdown.contains("C4Deployment") && markdown.contains("classDiagram"))
        let plain = await call(tools, "create_diagram", ["title": "Plain", "nodes": [["id": "a", "label": "A"]]])
        #expect(await call(tools, "get_c4_model", ["id": .string(plain.json["id"] as! String)]).text.contains("not made by create_c4_model"))
    }

    @Test func describeListsLabelsAndConnectionsFromTheLibraryOrAFile() async throws {
        let (workspace, tools, shared) = try setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let created = await call(tools, "create_diagram", ["title": "Flow", "nodes": [["id": "a", "label": "Request"], ["id": "b", "label": "Response"]],
                                                           "edges": [["from": "a", "to": "b", "label": "answers"]]])
        let id = try #require(created.json["id"] as? String)
        let described = await call(tools, "describe_diagram", ["id": .string(id)])
        let arrows = try #require(described.json["arrows"] as? [[String: Any]])
        #expect(arrows.first?["fromLabel"] as? String == "Request" && arrows.first?["toLabel"] as? String == "Response"
                && arrows.first?["label"] as? String == "answers")
        #expect((described.json["shapes"] as? [Any])?.count == 2)
        let path = shared.appending(path: "nested/new/flow.excalidraw").path
        #expect(await call(tools, "export_diagram", ["id": .string(id), "path": .string(path)]).failed == false)
        let fromFile = await call(tools, "describe_diagram", ["path": .string(path)])
        #expect((fromFile.json["arrows"] as? [Any])?.count == 1, "\(fromFile.text)")
        #expect(await call(tools, "describe_diagram", ["id": .string(id), "frameId": "nope"]).text.contains("No frame has the ID nope"))
    }

    @Test func overlapsAreAllListedOrResolvedAndTablesNeverOverlap() async throws {
        let (workspace, tools, _) = try setup()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let crowded: [String: Value] = ["title": "T", "nodes": [
            ["id": "a", "label": "A", "x": 0, "y": 0], ["id": "b", "label": "B", "x": 100, "y": 0],
            ["id": "c", "label": "C", "shape": "ellipse", "x": 0, "y": 40]]]
        let failure = await call(tools, "create_diagram", crowded)
        #expect(failure.failed && failure.text.contains("\"a\"") && failure.text.contains("\"b\"") && failure.text.contains("\"c\"")
                && failure.text.contains("avoidOverlaps"), "\(failure.text)")
        var resolved = crowded
        resolved["avoidOverlaps"] = true
        resolved["dryRun"] = true
        let dry = await call(tools, "create_diagram", resolved)
        let frames = try #require(dry.json["nodes"] as? [[String: Any]])
        #expect(frames.count == 3 && (dry.json["warnings"] as? [Any])?.isEmpty == true, "\(dry.text)")
        #expect(try DiagramLibrary(workspace).list().items.isEmpty)
        // A table of wide ellipses and long labels in the same row, with skip and return arrows, has no warnings.
        var nodes: [Value] = [], edges: [Value] = []
        for i in 0..<5 {
            nodes.append(["id": .string("n\(i)"), "label": .string("Step \(i) with a fairly long label that wraps"), "row": 0, "column": .int(i),
                          "shape": i == 2 ? "ellipse" : "rectangle"])
        }
        for (from, to, label) in [(0, 1, "1 queue_work · CLI"), (1, 2, "2 insert work row · SQLite"), (3, 2, "3 expire leases, claim repo lease"),
                                  (3, 4, "4 Workflow.run"), (2, 4, "6 checkpoint after each step"), (4, 0, "7 report back to the owner"),
                                  (1, 0, "8 acknowledge")] {
            edges.append(["from": .string("n\(from)"), "to": .string("n\(to)"), "label": .string(label)])
        }
        let table = await call(tools, "create_diagram", ["title": "Flow", "nodes": .array(nodes), "edges": .array(edges)])
        #expect(!table.failed && table.json["warnings"] == nil, "\(table.text)")
    }

    @Test func arrowsFindAWayIntoEnclosedShapesWithoutCrossing() throws {
        // A target inside a ring of eight nodes, sources outside it, and a diagonal across the whole table.
        var nodes: [String] = [], edges: [String] = []
        for row in 0..<3 { for column in 0..<5 where !(row == 1 && column == 2) && (column > 0 && column < 4 || row == 1 || row == 0 && column == 0 || row == 2 && column == 4) {
            nodes.append(#"{"id":"r\#(row)c\#(column)","label":"Node \#(row)·\#(column) with a longer label","row":\#(row),"column":\#(column)}"#)
        } }
        nodes.append(#"{"id":"center","label":"Enclosed target","row":1,"column":2}"#)
        for (from, label) in [("r1c0", "enters from the left"), ("r1c4", "enters from the right"), ("r0c0", "crosses the table")] {
            edges.append(#"{"from":"\#(from)","to":"\#(from == "r0c0" ? "r2c4" : "center")","label":"\#(label)"}"#)
        }
        let json = #"{"title":"Ring","nodes":[\#(nodes.joined(separator: ","))],"edges":[\#(edges.joined(separator: ","))]}"#
        let builder = try JSONDecoder().decode(DiagramBuilder.self, from: Data(json.utf8))
        let built = try builder.build()
        #expect(built.crossings.isEmpty, "\(built.crossings)")
        #expect(SceneLint.warnings(built.elements).isEmpty, "\(SceneLint.warnings(built.elements))")
    }

    @Test func lintReportsArrowsThroughShapesAndOverlappingLabels() throws {
        func box(_ id: String, _ x: Double) -> [String: Any] {
            ["id": id, "type": "rectangle", "x": x, "y": 0, "width": 100, "height": 60, "boundElements": [["id": id + "t", "type": "text"]]]
        }
        func label(_ id: String, _ container: String, _ x: Double, _ y: Double) -> [String: Any] {
            ["id": id, "type": "text", "x": x, "y": y, "width": 80, "height": 20, "text": id, "fontSize": 16, "containerId": container]
        }
        let scene: [[String: Any]] = [
            box("left", 0), box("middle", 200), box("right", 400),
            label("leftt", "left", 10, 20), label("middlet", "middle", 210, 20), label("rightt", "right", 410, 20),
            ["id": "through", "type": "arrow", "x": 108, "y": 30, "points": [[0, 0], [284, 0]],
             "startBinding": ["elementId": "left"], "endBinding": ["elementId": "right"], "boundElements": [["id": "l1", "type": "text"]]],
            ["id": "above", "type": "arrow", "x": 108, "y": 20, "points": [[0, 0], [92, -100], [284, 0]],
             "startBinding": ["elementId": "left"], "endBinding": ["elementId": "right"], "boundElements": [["id": "l2", "type": "text"]]],
            label("l1", "through", 210, 20), label("l2", "above", 215, 25)
        ]
        let warnings = SceneLint.warnings(scene)
        #expect(warnings.contains { $0.contains("passes through \"middlet\"") }, "\(warnings)")
        #expect(warnings.contains { $0.hasPrefix("Arrow labels") }, "\(warnings)")
        #expect(warnings.contains { $0.contains("overlaps shape \"middlet\"") }, "\(warnings)")
    }
}

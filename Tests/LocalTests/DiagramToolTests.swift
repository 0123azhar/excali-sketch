import Foundation
@testable import LocalCore
@testable import LocalMCP
import MCP
import Testing

struct DiagramBuilderTests {
    private func build(_ json: String) throws -> [[String: Any]] {
        let builder = try JSONDecoder().decode(DiagramBuilder.self, from: Data(json.utf8))
        let scene = try #require(JSONSerialization.jsonObject(with: builder.scene()) as? [String: Any])
        return try #require(scene["elements"] as? [[String: Any]])
    }

    private func failure(_ json: String) -> String {
        do {
            _ = try build(json)
            return ""
        } catch {
            return error.localizedDescription
        }
    }

    @Test func nodesGrowToFitWrappedLabels() throws {
        let long = String(repeating: "word ", count: 30).trimmingCharacters(in: .whitespaces)
        let elements = try build(#"{"title":"T","nodes":[{"id":"a","label":"A"},{"id":"b","label":"\#(long)"}]}"#)
        let boxes = elements.filter { $0["type"] as? String == "rectangle" }
        let texts = elements.filter { $0["type"] as? String == "text" }
        let small = try #require(boxes.first), large = try #require(boxes.last)
        #expect((large["height"] as! Double) > (small["height"] as! Double))
        let wrapped = try #require(texts.last?["text"] as? String)
        #expect(wrapped.split(separator: "\n").allSatisfy { $0.count <= DiagramBuilder.wrapColumn })
        // The label fits inside its box and is centred in it.
        let label = try #require(texts.last)
        #expect((label["width"] as! Double) <= (large["width"] as! Double))
        #expect((label["height"] as! Double) <= (large["height"] as! Double))
        #expect(abs((label["x"] as! Double) + (label["width"] as! Double) / 2
                    - (large["x"] as! Double) - (large["width"] as! Double) / 2) < 1)
        // Automatic grid columns are as wide as their widest node, so neighbours never overlap.
        #expect((large["x"] as! Double) >= (small["x"] as! Double) + (small["width"] as! Double))
    }

    @Test func errorsNameTheOffendingNodeAndRule() {
        let label = String(repeating: "x", count: DiagramBuilder.maximumLabelLength + 1)
        #expect(failure(#"{"title":"T","nodes":[{"id":"title","label":"\#(label)"}]}"#)
            == "Node \"title\" label has \(label.count) characters; the limit is \(DiagramBuilder.maximumLabelLength).")
        #expect(failure(#"{"title":"T","nodes":[{"id":"a","label":"A"},{"id":"a","label":"B"}]}"#)
            .contains("\"a\" is used more than once"))
        #expect(failure(#"{"title":"T","nodes":[{"id":"a","label":"A"}],"edges":[{"from":"a","to":"zz"}]}"#)
            == "Arrow 0 refers to \"zz\", which is not a node ID.")
    }

    @Test func overlappingNodesAreNamedWithTheirFrames() {
        let message = failure(#"{"title":"T","nodes":[{"id":"left","label":"Left","x":0,"y":0},{"id":"right","label":"Right","x":100,"y":0}]}"#)
        #expect(message.hasPrefix("Nodes \"left\" (x 0…180, y 0…80) and \"right\" (x 100…280, y 0…80) overlap."))
    }

    @Test func arrowsTakeColorAndStyle() throws {
        let elements = try build(##"{"title":"T","nodes":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"edges":[{"from":"a","to":"b","color":"#e03131","style":"dashed"}]}"##)
        let arrow = try #require(elements.first { $0["type"] as? String == "arrow" })
        #expect(arrow["strokeColor"] as? String == "#e03131")
        #expect(arrow["strokeStyle"] as? String == "dashed")
        #expect(failure(#"{"title":"T","nodes":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"edges":[{"from":"a","to":"b","style":"wavy"}]}"#)
            == "Arrow 0 style \"wavy\" must be solid, dashed, or dotted.")
    }
}

struct DiagramFileTests {
    private let scene = Data(#"{"type":"excalidraw","version":2,"elements":[]}"#.utf8)

    @Test func deleteRequiresTheCurrentRevision() throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let library = DiagramLibrary(workspace)
        let first = try library.save(title: "Draft", scene: scene)
        let edited = try library.save(title: "Edited", scene: scene, id: first.id, revision: first.revision)
        #expect(throws: DiagramError.conflict) { try library.delete(first.id, revision: first.revision) }
        try library.delete(first.id, revision: edited.revision)
        #expect(try library.list().items.isEmpty)
        #expect(throws: DiagramError.missing) { try library.delete(first.id, revision: edited.revision) }
    }

    @Test func exportAndImportRoundTripWithoutOverwriting() throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let library = DiagramLibrary(workspace)
        let saved = try library.save(title: "Architecture", scene: scene)
        let file = workspace.root.appending(path: "out.excalidraw")
        try library.export(saved.id, to: file)
        #expect(throws: DiagramError.self) { try library.export(saved.id, to: file) }
        try library.export(saved.id, to: file, overwrite: true)
        let written = try String(contentsOf: file, encoding: .utf8)          // reviewable in git: one key per line
        #expect(written.hasPrefix("{\n") && written.hasSuffix("}\n") && written.split(separator: "\n").count > 5)
        #expect(written.range(of: "\"appState\"")!.lowerBound < written.range(of: "\"elements\"")!.lowerBound)
        #expect(throws: DiagramError.self) {
            try library.export(saved.id, to: workspace.root.appending(path: "missing/out.excalidraw"))
        }
        let imported = try library.importFile(file)
        #expect(imported.title == "Architecture")
        let renamed = try library.importFile(file, title: "Renamed", id: imported.id, revision: imported.revision)
        #expect(renamed.id == imported.id && renamed.title == "Renamed")
        #expect(throws: DiagramError.invalid("No file exists at \(workspace.root.path)/none.excalidraw.")) {
            try library.importFile(workspace.root.appending(path: "none.excalidraw"))
        }
    }
}

struct DiagramToolCallTests {
    private func call(_ tools: DiagramTools, _ name: String, _ arguments: [String: Value]) async -> (text: String, failed: Bool) {
        let result = await tools.call(.init(name: name, arguments: arguments))
        guard case .text(let text, _, _) = result.content.first else { return ("", true) }
        return (text, result.isError == true)
    }

    private func exampleModel() throws -> [String: Value] {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: repo.appending(path: "Examples/swilchain-studio.c4.json"))
        return try JSONDecoder().decode([String: Value].self, from: data)
    }

    @Test func createsNavigableC4FramesAndRendersEachScope() async throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let tools = DiagramTools(workspace: workspace, port: 3077, editorVersion: "test")
        var model = try exampleModel()
        // Separate drill-downs at the same level must keep their own responsibility and links.
        var catalog = try #require(model["elements"]?.arrayValue)
        catalog.append(["id": "save", "kind": "code", "parent": "graph", "name": "save", "description": "Save a checkpoint"])
        model["elements"] = .array(catalog)
        let created = await call(tools, "create_c4_model", model)
        #expect(!created.failed, "\(created.text)")
        let summary = try JSONDecoder().decode([String: Value].self, from: Data(created.text.utf8))
        let id = try #require(summary["id"]?.stringValue)
        let viewList = try #require(summary["views"]?.arrayValue)
        let views = viewList.compactMap(\.objectValue)
        #expect(views.compactMap { $0["level"]?.stringValue } == ["context", "container", "component", "code", "code"])
        #expect(summary["warnings"] == nil)
        let record = try DiagramLibrary(workspace).load(#require(UUID(uuidString: id)))
        let scene = try #require(JSONSerialization.jsonObject(with: record.scene) as? [String: Any])
        let elements = try #require(scene["elements"] as? [[String: Any]])
        let frames = Set(elements.filter { $0["type"] as? String == "frame" }.compactMap { $0["id"] as? String })
        #expect(frames.count == 6 && frames.contains(C4Model.indexFrameID))
        #expect(elements.filter { $0["type"] as? String != "frame" }.allSatisfy { frames.contains($0["frameId"] as? String ?? "") })
        for element in elements {
            guard let target = (element["customData"] as? [String: String])?["c4Target"] else { continue }
            let link = try #require(element["link"] as? String)
            let params = try #require(URLComponents(string: link)?.queryItems)
            #expect(frames.contains(target) && params.contains(.init(name: "element", value: target)) && params.contains(.init(name: "diagram", value: id)))
        }
        let codes = elements.filter { $0["frameId"] as? String == "c4:code:pipeline" }
        #expect(codes.contains { ($0["customData"] as? [String: String])?["c4Element"] == "factory" })
        #expect(!codes.contains { ($0["customData"] as? [String: String])?["c4Element"] == "save" })
        for view in views {
            let result = await tools.call(.init(name: "render_diagram", arguments: ["id": .string(id), "frameId": view["frameId"]!, "maxSize": 320]))
            guard case .image = result.content.first else { Issue.record("Missing PNG for \(view)"); continue }
        }
        let unknown = await call(tools, "render_diagram", ["id": .string(id), "frameId": "missing"])
        #expect(unknown.failed)
        model["id"] = .string(id)
        model["revision"] = summary["revision"]
        model["title"] = "Rebuilt model"
        #expect(await call(tools, "create_c4_model", model).failed == false)
        #expect(await call(tools, "create_c4_model", model).failed)
    }

    @Test func invalidC4ModelDoesNotSaveAPartialDiagram() async throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let tools = DiagramTools(workspace: workspace, port: 3077, editorVersion: "test")
        let original = try exampleModel()
        var malformed = original
        var elements = try #require(original["elements"]?.arrayValue)
        elements.append(["id": "broken", "name": "Broken", "description": "Wrong scope", "kind": "code", "parent": "studio"])
        malformed["elements"] = .array(elements)
        #expect(await call(tools, "create_c4_model", malformed).text.contains("component parent"))
        malformed = original
        malformed["relationships"] = [["from": "missing", "to": "studio", "label": "calls"]]
        #expect(await call(tools, "create_c4_model", malformed).failed)
        #expect(try DiagramLibrary(workspace).list().items.isEmpty)
    }

    @Test func capabilityCatalogMatchesTheServedTools() {
        #expect(MCPCapability.all.map(\.tool) == DiagramTools.definitions.map(\.name))
        #expect(Set(MCPCapability.all.map(\.id)).count == MCPCapability.all.count)
    }

    @Test func c4RelationshipsAndViewsReportPreciseErrors() async throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let tools = DiagramTools(workspace: workspace, port: 3077, editorVersion: "test")
        let original = try exampleModel()
        let relationships = try #require(original["relationships"]?.arrayValue)
        let first = try #require(relationships.first?.objectValue)
        var duplicated = original
        duplicated["relationships"] = .array(relationships + [.object(first.merging(["label": "Also calls"]) { $1 })])
        let duplicate = await call(tools, "create_c4_model", duplicated)
        #expect(duplicate.failed && duplicate.text.contains("Combine them"), "\(duplicate.text)")
        // The opposite direction is a separate fact, such as a callback, and is drawn as its own arrow.
        var reversed = original
        reversed["relationships"] = .array(relationships + [.object(first.merging(["from": first["to"]!, "to": first["from"]!, "label": "Answers"]) { $1 })])
        reversed["dryRun"] = true
        let opposite = await call(tools, "create_c4_model", reversed)
        #expect(!opposite.failed, "\(opposite.text)")
        let system = try #require(original["system"]?.stringValue)
        var crowded = original
        let people = (0..<81).map { i -> Value in
            ["id": .string("person\(i)"), "kind": "person", "name": .string("Person \(i)"), "description": "Uses the system"]
        }
        crowded["elements"] = .array(try #require(original["elements"]?.arrayValue) + people)
        crowded["relationships"] = .array(relationships + (0..<81).map {
            ["from": .string("person\($0)"), "to": .string(system), "label": "Uses"]
        })
        let result = await call(tools, "create_c4_model", crowded)
        #expect(result.failed && result.text.contains("c4:context:\(system)"), "\(result.text)")
        #expect(try DiagramLibrary(workspace).list().items.isEmpty)
    }

    @Test func everyBuildServesTheFileTools() {
        let names = DiagramTools.definitions.map(\.name)
        #expect(names.contains("delete_diagram") && names.contains("import_file") && names.contains("export_diagram"))
    }

    @Test func importExportAndDeleteThroughTools() async throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let tools = DiagramTools(workspace: workspace, port: 3077, editorVersion: "test")
        let created = await call(tools, "create_diagram", ["title": "Flow", "nodes": [["id": "a", "label": "A"]]])
        #expect(!created.failed, "\(created.text)")
        let summary = try #require(JSONSerialization.jsonObject(with: Data(created.text.utf8)) as? [String: Any])
        let id = try #require(summary["id"] as? String)
        let shared = workspace.root.appending(path: "Shared", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let path = shared.appending(path: "flow.excalidraw").path

        let unshared = await call(tools, "export_diagram", ["id": .string(id), "path": .string(path)])
        #expect(unshared.failed && unshared.text.contains("No folders are shared"))
        try FolderAccess(workspace: workspace).add(shared)
        #expect(await call(tools, "export_diagram", ["id": .string(id), "path": .string(path)]).failed == false)
        let exists = await call(tools, "export_diagram", ["id": .string(id), "path": .string(path)])
        #expect(exists.failed && exists.text.contains("already exists"))
        #expect(await call(tools, "export_diagram", ["id": .string(id), "path": .string(path), "overwrite": true]).failed == false)
        let outside = workspace.root.appending(path: "outside.excalidraw").path
        #expect(await call(tools, "export_diagram", ["id": .string(id), "path": .string(outside)]).text
                .contains("outside the folders shared"))
        let escape = shared.path + "/../outside.excalidraw"
        #expect(await call(tools, "export_diagram", ["id": .string(id), "path": .string(escape)]).failed)
        let imported = await call(tools, "import_file", ["path": .string(path), "title": "Copy"])
        #expect(!imported.failed && imported.text.contains("\"title\":\"Copy\""))
        #expect(await call(tools, "import_file", ["path": "relative.excalidraw"]).text.contains("absolute file path"))

        let revision = try #require(summary["revision"] as? String)
        #expect(await call(tools, "delete_diagram", ["id": .string(id), "revision": .string(revision)]).failed == false)
        #expect(try DiagramLibrary(workspace).list().items.count == 1)

        try FolderAccess(workspace: workspace).remove(try #require(FolderAccess(workspace: workspace).folders().first).path)
        #expect(await call(tools, "import_file", ["path": .string(path)]).text.contains("No folders are shared"))
    }

    @Test func decodingErrorsAreReadable() async {
        let tools = DiagramTools(workspace: temporaryWorkspace(), port: 3077, editorVersion: "test")
        let result = await call(tools, "create_diagram", ["title": "T", "nodes": [["id": "a"]]])
        #expect(result.failed && result.text == "Invalid tool inputs: nodes[0].label is required.")
    }
}

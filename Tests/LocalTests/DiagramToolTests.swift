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

    @Test func fileToolsExistOnlyWithFileAccess() {
        let names = { (access: Bool) in DiagramTools.definitions(fileAccess: access).map(\.name) }
        #expect(names(false).contains("delete_diagram"))
        #expect(!names(false).contains("import_file") && !names(false).contains("export_diagram"))
        #expect(names(true).contains("import_file") && names(true).contains("export_diagram"))
    }

    @Test func importExportAndDeleteThroughTools() async throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let tools = DiagramTools(workspace: workspace, port: 3077, editorVersion: "test", fileAccess: true)
        let created = await call(tools, "create_diagram", ["title": "Flow", "nodes": [["id": "a", "label": "A"]]])
        #expect(!created.failed, "\(created.text)")
        let summary = try #require(JSONSerialization.jsonObject(with: Data(created.text.utf8)) as? [String: Any])
        let id = try #require(summary["id"] as? String)
        let path = workspace.root.appending(path: "flow.excalidraw").path

        #expect(await call(tools, "export_diagram", ["id": .string(id), "path": .string(path)]).failed == false)
        let imported = await call(tools, "import_file", ["path": .string(path), "title": "Copy"])
        #expect(!imported.failed && imported.text.contains("\"title\":\"Copy\""))
        #expect(await call(tools, "import_file", ["path": "relative.excalidraw"]).text.contains("absolute file path"))

        let revision = try #require(summary["revision"] as? String)
        #expect(await call(tools, "delete_diagram", ["id": .string(id), "revision": .string(revision)]).failed == false)
        #expect(try DiagramLibrary(workspace).list().items.count == 1)

        let sandboxed = DiagramTools(workspace: workspace, port: 3077, editorVersion: "test")
        #expect(await call(sandboxed, "import_file", ["path": .string(path)]).text == "Unknown Excalidraw tool.")
    }

    @Test func decodingErrorsAreReadable() async {
        let tools = DiagramTools(workspace: temporaryWorkspace(), port: 3077, editorVersion: "test")
        let result = await call(tools, "create_diagram", ["title": "T", "nodes": [["id": "a"]]])
        #expect(result.failed && result.text == "Invalid tool inputs: nodes[0].label is required.")
    }
}

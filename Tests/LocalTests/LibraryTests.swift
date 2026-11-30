import Foundation
import LocalCore
import Testing

struct LibraryTests {
    @Test func revisionPreventsLostWrites() throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let library = DiagramLibrary(workspace)
        let scene = Data(#"{"type":"excalidraw","version":2,"elements":[]}"#.utf8)
        let first = try library.save(title: "Initial", scene: scene)
        let latest = try library.save(title: "Edited", scene: scene, id: first.id, revision: first.revision)
        #expect(first.revision != latest.revision)
        #expect(throws: DiagramError.conflict) {
            try library.save(title: "Stale", scene: scene, id: first.id, revision: first.revision)
        }
        #expect(try library.load(first.id).summary.title == "Edited")
        #expect(try library.list().items.count == 1)
    }

    @Test func updatesThatOmitFilesRetainAttachments() throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let library = DiagramLibrary(workspace)
        let scene = Data(#"{"type":"excalidraw","version":2,"elements":[],"files":{"asset":{"id":"asset","dataURL":"data:image/png;base64,AAAA"}}}"#.utf8)
        let diagram = try library.save(title: "Original", scene: scene)
        let replacement = Data(#"{"type":"excalidraw","version":2,"elements":[]}"#.utf8)
        try library.save(title: "Revised", scene: replacement, id: diagram.id, revision: diagram.revision)
        let data = try library.load(diagram.id).scene
        let record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let files = try #require(record["files"] as? [String: Any])
        #expect(files["asset"] != nil)
    }

    @Test func invalidOrOversizedInputDoesNotCreateFiles() throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let library = DiagramLibrary(workspace)
        #expect(throws: DiagramError.self) {
            try library.save(title: "Wrong type", scene: Data(#"{"type":"wrong","version":2,"elements":[]}"#.utf8))
        }
        #expect(throws: DiagramError.tooLarge) {
            try library.save(title: "Too big", scene: Data(count: DiagramLibrary.maximumBytes + 1))
        }
        #expect(try library.list().items.isEmpty)
    }

    @Test func generatesEditableShapesAndArrows() throws {
        let input = Data(#"{"title":"Flow","nodes":[{"id":"first","label":"First"},{"id":"last","label":"Last"}],"edges":[{"from":"first","to":"last","label":"Next"}]}"#.utf8)
        let builder = try JSONDecoder().decode(DiagramBuilder.self, from: input)
        let output = try #require(JSONSerialization.jsonObject(with: builder.scene()) as? [String: Any])
        let items = try #require(output["elements"] as? [[String: Any]])
        #expect(items.compactMap { $0["type"] as? String } == ["arrow", "text", "rectangle", "text", "rectangle", "text"])
        let fields = try #require(items[0]["boundElements"] as? [[String: String]])
        #expect(fields.first?["id"] == items[1]["id"] as? String)
    }
}

func temporaryWorkspace() -> Workspace {
    Workspace(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
}

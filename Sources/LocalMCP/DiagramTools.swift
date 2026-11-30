import Foundation
import LocalCore
import MCP

public func makeDiagramMCPServer(workspace: Workspace, port: Int? = nil, editorVersion: String? = nil) async -> Server {
    let service = Server(name: "excalidraw-local", version: Workspace.version,
        instructions: "Create editable diagrams in the local Excalidraw library. Use create_diagram for shapes and arrows or save_scene for complete Excalidraw JSON. To replace a scene, get its current revision first. Open the returned editorURL when the macOS server is running.",
        capabilities: .init(tools: .init()))
    let tools = DiagramTools(workspace: workspace, port: port, editorVersion: editorVersion)
    await service.withMethodHandler(ListTools.self) { _ in .init(tools: DiagramTools.definitions) }
    await service.withMethodHandler(CallTool.self) { request in await tools.call(request) }
    return service
}

private struct DiagramTools: Sendable {
    let workspace: Workspace
    let port: Int?
    let editorVersion: String?

    static let definitions: [Tool] = [
        tool("get_server_status", "Check whether the local editor is running and get its URL.",
             schema: object([:]), readOnly: true),
        tool("list_diagrams", "List saved diagrams, newest first, with IDs, revisions, and editor URLs.",
             schema: object([
                "offset": ["type": "integer", "minimum": 0],
                "limit": ["type": "integer", "minimum": 1, "maximum": 100, "default": 50]
             ]), readOnly: true),
        tool("get_diagram", "Read a saved diagram and its revision. Embedded files are omitted unless requested. An update without files retains existing attachments.",
             schema: object(["id": id, "includeFiles": ["type": "boolean", "default": false]],
                            required: ["id"]), readOnly: true),
        tool("create_diagram", "Create a diagram from labeled rectangles, ellipses, diamonds, and arrows. Omit coordinates for a grid or set x and y to position nodes on the canvas.",
             schema: object([
                "title": title,
                "nodes": [
                    "type": "array", "minItems": 1, "maxItems": 80,
                    "items": object([
                        "id": ["type": "string", "minLength": 1, "maxLength": 64],
                        "label": ["type": "string", "minLength": 1, "maxLength": 100],
                        "shape": ["type": "string", "enum": ["rectangle", "ellipse", "diamond"]],
                        "x": ["type": "number", "minimum": -100000, "maximum": 100000],
                        "y": ["type": "number", "minimum": -100000, "maximum": 100000],
                        "color": ["type": "string", "pattern": "^#[A-Fa-f0-9]{6}$"]
                    ], required: ["id", "label"])
                ],
                "edges": [
                    "type": "array", "maxItems": 150,
                    "items": object([
                        "from": ["type": "string"], "to": ["type": "string"],
                        "label": ["type": "string", "maxLength": 100]
                    ], required: ["from", "to"])
                ]
             ], required: ["title", "nodes"]), readOnly: false),
        tool("save_scene", "Save a complete version 2 Excalidraw scene. Omit ID and revision to create a diagram. Include both to replace an existing diagram.",
             schema: object([
                "title": title, "id": id, "revision": ["type": "string", "pattern": "^[a-f0-9]{64}$"],
                "scene": [
                    "type": "object", "required": ["type", "version", "elements"],
                    "properties": [
                        "type": ["const": "excalidraw"],
                        "version": ["const": 2],
                        "elements": ["type": "array", "items": ["type": "object"], "maxItems": 20000],
                        "appState": ["type": "object"], "files": ["type": "object"]
                    ]
                ]
             ], required: ["title", "scene"]), readOnly: false, replaces: true)
    ]

    private static var id: Value { ["type": "string", "format": "uuid"] }
    private static var title: Value { ["type": "string", "minLength": 1, "maxLength": 100] }

    private static func object(_ properties: [String: Value], required: [String] = []) -> Value {
        ["type": "object", "properties": .object(properties), "required": .array(required.map(Value.string)),
         "additionalProperties": false]
    }

    private static func tool(_ name: String, _ description: String, schema: Value,
                             readOnly: Bool, replaces: Bool = false) -> Tool {
        Tool(name: name, description: description, inputSchema: schema, annotations: .init(
            readOnlyHint: readOnly, destructiveHint: replaces, idempotentHint: readOnly, openWorldHint: false))
    }

    func call(_ request: CallTool.Parameters) async -> CallTool.Result {
        let arguments = request.arguments ?? [:]
        let library = DiagramLibrary(workspace)
        do {
            let settings = try port.map { ServerSettings(port: $0) } ?? workspace.settings()
            try settings.validate()
            let result: [String: Any]
            switch request.name {
            case "get_server_status":
                result = await status(settings)
            case "list_diagrams":
                let list = try library.list(offset: integer("offset", from: arguments, default: 0),
                                            limit: integer("limit", from: arguments, default: 50))
                result = ["diagrams": list.items.map { $0.json(settings: settings) },
                          "nextOffset": list.nextOffset as Any? ?? NSNull()]
            case "get_diagram":
                let id = try identifier(arguments["id"])
                let includeFiles = try boolean("includeFiles", from: arguments)
                let record = try library.load(id)
                var payload = try record.json(settings: settings)
                if !includeFiles, var scene = payload["scene"] as? [String: Any],
                   let files = scene["files"] as? [String: Any], !files.isEmpty {
                    payload["omittedFileCount"] = files.count
                    scene.removeValue(forKey: "files")
                    payload["scene"] = scene
                }
                result = payload
            case "create_diagram":
                let builder = try JSONDecoder().decode(DiagramBuilder.self, from: JSONEncoder().encode(arguments))
                let saved = try library.save(title: builder.title, scene: builder.scene())
                result = saved.json(settings: settings)
            case "save_scene":
                guard let title = arguments["title"]?.stringValue, let scene = arguments["scene"]?.objectValue else {
                    throw LocalError("Provide a title and a version 2 Excalidraw scene.")
                }
                let id = try arguments["id"].map { try identifier($0) }
                let revision = try arguments["revision"].map { value in
                    guard let text = value.stringValue else { throw LocalError("Provide the current revision.") }
                    return text
                }
                let saved = try library.save(title: title, scene: JSONEncoder().encode(scene), id: id, revision: revision)
                result = saved.json(settings: settings)
            default:
                throw LocalError("Unknown Excalidraw tool.")
            }
            let bytes = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
            return response(String(decoding: bytes, as: UTF8.self))
        } catch let error as DecodingError {
            return response("Invalid tool inputs. \(error)", failed: true)
        } catch {
            return response(error.localizedDescription, failed: true)
        }
    }

    private func response(_ message: String, failed: Bool = false) -> CallTool.Result {
        .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: failed)
    }

    private func identifier(_ value: Value?) throws -> UUID {
        guard let string = value?.stringValue, let id = UUID(uuidString: string) else {
            throw LocalError("Provide a diagram ID from list_diagrams.")
        }
        return id
    }

    private func integer(_ key: String, from arguments: [String: Value], default fallback: Int) throws -> Int {
        guard let value = arguments[key] else { return fallback }
        guard let integer = value.intValue else { throw LocalError("Provide an integer for \(key).") }
        return integer
    }

    private func boolean(_ key: String, from arguments: [String: Value]) throws -> Bool {
        guard let value = arguments[key] else { return false }
        guard let boolean = value.boolValue else { throw LocalError("Provide a boolean for \(key).") }
        return boolean
    }

    private func status(_ settings: ServerSettings) async -> [String: Any] {
        var result: [String: Any] = ["running": false, "editorURL": settings.editorURL.absoluteString]
        if let editorVersion {
            result["running"] = true
            result["editorVersion"] = editorVersion
            return result
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let url = settings.editorURL.appending(path: "healthz")
        if let (data, response) = try? await session.data(from: url),
           let status = response as? HTTPURLResponse, status.statusCode == 200,
           status.url == url,
           let health = (try? JSONSerialization.jsonObject(with: data)) as? [String: String],
           health["service"] == "excalidraw-local", health["status"] == "ok",
           let version = health["version"] {
            result["running"] = true
            result["editorVersion"] = version
        }
        return result
    }
}

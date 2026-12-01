import Foundation
import LocalCore
import LocalHTTP
import Testing

struct ServerTests {
    @Test func startsAndProtectsSharedLibrary() async throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try workspace.prepare()
        let editor = workspace.root.appending(path: "Bundled")
        try fixture(at: editor, version: "0.18.1")
        let server = try await LocalServer.start(port: 0, repository: .init(workspace: workspace, bundled: editor))
        do {
            try await exerciseServer(port: server.port, workspace: workspace)
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

    @Test func authenticatedStreamableHTTPSharesTheDiagramLibrary() async throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try workspace.prepare()
        let editor = workspace.root.appending(path: "Bundled")
        try fixture(at: editor, version: "0.18.1")
        let token = UUID().uuidString
        let server = try await LocalServer.start(port: 0, repository: .init(workspace: workspace, bundled: editor),
                                                mcpToken: token)
        do {
            try await exerciseMCP(port: server.port, token: token, workspace: workspace)
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

    private func exerciseMCP(port: Int, token: String, workspace: Workspace) async throws {
        let url = ServerSettings(port: port).editorURL.appending(path: "mcp")
        func rpc(_ method: String, id: Int? = 1, params: [String: Any] = [:],
                 authenticated: Bool = true, origin: String? = nil) async throws -> (Data, Int) {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if authenticated { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
            if method != "initialize" {
                request.setValue("2025-11-25", forHTTPHeaderField: "MCP-Protocol-Version")
            }
            var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
            if let id { message["id"] = id }
            request.httpBody = try JSONSerialization.data(withJSONObject: message)
            return try await self.request(request)
        }

        let initialization: [String: Any] = [
            "protocolVersion": "2025-11-25", "capabilities": [:],
            "clientInfo": ["name": "test", "version": "1"]
        ]
        #expect(try await rpc("initialize", params: initialization, authenticated: false).1 == 401)
        #expect(try await rpc("initialize", params: initialization, origin: "https://example.test").1 == 403)
        let (handshake, status) = try await rpc("initialize", params: initialization)
        #expect(status == 200)
        #expect(String(decoding: handshake, as: UTF8.self).contains("2025-11-25"))
        #expect(try await rpc("notifications/initialized", id: nil).1 == 202)
        let (tools, toolsStatus) = try await rpc("tools/list")
        #expect(toolsStatus == 200)
        #expect(String(decoding: tools, as: UTF8.self).contains("create_diagram"))
        #expect(String(decoding: tools, as: UTF8.self).contains("delete_diagram"))
        #expect(String(decoding: tools, as: UTF8.self).contains("import_file"))
        #expect(String(decoding: tools, as: UTF8.self).contains("export_diagram"))

        let (result, resultStatus) = try await rpc("tools/call", params: [
            "name": "create_diagram",
            "arguments": ["title": "Via HTTP", "nodes": [["id": "one", "label": "One"]]]
        ])
        #expect(resultStatus == 200)
        #expect(String(decoding: result, as: UTF8.self).contains("Via HTTP"))
        #expect(try DiagramLibrary(workspace).list().items.first?.title == "Via HTTP")

        // The Store build's only MCP route can render, since rendering needs no file access.
        #expect(String(decoding: tools, as: UTF8.self).contains("render_diagram"))
        let id = try #require(DiagramLibrary(workspace).list().items.first?.id.uuidString)
        let (rendered, renderStatus) = try await rpc("tools/call", params: [
            "name": "render_diagram", "arguments": ["id": id, "maxSize": 200]
        ])
        #expect(renderStatus == 200)
        let text = String(decoding: rendered, as: UTF8.self)
        #expect(text.contains("\"image\"") && text.contains("image/png") && !text.contains("\"isError\":true"))

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let example = try Data(contentsOf: root.appending(path: "Examples/swilchain-studio.c4.json"))
        let model = try JSONSerialization.jsonObject(with: example)
        let (created, httpStatus) = try await rpc("tools/call", params: ["name": "create_c4_model", "arguments": model])
        #expect(httpStatus == 200)
        let responseText = String(decoding: created, as: UTF8.self)
        #expect(!responseText.contains("\"isError\":true") && responseText.contains("c4:code:pipeline"))
        let modelID = try #require(DiagramLibrary(workspace).list().items.first { $0.title.contains("workflow execution") }?.id.uuidString)
        for frame in ["c4:context:studio", "c4:container:studio", "c4:component:runner", "c4:code:pipeline"] {
            let (png, status) = try await rpc("tools/call", params: ["name": "render_diagram",
                "arguments": ["id": modelID, "frameId": frame, "maxSize": 200]])
            #expect(status == 200 && String(decoding: png, as: UTF8.self).contains("image/png"))
        }

    }

    private func exerciseServer(port: Int, workspace: Workspace) async throws {
        let settings = ServerSettings(port: port)
        let origin = settings.address
        let root = settings.editorURL
        let (page, pageStatus) = try await request(root)
        #expect(pageStatus == 200)
        #expect(String(decoding: page, as: UTF8.self).contains("Excalidraw fixture"))

        let (_, wrongOrigin) = try await save(root, origin: "https://example.test")
        #expect(wrongOrigin == 403)
        #expect(try DiagramLibrary(workspace).list().items.isEmpty)

        let (created, writeStatus) = try await save(root, origin: origin)
        #expect(writeStatus == 200)
        let entry = try #require(JSONSerialization.jsonObject(with: created) as? [String: Any])
        let id = try #require(entry["id"] as? String)
        let api = root.appending(path: "api/diagrams/\(id)")
        let (scene, readStatus) = try await request(api)
        #expect(readStatus == 200)
        #expect(String(decoding: scene, as: UTF8.self).contains("Test diagram"))

        var crossSite = URLRequest(url: api)
        crossSite.setValue("cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
        let (_, rejectedRead) = try await request(crossSite)
        #expect(rejectedRead == 403)
        let (_, conflict) = try await save(root, origin: origin, id: id, revision: String(repeating: "0", count: 64))
        #expect(conflict == 409)
    }

    private func save(_ root: URL, origin: String, id: String? = nil, revision: String? = nil) async throws -> (Data, Int) {
        var request = URLRequest(url: root.appending(path: "api/diagrams"))
        request.httpMethod = "POST"
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("editor", forHTTPHeaderField: "X-Excalidraw-Local")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = [
            "title": "Test diagram", "scene": ["type": "excalidraw", "version": 2, "elements": []]
        ]
        if let id { payload["id"] = id }
        if let revision { payload["revision"] = revision }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return try await self.request(request)
    }

    private func request(_ url: URL) async throws -> (Data, Int) {
        try await request(URLRequest(url: url))
    }

    private func request(_ request: URLRequest) async throws -> (Data, Int) {
        let (bytes, response) = try await URLSession.shared.data(for: request)
        return (bytes, try #require(response as? HTTPURLResponse).statusCode)
    }
}

func fixture(at root: URL, version: String) throws {
    try FileManager.default.createDirectory(at: root.appending(path: "assets"), withIntermediateDirectories: true)
    try Data("Excalidraw fixture".utf8).write(to: root.appending(path: "index.html"))
    try Data().write(to: root.appending(path: "assets/index.js"))
    try Data().write(to: root.appending(path: "assets/index.css"))
    try Data("""
    {"version":"\(version)","script":"assets/index.js","style":"assets/index.css"}
    """.utf8).write(to: root.appending(path: "release.json"))
}

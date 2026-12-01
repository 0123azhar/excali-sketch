import Foundation
import LocalCore
import LocalMCP
import MCP
import NIOCore
import NIOHTTP1
import NIOPosix

public final class LocalServer: Sendable {
    private let listener: any Channel
    private let connections: Connections
    public let port: Int

    private init(listener: any Channel, connections: Connections, port: Int) {
        self.listener = listener
        self.connections = connections
        self.port = port
    }

    public static func start(port: Int, repository: ReleaseRepository, mcpToken: String? = nil) async throws -> LocalServer {
        let installedVersion = try repository.active().release.version
        let connections = Connections()
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .serverChannelOption(ChannelOptions.backlog, value: 64)
            .childChannelInitializer { channel in
                guard connections.add(channel) else { return channel.close() }
                let router = Router(repository: repository, port: channel.localAddress?.port ?? port,
                                    mcpToken: mcpToken, installedVersion: installedVersion)
                return channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline(withPipeliningAssistance: false)
                    try channel.pipeline.syncOperations.addHandler(RequestHandler(router: router))
                }
            }
            .bind(host: "127.0.0.1", port: port)
            .get()
        return LocalServer(listener: listener, connections: connections, port: listener.localAddress?.port ?? port)
    }

    public func stop() async {
        try? await listener.close().get()
        for channel in connections.drain() {
            try? await channel.close().get()
        }
    }
}

private final class Connections: @unchecked Sendable {
    private let lock = NSLock()
    private var channels: [ObjectIdentifier: any Channel] = [:]
    private var stopped = false

    func add(_ channel: any Channel) -> Bool {
        let id = ObjectIdentifier(channel)
        let accepted = lock.withLock {
            guard !stopped, channels.count < 64 else { return false }
            channels[id] = channel
            return true
        }
        if accepted {
            channel.closeFuture.whenComplete { [weak self] _ in self?.remove(id) }
        }
        return accepted
    }

    private func remove(_ id: ObjectIdentifier) {
        lock.withLock { _ = channels.removeValue(forKey: id) }
    }

    func drain() -> [any Channel] {
        lock.withLock {
            stopped = true
            let open = Array(channels.values)
            channels.removeAll()
            return open
        }
    }
}

private final class RequestHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let router: Router
    private var request: HTTPRequestHead?
    private var body = Data()
    private var answered = false
    private var deadline: Scheduled<Void>?

    init(router: Router) { self.router = router }

    func channelActive(context: ChannelHandlerContext) {
        let channel = context.channel
        deadline = context.eventLoop.scheduleTask(in: .seconds(15)) { channel.close(promise: nil) }
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        deadline?.cancel()
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !answered else { return }
        switch unwrapInboundIn(data) {
        case .head(let head):
            guard request == nil else { respond(.error(.badRequest, "Invalid request."), context: context); return }
            request = head
            if let failure = router.validate(head) {
                respond(failure, context: context)
            }
        case .body(var buffer):
            guard body.count + buffer.readableBytes <= Router.maximumBody else {
                respond(.error(.payloadTooLarge, "The scene exceeds the library limit."), context: context)
                return
            }
            if let bytes = buffer.readBytes(length: buffer.readableBytes) { body.append(contentsOf: bytes) }
        case .end:
            guard let request else { return }
            if request.uri == "/mcp", router.mcpToken != nil {
                answered = true
                let eventLoop = context.eventLoop
                let target = NIOLoopBound((self, context), eventLoop: eventLoop)
                let router = self.router
                let payload = body
                let promise = eventLoop.makePromise(of: Response.self)
                promise.futureResult.whenSuccess { response in
                    let (handler, context) = target.value
                    handler.respond(response, context: context)
                }
                promise.completeWithTask { await router.handleMCP(request, body: payload) }
            } else {
                respond(router.route(request, body: body), context: context)
            }
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }

    private func respond(_ response: Response, context: ChannelHandlerContext) {
        answered = true
        var headers = HTTPHeaders([
            ("Connection", "close"),
            ("Content-Type", response.type),
            ("Content-Length", String(response.body.count)),
            ("Cache-Control", response.cache),
            ("X-Content-Type-Options", "nosniff"),
            ("Referrer-Policy", "no-referrer"),
            ("Cross-Origin-Resource-Policy", "same-origin"),
            ("Content-Security-Policy", Router.policy)
        ])
        for (name, value) in response.headers { headers.add(name: name, value: value) }
        let head = HTTPResponseHead(version: .http1_1, status: response.status, headers: headers)
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        if request?.method != .HEAD && !response.body.isEmpty {
            var buffer = context.channel.allocator.buffer(capacity: response.body.count)
            buffer.writeBytes(response.body)
            context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
        }
        let channel = context.channel
        let done = context.eventLoop.makePromise(of: Void.self)
        done.futureResult.whenComplete { _ in channel.close(promise: nil) }
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: done)
    }
}

private struct Response: Sendable {
    var status: HTTPResponseStatus = .ok
    var type = "application/json; charset=utf-8"
    var cache = "no-store"
    var body = Data()
    var headers: [(String, String)] = []

    static func json(_ value: [String: Any], status: HTTPResponseStatus = .ok) -> Self {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])) ?? Data()
        return Self(status: status, body: data)
    }

    static func error(_ status: HTTPResponseStatus, _ message: String) -> Self {
        json(["error": message], status: status)
    }
}

private struct Router: Sendable {
    static let maximumBody = DiagramLibrary.maximumBytes + 8192
    static let policy = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
        + "img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self'; worker-src 'self' blob:; "
        + "object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"

    let repository: ReleaseRepository
    let port: Int
    let mcpToken: String?
    let installedVersion: String
    var authority: String { "127.0.0.1:\(port)" }
    var origin: String { "http://\(authority)" }

    func validate(_ head: HTTPRequestHead) -> Response? {
        guard head.headers["host"] == [authority] else {
            return .error(.forbidden, "Use the loopback address shown in Excalidraw Local.")
        }
        guard head.uri.utf8.count <= 4096, head.uri.hasPrefix("/"), !head.uri.hasPrefix("//") else {
            return .error(.badRequest, "Invalid request URL.")
        }
        if head.uri == "/mcp", let mcpToken {
            guard head.headers["origin"].isEmpty else {
                return .error(.forbidden, "Connect using a local MCP client.")
            }
            guard head.headers["authorization"] == ["Bearer " + mcpToken] else {
                var response = Response.error(.unauthorized, "An MCP access token is required.")
                response.headers = [("WWW-Authenticate", "Bearer")]
                return response
            }
            if let size = head.headers.first(name: "content-length").flatMap(Int.init), size > Self.maximumBody {
                return .error(.payloadTooLarge, "The scene exceeds the library limit.")
            }
            return nil
        }
        guard [.GET, .HEAD, .POST].contains(head.method) else {
            return .error(.methodNotAllowed, "This method is unavailable.")
        }
        if head.method == .POST {
            guard head.headers["origin"] == [origin],
                  head.headers["x-excalidraw-local"] == ["editor"] else {
                return .error(.forbidden, "Only the local editor may save diagrams.")
            }
            guard head.uri == "/api/diagrams",
                  let type = head.headers.first(name: "content-type"),
                  type.lowercased().split(separator: ";").first == "application/json" else {
                return .error(.unsupportedMediaType, "Save a diagram as JSON.")
            }
            if let size = head.headers.first(name: "content-length").flatMap(Int.init), size > Self.maximumBody {
                return .error(.payloadTooLarge, "The scene exceeds the library limit.")
            }
        } else if URLComponents(string: origin + head.uri)?.path.hasPrefix("/api/") == true {
            let site = head.headers.first(name: "sec-fetch-site") ?? "none"
            let requestOrigin = head.headers.first(name: "origin") ?? origin
            if !["same-origin", "none"].contains(site) || requestOrigin != origin {
                return .error(.forbidden, "Only the local editor may read diagrams.")
            }
        }
        return nil
    }

    func handleMCP(_ head: HTTPRequestHead, body: Data) async -> Response {
        let transport = StatelessHTTPServerTransport()
        let server = await makeDiagramMCPServer(workspace: repository.workspace,
                                               port: port, editorVersion: installedVersion)
        do {
            try await server.start(transport: transport)
            var headers: [String: String] = [:]
            for header in head.headers {
                let name = header.name.lowercased()
                if name != "authorization" {
                    headers[name] = headers[name].map { $0 + ", " + header.value } ?? header.value
                }
            }
            let result = await transport.handleRequest(MCP.HTTPRequest(
                method: head.method.rawValue, headers: headers, body: body, path: "/mcp"))
            await server.stop()
            return Response(status: .init(statusCode: result.statusCode),
                            type: result.headers.first(where: { $0.key.lowercased() == "content-type" })?.value
                                ?? "application/json",
                            body: result.bodyData ?? Data(),
                            headers: result.headers.filter { $0.key.lowercased() != "content-type" }
                                .map { ($0.key, $0.value) })
        } catch {
            await server.stop()
            return .error(.internalServerError, "The local MCP server could not complete this request.")
        }
    }

    func route(_ head: HTTPRequestHead, body: Data) -> Response {
        guard let url = URLComponents(string: origin + head.uri) else {
            return .error(.badRequest, "Invalid request URL.")
        }
        do {
            let settings = ServerSettings(port: port)
            let library = DiagramLibrary(repository.workspace)
            if head.method == .POST {
                guard let envelope = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                      let title = envelope["title"] as? String, let scene = envelope["scene"] as? [String: Any]
                else { return .error(.badRequest, "Send a title and a valid scene.") }
                let id = (envelope["id"] as? String).flatMap(UUID.init(uuidString:))
                let revision = envelope["revision"] as? String
                guard envelope["id"] == nil || id != nil, envelope["revision"] == nil || revision != nil else {
                    return .error(.badRequest, "Provide the diagram ID and revision when editing.")
                }
                let bytes = try JSONSerialization.data(withJSONObject: scene)
                let saved = try library.save(title: title, scene: bytes, id: id, revision: revision)
                return .json(saved.json(settings: settings))
            }

            switch url.path {
            case "/":
                let active = try repository.active()
                var destination = URLComponents()
                destination.path = "/editor/\(active.id)/"
                var query: [URLQueryItem] = []
                if let id = url.queryItems?.first(where: { $0.name == "diagram" })?.value {
                    guard let uuid = UUID(uuidString: id) else { return .error(.badRequest, "Invalid diagram ID.") }
                    query.append(.init(name: "diagram", value: uuid.uuidString.lowercased()))
                    // Keep an element link (such as a C4 view's frame) so the editor opens zoomed to it.
                    if let element = url.queryItems?.first(where: { $0.name == "element" })?.value,
                       element.range(of: "^[A-Za-z0-9_:-]{1,200}$", options: .regularExpression) != nil {
                        query.append(.init(name: "element", value: element))
                    }
                }
                destination.queryItems = query.isEmpty ? nil : query
                return .init(status: .found, headers: [("Location", destination.string ?? "/editor/\(active.id)/")])
            case "/healthz":
                let active = try repository.active()
                return .json(["service": "excalidraw-local", "status": "ok", "version": active.release.version])
            case let path where path.hasPrefix("/api/diagrams/"):
                let id = String(path.dropFirst("/api/diagrams/".count))
                guard let uuid = UUID(uuidString: id) else { return .error(.notFound, "Diagram not found.") }
                return .json(try library.load(uuid).json(settings: settings))
            case let path where path.hasPrefix("/editor/"):
                return try staticAsset(path)
            default:
                return .error(.notFound, "Page not found.")
            }
        } catch DiagramError.missing {
            return .error(.notFound, DiagramError.missing.localizedDescription)
        } catch DiagramError.conflict {
            return .error(.conflict, DiagramError.conflict.localizedDescription)
        } catch DiagramError.tooLarge {
            return .error(.payloadTooLarge, DiagramError.tooLarge.localizedDescription)
        } catch let error as DiagramError {
            return .error(.badRequest, error.localizedDescription)
        } catch {
            return .error(.internalServerError, "The local server could not complete this request.")
        }
    }

    private func staticAsset(_ path: String) throws -> Response {
        let parts = path.dropFirst("/editor/".count).split(separator: "/", maxSplits: 1,
                                                           omittingEmptySubsequences: false)
        guard parts.count == 2, let folder = try repository.servedFolder(String(parts[0])) else {
            return .error(.notFound, "Editor page not found.")
        }
        let name = parts[1].isEmpty ? "index.html" : String(parts[1])
        let types = [
            "html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8",
            "css": "text/css; charset=utf-8", "svg": "image/svg+xml", "png": "image/png",
            "woff2": "font/woff2", "woff": "font/woff", "ttf": "font/ttf", "json": "application/json"
        ]
        guard let type = types[(name as NSString).pathExtension],
              let file = try EditorRelease.asset(name, in: folder) else {
            return .error(.notFound, "Editor asset not found.")
        }
        return .init(type: type, cache: name == "index.html" ? "no-store" : "public, max-age=86400",
                     body: try Data(contentsOf: file, options: .mappedIfSafe))
    }
}

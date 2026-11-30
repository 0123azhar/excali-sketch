import Foundation
import Darwin

public struct LocalError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public struct Workspace: Sendable {
    public static let name = "Excalidraw Local"
    public static let version = "1.0.0"
    public let root: URL

    public init(root: URL? = nil) {
        self.root = root ?? URL.applicationSupportDirectory.appending(path: Self.name, directoryHint: .isDirectory)
    }

    public var diagrams: URL { root.appending(path: "Diagrams", directoryHint: .isDirectory) }
    public var releases: URL { root.appending(path: "Releases", directoryHint: .isDirectory) }

    public func prepare() throws {
        for directory in [root, diagrams, releases] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
    }

    public func settings() throws -> ServerSettings {
        try read("settings.json", fallback: .init())
    }

    public func save(_ settings: ServerSettings) throws {
        try settings.validate()
        try write(settings, to: "settings.json")
    }

    func read<T: Decodable>(_ name: String, fallback: T) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: root.appending(path: name)))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return fallback
        }
    }

    func write<T: Encodable>(_ value: T, to name: String) throws {
        try prepare()
        try JSONEncoder().encode(value).write(to: root.appending(path: name), options: .atomic)
    }

    func withLock<T>(_ name: String, nonblocking: Bool = false, _ operation: () throws -> T) throws -> T {
        try prepare()
        let file = root.appending(path: name).path
        let fd = open(file, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw LocalError("Could not open the workspace lock.") }
        defer { close(fd) }
        let mode = nonblocking ? LOCK_EX | LOCK_NB : LOCK_EX
        while flock(fd, mode) != 0 {
            if errno == EINTR { continue }
            if errno == EWOULDBLOCK { throw LocalError("Another editor update is already in progress.") }
            throw LocalError("Could not lock the workspace.")
        }
        defer { flock(fd, LOCK_UN) }
        return try operation()
    }
}

public struct ServerSettings: Codable, Sendable {
    public var port = 3077
    public var startOnLaunch = true

    public init(port: Int = 3077, startOnLaunch: Bool = true) {
        self.port = port
        self.startOnLaunch = startOnLaunch
    }

    public func validate() throws {
        guard (1024...65535).contains(port) else {
            throw LocalError("Choose a port from 1024 through 65535.")
        }
    }

    public var address: String { "http://127.0.0.1:\(port)" }
    public var editorURL: URL {
        URL(string: address + "/")!
    }

    public func diagramURL(_ id: UUID) -> URL {
        editorURL.appending(queryItems: [.init(name: "diagram", value: id.uuidString.lowercased())])
    }
}

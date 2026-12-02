import Darwin
import Foundation

/// A folder the user granted to agents in the app. The bookmark keeps access across launches in the sandboxed build.
public struct AgentFolder: Codable, Hashable, Sendable, Identifiable {
    public let path: String
    let bookmark: Data?
    public var id: String { path }
}

/// The folders agents may read and write with `import_file` and `export_diagram`. Both builds use the same rule:
/// a file path is accepted only inside a folder the user added in the app, as with other MCP filesystem servers.
public struct FolderAccess: Sendable {
    public let workspace: Workspace
    public let maximumFolders: Int
    private static let file = "folders.json"

    public init(workspace: Workspace, maximumFolders: Int = 50) {
        self.workspace = workspace
        self.maximumFolders = maximumFolders
    }

    public func folders() throws -> [AgentFolder] { try workspace.read(Self.file, fallback: []) }

    /// Grants a folder the user chose. Creates a security-scoped bookmark where the system allows one.
    @discardableResult
    public func add(_ folder: URL) throws -> [AgentFolder] {
        let folder = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw LocalError("Choose an existing folder to share.")
        }
        return try workspace.withLock("folders.lock") {
            var current = try folders()
            guard !current.contains(where: { $0.path == folder.path }) else { return current }
            guard current.count < maximumFolders else { throw LocalError("Remove a folder before adding another; the limit is \(maximumFolders).") }
            #if APP_STORE
            let bookmark = try folder.bookmarkData(options: .withSecurityScope)
            #else
            let bookmark = (try? folder.bookmarkData(options: .withSecurityScope)) ?? (try? folder.bookmarkData())
            #endif
            current.append(.init(path: folder.path, bookmark: bookmark))
            try workspace.write(current, to: Self.file)
            return current
        }
    }

    @discardableResult
    public func remove(_ path: String) throws -> [AgentFolder] {
        try workspace.withLock("folders.lock") {
            let remaining = try folders().filter { $0.path != path }
            try workspace.write(remaining, to: Self.file)
            return remaining
        }
    }

    public func readScene(_ file: URL) throws -> Data { try readFile(file) }

    /// Reads a regular file inside a shared folder, such as a scene or a model, up to the library's size limit.
    public func readFile(_ file: URL) throws -> Data {
        try inSharedDirectory(of: file) { directory, name in
            let fd = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
            guard fd >= 0 else {
                if errno == ENOENT { throw LocalError("No file exists at \(file.path).") }
                throw posixError()
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var stat = Darwin.stat()
            guard fstat(fd, &stat) == 0, stat.st_mode & S_IFMT == S_IFREG else { throw LocalError("\(file.path) is not a regular file.") }
            guard stat.st_size <= DiagramLibrary.maximumBytes else { throw DiagramError.tooLarge }
            return try handle.read(upToCount: DiagramLibrary.maximumBytes + 1) ?? Data()
        }
    }

    public func writeScene(_ bytes: Data, to file: URL, overwrite: Bool) throws {
        try writeFile(bytes, to: file, overwrite: overwrite)
    }

    /// Writes a file atomically inside a shared folder, creating missing folders below the shared one.
    public func writeFile(_ bytes: Data, to file: URL, overwrite: Bool) throws {
        try inSharedDirectory(of: file, create: true) { directory, name in
            let temporary = ".excalidraw-" + UUID().uuidString
            let fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { throw posixError() }
            defer { _ = unlinkat(directory, temporary, 0) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: bytes)
            try handle.close()
            let flags = overwrite ? UInt32(0) : UInt32(RENAME_EXCL)
            if renameatx_np(directory, temporary, directory, name, flags) != 0 {
                if errno == EEXIST { throw DiagramError.invalid("\(file.path) already exists. Set overwrite to replace it.") }
                throw posixError()
            }
        }
    }

    private func posixError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

    /// Keep the directory open throughout the operation, including the final rename. Walk below the grant without following links.
    private func inSharedDirectory<T>(of file: URL, create: Bool = false, _ body: (Int32, String) throws -> T) throws -> T {
        let granted = try folders()
        guard !granted.isEmpty else {
            throw LocalError("No folders are shared with agents. Add one under MCP Setup › Folders Agents Can Use in the app.")
        }
        for folder in granted {
            guard let url = resolve(folder) else { continue }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let root = Self.resolved(url)
            let parent = Self.resolved(file.deletingLastPathComponent())
            guard parent.pathComponents.starts(with: root.pathComponents) else { continue }
            let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
            var fd = open(root.path, flags)
            guard fd >= 0 else { throw posixError() }
            defer { close(fd) }
            var reached = root
            for component in parent.pathComponents.dropFirst(root.pathComponents.count) {
                reached.append(path: component)
                var next = openat(fd, component, flags)
                if next < 0, errno == ENOENT, create {
                    guard mkdirat(fd, component, 0o755) == 0 || errno == EEXIST else { throw posixError() }
                    next = openat(fd, component, flags)
                }
                guard next >= 0 else {
                    if errno == ENOENT { throw LocalError("The folder \(reached.path) does not exist.") }
                    if errno == ENOTDIR || errno == ELOOP { throw LocalError("\(reached.path) is not a folder; links are not followed.") }
                    throw posixError()
                }
                close(fd)
                fd = next
            }
            return try body(fd, file.lastPathComponent)
        }
        throw LocalError("\(file.path) is outside the folders shared with agents. Add its folder under MCP Setup › Folders Agents Can Use in the app.")
    }

    /// Resolves links in the longest existing part of the path and keeps the missing rest, so a folder that does not
    /// exist yet compares like its existing ancestors (Foundation drops /private only from paths that exist).
    static func resolved(_ url: URL) -> URL {
        var existing = url.standardizedFileURL, missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var result = existing.resolvingSymlinksInPath()
        for component in missing { result.append(path: component) }
        return result
    }

    private func resolve(_ folder: AgentFolder) -> URL? {
        var stale = false
        if let bookmark = folder.bookmark,
           let url = (try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)) {
            return url
        }
        guard folder.bookmark == nil else { return nil }
        return URL(fileURLWithPath: folder.path, isDirectory: true)
    }
}

import Darwin
import Foundation

public struct EditorRelease: Codable, Sendable {
    public let version: String
    public let script: String
    public let style: String

    public static func read(from folder: URL) throws -> Self {
        let record = try JSONDecoder().decode(Self.self,
            from: Data(contentsOf: folder.appending(path: "release.json")))
        guard validVersion(record.version),
              record.script.hasPrefix("assets/"), record.script.hasSuffix(".js"),
              record.style.hasPrefix("assets/"), record.style.hasSuffix(".css"),
              try asset("index.html", in: folder) != nil,
              try asset(record.script, in: folder) != nil,
              try asset(record.style, in: folder) != nil else {
            throw LocalError("The editor build is incomplete.")
        }
        return record
    }

    static func validVersion(_ version: String) -> Bool {
        version.range(of: #"^[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}$"#, options: .regularExpression) != nil
    }

    public static func asset(_ path: String, in folder: URL) throws -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({
            !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("\\")
        }) else { return nil }
        let base = folder.resolvingSymlinksInPath()
        let file = base.appending(path: path).resolvingSymlinksInPath()
        guard file.path.hasPrefix(base.path + "/"),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size <= 32 * 1024 * 1024 else { return nil }
        return file
    }
}

public struct ReleaseSelection: Codable, Sendable {
    public var current = "bundled"
    public var previous: String?
}

public struct ReleaseRepository: Sendable {
    public let workspace: Workspace
    public let bundled: URL
    private let bundledOnly: Bool

    public init(workspace: Workspace, bundled: URL, bundledOnly: Bool = false) {
        self.workspace = workspace
        self.bundled = bundled
        self.bundledOnly = bundledOnly
    }

    public func selection() throws -> ReleaseSelection {
        if bundledOnly { return ReleaseSelection() }
        return try workspace.read("editor.json", fallback: ReleaseSelection())
    }

    public func active() throws -> (id: String, release: EditorRelease) {
        let chosen = try selection()
        do {
            return (chosen.current, try release(chosen.current))
        } catch where chosen.current != "bundled" {
            return ("bundled", try release("bundled"))
        }
    }

    public func release(_ id: String) throws -> EditorRelease {
        guard let folder = folder(id) else { throw LocalError("Invalid editor release ID.") }
        return try EditorRelease.read(from: folder)
    }

    public func folder(_ id: String) -> URL? {
        if id == "bundled" { return bundled }
        guard let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id else { return nil }
        return workspace.releases.appending(path: id, directoryHint: .isDirectory)
    }

    public func servedFolder(_ id: String) throws -> URL? {
        let releases = try selection()
        guard id == "bundled" || id == releases.current || id == releases.previous else { return nil }
        return folder(id)
    }

    public func rollback() throws {
        try workspace.withLock("editor.lock", nonblocking: true) {
            var releases = try selection()
            guard let previous = releases.previous else { throw LocalError("No previous editor is installed.") }
            _ = try release(previous)
            releases.previous = releases.current
            releases.current = previous
            try workspace.write(releases, to: "editor.json")
        }
    }

    func activate(staged: URL, version: String) throws {
        let candidate = try EditorRelease.read(from: staged)
        guard candidate.version == version else { throw LocalError("The editor build version did not match the download.") }
        let selection = try selection()
        let activeID = try active().id
        let id = UUID().uuidString.lowercased()
        guard let destination = folder(id) else { throw LocalError("Could not prepare the release directory.") }
        try FileManager.default.moveItem(at: staged, to: destination)
        do {
            try workspace.write(ReleaseSelection(current: id, previous: activeID), to: "editor.json")
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        // Only prune retired directories after the new selection is durable.
        for retired in Set([selection.current, selection.previous].compactMap { $0 })
        where !["bundled", activeID, id].contains(retired) {
            if let old = folder(retired) { try? FileManager.default.removeItem(at: old) }
        }
    }
}

public struct UpstreamRelease: Decodable, Sendable {
    public struct Distribution: Decodable, Sendable {
        let integrity: String
        let tarball: String
    }

    let name: String
    public let version: String
    let dist: Distribution

    private static let metadataURL = URL(string: "https://registry.npmjs.org/@excalidraw%2fexcalidraw/latest")!

    public static func latest() async throws -> Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: metadataURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == "registry.npmjs.org",
              data.count < 2 * 1024 * 1024 else {
            throw LocalError("The official npm registry did not return release metadata.")
        }
        let release = try JSONDecoder().decode(Self.self, from: data)
        guard release.name == "@excalidraw/excalidraw", EditorRelease.validVersion(release.version),
              release.dist.tarball == "https://registry.npmjs.org/@excalidraw/excalidraw/-/excalidraw-\(release.version).tgz",
              release.dist.integrity.hasPrefix("sha512-") else {
            throw LocalError("The official release metadata could not be verified.")
        }
        return release
    }

    /// Whether moving from `current` may break callers under semver: a new major,
    /// or a new minor while the major is still 0.
    public func isBreaking(from current: String) -> Bool {
        let old = current.split(separator: ".").compactMap { Int($0) }
        let new = version.split(separator: ".").compactMap { Int($0) }
        guard old.count == 3, new.count == 3 else { return true }
        return old[0] != new[0] || (old[0] == 0 && old[1] != new[1])
    }

    public func isNewer(than current: String) -> Bool {
        let components: (String) -> [Int] = { $0.split(separator: ".").compactMap { Int($0) } }
        return components(current).lexicographicallyPrecedes(components(version))
    }
}

public struct EditorUpdater: Sendable {
    public let repository: ReleaseRepository
    public let template: URL
    public let node: URL
    public let npm: URL

    public init(repository: ReleaseRepository, template: URL, node: URL, npm: URL) {
        self.repository = repository
        self.template = template
        self.node = node
        self.npm = npm
    }

    public func install(_ upstream: UpstreamRelease) throws {
        try repository.workspace.withLock("editor.lock", nonblocking: true) {
            let current = try repository.active()
            guard upstream.isNewer(than: current.release.version) else {
                throw LocalError("This editor is already current.")
            }
            let stage = repository.workspace.root.appending(path: ".update-\(UUID().uuidString)",
                                                             directoryHint: .isDirectory)
            let manager = FileManager.default
            try manager.copyItem(at: template, to: stage)
            defer { try? manager.removeItem(at: stage) }

            guard manager.isExecutableFile(atPath: node.path), manager.fileExists(atPath: npm.path) else {
                throw LocalError("The bundled editor updater is missing. Reinstall Excalidraw Local.")
            }

            let cache = repository.workspace.root.appending(path: "UpdateCache", directoryHint: .isDirectory)
            let env = [
                "HOME": stage.path, "PATH": "/usr/bin:/bin", "TMPDIR": stage.path,
                "NPM_CONFIG_USERCONFIG": stage.appending(path: ".user-npmrc").path,
                "NPM_CONFIG_GLOBALCONFIG": stage.appending(path: ".global-npmrc").path,
                "NPM_CONFIG_CACHE": cache.path
            ]
            try run(node, [npm.path, "install", "--save-exact", "--ignore-scripts", "--no-audit",
                           "--no-fund", "--no-bin-links", "--omit=dev", "--fetch-retries=1",
                           "--fetch-timeout=30000", "--registry=https://registry.npmjs.org",
                           "@excalidraw/excalidraw@\(upstream.version)"], in: stage, environment: env, timeout: 240)
            try verifyLockfile(in: stage, release: upstream)

            try run(node, [stage.appending(path: "build.mjs").path], in: stage, environment: env, timeout: 120)
            try repository.activate(staged: stage.appending(path: "web"), version: upstream.version)
        }
    }

    private func verifyLockfile(in stage: URL, release: UpstreamRelease) throws {
        let lockBytes = try Data(contentsOf: stage.appending(path: "package-lock.json"))
        guard let lock = try JSONSerialization.jsonObject(with: lockBytes) as? [String: Any],
              let packages = lock["packages"] as? [String: [String: Any]],
              let editor = packages["node_modules/@excalidraw/excalidraw"],
              editor["version"] as? String == release.version,
              editor["integrity"] as? String == release.dist.integrity,
              editor["resolved"] as? String == release.dist.tarball else {
            throw LocalError("The downloaded Excalidraw package did not match the official release.")
        }
    }

    private func run(_ executable: URL, _ arguments: [String], in folder: URL,
                     environment: [String: String], timeout: TimeInterval) throws {
        let output = folder.appending(path: "update.log")
        try Data().write(to: output)
        let logger = try FileHandle(forWritingTo: output)
        defer { try? logger.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logger
        process.standardError = logger
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        guard done.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
            throw LocalError("The editor update timed out. Try again.")
        }
        guard process.terminationStatus == 0 else {
            let reader = try FileHandle(forReadingFrom: output)
            defer { try? reader.close() }
            let end = try reader.seekToEnd()
            try reader.seek(toOffset: end > 4000 ? end - 4000 : 0)
            let tail = try reader.readToEnd() ?? Data()
            let text = String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let reasons = text.range(of: "Compatibility check failed:") {
                throw LocalError("This Excalidraw release isn't compatible with the app's editor, "
                    + "so your current editor was kept.\n" + text[reasons.upperBound...]
                        .trimmingCharacters(in: .whitespacesAndNewlines))
            }
            throw LocalError("The editor update failed.\n\(text)")
        }
    }
}

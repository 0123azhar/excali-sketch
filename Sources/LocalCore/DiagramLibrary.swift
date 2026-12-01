import CoreFoundation
import CryptoKit
import Foundation

public struct DiagramSummary: Codable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let revision: String
    public let updatedAt: Date
    public let elementCount: Int

    public func json(settings: ServerSettings) -> [String: Any] {
        [
            "id": id.uuidString.lowercased(),
            "title": title,
            "revision": revision,
            "updatedAt": updatedAt.ISO8601Format(),
            "elementCount": elementCount,
            "editorURL": settings.diagramURL(id).absoluteString
        ]
    }
}

public struct DiagramRecord: Sendable {
    public let summary: DiagramSummary
    public let scene: Data

    public func json(settings: ServerSettings) throws -> [String: Any] {
        var result = summary.json(settings: settings)
        result["scene"] = try JSONSerialization.jsonObject(with: scene)
        return result
    }
}

public enum DiagramError: LocalizedError, Equatable {
    case missing, conflict, tooLarge, invalid(String)

    public var errorDescription: String? {
        switch self {
        case .missing: "This diagram is missing from the local library."
        case .conflict: "The diagram changed after it was opened. Reload it or save a copy."
        case .tooLarge: "The scene exceeds the 10 MiB library limit."
        case .invalid(let message): message
        }
    }
}

public struct DiagramLibrary: Sendable {
    public static let maximumBytes = 10 * 1024 * 1024
    public let workspace: Workspace

    public init(_ workspace: Workspace) { self.workspace = workspace }

    public func load(_ id: UUID) throws -> DiagramRecord {
        let file = url(id)
        do {
            // Read and stat under the same lock so the date and revision describe the same write.
            return try workspace.withLock("diagrams.lock") { try read(file, id: id) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            throw DiagramError.missing
        }
    }

    public func list(offset: Int = 0, limit: Int = 50) throws -> (items: [DiagramSummary], nextOffset: Int?) {
        guard offset >= 0, (1...100).contains(limit) else {
            throw DiagramError.invalid("Use a nonnegative offset and a limit from 1 through 100.")
        }
        return try workspace.withLock("diagrams.lock") {
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
            let files = try FileManager.default.contentsOfDirectory(at: workspace.diagrams,
                 includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            let sorted = files.compactMap { file -> (URL, UUID, Date)? in
                guard file.pathExtension == "excalidraw",
                      let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                      let attributes = try? file.resourceValues(forKeys: keys),
                      attributes.isRegularFile == true else { return nil }
                return (file, id, attributes.contentModificationDate ?? .distantPast)
            }.sorted { first, second in
                first.2 == second.2 ? first.1.uuidString < second.1.uuidString : first.2 > second.2
            }
            var items: [DiagramSummary] = []
            var index = min(offset, sorted.count)
            while index < sorted.count && items.count < limit {
                let (file, id, _) = sorted[index]
                if let item = try? read(file, id: id).summary { items.append(item) }
                index += 1
            }
            return (items, index < sorted.count ? index : nil)
        }
    }

    @discardableResult
    public func save(title: String, scene: Data, id: UUID? = nil, revision: String? = nil) throws -> DiagramSummary {
        try save(title: title, id: id, revision: revision) { _ in scene }
    }

    /// Build a scene with its final library ID so native element links also open the correct diagram in a new tab.
    public func save(title: String, id: UUID? = nil, revision: String? = nil, sceneForID: (UUID) throws -> Data) throws -> DiagramSummary {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(title.count), title.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DiagramError.invalid("Enter a title with 1 to 100 characters.")
        }
        guard (id == nil) == (revision == nil) else {
            throw DiagramError.invalid("An existing diagram requires both its ID and revision.")
        }

        let targetID = id ?? UUID()
        let validated = try Self.validate(sceneForID(targetID))
        return try workspace.withLock("diagrams.lock") {
            var incoming = validated
            let file = url(targetID)
            if let revision {
                let current: DiagramRecord
                do {
                    current = try read(file, id: targetID)
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    throw DiagramError.missing
                }
                guard current.summary.revision == revision else { throw DiagramError.conflict }
                if incoming["files"] == nil {
                    let existing = try JSONSerialization.jsonObject(with: current.scene) as? [String: Any]
                    incoming["files"] = existing?["files"]
                }
            }
            let prepared = try Self.normalize(incoming, title: title)
            try prepared.bytes.write(to: file, options: .atomic)
            return DiagramSummary(id: targetID, title: title, revision: Self.digest(prepared.bytes),
                                  updatedAt: Date(), elementCount: prepared.count)
        }
    }

    /// Saves a scene file to the library. A given `title` is used as is; otherwise the file's saved title or name is used.
    /// Pass `id` and `revision` to replace an existing diagram.
    public func importFile(_ file: URL, title: String? = nil, id: UUID? = nil, revision: String? = nil) throws -> DiagramSummary {
        let bytes: Data
        do {
            bytes = try Self.readScene(file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            throw DiagramError.invalid("No file exists at \(file.path).")
        }
        return try importScene(bytes, file: file, title: title, id: id, revision: revision)
    }

    /// Imports bytes read while the caller held access to a user-selected folder.
    public func importScene(_ bytes: Data, file: URL, title: String?, id: UUID?, revision: String?) throws -> DiagramSummary {
        if let title { return try save(title: title, scene: bytes, id: id, revision: revision) }
        let scene = try Self.validate(bytes)
        let derived = (scene["localTitle"] as? String) ?? file.deletingPathExtension().lastPathComponent
        let cleaned = derived.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return try save(title: cleaned.isEmpty ? "Imported diagram" : String(cleaned.prefix(100)), scene: bytes,
                        id: id, revision: revision)
    }

    /// Writes a saved diagram to `file` as a native .excalidraw scene. An existing file is replaced only when `overwrite` is true.
    /// The file is indented with sorted keys, so a diagram kept in a repository shows a readable line-by-line diff.
    public func export(_ id: UUID, to file: URL, overwrite: Bool = false) throws {
        let record = try load(id)
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: file.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue else { throw DiagramError.invalid("\(file.path) is a folder; give a file path.") }
            guard overwrite else { throw DiagramError.invalid("\(file.path) already exists. Set overwrite to replace it.") }
        }
        let folder = file.deletingLastPathComponent()
        guard manager.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw DiagramError.invalid("The folder \(folder.path) does not exist.")
        }
        try Self.fileBytes(record.scene).write(to: file, options: .atomic)
    }

    /// A stored scene as written to a .excalidraw file: indented, sorted keys, ending in a newline.
    public static func fileBytes(_ scene: Data) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: scene)
        var bytes = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        bytes.append(0x0A)
        return bytes
    }

    /// Permanently removes a diagram. The revision must match the stored one, so a diagram edited since it was read is kept.
    public func delete(_ id: UUID, revision: String) throws {
        try workspace.withLock("diagrams.lock") {
            let file = url(id)
            let current: DiagramRecord
            do {
                current = try read(file, id: id)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                throw DiagramError.missing
            }
            guard current.summary.revision == revision else { throw DiagramError.conflict }
            try FileManager.default.removeItem(at: file)
        }
    }

    private func url(_ id: UUID) -> URL {
        workspace.diagrams.appending(path: id.uuidString.lowercased() + ".excalidraw")
    }

    private func read(_ file: URL, id: UUID) throws -> DiagramRecord {
        let bytes = try Self.readScene(file)
        let scene = try Self.validate(bytes)
        let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let elements = scene["elements"] as? [[String: Any]] ?? []
        return DiagramRecord(
            summary: .init(id: id, title: scene["localTitle"] as? String ?? "Untitled diagram",
                           revision: Self.digest(bytes), updatedAt: date ?? .distantPast,
                           elementCount: elements.filter { ($0["isDeleted"] as? Bool) != true }.count),
            scene: bytes
        )
    }

    private static func readScene(_ file: URL) throws -> Data {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw DiagramError.invalid("Choose an Excalidraw file.") }
        guard (values.fileSize ?? 0) <= maximumBytes else { throw DiagramError.tooLarge }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try handle.read(upToCount: maximumBytes + 1) ?? Data()
    }

    private static func validate(_ bytes: Data) throws -> [String: Any] {
        guard bytes.count <= maximumBytes else { throw DiagramError.tooLarge }
        guard let scene = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              scene["type"] as? String == "excalidraw",
              let version = scene["version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(),
              version.doubleValue == 2,
              let elements = scene["elements"] as? [[String: Any]],
              elements.count <= 20_000,
              scene["appState"] == nil || scene["appState"] is [String: Any],
              scene["files"] == nil || scene["files"] is [String: Any] else {
            throw DiagramError.invalid("Use a version 2 .excalidraw scene with up to 20,000 elements.")
        }
        return scene
    }

    private static func normalize(_ value: [String: Any], title: String) throws -> (bytes: Data, count: Int) {
        var scene = value
        let elements = scene["elements"] as? [[String: Any]] ?? []
        scene["appState"] = scene["appState"] ?? [:]
        scene["files"] = scene["files"] ?? [:]
        scene["source"] = scene["source"] ?? "https://excalidraw.com"
        scene["localTitle"] = title
        let encoded = try JSONSerialization.data(withJSONObject: scene, options: [.sortedKeys, .withoutEscapingSlashes])
        guard encoded.count <= maximumBytes else { throw DiagramError.tooLarge }
        return (encoded, elements.filter { ($0["isDeleted"] as? Bool) != true }.count)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

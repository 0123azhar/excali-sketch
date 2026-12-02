import AppKit
import LocalCore
import LocalHTTP
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppModel {
    let workspace: Workspace
    let repository: ReleaseRepository
    let helper: URL
    #if APP_STORE
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Excali Sketch"
    let mcpToken: String
    #else
    static let displayName = Workspace.name
    private let updater: EditorUpdater
    #endif
    private var server: LocalServer?
    private var didLoad = false

    var settings = ServerSettings()
    var portText = String(ServerSettings().port)
    var version = "—"
    var previousVersion: String?
    var upstream: UpstreamRelease?
    var serverActivity: String?
    var updateActivity: String?
    var updateMessage: String?
    var errorMessage: String?
    var diagrams: [DiagramSummary] = []
    var agentFolders: [AgentFolder] = []
    var nextDiagramOffset: Int?

    var isRunning: Bool { server != nil }
    var updateAvailable: Bool { upstream?.isNewer(than: version) == true }
    var updateIsBreaking: Bool { upstream?.isBreaking(from: version) == true }

    init() {
        #if APP_STORE
        workspace = Workspace()
        let defaults = UserDefaults.standard
        if let token = defaults.string(forKey: "MCPAccessToken") {
            mcpToken = token
        } else {
            mcpToken = UUID().uuidString + UUID().uuidString
            defaults.set(mcpToken, forKey: "MCPAccessToken")
        }
        #else
        let arguments = ProcessInfo.processInfo.arguments
        let customDirectory = arguments.firstIndex(of: "--data-dir").flatMap { position in
            arguments.indices.contains(position + 1) ? URL(fileURLWithPath: arguments[position + 1],
                                                          isDirectory: true) : nil
        }
        workspace = Workspace(root: customDirectory)
        #endif
        let bundle = Bundle.main
        let resources = bundle.resourceURL ?? bundle.bundleURL
        #if APP_STORE
        repository = ReleaseRepository(workspace: workspace, bundled: resources.appending(path: "Editor"), bundledOnly: true)
        #else
        repository = ReleaseRepository(workspace: workspace, bundled: resources.appending(path: "Editor"))
        updater = EditorUpdater(repository: repository, template: resources.appending(path: "EditorTemplate"),
                                node: bundle.bundleURL.appending(path: "Contents/Helpers/excalidraw-node"),
                                npm: resources.appending(path: "Updater/npm/bin/npm-cli.js"))
        #endif
        helper = bundle.bundleURL.appending(path: "Contents/Helpers/excalidraw-mcp")
    }

    func load() async {
        guard !didLoad else { return }
        didLoad = true
        do {
            try workspace.prepare()
            settings = try workspace.settings()
            try settings.validate()
            portText = String(settings.port)
            agentFolders = try FolderAccess(workspace: workspace).folders()
            try readRelease()
            if settings.startOnLaunch {
                serverActivity = "Starting…"
                defer { serverActivity = nil }
                try await start()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleServer() {
        guard serverActivity == nil else { return }
        serverActivity = isRunning ? "Stopping…" : "Starting…"
        Task {
            defer { serverActivity = nil }
            do {
                if let running = server {
                    await running.stop()
                    server = nil
                } else {
                    try await start()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func start() async throws {
        do {
            #if APP_STORE
            server = try await LocalServer.start(port: settings.port, repository: repository, mcpToken: mcpToken)
            #else
            server = try await LocalServer.start(port: settings.port, repository: repository)
            #endif
        } catch {
            throw LocalError("Could not start the editor on port \(settings.port). \(error)")
        }
    }

    func applyPort() {
        guard !isRunning, serverActivity == nil else { return }
        guard let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            errorMessage = "Enter a port from 1024 through 65535."
            return
        }
        var updated = settings
        updated.port = port
        saveSettings(updated)
    }

    func setAutoStart(_ enabled: Bool) {
        var updated = settings
        updated.startOnLaunch = enabled
        saveSettings(updated)
    }

    private func saveSettings(_ updated: ServerSettings) {
        do {
            try workspace.save(updated)
            settings = updated
            portText = String(settings.port)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    #if !APP_STORE
    func checkForUpdate() {
        guard updateActivity == nil else { return }
        updateActivity = "Checking for updates…"
        updateMessage = nil
        Task {
            defer { updateActivity = nil }
            do {
                let latest = try await UpstreamRelease.latest()
                upstream = latest
                updateMessage = !latest.isNewer(than: version)
                    ? "You're running the latest official editor."
                    : latest.isBreaking(from: version)
                    ? "Excalidraw \(latest.version) is a major update and may change features this app relies on. "
                        + "It is checked before it replaces your editor, and Roll Back stays available."
                    : "Excalidraw \(latest.version) is available."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func installUpdate() {
        guard updateActivity == nil, updateAvailable, let upstream else { return }
        let updater = self.updater
        updateActivity = "Installing Excalidraw \(upstream.version)…"
        updateMessage = nil
        Task {
            defer { updateActivity = nil }
            do {
                try await Task.detached(priority: .utility) { try updater.install(upstream) }.value
                try readRelease()
                updateMessage = "Updated to Excalidraw \(version). Reopen the editor to use this version. "
                    + "If it doesn't work, choose Roll Back."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func rollBack() {
        guard updateActivity == nil else { return }
        do {
            try repository.rollback()
            try readRelease()
            updateMessage = "Switched to Excalidraw \(version). Reopen the editor to use this version."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    #endif

    private func readRelease() throws {
        version = try repository.active().release.version
        let previous = try repository.selection().previous
        previousVersion = previous.flatMap { try? repository.release($0).version }
    }

    func openEditor(_ id: UUID? = nil) {
        guard isRunning else { return }
        let url = id.map(settings.diagramURL) ?? settings.editorURL
        if !NSWorkspace.shared.open(url) {
            errorMessage = "The default browser could not open the editor."
        }
    }

    func refreshDiagrams(more: Bool = false) {
        let library = DiagramLibrary(workspace)
        let offset = more ? (nextDiagramOffset ?? 0) : 0
        do {
            let page = try library.list(offset: offset)
            if more {
                let currentIDs = Set(diagrams.map(\.id))
                diagrams.append(contentsOf: page.items.filter { !currentIDs.contains($0.id) })
            } else {
                diagrams = page.items
            }
            nextDiagramOffset = page.nextOffset
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addAgentFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = true
        picker.prompt = "Share with Agents"
        guard picker.runModal() == .OK else { return }
        do {
            for folder in picker.urls { agentFolders = try FolderAccess(workspace: workspace).add(folder) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeAgentFolder(_ folder: AgentFolder) {
        do { agentFolders = try FolderAccess(workspace: workspace).remove(folder.path) }
        catch { errorMessage = error.localizedDescription }
    }

    func importDiagram() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: "excalidraw") ?? .json, .json]
        picker.allowsMultipleSelection = true
        picker.prompt = "Import"
        guard picker.runModal() == .OK else { return }
        let library = DiagramLibrary(workspace)
        var failures: [String] = []
        for file in picker.urls {
            do { _ = try library.importFile(file) }
            catch { failures.append(file.lastPathComponent + " — " + error.localizedDescription) }
        }
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        refreshDiagrams()
    }

    func exportDiagram(_ diagram: DiagramSummary) {
        do {
            let record = try DiagramLibrary(workspace).load(diagram.id)
            let picker = NSSavePanel()
            picker.allowedContentTypes = [UTType(filenameExtension: "excalidraw") ?? .json]
            picker.nameFieldStringValue = diagram.title.replacingOccurrences(of: "/", with: "-") + ".excalidraw"
            picker.prompt = "Export"
            if picker.runModal() == .OK, let url = picker.url {
                try DiagramLibrary.fileBytes(record.scene).write(to: url, options: .atomic)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Saves a C4 model diagram as text: one Markdown document with everything, or a single format.
    func exportC4(_ diagram: DiagramSummary, format: C4Model.ExportFormat) {
        do {
            let record = try DiagramLibrary(workspace).load(diagram.id)
            let stored = try C4Model.stored(in: record.scene)
            let text = try stored.model.text(format, source: stored.source)
            let picker = NSSavePanel()
            let fileExtension = C4Model.fileExtension(format)
            picker.allowedContentTypes = [UTType(filenameExtension: fileExtension) ?? .plainText]
            picker.nameFieldStringValue = diagram.title.replacingOccurrences(of: "/", with: "-") + "." + fileExtension
            picker.prompt = "Export"
            if picker.runModal() == .OK, let url = picker.url {
                try Data(text.utf8).write(to: url, options: .atomic)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revealLibrary() {
        do {
            try workspace.prepare()
            NSWorkspace.shared.open(workspace.diagrams)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

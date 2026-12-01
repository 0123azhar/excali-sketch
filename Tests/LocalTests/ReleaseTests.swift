import Foundation
@testable import LocalCore
import Testing

struct ReleaseTests {
    @Test func failedActivationKeepsCurrentVersionAndRollbackKeepsDiagrams() throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try workspace.prepare()
        let bundled = workspace.root.appending(path: "Bundled")
        let stage = workspace.root.appending(path: "Candidate")
        try fixture(at: bundled, version: "0.18.0")
        try fixture(at: stage, version: "0.18.1")
        let repository = ReleaseRepository(workspace: workspace, bundled: bundled)
        let library = DiagramLibrary(workspace)
        let scene = Data(#"{"type":"excalidraw","version":2,"elements":[]}"#.utf8)
        let diagram = try library.save(title: "Keep this diagram", scene: scene)

        #expect(throws: LocalError.self) { try repository.activate(staged: stage, version: "0.19.0") }
        #expect(try repository.active().release.version == "0.18.0")
        try repository.activate(staged: stage, version: "0.18.1")
        #expect(try repository.active().release.version == "0.18.1")
        let storeRepository = ReleaseRepository(workspace: workspace, bundled: bundled, bundledOnly: true)
        #expect(try storeRepository.active().release.version == "0.18.0")
        #expect(try storeRepository.servedFolder(repository.active().id) == nil)
        try repository.rollback()
        #expect(try repository.active().release.version == "0.18.0")
        #expect(try library.load(diagram.id).summary.revision == diagram.revision)
    }

    @Test func flagsSemverBreakingUpdates() throws {
        func release(_ version: String) throws -> UpstreamRelease {
            try JSONDecoder().decode(UpstreamRelease.self, from: Data(
                #"{"name":"@excalidraw/excalidraw","version":"\#(version)","dist":{"integrity":"sha512-x","tarball":"t"}}"#.utf8))
        }
        #expect(try !release("0.18.2").isBreaking(from: "0.18.1"))
        #expect(try release("0.19.0").isBreaking(from: "0.18.1"))
        #expect(try release("1.0.0").isBreaking(from: "0.18.1"))
        #expect(try !release("1.4.0").isBreaking(from: "1.2.3"))
        #expect(try release("2.0.0").isBreaking(from: "1.2.3"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXCALIDRAW_TEST_BUNDLE"] != nil))
    func bundlesAndInstallsAnOfficialRelease() async throws {
        let bundle = try #require(ProcessInfo.processInfo.environment["EXCALIDRAW_TEST_BUNDLE"])
        let contents = URL(fileURLWithPath: bundle).appending(path: "Contents")
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try workspace.prepare()
        let old = workspace.root.appending(path: "Bundled")
        try fixture(at: old, version: "0.18.0")
        if let cache = ProcessInfo.processInfo.environment["EXCALIDRAW_TEST_NPM_CACHE"] {
            try FileManager.default.createSymbolicLink(
                at: workspace.root.appending(path: "UpdateCache"), withDestinationURL: URL(fileURLWithPath: cache))
        }
        let repository = ReleaseRepository(workspace: workspace, bundled: old)
        let updater = EditorUpdater(
            repository: repository, template: contents.appending(path: "Resources/EditorTemplate"),
            node: contents.appending(path: "Helpers/excalidraw-node"),
            npm: contents.appending(path: "Resources/Updater/npm/bin/npm-cli.js"))
        let latest = try await UpstreamRelease.latest()
        try updater.install(latest)
        #expect(try repository.active().release.version == latest.version)
        try repository.rollback()
        #expect(try repository.active().release.version == "0.18.0")
    }

}

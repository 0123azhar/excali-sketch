import Foundation
import LocalCore
import LocalMCP
import MCP

@main
struct MCPService {
    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            if arguments == ["--version"] {
                print(Workspace.version)
                return
            }
            let workspace: Workspace
            switch arguments.count {
            case 0:
                workspace = Workspace()
            case 2 where arguments[0] == "--data-dir":
                workspace = Workspace(root: URL(fileURLWithPath: arguments[1], isDirectory: true))
            default:
                throw LocalError("Usage: excalidraw-mcp [--data-dir <directory>]")
            }
            let service = await makeDiagramMCPServer(workspace: workspace, fileAccess: true)
            try await service.start(transport: StdioTransport())
            await service.waitUntilCompleted()
        } catch {
            FileHandle.standardError.write(Data(("Excalidraw MCP: " + error.localizedDescription + "\n").utf8))
            Foundation.exit(EXIT_FAILURE)
        }
    }
}

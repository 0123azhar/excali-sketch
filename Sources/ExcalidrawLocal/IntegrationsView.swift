import LocalCore
import LocalMCP
import SwiftUI

struct IntegrationsView: View {
    enum Client: String, CaseIterable, Identifiable {
        case codex = "Codex"
        case claude = "Claude Code"
        case vscode = "VS Code"
        case other = "Other Clients"

        var id: Self { self }

        var steps: String {
            #if APP_STORE
            switch self {
            case .codex: "Add this entry to your Codex config.toml and restart Codex."
            case .claude: "Run this in Terminal and check the connection with /mcp."
            case .vscode: "Merge this entry into your VS Code MCP user configuration."
            case .other: "Merge this into your client's mcpServers configuration."
            }
            #else
            switch self {
            case .codex: "Run this in Terminal, then restart Codex or reload its VS Code extension."
            case .claude: "Run this in Terminal, then restart Claude Code. Use /mcp to check the connection."
            case .vscode: "Run MCP: Open User Configuration in the Command Palette and add the server under servers. GitHub Copilot's portable .mcp.json uses the Other Clients format."
            case .other: "Merge this entry into your client’s mcpServers configuration. Select the stdio transport if your client asks."
            }
            #endif
        }

        var link: URL? {
            switch self {
            case .codex: URL(string: "https://developers.openai.com/codex/mcp")
            case .claude: URL(string: "https://code.claude.com/docs/en/mcp")
            case .vscode: URL(string: "https://code.visualstudio.com/docs/agents/reference/mcp-configuration")
            case .other: nil
            }
        }
    }

    let model: AppModel
    let copy: (String) -> Void
    @State private var client: Client = .codex

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            PageHeading(title: "MCP Setup", subtitle: "Give coding agents access to your local diagram library.")
            Panel {
                Picker("MCP client", selection: $client) {
                    ForEach(Client.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(client.steps).font(.callout).foregroundStyle(.secondary)
                Text(configuration)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                HStack {
                    Button(copyLabel,
                           systemImage: "document.on.document") { copy(configuration) }
                        .buttonStyle(.borderedProminent)
                    Spacer()
                    if let link = client.link { Link("Client Documentation", destination: link) }
                }
            }
            CapabilitiesPanel()
            SharedFoldersPanel(model: model)
            Panel {
                PanelHeading(title: "Test the Connection", icon: "checkmark.circle")
                Text("Ask your agent to create a diagram showing Request → Process → Response, then refresh the Diagrams tab.")
                    .font(.callout)
                Text(connectionNote).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var connectionNote: String {
        #if APP_STORE
        "Start the server and keep this app open while your agents use it. Keep the access token private."
        #else
        "Agents can save and read diagrams while the editor is stopped. Start the server to open their editor links."
        #endif
    }

    private var copyLabel: String {
        #if APP_STORE
        client == .claude ? "Copy Command" : "Copy Configuration"
        #else
        client == .codex || client == .claude ? "Copy Command" : "Copy Configuration"
        #endif
    }

    private var configuration: String {
        #if APP_STORE
        let url = model.settings.address + "/mcp"
        let authorization = "Bearer " + model.mcpToken
        switch client {
        case .codex:
            return """
            [mcp_servers.sketch-relay]
            url = "\(url)"
            http_headers = { Authorization = "\(authorization)" }
            """
        case .claude:
            return "claude mcp add --scope user --transport http sketch-relay '\(url)' --header 'Authorization: \(authorization)'"
        case .vscode, .other:
            let key = client == .vscode ? "servers" : "mcpServers"
            let entry: [String: Any] = ["type": "http", "url": url, "headers": ["Authorization": authorization]]
            let value = [key: ["sketch-relay": entry]]
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        #else
        let path = model.helper.path
        let escaped = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        switch client {
        case .codex: return "codex mcp add excalidraw-local -- \(escaped)"
        case .claude: return "claude mcp add --scope user --transport stdio excalidraw-local -- \(escaped)"
        case .vscode, .other:
            let key = client == .vscode ? "servers" : "mcpServers"
            let value = [key: ["excalidraw-local": ["type": "stdio", "command": path, "args": []]]] as [String: Any]
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        #endif
    }
}

/// Lists every MCP tool in plain language, grouped by what it helps you do.
struct CapabilitiesPanel: View {
    var body: some View {
        Panel {
            PanelHeading(title: "What Agents Can Do", icon: "wand.and.sparkles")
            Text("Once connected, an agent can use these tools on your diagram library. Ask in your own words, or name a tool to be specific.")
                .font(.callout).foregroundStyle(.secondary)
            let capabilities = MCPCapability.all
            ForEach(MCPCapability.Group.allCases, id: \.self) { group in
                let members = capabilities.filter { $0.group == group }
                if !members.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(group.rawValue.uppercased())
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(members) { CapabilityRow(capability: $0) }
                    }
                }
            }
        }
    }
}

private struct CapabilityRow: View {
    let capability: MCPCapability

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: capability.symbol)
                .foregroundStyle(.tint)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(capability.title).font(.callout.weight(.semibold))
                    Text(capability.tool)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Text(capability.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The folders `import_file` and `export_diagram` may use. Agents cannot reach any other file path.
private struct SharedFoldersPanel: View {
    let model: AppModel

    var body: some View {
        Panel {
            PanelHeading(title: "Folders Agents Can Use", icon: "folder.badge.person.crop")
            Text("Agents can import and export .excalidraw files only inside these folders. Add a project or repository folder to let them keep diagrams next to code.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(model.agentFolders) { folder in
                HStack {
                    Image(systemName: "folder").foregroundStyle(.tint).accessibilityHidden(true)
                    Text(folder.path).font(.callout).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { model.removeAgentFolder(folder) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help("Stop sharing \(folder.path)")
                }
            }
            Button("Add Folder…", systemImage: "plus") { model.addAgentFolder() }
        }
    }
}

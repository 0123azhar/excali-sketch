/// A plain-language description of one MCP tool, shown in the app so people know what their agents can do.
/// `MCPCapabilityTests` keeps this catalog in step with `DiagramTools.definitions`.
public struct MCPCapability: Identifiable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case create = "Create"
        case review = "Check and Read"
        case manage = "Manage the Library"
        case files = "Work with Files"
    }

    public let tool: String
    public let title: String
    public let summary: String
    public let symbol: String
    public let group: Group

    public var id: String { tool }

    public static let all: [MCPCapability] = [
        .init(tool: "get_server_status", title: "Check the editor",
              summary: "See whether the editor is running and get its address, so agents can hand you working links.",
              symbol: "antenna.radiowaves.left.and.right", group: .review),
        .init(tool: "list_diagrams", title: "Browse diagrams",
              summary: "List your saved diagrams, newest first, with links that open each one in the editor.",
              symbol: "list.bullet.rectangle", group: .manage),
        .init(tool: "get_diagram", title: "Read a diagram",
              summary: "Open a saved diagram's contents so an agent can review or extend what you drew.",
              symbol: "doc.text.magnifyingglass", group: .review),
        .init(tool: "create_diagram", title: "Sketch a diagram",
              summary: "Turn a description into labeled boxes, ellipses, diamonds and arrows, placed in a table, automatically or at chosen positions, with arrows routed around shapes.",
              symbol: "square.and.pencil", group: .create),
        .init(tool: "create_c4_model", title: "Model a software system",
              summary: "Build a self-contained C4 model: an index, linked views from the landscape down to code, dynamic and deployment views, each with a key, and notes with decisions, assumptions and risks.",
              symbol: "square.stack.3d.down.right", group: .create),
        .init(tool: "update_c4_model", title: "Change a C4 model",
              summary: "Add, change or remove elements, relationships, views and notes in a C4 model and redraw it, so large models are built in small steps without files.",
              symbol: "square.stack.3d.up.badge.automatic", group: .create),
        .init(tool: "get_c4_model", title: "Export a C4 model",
              summary: "Read a C4 model back as one Markdown document with every view, catalog and decision, or as JSON, Structurizr DSL, C4-PlantUML or Mermaid.",
              symbol: "doc.plaintext", group: .review),
        .init(tool: "describe_diagram", title: "Describe a diagram",
              summary: "List a diagram's frames, labelled shapes, text and arrows as structured data, from the library or a shared file.",
              symbol: "list.bullet.indent", group: .review),
        .init(tool: "save_scene", title: "Save a complete scene",
              summary: "Store a full Excalidraw drawing, or replace an existing one without overwriting newer edits.",
              symbol: "square.and.arrow.down", group: .create),
        .init(tool: "render_diagram", title: "Preview as an image",
              summary: "Render a diagram, a region or a single C4 view to PNG and flag problems such as detached arrows, arrows crossing shapes and overlapping labels.",
              symbol: "photo", group: .review),
        .init(tool: "delete_diagram", title: "Delete a diagram",
              summary: "Remove a diagram permanently, only when the agent holds its latest version.",
              symbol: "trash", group: .manage),
        .init(tool: "import_file", title: "Import a file",
              summary: "Add a .excalidraw file from a shared folder to the library, or update a diagram from it.",
              symbol: "tray.and.arrow.down", group: .files),
        .init(tool: "export_diagram", title: "Export to a file",
              summary: "Write a diagram to a .excalidraw file in a shared folder, for example next to code in a repository, creating missing folders.",
              symbol: "tray.and.arrow.up", group: .files)
    ]

    init(tool: String, title: String, summary: String, symbol: String, group: Group) {
        self.tool = tool
        self.title = title
        self.summary = summary
        self.symbol = symbol
        self.group = group
    }
}

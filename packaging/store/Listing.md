# Excali Sketch

**Subtitle**

Local diagrams and MCP

**Description**

Draw and manage editable diagrams on your Mac. Excali Sketch serves an offline diagram editor in your browser and keeps your diagrams in a local library. Import and export native .excalidraw files to share your work.

Connect Codex, Claude Code, VS Code, or another compatible MCP client to create, browse, update, and delete diagrams. Create linked C4 architecture diagrams and zoom from the system landscape and context through containers and components to individual code elements, with dynamic and deployment views and a key on every view. Arrows are routed around shapes, and agents receive warnings when a layout needs attention. Export a C4 model as Structurizr DSL, C4-PlantUML, or Mermaid. Keep Excali Sketch open while using the connection.

**What's New in 1.1.0**

- C4 models can cover several software systems and add system landscape, dynamic, and deployment views.
- Every C4 view has a title and a key. Asynchronous relationships, data stores, tags, and UML members and relationships are supported.
- Context views also show, dashed, what a neighboring system relates to.
- Arrows are routed around shapes and labels. Layout checks report arrows that cross shapes and labels that overlap.
- Read a C4 model back as JSON, Structurizr DSL, C4-PlantUML, or Mermaid, and describe any diagram's content.
- Place diagram nodes by row and column, preview layouts without saving, and read large inputs from files in shared folders.
- Exports create missing folders inside a shared folder.

Excali Sketch is an independent app by azarga built with the open-source Excalidraw editor.

## App Review notes

Open the app and choose Open Editor. Draw a shape, name the diagram, and choose Save to Library. Return to the app and select Diagrams, then Refresh to see the saved file.

MCP is optional for reviewing the drawing workflow. In MCP Setup, copy a client configuration. Connect from a client on the same Mac, then call list_diagrams or create_diagram. To review C4, ask the client to create a C4 model with create_c4_model, including a dynamic view and a deployment. Open its editor link and follow a component through to its code frame. Then call get_c4_model with format structurizr to read the model back. Folder sharing is optional for this workflow. It is needed only to read or write files, and each folder is chosen by the user in MCP Setup. The HTTP server listens on 127.0.0.1 and the MCP endpoint requires a randomly generated bearer token. The app requires no account.

The app needs the com.apple.security.network.server entitlement because it accepts incoming connections. While it runs, it binds an HTTP server to 127.0.0.1 on the port set in the Server tab. That server serves the bundled editor that Open Editor loads, and hosts the MCP endpoint that clients on the same Mac connect to. Other machines cannot reach it. The server is built on SwiftNIO. Without this entitlement the sandbox blocks the listening socket, and neither the editor nor MCP works.

The app and web editor ship together. Editor updates are bundled in new App Store builds. The app stores its library in its sandbox container and imports or exports files selected by the user.

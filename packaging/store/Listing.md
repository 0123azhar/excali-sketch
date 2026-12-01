# Excali Sketch

**Subtitle**

Local diagrams and MCP

**Description**

Draw and manage editable diagrams on your Mac. Excali Sketch serves an offline diagram editor in your browser and keeps your diagrams in a local library. Import and export native .excalidraw files to share your work.

Connect Codex, Claude Code, VS Code, or another compatible MCP client to create, browse, update, and delete diagrams. Create linked C4 architecture diagrams and zoom from system context through containers and components to individual code elements. Keep Excali Sketch open while using the connection.

Excali Sketch is an independent app by azarga built with the open-source Excalidraw editor.

## App Review notes

Open the app and choose Open Editor. Draw a shape, name the diagram, and choose Save to Library. Return to the app and select Diagrams, then Refresh to see the saved file.

MCP is optional for reviewing the drawing workflow. In MCP Setup, copy a client configuration. Connect from a client on the same Mac, then call list_diagrams or create_diagram. To review C4, ask the client to create a four-level C4 model with create_c4_model. Open its editor link and follow a component through to its code frame. Folder sharing is optional for this workflow. The HTTP server listens on 127.0.0.1 and the MCP endpoint requires a randomly generated bearer token. The app requires no account.

The app and web editor ship together. Editor updates are bundled in new App Store builds. The app stores its library in its sandbox container and imports or exports files selected by the user.

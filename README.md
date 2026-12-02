# Excali Sketch

Excali Sketch is a standalone macOS app that serves the official open-source Excalidraw editor on loopback and shares a diagram library with coding agents through MCP. It requires macOS 14 or later. The app bundles the editor and its runtime, so the installed app opens without a package manager, developer tools, or an internet connection.

The same source builds **Excalidraw Local** for direct distribution. The sections below describe that variant, followed by the Mac App Store build.

## Open the app

Open **Excalidraw Local.app** from a permanent location such as Applications. The default editor address is `http://127.0.0.1:3077/`. Use **Open Editor** to draw in your browser and **Save to Library** to save the scene. The **Diagrams** tab can open, import, and export native `.excalidraw` files. Keep the app running to serve the editor. MCP clients can read and save diagrams independently of the editor.

The default library is `~/Library/Application Support/Excalidraw Local/Diagrams`. Back up this folder to retain your diagrams. Updates leave the library in place. Excalidraw Local serves a single-user editor with no cloud accounts or live collaboration. The editor's content security policy limits network requests to the local origin.

## Connect an MCP client

Open **MCP Setup** in the app and copy the command or JSON for your client. The app inserts the actual path to its bundled helper. If you move the app after configuring clients, update the path in their configurations. The same page lists every tool an agent can use, grouped by purpose.

- **Codex** runs `codex mcp add excalidraw-local -- '<absolute helper path>'`. The Codex VS Code extension can use the same configuration. [Codex MCP documentation](https://developers.openai.com/codex/mcp)
- **Claude Code** runs `claude mcp add --scope user --transport stdio excalidraw-local -- '<absolute helper path>'`. This also applies to local Claude Code sessions in VS Code. [Claude Code MCP documentation](https://code.claude.com/docs/en/mcp)
- **VS Code** supports an editor-managed `.vscode/mcp.json` or user configuration with a top-level `servers` object. For Copilot's portable workspace `.mcp.json` and extensions that use a top-level `mcpServers` object, copy **Other Clients**. Merge the generated entry with any existing servers. [VS Code MCP configuration reference](https://code.visualstudio.com/docs/agents/reference/mcp-configuration)

Try this prompt. “Create an editable Excalidraw diagram showing Request → Process → Response. Give me the local editor link.”

| Tool | Operation |
| --- | --- |
| `get_server_status` | Get the editor URL, connection status, and active editor version |
| `create_diagram` | Create labeled shapes and arrows. Place nodes by `row` and `column` for a table that cannot overlap, omit placement for an automatic grid, or give `x` and `y`. Nodes grow to fit their labels, which wrap at 36 characters. Arrows are routed around other shapes and take an optional `color`, `style` (`solid`, `dashed`, `dotted`) and `startArrowhead`/`endArrowhead`. Overlapping coordinates fail with every overlapping pair unless `avoidOverlaps` is true. `dryRun` returns each node's frame and the warnings without saving; `path` reads the arguments from a `.json` file |
| `create_c4_model` | Build a self-contained C4 model: an index frame that links every view, linked landscape, context, container, component, code, dynamic and deployment views with a title and key on every frame, and a notes frame with the summary, assumptions, decisions, risks and notes. Returns an editor link and frame ID for every view. `dryRun` checks the model without saving |
| `update_c4_model` | Change a stored C4 model and redraw it: `set` top-level fields, `upsert` elements, relationships, views and documentation by key, and `remove` them (an element takes its descendants and every reference with it). Builds a large model in small calls without files |
| `get_c4_model` | Read a C4 model back as one Markdown `document` (every view, catalog, decision, risk and note, with Structurizr DSL and PlantUML appendices), or as JSON, Structurizr DSL, C4-PlantUML or Mermaid, inline or written to one file |
| `describe_diagram` | List a saved diagram's or a `.excalidraw` file's frames, labelled shapes, free text and arrows (with the labels of the shapes they connect) as structured data |
| `list_diagrams` | Find saved diagrams, with pagination |
| `get_diagram` | Read a scene and its revision. Request `includeFiles` when you need embedded image data. An update without `files` retains attachments |
| `render_diagram` | Render a saved diagram as a PNG so an agent can check its layout. Draws shapes, arrows, and text at their saved positions without the hand-drawn style. `region` zooms into part of a large diagram and `maxSize` limits the longest side (64–4096 px). Warnings name detached arrows, arrows that pass through shapes, overlapping labels and overlapping shapes; every save reports the same warnings. Runs in the app sandbox with no file or network access |
| `save_scene` | Save complete version 2 Excalidraw JSON. Replacing a diagram requires its ID and current revision |
| `delete_diagram` | Permanently delete a diagram. Requires its current revision, so a diagram edited since it was read is kept |
| `import_file` | Save a local `.excalidraw` file by absolute path, so large scenes need not pass through the conversation. Include `id` and `revision` to replace a diagram |
| `export_diagram` | Write a diagram to a local `.excalidraw` file, for example in a repository, creating missing folders inside the shared folder. Replaces an existing file only with `overwrite` |

`create_diagram`, `save_scene`, `import_file`, and `render_diagram` also return `warnings` for problems the editor loads silently but draws wrongly: duplicate element IDs (and arrows bound to one), references to missing elements, bound arrows whose ends sit more than 40 units from their element, and labels larger than their shape. `export_diagram` and the app's **Export** write indented JSON with sorted keys, so a diagram kept in a repository diffs line by line.

Both builds serve the same tools. `import_file` and `export_diagram` accept paths only inside folders you add under **MCP Setup › Folders Agents Can Use**; any other path is refused. The Mac App Store build keeps that access across launches with security-scoped bookmarks. The bundled helper uses standard I/O and runs on the same Mac as the app. For a remote VS Code workspace, configure a local client session if you want to use this Mac's library.

## Create a C4 model over MCP

Pass the contents of [the SwilChain–Studio example](Examples/swilchain-studio.c4.json) as the arguments to `create_c4_model`. Its four editable frames follow Studio from the owner requesting work down to the Swift methods that construct its graph. The example places the SwilChain library inside the Studio runner process.

A C4 diagram is self-contained. The model, its documentation and every export live in the diagram, so neither the agent nor you need any other file. Open the index frame to reach every view, or use **Diagrams › Export** in the app to save the architecture document, Structurizr DSL, C4-PlantUML, Mermaid or the model JSON.

**Elements.** Set `system` to the primary software system's ID. Give every element a unique `id`, `kind`, `name` and `description` (up to 2,000 characters; boxes show an excerpt, exports keep it whole). A person or system is top-level. A container belongs to any system, a component to a container, and a code element to a component. Use `parent` for that ownership and `technology` for details such as SQLite, Swift protocol or Swift method. Mark elements owned by others with `external: true` (grey in every view), draw a data store as a cylinder with `shape: "database"`, add up to ten `tags` (shown as «tag»), and give code elements UML `members`. Record who owns an element in `owner`, link its documentation in `url`, and keep facts such as port, auth, data owned or scaling in `properties`. Siblings that share a `group` are drawn inside one named, dashed boundary and exported as a Structurizr group. Every system with children gets its own context and container views, and each parent with children gets its own detail view, so one call can model several systems.

**Relationships.** Define directed relationships with `from`, `to`, a verb phrase in `label`, an optional `technology` such as JSON-RPC, `interaction: "async"` for a dashed asynchronous arrow, `properties` for details such as port or payload, and, between code elements, a `uml` kind (`uses`, `depends`, `implements`, `extends`, `composes`, `aggregates`). A relationship has a direction: A → B and B → A, such as a request and its callback, are two relationships and both are drawn. Two relationships in the same direction between the same pair are refused; combine them into one label such as "Reads and writes". Author the relationship at each level where you want to show it.

**Views.** A view includes its subject's immediate children, the outside elements they directly interact with at the same or a higher abstraction, and the relationships among everything shown. Container and component views draw the system or container boundary around their own elements, with people and callers to the left and dependencies to the right. A context view also shows, with a dashed outline, the people and systems that a neighbor without a context view of its own relates to; set `contextDepth: 1` for direct neighbors only. A system landscape frame (`c4:landscape`) is added when `landscape` is true or a relationship joins two people or systems that no context view shows together. `dynamicViews` take an `id`, `title`, optional `scope` (a system or container) and ordered `steps`, drawn as numbered arrows. `deployments` take an `id`, `title` and nested `nodes` (`parent`, `technology`, `instances` listing element IDs, and `count` for identical replicas); a node with no instances or children is an infrastructure node. Model relationships between deployed instances are drawn automatically, and `relationships` add more between infrastructure nodes and deployed elements; a node that holds instances or nodes is a boundary and cannot be an end. Frames are arranged in one row per level. Each view supports up to 80 visible elements and 150 relationships; the model supports 400 elements and 1,000 relationships.

**Documentation.** `summary`, `assumptions`, `decisions` (architecture decision records with `id`, `title`, `status`, `context`, `decision` and `consequences`), `risks` (with `severity` and `recommendation`) and `notes` (titled Markdown sections, such as cross-cutting concerns) appear in the notes frame and in the document export.

**Large models.** Create the model with part of the catalog, then add the rest with `update_c4_model` in as many calls as you like: `upsert` merges elements by `id` and relationships by `from` and `to` (a `null` field is removed), decisions by `id`, risks and notes by `title`; dynamic views and deployments are replaced whole by `id`. `remove` deletes by the same keys and reports everything it took with it. `revision` is optional; when given it must be current, so no edit is lost. Arguments can still be read from a `.json` file with `path`, but it is never needed.

**Reading it back.** `get_c4_model` returns `document` (one Markdown file: the summary, every view as Mermaid with its key, element, relationship, dynamic-view and deployment catalogs, assumptions, decisions, risks, notes, and the Structurizr DSL and C4-PlantUML as appendices), `json` (ready to edit and resend), `structurizr` (a DSL workspace with groups, properties, URLs, replica counts, deployment relationships, code elements as component properties and dynamic views that Structurizr accepts for their scope), `plantuml` (one C4-PlantUML diagram per view with a legend) or `mermaid` (one block and key per view). Text is kept as written: angle brackets and arrows survive in every format. Give `path` only when a repository must hold a copy, and write the single document. Layout edits made by hand in the editor are not part of the stored model.

Every save reports warnings that name the relationship and frame concerned, such as `Arrow "relationship api → db" … in frame "2 · Containers · Shop"`. Open the returned `indexURL` or a URL in `views` to open zoomed to that frame, follow an element's link to drill down, and follow "↑ Index of views" to return. For a PNG, call `render_diagram` with the diagram's `id` and a `frameId` from `views`. Pass the complete updated model with the diagram's `id` and current `revision` to `create_c4_model` to rebuild it from scratch; regeneration replaces the drawn scene, including manual layout edits.

## Update the editor

Choose **Check for Updates** in **Server**. Excalidraw Local checks the official [Excalidraw npm package](https://www.npmjs.com/package/@excalidraw/excalidraw) for a stable release. Install downloads the selected package, verifies its registry integrity record, and builds the browser assets with the bundled runtime. The active version switches only after the build is validated. **Roll Back** switches to the previous available release. Reopen the editor to use the selected version.

## Build and verify

The pinned dependencies use the Swift 6.4 toolchain. The build was verified with Xcode 27.2 and requires network access on the first run. Build a universal app for Apple silicon and Intel with:

```sh
./scripts/package-app.sh
```

Use `./scripts/package-app.sh --native` for the current architecture only. The script verifies the bundled runtime against pinned checksums, uses the checked-in dependency locks, and produces an app and zip in `dist/`.

Run `swift test` to verify diagram storage, revision conflicts, and server behavior. Run `node scripts/smoke-app.mjs "dist/Excalidraw Local.app"` with Node.js 22 or later and Chrome to check MCP and browser editing against the packaged app. The build is ad-hoc signed by default for local use. Set `SIGN_IDENTITY` to a Developer ID Application identity to sign for distribution, then notarize the finished app before distributing it to other users.

Excalidraw Local wraps [Excalidraw](https://github.com/excalidraw/excalidraw) and uses the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk).

## Mac App Store build

The sandboxed Store variant ships editor updates with the app and uses authenticated Streamable HTTP for local MCP clients. See [Mac App Store release instructions](packaging/store/Release.md) for signing and packaging.

## Privacy and support

The GitHub Pages source lives in `docs/` and is published from `main`. It includes the [privacy policy](docs/privacy/index.html) and [support contact](docs/support/index.html).

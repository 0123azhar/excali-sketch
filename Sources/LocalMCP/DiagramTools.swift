import CoreGraphics
import Foundation
import LocalCore
import MCP

/// Builds the MCP server. Every build serves the same tools; file paths work only inside folders the user shared in the app.
public func makeDiagramMCPServer(workspace: Workspace, port: Int? = nil, editorVersion: String? = nil) async -> Server {
    let service = Server(name: "excalidraw-local", version: Workspace.version,
        instructions: "Create editable diagrams in the local Excalidraw library. Each diagram is self-contained: a C4 model lives inside its diagram, so no files are needed to build, change or document it."
            + " Use create_c4_model for a C4 model: an index frame, linked landscape, context, container, component, code, dynamic and deployment frames with a key on each, and a notes frame with the summary, assumptions, decisions (ADRs), risks and notes you include. Elements may carry owner, url, group and properties (port, auth, data owned, scaling)."
            + " Build a large model in parts: create it with some elements, then add or change the rest with update_c4_model (upsert, remove, set) — never write a .json file for it. get_c4_model returns the model as json, structurizr, plantuml, mermaid or document: one Markdown file with every view, catalog, decision, risk and note plus the Structurizr DSL and PlantUML. If a repository needs a copy, write only that one document with path."
            + " Use create_diagram for shapes and arrows (place nodes by row and column to avoid overlaps) or save_scene for complete Excalidraw JSON. Pass dryRun to check sizes, views and warnings without saving. Arrows are routed around shapes; warnings name the relationship and frame they concern. To replace or delete a scene, get its current revision first. Open the returned editorURL when the macOS app is running."
            + " To read an existing drawing, call describe_diagram with a diagram ID or a .excalidraw path instead of reading raw JSON. import_file, export_diagram, describe_diagram, get_c4_model and path arguments use files only inside folders the user shared in the app.",
        capabilities: .init(tools: .init()))
    let tools = DiagramTools(workspace: workspace, port: port, editorVersion: editorVersion)
    await service.withMethodHandler(ListTools.self) { _ in .init(tools: DiagramTools.definitions) }
    await service.withMethodHandler(CallTool.self) { request in await tools.call(request) }
    return service
}

struct DiagramTools: Sendable {
    let workspace: Workspace
    let port: Int?
    let editorVersion: String?

    static var definitions: [Tool] { libraryTools + fileTools }

    static let libraryTools: [Tool] = [
        tool("get_server_status", "Check whether the local editor is running and get its URL.",
             schema: object([:]), readOnly: true),
        tool("list_diagrams", "List saved diagrams, newest first, with IDs, revisions, and editor URLs.",
             schema: object([
                "offset": ["type": "integer", "minimum": 0],
                "limit": ["type": "integer", "minimum": 1, "maximum": 100, "default": 50]
             ]), readOnly: true),
        tool("get_diagram", "Read a saved diagram and its revision. Embedded files are omitted unless requested. An update without files retains existing attachments.",
             schema: object(["id": id, "includeFiles": ["type": "boolean", "default": false]],
                            required: ["id"]), readOnly: true),
        tool("create_diagram", "Create a diagram from labeled rectangles, ellipses, diamonds, and arrows. Nodes grow to fit their labels (wrapped at 36 characters per line; an ellipse is about 1.4 times wider than a rectangle). Place nodes by row and column for a table that cannot overlap, omit placement for an automatic grid, or set x and y. Arrows are routed around other shapes. Overlapping x and y fail with every overlapping pair unless avoidOverlaps is true. dryRun returns each node's frame and the warnings without saving. path reads all arguments from a .json file in a shared folder.",
             schema: object([
                "title": title, "dryRun": dryRun, "path": argumentsPath,
                "avoidOverlaps": ["type": "boolean", "default": false, "description": "Move nodes whose x and y overlap to the right instead of failing."],
                "nodes": [
                    "type": "array", "minItems": 1, "maxItems": 80,
                    "items": object([
                        "id": ["type": "string", "minLength": 1, "maxLength": 64],
                        "label": ["type": "string", "minLength": 1, "maxLength": .int(DiagramBuilder.maximumLabelLength)],
                        "shape": ["type": "string", "enum": ["rectangle", "ellipse", "diamond"]],
                        "x": ["type": "number", "minimum": -100000, "maximum": 100000],
                        "y": ["type": "number", "minimum": -100000, "maximum": 100000],
                        "row": ["type": "integer", "minimum": 0, "maximum": 79, "description": "Table row; rows are as tall as their tallest node."],
                        "column": ["type": "integer", "minimum": 0, "maximum": 79, "description": "Table column; columns are as wide as their widest node plus room for arrow labels."],
                        "color": ["type": "string", "pattern": "^#[A-Fa-f0-9]{6}$"]
                    ], required: ["id", "label"])
                ],
                "edges": [
                    "type": "array", "maxItems": 150,
                    "items": object([
                        "from": ["type": "string"], "to": ["type": "string"],
                        "label": ["type": "string", "maxLength": .int(DiagramBuilder.maximumEdgeLabelLength)],
                        "color": ["type": "string", "pattern": "^#[A-Fa-f0-9]{6}$"],
                        "style": ["type": "string", "enum": ["solid", "dashed", "dotted"]],
                        "startArrowhead": arrowhead, "endArrowhead": arrowhead
                    ], required: ["from", "to"])
                ]
             ], required: []), readOnly: false),
        tool("create_c4_model", "Create an editable, self-contained C4 model. List people and software systems at top level and nest container → component → code under any system with parent IDs; system is the primary system. Every system with children gets context, container, component and code frames; container and component views draw the system or container boundary, and siblings sharing a group sit in a named boundary. A landscape frame is added when landscape is true or a relationship joins two people or systems. dynamicViews draw numbered steps; deployments draw nested deployment nodes (count for replicas) with element instances and infrastructure nodes. An index frame links every view, and summary, assumptions, decisions, risks and notes appear in a notes frame and in get_c4_model's document. Relationships have a direction, so A → B and B → A may both exist; author each relationship once per level where it is true. Returns view names, frame IDs and zoomed editor URLs; dryRun checks everything without saving. For a large model, start here with part of it and add the rest with update_c4_model. Include id and revision to rebuild an existing model.", schema: object(c4ModelProperties.merging([
            "title": title, "id": id, "revision": revision, "system": c4ID, "dryRun": dryRun, "path": argumentsPath,
            "elements": ["type": "array", "minItems": 1, "maxItems": .int(C4Model.Limits.elements), "items": c4Element(required: ["id", "kind", "name", "description"])],
            "relationships": ["type": "array", "maxItems": .int(C4Model.Limits.relationships), "items": c4Relationship(required: ["from", "to", "label"])]
        ]) { a, _ in a }, required: []), readOnly: false, replaces: true),
        tool("update_c4_model", "Change a C4 model made by create_c4_model and redraw it, without resending or writing the whole model. set replaces top-level fields (title, system, landscape, contextDepth, summary). upsert merges items by key: elements by id and relationships by from and to (given fields replace, null removes a field), decisions by id, risks and notes by title, assumptions by text; dynamicViews and deployments by id are replaced whole. remove deletes elements by id (with their descendants and every relationship, step and instance that refers to them), relationships by from and to, and the other lists by their key. Returns what changed, the new revision and views; dryRun checks without saving. revision is optional and, when given, must be current.", schema: object([
            "id": id, "revision": revision, "dryRun": dryRun,
            "set": object(["title": title, "system": c4ID, "landscape": ["type": "boolean"], "contextDepth": ["type": "integer", "enum": [1, 2]],
                           "summary": ["type": ["string", "null"], "maxLength": .int(C4Model.Limits.summary)]]),
            "upsert": object([
                "elements": ["type": "array", "maxItems": .int(C4Model.Limits.elements), "items": c4Element(required: ["id"], nullable: true)],
                "relationships": ["type": "array", "maxItems": .int(C4Model.Limits.relationships), "items": c4Relationship(required: ["from", "to"], nullable: true)],
                "dynamicViews": c4ModelProperties["dynamicViews"]!, "deployments": c4ModelProperties["deployments"]!,
                "decisions": c4ModelProperties["decisions"]!, "risks": c4ModelProperties["risks"]!, "notes": c4ModelProperties["notes"]!,
                "assumptions": c4ModelProperties["assumptions"]!
            ]),
            "remove": object([
                "elements": ["type": "array", "items": c4ID], "dynamicViews": ["type": "array", "items": c4ID],
                "deployments": ["type": "array", "items": c4ID], "decisions": ["type": "array", "items": ["type": "string"]],
                "risks": ["type": "array", "items": ["type": "string"]], "notes": ["type": "array", "items": ["type": "string"]],
                "assumptions": ["type": "array", "items": ["type": "string"]],
                "relationships": ["type": "array", "items": object(["from": c4ID, "to": c4ID], required: ["from", "to"])]
            ])
        ], required: ["id"]), readOnly: false, replaces: true),
        tool("get_c4_model", "Read back the C4 model stored in a create_c4_model diagram as json (ready to edit and resend), structurizr (DSL workspace: groups, properties, code elements as component properties, dynamic views valid for their scope, deployment relationships), plantuml (C4-PlantUML, one diagram per view, each with a legend), mermaid (Markdown, one block and key per view) or document (one Markdown file with the summary, every view, the element, relationship, dynamic and deployment catalogs, assumptions, decisions, risks, notes, and the DSL and PlantUML as appendices). Without path the text is returned; set path only when a repository must hold a copy.",
             schema: object([
                "id": id, "format": ["type": "string", "enum": .array(C4Model.ExportFormat.allCases.map { .string($0.rawValue) }), "default": "json"],
                "path": ["type": "string", "minLength": 1, "description": "Optional absolute output path (.json, .dsl, .puml, .md or .mmd) in a shared folder; missing folders are created."],
                "overwrite": ["type": "boolean", "default": false]
             ], required: ["id"]), readOnly: true),
        tool("describe_diagram", "List a diagram's content as structured data: frames, shapes with labels and bounds, free text, and arrows with the labels of the shapes they connect. Give id for a saved diagram or path for a .excalidraw file in a shared folder; frameId limits the list to one frame.",
             schema: object([
                "id": id, "path": path, "frameId": ["type": "string", "minLength": 1]
             ]), readOnly: true),
        tool("save_scene", "Save a complete version 2 Excalidraw scene. Omit ID and revision to create a diagram. Include both to replace an existing diagram.",
             schema: object([
                "title": title, "id": id, "revision": revision,
                "scene": [
                    "type": "object", "required": ["type", "version", "elements"],
                    "properties": [
                        "type": ["const": "excalidraw"],
                        "version": ["const": 2],
                        "elements": ["type": "array", "items": ["type": "object"], "maxItems": 20000],
                        "appState": ["type": "object"], "files": ["type": "object"]
                    ]
                ]
             ], required: ["title", "scene"]), readOnly: false, replaces: true),
        tool("render_diagram", "Render a saved diagram as a PNG so you can check its layout. Shows shapes, arrows, and text at their saved positions without Excalidraw's hand-drawn style; embedded images appear as crossed boxes. Use region, in scene coordinates, to zoom into part of a large diagram. Also lists structural warnings such as detached arrows.",
             schema: object([
                "id": id,
                "frameId": ["type": "string", "description": "Zoom to a saved Excalidraw frame. Omit region when set."],
                "region": object([
                    "x": ["type": "number"], "y": ["type": "number"],
                    "width": ["type": "number", "exclusiveMinimum": 0], "height": ["type": "number", "exclusiveMinimum": 0]
                ], required: ["x", "y", "width", "height"]),
                "maxSize": ["type": "integer", "minimum": 64, "maximum": .int(SceneRenderer.maximumDimension),
                            "default": .int(SceneRenderer.defaultDimension),
                            "description": "Longest image side in pixels."]
             ], required: ["id"]), readOnly: true),
        tool("delete_diagram", "Permanently delete a saved diagram. Requires its current revision from list_diagrams or get_diagram.",
             schema: object(["id": id, "revision": revision], required: ["id", "revision"]), readOnly: false, replaces: true)
    ]

    static let fileTools: [Tool] = [
        tool("import_file", "Save a local .excalidraw file to the library without sending its JSON. The file must be inside a folder the user shared in the app. Include id and revision to replace an existing diagram.",
             schema: object([
                "path": path, "title": title, "id": id, "revision": revision
             ], required: ["path"]), readOnly: false, replaces: true),
        tool("export_diagram", "Write a saved diagram to a local .excalidraw file, for example inside a repository. The path must be inside a folder the user shared in the app.",
             schema: object([
                "id": id, "path": path, "overwrite": ["type": "boolean", "default": false]
             ], required: ["id", "path"]), readOnly: false, replaces: true)
    ]

    private static var c4ID: Value { ["type": "string", "pattern": "^[A-Za-z0-9_-]{1,64}$"] }
    private static var dryRun: Value { ["type": "boolean", "default": false, "description": "Validate and lay out without saving; returns views or node frames and warnings."] }
    private static var argumentsPath: Value { ["type": "string", "minLength": 1, "description": "Optional: absolute path to a .json file in a shared folder holding these arguments; inline arguments override it. Not needed: pass arguments inline, and for a C4 model add parts with update_c4_model."] }
    private static var arrowhead: Value { ["type": "string", "enum": .array(DiagramBuilder.arrowheads.map(Value.string))] }
    private static var c4Properties: Value {
        ["type": "object", "maxProperties": .int(C4Model.Limits.properties),
         "additionalProperties": ["type": "string", "maxLength": .int(C4Model.Limits.propertyValue)],
         "description": "Further facts as text, such as port, protocol, auth, data owned, scaling or frequency."]
    }
    private static func text(_ limit: Int, nullable: Bool = false) -> Value {
        ["type": nullable ? ["string", "null"] : "string", "minLength": 1, "maxLength": .int(limit)]
    }
    private static func c4Element(required: [String], nullable: Bool = false) -> Value {
        object([
            "id": c4ID, "kind": ["enum": ["person", "system", "container", "component", "code"]],
            "parent": nullable ? ["type": ["string", "null"], "pattern": "^[A-Za-z0-9_-]{1,64}$"] : c4ID,
            "name": text(C4Model.Limits.name), "description": text(C4Model.Limits.description),
            "technology": text(C4Model.Limits.technology, nullable: nullable),
            "external": ["type": nullable ? ["boolean", "null"] : "boolean", "description": "Owned by someone else; grey in every view."],
            "shape": ["enum": nullable ? ["box", "person", "database", .null] : ["box", "person", "database"]],
            "tags": ["type": nullable ? ["array", "null"] : "array", "maxItems": .int(C4Model.Limits.tags), "items": text(C4Model.Limits.tag)],
            "members": ["type": nullable ? ["array", "null"] : "array", "maxItems": .int(C4Model.Limits.members), "items": text(C4Model.Limits.member),
                        "description": "Code level: UML attributes and methods."],
            "owner": text(C4Model.Limits.owner, nullable: nullable),
            "url": ["type": nullable ? ["string", "null"] : "string", "maxLength": .int(C4Model.Limits.url), "pattern": "^https?://"],
            "group": ["type": nullable ? ["string", "null"] : "string", "minLength": 1, "maxLength": .int(C4Model.Limits.group),
                      "description": "Siblings with the same group are drawn in one named, dashed boundary and exported as a Structurizr group."],
            "properties": c4Properties
        ], required: required)
    }
    private static func c4Relationship(required: [String], nullable: Bool = false) -> Value {
        object([
            "from": c4ID, "to": c4ID, "label": text(C4Model.Limits.label),
            "technology": text(C4Model.Limits.technology, nullable: nullable),
            "interaction": ["enum": nullable ? ["sync", "async", .null] : ["sync", "async"]],
            "uml": ["enum": nullable ? ["uses", "depends", "implements", "extends", "composes", "aggregates", .null] : ["uses", "depends", "implements", "extends", "composes", "aggregates"]],
            "properties": c4Properties
        ], required: required)
    }
    /// Model fields shared by create_c4_model and update_c4_model.
    private static var c4ModelProperties: [String: Value] {
        [
            "landscape": ["type": "boolean", "description": "Always add a system landscape frame."],
            "contextDepth": ["type": "integer", "enum": [1, 2], "default": 2,
                             "description": "2 also shows, dashed, what a neighbour without its own context view relates to (such as agent CLIs → model APIs); 1 shows direct neighbours only."],
            "dynamicViews": ["type": "array", "maxItems": 20, "items": object([
                "id": c4ID, "title": text(80), "scope": c4ID,
                "steps": ["type": "array", "minItems": 1, "maxItems": .int(C4Model.Limits.viewRelationships), "items": object([
                    "from": c4ID, "to": c4ID, "label": text(C4Model.Limits.label), "technology": text(C4Model.Limits.technology)
                ], required: ["from", "to", "label"])]
            ], required: ["id", "title", "steps"])],
            "deployments": ["type": "array", "maxItems": 10, "items": object([
                "id": c4ID, "title": text(80),
                "nodes": ["type": "array", "minItems": 1, "maxItems": .int(C4Model.Limits.viewElements), "items": object([
                    "id": c4ID, "name": text(C4Model.Limits.name), "parent": c4ID,
                    "technology": text(C4Model.Limits.technology), "description": text(C4Model.Limits.description),
                    "instances": ["type": "array", "items": c4ID, "description": "Element IDs running here. Leave empty for an infrastructure node."],
                    "count": ["type": "integer", "minimum": 1, "maximum": .int(C4Model.Limits.instanceCount), "description": "Identical nodes, such as 3 replicas."],
                    "properties": c4Properties
                ], required: ["id", "name"])],
                "relationships": ["type": "array", "maxItems": .int(C4Model.Limits.viewRelationships), "items": c4Relationship(required: ["from", "to", "label"]),
                                  "description": "Extra relationships whose ends are infrastructure nodes or deployed element IDs. A node that holds instances or nodes is a boundary and cannot be an end."]
            ], required: ["id", "title", "nodes"])],
            "summary": ["type": "string", "maxLength": .int(C4Model.Limits.summary), "description": "What the system in scope is for and its main responsibilities."],
            "assumptions": ["type": "array", "maxItems": .int(C4Model.Limits.assumptions), "items": text(C4Model.Limits.assumption)],
            "decisions": ["type": "array", "maxItems": .int(C4Model.Limits.decisions), "description": "Architecture decision records.", "items": object([
                "id": ["type": "string", "minLength": 1, "maxLength": 64], "title": text(200),
                "status": ["enum": ["proposed", "accepted", "superseded", "deprecated"]], "date": text(40),
                "context": text(C4Model.Limits.decisionText), "decision": text(C4Model.Limits.decisionText),
                "consequences": text(C4Model.Limits.decisionText)
            ], required: ["id", "title", "decision"])],
            "risks": ["type": "array", "maxItems": .int(C4Model.Limits.risks), "description": "Gaps, risks and recommendations.", "items": object([
                "title": text(200), "description": text(C4Model.Limits.decisionText),
                "severity": ["enum": ["low", "medium", "high"]], "recommendation": text(C4Model.Limits.decisionText)
            ], required: ["title", "description"])],
            "notes": ["type": "array", "maxItems": .int(C4Model.Limits.notes), "description": "Free sections, such as cross-cutting concerns or a traceability table, in Markdown.", "items": object([
                "title": text(200), "body": text(C4Model.Limits.noteBody)
            ], required: ["title", "body"])]
        ]
    }
    private static var id: Value { ["type": "string", "format": "uuid"] }
    private static var title: Value { ["type": "string", "minLength": 1, "maxLength": 100] }
    private static var revision: Value { ["type": "string", "pattern": "^[a-f0-9]{64}$"] }
    private static var path: Value { ["type": "string", "minLength": 1, "description": "Absolute path to a .excalidraw file; ~ is expanded."] }

    private static func object(_ properties: [String: Value], required: [String] = []) -> Value {
        ["type": "object", "properties": .object(properties), "required": .array(required.map(Value.string)),
         "additionalProperties": false]
    }

    private static func tool(_ name: String, _ description: String, schema: Value,
                             readOnly: Bool, replaces: Bool = false) -> Tool {
        Tool(name: name, description: description, inputSchema: schema, annotations: .init(
            readOnlyHint: readOnly, destructiveHint: replaces, idempotentHint: readOnly, openWorldHint: false))
    }

    func call(_ request: CallTool.Parameters) async -> CallTool.Result {
        var arguments = request.arguments ?? [:]
        let library = DiagramLibrary(workspace)
        do {
            let settings = try port.map { ServerSettings(port: $0) } ?? workspace.settings()
            try settings.validate()
            var result: [String: Any]
            switch request.name {
            case "get_server_status":
                result = await status(settings)
            case "list_diagrams":
                let list = try library.list(offset: integer("offset", from: arguments, default: 0),
                                            limit: integer("limit", from: arguments, default: 50))
                result = ["diagrams": list.items.map { $0.json(settings: settings) },
                          "nextOffset": list.nextOffset as Any? ?? NSNull()]
            case "get_diagram":
                let id = try identifier(arguments["id"])
                let includeFiles = try boolean("includeFiles", from: arguments)
                let record = try library.load(id)
                var payload = try record.json(settings: settings)
                if !includeFiles, var scene = payload["scene"] as? [String: Any],
                   let files = scene["files"] as? [String: Any], !files.isEmpty {
                    payload["omittedFileCount"] = files.count
                    scene.removeValue(forKey: "files")
                    payload["scene"] = scene
                }
                result = payload
            case "render_diagram":
                let record = try library.load(try identifier(arguments["id"]))
                let rendering = try SceneRenderer.render(record.scene, region: try region(arguments["region"]),
                    frameID: try arguments["frameId"].map {
                        guard let id = $0.stringValue, !id.isEmpty else { throw LocalError("Provide frameId as text.") }
                        return id
                    }, maxDimension: integer("maxSize", from: arguments, default: SceneRenderer.defaultDimension))
                var details = rendering.json()
                details["id"] = record.summary.id.uuidString.lowercased()
                details["revision"] = record.summary.revision
                details["warnings"] = SceneLint.warnings(in: record.scene)
                let bytes = try JSONSerialization.data(withJSONObject: details, options: [.sortedKeys, .withoutEscapingSlashes])
                return .init(content: [.image(data: rendering.png.base64EncodedString(), mimeType: "image/png",
                                              annotations: nil, _meta: nil),
                                       .text(text: String(decoding: bytes, as: UTF8.self), annotations: nil, _meta: nil)],
                             isError: false)
            case "create_diagram":
                arguments = try withFileArguments(arguments)
                let builder = try JSONDecoder().decode(DiagramBuilder.self, from: JSONEncoder().encode(arguments))
                if try boolean("dryRun", from: arguments) {
                    result = try builder.dryRun()
                    break
                }
                let saved = try library.save(title: builder.title, scene: builder.scene())
                result = saved.json(settings: settings)
            case "create_c4_model":
                arguments = try withFileArguments(arguments)
                var source = arguments
                for key in ["id", "revision", "dryRun", "path"] { source.removeValue(forKey: key) }
                guard let sourceObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any] else {
                    throw LocalError("Provide the model's fields as an object.")
                }
                result = try buildC4(sourceObject, library: library, settings: settings, id: arguments["id"].map { try identifier($0) },
                                     revision: revision(arguments["revision"]), dryRun: boolean("dryRun", from: arguments))
            case "update_c4_model":
                let id = try identifier(arguments["id"])
                let record = try library.load(id)
                let stored = try C4Model.stored(in: record.scene)
                func object(_ key: String) throws -> [String: Any]? {
                    guard let value = arguments[key] else { return nil }
                    guard let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] else {
                        throw LocalError("\(key) must be an object.")
                    }
                    return object
                }
                let (patched, report) = try C4Patch.apply(set: object("set"), upsert: object("upsert"), remove: object("remove"), to: stored.source)
                let current = try revision(arguments["revision"]) ?? record.summary.revision
                guard current == record.summary.revision else {
                    throw LocalError("The diagram changed after revision \(current); its current revision is \(record.summary.revision). Read it again with get_c4_model and resend the update.")
                }
                result = try buildC4(patched, library: library, settings: settings, id: id, revision: current,
                                     dryRun: boolean("dryRun", from: arguments))
                result["changed"] = report.changed
                result["removed"] = report.removed
            case "get_c4_model":
                let record = try library.load(try identifier(arguments["id"]))
                let stored = try C4Model.stored(in: record.scene)
                let format = try arguments["format"].map { value -> C4Model.ExportFormat in
                    guard let text = value.stringValue, let format = C4Model.ExportFormat(rawValue: text) else {
                        throw LocalError("format must be " + C4Model.ExportFormat.allCases.map(\.rawValue).joined(separator: ", ") + ".")
                    }
                    return format
                } ?? .json
                let text = try stored.model.text(format, source: stored.source)
                result = ["id": record.summary.id.uuidString.lowercased(), "revision": record.summary.revision, "format": format.rawValue,
                          "note": "This is the model stored in the diagram, as last set by create_c4_model or update_c4_model; layout edits made by hand in the editor are not part of it."]
                if let raw = arguments["path"] {
                    let file = try fileURL(raw, extensions: ["json", "dsl", "puml", "md", "mmd", "txt"])
                    try FolderAccess(workspace: workspace).writeFile(Data(text.utf8), to: file, overwrite: try boolean("overwrite", from: arguments))
                    result["path"] = file.path
                    result["bytes"] = text.utf8.count
                } else if format == .json {
                    result["model"] = stored.source
                } else if format == .plantuml {
                    result["views"] = try stored.model.plantuml().map { ["frameId": $0.frameID, "name": $0.name, "text": $0.text] }
                } else {
                    result["text"] = text
                }
            case "describe_diagram":
                let scene: Data
                if let raw = arguments["path"] {
                    guard arguments["id"] == nil else { throw LocalError("Give either id or path, not both.") }
                    scene = try FolderAccess(workspace: workspace).readFile(try fileURL(raw))
                } else if arguments["id"] != nil {
                    scene = try library.load(try identifier(arguments["id"])).scene
                } else {
                    throw LocalError("Give a diagram id from list_diagrams or the path of a .excalidraw file.")
                }
                let frame = try arguments["frameId"].map { value -> String in
                    guard let text = value.stringValue, !text.isEmpty else { throw LocalError("Provide frameId as text.") }
                    return text
                }
                result = try SceneDescriber.describe(scene, frameID: frame)
                result["warnings"] = SceneLint.warnings(in: scene)
            case "save_scene":
                guard let title = arguments["title"]?.stringValue, let scene = arguments["scene"]?.objectValue else {
                    throw LocalError("Provide a title and a version 2 Excalidraw scene.")
                }
                let id = try arguments["id"].map { try identifier($0) }
                let saved = try library.save(title: title, scene: JSONEncoder().encode(scene), id: id,
                                             revision: revision(arguments["revision"]))
                result = saved.json(settings: settings)
            case "delete_diagram":
                let id = try identifier(arguments["id"])
                guard let current = try revision(arguments["revision"]) else {
                    throw LocalError("Provide the diagram's current revision from list_diagrams or get_diagram.")
                }
                try library.delete(id, revision: current)
                result = ["deleted": id.uuidString.lowercased()]
            case "import_file":
                let file = try fileURL(arguments["path"])
                let title = try arguments["title"].map { value in
                    guard let text = value.stringValue else { throw LocalError("Provide the title as text.") }
                    return text
                }
                let id = try arguments["id"].map { try identifier($0) }, current = try revision(arguments["revision"])
                let bytes = try FolderAccess(workspace: workspace).readScene(file)
                let saved = try library.importScene(bytes, file: file, title: title, id: id, revision: current)
                result = saved.json(settings: settings)
            case "export_diagram":
                let id = try identifier(arguments["id"])
                let file = try fileURL(arguments["path"]), overwrite = try boolean("overwrite", from: arguments)
                let bytes = try DiagramLibrary.fileBytes(library.load(id).scene)
                try FolderAccess(workspace: workspace).writeScene(bytes, to: file, overwrite: overwrite)
                result = ["id": id.uuidString.lowercased(), "path": file.path]
            default:
                throw LocalError("Unknown Excalidraw tool.")
            }
            if ["create_diagram", "create_c4_model", "update_c4_model", "save_scene", "import_file"].contains(request.name), result["dryRun"] == nil,
               let id = (result["id"] as? String).flatMap(UUID.init(uuidString:)) {
                let warnings = SceneLint.warnings(in: try library.load(id).scene)
                if !warnings.isEmpty { result["warnings"] = warnings }
            }
            let bytes = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
            return response(String(decoding: bytes, as: UTF8.self))
        } catch let error as DecodingError {
            return response("Invalid tool inputs: " + Self.describe(error), failed: true)
        } catch {
            return response(error.localizedDescription, failed: true)
        }
    }

    /// Decodes, draws and (unless dryRun) saves a C4 model, returning its views and warnings.
    private func buildC4(_ source: [String: Any], library: DiagramLibrary, settings: ServerSettings, id: UUID?, revision: String?,
                         dryRun: Bool) throws -> [String: Any] {
        let model: C4Model
        do {
            model = try JSONDecoder().decode(C4Model.self, from: JSONSerialization.data(withJSONObject: source))
        } catch let error as DecodingError {
            throw LocalError("Invalid C4 model: " + Self.describe(error))
        }
        func views(_ built: [C4Model.View], _ url: URL, links: Bool) -> [[String: String]] {
            built.map { view in
                var item = ["level": view.level, "scope": view.scope, "name": view.name, "frameId": view.frameID]
                if links { item["editorURL"] = url.appending(queryItems: [.init(name: "element", value: view.frameID)]).absoluteString }
                return item
            }
        }
        if dryRun {
            let url = settings.diagramURL(UUID())
            let built = try model.build(editorURL: url, source: source)
            return ["dryRun": true, "views": views(built.views, url, links: false), "warnings": SceneLint.warnings(in: built.scene),
                    "indexFrameId": C4Model.indexFrameID]
        }
        var listed: [[String: String]] = []
        var index = ""
        let saved = try library.save(title: model.title, id: id, revision: revision) { id in
            let url = settings.diagramURL(id)
            let built = try model.build(editorURL: url, source: source)
            listed = views(built.views, url, links: true)
            index = url.appending(queryItems: [.init(name: "element", value: C4Model.indexFrameID)]).absoluteString
            return built.scene
        }
        var result = saved.json(settings: settings)
        result["views"] = listed
        result["editorURL"] = listed.first?["editorURL"]
        result["indexFrameId"] = C4Model.indexFrameID
        result["indexURL"] = index
        return result
    }

    private func response(_ message: String, failed: Bool = false) -> CallTool.Result {
        .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: failed)
    }

    private func identifier(_ value: Value?) throws -> UUID {
        guard let string = value?.stringValue, let id = UUID(uuidString: string) else {
            throw LocalError("Provide a diagram ID from list_diagrams.")
        }
        return id
    }

    /// An optional scene rectangle `{x, y, width, height}` with a positive size.
    private func region(_ value: Value?) throws -> CGRect? {
        guard let value else { return nil }
        guard let object = value.objectValue,
              let x = object["x"].flatMap(Self.double), let y = object["y"].flatMap(Self.double),
              let width = object["width"].flatMap(Self.double), let height = object["height"].flatMap(Self.double),
              width > 0, height > 0 else {
            throw LocalError("Give region as numbers x, y, width, and height, with a positive width and height.")
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func double(_ value: Value) -> Double? { value.doubleValue ?? value.intValue.map(Double.init) }

    private func revision(_ value: Value?) throws -> String? {
        try value.map { value in
            guard let text = value.stringValue else { throw LocalError("Provide the current revision as text.") }
            return text
        }
    }

    /// Arguments read from the .json file named by `path`, overridden by any inline arguments.
    private func withFileArguments(_ arguments: [String: Value]) throws -> [String: Value] {
        guard let raw = arguments["path"] else { return arguments }
        let file = try fileURL(raw, extensions: ["json"])
        let data = try FolderAccess(workspace: workspace).readFile(file)
        guard let stored = try? JSONDecoder().decode([String: Value].self, from: data) else {
            throw LocalError("\(file.path) must hold one JSON object with the tool's arguments.")
        }
        var merged = stored
        for (key, value) in arguments where key != "path" { merged[key] = value }
        return merged
    }

    /// An absolute path to a .excalidraw (or, for reading, .json) file, with `~` expanded.
    private func fileURL(_ value: Value?, extensions: [String] = ["excalidraw", "json"]) throws -> URL {
        guard let raw = value?.stringValue, !raw.isEmpty else { throw LocalError("Provide a file path.") }
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw LocalError("Use an absolute file path; \(raw) is relative.") }
        let file = URL(fileURLWithPath: expanded).standardizedFileURL
        guard extensions.contains(file.pathExtension.lowercased()) else {
            throw LocalError("Use a path ending in ." + extensions.joined(separator: " or ."))
        }
        return file
    }

    /// A readable account of a decoding failure, such as "nodes[3].label is required."
    static func describe(_ error: DecodingError) -> String {
        func path(_ keys: [any CodingKey]) -> String {
            keys.map { $0.intValue.map { "[\($0)]" } ?? "." + $0.stringValue }.joined()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
        switch error {
        case .keyNotFound(let key, let context): return path(context.codingPath + [key]) + " is required."
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            let location = path(context.codingPath)
            return (location.isEmpty ? "" : location + ": ") + context.debugDescription
        @unknown default: return String(describing: error)
        }
    }

    private func integer(_ key: String, from arguments: [String: Value], default fallback: Int) throws -> Int {
        guard let value = arguments[key] else { return fallback }
        guard let integer = value.intValue else { throw LocalError("Provide an integer for \(key).") }
        return integer
    }

    private func boolean(_ key: String, from arguments: [String: Value]) throws -> Bool {
        guard let value = arguments[key] else { return false }
        guard let boolean = value.boolValue else { throw LocalError("Provide a boolean for \(key).") }
        return boolean
    }

    private func status(_ settings: ServerSettings) async -> [String: Any] {
        var result: [String: Any] = ["running": false, "editorURL": settings.editorURL.absoluteString]
        if let editorVersion {
            result["running"] = true
            result["editorVersion"] = editorVersion
            return result
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let url = settings.editorURL.appending(path: "healthz")
        if let (data, response) = try? await session.data(from: url),
           let status = response as? HTTPURLResponse, status.statusCode == 200,
           status.url == url,
           let health = (try? JSONSerialization.jsonObject(with: data)) as? [String: String],
           health["service"] == "excalidraw-local", health["status"] == "ok",
           let version = health["version"] {
            result["running"] = true
            result["editorVersion"] = version
        }
        return result
    }
}

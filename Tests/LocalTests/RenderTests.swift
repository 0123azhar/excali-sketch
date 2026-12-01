import CoreGraphics
import Foundation
import ImageIO
@testable import LocalCore
@testable import LocalMCP
import MCP
import Testing

private func scene(_ elements: [[String: Any]], background: String? = nil) throws -> Data {
    var root: [String: Any] = ["type": "excalidraw", "version": 2, "elements": elements]
    if let background { root["appState"] = ["viewBackgroundColor": background] }
    return try JSONSerialization.data(withJSONObject: root)
}

private func box(_ id: String, x: Double, y: Double, w: Double = 100, h: Double = 100, fill: String = "transparent",
                 bound: [String] = []) -> [String: Any] {
    ["id": id, "type": "rectangle", "x": x, "y": y, "width": w, "height": h, "strokeColor": "#1e1e1e",
     "backgroundColor": fill, "strokeWidth": 2, "boundElements": bound.map { ["type": "arrow", "id": $0] }]
}

private func arrow(_ id: String, from: (Double, Double), to: (Double, Double), start: String?, end: String?) -> [String: Any] {
    var element: [String: Any] = ["id": id, "type": "arrow", "x": from.0, "y": from.1, "strokeColor": "#1e1e1e",
                                  "points": [[0, 0], [to.0 - from.0, to.1 - from.1]], "endArrowhead": "arrow"]
    if let start { element["startBinding"] = ["elementId": start, "focus": 0, "gap": 4] }
    if let end { element["endBinding"] = ["elementId": end, "focus": 0, "gap": 4] }
    return element
}

/// The RGBA bytes of one pixel of a PNG.
private func pixel(_ png: Data, x: Int, y: Int) throws -> [UInt8] {
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return bytes
}

struct SceneRendererTests {
    @Test func drawsFilledShapesAtTheirScenePositions() throws {
        let data = try scene([box("red", x: 0, y: 0, fill: "#ff0000"), box("blue", x: 300, y: 0, fill: "#0000ff")])
        let rendering = try SceneRenderer.render(data)
        // Bounds are the elements plus padding; small scenes draw at 2 pixels per unit.
        #expect(rendering.sceneBounds == CGRect(x: 0, y: 0, width: 400, height: 100))
        #expect(rendering.bounds == CGRect(x: -20, y: -20, width: 440, height: 140))
        #expect(rendering.scale == 2 && rendering.pixelWidth == 880 && rendering.pixelHeight == 280)
        #expect(rendering.drawnElements == 2)
        let red = try pixel(rendering.png, x: 140, y: 140), blue = try pixel(rendering.png, x: 740, y: 140)
        #expect(red[0] > 240 && red[1] < 20 && red[2] < 20)
        #expect(blue[2] > 240 && blue[0] < 20)
        let gap = try pixel(rendering.png, x: 440, y: 140)
        #expect(gap == [255, 255, 255, 255])
    }

    @Test func regionZoomsAndLimitsTheImageSize() throws {
        let data = try scene([box("red", x: 0, y: 0, fill: "#ff0000"), box("far", x: 5000, y: 3000)], background: "#000000")
        let zoomed = try SceneRenderer.render(data, region: CGRect(x: 0, y: 0, width: 100, height: 50), maxDimension: 100)
        #expect(zoomed.pixelWidth == 100 && zoomed.pixelHeight == 50 && zoomed.drawnElements == 1)
        #expect(try pixel(zoomed.png, x: 50, y: 25)[0] > 240)
        let whole = try SceneRenderer.render(data, maxDimension: 500)
        #expect(max(whole.pixelWidth, whole.pixelHeight) == 500)
        #expect(throws: DiagramError.self) { try SceneRenderer.render(data, maxDimension: 10_000) }
        #expect(throws: DiagramError.self) { try SceneRenderer.render(data, region: CGRect(x: 0, y: 0, width: 0, height: 5)) }
    }

    @Test func rendersEveryElementKindWithoutFailing() throws {
        let data = try scene([
            ["id": "e", "type": "ellipse", "x": 0, "y": 0, "width": 80, "height": 40, "angle": 0.5, "strokeStyle": "dotted"],
            ["id": "d", "type": "diamond", "x": 100, "y": 0, "width": 80, "height": 40, "strokeStyle": "dashed"],
            ["id": "t", "type": "text", "x": 0, "y": 60, "width": 80, "height": 25, "text": "Hi\nthere", "fontSize": 20,
             "textAlign": "center", "fontFamily": 3],
            ["id": "l", "type": "line", "x": 0, "y": 100, "points": [[0, 0], [50, 0], [50, 50], [0, 0]], "backgroundColor": "#abc"],
            ["id": "f", "type": "freedraw", "x": 200, "y": 0, "points": [[0, 0], [5, 5], [10, 0]]],
            ["id": "i", "type": "image", "x": 200, "y": 100, "width": 50, "height": 50],
            ["id": "fr", "type": "frame", "x": -10, "y": -10, "width": 300, "height": 200, "name": "Group"],
            ["id": "gone", "type": "rectangle", "x": 9000, "y": 9000, "width": 10, "height": 10, "isDeleted": true],
            ["id": "a", "type": "arrow", "x": 0, "y": 0, "points": [[0, 0]], "startArrowhead": "dot", "endArrowhead": "triangle"]
        ])
        let rendering = try SceneRenderer.render(data)
        #expect(rendering.drawnElements == 8)
        #expect(rendering.sceneBounds.maxX < 1000)       // the deleted element is ignored
    }
}

struct SceneLintTests {
    @Test func cleanBuilderOutputHasNoWarnings() throws {
        let json = #"{"title":"T","nodes":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"edges":[{"from":"a","to":"b","label":"go"}]}"#
        let builder = try JSONDecoder().decode(DiagramBuilder.self, from: Data(json.utf8))
        #expect(SceneLint.warnings(in: try builder.scene()) == [])
    }

    @Test func reportsDuplicatesDanglingReferencesAndDetachedArrows() throws {
        let warnings = SceneLint.warnings(in: try scene([
            box("a", x: 0, y: 0, bound: ["ghost"]),
            box("b", x: 300, y: 0, bound: ["moved"]),
            box("c", x: 600, y: 0, bound: ["twin"]),
            box("c", x: 900, y: 0),
            arrow("ok", from: (104, 50), to: (296, 50), start: "a", end: "b"),
            arrow("moved", from: (104, 50), to: (296, 400), start: "a", end: "b"),
            arrow("twin", from: (404, 50), to: (896, 50), start: "b", end: "c"),
            arrow("lost", from: (0, 0), to: (10, 10), start: "nowhere", end: nil),
            ["id": "label", "type": "text", "x": 0, "y": 0, "text": "x", "containerId": "missing"]
        ]))
        #expect(warnings == [
            "ID \"c\" is used by more than one element.",
            "Rectangle \"a\" lists bound element \"ghost\", which does not exist.",
            "Arrow \"moved\" ends 300 units from its bound element \"b\"; move the arrow end to the element's edge.",
            "Arrow \"twin\" is bound to \"c\", an ID more than one element uses; give each element its own ID.",
            "Arrow \"lost\" is bound to \"nowhere\", which does not exist.",
            "Text \"label\" belongs to container \"missing\", which does not exist."
        ])
        let overflowing = SceneLint.warnings([
            box("small", x: 0, y: 0, bound: ["small_t"]),
            ["id": "small_t", "type": "text", "x": 5, "y": 5, "fontSize": 16, "containerId": "small",
             "text": "A label far too long for a hundred-unit box\nsecond line\nthird line\nfourth line\nfifth line"],
            box("roomy", x: 300, y: 0, bound: ["roomy_t"]),
            ["id": "roomy_t", "type": "text", "x": 305, "y": 5, "fontSize": 16, "containerId": "roomy", "text": "Fits"]
        ])
        #expect(overflowing.count == 1)
        #expect(overflowing.first?.hasPrefix("Text \"small_t\" needs at least ") == true)
        #expect(overflowing.first?.hasSuffix("but its container \"small\" is 100×100; enlarge the container or shorten the label.") == true)
        let many = (0..<30).map { box("x\($0)", x: Double($0) * 200, y: 0, bound: ["none\($0)"]) }
        let capped = SceneLint.warnings(many)
        #expect(capped.count == SceneLint.defaultLimit + 1 && capped.last == "… and 10 more.")
    }
}

struct RenderToolTests {
    @Test func renderDiagramReturnsAPNGAndWarnings() async throws {
        let workspace = temporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let tools = DiagramTools(workspace: workspace, port: 3077, editorVersion: "test")
        #expect(DiagramTools.definitions(fileAccess: false).contains { $0.name == "render_diagram" })

        let broken = try JSONSerialization.jsonObject(with: try scene([
            box("a", x: 0, y: 0), box("b", x: 300, y: 0), arrow("moved", from: (104, 50), to: (296, 400), start: "a", end: "b")
        ])) as! [String: Any]
        let saved = await tools.call(.init(name: "save_scene", arguments: [
            "title": "Broken", "scene": try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: broken))
        ]))
        guard case .text(let text, _, _) = saved.content.first else { Issue.record("no text"); return }
        let summary = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect((summary["warnings"] as? [String])?.first?.hasPrefix("Arrow \"moved\" ends") == true)
        let id = try #require(summary["id"] as? String)

        let result = await tools.call(.init(name: "render_diagram", arguments: [
            "id": .string(id), "region": ["x": 0, "y": 0, "width": 200, "height": 100], "maxSize": 400
        ]))
        #expect(result.isError != true)
        guard case .image(let data, let mime, _, _) = result.content.first,
              case .text(let details, _, _) = result.content.last else { Issue.record("expected image and text"); return }
        #expect(mime == "image/png")
        let png = try #require(Data(base64Encoded: data))
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(details.contains("\"pixelWidth\":400") && details.contains("\"pixelHeight\":200"))
        #expect(details.contains("Arrow \\\"moved\\\" ends"))

        let bad = await tools.call(.init(name: "render_diagram", arguments: ["id": .string(id), "region": ["x": 0]]))
        #expect(bad.isError == true)

        let created = await tools.call(.init(name: "create_diagram", arguments: ["title": "Clean", "nodes": [["id": "a", "label": "A"]]]))
        guard case .text(let clean, _, _) = created.content.first else { Issue.record("no text"); return }
        #expect(!clean.contains("warnings"))
    }
}

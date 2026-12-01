import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A PNG of a scene and the scene coordinates it shows.
public struct SceneRendering: Sendable {
    public let png: Data
    /// The scene rectangle the image shows.
    public let bounds: CGRect
    /// The rectangle that holds every visible element.
    public let sceneBounds: CGRect
    /// Image pixels per scene unit.
    public let scale: Double
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let drawnElements: Int

    public func json() -> [String: Any] {
        func rect(_ r: CGRect) -> [String: Any] {
            ["x": r.minX.rounded(), "y": r.minY.rounded(), "width": r.width.rounded(), "height": r.height.rounded()]
        }
        return ["region": rect(bounds), "sceneBounds": rect(sceneBounds), "scale": (scale * 1000).rounded() / 1000,
                "pixelWidth": pixelWidth, "pixelHeight": pixelHeight, "drawnElements": drawnElements]
    }
}

/// Draws a version 2 Excalidraw scene with Core Graphics: shapes, arrows, lines, and text at their saved positions,
/// without the hand-drawn style. It needs no browser, network, or file access, so it runs inside the App Sandbox.
public enum SceneRenderer {
    public static let maximumDimension = 4096
    public static let defaultDimension = 2000
    static let padding: CGFloat = 20

    public static func render(_ scene: Data, region: CGRect? = nil, frameID: String? = nil,
                              maxDimension: Int = defaultDimension) throws -> SceneRendering {
        guard (64...maximumDimension).contains(maxDimension) else {
            throw DiagramError.invalid("Use a maximum image size from 64 through \(maximumDimension) pixels.")
        }
        guard let root = (try? JSONSerialization.jsonObject(with: scene)) as? [String: Any],
              let all = root["elements"] as? [[String: Any]] else {
            throw DiagramError.invalid("The diagram has no elements array.")
        }
        let elements = all.filter { ($0["isDeleted"] as? Bool) != true }
        let byID = Dictionary(elements.compactMap { e in (e["id"] as? String).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
        var region = region
        if let frameID {
            guard region == nil else { throw DiagramError.invalid("Choose either frameId or region.") }
            guard let frame = byID[frameID], frame["type"] as? String == "frame",
                  let bounds = bounds(of: frame), !bounds.isEmpty else { throw DiagramError.invalid("Unknown or empty frame: \(frameID).") }
            region = bounds.insetBy(dx: -padding, dy: -padding * 2)
        }
        let sceneBounds = elements.compactMap(bounds(of:)).reduce(CGRect.null) { $0.union($1) }
        let visible = sceneBounds.isNull ? CGRect(x: 0, y: 0, width: 200, height: 100) : sceneBounds
        if let region, !(region.width >= 1 && region.height >= 1) {
            throw DiagramError.invalid("Give the region a width and height of at least 1.")
        }
        let view = region ?? visible.insetBy(dx: -padding, dy: -padding)
        let scale = min(2, Double(maxDimension) / Double(max(view.width, view.height)))
        let width = max(1, Int((view.width * scale).rounded(.up))), height = max(1, Int((view.height * scale).rounded(.up)))

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw DiagramError.invalid("The image could not be allocated.")
        }
        let appState = root["appState"] as? [String: Any]
        let background = color(appState?["viewBackgroundColor"]) ?? CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Scene coordinates grow downward; flip once so every element can be drawn in them.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -view.minX, y: -view.minY)
        context.setLineJoin(.round)
        context.setLineCap(.round)

        var drawn = 0
        for element in elements {
            guard let frame = bounds(of: element), frame.intersects(view.insetBy(dx: -50, dy: -50)) else { continue }
            context.saveGState()
            draw(element, in: context, byID: byID, background: background)
            context.restoreGState()
            drawn += 1
        }
        guard let image = context.makeImage() else { throw DiagramError.invalid("The image could not be drawn.") }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw DiagramError.invalid("The PNG encoder is unavailable.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw DiagramError.invalid("The PNG could not be encoded.") }
        return SceneRendering(png: data as Data, bounds: view, sceneBounds: sceneBounds.isNull ? .zero : sceneBounds,
                              scale: scale, pixelWidth: width, pixelHeight: height, drawnElements: drawn)
    }

    // MARK: Geometry

    static func number(_ value: Any?) -> CGFloat? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? CGFloat(d) : nil
    }

    static func points(of element: [String: Any]) -> [CGPoint] {
        (element["points"] as? [[Any]] ?? []).compactMap { pair in
            guard pair.count >= 2, let x = number(pair[0]), let y = number(pair[1]) else { return nil }
            return CGPoint(x: x, y: y)
        }
    }

    static func isLinear(_ element: [String: Any]) -> Bool {
        ["arrow", "line", "freedraw"].contains(element["type"] as? String ?? "")
    }

    /// The element's axis-aligned bounds in scene coordinates, including rotation.
    static func bounds(of element: [String: Any]) -> CGRect? {
        guard let x = number(element["x"]), let y = number(element["y"]) else { return nil }
        var frame: CGRect
        if isLinear(element) {
            let pts = points(of: element)
            guard !pts.isEmpty else { return CGRect(x: x, y: y, width: 0, height: 0) }
            let xs = pts.map(\.x), ys = pts.map(\.y)
            frame = CGRect(x: x + xs.min()!, y: y + ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        } else {
            frame = CGRect(x: x, y: y, width: max(0, number(element["width"]) ?? 0), height: max(0, number(element["height"]) ?? 0))
        }
        if let angle = number(element["angle"]), angle != 0, !isLinear(element) {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let turn = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: angle)
                .translatedBy(x: -center.x, y: -center.y)
            frame = frame.applying(turn)
        }
        return frame
    }

    // MARK: Drawing

    private static func draw(_ element: [String: Any], in context: CGContext, byID: [String: [String: Any]],
                             background: CGColor) {
        let type = element["type"] as? String ?? ""
        let x = number(element["x"]) ?? 0, y = number(element["y"]) ?? 0
        let width = number(element["width"]) ?? 0, height = number(element["height"]) ?? 0
        let frame = CGRect(x: x, y: y, width: width, height: height)
        context.setAlpha(min(1, max(0, (number(element["opacity"]) ?? 100) / 100)))
        if let angle = number(element["angle"]), angle != 0, !isLinear(element) {
            context.translateBy(x: frame.midX, y: frame.midY)
            context.rotate(by: angle)
            context.translateBy(x: -frame.midX, y: -frame.midY)
        }
        let stroke = color(element["strokeColor"]) ?? CGColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1)
        let fill = color(element["backgroundColor"])
        let lineWidth = max(0.5, number(element["strokeWidth"]) ?? 2)
        context.setStrokeColor(stroke)
        context.setLineWidth(lineWidth)
        dash(element["strokeStyle"] as? String, width: lineWidth, in: context)

        switch type {
        case "rectangle", "diamond", "ellipse":
            let path = CGMutablePath()
            if type == "ellipse" {
                path.addEllipse(in: frame)
            } else if type == "diamond" {
                path.addLines(between: [CGPoint(x: frame.midX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.midY),
                                        CGPoint(x: frame.midX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.midY)])
                path.closeSubpath()
            } else {
                let radius = element["roundness"] is [String: Any] ? min(32, min(width, height) / 4) : 0
                path.addRoundedRect(in: frame, cornerWidth: radius, cornerHeight: radius)
            }
            if let fill { context.addPath(path); context.setFillColor(fill); context.fillPath() }
            context.addPath(path); context.strokePath()
        case "arrow", "line", "freedraw":
            let pts = points(of: element).map { CGPoint(x: x + $0.x, y: y + $0.y) }
            guard pts.count >= 2 else { return }
            let path = CGMutablePath(); path.addLines(between: pts)
            if type == "line", let fill, pts.first == pts.last {
                context.addPath(path); context.setFillColor(fill); context.fillPath()
            }
            context.addPath(path); context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
            head(element["endArrowhead"] as? String, tip: pts[pts.count - 1], from: pts[pts.count - 2],
                 width: lineWidth, color: stroke, in: context)
            head(element["startArrowhead"] as? String, tip: pts[0], from: pts[1], width: lineWidth, color: stroke, in: context)
        case "text":
            if let container = (element["containerId"] as? String).flatMap({ byID[$0] }),
               (container["type"] as? String) == "arrow" {
                context.setFillColor(background)
                context.fill(frame.insetBy(dx: -3, dy: -1))
            }
            text(element, frame: frame, color: stroke, in: context)
        case "frame", "magicframe":
            context.setLineDash(phase: 0, lengths: [6, 4])
            context.setLineWidth(1)
            context.stroke(frame)
            let name = (element["name"] as? String) ?? "Frame"
            text(["text": name, "fontSize": 14, "fontFamily": 2], frame: frame.offsetBy(dx: 0, dy: -20), color: stroke,
                 in: context)
        case "image", "embeddable", "iframe":
            context.setLineDash(phase: 0, lengths: [])
            context.setLineWidth(1)
            context.setStrokeColor(CGColor(gray: 0.6, alpha: 1))
            context.stroke(frame)
            context.move(to: CGPoint(x: frame.minX, y: frame.minY)); context.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY))
            context.move(to: CGPoint(x: frame.maxX, y: frame.minY)); context.addLine(to: CGPoint(x: frame.minX, y: frame.maxY))
            context.strokePath()
        default:
            break
        }
    }

    private static func dash(_ style: String?, width: CGFloat, in context: CGContext) {
        switch style {
        case "dashed": context.setLineDash(phase: 0, lengths: [8 + width, 6 + width])
        case "dotted": context.setLineDash(phase: 0, lengths: [0.1, 4 + width * 2])
        default: context.setLineDash(phase: 0, lengths: [])
        }
    }

    private static func head(_ kind: String?, tip: CGPoint, from: CGPoint, width: CGFloat, color: CGColor,
                             in context: CGContext) {
        guard let kind, tip != from else { return }
        let angle = atan2(tip.y - from.y, tip.x - from.x)
        let size = max(10, width * 5)
        func point(_ offset: CGFloat, _ length: CGFloat) -> CGPoint {
            CGPoint(x: tip.x - length * cos(angle + offset), y: tip.y - length * sin(angle + offset))
        }
        context.setFillColor(color)
        switch kind {
        case "bar":
            context.move(to: point(.pi / 2, size / 2)); context.addLine(to: point(-.pi / 2, size / 2)); context.strokePath()
        case "dot", "circle", "circle_outline":
            let r = size / 3, c = point(0, r)
            let disc = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
            kind == "circle_outline" ? context.strokeEllipse(in: disc) : context.fillEllipse(in: disc)
        case "triangle", "triangle_outline", "diamond", "diamond_outline":
            context.move(to: tip); context.addLine(to: point(0.45, size)); context.addLine(to: point(-0.45, size))
            context.closePath()
            kind.hasSuffix("_outline") ? context.strokePath() : context.fillPath()
        default: // "arrow" and anything newer: an open chevron.
            context.move(to: point(0.45, size)); context.addLine(to: tip); context.addLine(to: point(-0.45, size))
            context.strokePath()
        }
    }

    private static func font(of element: [String: Any]) -> (font: CTFont, lineHeight: CGFloat) {
        let size = max(1, number(element["fontSize"]) ?? 20)
        let family = number(element["fontFamily"]) ?? 5
        let font = CTFontCreateWithName((family == 3 || family == 8 ? "Menlo" : "Helvetica") as CFString, size, nil)
        return (font, size * (number(element["lineHeight"]) ?? 1.25))
    }

    /// The size a text element's lines take when drawn: the widest line by the line count. Excalidraw's hand-drawn font
    /// is wider than the renderer's, so the width is a lower bound.
    static func textSize(_ element: [String: Any]) -> CGSize {
        guard let string = element["text"] as? String, !string.isEmpty else { return .zero }
        let (font, lineHeight) = font(of: element)
        let lines = string.components(separatedBy: "\n")
        let width = lines.map { line -> CGFloat in
            let attributed = NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil))
        }.max() ?? 0
        return CGSize(width: width, height: CGFloat(lines.count) * lineHeight)
    }

    private static func text(_ element: [String: Any], frame: CGRect, color: CGColor, in context: CGContext) {
        guard let string = element["text"] as? String, !string.isEmpty else { return }
        let (font, lineHeight) = font(of: element)
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let align = element["textAlign"] as? String ?? "left"
        context.setLineDash(phase: 0, lengths: [])
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, line) in string.components(separatedBy: "\n").enumerated() {
            let attributed = NSAttributedString(string: line, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
            ])
            let ctLine = CTLineCreateWithAttributedString(attributed)
            let advance = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            let x = align == "center" ? frame.midX - advance / 2 : align == "right" ? frame.maxX - advance : frame.minX
            let baseline = frame.minY + CGFloat(index) * lineHeight + (lineHeight - ascent - descent) / 2 + ascent
            context.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(ctLine, context)
        }
    }

    /// `#rgb`, `#rrggbb`, or `#rrggbbaa`; `transparent` and anything else is no color.
    static func color(_ value: Any?) -> CGColor? {
        guard var hex = (value as? String)?.trimmingCharacters(in: .whitespaces).lowercased(), hex.hasPrefix("#") else {
            return nil
        }
        hex.removeFirst()
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, let raw = UInt64(hex, radix: 16) else { return nil }
        let rgba = hex.count == 6 ? raw << 8 | 0xff : raw
        return CGColor(srgbRed: CGFloat(rgba >> 24 & 0xff) / 255, green: CGFloat(rgba >> 16 & 0xff) / 255,
                       blue: CGFloat(rgba >> 8 & 0xff) / 255, alpha: CGFloat(rgba & 0xff) / 255)
    }
}

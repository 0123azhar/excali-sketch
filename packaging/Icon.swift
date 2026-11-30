import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ size: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(size) / 1024
    let transform = AffineTransform(scale: scale)
    (transform as NSAffineTransform).concat()
    let base = NSBezierPath(roundedRect: NSRect(x: 95, y: 87, width: 834, height: 850),
                            xRadius: 212, yRadius: 212)
    NSColor(srgbRed: 0.15, green: 0.10, blue: 0.26, alpha: 0.48).setFill()
    NSBezierPath(roundedRect: NSRect(x: 98, y: 70, width: 828, height: 845),
                xRadius: 210, yRadius: 210).fill()
    let light = NSColor(srgbRed: 0.51, green: 0.37, blue: 0.95, alpha: 1)
    let deep = NSColor(srgbRed: 0.24, green: 0.16, blue: 0.61, alpha: 1)
    NSGradient(starting: light, ending: deep)?.draw(in: base, angle: -60)
    let white = NSColor(srgbRed: 0.98, green: 0.96, blue: 1, alpha: 1)
    white.setStroke()
    let stroke = NSBezierPath()
    stroke.lineWidth = 53
    stroke.lineCapStyle = .round
    stroke.lineJoinStyle = .round
    stroke.move(to: NSPoint(x: 284, y: 385))
    stroke.curve(to: NSPoint(x: 548, y: 700), controlPoint1: NSPoint(x: 345, y: 525),
                 controlPoint2: NSPoint(x: 444, y: 716))
    stroke.curve(to: NSPoint(x: 480, y: 425), controlPoint1: NSPoint(x: 656, y: 687),
                 controlPoint2: NSPoint(x: 517, y: 491))
    stroke.curve(to: NSPoint(x: 740, y: 540), controlPoint1: NSPoint(x: 390, y: 235),
                 controlPoint2: NSPoint(x: 619, y: 306))
    stroke.stroke()
    white.setFill()
    NSBezierPath(ovalIn: NSRect(x: 720, y: 651, width: 57, height: 57)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: output.appending(path: "icon_\(size)x\(size).png"))
    try render(size * 2).write(to: output.appending(path: "icon_\(size)x\(size)@2x.png"))
}

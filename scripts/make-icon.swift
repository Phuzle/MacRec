import AppKit
// Usage: swift scripts/make-icon.swift  → Resources/AppIcon.icns
func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // Design "F3 · Glow": dark tile, white arch-M, glowing red record dot. Coordinates in a 100-unit box, y up.
    let s = CGFloat(px), u = s / 100
    func P(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * u, y: y * u) }
    let tile = NSBezierPath(roundedRect: NSRect(x: 4 * u, y: 4 * u, width: 92 * u, height: 92 * u), xRadius: 21 * u, yRadius: 21 * u)
    NSGradient(colors: [NSColor(red: 0.184, green: 0.184, blue: 0.22, alpha: 1), NSColor(red: 0.06, green: 0.06, blue: 0.075, alpha: 1)])!.draw(in: tile, angle: -90)
    NSColor(white: 1, alpha: 0.12).setStroke(); tile.lineWidth = max(1, 0.5 * u); tile.stroke()
    NSGraphicsContext.saveGraphicsState(); tile.addClip()
    NSGradient(colors: [NSColor(red: 1, green: 0.27, blue: 0.23, alpha: 0.55), NSColor(red: 1, green: 0.27, blue: 0.23, alpha: 0)])!
        .draw(fromCenter: P(50, 38), radius: 0, toCenter: P(50, 38), radius: 30 * u, options: [])
    NSGraphicsContext.restoreGraphicsState()
    let m = NSBezierPath()
    m.move(to: P(26, 28)); m.line(to: P(26, 58))
    m.appendArc(withCenter: P(38, 58), radius: 12 * u, startAngle: 180, endAngle: 0, clockwise: true)
    m.appendArc(withCenter: P(62, 58), radius: 12 * u, startAngle: 180, endAngle: 0, clockwise: true)
    m.line(to: P(74, 28))
    m.lineWidth = 7 * u; m.lineCapStyle = .round; m.lineJoinStyle = .round
    NSColor(white: 0.96, alpha: 1).setStroke(); m.stroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: 39 * u, y: 27 * u, width: 22 * u, height: 22 * u))
    NSColor(red: 1, green: 0.27, blue: 0.23, alpha: 0.5).setStroke(); ring.lineWidth = 2 * u; ring.stroke()
    NSColor(red: 1, green: 0.27, blue: 0.23, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 43 * u, y: 31 * u, width: 14 * u, height: 14 * u)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
let dir = "build/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (n, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(dir)/icon_\(n).png"))
}

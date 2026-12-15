// Draws the Shotski app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let u = s / 1024
    // macOS icon grid: 824pt body centered on a 1024 canvas.
    let body = NSRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185 * u, yRadius: 185 * u)
    // Flat on purpose: no gradient, glow or shadow. The lime and orange are the site's (site/public/index.html).
    let ink = NSColor(srgbRed: 0x0B / 255, green: 0x0B / 255, blue: 0x0B / 255, alpha: 1)
    let lime = NSColor(srgbRed: 0xD4 / 255, green: 1, blue: 0, alpha: 1)
    let orange = NSColor(srgbRed: 1, green: 0x4F / 255, blue: 0, alpha: 1)
    ink.setFill(); shape.fill()

    // Viewfinder corners.
    let inset = 255 * u, len = 160 * u, w = 68 * u
    let r = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    lime.setStroke()
    for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0), (r.minX, r.maxY, 1.0, -1.0), (r.maxX, r.maxY, -1.0, -1.0)] {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: x, y: y + dy * len)); p.line(to: NSPoint(x: x, y: y)); p.line(to: NSPoint(x: x + dx * len, y: y))
        p.lineWidth = w; p.lineCapStyle = .square; p.lineJoinStyle = .miter; p.stroke()
    }
    // Record dot.
    let d = 190 * u
    orange.setFill()
    NSBezierPath(ovalIn: NSRect(x: s / 2 - d / 2, y: s / 2 - d / 2, width: d, height: d)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try! draw(1024).write(to: root.appendingPathComponent("Resources/AppIcon.png"))
let out = root.appendingPathComponent("Resources/AppIcon.icns")
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
print("wrote \(out.path)")

#if !SHOTSKI_APP      // test code; build.sh leaves it out of Shotski.app
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// `Shotski --demo out.gif` runs the real editor on a made-up screenshot and films it. (The README's clip comes from site/media/make.sh.)
/// Nothing from your screen is used.
enum Demo {
    static func sampleImage() -> CGImage {
        let W = 1400, H = 880
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = ctx
        // Draw top-down: flip so y grows downward.
        ctx.cgContext.translateBy(x: 0, y: CGFloat(H)); ctx.cgContext.scaleBy(x: 1, y: -1)
        let flipped = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
        NSGraphicsContext.current = flipped

        func fill(_ r: NSRect, _ c: NSColor, radius: CGFloat = 0) { c.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() }
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ c: NSColor = NSColor(white: 0.12, alpha: 1), weight: NSFont.Weight = .regular) {
            (s as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: c])
        }
        let grey = NSColor(white: 0.45, alpha: 1)
        fill(NSRect(x: 0, y: 0, width: W, height: H), NSColor(srgbRed: 0.955, green: 0.96, blue: 0.975, alpha: 1))
        // Sidebar
        fill(NSRect(x: 0, y: 0, width: 260, height: H), .white)
        fill(NSRect(x: 32, y: 36, width: 36, height: 36), NSColor(srgbRed: 0.98, green: 0.55, blue: 0.2, alpha: 1), radius: 9)
        text("Lumen Coffee", 80, 40, 24, weight: .bold)
        for (i, item) in ["Overview", "Campaigns", "Audience", "Reports", "Settings"].enumerated() {
            if i == 1 { fill(NSRect(x: 18, y: 120 + CGFloat(i) * 56, width: 224, height: 44), NSColor(srgbRed: 0.93, green: 0.94, blue: 1, alpha: 1), radius: 10) }
            text(item, 40, 128 + CGFloat(i) * 56, 21, i == 1 ? NSColor(srgbRed: 0.2, green: 0.3, blue: 0.9, alpha: 1) : grey, weight: i == 1 ? .semibold : .regular)
        }
        // Header
        text("Spring launch campaign", 300, 40, 34, weight: .bold)
        text("Sent Mar 12 · 18,400 subscribers", 300, 88, 20, grey)
        // Stat tiles
        let stats = [("Open rate", "52%", "+9 pts"), ("Clicks", "3,120", "+41%"), ("Orders", "486", "+28%")]
        for (i, s) in stats.enumerated() {
            let x = 300 + CGFloat(i) * 360
            fill(NSRect(x: x, y: 140, width: 336, height: 150), .white, radius: 16)
            text(s.0, x + 28, 164, 20, grey)
            text(s.1, x + 28, 196, 48, weight: .bold)
            text(s.2, x + 28, 254, 18, NSColor(srgbRed: 0.1, green: 0.6, blue: 0.35, alpha: 1), weight: .semibold)
        }
        // Chart
        fill(NSRect(x: 300, y: 316, width: 696, height: 330), .white, radius: 16)
        text("Clicks by day", 328, 338, 21, weight: .semibold)
        let bars: [CGFloat] = [0.35, 0.42, 0.38, 0.55, 0.62, 0.58, 0.95, 0.7, 0.66, 0.6, 0.52, 0.5]
        for (i, v) in bars.enumerated() {
            let h = 220 * v
            fill(NSRect(x: 336 + CGFloat(i) * 54, y: 616 - h, width: 34, height: h),
                 i == 6 ? NSColor(srgbRed: 0.27, green: 0.38, blue: 0.95, alpha: 1) : NSColor(srgbRed: 0.75, green: 0.8, blue: 0.97, alpha: 1), radius: 6)
        }
        // Top customers
        fill(NSRect(x: 1020, y: 316, width: 336, height: 330), .white, radius: 16)
        text("Top buyers", 1048, 338, 21, weight: .semibold)
        for (i, row) in [("Maya Ortiz", "maya.ortiz@example.com"), ("Sam Lee", "sam.lee@example.com"), ("Priya Nair", "priya@example.com")].enumerated() {
            let y = 388 + CGFloat(i) * 82
            fill(NSRect(x: 1048, y: y, width: 44, height: 44), NSColor(white: 0.88, alpha: 1), radius: 22)
            text(row.0, 1106, y - 2, 20, weight: .medium)
            text(row.1, 1106, y + 24, 16, grey)
        }
        // Footer note
        fill(NSRect(x: 300, y: 672, width: 1056, height: 170), .white, radius: 16)
        text("Subject line", 328, 696, 18, grey)
        text("Your spring blend is back (and it brought friends)", 328, 724, 26, weight: .semibold)
        text("Preview: Three new roasts, one free tasting kit, this week only.", 328, 770, 20, grey)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    static func run(out: String) {
        let img = sampleImage()
        let c = EditorWindowController(image: img, pxScale: 2, sourceApp: "Demo", windowTitle: "")
        guard let view = c.window?.contentView else { exit(1) }
        c.window?.setContentSize(NSSize(width: 1120, height: 440 + 52 + 40 + 28))
        view.layoutSubtreeIfNeeded()
        let canvas = c.canvas
        var frames: [(CGImage, Double)] = []

        func snap(_ delay: Double = 1.0 / 14) {
            view.layoutSubtreeIfNeeded()
            canvas.needsDisplay = true
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            frames.append((rep.cgImage!, delay))
        }
        func hold(_ s: Double) { if let last = frames.last { frames[frames.count - 1] = (last.0, last.1 + s) } }
        func mark(_ t: Tool, color: Int, _ a: CGPoint, _ b: CGPoint, steps: Int = 8) -> Annotation {
            c.setTool(t); c.setColor(color)
            let m = Annotation(tool: t, color: palette[color], start: a, size: 1)
            canvas.demoAppend(m)
            for i in 1...steps {
                let k = CGFloat(i) / CGFloat(steps)
                let e = 1 - pow(1 - k, 3)          // ease out
                m.points = [a, CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e)]
                snap()
            }
            return m
        }

        snap(); hold(0.9)
        // Coordinates are image pixels of the 1400×880 sample.
        _ = mark(.rect, color: 0, CGPoint(x: 648, y: 128), CGPoint(x: 1008, y: 302)); hold(0.35)
        _ = mark(.highlight, color: 2, CGPoint(x: 320, y: 720), CGPoint(x: 1000, y: 760), steps: 7); hold(0.3)
        // Step numbers
        c.setTool(.number); c.setColor(4)
        for (i, p) in [CGPoint(x: 590, y: 176), CGPoint(x: 950, y: 176), CGPoint(x: 1310, y: 176)].enumerated() {
            let n = Annotation(tool: .number, color: palette[4], start: p, size: 1); n.points = [p]; n.number = i + 1
            canvas.demoAppend(n); snap(); hold(0.18)
        }
        hold(0.2)
        for y in [410, 492, 574] as [CGFloat] {      // hide the email addresses
            _ = mark(.redact, color: 6, CGPoint(x: 1102, y: y + 2), CGPoint(x: 1336, y: y + 24), steps: 3)
        }
        hold(0.45)
        // Text with a style, then an arrow from it
        canvas.textStyle = TextStyle(family: "Avenir Next", pt: 15, bold: true, italic: false, effect: .outline)
        c.setTool(.text); c.setColor(0)
        snap(); hold(0.35)
        let t = Annotation(tool: .text, color: palette[0], start: CGPoint(x: 34, y: 610), size: 1)
        t.points = [CGPoint(x: 34, y: 610)]; t.style = canvas.textStyle
        canvas.demoAppend(t)
        for ch in "Launch day\nspike!" { t.text.append(ch); snap(1.0 / 20) }
        hold(0.5)
        // Restyle it as a Box label
        t.style.effect = .box; canvas.textStyle = t.style
        c.setTool(.text); snap(); hold(0.8)
        _ = mark(.arrow, color: 0, CGPoint(x: 250, y: 640), CGPoint(x: 646, y: 430), steps: 9); hold(0.3)
        c.setTool(.select); snap(); hold(2.4)

        // Write the GIF, scaled for a README.
        let maxW: CGFloat = 960
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { exit(1) }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (f, delay) in frames {
            let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary
            CGImageDestinationAddImage(d, MovieExport.scaled(f, maxWidth: maxW), props)
        }
        let ok = CGImageDestinationFinalize(d)
        print(ok ? "wrote \(out) (\(frames.count) frames)" : "gif failed")
        if let png = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out + ".last.png") as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(png, frames.last!.0, nil); CGImageDestinationFinalize(png)
        }
        exit(ok ? 0 : 1)
    }
}
#endif

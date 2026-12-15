import AppKit
import AVFoundation
import ImageIO
import SwiftUI

/// Draws the pictures and the clip on getshotski.com: Shotski's own windows, opened offscreen on made-up screens
/// (samples.html) with a temporary library, settings and clipboard. make.sh adds this file to a throwaway copy of the app;
/// it is never part of Shotski, and nothing is read from your screen, your library or your captures.
@MainActor
enum SiteMedia {
    static var samples = URL(fileURLWithPath: "/"), out = URL(fileURLWithPath: "/")

    static func run(_ args: [String]) async {
        samples = URL(fileURLWithPath: args[0]); out = URL(fileURLWithPath: args[1])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shotski-site-\(UUID().uuidString)", isDirectory: true)
        Tools.useSandbox(dir)
        guard DB.supportDir == dir, Settings.saveFolder.path.hasPrefix(dir.path) else { print("not isolated"); exit(1) }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        switch args[2] {
        case "bug": bug()
        case "clips": await heroClip(); marks(); longPage(); recording()
        case "library": await library()
        default: print("unknown pass"); exit(1)
        }
        try? FileManager.default.removeItem(at: dir)
        exit(0)
    }

    // MARK: helpers

    static func sample(_ name: String) -> CGImage { Library.load(samples.appendingPathComponent("\(name).png"))!.image }

    static func write(_ img: CGImage, _ name: String) {
        let d = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, img, nil)
        guard CGImageDestinationFinalize(d) else { print("can't write \(name)"); exit(1) }
        print("wrote \(name) \(img.width)x\(img.height)")
    }

    /// The whole window, title bar included, at 2x.
    static func picture(_ w: NSWindow, frame: Bool = true) -> CGImage {
        let v = frame ? w.contentView!.superview! : w.contentView!
        v.layoutSubtreeIfNeeded()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * 2), pixelsHigh: Int(v.bounds.height * 2), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = v.bounds.size
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep.cgImage!
    }

    /// A Mac screen with pictures of windows on it, in points from the top left.
    struct Stage {
        let back: CGImage, size: CGSize
        func shot(_ layers: [(CGImage, CGRect, CGFloat)], _ extra: ((CGContext) -> Void)? = nil) -> CGImage {
            let c = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.scaleBy(x: 2, y: 2); c.interpolationQuality = .high
            c.draw(back, in: CGRect(origin: .zero, size: size))
            for (img, top, radius) in layers {
                let r = CGRect(x: top.minX, y: size.height - top.maxY, width: top.width, height: top.height)
                if radius > 0 {     // macOS draws the shadow and the round corners, not the app
                    let shape = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
                    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -36), blur: 90, color: CGColor(gray: 0, alpha: 0.5))
                    c.setFillColor(CGColor(gray: 0.17, alpha: 1)); c.addPath(shape); c.fillPath(); c.restoreGState()
                    c.saveGState(); c.addPath(shape); c.clip(); c.draw(img, in: r); c.restoreGState()
                } else { c.draw(img, in: r) }
            }
            extra?(c)
            return c.makeImage()!
        }
        /// The pointer, with its hot spot at `p`.
        func pointer(_ cur: NSCursor, at p: CGPoint) -> (CGContext) -> Void {
            { c in
                let i = cur.image, h = cur.hotSpot
                let r = CGRect(x: p.x - h.x, y: size.height - p.y + h.y - i.size.height, width: i.size.width, height: i.size.height)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
                i.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    /// Numbered frames and the list ffmpeg reads.
    @MainActor final class Reel {
        let dir: URL
        private var list = "", n = 0, last = ""
        init(_ name: String) {
            dir = SiteMedia.out.appendingPathComponent(name, isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
            try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        func add(_ img: CGImage, _ seconds: Double = 1.0 / 30) {
            last = String(format: "%04d.png", n); n += 1
            SiteMedia.write(img, "\(dir.lastPathComponent)/\(last)")
            list += "file '\(last)'\nduration \(seconds)\n"
        }
        func finish() { try! (list + "file '\(last)'\n").write(to: dir.appendingPathComponent("list.txt"), atomically: true, encoding: .utf8) }
    }

    static func ease(_ i: Int, _ n: Int) -> CGFloat { let k = CGFloat(i) / CGFloat(n); return k * k * (3 - 2 * k) }

    /// A panel whose blurred background macOS would draw from the live screen. Here it gets a flat one.
    static func panel(_ w: NSWindow) -> CGImage {
        let img = picture(w, frame: false), v = w.contentView!.bounds
        let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: 2, y: 2)
        c.addPath(CGPath(roundedRect: v, cornerWidth: 12, cornerHeight: 12, transform: nil)); c.setFillColor(CGColor(gray: 0.16, alpha: 1)); c.fillPath()
        c.draw(img, in: v)
        return c.makeImage()!
    }

    /// Marks, drawn by Shotski's editor the way a drag draws them.
    static func typed(_ words: String, at p: CGPoint, pt: CGFloat) -> Annotation {
        let t = Annotation(tool: .text, color: palette[0], start: p, size: 1)
        t.points = [p]; t.text = words; t.style = TextStyle(family: "Avenir Next", pt: pt, bold: true, italic: false, effect: .box)
        return t
    }

    // MARK: the hero: choose an area, mark it up, save

    static func heroClip() async {
        let desk = sample("billdesk"), stage = Stage(back: desk, size: CGSize(width: 1360, height: 850)), reel = Reel("hero")
        let area = CGRect(x: 154, y: 150, width: 1052, height: 604)         // from the top left, like everything on the stage
        // Choosing the area. The overlay measures from the bottom left.
        let v = OverlayView(frame: NSRect(origin: .zero, size: stage.size), controller: CaptureController.shared, screenFrame: NSRect(origin: .zero, size: stage.size))
        CaptureController.shared.mode = .screenshot
        func overlay(_ to: CGPoint?) -> CGImage {
            v.dragStart = to == nil ? nil : NSPoint(x: area.minX, y: stage.size.height - area.minY)
            v.dragNow = to.map { NSPoint(x: $0.x, y: stage.size.height - $0.y) }
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: desk.width, pixelsHigh: desk.height, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = stage.size
            v.cacheDisplay(in: v.bounds, to: rep)
            let p = to ?? CGPoint(x: area.minX, y: area.minY)
            return stage.shot([(rep.cgImage!, CGRect(origin: .zero, size: stage.size), 0)], stage.pointer(.crosshair, at: p))
        }
        reel.add(stage.shot([]), 0.7)
        reel.add(overlay(nil), 0.55)
        for i in 1...26 {
            let k = ease(i, 26)
            reel.add(overlay(CGPoint(x: area.minX + area.width * k, y: area.minY + area.height * k)))
        }
        reel.add(overlay(CGPoint(x: area.maxX, y: area.maxY)), 0.5)

        // Exactly that part of the screen, in the editor.
        let img = desk.cropping(to: area.applying(.init(scaleX: 2, y: 2)))!
        let c = EditorWindowController(image: img, pxScale: 2, sourceApp: "Safari", windowTitle: "")
        let w = c.window!, canvas = c.canvas
        // The editor scales a picture to fit the real display. Make the window big enough to show this one at full size.
        w.setContentSize(NSSize(width: area.width + 28, height: area.height + c.barH + 28))
        w.contentView!.layoutSubtreeIfNeeded()
        let inside = canvas.convert(canvas.bounds, to: w.contentView!), full = w.frame.size
        let at = CGRect(x: area.minX - inside.minX, y: area.minY - (full.height - inside.maxY), width: full.width, height: full.height)
        print("editor \(full), picture at \(inside)")
        func snap(_ seconds: Double = 1.0 / 30) { canvas.needsDisplay = true; reel.add(stage.shot([(picture(w), at, 10)]), seconds) }
        func mark(_ t: Tool, _ color: Int, _ a: CGPoint, _ b: CGPoint, steps: Int = 14) {
            c.setTool(t); c.setColor(color); snap(0.3)
            let m = Annotation(tool: t, color: palette[color], start: a, size: 1)
            canvas.demoAppend(m)
            for i in 1...steps {
                let k = 1 - pow(1 - CGFloat(i) / CGFloat(steps), 3)
                m.points = [a, CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)]; snap()
            }
            snap(0.4)
        }
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * 2, y: y * 2) }        // picture points, from the top left
        c.setTool(.arrow); c.setColor(0); snap(0.8)
        mark(.redact, 6, p(32, 118), p(132, 144), steps: 8)
        mark(.redact, 6, p(32, 177), p(220, 203), steps: 8)
        mark(.highlight, 2, p(384, 383), p(1016, 427))
        canvas.textStyle = TextStyle(family: "Avenir Next", pt: 26, bold: true, italic: false, effect: .box)
        c.setTool(.text); c.setColor(0); snap(0.35)
        let t = typed("", at: p(470, 520), pt: 26)
        canvas.demoAppend(t)
        for ch in "$156 a year for screenshots?" { t.text.append(ch); snap(0.05) }
        snap(0.5)
        mark(.arrow, 0, p(764, 518), p(700, 434))
        c.setTool(.select); snap(2.6)
        write(stage.shot([(picture(w), at, 10)]), "hero.png")
        // Saved: the editor closes and Shotski says so.
        Toast.enabled = true
        Toast.show("Saved and copied", detail: "Screen Shot 2026-11-30 at 9.14.52 PM.png", seconds: 600)
        while Toast.window == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        let note = panel(Toast.window!), ns = Toast.window!.frame.size
        reel.add(stage.shot([(note, CGRect(x: (stage.size.width - ns.width) / 2, y: stage.size.height - 60 - ns.height, width: ns.width, height: ns.height), 12)]), 1.9)
        reel.finish()
    }

    // MARK: the bug that goes into an AI chat

    static func bug() {
        let img = sample("plandesk").cropping(to: CGRect(x: 730, y: 198, width: 830, height: 440).applying(.init(scaleX: 2, y: 2)))!
        let c = EditorWindowController(image: img, pxScale: 2, sourceApp: "Safari", windowTitle: ""), canvas = c.canvas
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * 2, y: y * 2) }
        canvas.demoAppend(typed("There’s a button under here", at: p(38, 396), pt: 24))
        let a = Annotation(tool: .arrow, color: palette[0], start: p(236, 384), size: 1)
        a.points = [p(236, 384), p(262, 296)]
        canvas.demoAppend(a)
        write(canvas.rendered()!, "bug.png")
    }

    // MARK: recording something a screenshot can't show

    static func recording() {
        let stage = Stage(back: sample("recdesk"), size: CGSize(width: 1360, height: 850)), reel = Reel("rec")
        let page = sample("dodge"), button = sample("cancel")
        let area = CGRect(x: 180, y: 70, width: 1000, height: 640)
        // The bar Shotski shows before it records, with an example microphone.
        RecordSetup.show(rect: NSRect(x: area.minX, y: stage.size.height - area.maxY, width: area.width, height: area.height), gif: false, sourceApp: "Safari", windowTitle: "")
        let s = RecordSetup.current!
        s.micPopup.removeAllItems(); s.micPopup.addItem(withTitle: "MacBook Pro Microphone"); s.systemBox.state = .on
        let bar = panel(s.bar!), bs = s.bar!.frame.size, box = picture(s.outline!, frame: false), grown = area.insetBy(dx: -3, dy: -3)
        write(bar, "setup-bar.png")
        let barAt = CGRect(x: area.midX - bs.width / 2, y: area.maxY + 14, width: bs.width, height: bs.height)
        let bsz = CGSize(width: CGFloat(button.width) / 2, height: CGFloat(button.height) / 2)
        func frame(_ b: CGPoint, _ p: CGPoint, setup: Bool = false) -> CGImage {
            var l: [(CGImage, CGRect, CGFloat)] = [(page, area, 0), (button, CGRect(origin: b, size: bsz), 0)]
            if setup { l += [(box, grown, 0), (bar, barAt, 12)] }
            return stage.shot(l, stage.pointer(.arrow, at: p))
        }
        let spot = buttonSpot(), start = CGPoint(x: area.minX + spot.x, y: area.minY + spot.y)
        // Press Start.
        let go = CGPoint(x: barAt.maxX - 92, y: barAt.midY + 3)
        var p = CGPoint(x: 860, y: 560)
        reel.add(frame(start, p, setup: true), 1.0)
        for i in 1...16 { let k = ease(i, 16); reel.add(frame(start, CGPoint(x: p.x + (go.x - p.x) * k, y: p.y + (go.y - p.y) * k), setup: true)) }
        p = go; reel.add(frame(start, p, setup: true), 0.45)
        write(frame(start, CGPoint(x: go.x, y: go.y), setup: true), "rec-setup.png")
        // Recording: the pointer goes for Cancel. Cancel goes somewhere else.
        var b = start
        func reach(_ steps: Int, then to: CGPoint) {
            let from = p, aim = CGPoint(x: b.x + bsz.width * 0.45, y: b.y + bsz.height * 0.6)
            for i in 1...steps { let k = ease(i, steps); p = CGPoint(x: from.x + (aim.x - from.x) * k * 0.93, y: from.y + (aim.y - from.y) * k * 0.93); reel.add(frame(b, p)) }
            let was = b
            for i in 1...7 { let k = 1 - pow(1 - CGFloat(i) / 7, 3); b = CGPoint(x: was.x + (to.x - was.x) * k, y: was.y + (to.y - was.y) * k); reel.add(frame(b, p)) }
            reel.add(frame(b, p), 0.28)
        }
        reel.add(frame(b, p), 0.4)
        let o = area.origin
        reach(26, then: CGPoint(x: o.x + 500, y: o.y + 112)); reach(20, then: CGPoint(x: o.x + 92, y: o.y + 236))
        reach(22, then: CGPoint(x: o.x + 560, y: o.y + 440)); reach(22, then: CGPoint(x: o.x + 236, y: o.y + 566))
        write(frame(b, p), "rec.png")
        reach(16, then: CGPoint(x: o.x + 400, y: o.y + 92)); reach(18, then: start)
        reel.add(frame(b, p), 1.2)
        reel.finish()
        s.dismiss()
    }
    /// Where Cancel sits on the page, written next to the samples by make.sh.
    static func buttonSpot() -> CGPoint {
        let t = try! String(contentsOf: samples.appendingPathComponent("cancel.txt"), encoding: .utf8).split(separator: " ").map { CGFloat(Double($0.trimmingCharacters(in: .whitespacesAndNewlines))!) }
        return CGPoint(x: t[0], y: t[1])
    }

    // MARK: marks you can switch on and off

    /// Each mark on its own, as Shotski's editor draws it: only the pixels it changes.
    static func marks() {
        let base = sample("snow"), W = base.width, H = base.height
        func pixels(_ img: CGImage) -> [UInt8] {
            let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
            return Array(UnsafeRawBufferPointer(start: c.data!, count: W * H * 4))
        }
        func render(_ list: [Annotation]) -> CGImage {
            let c = EditorWindowController(image: base, pxScale: 2, sourceApp: "Safari", windowTitle: "")
            list.forEach { c.canvas.demoAppend($0) }
            return c.canvas.rendered()!
        }
        func m(_ t: Tool, _ color: Int, _ a: CGPoint, _ b: CGPoint) -> Annotation {
            let m = Annotation(tool: t, color: palette[color], start: a, size: 1); m.points = [a, b]; return m
        }
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        let sets: [(String, [Annotation])] = [
            ("hide", [694, 776, 858].map { m(.redact, 6, p(1822, $0 - 24), p(2200, $0 + 26)) }),
            ("highlight", [m(.highlight, 2, p(848, 368), p(2344, 448))]),
            ("circle", [m(.ellipse, 0, p(1288, 904), p(1456, 978))]),
            ("note", [typed("Gondola it is", at: p(790, 1072), pt: 24), m(.arrow, 0, p(1150, 1100), p(1298, 996))])]
        let clean = pixels(render([]))
        write(base, "marks.png")
        for (name, list) in sets {
            var px = pixels(render(list)), x0 = W, y0 = H, x1 = 0, y1 = 0
            for y in 0..<H { for x in 0..<W {
                let i = (y * W + x) * 4
                if (0..<3).contains(where: { abs(Int(px[i + $0]) - Int(clean[i + $0])) > 1 }) { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
                else { px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; px[i + 3] = 0 }
            } }
            let c = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let r = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
            write(c.makeImage()!.cropping(to: r)!, "mark-\(name).png")
            func pc(_ v: Int, _ of: Int) -> String { String(format: "%.3f%%", Double(v) / Double(of) * 100) }
            print("  .\(name) { left: \(pc(x0, W)); top: \(pc(y0, H)); width: \(pc(x1 - x0 + 1, W)) }")
        }
    }

    // MARK: scrolling capture

    static func longPage() {
        let r = SelfTest.simulateScroll(sample("terms"), viewHeight: 1500)
        guard let img = r.image, r.lost == 0, r.different == 0 else { print("the long page didn't stitch: lost \(r.lost), different \(r.different)"); exit(1) }
        write(img, "long.png")
        // The bar Shotski shows while it scrolls.
        ScrollCapture.show(rect: NSRect(x: 100, y: 100, width: 900, height: 750), sourceApp: "Safari", windowTitle: "")
        let s = ScrollCapture.current!
        s.status.stringValue = "Scrolling… 3,212 px · move the pointer away to pause · Esc to stop"
        s.autoBox.state = .on; s.setPrimary("Done  ↩")
        let b = s.bar!; b.setContentSize(NSSize(width: max(b.contentView!.subviews[0].fittingSize.width, 620), height: b.frame.height))
        write(panel(b), "scroll-bar.png")
        s.dismiss()
    }

    // MARK: the library

    static func library() async {
        let items: [(name: String, app: String, title: String, tags: String, taken: String, favorite: Bool)] = [
            ("wifi", "Preview", "", "cabin", "2025-10-24 18:31", false), ("router", "Safari", "", "", "2026-02-13 20:04", false),
            ("code", "Xcode", "", "work", "2026-11-04 10:12", false), ("term", "Terminal", "", "work", "2026-11-04 10:26", false),
            ("poster", "Preview", "Larch Cup poster", "", "2026-11-20 12:45", true), ("bill", "Safari", "", "", "2026-11-30 21:14", false),
            ("bug", "Safari", "", "work", "2026-12-01 09:41", false), ("terms", "Safari", "", "", "2026-12-01 10:22", false),
            ("help", "Mail", "", "", "2026-12-02 16:05", false), ("receipt", "Safari", "", "cabin", "2026-12-06 11:58", false),
            ("mail", "Mail", "", "", "2026-12-08 09:31", false), ("map", "Safari", "Trails and lifts", "", "2026-12-09 22:40", true),
            ("snow", "Safari", "", "", "2026-12-10 06:52", false), ("chat", "Messages", "", "", "2026-12-11 19:16", false),
            ("race", "Safari", "", "", "2026-12-13 21:44", false)]
        let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd HH:mm"
        var ids: [String: Int64] = [:]
        /// Gives a capture the date it would have had, in the library and in its file name.
        func date(_ u: URL, _ taken: String) -> Int64 {
            let when = day.date(from: taken)!, id = DB.shared.known(u.path)!.id
            let stamp = DateFormatter(); stamp.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
            let to = u.deletingLastPathComponent().appendingPathComponent("\(u.pathExtension == "png" ? "Screen Shot" : "Screen Recording") \(stamp.string(from: when)).\(u.pathExtension)")
            try! FileManager.default.moveItem(at: u, to: to)
            DB.shared.exec("UPDATE captures SET created_at=\(when.timeIntervalSince1970), path='\(to.path)' WHERE id=\(id)")
            return id
        }
        for i in items {
            guard let u = Library.shared.savePNG(i.name == "bug" ? Library.load(out.appendingPathComponent("bug.png"))!.image : sample(i.name), sourceApp: i.app, windowTitle: "", pxScale: 2) else { print("can't save \(i.name)"); exit(1) }
            for _ in 0..<200 where (DB.shared.known(u.path).flatMap { DB.shared.get($0.id)?.ocrText } ?? "").isEmpty { try? await Task.sleep(nanoseconds: 50_000_000) }
            let id = date(u, i.taken)
            ids[i.name] = id
            DB.shared.update(id, title: i.title.isEmpty ? nil : i.title, tags: i.tags.isEmpty ? nil : i.tags, favorite: i.favorite)
        }
        // A recording and a GIF, so the library holds one of each kind.
        let movie = samples.appendingPathComponent("scroll.mp4"), gif = samples.appendingPathComponent("scroll.gif")
        guard await MovieExport.makeGIF(from: movie, to: gif, fps: Settings.gifFPS, maxWidth: 900) else { print("no GIF"); exit(1) }
        for (file, taken) in [(movie, "2026-12-01 10:06"), (gif, "2026-12-01 10:09")] {
            let u = Settings.saveFolder.appendingPathComponent(file.lastPathComponent)
            try! FileManager.default.copyItem(at: file, to: u)
            Library.shared.addRecording(u, kind: file.pathExtension, width: 1000, height: 640, sourceApp: "Safari", windowTitle: "")
            ids[file.pathExtension] = date(u, taken)
        }
        Library.shared.backfillOCR()
        for _ in 0..<600 where !DB.shared.pendingOCR(limit: 1).isEmpty { try? await Task.sleep(nanoseconds: 50_000_000) }

        // The searches are real: the words are only in the pictures.
        for (query, pick, expected) in [("wifi", "wifi", ["wifi", "router", "chat"]), ("cancel", "bug", ["bug", "terms", "help"]), ("refund", "receipt", ["receipt", "mail", "terms"]), ("", "map", nil)] as [(String, String, [String]?)] {
            let model = LibraryModel()
            model.query = query; model.reload()
            let want = expected?.count ?? ids.count
            for _ in 0..<150 where model.items.count != want { try? await Task.sleep(nanoseconds: 20_000_000) }
            if let expected { guard Set(model.items.map(\.id)) == Set(expected.map { ids[$0]! }) else { print("“\(query)” found \(model.items.count), expected \(expected)"); exit(1) } }
            model.selection = ids[pick]
            for (suffix, size) in [("", NSSize(width: 1240, height: 610)), ("-narrow", NSSize(width: 900, height: 620))] {
                let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
                w.title = "Shotski Library"; w.isReleasedWhenClosed = false
                w.contentView = NSHostingView(rootView: LibraryView(model: model))
                w.setContentSize(size)
                for _ in 0..<25 { w.contentView!.layoutSubtreeIfNeeded(); try? await Task.sleep(nanoseconds: 80_000_000) }
                write(picture(w), "library-\(query.isEmpty ? "all" : query)\(suffix).png")
            }
        }
    }
}

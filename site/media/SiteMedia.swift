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
        editorClip()
        overlay()
        longPage()
        await library()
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

    // MARK: the editor, marking up a snow report

    static func editorClip() {
        let img = sample("snow")
        let c = EditorWindowController(image: img, pxScale: 2, sourceApp: "Safari", windowTitle: "")
        let w = c.window!, canvas = c.canvas
        w.setContentSize(NSSize(width: 1240, height: CGFloat(img.height) / 2 + 52 + 40 + 28))
        let frames = out.appendingPathComponent("frames", isDirectory: true)
        try? FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        var list = "", n = 0, last = ""
        func snap(_ seconds: Double = 1.0 / 30) {
            canvas.needsDisplay = true
            last = String(format: "%04d.png", n); n += 1
            write(picture(w), "frames/\(last)")
            list += "file '\(last)'\nduration \(seconds)\n"
        }
        func mark(_ t: Tool, _ color: Int, _ a: CGPoint, _ b: CGPoint, steps: Int = 14) {
            c.setTool(t); c.setColor(color)
            snap(0.35)
            let m = Annotation(tool: t, color: palette[color], start: a, size: 1)
            canvas.demoAppend(m)
            for i in 1...steps {
                let k = 1 - pow(1 - CGFloat(i) / CGFloat(steps), 3)
                m.points = [a, CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)]
                snap()
            }
            snap(0.45)
        }
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        c.setTool(.arrow); c.setColor(0)
        snap(1.1)
        for y in [694, 776, 858] as [CGFloat] { mark(.redact, 6, p(1822, y - 24), p(2200, y + 26), steps: 7) }
        mark(.highlight, 2, p(848, 368), p(2344, 448))
        mark(.ellipse, 0, p(1288, 904), p(1456, 978), steps: 12)
        // A label, typed, then switched to the Box style.
        canvas.textStyle = TextStyle(family: "Avenir Next", pt: 22, bold: true, italic: false, effect: .outline)
        c.setTool(.text); c.setColor(0); snap(0.4)
        let t = Annotation(tool: .text, color: palette[0], start: p(790, 1072), size: 1)
        t.points = [p(790, 1072)]; t.style = canvas.textStyle
        canvas.demoAppend(t)
        for ch in "Gondola at 8?" { t.text.append(ch); snap(0.055) }
        snap(0.5)
        t.style.effect = .box; canvas.textStyle = t.style
        c.setTool(.text); snap(0.7)
        mark(.arrow, 0, p(1132, 1108), p(1298, 992))
        c.setTool(.select); snap(3.2)
        list += "file '\(last)'\n"
        try! list.write(to: frames.appendingPathComponent("list.txt"), atomically: true, encoding: .utf8)
        write(picture(w), "editor.png")
    }

    // MARK: choosing an area

    static func overlay() {
        let img = sample("desk")
        let size = NSSize(width: CGFloat(img.width) / 2, height: CGFloat(img.height) / 2)
        let v = OverlayView(frame: NSRect(origin: .zero, size: size), controller: CaptureController.shared, screenFrame: NSRect(origin: .zero, size: size))
        v.dragStart = NSPoint(x: 1034, y: 536); v.dragNow = NSPoint(x: 1034 + 420, y: 536 - 330)
        for (mode, name) in [(CaptureMode.screenshot, "s"), (.video, "v"), (.gif, "g"), (.scroll, "l")] {
            CaptureController.shared.mode = mode
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: img.width, pixelsHigh: img.height, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            v.cacheDisplay(in: v.bounds, to: rep)
            let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
            c.draw(img, in: r); c.draw(rep.cgImage!, in: r)      // the overlay is a see-through window over your screen
            let shot = c.makeImage()!
            write(shot, "capture-\(name).png")
            // For phones, two details of the same picture: the start of the bar (so you can see which kind it is) and the selection.
            let words = "\(mode.label)  ·  drag an area or click a window  ·  S screenshot  V video  G GIF  L scrolling  ↩ full screen  esc cancel"
            let wide = (words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width
            let bar = shot.cropping(to: CGRect(x: ((size.width - wide) / 2 - 28) * 2, y: 72, width: 840, height: 92))!
            let area = shot.cropping(to: CGRect(x: 1840, y: 456, width: 1200, height: 1004))!
            let strip = 1200 * 92 / 840
            let n = CGContext(data: nil, width: 1200, height: 1004 + strip, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            n.interpolationQuality = .high
            n.draw(area, in: CGRect(x: 0, y: 0, width: 1200, height: 1004)); n.draw(bar, in: CGRect(x: 0, y: 1004, width: 1200, height: strip))
            write(n.makeImage()!, "capture-\(name)-narrow.png")
        }
    }

    // MARK: scrolling capture

    static func longPage() {
        let r = SelfTest.simulateScroll(sample("guide"), viewHeight: 1500)
        guard let img = r.image, r.lost == 0, r.different == 0 else { print("the long page didn't stitch: lost \(r.lost), different \(r.different)"); exit(1) }
        write(img, "long.png")
    }

    // MARK: the library

    static func library() async {
        let items: [(name: String, app: String, title: String, tags: String, taken: String, favorite: Bool)] = [
            ("wifi", "Preview", "", "cabin", "2025-10-24 18:31", false), ("router", "Safari", "", "", "2026-02-13 20:04", false),
            ("code", "Xcode", "", "work", "2026-11-04 10:12", false), ("term", "Terminal", "", "work", "2026-11-04 10:26", false),
            ("poster", "Preview", "Larch Cup poster", "", "2026-11-20 12:45", true), ("sheet", "Numbers", "Who owes what", "cabin", "2026-12-01 21:17", false),
            ("receipt", "Safari", "", "cabin", "2026-12-06 11:58", false), ("mail", "Mail", "", "", "2026-12-08 09:31", false),
            ("map", "Safari", "Trails and lifts", "", "2026-12-09 22:40", true), ("snow", "Safari", "", "", "2026-12-10 06:52", false),
            ("plan", "Notes", "", "", "2026-12-11 15:20", false), ("chat", "Messages", "", "", "2026-12-11 19:16", false),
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
            guard let u = Library.shared.savePNG(sample(i.name), sourceApp: i.app, windowTitle: "", pxScale: 2) else { print("can't save \(i.name)"); exit(1) }
            for _ in 0..<200 where (DB.shared.known(u.path).flatMap { DB.shared.get($0.id)?.ocrText } ?? "").isEmpty { try? await Task.sleep(nanoseconds: 50_000_000) }
            let id = date(u, i.taken)
            ids[i.name] = id
            DB.shared.update(id, title: i.title.isEmpty ? nil : i.title, tags: i.tags.isEmpty ? nil : i.tags, favorite: i.favorite)
        }
        // A recording and a GIF, so the library holds one of each kind.
        let movie = samples.appendingPathComponent("scroll.mp4"), gif = samples.appendingPathComponent("scroll.gif")
        guard await MovieExport.makeGIF(from: movie, to: gif, fps: Settings.gifFPS, maxWidth: 900) else { print("no GIF"); exit(1) }
        for (file, taken) in [(movie, "2026-12-09 22:47"), (gif, "2026-12-09 22:51")] {
            let u = Settings.saveFolder.appendingPathComponent(file.lastPathComponent)
            try! FileManager.default.copyItem(at: file, to: u)
            Library.shared.addRecording(u, kind: file.pathExtension, width: 1200, height: 800, sourceApp: "Safari", windowTitle: "")
            ids[file.pathExtension] = date(u, taken)
        }
        Library.shared.backfillOCR()
        for _ in 0..<600 where !DB.shared.pendingOCR(limit: 1).isEmpty { try? await Task.sleep(nanoseconds: 50_000_000) }

        // Light, because it sits on the site's ivory section. The searches are real: the words are only in the pictures.
        NSApp.appearance = NSAppearance(named: .aqua)
        for (query, pick, expected) in [("wifi", "wifi", ["wifi", "router", "chat"]), ("refund", "receipt", ["receipt", "mail"]), ("econnrefused", "term", ["term"]), ("", "map", nil)] as [(String, String, [String]?)] {
            let model = LibraryModel()
            model.query = query; model.reload()
            let want = expected?.count ?? ids.count
            for _ in 0..<150 where model.items.count != want { try? await Task.sleep(nanoseconds: 20_000_000) }
            if let expected { guard Set(model.items.map(\.id)) == Set(expected.map { ids[$0]! }) else { print("“\(query)” found \(model.items.count), expected \(expected)"); exit(1) } }
            model.selection = ids[pick]
            for (suffix, size) in [("", NSSize(width: 1240, height: 740)), ("-narrow", NSSize(width: 900, height: 620))] {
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

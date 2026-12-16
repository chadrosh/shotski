#if !SHOTSKI_APP      // test code; build.sh leaves it out of Shotski.app
import AppKit
import AVFoundation
import ImageIO
import SQLite3
import SwiftUI

/// `--regressions`: the automated tests. They use made-up images, sound and video, and a temporary folder with its own
/// library, settings and clipboard. Nothing is read from your screen, your library or your captures folder.
@MainActor
enum Regressions {
    private static var passed = 0, failed = 0
    private static var dir = URL(fileURLWithPath: "/")

    private static func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("  ✓ \(what)") }
        else { failed += 1; print("  ✗ \(what) \(detail())") }
        fflush(stdout)
    }

    static func run() async -> Bool {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("shotski-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        Tools.useSandbox(dir)
        guard DB.supportDir == dir, Settings.saveFolder.path.hasPrefix(dir.path) else { print("not isolated"); return false }

        print("editor"); await editor()
        print("scrolling capture"); scrolling()
        print("area selection"); selection()
        print("library"); await library()
        print("library window"); await libraryWindow()
        print("recording"); await recording()
        print("\(passed) passed, \(failed) failed")
        return failed == 0 && passed > 0
    }

    // MARK: made-up material

    private static func context(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    private static func solid(_ w: Int, _ h: Int, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGImage {
        let c = context(w, h)
        c.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()!
    }
    /// Every pixel different from its neighbours, and the same on every run.
    private static func noise(_ w: Int, _ h: Int, seed: UInt64 = 1) -> CGImage {
        let c = context(w, h), p = c.data!.assumingMemoryBound(to: UInt8.self)
        var s = seed &* 0x9E3779B97F4A7C15 | 1
        for i in 0..<(w * h) {
            s ^= s << 13; s ^= s >> 7; s ^= s << 17
            p[i * 4] = UInt8(truncatingIfNeeded: s) | 64; p[i * 4 + 1] = UInt8(truncatingIfNeeded: s >> 8) | 64
            p[i * 4 + 2] = UInt8(truncatingIfNeeded: s >> 16) | 64; p[i * 4 + 3] = 255
        }
        return c.makeImage()!
    }
    private static func page(_ lines: [String], width: Int = 900, size: CGFloat = 44) -> CGImage {
        let h = Int(CGFloat(lines.count) * size * 2 + size)
        let c = context(width, h)
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: width, height: h))
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        for (i, l) in lines.enumerated() {
            (l as NSString).draw(at: NSPoint(x: 30, y: size * 0.5 + CGFloat(i) * size * 2), withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage()!
    }
    private static func pixels(_ img: CGImage) -> [UInt8] {
        let c = context(img.width, img.height)
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return Array(UnsafeRawBufferPointer(start: c.data!, count: img.width * img.height * 4))
    }
    /// Pixels in `r` that aren't solid black.
    private static func notBlack(_ img: CGImage, _ r: CGRect) -> Int {
        let p = pixels(img); var n = 0
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) {
            let i = (y * img.width + x) * 4
            if p[i] != 0 || p[i + 1] != 0 || p[i + 2] != 0 || p[i + 3] != 255 { n += 1 }
        } }
        return n
    }
    private static func mark(_ t: Tool, _ r: CGRect, color: Int = 0) -> Annotation {
        let a = Annotation(tool: t, color: palette[color], start: r.origin, size: 1)
        a.points = [r.origin, CGPoint(x: r.maxX, y: r.maxY)]
        return a
    }
    @discardableResult
    private static func writePNG(_ img: CGImage, _ url: URL, dpi: Int? = nil) -> Bool {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(d, img, dpi.map { [kCGImagePropertyDPIWidth: $0, kCGImagePropertyDPIHeight: $0] as CFDictionary })
        return CGImageDestinationFinalize(d)
    }

    // MARK: editor

    private static func editor() async {
        let img = noise(400, 300)
        let box = CGRect(x: 100, y: 80, width: 120, height: 60), blurOver = CGRect(x: 60, y: 60, width: 200, height: 120)
        for (name, marks) in [("a box drawn after a blur", [mark(.blur, blurOver), mark(.redact, box)]),
                              ("a box drawn before a blur", [mark(.redact, box), mark(.blur, blurOver)])] {
            let out = Renderer.render(image: img, annotations: marks, pxScale: 1)
            check(out.map { notBlack($0, box) } == 0, "\(name) stays solid black")
        }
        let odd = CGRect(x: 50.4, y: 40.6, width: 60.3, height: 30.5)
        check(Renderer.render(image: img, annotations: [mark(.redact, odd)], pxScale: 1).map { notBlack($0, odd.integral) } == 0,
              "a box between pixels has no see-through edge")
        let label = Annotation(tool: .number, color: palette[0], start: CGPoint(x: box.midX, y: box.midY), size: 1)
        label.points = [CGPoint(x: box.midX, y: box.midY)]; label.number = 1
        check((Renderer.render(image: img, annotations: [label, mark(.redact, box)], pxScale: 1).map { notBlack($0, box) } ?? 0) > 100,
              "a label on a black box can be seen")

        let blur = mark(.blur, CGRect(x: 20, y: 20, width: 80, height: 40))
        _ = Renderer.render(image: img, annotations: [blur], pxScale: 1)
        blur.points = [CGPoint(x: 200, y: 150), CGPoint(x: 280, y: 190)]        // same size, somewhere else
        let moved = Renderer.render(image: img, annotations: [blur], pxScale: 1).map(pixels)
        let fresh = Renderer.render(image: img, annotations: [mark(.blur, CGRect(x: 200, y: 150, width: 80, height: 40))], pxScale: 1).map(pixels)
        check(moved != nil && moved == fresh, "a moved blur shows its new place, not the old one")

        let cut = Renderer.render(image: img, annotations: [], pxScale: 1, crop: CGRect(x: 10, y: 20, width: 100, height: 50))
        check(cut != nil && cut.map(pixels) == img.cropping(to: CGRect(x: 10, y: 20, width: 100, height: 50)).map(pixels), "crop keeps exactly the crop")
        check(Renderer.render(image: img, annotations: [], pxScale: 1, crop: CGRect(x: 900, y: 900, width: 50, height: 50)) == nil,
              "a crop that can't be done gives nothing, not the whole image")

        let g = CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 80, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        let onGray = Renderer.render(image: g.makeImage()!, annotations: [mark(.rect, CGRect(x: 10, y: 10, width: 30, height: 30))], pxScale: 1)
        let p: [UInt8] = onGray.map(pixels) ?? []
        var red = 0
        for i in stride(from: 0, to: p.count, by: 4) where p[i] > 200 && p[i + 1] < 100 { red += 1 }
        check(red > 50, "marks on a grayscale image keep their color", "\(red) red pixels")

        // The real editor window, driven with real mouse events.
        let c = EditorWindowController(image: img, pxScale: 1, sourceApp: "", windowTitle: "")
        c.window?.contentView?.layoutSubtreeIfNeeded()
        let canvas = c.canvas
        func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(NSPoint(x: p.x / canvas.k, y: p.y / canvas.k), to: nil), modifierFlags: [],
                               timestamp: 0, windowNumber: c.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        check(!canvas.hasUnsavedWork, "a fresh screenshot closes without asking")
        c.setTool(.redact)
        canvas.mouseDown(with: mouse(.leftMouseDown, box.origin))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: box.maxX, y: box.maxY)))
        let mid = canvas.rendered()         // ↩ pressed with the button still down
        check(mid.map { notBlack($0, box.insetBy(dx: 3, dy: 3)) } == 0, "a box still being drawn is included when you save")
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: box.maxX, y: box.maxY)))
        check(canvas.annotations.count == 1, "and it's added once")
        check(canvas.hasUnsavedWork, "an edited screenshot asks before closing")
        canvas.markKept()
        check(!canvas.hasUnsavedWork, "a copied screenshot doesn't ask")
        canvas.undo(); canvas.redo()
        check(canvas.hasUnsavedWork, "edits after copying ask again")

        // Copy or save pressed while a thin strip is still being dragged out with the crop tool.
        c.setTool(.crop)
        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 20, y: 40)))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 220, y: 46)))
        let strip = canvas.rendered()
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 220, y: 46)))
        check(strip.map { (200...202).contains($0.width) && (6...8).contains($0.height) } == true, "a thin crop gives the strip, never the whole picture",
              "\(strip?.width ?? 0) × \(strip?.height ?? 0)")
        canvas.resetCrop()
        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 20, y: 40)))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 24, y: 44)))
        canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 24, y: 44)))
        check(canvas.crop == nil, "a click that slips a little with the crop tool doesn't crop")
        canvas.markKept(); c.close()

        // Save pressed on a picture with no marks, and the folder can't be written.
        let folder = Settings.saveFolder, blocked = dir.appendingPathComponent("Blocked", isDirectory: true)
        try? FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocked.path)
        let plain = EditorWindowController(image: img, pxScale: 1, sourceApp: "", windowTitle: "")
        Settings.saveFolder = blocked
        plain.save(nil)
        Settings.saveFolder = folder
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
        check(plain.canvas.hasUnsavedWork, "after a save fails, closing asks first, even with no marks")
        plain.copyOnly(nil)
        check(!plain.canvas.hasUnsavedWork, "and copying it settles that")
        plain.close()

        let doc = page(["Invoice for Acme", "Password hunter2secret", "Thank you"])
        let before = Library.recognizeText(doc) ?? ""
        let hidden = Renderer.render(image: doc, annotations: [mark(.redact, CGRect(x: 0, y: 88, width: 900, height: 88))], pxScale: 1)
        let after = hidden.flatMap { Library.recognizeText($0) } ?? ""
        check(before.contains("hunter2secret") && !after.lowercased().contains("hunter") && after.contains("Acme"),
              "copied text leaves out what's blacked out", "before: \(before) / after: \(after)")

        // Copy Text, then black something out and Copy Text again before the first one is done.
        let reader = EditorWindowController(image: doc, pxScale: 1, sourceApp: "", windowTitle: "")
        Library.pasteboard.clearContents()
        let start = Library.pasteboard.changeCount
        reader.copyText(nil)
        reader.canvas.demoAppend(mark(.redact, CGRect(x: 0, y: 88, width: 900, height: 88)))
        reader.copyText(nil)
        for _ in 0..<200 where Library.pasteboard.changeCount == start { try? await Task.sleep(nanoseconds: 50_000_000) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)       // and whichever comes second
        let copied = Library.pasteboard.string(forType: .string) ?? ""
        check(copied.contains("Acme") && !copied.lowercased().contains("hunter"), "Copy Text pressed twice keeps the newer text", copied)
        reader.close()
    }

    // MARK: scrolling capture

    private static func scrolling() {
        check([1, 2, 7, 15, 16, 17, 33].allSatisfy { w in
            let s = Stitcher(); return s.add(noise(w, 200)) == 200 && s.add(noise(w, 200, seed: 9)) <= 0 && s.compose()?.width == w
        }, "very narrow areas don't crash")

        let tall = page((0..<70).map { "Row \($0) of a long page, item \($0 * 7919 % 10007)" }, width: 800, size: 30)
        let r = SelfTest.simulateScroll(tall)
        check(r.lost == 0 && r.different == 0, "a long page is put back together exactly", "lost \(r.lost), different \(r.different)")

        // Slow scrolling: one small strip per frame.
        let s = Stitcher(), src = page((0..<40).map { "Line \($0): \($0 * 6007 % 9973)" }, width: 400, size: 24), H = 400
        var off = 0
        while off <= 1200 { s.add(src.cropping(to: CGRect(x: 0, y: off, width: 400, height: H))!); off += 12 }
        let want = pixels(src.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 1200 + H))!)
        check(s.compose().map(pixels) == want, "slow scrolling loses nothing", "height \(s.totalHeight)")

        // At the limit, what's there so far is kept.
        let big = Stitcher(); off = 0
        let long = noise(3000, 4000)
        while !big.isFull, off < 60_000 {
            // Wraps around, so a 4,000 px image stands in for an endless page.
            let c = context(3000, 1000), y = off % 4000
            c.draw(long, in: CGRect(x: 0, y: 1000 - 4000 + y, width: 3000, height: 4000))
            if y > 3000 { c.draw(long, in: CGRect(x: 0, y: 1000 - 8000 + y, width: 3000, height: 4000)) }
            big.add(c.makeImage()!); off += 500
        }
        check(big.isFull && big.totalHeight > 20_000 && big.totalHeight * 3000 <= Stitcher.maxPixels && big.compose()?.height == big.totalHeight,
              "a page past the size limit keeps what fits", "height \(big.totalHeight)")
    }

    // MARK: area selection

    private static func selection() {
        let left = NSRect(x: 0, y: 0, width: 1000, height: 800), right = NSRect(x: 1000, y: 0, width: 1000, height: 800)
        let r = OverlayView.selection(from: NSPoint(x: 900, y: 100), to: NSPoint(x: 1300, y: 500), screens: [left, right])
        check(r == NSRect(x: 900, y: 100, width: 100, height: 400), "dragging onto another display stays on the first", "\(r)")
        let up = OverlayView.selection(from: NSPoint(x: 1200, y: 600), to: NSPoint(x: 1100, y: 300), screens: [left, right])
        check(up == NSRect(x: 1100, y: 300, width: 100, height: 300), "dragging up and left works", "\(up)")
    }

    // MARK: library

    private static func library() async {
        let fm = FileManager.default, db = DB.shared, folder = Settings.saveFolder
        let one = Library.shared.savePNG(solid(40, 30, 1, 0, 0), sourceApp: "Test", windowTitle: "", pxScale: 2)
        let two = Library.shared.savePNG(solid(40, 30, 0, 1, 0), sourceApp: "Test", windowTitle: "", pxScale: 1)
        check(one != nil && two != nil && one != two && one.flatMap { Library.load($0)?.pxScale } == 2 && two.flatMap { Library.load($0)?.pxScale } == 1,
              "two captures in the same second are both kept, each with its own scale")
        check((try? fm.contentsOfDirectory(atPath: folder.path).count) == 2, "saving leaves no half-written files behind")

        let mine = dir.appendingPathComponent("mine.txt"), theirs = folder.appendingPathComponent("Name.txt")
        try? Data("new".utf8).write(to: mine); try? Data("old".utf8).write(to: theirs)
        let placed = try? Library.place(mine, as: "Name.txt", in: folder)
        check(placed?.lastPathComponent == "Name (2).txt" && (try? String(contentsOf: theirs, encoding: .utf8)) == "old", "a file is never replaced")

        let locked = dir.appendingPathComponent("Locked", isDirectory: true)
        try? fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        Settings.saveFolder = locked
        let count = db.count()
        check(Library.shared.savePNG(solid(10, 10, 0, 0, 1), sourceApp: "", windowTitle: "") == nil && db.count() == count, "a folder that can't be written reports a failed save")
        Settings.saveFolder = folder

        // Search, edit, delete.
        let id = db.insert(path: "/nowhere/a.png", kind: "png", createdAt: Date(), width: 1, height: 1, bytes: 1)
        check(db.update(id, title: "Quarterly zebra", ocrText: "confidential walrus") && db.search("zebra").count == 1 && db.search("walr").count == 1, "titles and words can be searched")
        check(db.update(id, note: "n") && db.get(id)?.title == "Quarterly zebra", "changing a note keeps the title")
        check(db.markDeleted(id) && db.get(id) == nil && db.search("zebra").isEmpty && db.search("walrus").isEmpty, "a trashed capture can't be found")
        check(!db.update(id, ocrText: "late walrus") && db.search("walrus").isEmpty, "text recognition finishing late doesn't bring it back")
        check(!libraryFilesContain("walrus") && !libraryFilesContain("zebra"), "its words are gone from the library files on disk")
        let again = db.insert(path: "/nowhere/a.png", kind: "png", createdAt: Date(), width: 1, height: 1, bytes: 1)
        check(again > 0 && again != id, "a file put back is added as new")
        check(!db.update(999_999, title: "x"), "changing a capture that isn't there fails")

        legacyScrub()

        // A picture changed in another app.
        let pic = folder.appendingPathComponent("edited.png")
        writePNG(page(["Secret codeword pineapple"]), pic)
        Library.shared.importFolder()
        await readAll()
        let found = db.search("pineapple").count
        writePNG(page(["Nothing to see", "here any more"]), pic)
        Library.shared.importFolder()
        await readAll()
        check(found == 1 && db.search("pineapple").isEmpty && db.search("nothing").count == 1, "a picture edited elsewhere is read again and its old words forgotten", "found \(found)")

        // Changed again, and the new file happens to be exactly as big as the old one.
        if let id = db.known(pic.path)?.id {
            db.update(id, title: "Kept title", ocrText: "pineapple")
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: pic.path)
            Library.shared.importFolder()
            await readAll()
            check(db.search("pineapple").isEmpty && db.search("nothing").count == 1 && db.get(id)?.title == "Kept title",
                  "even when the edited picture has the same size, and its title stays")
            // Words read from the version before this one arrive late.
            let now = db.get(id)?.modified ?? 0
            check(now > 0 && !db.update(id, ocrText: "pineapple", ifModified: now - 60) && db.search("pineapple").isEmpty,
                  "words read from an older version of the file are dropped")
            // A library from before file dates were kept: note the date, don't read everything again.
            db.run("UPDATE captures SET modified=0 WHERE id=?", [id])
            db.update(id, ocrText: "tangerine")
            Library.shared.importFolder()
            check(db.search("tangerine").count == 1 && db.get(id)?.modified == now, "an older library isn't read all over again")
        } else { check(false, "the edited picture is in the library") }

        // Title saving switched off between taking a capture and saving it.
        Settings.storeWindowTitles = true
        Library.shared.savePNG(solid(20, 20, 0, 1, 1), sourceApp: "", windowTitle: "Wisteria")
        Settings.storeWindowTitles = false
        Library.shared.savePNG(solid(20, 20, 1, 1, 0), sourceApp: "", windowTitle: "Orchidcase")
        check(db.search("wisteria").count == 1 && db.search("orchidcase").isEmpty, "a window title isn't stored once you've turned that off")

        journal()

        // The folder is reached through a link, as when Pictures lives on another disk.
        let real = dir.appendingPathComponent("Disk", isDirectory: true), link = dir.appendingPathComponent("Linked", isDirectory: false)
        try? fm.createDirectory(at: real.appendingPathComponent("Shots"), withIntermediateDirectories: true)
        try? fm.createSymbolicLink(at: link, withDestinationURL: real)
        for through in [link.appendingPathComponent("Shots", isDirectory: true), link] {
            Settings.saveFolder = through
            let saved = Library.shared.savePNG(solid(20, 20, 0.5, 0, 1), sourceApp: "", windowTitle: "")
            let twice = Library.shared.importFolder()
            let other = through.appendingPathComponent("Café photo.png")
            writePNG(solid(20, 20, 0, 0.5, 1), other)
            let declined = Library.shared.importFolder(addNew: false), taken = Library.shared.importFolder(), again = Library.shared.importFolder()
            check(saved != nil && twice == 0 && declined == 0 && taken == 1 && again == 0 && db.search("café").contains { $0.path == other.path },
                  through == link ? "and so does a linked folder itself" : "a folder behind a link lists each capture once", "\(twice) \(declined) \(taken) \(again)")
            try? fm.removeItem(at: other)
        }
        Settings.saveFolder = folder
        await readAll()

        let broken = folder.appendingPathComponent("broken.png")
        try? Data("not a picture".utf8).write(to: broken)
        try? fm.createSymbolicLink(at: folder.appendingPathComponent("link.png"), withDestinationURL: pic)
        let added = Library.shared.importFolder()
        await readAll()
        check(added == 1 && db.pendingOCR(limit: 5).isEmpty, "links are skipped, and a broken picture doesn't hold up the rest", "added \(added)")

        check(Library.copyText("hello") && Library.pasteboard.string(forType: .string) == "hello"
              && Library.copyFile(pic) && !Library.copyFile(URL(fileURLWithPath: "/nowhere.png")), "copying reports whether it worked")
        let typed = Capture(id: 1, path: "/a.png", kind: "png", createdAt: Date(), width: 0, height: 0, bytes: 0, sourceApp: "", windowTitle: "",
                            title: "Plan", note: "", tags: "", ocrText: "", favorite: false)
        check(typed.spokenName == "Screenshot, Plan", "VoiceOver gets a name for each capture")
        check(!Settings.storeWindowTitles && Settings.confirmTrash, "window titles are off and Trash asks, unless you change it")
    }

    // MARK: library window

    private static func settle(_ model: LibraryModel, _ ready: () -> Bool) async {
        for _ in 0..<100 where !ready() { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    private static func libraryWindow() async {
        let one = Library.shared.savePNG(solid(60, 40, 0.9, 0.5, 0.2), sourceApp: "Notes", windowTitle: "")
        let two = Library.shared.savePNG(solid(60, 40, 0.2, 0.5, 0.9), sourceApp: "Mail", windowTitle: "")
        guard let a = one.flatMap({ DB.shared.known($0.path)?.id }), let b = two.flatMap({ DB.shared.known($0.path)?.id }) else { check(false, "captures are saved"); return }
        DB.shared.update(a, title: "Budget ocelot"); DB.shared.update(b, title: "Holiday plan")
        let model = LibraryModel()
        await settle(model) { model.items.count >= 2 }
        model.selection = b
        check(model.selected?.title == "Holiday plan", "the library lists and selects captures")
        // Type quickly: only the last search may win.
        model.query = "holiday"; model.reload(); model.query = "ocelot"; model.reload()
        await settle(model) { model.items.count == 1 }
        check(model.items.map(\.id) == [a], "the newest search wins")
        check(model.selection == nil, "when a search hides the selected capture, nothing else gets selected")
        model.query = ""; model.reload()
        await settle(model) { model.items.count > 1 }
        model.selection = a

        // A search that read the library just before an edit finishes just after it. Holding the main thread makes that certain.
        try? await Task.sleep(nanoseconds: 1_000_000_000)      // let the refreshes from saving finish
        DB.shared.update(a, note: "first"); model.reload()
        await settle(model) { model.selected?.note == "first" }
        model.reload()
        usleep(300_000)
        DB.shared.update(a, note: "second"); model.refresh(a)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let soon = model.selected?.note
        await settle(model) { false }
        check(soon == "second" && model.selected?.note == "second", "a slow search can't bring back a note you've changed", "\(soon ?? "nothing")")

        let shot = await draw(model)
        // The first tile's thumbnail: one of the two colors above, not the gray placeholder.
        var colored = false
        if let shot {
            let p = pixels(shot), s = shot.width / 1000, i = (175 * s * shot.width + 110 * s) * 4
            let c = [Int(p[i]), Int(p[i + 1]), Int(p[i + 2])]
            colored = (c.max()! - c.min()!) > 60
        }
        check(colored, "the library window draws, with thumbnails")
    }

    private static func draw(_ model: LibraryModel) async -> CGImage? {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: LibraryView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        guard let v = w.contentView else { return nil }
        for _ in 0..<20 { v.layoutSubtreeIfNeeded(); try? await Task.sleep(nanoseconds: 100_000_000) }
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep.cgImage
    }

    /// `--library-shot`: the library window on a temporary library with made-up captures.
    static func libraryShot() async -> CGImage? {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("shotski-shot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        Tools.useSandbox(dir)
        for (i, name) in ["Spring campaign", "Roast notes", "Shipping labels", "Team photo"].enumerated() {
            guard let u = Library.shared.savePNG(page([name, "Order \(1200 + i)", "Lumen Coffee"], width: 700), sourceApp: "Notes", windowTitle: ""),
                  let id = DB.shared.known(u.path)?.id else { return nil }
            DB.shared.update(id, title: name, tags: i % 2 == 0 ? "work" : nil, favorite: i == 1)
        }
        await readAll()
        let model = LibraryModel()
        await settle(model) { model.items.count == 4 }
        model.selection = model.items.first?.id
        return await draw(model)
    }

    private static func readAll() async {
        Library.shared.backfillOCR()
        for _ in 0..<600 where !DB.shared.pendingOCR(limit: 1).isEmpty { try? await Task.sleep(nanoseconds: 50_000_000) }
    }
    private static func libraryFilesContain(_ word: String) -> Bool {
        ["library.sqlite", "library.sqlite-wal"].contains { name in
            guard let d = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return false }
            return d.range(of: Data(word.utf8)) != nil
        }
    }

    /// Another program reading the library while a capture is trashed keeps its words in the journal. The next launch clears them.
    private static func journal() {
        let file = dir.appendingPathComponent("journal.sqlite"), wal = dir.appendingPathComponent("journal.sqlite-wal")
        func holds() -> Bool { (try? Data(contentsOf: wal))?.range(of: Data("cassowary".utf8)) != nil }
        let db = DB(path: file.path)
        let id = db.insert(path: "/nowhere/b.png", kind: "png", createdAt: Date(), width: 1, height: 1, bytes: 1)
        db.update(id, ocrText: "cassowary")
        var other: OpaquePointer?
        sqlite3_open(file.path, &other)
        sqlite3_exec(other, "BEGIN; SELECT count(*) FROM captures;", nil, nil, nil)
        db.markDeleted(id)
        let held = holds()
        sqlite3_exec(other, "COMMIT", nil, nil, nil); sqlite3_close(other)
        let next = DB(path: file.path)
        check(held && !holds() && next.search("cassowary").isEmpty, "words left in the journal by another reader go at the next launch", "held before: \(held)")
    }

    /// Older versions left the words of trashed captures in the library. Build one like that, then open it.
    private static func legacyScrub() {
        let old = dir.appendingPathComponent("old.sqlite")
        var h: OpaquePointer?
        sqlite3_open(old.path, &h)
        sqlite3_exec(h, """
            CREATE TABLE captures(id INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL, kind TEXT NOT NULL, created_at REAL NOT NULL, width INTEGER DEFAULT 0,
              height INTEGER DEFAULT 0, bytes INTEGER DEFAULT 0, source_app TEXT DEFAULT '', window_title TEXT DEFAULT '', title TEXT DEFAULT '',
              note TEXT DEFAULT '', tags TEXT DEFAULT '', ocr_text TEXT DEFAULT '', ocr_done INTEGER DEFAULT 0, favorite INTEGER DEFAULT 0,
              deleted INTEGER DEFAULT 0, ai_summary TEXT DEFAULT '', embedding BLOB);
            CREATE VIRTUAL TABLE captures_fts USING fts5(title, note, tags, ocr_text, source_app, window_title, file_name, tokenize='unicode61 remove_diacritics 2');
            INSERT INTO captures(id,path,kind,created_at,ocr_text,deleted) VALUES(1,'/gone.png','png',1,'rhinoceros',1),(2,'/kept.png','png',2,'flamingo',0);
            INSERT INTO captures_fts(rowid,ocr_text) VALUES(1,'rhinoceros'),(2,'flamingo');
            """, nil, nil, nil)
        sqlite3_close(h)
        let db = DB(path: old.path)
        let kept = db.search("flamingo").count, gone = db.search("rhinoceros").count
        let raw = (try? Data(contentsOf: old)) ?? Data()
        check(kept == 1 && gone == 0 && raw.range(of: Data("rhinoceros".utf8)) == nil && raw.range(of: Data("flamingo".utf8)) != nil,
              "opening an older library erases words left by trashed captures and keeps the rest")
    }

    // MARK: recording

    private static func frame(_ shade: Int, _ w: Int, _ h: Int, at t: Double) -> CMSampleBuffer {
        var p: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &p)
        CVPixelBufferLockBaseAddress(p!, [])
        memset(CVPixelBufferGetBaseAddress(p!)!, Int32(shade), CVPixelBufferGetBytesPerRow(p!) * h)
        CVPixelBufferUnlockBaseAddress(p!, [])
        var f: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: p!, formatDescriptionOut: &f)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: t, preferredTimescale: 600_000), decodeTimeStamp: .invalid)
        var s: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: p!, formatDescription: f!, sampleTiming: &timing, sampleBufferOut: &s)
        return s!
    }
    private static func tone(_ hz: Double, at t: Double, samples n: Int = 960) -> CMSampleBuffer {
        var a = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var f: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &a, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f)
        let d = (0..<n).flatMap { i -> [Float] in let v = Float(sin((t + Double(i) / 48000) * 2 * .pi * hz)) * 0.3; return [v, v] }
        var b: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 8, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: n * 8, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &b)
        CMBlockBufferReplaceDataBytes(with: d, blockBuffer: b!, offsetIntoDestination: 0, dataLength: n * 8)
        var s: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: b!, formatDescription: f!, sampleCount: n,
                                                             presentationTimeStamp: CMTime(seconds: t, preferredTimescale: 48000), packetDescriptions: nil, sampleBufferOut: &s)
        return s!
    }

    /// Records a made-up screen. Pictures arrive only at `times`, the way macOS sends them: none while nothing moves.
    private static func record(_ times: [Double], length: Double, sound: Bool, finish: Bool = true, stopClock: Double = 0) async -> (url: URL, ok: Bool) {
        try? FileManager.default.createDirectory(at: Recorder.workDir, withIntermediateDirectories: true)
        // The name of a process that can't be running, so the recovery test picks it up.
        let url = Recorder.workDir.appendingPathComponent("99999999-\(UUID().uuidString).mov")
        guard let m = try? MovieWriter(url: url, width: 320, height: 200, fps: 30, bitrate: 4_000_000, system: sound, micChannels: sound ? 1 : nil) else { return (url, false) }
        let base = 1000.25, began = Date()
        var ok = true, next = 0, t = 0.0
        while t < length {
            while next < times.count, times[next] <= t {
                ok = m.append(frame(40 + next * 13 % 200, 320, 200, at: base + times[next]), .video) && ok; next += 1
            }
            if sound {
                ok = m.append(tone(440, at: base + t), .system) && ok
                ok = m.append(tone(660, at: base + t), .mic) && ok
            }
            t += 0.02
            let ahead = t / 2 - Date().timeIntervalSince(began)      // twice real speed
            if ahead > 0 { try? await Task.sleep(nanoseconds: UInt64(ahead * 1e9)) }
        }
        guard finish else {
            crashed.append(m)       // never finished, as if Shotski had been killed
            try? await Task.sleep(nanoseconds: 500_000_000)
            return (url, ok)
        }
        let done = await withCheckedContinuation { c in
            m.finish(at: CMTime(seconds: base + length + stopClock, preferredTimescale: 600_000), atMost: length + 5) { c.resume(returning: $0) }
        }
        return (url, ok && done)
    }
    private static var crashed: [MovieWriter] = []

    /// Overwrites the stored pictures between two times. Returns how many bytes were hit.
    private static func damage(_ url: URL, from: Double, to: Double) async -> Int {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let start = try? await track.load(.timeRange).start.seconds,
              let cursor = track.makeSampleCursor(presentationTimeStamp: CMTime(seconds: start + from, preferredTimescale: 600)),
              let file = try? FileHandle(forUpdating: url) else { return 0 }
        defer { try? file.close() }
        var hit = 0
        while cursor.presentationTimeStamp.seconds < start + to {
            let r = cursor.currentSampleStorageRange
            guard r.offset >= 0, r.length > 0 else { return hit }
            try? file.seek(toOffset: UInt64(r.offset)); try? file.write(contentsOf: Data(repeating: 0xFF, count: Int(r.length)))
            hit += Int(r.length)
            if cursor.stepInDecodeOrder(byCount: 1) != 1 { break }
        }
        return hit
    }

    private static func tracks(_ url: URL, _ type: AVMediaType) async -> [Double] {
        var out: [Double] = []
        for t in (try? await AVURLAsset(url: url).loadTracks(withMediaType: type)) ?? [] { out.append(((try? await t.load(.timeRange).duration.seconds) ?? 0)) }
        return out
    }
    private static func near(_ a: Double?, _ b: Double, _ by: Double = 0.1) -> Bool { a.map { abs($0 - b) <= by } ?? false }

    private static func recording() async {
        let fm = FileManager.default, out = dir.appendingPathComponent("Out", isDirectory: true)

        // Moves for a second, then nothing changes until Stop.
        let still = await record((0..<30).map { Double($0) / 30 }, length: 6, sound: false)
        let length = await tracks(still.url, .video).first
        check(still.ok && near(length, 6), "a recording that ends on a still screen keeps its full length", "\(length ?? 0)s of 6")

        let talk = await record((0..<30).map { Double($0) / 30 }, length: 5, sound: true)
        let talkVideo = await tracks(talk.url, .video).first
        check(talk.ok && near(talkVideo, 5), "and so does one where you keep talking over it", "\(talkVideo ?? 0)s of 5")
        try? fm.removeItem(at: talk.url)

        let odd = await record((0..<30).map { Double($0) / 30 }, length: 2, sound: false, stopClock: 90_000)
        let oddVideo = await tracks(odd.url, .video).first
        check(odd.ok && near(oddVideo, 1), "a wrong clock can't add hours of still picture", "\(oddVideo ?? 0)s")
        try? fm.removeItem(at: odd.url)

        // Uneven frames with both sounds: the case that broke writing in pieces.
        var times: [Double] = [], t = 0.0, k = 0
        while t < 12 { times.append(t); k += 1; t += k % 17 == 0 ? 1.7 : 0.0333 + Double(k % 5) * 0.0017 }
        let both = await record(times, length: 12, sound: true)
        let bothSound = await tracks(both.url, .audio)
        check(both.ok && bothSound.count == 2 && bothSound.allSatisfy { near($0, 12) }, "uneven frames with mic and computer sound record to the end", "\(both.ok) \(bothSound)")

        let mixed = try? await MovieExport.save(both.url, gif: false, mixSound: true, gifWidth: 0, to: out)
        let v = await tracks(mixed?.url ?? out, .video), a = await tracks(mixed?.url ?? out, .audio)
        check(mixed?.kind == "mp4" && mixed?.note == nil && mixed?.url.pathExtension == "mp4" && near(v.first, 12) && a.count == 1 && near(a.first, 12),
              "mic and computer sound are mixed into one track", "video \(v) sound \(a) \(mixed?.note ?? "")")
        if let u = mixed?.url {
            let low = await loudness(u, hz: 440), high = await loudness(u, hz: 660), other = await loudness(u, hz: 1000)
            check(low > other * 10 && high > other * 10, "both sounds can be heard in it", "440: \(low) 660: \(high) other: \(other)")
            check(((try? Data(contentsOf: u))?.range(of: Data("moof".utf8))) == nil, "the saved MP4 is an ordinary one")
        }
        check(!fm.fileExists(atPath: both.url.path), "the working file is cleaned up after saving")

        // GIF: real speed, moving pictures, real size.
        let gif = try? await MovieExport.save(still.url, gif: true, mixSound: false, gifWidth: 160, to: out)
        let src = gif.flatMap { CGImageSourceCreateWithURL($0.url as CFURL, nil) }
        let n = src.map(CGImageSourceGetCount) ?? 0
        var total = 0.0
        for i in 0..<n {
            let p = CGImageSourceCopyPropertiesAtIndex(src!, i, nil) as? [CFString: Any]
            let g = p?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            total += g?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0
        }
        let shades = Set((0..<min(n, 12)).compactMap { i in CGImageSourceCreateImageAtIndex(src!, i, nil).map { pixels($0)[0] } })
        check(gif?.kind == "gif" && near(total, 6), "a GIF plays at real speed", "\(n) frames, \(total)s")
        check(shades.count > 5, "a GIF's frames really change", "\(shades.count) different")
        check(gif.flatMap { Library.pixelSize($0.url) }.map { $0 == (160, 100) } ?? false, "a GIF is scaled to the width you picked")
        let sum = (0..<150).reduce(0.0) { $0 + MovieExport.gifDelay(frame: $1, fps: 15) }
        check(abs(sum - 10) < 0.0001, "GIF timing doesn't drift", "\(sum)")

        // Two seconds of the video can't be read. The GIF would stand still there, and the video is deleted after it.
        let damaged = await record((0..<900).map { Double($0) / 30 }, length: 30, sound: false)
        let hit = await damage(damaged.url, from: 10, to: 12)
        let partly = try? await MovieExport.save(damaged.url, gif: true, mixSound: false, gifWidth: 160, to: out)
        check(hit > 0 && partly?.kind == "mp4", "a GIF that would freeze for seconds is saved as a video instead", "\(hit) bytes damaged, \(partly?.kind ?? "nothing")")

        // Saving to a folder that can't be written must not lose the recording.
        let locked = dir.appendingPathComponent("Locked", isDirectory: true)
        let safe = await record([0, 0.5], length: 1, sound: false)
        try? fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        let refused = try? await MovieExport.save(safe.url, gif: false, mixSound: false, gifWidth: 0, to: locked)
        let stillThere = await MovieExport.seconds(safe.url)
        check(refused == nil && stillThere > 0.9, "a recording that can't be saved is kept", "\(stillThere)s")

        // Killed in the middle: recovered on the next launch, along with the one that couldn't be saved.
        let killed = await record(times, length: 9, sound: true, finish: false)
        let junk = Recorder.workDir.appendingPathComponent("99999999-junk.mov")
        try? Data("junk".utf8).write(to: junk)
        let unreadable = Recorder.workDir.appendingPathComponent("99999999-big.mov")
        try? Data(repeating: 7, count: 1_000_000).write(to: unreadable)
        let running = Recorder.workDir.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-live.mov")
        try? Data("live".utf8).write(to: running)
        let had = DB.shared.count(), recovered = await Recorder.recoverLeftovers()
        let video = DB.shared.search("", filter: .videos)
        var longest = 0.0
        for c in video { longest = max(longest, await MovieExport.seconds(c.url)) }
        check(killed.ok && recovered == 2 && DB.shared.count() == had + 2 && longest > 5, "a recording cut off by a crash is recovered", "recovered \(recovered), \(longest)s of 9")
        check(!fm.fileExists(atPath: junk.path) && fm.fileExists(atPath: running.path), "recovery clears junk and leaves a running recording alone")
        let left = (try? fm.contentsOfDirectory(at: Recorder.workDir, includingPropertiesForKeys: nil)) ?? []
        let kept = left.filter { Library.shared.fileSize($0) == 1_000_000 }
        let second = await Recorder.recoverLeftovers()
        check(kept.count == 1 && second == 0 && fm.fileExists(atPath: kept[0].path), "a recording that can't be read is kept through every launch, not deleted", "\(kept.count) left")

        check(Recorder.bitrate(width: 5120, height: 2880, fps: 60, quality: .best) <= 60_000_000, "bitrate is capped")
        let empty = dir.appendingPathComponent("empty.mov")
        if let m = try? MovieWriter(url: empty, width: 320, height: 200, fps: 30, bitrate: 1_000_000, system: false, micChannels: nil) {
            let ok = await withCheckedContinuation { c in m.finish(at: .zero) { c.resume(returning: $0) } }
            check(!ok, "stopping before the first picture reports nothing recorded")
        } else { check(false, "the writer starts") }
    }

    /// How strong one pitch is in a file's sound (Goertzel).
    private static func loudness(_ url: URL, hz: Double) async -> Double {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let r = try? AVAssetReader(asset: asset) else { return 0 }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        r.add(o); r.startReading()
        var s: [Int16] = []
        while s.count < 96_000, let sb = o.copyNextSampleBuffer(), let b = CMSampleBufferGetDataBuffer(sb) {
            var part = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(b) / 2)
            CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: part.count * 2, destination: &part)
            s += part
        }
        r.cancelReading()
        let c = 2 * cos(2 * .pi * hz / 48000); var a = 0.0, b = 0.0
        for x in s.dropFirst(24_000).prefix(48_000) { let n = Double(x) / 32768 + c * a - b; b = a; a = n }
        return sqrt(max(a * a + b * b - c * a * b, 0))
    }
}
#endif

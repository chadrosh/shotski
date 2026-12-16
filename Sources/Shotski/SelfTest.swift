#if !SHOTSKI_APP      // test code; build.sh leaves it out of Shotski.app
import AppKit
import ImageIO

/// Command-line checks for the bare SwiftPM binary (`.build/release/Shotski`). They are not built into Shotski.app.
/// Every one exits 0 only if it worked, 1 if it failed, and 64 if it was called wrongly.
///
///     --regressions                        the automated tests, on made-up data in a temporary folder
///     --selftest in.png out.png            one of every mark
///     --text-styles in.png out.png         every text effect
///     --stitch tall.png out.png            a simulated scrolling capture
///     --gif in.mp4 out.gif                 video to GIF
///     --demo out.gif                       the editor marking up a made-up screenshot
///     --editor-shot in.png out.png [text]  the editor window, drawn offscreen
///     --library-shot out.png               the library window, with made-up captures
///     --screens                            the displays macOS reports
///     --grab x y w h out.png               takes a real screenshot (needs Screen Recording)
///     --rec x y w h seconds gif|mp4|mp4sound   a real recording, saved to your library
enum SelfTest {
    /// Handled later by AppDelegate: these open real windows on your real library.
    private static let windowFlags = ["--library", "--scrolltest", "--setup-test", "--open-dropdown", "--recents", "--edit"]

    static func usage(_ message: String) -> Never {
        FileHandle.standardError.write(Data("\(message)\n".utf8)); exit(64)
    }
    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("\(message)\n".utf8)); exit(1)
    }
    /// The `count` values after a flag.
    private static func values(_ args: [String], after i: Int, count: Int) -> [String] {
        guard args.count > i + count else { usage("\(args[i]) needs \(count) value\(count == 1 ? "" : "s")") }
        return Array(args[(i + 1)...(i + count)])
    }
    static func numbers(_ args: [String], after i: Int, count: Int) -> [Double] {
        let n = values(args, after: i, count: count).compactMap { Double($0) }.filter(\.isFinite)
        guard n.count == count else { usage("\(args[i]) needs \(count) numbers") }
        return n
    }
    private static func area(_ args: [String], after i: Int) -> NSRect {
        let n = numbers(args, after: i, count: 4)
        guard n[2] > 0, n[3] > 0 else { usage("\(args[i]): width and height must be more than 0") }
        return NSRect(x: n[0], y: n[1], width: n[2], height: n[3])
    }
    private static func read(_ path: String) -> CGImage {
        guard let f = Library.load(URL(fileURLWithPath: path)) else { fail("can't read \(path)") }
        return f.image
    }
    private static func write(_ img: CGImage, _ path: String) {
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { fail("can't write \(path)") }
        CGImageDestinationAddImage(d, img, nil)
        guard CGImageDestinationFinalize(d) else { fail("can't write \(path)") }
    }

    /// Runs the check named on the command line. True means it's still working and needs the run loop;
    /// false means no check was asked for.
    static func run(_ args: [String]) -> Bool {
        guard let i = args.indices.dropFirst().first(where: { args[$0].hasPrefix("--") }) else { return false }
        switch args[i] {
        case let f where windowFlags.contains(f): return false
        case "--regressions":
            Task { @MainActor in exit(await Regressions.run() ? 0 : 1) }
        case "--selftest":
            let v = values(args, after: i, count: 2); run(input: v[0], output: v[1]); exit(0)
        case "--text-styles":
            let v = values(args, after: i, count: 2); textStyles(input: v[0], output: v[1]); exit(0)
        case "--stitch":
            let v = values(args, after: i, count: 2); stitch(input: v[0], output: v[1])
        case "--gif":
            let v = values(args, after: i, count: 2)
            guard FileManager.default.fileExists(atPath: v[0]) else { fail("can't read \(v[0])") }
            Task {
                let ok = await MovieExport.makeGIF(from: URL(fileURLWithPath: v[0]), to: URL(fileURLWithPath: v[1]), fps: Settings.gifFPS, maxWidth: 1200)
                print("gif \(ok)"); exit(ok ? 0 : 1)
            }
        case "--demo":
            let v = values(args, after: i, count: 1)
            DispatchQueue.main.async { Demo.run(out: v[0]) }
        case "--editor-shot":
            let v = values(args, after: i, count: 2)
            DispatchQueue.main.async { editorShot(input: v[0], output: v[1], text: args.contains("text")) }
        case "--library-shot":
            let v = values(args, after: i, count: 1)
            Task { @MainActor in
                guard let img = await Regressions.libraryShot() else { fail("can't draw the library") }
                write(img, v[0]); print("wrote library shot"); exit(0)
            }
        case "--screens":
            for s in NSScreen.screens { print("screen \(s.frame) scale \(s.backingScaleFactor)") }
            exit(0)
        case "--grab":
            let r = area(args, after: i), out = values(args, after: i, count: 5)[4]
            Task {
                do { let (img, scale) = try await Grabber.area(r); write(img, out); print("grab ok \(img.width)x\(img.height) scale \(scale)"); exit(0) }
                catch { fail("grab failed: \(error)") }
            }
        case "--rec":
            let r = area(args, after: i), seconds = numbers(args, after: i, count: 5)[4], kind = values(args, after: i, count: 6)[5]
            guard seconds > 0, seconds <= 600 else { usage("--rec: seconds must be between 0 and 600") }
            guard ["gif", "mp4", "mp4sound"].contains(kind) else { usage("--rec: the last value is gif, mp4 or mp4sound") }
            Task { @MainActor in
                do {
                    try await Recorder.shared.start(rect: r, gif: kind == "gif", sourceApp: "test", windowTitle: "", systemAudio: kind == "mp4sound")
                    print("recording…")
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                    Recorder.shared.stop()
                    while Recorder.shared.isBusy { try await Task.sleep(nanoseconds: 50_000_000) }
                    guard let url = Recorder.shared.lastSaved else { fail("nothing was saved") }
                    print("saved \(url.path)"); exit(0)
                } catch { fail("rec failed: \(error)") }
            }
        default:
            // Never fall through to the real app because of a typo.
            usage("unknown option \(args[i])")
        }
        return true
    }

    private static func run(input: String, output: String) {
        let img = read(input)
        let W = CGFloat(img.width), H = CGFloat(img.height), s: CGFloat = 2
        func a(_ t: Tool, _ c: Int, _ pts: [CGPoint]) -> Annotation {
            let x = Annotation(tool: t, color: palette[c], start: pts[0], size: 1)
            x.points = pts; return x
        }
        var list: [Annotation] = []
        list.append(a(.arrow, 0, [CGPoint(x: W * 0.1, y: H * 0.8), CGPoint(x: W * 0.35, y: H * 0.55)]))
        list.append(a(.rect, 4, [CGPoint(x: W * 0.4, y: H * 0.1), CGPoint(x: W * 0.7, y: H * 0.3)]))
        list.append(a(.highlight, 2, [CGPoint(x: W * 0.05, y: H * 0.1), CGPoint(x: W * 0.35, y: H * 0.16)]))
        list.append(a(.blur, 0, [CGPoint(x: W * 0.72, y: H * 0.5), CGPoint(x: W * 0.95, y: H * 0.7)]))
        list.append(a(.pen, 3, (0..<40).map { i in CGPoint(x: W * 0.5 + CGFloat(i) * 6, y: H * 0.85 + sin(CGFloat(i) / 3) * 30) }))
        let n1 = a(.number, 0, [CGPoint(x: W * 0.45, y: H * 0.45)]); n1.number = 1; list.append(n1)
        let n2 = a(.number, 4, [CGPoint(x: W * 0.55, y: H * 0.45)]); n2.number = 2; list.append(n2)
        list.append(a(.ellipse, 3, [CGPoint(x: W * 0.05, y: H * 0.2), CGPoint(x: W * 0.25, y: H * 0.35)]))
        list.append(a(.line, 5, [CGPoint(x: W * 0.6, y: H * 0.05), CGPoint(x: W * 0.95, y: H * 0.05)]))
        list.append(a(.redact, 0, [CGPoint(x: W * 0.72, y: H * 0.3), CGPoint(x: W * 0.9, y: H * 0.38)]))
        list.append(a(.spotlight, 0, [CGPoint(x: W * 0.38, y: H * 0.38), CGPoint(x: W * 0.62, y: H * 0.52)]))
        let t = a(.text, 0, [CGPoint(x: W * 0.1, y: H * 0.4)]); t.text = "Look here — 74% lift"; list.append(t)
        guard let out = Renderer.render(image: img, annotations: list, pxScale: s, crop: CGRect(x: 0, y: 0, width: W * 0.97, height: H * 0.97)) else { fail("render failed") }
        write(out, output)
        print("wrote \(output) \(out.width)x\(out.height)")
    }
}

extension SelfTest {
    /// `--text-styles in.png out.png`: every text effect and a few fonts, drawn on a real image.
    private static func textStyles(input: String, output: String) {
        let img = read(input)
        let W = CGFloat(img.width), H = CGFloat(img.height)
        var list: [Annotation] = []
        let rows: [(String, CGFloat, Bool, Bool, TextEffect, Int)] = [
            ("Helvetica Neue", 28, true, false, .outline, 0), ("Avenir Next", 28, true, false, .box, 0),
            ("Georgia", 28, false, true, .shadow, 7), ("Marker Felt", 32, false, false, .outline, 4),
            ("Menlo", 22, false, false, .box, 7), ("SF Pro", 40, true, false, .plain, 0),
            ("Impact", 36, false, false, .outline, 2), ("Futura", 24, true, true, .box, 4),
        ]
        for (i, r) in rows.enumerated() {
            let a = Annotation(tool: .text, color: palette[r.5], start: CGPoint(x: W * (i % 2 == 0 ? 0.04 : 0.52), y: H * (0.06 + 0.22 * CGFloat(i / 2))), size: 1)
            a.style = TextStyle(family: r.0, pt: r.1, bold: r.2, italic: r.3, effect: r.4)
            a.text = "\(r.0) · \(r.4.label)" + (i == 7 ? "\nsecond line" : "")
            list.append(a)
        }
        guard let out = Renderer.render(image: img, annotations: list, pxScale: 2, crop: nil) else { fail("render failed") }
        write(out, output)
        print("wrote \(output)")
    }

    private static func editorShot(input: String, output: String, text: Bool) {
        let c = EditorWindowController(image: read(input), pxScale: 2, sourceApp: "", windowTitle: "")
        if text { c.setTool(.text) }
        guard let v = c.window?.contentView else { fail("no editor window") }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { fail("can't draw the editor") }
        v.cacheDisplay(in: v.bounds, to: rep)
        write(rep.cgImage!, output)
        print("wrote editor shot \(Int(v.bounds.width))x\(Int(v.bounds.height))"); exit(0)
    }

    /// Scrolls through a tall image the way LinkedIn would: fixed top bar, fixed side columns, only the middle column moves.
    /// Returns the stitched image, the frames that couldn't be lined up, and the pixels that differ from the original.
    static func simulateScroll(_ tall: CGImage, viewHeight H: Int = 900) -> (image: CGImage?, lost: Int, different: Int) {
        let W = tall.width, header = 60
        let x0 = W / 4, x1 = W * 7 / 10              // the scrolling column
        let view = H - header
        let side = tall.cropping(to: CGRect(x: 0, y: 0, width: W, height: H))!   // fixed sidebars come from the top of the page
        func context(_ w: Int, _ h: Int) -> CGContext {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        func frame(_ off: Int) -> CGImage {
            let c = context(W, H)
            c.draw(side, in: CGRect(x: 0, y: 0, width: W, height: H))
            let col = tall.cropping(to: CGRect(x: x0, y: header + off, width: x1 - x0, height: view))!
            c.draw(col, in: CGRect(x: x0, y: 0, width: x1 - x0, height: view))
            if off > 0 {   // a sticky bar that shows up once you start scrolling (like Wikipedia)
                c.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.5, alpha: 1))
                c.fill(CGRect(x: 0, y: view - 50, width: W, height: 50))
            }
            return c.makeImage()!
        }
        let st = Stitcher(), maxOff = tall.height - H
        let steps = [0, 0, 300, 361, 190, 340, 333, 280, 355].map { $0 * H / 900 }
        var off = 0, k = 0, lost = 0
        while true {
            off = min(off + steps[k % steps.count], maxOff); k += 1
            if st.add(frame(off)) < 0 { lost += 1 }
            if off == maxOff { _ = st.add(frame(off)); break }
        }
        guard let out = st.compose(), out.width == W, out.height == tall.height else { return (st.compose(), lost, -1) }
        func raw(_ img: CGImage) -> [UInt8] {
            let c = context(W, img.height)
            c.draw(img, in: CGRect(x: 0, y: 0, width: W, height: img.height))
            return Array(UnsafeRawBufferPointer(start: c.data!, count: W * img.height * 4))
        }
        let A = raw(tall), B = raw(out)
        var bad = 0
        for y in header..<tall.height { for x in x0..<x1 { let p = (y * W + x) * 4; if abs(Int(A[p]) - Int(B[p])) > 8 { bad += 1 } } }
        return (out, lost, bad)
    }

    private static func stitch(input: String, output: String) -> Never {
        let tall = read(input)
        guard tall.height > 1000, tall.width >= 160 else { fail("--stitch needs an image at least 160 wide and 1000 tall") }
        let r = simulateScroll(tall)
        guard let out = r.image else { fail("nothing was stitched") }
        write(out, output)
        print("stitched \(out.width)x\(out.height) expected height \(tall.height), lost frames: \(r.lost)")
        print("scrolling column pixels differing: \(r.different)")
        exit(r.different == 0 ? 0 : 1)
    }
}
#endif

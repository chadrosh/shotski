import AppKit
import ImageIO

/// `Shotski --selftest in.png out.png` draws one of every mark onto an image, for checking the renderer.
enum SelfTest {
    static func run(input: String, output: String) {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: input) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("can't read"); return }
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
        guard let out = Renderer.render(image: img, annotations: list, pxScale: s, crop: CGRect(x: 0, y: 0, width: W * 0.97, height: H * 0.97)),
              let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: output) as CFURL, "public.png" as CFString, 1, nil) else { print("render failed"); return }
        CGImageDestinationAddImage(d, out, nil); CGImageDestinationFinalize(d)
        print("wrote \(output) \(out.width)x\(out.height)")
    }
}

extension SelfTest {
    /// `--text-styles in.png out.png`: every text effect and a few fonts, drawn on a real image.
    static func textStyles(input: String, output: String) {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: input) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("can't read"); return }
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
        guard let out = Renderer.render(image: img, annotations: list, pxScale: 2, crop: nil),
              let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: output) as CFURL, "public.png" as CFString, 1, nil) else { print("render failed"); return }
        CGImageDestinationAddImage(d, out, nil); CGImageDestinationFinalize(d)
        print("wrote \(output)")
    }

    /// `--grab x y w h out.png` (Cocoa global rect) and `--gif in.mp4 out.gif`, for testing capture code from a shell.
    static func runAsync(_ args: [String]) -> Bool {
        func save(_ img: CGImage, _ path: String) {
            let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
        }
        if let i = args.firstIndex(of: "--stitch"), args.count > i + 2 {
        // Simulated LinkedIn-style scroll: fixed top bar, fixed side columns, only the middle column scrolls.
        let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil)!
        let tall = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let W = tall.width, H = 900, header = 60
        let x0 = W / 4, x1 = W * 7 / 10              // the scrolling column
        let view = H - header
        let side = tall.cropping(to: CGRect(x: 0, y: 0, width: W, height: H))!   // fixed sidebars come from the top of the page
        func frame(_ off: Int) -> CGImage {
            let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(side, in: CGRect(x: 0, y: 0, width: W, height: H))
            let col = tall.cropping(to: CGRect(x: x0, y: header + off, width: x1 - x0, height: view))!
            c.draw(col, in: CGRect(x: x0, y: 0, width: x1 - x0, height: view))
            if off > 0 {   // a sticky bar that shows up once you start scrolling (like Wikipedia)
                c.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.5, alpha: 1))
                c.fill(CGRect(x: 0, y: view - 50, width: W, height: 50))
            }
            return c.makeImage()!
        }
        let st = Stitcher()
        let maxOff = tall.height - header - view
        var off = 0; let steps = [0, 0, 300, 361, 190, 340, 333, 280, 355]
        var k = 0
        while true {
            off = min(off + steps[k % steps.count], maxOff); k += 1
            let r = st.add(frame(off))
            if r < 0 { print("off \(off) LOST") }
            if off == maxOff { _ = st.add(frame(off)); break }
        }
        let out = st.compose()!
        print("stitched \(out.width)x\(out.height) expected height \(tall.height)")
        try? NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[i + 2]))
        // Compare the scrolling column against the original page.
        func raw(_ img: CGImage) -> [UInt8] { var b = [UInt8](repeating: 0, count: img.width * img.height * 4); let c = CGContext(data: &b, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height)); return b }
        if out.height == tall.height {
            let A = raw(tall), B = raw(out); var bad = 0, n = 0
            for y in header..<tall.height { for x in x0..<x1 { let p = (y * W + x) * 4; n += 1; if abs(Int(A[p]) - Int(B[p])) > 8 { bad += 1 } } }
            print("scrolling column pixels differing: \(bad) of \(n)")
        }
        exit(0)
    }
    if let i = args.firstIndex(of: "--grab") {
            let n = args[(i + 1)...(i + 4)].compactMap { Double($0) }
            let r = NSRect(x: n[0], y: n[1], width: n[2], height: n[3]); let out = args[i + 5]
            Task {
                do { let img = try await Grabber.area(r); save(img, out); print("grab ok \(img.width)x\(img.height)") }
                catch { print("grab failed: \(error)") }
                exit(0)
            }
            return true
        }
        if let i = args.firstIndex(of: "--gif") {
            Task {
                let ok = await Recorder.makeGIF(from: URL(fileURLWithPath: args[i + 1]), to: URL(fileURLWithPath: args[i + 2]), fps: 12, maxWidth: 1200)
                print("gif \(ok)"); exit(0)
            }
            return true
        }
        if let i = args.firstIndex(of: "--rec") {
            // --rec x y w h seconds gif|mp4
            let n = args[(i + 1)...(i + 5)].compactMap { Double($0) }
            let r = NSRect(x: n[0], y: n[1], width: n[2], height: n[3]); let gif = args[i + 6] == "gif"
            let sys = args[i + 6] == "mp4sound" || args[i + 6] == "dual"
            Task { @MainActor in
                do {
                    try await Recorder.shared.start(rect: r, gif: gif, sourceApp: "test", windowTitle: "", systemAudio: sys)
                    print("recording…")
                    try await Task.sleep(nanoseconds: UInt64(n[4] * 1e9))
                    Recorder.shared.stop()
                    print("stop called")
                } catch { print("rec failed: \(error)"); exit(1) }
            }
            return true
        }
        if let i = args.firstIndex(of: "--demo"), args.count > i + 1 {
            DispatchQueue.main.async { Demo.run(out: args[i + 1]) }
            return true
        }
        if let i = args.firstIndex(of: "--editor-shot") {
            // Renders the editor window offscreen: --editor-shot in.png out.png
            DispatchQueue.main.async {
                guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil),
                      let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { exit(1) }
                let c = EditorWindowController(image: img, pxScale: 2, sourceApp: "", windowTitle: "")
                if args.contains("text") { c.setTool(.text) }
                guard let v = c.window?.contentView else { exit(1) }
                v.layoutSubtreeIfNeeded()
                let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 2]))
                print("wrote editor shot \(Int(v.bounds.width))x\(Int(v.bounds.height))"); exit(0)
            }
            return true
        }
        if let i = args.firstIndex(of: "--screens") {
            _ = i
            for s in NSScreen.screens { print("screen \(s.frame) scale \(s.backingScaleFactor)") }
            exit(0)
        }
        return false
    }
}

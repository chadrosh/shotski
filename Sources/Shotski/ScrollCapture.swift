import AppKit
import ApplicationServices

// MARK: - Stitcher

/// Joins frames of a scrolling area into one tall image.
/// The frame is split into vertical bands. Only bands that scroll decide how far the page moved,
/// so a page with fixed side columns (LinkedIn, docs sites) still lines up. Bands that stay put
/// are filled with the page background in the added strips instead of repeating.
/// Rows that never move (a sticky header or footer) are kept once.
final class Stitcher {
    static let bandCount = 16
    private(set) var width = 0, height = 0
    private var first: CGImage?
    private var last: CGImage?
    private var prev: [[UInt64]] = []        // [band][row]
    private var prevRow: [UInt64] = []       // whole-row hash
    private var footer = -1
    private var bands: [Range<Int>] = []
    private var prevBuf: [UInt8] = []
    private var pieces: [(img: CGImage, rows: Int, moving: [Bool])] = []   // only the new rows; moving: per pixel column
    /// The image is as big as we'll make it. What's captured so far is fine.
    private(set) var isFull = false
    static let maxPixels = 75_000_000          // about 300 MB while stitching; reaches maxHeight up to 3,000 px wide
    static let maxPieces = 4000
    private(set) var totalHeight = 0
    private(set) var lastShift = 0

    /// Adds a frame. Returns new rows added: 0 = nothing moved, -1 = couldn't line it up (scrolled too far).
    @discardableResult
    func add(_ img: CGImage) -> Int {
        if first == nil {
            width = img.width; height = img.height
            let n = min(Stitcher.bandCount, max(width, 1)), bw = width / n      // never more bands than pixels
            bands = (0..<n).map { i in i * bw ..< (i == n - 1 ? width : (i + 1) * bw) }
        }
        guard img.width == width, img.height == height,
              let (cur, curRow, buf) = Stitcher.hashes(img, bands: bands) else { return -1 }
        guard first != nil else {
            first = img; last = img; prev = cur; prevRow = curRow; prevBuf = buf; totalHeight = height
            return height
        }
        let h = height
        var top = 0; while top < h && curRow[top] == prevRow[top] { top += 1 }
        if top == h { return 0 }
        var bottom = 0; while bottom < h - top && curRow[h - 1 - bottom] == prevRow[h - 1 - bottom] { bottom += 1 }
        top = min(top, h / 3); bottom = min(bottom, h / 3)
        if footer < 0 { footer = bottom }
        let lo = top, hi = h - footer
        guard hi - lo > 40 else { return -1 }

        // Each band votes for a shift; the most common wins.
        var votes: [Int: Int] = [:]
        for b in 0..<bands.count {
            if let sh = Stitcher.findShift(prev: prev[b], cur: cur[b], lo: lo, hi: hi) { votes[sh, default: 0] += 1 }
        }
        guard let best = votes.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) })?.key else {
            // No band moved in a way we could match: either nothing scrolled (only animations) or it jumped too far.
            let anyMoved = (0..<bands.count).contains { b in (lo..<hi).contains { cur[b][$0] != prev[b][$0] } }
            return anyMoved ? -1 : 0
        }
        // A band is "moving" if its rows agree with that shift (blank bands agree too, harmlessly).
        var moving = [Bool](repeating: false, count: width)
        for (b, r) in bands.enumerated() {
            if Stitcher.agrees(prev: prev[b], cur: cur[b], shift: best, lo: lo, hi: hi) {
                for x in r { moving[x] = true }
            } else {
                // Band straddles a scrolling edge: decide column by column.
                for x in r { moving[x] = columnAgrees(x, cur: buf, shift: best, lo: lo, hi: hi) }
            }
        }
        guard (totalHeight + best) * width <= Stitcher.maxPixels, pieces.count < Stitcher.maxPieces else { isFull = true; return 0 }
        // Keep only the new rows. A plain crop would hold on to the whole frame, and slow scrolling makes thousands.
        guard let strip = Stitcher.copyRows(img, y: hi - best, rows: best) else { isFull = true; return 0 }
        pieces.append((strip, best, moving))
        totalHeight += best
        lastShift = best
        last = img; prev = cur; prevRow = curRow; prevBuf = buf
        return best
    }

    private static func copyRows(_ img: CGImage, y: Int, rows: Int) -> CGImage? {
        guard let part = img.cropping(to: CGRect(x: 0, y: y, width: img.width, height: rows)),
              let ctx = CGContext(data: nil, width: img.width, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: img.width, height: rows))
        return ctx.makeImage()
    }

    private func columnAgrees(_ x: Int, cur: [UInt8], shift: Int, lo: Int, hi: Int) -> Bool {
        let overlap = (hi - lo) - shift
        guard overlap >= 8 else { return false }
        var same = 0, n = 0
        var i = overlap / 4
        while i < overlap {
            let a = ((lo + i) * width + x) * 4, b = ((lo + shift + i) * width + x) * 4
            n += 1
            if cur[a] >> 3 == prevBuf[b] >> 3 && cur[a + 1] >> 3 == prevBuf[b + 1] >> 3 && cur[a + 2] >> 3 == prevBuf[b + 2] >> 3 { same += 1 }
            i += 2
        }
        return Double(same) / Double(n) > 0.9
    }

    /// First frame (minus footer), every new strip, then the footer once.
    func compose() -> CGImage? {
        guard let first, let last else { return nil }
        let b = max(footer, 0)
        let H = totalHeight, W = width
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: first.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        var y = 0
        // Still columns below the first screen get the page's background color (the most common
        // color along the first frame's last scrolling row) instead of repeating sidebar bits.
        let bg = Stitcher.dominantColor(first, row: max(0, height - b - 1))
        func draw(_ img: CGImage, _ src: CGRect, at y: Int) {
            guard let part = img.cropping(to: src) else { return }
            ctx.draw(part, in: CGRect(x: src.minX, y: CGFloat(H - y) - src.height, width: src.width, height: src.height))
        }
        draw(first, CGRect(x: 0, y: 0, width: W, height: height - b), at: 0); y = height - b
        for p in pieces {
            var x = 0
            while x < W {                       // runs of moving / still columns
                let m = p.moving[x]; var e = x
                while e < W && p.moving[e] == m { e += 1 }
                if m {
                    draw(p.img, CGRect(x: x, y: 0, width: e - x, height: p.rows), at: y)
                } else {
                    ctx.setFillColor(bg)
                    ctx.fill(CGRect(x: x, y: H - y - p.rows, width: e - x, height: p.rows))
                }
                x = e
            }
            y += p.rows
        }
        draw(last, CGRect(x: 0, y: height - b, width: W, height: b), at: y)
        return ctx.makeImage()
    }

    static func dominantColor(_ img: CGImage, row: Int) -> CGColor {
        let w = img.width
        var px = [UInt8](repeating: 0, count: w * 4)
        if let line = img.cropping(to: CGRect(x: 0, y: row, width: w, height: 1)),
           let c = CGContext(data: &px, width: w, height: 1, bitsPerComponent: 8, bytesPerRow: w * 4,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            c.draw(line, in: CGRect(x: 0, y: 0, width: w, height: 1))
        }
        var counts: [UInt32: Int] = [:]
        for x in 0..<w { let i = x * 4; counts[UInt32(px[i]) << 16 | UInt32(px[i + 1]) << 8 | UInt32(px[i + 2]), default: 0] += 1 }
        let v = counts.max { $0.value < $1.value }?.key ?? 0xFFFFFF
        return CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    // MARK: matching

    /// Per band, one hash per pixel row (sampled, lightly quantized), plus a whole-row hash.
    static func hashes(_ img: CGImage, bands: [Range<Int>]) -> ([[UInt64]], [UInt64], [UInt8])? {
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var out = [[UInt64]](repeating: [UInt64](repeating: 0, count: h), count: bands.count)
        var rows = [UInt64](repeating: 0, count: h)
        let step = max(1, w / 800)
        buf.withUnsafeBufferPointer { px in
            for y in 0..<h {
                let row = y * w * 4
                var whole: UInt64 = 0xcbf29ce484222325
                for (bi, r) in bands.enumerated() {
                    var hash: UInt64 = 0xcbf29ce484222325
                    var x = r.lowerBound
                    while x < r.upperBound {
                        let i = row + x * 4
                        hash = (hash ^ UInt64(px[i] >> 3)) &* 0x100000001b3
                        hash = (hash ^ UInt64(px[i + 1] >> 3)) &* 0x100000001b3
                        hash = (hash ^ UInt64(px[i + 2] >> 3)) &* 0x100000001b3
                        x += step
                    }
                    out[bi][y] = hash
                    whole = (whole ^ hash) &* 0x100000001b3
                }
                rows[y] = whole
            }
        }
        return (out, rows, buf)
    }

    static func agrees(prev: [UInt64], cur: [UInt64], shift: Int, lo: Int, hi: Int) -> Bool {
        let overlap = (hi - lo) - shift
        guard overlap >= 8 else { return false }
        var same = 0
        let from = overlap / 4
        for i in from..<overlap where cur[lo + i] == prev[lo + shift + i] { same += 1 }
        return Double(same) / Double(overlap - from) > 0.9
    }

    /// How many rows the content moved up between `prev` and `cur` inside rows lo..<hi (one band).
    static func findShift(prev: [UInt64], cur: [UInt64], lo: Int, hi: Int) -> Int? {
        var counts: [UInt64: Int] = [:]
        for y in lo..<hi { counts[cur[y], default: 0] += 1 }
        let unique = (lo..<hi).filter { counts[cur[$0]] == 1 }
        guard unique.count >= 6 else { return nil }
        var prevIndex: [UInt64: [Int]] = [:]
        for y in lo..<hi { prevIndex[prev[y], default: []].append(y) }
        var votes: [Int: Int] = [:]
        for y in unique {
            for py in prevIndex[cur[y]] ?? [] where py > y { votes[py - y, default: 0] += 1 }
        }
        guard let (best, n) = votes.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) else { return nil }
        return (n >= 3 && agrees(prev: prev, cur: cur, shift: best, lo: lo, hi: hi)) ? best : nil
    }
}

// MARK: - Scrolling capture flow

/// Pick an area → Start. Shotski scrolls it (or you do), grabs frames, stitches, saves and copies the long image.
final class ScrollCapture: NSObject {
    static var current: ScrollCapture?

    private let rect: NSRect
    private let sourceApp: String, windowTitle: String
    private var outline: NSWindow?
    private var bar: SetupBar?
    private var status: NSTextField!
    private var primary: NSButton!
    private var autoBox: NSButton!
    private var running = false
    private var over = false            // finished or cancelled; nothing more may be saved
    var isRunning: Bool { running }
    private let stitcher = Stitcher()

    static let maxHeight = 25_000   // pixels; stops runaway pages

    static func show(rect: NSRect, sourceApp: String, windowTitle: String) {
        guard current?.running != true else { return }
        guard rect.width >= 40, rect.height >= 120 else {
            Toast.show("Pick a bigger area for a scrolling capture", seconds: 3); return
        }
        current?.dismiss()
        let s = ScrollCapture(rect: rect, sourceApp: sourceApp, windowTitle: windowTitle)
        current = s
        s.present()
    }

    private init(rect: NSRect, sourceApp: String, windowTitle: String) {
        self.rect = rect; self.sourceApp = sourceApp; self.windowTitle = windowTitle
    }

    static var canAutoScroll: Bool { AXIsProcessTrusted() }

    private func present() {
        let r = rect.insetBy(dx: -3, dy: -3)
        let o = NSWindow(contentRect: r, styleMask: .borderless, backing: .buffered, defer: false)
        o.isOpaque = false; o.backgroundColor = .clear; o.ignoresMouseEvents = true
        o.level = .statusBar; o.hasShadow = false
        o.collectionBehavior = [.canJoinAllSpaces, .stationary]
        let v = NSView(frame: NSRect(origin: .zero, size: r.size))
        v.wantsLayer = true; v.layer?.borderColor = NSColor.systemBlue.cgColor; v.layer?.borderWidth = 2
        o.contentView = v
        o.orderFrontRegardless()
        outline = o

        let stack = NSStackView()
        stack.orientation = .horizontal; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 10)
        let icon = NSImageView(image: NSImage(systemSymbolName: "arrow.down.doc", accessibilityDescription: nil)!)
        icon.contentTintColor = .controlAccentColor
        stack.addArrangedSubview(icon)
        status = NSTextField(labelWithString: "Scrolling capture: start at the top of what you want")
        status.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(status)
        autoBox = NSButton(checkboxWithTitle: "Scroll for me", target: self, action: #selector(autoChanged))
        autoBox.state = Settings.autoScroll ? .on : .off
        stack.addArrangedSubview(autoBox)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelTapped))
        cancel.bezelStyle = .rounded
        stack.addArrangedSubview(cancel)
        primary = NSButton(title: "", target: self, action: #selector(primaryTapped))
        primary.isBordered = false; primary.focusRingType = .none; primary.wantsLayer = true
        primary.layer?.backgroundColor = NSColor.controlAccentColor.cgColor; primary.layer?.cornerRadius = 7
        primary.widthAnchor.constraint(equalToConstant: 120).isActive = true
        primary.heightAnchor.constraint(equalToConstant: 28).isActive = true
        primary.keyEquivalent = "\r"
        setPrimary("Start  ↩")
        stack.addArrangedSubview(primary)

        let size = NSSize(width: max(stack.fittingSize.width, 620), height: stack.fittingSize.height)
        let b = SetupBar(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        b.onCancel = { [weak self] in self?.cancelTapped() }
        b.isOpaque = false; b.backgroundColor = .clear; b.hasShadow = true
        b.level = .screenSaver
        b.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow; bg.state = .active; bg.blendingMode = .behindWindow
        bg.wantsLayer = true; bg.layer?.cornerRadius = 12; bg.layer?.masksToBounds = true
        stack.frame = bg.bounds; stack.autoresizingMask = [.width, .height]
        bg.addSubview(stack)
        b.contentView = bg

        let screen = Grabber.screen(for: rect) ?? NSScreen.main!
        let vis = screen.visibleFrame
        var origin = NSPoint(x: rect.midX - size.width / 2, y: rect.minY - size.height - 14)
        if origin.y < vis.minY + 6 { origin.y = rect.maxY + 14 }
        if origin.y + size.height > vis.maxY - 6 { origin.y = rect.minY + 14 }
        origin.x = min(max(origin.x, vis.minX + 6), vis.maxX - size.width - 6)
        origin.y = min(max(origin.y, vis.minY + 6), vis.maxY - size.height - 6)
        b.setFrameOrigin(origin)
        NSApp.activate(ignoringOtherApps: true)
        b.makeKeyAndOrderFront(nil)
        bar = b
    }

    private func setPrimary(_ t: String) {
        primary.attributedTitle = NSAttributedString(string: t, attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
    }

    @objc private func autoChanged() {
        Settings.autoScroll = autoBox.state == .on
        if Settings.autoScroll && !ScrollCapture.canAutoScroll { askAccessibility() }
    }

    private func askAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        Toast.show("To scroll for you, allow Shotski in System Settings → Privacy & Security → Accessibility. Until then, scroll by hand.", seconds: 6)
    }

    /// Cancel throws the capture away. (Done, or Esc while it's scrolling, keeps it.)
    @objc func cancelTapped() { dismiss() }

    /// Debug: `--scrolltest x y w h` (Cocoa coords) runs an auto-scrolling capture straight away.
    static var debug = false
    static func debugRun(_ r: NSRect) {
        debug = true
        Settings.autoScroll = true
        show(rect: r, sourceApp: "test", windowTitle: "")
        current?.primaryTapped()
    }

    @objc private func primaryTapped() {
        if running { finish(); return }
        start()
    }

    private var monitors: [Any] = []
    private var pxScale: CGFloat = 2

    private func start() {
        running = true
        autoBox.isEnabled = false
        setPrimary("Done  ↩")
        let auto = Settings.autoScroll && ScrollCapture.canAutoScroll
        if Settings.autoScroll && !auto { askAccessibility() }
        status.stringValue = auto ? "Scrolling… press Done or Esc to stop" : "Scroll down slowly, then click Done"
        // Esc anywhere stops and saves what we have.
        let esc: (NSEvent) -> Void = { [weak self] e in if e.keyCode == 53 { self?.finish() } }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: esc) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { e in esc(e); return e.keyCode == 53 ? nil : e }) { monitors.append(l) }
        bar?.onCancel = { [weak self] in self?.finish() }

        let center = CGPoint(x: rect.midX, y: CaptureController.primaryHeight - rect.midY)   // CG (top-left) coords
        // Put the pointer over the area once. Scrolling only happens while it's there:
        // move it away and scrolling pauses (so Done is easy to reach); Esc stops any time.
        let area = CGRect(x: rect.minX, y: CaptureController.primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        if auto { CGWarpMouseCursorPosition(center) }
        let stepPoints = max(60, rect.height * 0.4)
        Task { @MainActor in
            var still = 0, lost = 0
            try? await Task.sleep(nanoseconds: 150_000_000)
            while running {
                do {
                    if auto, !area.insetBy(dx: 2, dy: 2).contains(CGEvent(source: nil)?.location ?? center) {
                        // Pointer is elsewhere: pause (don't scroll, don't count toward "end of page").
                        status.stringValue = "Paused · \(stitcher.totalHeight.formatted()) px · point back at the area to keep going, or press Done"
                        try await Task.sleep(nanoseconds: 150_000_000)
                        continue
                    }
                    let (img, scale) = try await Grabber.area(rect)
                    pxScale = scale
                    guard running else { break }
                    let added = stitcher.add(img)
                    if added == 0 { still += 1 } else if added > 0 { still = 0 }
                    if added < 0 { lost += 1 } else { lost = 0 }
                    let px = "\(stitcher.totalHeight.formatted()) px"
                    if ScrollCapture.debug { print("frame added=\(added) total=\(stitcher.totalHeight) mouse=\(String(describing: CGEvent(source: nil)?.location)) center=\(center) trusted=\(ScrollCapture.canAutoScroll)"); fflush(stdout) }
                    if auto {
                        status.stringValue = "Scrolling… \(px) · move the pointer away to pause · Esc to stop"
                    } else {
                        status.stringValue = added < 0 ? "Too fast: scroll back up a little · \(px)" : "Keep scrolling slowly… \(px) · click Done to save"
                    }
                    if stitcher.isFull || stitcher.totalHeight >= ScrollCapture.maxHeight {
                        finish(warning: "Stopped at the size limit, so the page may continue"); return
                    }
                    if auto {
                        // Bottom of the page (nothing moves), or it can't line frames up.
                        if still >= 3 { finish(); return }
                        if lost >= 2 { finish(warning: "Couldn't follow the page any further. Check the bottom of the image"); return }
                        ScrollCapture.scroll(by: stepPoints)
                        try await Task.sleep(nanoseconds: 450_000_000)   // let smooth scrolling settle
                    } else {
                        try await Task.sleep(nanoseconds: 40_000_000)
                    }
                } catch {
                    guard running else { return }
                    // Keep whatever was captured before it failed.
                    if stitcher.totalHeight > 0 { finish(warning: "Scrolling stopped early: \(error.localizedDescription)") }
                    else { Toast.show("Scrolling capture failed: \(error.localizedDescription)", seconds: 4); dismiss() }
                    return
                }
            }
        }
    }

    /// Scroll whatever is under the pointer down by `points`. Never moves the pointer.
    static func scroll(by points: CGFloat) {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -Int32(points), wheel2: 0, wheel3: 0) else { return }
        e.post(tap: .cghidEventTap)
    }

    /// `warning` is shown instead of the usual message when the image may not be the whole page.
    /// Quit calls this too.
    func finish(warning: String? = nil) {
        guard !over else { return }
        dismiss()
        guard let img = stitcher.compose() else { Toast.show("Nothing captured"); return }
        guard let url = Library.shared.savePNG(img, sourceApp: sourceApp, windowTitle: windowTitle, pxScale: pxScale) else {
            EditorWindowController.open(image: img, pointScale: pxScale, sourceApp: sourceApp, windowTitle: windowTitle, saveFailed: true)
            Toast.show("Couldn't save to \(Settings.saveFolder.path). The capture is open in the editor.", seconds: 6)
            return
        }
        let copied = Settings.copyAfterSave && Library.copyImage(img, pxScale: pxScale)
        Toast.show(warning.map { "Saved. \($0)" } ?? "\(copied ? "Saved and copied" : "Saved"): \(img.width) × \(img.height) px",
                   detail: url.lastPathComponent, seconds: warning == nil ? 2.5 : 6)
    }

    /// Ends the session, whatever state it's in: stops scrolling, lets go of the keyboard and closes the bar.
    func dismiss() {
        over = true
        running = false
        monitors.forEach { NSEvent.removeMonitor($0) }; monitors = []
        outline?.orderOut(nil); outline = nil
        bar?.orderOut(nil); bar = nil
        if ScrollCapture.current === self { ScrollCapture.current = nil }
    }
}

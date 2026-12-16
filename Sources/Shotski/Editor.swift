import AppKit
import CoreImage

// MARK: - Model

enum Tool: Int, CaseIterable {
    case select, arrow, line, rect, ellipse, highlight, pen, text, number, blur, redact, spotlight, crop

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .highlight: return "highlighter"
        case .pen: return "pencil.tip"
        case .text: return "textformat"
        case .number: return "1.circle"
        case .blur: return "eye.slash"
        case .redact: return "rectangle.fill"
        case .spotlight: return "flashlight.on.fill"
        case .crop: return "crop"
        }
    }
    var name: String {
        switch self {
        case .select: return "Select & move (V) — Delete removes"
        case .arrow: return "Arrow (A)"
        case .line: return "Line (L)"
        case .rect: return "Box (R)"
        case .ellipse: return "Circle (O)"
        case .highlight: return "Highlight (H)"
        case .pen: return "Pen (P)"
        case .text: return "Text (T)"
        case .number: return "Step number (N)"
        case .blur: return "Blur / pixelate (B)"
        case .redact: return "Solid black box (X)"
        case .spotlight: return "Spotlight — dim everything else (F)"
        case .crop: return "Crop (C)"
        }
    }
    var key: String { ["v", "a", "l", "r", "o", "h", "p", "t", "n", "b", "x", "f", "c"][rawValue] }
    /// Tools whose shape is a rectangle dragged out from a corner.
    var isBox: Bool { [.rect, .ellipse, .highlight, .blur, .redact, .spotlight, .crop].contains(self) }
}

let paletteNames = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Black", "White"]
let palette: [NSColor] = [
    NSColor(red: 0.96, green: 0.23, blue: 0.27, alpha: 1),  // red
    NSColor(red: 1.00, green: 0.58, blue: 0.00, alpha: 1),  // orange
    NSColor(red: 1.00, green: 0.84, blue: 0.04, alpha: 1),  // yellow
    NSColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1),  // green
    NSColor(red: 0.04, green: 0.52, blue: 1.00, alpha: 1),  // blue
    NSColor(red: 0.69, green: 0.32, blue: 0.87, alpha: 1),  // purple
    NSColor.black, NSColor.white,
]

let sizeSteps: [CGFloat] = [0.6, 1.0, 1.6]   // S M L

/// One mark on the image. All coordinates are image pixels, top-left origin.
final class Annotation {
    let tool: Tool
    var color: NSColor
    var points: [CGPoint]
    var text: String = ""
    var number: Int = 0
    var size: CGFloat           // S/M/L multiplier
    var style = Settings.textStyle   // text marks only
    var pixelated: (rect: CGRect, image: CGImage)?     // cache for blur

    init(tool: Tool, color: NSColor, start: CGPoint, size: CGFloat) {
        self.tool = tool; self.color = color; self.points = [start, start]; self.size = size
    }

    func copy() -> Annotation {
        let a = Annotation(tool: tool, color: color, start: .zero, size: size)
        a.points = points; a.text = text; a.number = number; a.style = style
        return a
    }

    func strokeWidth(_ px: CGFloat) -> CGFloat { 5 * px * size }

    var rect: CGRect {
        guard let a = points.first, let b = points.last else { return .zero }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
    var isEmpty: Bool {
        switch tool {
        case .text: return text.trimmingCharacters(in: .whitespaces).isEmpty
        case .number: return false
        case .pen: return points.count < 3
        default: let r = rect; return r.width < 3 && r.height < 3
        }
    }

    func move(by d: CGVector) {
        points = points.map { CGPoint(x: $0.x + d.dx, y: $0.y + d.dy) }
        pixelated = nil
    }

    /// Rough on-image bounds, for selection.
    func bounds(_ px: CGFloat) -> CGRect {
        switch tool {
        case .text:
            guard let p = points.first else { return .zero }
            return Renderer.textRect(text, style: style, at: p, px: px)
        case .number:
            guard let p = points.first else { return .zero }
            let d = Renderer.numberDiameter(px) * size
            return CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
        case .pen:
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .zero }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).insetBy(dx: -strokeWidth(px), dy: -strokeWidth(px))
        default:
            return rect.insetBy(dx: -strokeWidth(px), dy: -strokeWidth(px))
        }
    }

    func hit(_ p: CGPoint, _ px: CGFloat) -> Bool {
        let slop = 10 * px
        switch tool {
        case .arrow, .line:
            guard let a = points.first, let b = points.last else { return false }
            return distance(p, a, b) < slop + strokeWidth(px)
        case .pen:
            return zip(points, points.dropFirst()).contains { distance(p, $0, $1) < slop + strokeWidth(px) }
        case .rect, .ellipse:
            // Outline shapes: hit near the edge or inside.
            return rect.insetBy(dx: -slop, dy: -slop).contains(p)
        default:
            return bounds(px).insetBy(dx: -slop / 2, dy: -slop / 2).contains(p)
        }
    }

    private func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        if len2 == 0 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

/// Draws the image and its annotations into a context whose user space is image pixels, top-left origin.
enum Renderer {
    static let ci = CIContext()

    static func fontSize(_ px: CGFloat) -> CGFloat { 22 * px }
    static func numberDiameter(_ px: CGFloat) -> CGFloat { 34 * px }

    static func font(_ size: CGFloat) -> NSFont {
        NSFont(name: Settings.textFontName, size: size) ?? .boldSystemFont(ofSize: size)
    }
    static func textSize(_ s: String, _ size: CGFloat) -> CGSize {
        (s as NSString).size(withAttributes: [.font: font(size)])
    }

    /// The font for a text style at `px` image pixels per point.
    static func font(_ st: TextStyle, px: CGFloat) -> NSFont {
        let size = st.pt * px
        let fm = NSFontManager.shared
        if st.family == "SF Pro" {
            let f = NSFont.systemFont(ofSize: size, weight: st.bold ? .bold : .regular)
            return st.italic ? fm.convert(f, toHaveTrait: .italicFontMask) : f
        }
        var traits: NSFontTraitMask = []
        if st.bold { traits.insert(.boldFontMask) }
        if st.italic { traits.insert(.italicFontMask) }
        if let f = fm.font(withFamily: st.family, traits: traits, weight: st.bold ? 9 : 5, size: size) { return f }
        var f = fm.font(withFamily: st.family, traits: [], weight: 5, size: size) ?? .systemFont(ofSize: size)
        if st.bold { f = fm.convert(f, toHaveTrait: .boldFontMask) }
        if st.italic { f = fm.convert(f, toHaveTrait: .italicFontMask) }
        return f
    }
    static func boxPadding(_ st: TextStyle, px: CGFloat) -> CGSize { CGSize(width: st.pt * px * 0.35, height: st.pt * px * 0.15) }

    /// Where a text mark sits on the image, including its outline / box.
    static func textRect(_ s: String, style st: TextStyle, at p: CGPoint, px: CGFloat) -> CGRect {
        let sz = (s as NSString).size(withAttributes: [.font: font(st, px: px)])
        var r = CGRect(origin: p, size: sz)
        switch st.effect {
        case .box: let pad = boxPadding(st, px: px); r = r.insetBy(dx: -pad.width, dy: -pad.height)
        case .outline: r = r.insetBy(dx: -st.pt * px * 0.1, dy: -st.pt * px * 0.1)
        case .shadow: r = r.insetBy(dx: -st.pt * px * 0.15, dy: -st.pt * px * 0.15)
        case .plain: break
        }
        return r
    }

    static func drawStyledText(_ a: Annotation, at p: CGPoint, in ctx: CGContext, px: CGFloat) {
        let st = a.style
        let f = font(st, px: px)
        let str = a.text as NSString
        let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
        defer { NSGraphicsContext.restoreGraphicsState() }
        let contrast: NSColor = a.color.isLight ? .black : .white
        var attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: a.color]
        switch st.effect {
        case .plain:
            str.draw(at: p, withAttributes: attrs)
        case .outline:
            var o = attrs
            o[.strokeColor] = a.color.isLight ? NSColor.black.withAlphaComponent(0.85) : NSColor.white
            o[.strokeWidth] = 22.0
            str.draw(at: p, withAttributes: o)
            str.draw(at: p, withAttributes: attrs)
        case .shadow:
            let sh = NSShadow()
            sh.shadowColor = (a.color.isLight ? NSColor.black : NSColor.black).withAlphaComponent(0.75)
            sh.shadowBlurRadius = st.pt * px * 0.18
            sh.shadowOffset = NSSize(width: 0, height: -st.pt * px * 0.06)
            attrs[.shadow] = sh
            str.draw(at: p, withAttributes: attrs)
        case .box:
            let r = textRect(a.text, style: st, at: p, px: px)
            let radius = min(r.height / 2, st.pt * px * 0.3)
            a.color.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            attrs[.foregroundColor] = contrast
            str.draw(at: p, withAttributes: attrs)
        }
    }

    static func draw(image: CGImage, annotations: [Annotation], in ctx: CGContext, pxScale: CGFloat) {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: h); ctx.scaleBy(x: 1, y: -1)   // undo the flip so the image is upright
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.restoreGState()

        // Blur, then black boxes, then one spotlight layer, then everything else on top (so arrows and labels stay bright).
        // Blur is the only mark that reads the original pixels, so it must never land on top of a black box.
        let hide = annotations.filter { $0.tool == .blur } + annotations.filter { $0.tool == .redact }
        let spots = annotations.filter { $0.tool == .spotlight }
        let rest = annotations.filter { ![.blur, .redact, .spotlight, .crop].contains($0.tool) }
        for a in hide { draw(a, image: image, in: ctx, pxScale: pxScale) }
        if !spots.isEmpty {
            ctx.saveGState()
            let path = CGMutablePath()
            path.addRect(CGRect(x: 0, y: 0, width: w, height: h))
            for s in spots {
                let r = s.rect
                path.addPath(CGPath(roundedRect: r, cornerWidth: min(8 * pxScale, r.width / 2), cornerHeight: min(8 * pxScale, r.height / 2), transform: nil))
            }
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }
        for a in rest { draw(a, image: image, in: ctx, pxScale: pxScale) }
    }

    static func draw(_ a: Annotation, image: CGImage, in ctx: CGContext, pxScale: CGFloat) {
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        let c = a.color.cgColor
        let lw = a.strokeWidth(pxScale)
        switch a.tool {
        case .rect:
            let r = a.rect
            ctx.setStrokeColor(c); ctx.setLineWidth(lw)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(6 * pxScale, r.width / 2), cornerHeight: min(6 * pxScale, r.height / 2), transform: nil))
            ctx.strokePath()

        case .ellipse:
            ctx.setStrokeColor(c); ctx.setLineWidth(lw)
            ctx.strokeEllipse(in: a.rect)

        case .highlight:
            // Multiply reads like a real highlighter on light UIs; a soft normal pass keeps it visible on dark ones.
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(a.color.withAlphaComponent(0.55).cgColor)
            ctx.fill(a.rect)
            ctx.setBlendMode(.normal)
            ctx.setFillColor(a.color.withAlphaComponent(0.22).cgColor)
            ctx.fill(a.rect)

        case .redact:
            // Whole pixels, no soft edges: a half-covered row of pixels can still be read.
            ctx.setShouldAntialias(false)
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(a.rect.integral)

        case .pen:
            guard a.points.count > 1 else { return }
            ctx.setStrokeColor(c); ctx.setLineWidth(lw)
            ctx.addLines(between: a.points); ctx.strokePath()

        case .line:
            guard let p0 = a.points.first, let p1 = a.points.last else { return }
            ctx.setStrokeColor(c); ctx.setLineWidth(lw)
            ctx.move(to: p0); ctx.addLine(to: p1); ctx.strokePath()

        case .arrow:
            guard let p0 = a.points.first, let p1 = a.points.last else { return }
            let dx = p1.x - p0.x, dy = p1.y - p0.y
            let len = hypot(dx, dy); guard len > 2 else { return }
            let ang = atan2(dy, dx)
            let head = min(max(lw * 4.5, 18 * pxScale * a.size), len * 0.6)
            let shaft = CGPoint(x: p1.x - cos(ang) * head * 0.7, y: p1.y - sin(ang) * head * 0.7)
            // White halo so arrows read on dark and light screens.
            for (col, extra) in [(NSColor.white.withAlphaComponent(0.85).cgColor, lw * 0.8), (c, 0)] {
                ctx.setStrokeColor(col); ctx.setFillColor(col); ctx.setLineWidth(lw + extra)
                ctx.move(to: p0); ctx.addLine(to: shaft); ctx.strokePath()
                let spread: CGFloat = .pi / 7.5
                let hp = CGMutablePath()
                hp.move(to: p1)
                hp.addLine(to: CGPoint(x: p1.x - cos(ang - spread) * head, y: p1.y - sin(ang - spread) * head))
                hp.addLine(to: CGPoint(x: p1.x - cos(ang + spread) * head, y: p1.y - sin(ang + spread) * head))
                hp.closeSubpath()
                ctx.addPath(hp)
                if extra > 0 { ctx.setLineWidth(extra); ctx.drawPath(using: .fillStroke) } else { ctx.fillPath() }
            }

        case .number:
            guard let p = a.points.first else { return }
            let d = numberDiameter(pxScale) * a.size
            let r = CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
            ctx.setFillColor(c); ctx.fillEllipse(in: r)
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(2.5 * pxScale * a.size); ctx.strokeEllipse(in: r)
            let fg: NSColor = a.color.isLight ? .black : .white
            drawText("\(a.number)", at: nil, center: p, size: 19 * pxScale * a.size, color: fg, in: ctx)

        case .text:
            guard let p = a.points.first else { return }
            drawStyledText(a, at: p, in: ctx, px: pxScale)

        case .blur:
            let r = a.rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard !r.isEmpty else { return }
            if a.pixelated?.rect != r { a.pixelated = pixelate(image, r, pxScale: pxScale).map { (r, $0) } }
            guard let px = a.pixelated?.image else {
                // Never show what was meant to be hidden.
                ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)); ctx.fill(r)
                return
            }
            ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(px, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))

        case .spotlight, .crop, .select:
            break
        }
    }

    static func drawText(_ s: String, at topLeft: CGPoint?, center: CGPoint?, size: CGFloat, color: NSColor,
                         in ctx: CGContext, halo: Bool = false) {
        var attrs: [NSAttributedString.Key: Any] = [.font: font(size), .foregroundColor: color]
        let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
        defer { NSGraphicsContext.restoreGraphicsState() }
        let str = s as NSString
        let sz = str.size(withAttributes: attrs)
        let origin = center.map { CGPoint(x: $0.x - sz.width / 2, y: $0.y - sz.height / 2) } ?? topLeft!
        if halo {
            let haloColor: NSColor = color.isLight ? NSColor.black.withAlphaComponent(0.7) : NSColor.white.withAlphaComponent(0.9)
            attrs[.strokeColor] = haloColor
            attrs[.strokeWidth] = 22.0
            str.draw(at: origin, withAttributes: attrs)
            attrs[.strokeWidth] = 0
        }
        str.draw(at: origin, withAttributes: attrs)
    }

    static func pixelate(_ image: CGImage, _ r: CGRect, pxScale: CGFloat) -> CGImage? {
        guard let crop = image.cropping(to: r) else { return nil }
        let input = CIImage(cgImage: crop).clampedToExtent()
        let block = max(10 * pxScale, min(r.width, r.height) / 6)
        guard let f = CIFilter(name: "CIPixellate") else { return nil }
        f.setValue(input, forKey: kCIInputImageKey)
        f.setValue(block, forKey: kCIInputScaleKey)
        f.setValue(CIVector(x: block / 2, y: block / 2), forKey: kCIInputCenterKey)
        guard let out = f.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: r.width, height: r.height)) else { return nil }
        return ci.createCGImage(out, from: CGRect(x: 0, y: 0, width: r.width, height: r.height))
    }

    /// The image's own colors if we can draw in them. Grayscale and indexed files can't hold a red arrow, so they become sRGB.
    private static func rgbSpace(_ image: CGImage) -> CGColorSpace {
        if let s = image.colorSpace, s.model == .rgb, s.supportsOutput { return s }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    static func render(image: CGImage, annotations: [Annotation], pxScale: CGFloat, crop: CGRect? = nil) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: rgbSpace(image),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)   // top-left origin
        draw(image: image, annotations: annotations, in: ctx, pxScale: pxScale)
        guard let full = ctx.makeImage() else { return nil }
        if let crop {
            let r = crop.integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
            // If the crop can't be done, fail. Handing back the whole image would show what was cut away.
            guard r.width >= 2, r.height >= 2 else { return nil }
            return full.cropping(to: r)                                             // CGImage cropping is top-left
        }
        return full
    }
}

extension NSColor {
    var isLight: Bool {
        guard let c = usingColorSpace(.sRGB) else { return false }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.7
    }
}

// MARK: - Canvas

final class CanvasView: NSView, NSTextFieldDelegate {
    let image: CGImage
    let pxScale: CGFloat              // image pixels per screen point at capture time
    private(set) var annotations: [Annotation] = []
    private(set) var crop: CGRect?
    private var undoStack: [([Annotation], CGRect?)] = []
    private var redoStack: [([Annotation], CGRect?)] = []
    var tool: Tool = .arrow { didSet { commitText(); if tool != .select { selected = nil }; needsDisplay = true } }
    var colorIndex = Settings.lastColorIndex
    var sizeIndex = Settings.lastSizeIndex
    var textStyle = Settings.textStyle
    private var current: Annotation?
    private var editingField: NSTextField?
    private var editingAnnotation: Annotation?
    private(set) var selected: Annotation? { didSet { needsDisplay = true; onSelect?() } }
    private var dragFrom: CGPoint?
    private var moved = false
    var onChange: (() -> Void)?
    var onSelect: (() -> Void)?

    init(image: CGImage, pxScale: CGFloat) {
        self.image = image; self.pxScale = max(pxScale, 1)
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var color: NSColor { palette[min(colorIndex, palette.count - 1)] }
    var size: CGFloat { sizeSteps[min(max(sizeIndex, 0), sizeSteps.count - 1)] }
    /// View points → image pixels.
    var k: CGFloat { CGFloat(image.width) / max(bounds.width, 1) }
    func toImage(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x * k, y: p.y * k) }

    // MARK: history

    private func snapshot() -> ([Annotation], CGRect?) { (annotations.map { $0.copy() }, crop) }
    /// Call before any change, so it can be undone.
    func checkpoint() { changedSinceKept = true; undoStack.append(snapshot()); redoStack.removeAll(); if undoStack.count > 200 { undoStack.removeFirst() } }
    private func restore(_ s: ([Annotation], CGRect?)) {
        changedSinceKept = true
        annotations = s.0; crop = s.1; selected = nil; needsDisplay = true; onChange?()
    }
    func undo() {
        commitText()
        guard let s = undoStack.popLast() else { return }
        redoStack.append(snapshot()); restore(s)
    }
    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(snapshot()); restore(s)
    }
    var hasChanges: Bool { !annotations.isEmpty || crop != nil }
    /// Work that would be lost if the window closed now. Copying or pinning the image counts as keeping it.
    var hasUnsavedWork: Bool { (hasChanges && changedSinceKept) || saveFailed || !(editingField?.stringValue.isEmpty ?? true) }
    private var changedSinceKept = false
    /// A save was tried and didn't work, so this window has the only copy, marks or not.
    private var saveFailed = false
    func markKept() { changedSinceKept = false; saveFailed = false; onChange?() }
    func markSaveFailed() { saveFailed = true; onChange?() }

    private func add(_ a: Annotation) { checkpoint(); annotations.append(a); onChange?() }
    /// Used by the README demo generator (`--demo`): adds a mark without touching undo history.
    func demoAppend(_ a: Annotation) { annotations.append(a); needsDisplay = true }

    func deleteSelected() {
        guard let s = selected, let i = annotations.firstIndex(where: { $0 === s }) else { return }
        checkpoint(); annotations.remove(at: i); selected = nil; onChange?()
    }

    func applyColor(_ i: Int) {
        colorIndex = i
        if let s = selected, s.tool != .redact, s.tool != .blur { checkpoint(); s.color = palette[i]; needsDisplay = true; onChange?() }
    }
    func applySize(_ i: Int) {
        sizeIndex = max(0, min(sizeSteps.count - 1, i))
        if let s = selected {
            checkpoint(); s.size = size
            if s.tool == .text { s.style.pt = [16, 24, 40][sizeIndex]; textStyle = s.style; Settings.textStyle = s.style }
            needsDisplay = true; onChange?()
        } else if tool == .text {
            textStyle.pt = [16, 24, 40][sizeIndex]; Settings.textStyle = textStyle
        }
    }
    /// The style of the text being typed or selected, else the style new text will get.
    var activeTextStyle: TextStyle {
        if let a = editingAnnotation { return a.style }
        if let s = selected, s.tool == .text { return s.style }
        return textStyle
    }
    var textContext: Bool { tool == .text || editingAnnotation != nil || selected?.tool == .text }

    func applyTextStyle(_ st: TextStyle) {
        textStyle = st; Settings.textStyle = st
        if let a = editingAnnotation {
            a.style = st
            if let f = editingField { f.font = Renderer.font(st, px: pxScale / k); fitField(f) }
        } else if let s = selected, s.tool == .text {
            checkpoint(); s.style = st; onChange?()
        }
        needsDisplay = true
    }

    func deselect() { selected = nil }
    func resetCrop() { guard crop != nil else { return }; checkpoint(); crop = nil; needsDisplay = true; onChange?() }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.scaleBy(x: 1 / k, y: 1 / k)
        ctx.interpolationQuality = .high
        var all = annotations
        if let current, current.tool != .crop { all.append(current) }
        Renderer.draw(image: image, annotations: all.filter { $0 !== editingAnnotation }, in: ctx, pxScale: pxScale)

        // Crop preview: dim what will be cut away.
        if let c = current.flatMap(cropRect) ?? crop {
            let p = CGMutablePath()
            p.addRect(CGRect(x: 0, y: 0, width: image.width, height: image.height)); p.addRect(c)
            ctx.addPath(p); ctx.setFillColor(NSColor.black.withAlphaComponent(0.6).cgColor); ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(1.5 * k); ctx.setLineDash(phase: 0, lengths: [6 * k, 4 * k])
            ctx.stroke(c)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        // Selection outline.
        if let s = selected {
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineWidth(1.5 * k)
            ctx.setLineDash(phase: 0, lengths: [5 * k, 3 * k])
            ctx.stroke(s.bounds(pxScale).insetBy(dx: -4 * k, dy: -4 * k))
        }
        ctx.restoreGState()
    }

    override func resetCursorRects() {
        let c: NSCursor = tool == .text ? .iBeam : tool == .select ? .arrow : .crosshair
        addCursorRect(bounds, cursor: c)
    }

    override func mouseDown(with event: NSEvent) {
        let vp = convert(event.locationInWindow, from: nil)
        let p = toImage(vp)
        if editingField != nil { commitText(); return }
        window?.makeFirstResponder(self)

        // Select tool, or ⌘-click with any tool: pick up an existing mark.
        if tool == .select || event.modifierFlags.contains(.command) {
            selected = annotations.last { $0.hit(p, pxScale) }
            if selected != nil { dragFrom = p; moved = false }
            return
        }
        let a = Annotation(tool: tool, color: color, start: p, size: size)
        a.style = textStyle
        switch tool {
        case .number:
            a.number = (annotations.filter { $0.tool == .number }.map(\.number).max() ?? 0) + 1
            add(a)
        case .text:
            beginText(at: vp, annotation: a)
        default:
            current = a
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        var p = toImage(convert(event.locationInWindow, from: nil))
        if let s = selected, let from = dragFrom {
            if !moved { checkpoint(); moved = true; onChange?() }
            s.move(by: CGVector(dx: p.x - from.x, dy: p.y - from.y))
            dragFrom = p; needsDisplay = true
            return
        }
        guard let a = current else { return }
        if event.modifierFlags.contains(.shift), a.tool == .arrow || a.tool == .line || a.tool.isBox {
            p = constrain(from: a.points[0], to: p, square: a.tool.isBox)
        }
        if a.tool == .pen { a.points.append(p) } else { a.points[a.points.count - 1] = p }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragFrom = nil
        finishDrag()
    }

    /// What a crop drag would keep, or nil if it's too small to be meant. The preview and the result both come from here,
    /// so you never see a crop and then save the whole picture.
    private func cropRect(_ a: Annotation) -> CGRect? {
        guard a.tool == .crop else { return nil }
        let r = a.rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return min(r.width, r.height) >= 2 && max(r.width, r.height) > 8 ? r : nil
    }

    /// Adds the mark being dragged out right now, if there is one.
    private func finishDrag() {
        guard let a = current else { return }
        current = nil
        if a.tool == .crop {
            if let r = cropRect(a) { checkpoint(); crop = r; onChange?() }
        } else if !a.isEmpty {
            add(a)
        }
        needsDisplay = true
    }

    private func constrain(from a: CGPoint, to b: CGPoint, square: Bool) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        if square { let m = max(abs(dx), abs(dy)); return CGPoint(x: a.x + (dx < 0 ? -m : m), y: a.y + (dy < 0 ? -m : m)) }
        let ang = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4), len = hypot(dx, dy)
        return CGPoint(x: a.x + cos(ang) * len, y: a.y + sin(ang) * len)
    }

    // MARK: text editing

    private func beginText(at viewPoint: NSPoint, annotation: Annotation) {
        let font = Renderer.font(annotation.style, px: pxScale / k)
        let fontSize = font.pointSize
        let f = NSTextField(frame: NSRect(x: viewPoint.x, y: viewPoint.y - fontSize * 0.2, width: 260, height: fontSize * 1.5))
        f.font = font
        f.usesSingleLineMode = false
        f.textColor = annotation.color
        f.backgroundColor = NSColor.white.withAlphaComponent(0.6)
        f.drawsBackground = true
        f.isBordered = false
        f.focusRingType = .none
        f.placeholderString = "Type, then ↩"
        f.delegate = self
        f.cell?.wraps = false
        f.cell?.isScrollable = false
        addSubview(f)
        window?.makeFirstResponder(f)
        editingField = f
        editingAnnotation = annotation
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        // ⇧↩ or ⌥↩ = new line; ↩ = done.
        if sel == #selector(NSResponder.insertNewline(_:)), NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.option) {
            textView.insertText("\n", replacementRange: textView.selectedRange()); return true
        }
        if sel == #selector(NSResponder.insertLineBreak(_:)) || sel == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            textView.insertText("\n", replacementRange: textView.selectedRange()); return true
        }
        if sel == #selector(NSResponder.insertNewline(_:)) { commitText(); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { cancelText(); return true }
        return false
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = editingField else { return }
        fitField(f)
    }
    private func fitField(_ f: NSTextField) {
        let s = (f.stringValue.isEmpty ? "Type, then ↩" : f.stringValue + " ") as NSString
        let sz = s.size(withAttributes: [.font: f.font ?? NSFont.systemFont(ofSize: 14)])
        f.frame.size = NSSize(width: max(sz.width + 24, 120), height: sz.height + 6)
    }

    var isEditingText: Bool { editingField != nil }

    func commitText() {
        guard let f = editingField, let a = editingAnnotation else { return }
        a.text = f.stringValue
        // NSTextField draws text a hair inset; match that so text stays where it was typed.
        a.points = [toImage(NSPoint(x: f.frame.minX + 2, y: f.frame.minY + 1))]
        f.removeFromSuperview()
        editingField = nil; editingAnnotation = nil
        if !a.isEmpty { add(a) }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }
    private func cancelText() {
        editingField?.removeFromSuperview()
        editingField = nil; editingAnnotation = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func rendered() -> CGImage? {
        finishDrag()        // pressing ↩ with the mouse still down must not drop the box you're drawing
        commitText()
        return Renderer.render(image: image, annotations: annotations, pxScale: pxScale, crop: crop)
    }
}

// MARK: - Window

final class EditorWindowController: NSWindowController, NSWindowDelegate {
    static var open: [EditorWindowController] = []
    private static var textRequest = 0

    let canvas: CanvasView
    let sourceApp: String
    let windowTitle: String
    private var toolBar: NSSegmentedControl!
    private var sizeBar: NSSegmentedControl!
    private var colorButtons: [NSButton] = []
    private var deleteButton: NSButton!
    private var holder: AspectHolder!
    private var textBar: NSView!
    private var fontPopup: NSPopUpButton!
    private var sizeCombo: NSComboBox!
    private var styleSeg: NSSegmentedControl!
    private var effectSeg: NSSegmentedControl!
    private let barH: CGFloat = 52, textBarH: CGFloat = 40
    private var textBarShown: Bool?
    static let curatedFonts = ["Helvetica Neue", "SF Pro", "Avenir Next", "Futura", "Gill Sans", "Georgia", "Baskerville",
                               "American Typewriter", "Menlo", "Courier New", "Marker Felt", "Chalkboard SE", "Noteworthy",
                               "Bradley Hand", "Impact", "Arial Rounded MT Bold", "Rockwell", "Copperplate"]

    static func open(image: CGImage, pointScale: CGFloat, sourceApp: String, windowTitle: String, saveFailed: Bool = false) {
        let c = EditorWindowController(image: image, pxScale: pointScale, sourceApp: sourceApp, windowTitle: windowTitle)
        if saveFailed { c.canvas.markSaveFailed() }
        open.append(c)
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        c.window?.makeFirstResponder(c.canvas)
    }

    /// Opens a saved capture for more markup. Saving writes a new file; the original is left alone.
    static func open(file url: URL, sourceApp: String = "") {
        guard let file = Library.load(url) else { Toast.show("Can't open \(url.lastPathComponent)"); return }
        open(image: file.image, pointScale: file.pxScale, sourceApp: sourceApp, windowTitle: "")
    }

    init(image: CGImage, pxScale: CGFloat, sourceApp: String, windowTitle: String) {
        canvas = CanvasView(image: image, pxScale: pxScale)
        self.sourceApp = sourceApp; self.windowTitle = windowTitle

        let screen = NSScreen.main ?? NSScreen.screens[0]
        let maxW = screen.visibleFrame.width * 0.88, maxH = screen.visibleFrame.height * 0.85 - 60
        var size = NSSize(width: CGFloat(image.width) / pxScale, height: CGFloat(image.height) / pxScale)
        let fit = min(1, maxW / size.width, maxH / size.height)
        size = NSSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
        let barH = self.barH
        let minW: CGFloat = 1080
        let winSize = NSSize(width: max(size.width + 28, minW), height: size.height + barH + 28)

        let w = EditorWindow(contentRect: NSRect(origin: .zero, size: winSize),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
        w.title = "Shotski"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.contentMinSize = NSSize(width: minW, height: 300)
        super.init(window: w)
        w.delegate = self
        w.editor = self

        let root = NSView(frame: NSRect(origin: .zero, size: winSize))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        w.contentView = root

        holder = AspectHolder(canvas: canvas, imageSize: NSSize(width: image.width, height: image.height))
        holder.frame = NSRect(x: 0, y: 0, width: winSize.width, height: winSize.height - barH)
        holder.autoresizingMask = [.width, .height]
        root.addSubview(holder)

        root.addSubview(makeToolbar(width: winSize.width, y: winSize.height - barH, height: barH))
        textBar = makeTextBar(width: winSize.width, y: winSize.height - barH - textBarH, height: textBarH)
        root.addSubview(textBar)
        canvas.onChange = { [weak self] in self?.window?.isDocumentEdited = self?.canvas.hasUnsavedWork ?? false }
        canvas.onSelect = { [weak self] in self?.refreshButtons() }
        w.center()
        refreshButtons()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func makeToolbar(width: CGFloat, y: CGFloat, height: CGFloat) -> NSView {
        let bar = NSView(frame: NSRect(x: 0, y: y, width: width, height: height))
        bar.autoresizingMask = [.width, .minYMargin]
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 78, bottom: 0, right: 12)
        stack.frame = bar.bounds.offsetBy(dx: 0, dy: -4)
        stack.autoresizingMask = [.width, .height]

        let images = Tool.allCases.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.name) ?? NSImage() }
        toolBar = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(pickTool(_:)))
        for t in Tool.allCases { toolBar.setToolTip(t.name, forSegment: t.rawValue); toolBar.setWidth(30, forSegment: t.rawValue) }
        toolBar.segmentStyle = .texturedRounded
        stack.addArrangedSubview(toolBar)

        sizeBar = NSSegmentedControl(labels: ["S", "M", "L"], trackingMode: .selectOne, target: self, action: #selector(pickSize(_:)))
        sizeBar.segmentStyle = .texturedRounded
        for i in 0..<3 { sizeBar.setWidth(24, forSegment: i) }
        sizeBar.toolTip = "Size — [ smaller, ] bigger"
        stack.addArrangedSubview(sizeBar)

        let colors = NSStackView(); colors.spacing = 4
        for (i, c) in palette.enumerated() {
            let b = NSButton(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
            b.title = ""; b.isBordered = false; b.wantsLayer = true
            b.layer?.backgroundColor = c.cgColor; b.layer?.cornerRadius = 10
            b.layer?.borderColor = NSColor.separatorColor.cgColor; b.layer?.borderWidth = 1
            b.tag = i; b.target = self; b.action = #selector(pickColor(_:))
            b.toolTip = "\(paletteNames[i]) (\(i + 1))"
            b.setAccessibilityLabel(paletteNames[i])
            b.widthAnchor.constraint(equalToConstant: 20).isActive = true
            b.heightAnchor.constraint(equalToConstant: 20).isActive = true
            colorButtons.append(b); colors.addArrangedSubview(b)
        }
        stack.addArrangedSubview(colors)

        let flex = NSView(); flex.setContentHuggingPriority(.init(1), for: .horizontal)
        stack.addArrangedSubview(flex)
        deleteButton = iconButton("trash", tip: "Delete selected (⌫)", action: #selector(deleteSelected(_:)))
        stack.addArrangedSubview(deleteButton)
        stack.addArrangedSubview(iconButton("arrow.uturn.backward", tip: "Undo (⌘Z)", action: #selector(undo(_:))))
        stack.addArrangedSubview(iconButton("text.viewfinder", tip: "Copy text in image (⌘⇧C)", action: #selector(copyText(_:))))
        stack.addArrangedSubview(iconButton("pin", tip: "Pin on screen (⌘P)", action: #selector(pin(_:))))
        stack.addArrangedSubview(iconButton("doc.on.doc", tip: "Copy image (⌘C)", action: #selector(copyOnly(_:))))
        let save = NSButton(title: "Save  ↩", target: self, action: #selector(save(_:)))
        save.bezelStyle = .rounded; save.keyEquivalent = ""; save.controlSize = .large
        stack.addArrangedSubview(save)
        bar.addSubview(stack)
        return bar
    }

    private func makeTextBar(width: CGFloat, y: CGFloat, height: CGFloat) -> NSView {
        let bar = NSView(frame: NSRect(x: 0, y: y, width: width, height: height))
        bar.autoresizingMask = [.width, .minYMargin]
        let stack = NSStackView()
        stack.orientation = .horizontal; stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 12)
        stack.frame = bar.bounds; stack.autoresizingMask = [.width, .height]

        let icon = NSImageView(image: NSImage(systemSymbolName: "textformat", accessibilityDescription: "Text")!)
        icon.contentTintColor = .secondaryLabelColor
        stack.addArrangedSubview(icon)

        fontPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        fontPopup.target = self; fontPopup.action = #selector(pickFont(_:))
        let families = Set(NSFontManager.shared.availableFontFamilies)
        let menu = NSMenu()
        for fam in EditorWindowController.curatedFonts where fam == "SF Pro" || families.contains(fam) {
            let item = NSMenuItem(title: fam, action: nil, keyEquivalent: "")
            item.representedObject = fam
            if let f = (fam == "SF Pro" ? NSFont.systemFont(ofSize: 13) : NSFont(name: fam, size: 13) ?? NSFontManager.shared.font(withFamily: fam, traits: [], weight: 5, size: 13)) {
                item.attributedTitle = NSAttributedString(string: fam, attributes: [.font: f])
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let all = NSMenuItem(title: "All fonts", action: nil, keyEquivalent: "")
        let allMenu = NSMenu()
        for fam in NSFontManager.shared.availableFontFamilies.sorted() where !fam.hasPrefix(".") {
            let item = NSMenuItem(title: fam, action: #selector(pickFontFromAll(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = fam
            allMenu.addItem(item)
        }
        all.submenu = allMenu
        menu.addItem(all)
        fontPopup.menu = menu
        fontPopup.widthAnchor.constraint(equalToConstant: 190).isActive = true
        fontPopup.toolTip = "Font"
        stack.addArrangedSubview(fontPopup)

        sizeCombo = NSComboBox()
        sizeCombo.addItems(withObjectValues: [12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 64, 80, 96, 128].map { "\($0)" })
        sizeCombo.numberOfVisibleItems = 14
        sizeCombo.target = self; sizeCombo.action = #selector(pickTextSize(_:))
        sizeCombo.widthAnchor.constraint(equalToConstant: 64).isActive = true
        sizeCombo.toolTip = "Text size (pt). Pick one or type any number."
        stack.addArrangedSubview(sizeCombo)
        let pt = NSTextField(labelWithString: "pt"); pt.textColor = .secondaryLabelColor
        stack.addArrangedSubview(pt)

        styleSeg = NSSegmentedControl(labels: ["B", "I"], trackingMode: .selectAny, target: self, action: #selector(pickBoldItalic(_:)))
        styleSeg.setWidth(28, forSegment: 0); styleSeg.setWidth(28, forSegment: 1)
        styleSeg.setToolTip("Bold", forSegment: 0); styleSeg.setToolTip("Italic", forSegment: 1)
        styleSeg.segmentStyle = .texturedRounded
        stack.addArrangedSubview(styleSeg)

        effectSeg = NSSegmentedControl(labels: TextEffect.allCases.map(\.label), trackingMode: .selectOne, target: self, action: #selector(pickEffect(_:)))
        effectSeg.segmentStyle = .texturedRounded
        effectSeg.setToolTip("Plain text", forSegment: 0)
        effectSeg.setToolTip("Outline so it reads on any background", forSegment: 1)
        effectSeg.setToolTip("Soft drop shadow", forSegment: 2)
        effectSeg.setToolTip("Label: text on a solid box in the chosen color", forSegment: 3)
        stack.addArrangedSubview(effectSeg)

        let hint = NSTextField(labelWithString: "⇧↩ new line · color picks the text (or box) color")
        hint.textColor = .tertiaryLabelColor; hint.font = .systemFont(ofSize: 11)
        stack.addArrangedSubview(hint)
        let flex = NSView(); flex.setContentHuggingPriority(.init(1), for: .horizontal)
        stack.addArrangedSubview(flex)

        let line = NSBox(frame: NSRect(x: 0, y: 0, width: width, height: 1)); line.boxType = .separator
        line.autoresizingMask = [.width]
        bar.addSubview(line)
        bar.addSubview(stack)
        return bar
    }

    private func refreshTextBar() {
        guard let textBar, let root = window?.contentView else { return }
        let show = canvas.textContext
        if textBarShown != show {
            textBarShown = show
            textBar.isHidden = !show
            textBar.frame = NSRect(x: 0, y: root.bounds.height - barH - textBarH, width: root.bounds.width, height: textBarH)
            holder.frame = NSRect(x: 0, y: 0, width: root.bounds.width, height: root.bounds.height - barH - (show ? textBarH : 0))
        }
        guard show else { return }
        let st = canvas.activeTextStyle
        if let item = fontPopup.menu?.items.first(where: { ($0.representedObject as? String) == st.family }) {
            fontPopup.select(item)
        } else {
            // A font picked from "All fonts": show it at the top of the list.
            let item = NSMenuItem(title: st.family, action: nil, keyEquivalent: ""); item.representedObject = st.family
            fontPopup.menu?.insertItem(item, at: 0); fontPopup.select(item)
        }
        sizeCombo.stringValue = "\(Int(st.pt.rounded()))"
        styleSeg.setSelected(st.bold, forSegment: 0); styleSeg.setSelected(st.italic, forSegment: 1)
        effectSeg.selectedSegment = TextEffect.allCases.firstIndex(of: st.effect) ?? 1
    }

    private func updateText(_ change: (inout TextStyle) -> Void) {
        var st = canvas.activeTextStyle
        change(&st)
        canvas.applyTextStyle(st)
        refreshTextBar()
        if !canvas.isEditingText { window?.makeFirstResponder(canvas) }
    }
    @objc func pickFont(_ p: NSPopUpButton) {
        guard let fam = p.selectedItem?.representedObject as? String else { return }
        updateText { $0.family = fam }
    }
    @objc func pickFontFromAll(_ i: NSMenuItem) {
        guard let fam = i.representedObject as? String else { return }
        updateText { $0.family = fam }
    }
    @objc func pickTextSize(_ c: NSComboBox) {
        let v = CGFloat(Double(c.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0)
        guard v >= 6, v <= 400 else { refreshTextBar(); return }
        updateText { $0.pt = v }
    }
    @objc func pickBoldItalic(_ s: NSSegmentedControl) {
        updateText { $0.bold = s.isSelected(forSegment: 0); $0.italic = s.isSelected(forSegment: 1) }
    }
    @objc func pickEffect(_ s: NSSegmentedControl) {
        updateText { $0.effect = TextEffect.allCases[max(0, s.selectedSegment)] }
    }

    private func iconButton(_ symbol: String, tip: String, action: Selector) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage()
        let b = NSButton(image: img, target: self, action: action)
        b.bezelStyle = .texturedRounded
        b.toolTip = tip
        b.widthAnchor.constraint(equalToConstant: 32).isActive = true
        return b
    }

    private func refreshButtons() {
        toolBar.selectedSegment = canvas.tool.rawValue
        sizeBar.selectedSegment = canvas.sizeIndex
        for b in colorButtons {
            let on = b.tag == canvas.colorIndex
            b.setAccessibilityValue(on ? "Selected" : "")
            b.layer?.borderWidth = on ? 3 : 1
            b.layer?.borderColor = (on ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
        }
        deleteButton.isEnabled = canvas.selected != nil
        refreshTextBar()
        canvas.window?.invalidateCursorRects(for: canvas)
    }

    func setTool(_ t: Tool) { canvas.tool = t; refreshButtons(); window?.makeFirstResponder(canvas) }
    func setColor(_ i: Int) { canvas.applyColor(i); Settings.lastColorIndex = i; refreshButtons(); window?.makeFirstResponder(canvas) }
    func setSize(_ i: Int) { canvas.applySize(i); Settings.lastSizeIndex = canvas.sizeIndex; refreshButtons(); window?.makeFirstResponder(canvas) }

    @objc func pickTool(_ s: NSSegmentedControl) { setTool(Tool(rawValue: s.selectedSegment) ?? .arrow) }
    @objc func pickSize(_ s: NSSegmentedControl) { setSize(s.selectedSegment) }
    @objc func pickColor(_ s: NSButton) { setColor(s.tag) }
    @objc func undo(_ s: Any?) { canvas.undo() }
    @objc func redo(_ s: Any?) { canvas.redo() }
    @objc func deleteSelected(_ s: Any?) { canvas.deleteSelected(); refreshButtons() }

    /// The finished picture, or nil (with a message) if it can't be drawn. Never falls back to the unedited image.
    private func renderOrWarn() -> CGImage? {
        guard let img = canvas.rendered() else { Toast.show("Couldn't draw your edits, so nothing was saved or copied", seconds: 4); return nil }
        return img
    }

    @objc func copyOnly(_ s: Any?) {
        guard let img = renderOrWarn() else { return }
        guard Library.copyImage(img, pxScale: canvas.pxScale) else { Toast.show("Couldn't copy"); return }
        canvas.markKept()
        Toast.show("Copied")
    }

    /// Reads the picture as you've edited it, so blacked-out, blurred and cropped-away words aren't included.
    @objc func copyText(_ s: Any?) {
        guard let img = renderOrWarn() else { return }
        let clipboard = Library.pasteboard.changeCount
        EditorWindowController.textRequest += 1
        let mine = EditorWindowController.textRequest
        DispatchQueue.global(qos: .userInitiated).async {
            let text = Library.recognizeText(img) ?? ""
            DispatchQueue.main.async {
                // Copy Text was pressed again, maybe after blacking something out. Only the newest one counts.
                guard mine == EditorWindowController.textRequest else { return }
                guard !text.isEmpty else { Toast.show("No text found"); return }
                // You copied something else while this was reading. Keep that.
                guard Library.pasteboard.changeCount == clipboard else { Toast.show("Text not copied: the clipboard changed"); return }
                Toast.show(Library.copyText(text) ? "Copied \(text.split(separator: "\n").count) lines of text" : "Couldn't copy")
            }
        }
    }

    @objc func pin(_ s: Any?) {
        guard let img = renderOrWarn() else { return }
        PinWindow.show(img, pxScale: canvas.pxScale)
        canvas.markKept()
    }

    /// Save to the folder + library, copy to clipboard, close.
    @objc func save(_ s: Any?) {
        guard let img = renderOrWarn() else { return }
        guard let url = Library.shared.savePNG(img, sourceApp: sourceApp, windowTitle: windowTitle, pxScale: canvas.pxScale) else {
            canvas.markSaveFailed()
            Toast.show("Couldn't save to \(Settings.saveFolder.path)", seconds: 4)
            return
        }
        let copied = Settings.copyAfterSave && Library.copyImage(img, pxScale: canvas.pxScale)
        Toast.show(copied ? "Saved and copied" : "Saved", detail: url.lastPathComponent)
        close()
    }

    /// Esc, ⌘W, the red button and Quit all come through here.
    @objc func discard(_ s: Any?) { if windowShouldClose(window!) { close() } }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard canvas.hasUnsavedWork else { return true }
        let a = NSAlert()
        a.messageText = canvas.hasChanges ? "Save your marked-up screenshot?" : "Save your screenshot?"
        a.informativeText = "If you don't save, it's gone."
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Don't Save").hasDestructiveAction = true
        switch a.runModal() {
        case .alertFirstButtonReturn: save(nil); return false       // save closes the window itself
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    /// Before quitting: asks about each edited screenshot. False if the person cancelled.
    static func closeAll() -> Bool {
        for e in open where e.canvas.hasUnsavedWork {
            e.window?.makeKeyAndOrderFront(nil)
            e.discard(nil)
            if open.contains(where: { $0 === e }) { return false }
        }
        return true
    }

    func handleKey(_ e: NSEvent) -> Bool {
        if canvas.isEditingText { return false }
        let cmd = e.modifierFlags.contains(.command), shift = e.modifierFlags.contains(.shift)
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if cmd {
            switch ch {
            case "z": shift ? canvas.redo() : canvas.undo(); return true
            case "c": shift ? copyText(nil) : copyOnly(nil); return true
            case "s": save(nil); return true
            case "p": pin(nil); return true
            case "w": discard(nil); return true
            default: return false
            }
        }
        switch e.keyCode {
        case 36, 76: save(nil); return true                       // Return
        case 53:                                                   // Esc: drop selection, then crop, then close
            if canvas.selected != nil { canvas.deselect(); refreshButtons(); return true }
            if canvas.tool == .crop, canvas.crop != nil { canvas.resetCrop(); return true }
            discard(nil); return true
        case 51, 117:                                              // Delete
            if canvas.selected != nil { deleteSelected(nil) } else { canvas.undo() }
            return true
        default: break
        }
        if ch == "[" { setSize(canvas.sizeIndex - 1); return true }
        if ch == "]" { setSize(canvas.sizeIndex + 1); return true }
        if let t = Tool.allCases.first(where: { $0.key == ch }) { setTool(t); return true }
        if let n = Int(ch), n >= 1, n <= palette.count { setColor(n - 1); return true }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        EditorWindowController.open.removeAll { $0 === self }
    }
}

final class EditorWindow: NSWindow {
    weak var editor: EditorWindowController?
    override func keyDown(with event: NSEvent) {
        if editor?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), editor?.handleKey(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// Keeps the canvas at the image's aspect ratio, centered.
final class AspectHolder: NSView {
    let canvas: CanvasView
    let imageSize: NSSize
    init(canvas: CanvasView, imageSize: NSSize) {
        self.canvas = canvas; self.imageSize = imageSize
        super.init(frame: .zero)
        addSubview(canvas)
        canvas.wantsLayer = true
        canvas.shadow = NSShadow()
        canvas.layer?.shadowOpacity = 0.25; canvas.layer?.shadowRadius = 8; canvas.layer?.shadowOffset = .zero
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let b = bounds.insetBy(dx: 14, dy: 14)
        let s = min(b.width / imageSize.width, b.height / imageSize.height)
        let w = (imageSize.width * s).rounded(), h = (imageSize.height * s).rounded()
        canvas.frame = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        canvas.needsDisplay = true
    }
    override func resizeSubviews(withOldSize oldSize: NSSize) { super.resizeSubviews(withOldSize: oldSize); needsLayout = true }
}

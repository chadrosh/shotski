import AppKit
import ScreenCaptureKit

enum CaptureMode { case screenshot, video, gif, scroll
    var label: String {
        switch self {
        case .screenshot: return "Screenshot"
        case .video: return "Video (MP4)"
        case .gif: return "GIF"
        case .scroll: return "Scrolling capture"
        }
    }
}

/// A window on screen, from CGWindowList (front-to-back order), in Cocoa global coordinates.
struct OnScreenWindow {
    let id: CGWindowID
    let frame: NSRect
    let owner: String
    let title: String
}

/// Drives one capture: overlay on every screen → selection → screenshot editor or recording.
final class CaptureController {
    static let shared = CaptureController()
    private var overlays: [OverlayWindow] = []
    private(set) var mode: CaptureMode = .screenshot
    private var windows: [OnScreenWindow] = []
    private var sourceApp = ""
    private var sourceTitle = ""
    var isActive: Bool { !overlays.isEmpty }

    /// Primary screen height, for flipping between Cocoa (bottom-left) and CG (top-left) coordinates.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func cocoaToCG(_ r: NSRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
    static func cgToCocoa(_ r: CGRect) -> NSRect {
        NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    func start(mode: CaptureMode = .screenshot) {
        if Recorder.shared.isRecording { Recorder.shared.stop(); return }
        if isActive { cancel(); return }
        if let s = ScrollCapture.current {
            guard !s.isRunning else { Toast.show("Finish the scrolling capture first: press Done or Cancel"); return }
            s.dismiss()
        }
        RecordSetup.current?.dismiss()
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            Toast.show("Allow Shotski in System Settings → Privacy & Security → Screen Recording, then reopen it.", seconds: 5)
            return
        }
        self.mode = mode
        let front = NSWorkspace.shared.frontmostApplication
        sourceApp = front?.localizedName ?? ""
        windows = CaptureController.listWindows()
        sourceTitle = Settings.storeWindowTitles ? windows.first(where: { $0.owner == sourceApp })?.title ?? "" : ""

        for screen in NSScreen.screens {
            let w = OverlayWindow(screen: screen, controller: self)
            overlays.append(w)
            w.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        // Key window = the screen under the mouse, so keyboard shortcuts work right away.
        let mouse = NSEvent.mouseLocation
        (overlays.first { $0.frame.contains(mouse) } ?? overlays.first)?.makeKey()
        NSCursor.crosshair.set()
    }

    func setMode(_ m: CaptureMode) {
        mode = m
        overlays.forEach { $0.overlayView.needsDisplay = true }
    }

    func cancel() {
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        NSCursor.arrow.set()
    }

    /// Topmost normal window under a point (Cocoa global coords), excluding our own.
    func window(at p: NSPoint) -> OnScreenWindow? {
        windows.first { $0.frame.contains(p) }
    }

    static func listWindows() -> [OnScreenWindow] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return info.compactMap { d in
            guard (d[kCGWindowLayer as String] as? Int) == 0,
                  (d[kCGWindowOwnerPID as String] as? Int32) != me,
                  let b = d[kCGWindowBounds as String] as? [String: CGFloat],
                  let id = d[kCGWindowNumber as String] as? CGWindowID else { return nil }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard r.width > 40, r.height > 40 else { return nil }
            return OnScreenWindow(id: id, frame: cgToCocoa(r),
                                  owner: d[kCGWindowOwnerName as String] as? String ?? "",
                                  title: d[kCGWindowName as String] as? String ?? "")
        }
    }

    /// Called by an overlay when the user finishes a drag (rect) or clicks a window.
    func finish(rect: NSRect?, window: OnScreenWindow?) {
        let mode = self.mode
        cancel()
        var app = sourceApp, title = sourceTitle
        if let window { app = window.owner; title = Settings.storeWindowTitles ? window.title : "" }
        var target = rect ?? window?.frame ?? .zero
        // Areas are grabbed from one display, so keep only the part that's on it. (A clicked window is grabbed whole.)
        if rect != nil || mode == .scroll, let s = Grabber.screen(for: target) { target = target.intersection(s.frame) }
        guard target.width >= 4, target.height >= 4 else { return }

        // Give the overlays a moment to leave the screen before grabbing pixels.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            Task { @MainActor in
                do {
                    switch mode {
                    case .screenshot:
                        let (img, scale) = if let window, rect == nil { try await Grabber.window(window) }
                                           else { try await Grabber.area(target) }
                        EditorWindowController.open(image: img, pointScale: scale, sourceApp: app, windowTitle: title)
                    case .video, .gif:
                        // Don't start yet: show the area with a Start button and the sound choices.
                        guard !Recorder.shared.isBusy else { Toast.show("The last recording is still being saved. Try again in a moment.", seconds: 3); return }
                        RecordSetup.show(rect: target, windowID: rect == nil ? window?.id : nil, gif: mode == .gif, sourceApp: app, windowTitle: title)
                    case .scroll:
                        ScrollCapture.show(rect: target, sourceApp: app, windowTitle: title)
                    }
                } catch {
                    Toast.show("Capture failed: \(error.localizedDescription)", seconds: 4)
                }
            }
        }
    }
}

/// ScreenCaptureKit helpers.
enum Grabber {
    enum Err: LocalizedError { case noDisplay, noWindow
        var errorDescription: String? { self == .noDisplay ? "No display found for that area" : "Window not found" }
    }

    /// The NSScreen that holds most of `rect`.
    static func screen(for rect: NSRect) -> NSScreen? {
        NSScreen.screens.max { a, b in
            a.frame.intersection(rect).area < b.frame.intersection(rect).area
        }
    }

    static func display(for screen: NSScreen, in content: SCShareableContent) -> SCDisplay? {
        let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        return content.displays.first { $0.displayID == num }
    }

    /// Filter + source rect (display-local, top-left points) for an area in Cocoa global coordinates.
    static func setup(for rect: NSRect) async throws -> (SCContentFilter, CGRect, CGFloat, SCDisplay) {
        guard let screen = screen(for: rect) else { throw Err.noDisplay }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = display(for: screen, in: content) else { throw Err.noDisplay }
        let clipped = rect.intersection(screen.frame)
        guard !clipped.isNull, clipped.width >= 2, clipped.height >= 2 else { throw Err.noDisplay }    // that display was unplugged
        // Display-local, top-left origin.
        let local = CGRect(x: clipped.minX - screen.frame.minX,
                           y: screen.frame.maxY - clipped.maxY,
                           width: clipped.width, height: clipped.height)
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        return (filter, local, screen.backingScaleFactor, display)
    }

    /// Filter for one window on its own (nothing behind or in front of it), and its pixels per point.
    static func windowFilter(_ id: CGWindowID) async throws -> (SCContentFilter, CGFloat) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let w = content.windows.first(where: { $0.windowID == id }) else { throw Err.noWindow }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        return (filter, max(CGFloat(filter.pointPixelScale), 1))
    }

    /// The image and its pixels per point.
    static func area(_ rect: NSRect) async throws -> (CGImage, CGFloat) {
        let (filter, local, scale, _) = try await setup(for: rect)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = local
        cfg.width = Int((local.width * scale).rounded())
        cfg.height = Int((local.height * scale).rounded())
        cfg.showsCursor = false
        cfg.captureResolution = .best
        return (try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg), scale)
    }

    static func window(_ w: OnScreenWindow) async throws -> (CGImage, CGFloat) {
        let (filter, scale) = try await windowFilter(w.id)
        let cfg = SCStreamConfiguration()
        cfg.width = Int((filter.contentRect.width * scale).rounded())
        cfg.height = Int((filter.contentRect.height * scale).rounded())
        guard cfg.width > 0, cfg.height > 0 else { throw Err.noWindow }
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        cfg.captureResolution = .best
        return (try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg), scale)
    }
}

extension NSRect { var area: CGFloat { isNull ? 0 : width * height } }

// MARK: - Overlay

final class OverlayWindow: NSWindow {
    let overlayView: OverlayView
    init(screen: NSScreen, controller: CaptureController) {
        overlayView = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), controller: controller, screenFrame: screen.frame)
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = overlayView
        setFrame(screen.frame, display: false)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayView: NSView {
    weak var controller: CaptureController?
    let screenFrame: NSRect
    private var dragStart: NSPoint?      // global
    private var dragNow: NSPoint?
    private var hovered: OnScreenWindow?
    private var tracking: NSTrackingArea?

    init(frame: NSRect, controller: CaptureController, screenFrame: NSRect) {
        self.controller = controller
        self.screenFrame = screenFrame
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .cursorUpdate], owner: self)
        addTrackingArea(tracking!)
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    private func global(_ e: NSEvent) -> NSPoint { NSEvent.mouseLocation }
    private func toLocal(_ r: NSRect) -> NSRect { r.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY) }

    /// The dragged area, kept to the display the drag began on: what you see outlined is what you get.
    var selection: NSRect? {
        guard let a = dragStart, let b = dragNow else { return nil }
        return OverlayView.selection(from: a, to: b, screens: NSScreen.screens.map(\.frame))
    }
    static func selection(from a: NSPoint, to b: NSPoint, screens: [NSRect]) -> NSRect {
        let r = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        guard let s = screens.first(where: { NSMouseInRect(a, $0, false) || $0.contains(a) }) else { return r }
        let c = r.intersection(s)
        return c.isNull ? NSRect(origin: a, size: .zero) : c
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        let h = controller?.window(at: global(event))
        if h?.id != hovered?.id { hovered = h; redrawAll() }
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        dragStart = global(event); dragNow = dragStart
        redrawAll()
    }
    override func mouseDragged(with event: NSEvent) {
        dragNow = global(event)
        redrawAll()
    }
    override func mouseUp(with event: NSEvent) {
        dragNow = global(event)
        if let s = selection, s.width > 4, s.height > 4 {
            controller?.finish(rect: s.integral, window: nil)
        } else if let w = controller?.window(at: global(event)) {
            controller?.finish(rect: nil, window: w)   // click = capture that window
        } else {
            dragStart = nil; dragNow = nil; redrawAll()
        }
    }
    override func rightMouseDown(with event: NSEvent) { controller?.cancel() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: controller?.cancel()                              // Esc
        case 9: controller?.setMode(.video)                        // V
        case 5: controller?.setMode(.gif)                          // G
        case 1: controller?.setMode(.screenshot)                   // S
        case 37: controller?.setMode(.scroll)                      // L (long page)
        case 36, 76:                                               // Return: capture the whole screen
            // The keys go to one overlay, but the pointer may have moved to another display since.
            let mouse = NSEvent.mouseLocation
            let here = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            controller?.finish(rect: here?.frame ?? screenFrame, window: nil)
        default: super.keyDown(with: event)
        }
    }

    /// Selection state is shared through the controller's overlays; every screen redraws.
    private func redrawAll() {
        for w in NSApp.windows.compactMap({ $0 as? OverlayWindow }) {
            let v = w.overlayView
            if v !== self { v.dragStart = dragStart; v.dragNow = dragNow; v.hovered = hovered }
            v.needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill()

        var highlight: NSRect?
        if let s = selection, s.width > 1 || s.height > 1 { highlight = s }
        else if dragStart == nil, let h = hovered { highlight = h.frame }

        if let g = highlight {
            let r = toLocal(g).intersection(bounds)
            if !r.isNull {
                NSGraphicsContext.current?.compositingOperation = .clear
                NSColor.clear.setFill(); r.fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                let accent = (controller?.mode == .video || controller?.mode == .gif) ? NSColor.systemRed : NSColor.systemBlue
                accent.setStroke()
                let p = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)); p.lineWidth = selection != nil ? 1.5 : 3; p.stroke()
                if selection != nil { drawLabel("\(Int(g.width)) × \(Int(g.height))", near: r) }
            }
        }
        drawHint()
    }

    private func drawLabel(_ s: String, near r: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white]
        let size = (s as NSString).size(withAttributes: attrs)
        var o = NSPoint(x: r.maxX - size.width - 10, y: r.minY - size.height - 10)
        if o.y < 4 { o.y = r.minY + 6 }
        let bg = NSRect(x: o.x - 6, y: o.y - 3, width: size.width + 12, height: size.height + 6)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 5, yRadius: 5).fill()
        (s as NSString).draw(at: o, withAttributes: attrs)
    }

    private func drawHint() {
        guard let mode = controller?.mode else { return }
        let mouse = NSEvent.mouseLocation
        guard screenFrame.contains(mouse) || NSScreen.screens.count == 1 else { return }
        let text = "\(mode.label)  ·  drag an area or click a window  ·  S screenshot  V video  G GIF  L scrolling  ↩ full screen  esc cancel"
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let o = NSPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - 70)
        let bg = NSRect(x: o.x - 14, y: o.y - 8, width: size.width + 28, height: size.height + 16)
        (mode == .video || mode == .gif ? NSColor.systemRed.withAlphaComponent(0.85) : mode == .scroll ? NSColor.systemBlue.withAlphaComponent(0.85) : NSColor.black.withAlphaComponent(0.78)).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 10, yRadius: 10).fill()
        (text as NSString).draw(at: o, withAttributes: attrs)
    }
}

import AppKit

/// Small HUD message at the bottom of the screen.
enum Toast {
    private static var window: NSWindow?
    private static var hideWork: DispatchWorkItem?
    static var enabled = true       // off in self-tests

    static func show(_ text: String, detail: String? = nil, seconds: Double = 1.6) {
        DispatchQueue.main.async {
            guard enabled, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
            window?.orderOut(nil)
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 14, weight: .semibold)
            label.textColor = .white
            label.maximumNumberOfLines = 3
            label.preferredMaxLayoutWidth = 520
            let stack = NSStackView(views: [label])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 2
            if let detail {
                let d = NSTextField(labelWithString: detail)
                d.font = .systemFont(ofSize: 11); d.textColor = NSColor.white.withAlphaComponent(0.7)
                d.lineBreakMode = .byTruncatingMiddle
                d.preferredMaxLayoutWidth = 520
                stack.addArrangedSubview(d)
            }
            stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
            let size = stack.fittingSize
            let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.minY + 60,
                               width: min(size.width, 560), height: size.height)
            let w = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isOpaque = false; w.backgroundColor = .clear; w.level = .statusBar; w.ignoresMouseEvents = true
            w.hasShadow = true
            w.collectionBehavior = [.canJoinAllSpaces, .stationary]
            let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
            bg.material = .hudWindow; bg.state = .active; bg.blendingMode = .behindWindow
            bg.wantsLayer = true; bg.layer?.cornerRadius = 12; bg.layer?.masksToBounds = true
            bg.appearance = NSAppearance(named: .darkAqua)
            stack.frame = bg.bounds; stack.autoresizingMask = [.width, .height]
            bg.addSubview(stack)
            w.contentView = bg
            w.orderFrontRegardless()
            window = w
            hideWork?.cancel()
            let work = DispatchWorkItem { window?.orderOut(nil); window = nil }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }
}

/// A capture floating above everything. Drag to move, scroll to zoom, double-click or Esc to close.
final class PinWindow: NSPanel {
    static var pins: [PinWindow] = []
    let image: CGImage
    private let pxScale: CGFloat

    static func show(_ img: CGImage, pxScale: CGFloat) {
        let size = NSSize(width: CGFloat(img.width) / pxScale, height: CGFloat(img.height) / pxScale)
        let mouse = NSEvent.mouseLocation
        let p = PinWindow(image: img, pxScale: pxScale, frame: NSRect(x: mouse.x - size.width / 2, y: mouse.y - size.height / 2, width: size.width, height: size.height))
        pins.append(p)
        p.orderFrontRegardless()
        p.makeKey()
    }

    init(image: CGImage, pxScale: CGFloat, frame: NSRect) {
        self.image = image; self.pxScale = pxScale
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        level = .floating
        isMovableByWindowBackground = true
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = NSImageView(frame: NSRect(origin: .zero, size: frame.size))
        v.image = NSImage(cgImage: image, size: frame.size)
        v.imageScaling = .scaleProportionallyUpOrDown
        v.autoresizingMask = [.width, .height]
        v.wantsLayer = true
        v.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
        v.layer?.borderWidth = 1
        contentView = v
        contentAspectRatio = frame.size
    }
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
            Toast.show(Library.copyImage(image, pxScale: pxScale) ? "Copied" : "Couldn't copy")
        } else { super.keyDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { closePin() } else { super.mouseDown(with: event) }
    }
    override func scrollWheel(with event: NSEvent) {
        let f = 1 + event.scrollingDeltaY * 0.01
        var r = frame
        let w = max(80, r.width * f), h = w * (r.height / r.width)
        r.origin.x += (r.width - w) / 2; r.origin.y += (r.height - h) / 2
        r.size = NSSize(width: w, height: h)
        setFrame(r, display: true)
    }
    func closePin() { orderOut(nil); PinWindow.pins.removeAll { $0 === self } }
}

/// Window that waits for a key combo and hands it back.
final class ShortcutRecorder: NSWindowController, NSWindowDelegate {
    private var monitor: Any?
    private var done: ((Shortcut?) -> Void)?

    static var current: ShortcutRecorder?

    static func ask(title: String, current s: Shortcut, done: @escaping (Shortcut?) -> Void) {
        current?.finish(nil)
        let r = ShortcutRecorder(title: title, current: s)
        r.done = done
        current = r
        r.showWindow(nil)
        r.window?.center()
        NSApp.activate(ignoringOtherApps: true)
        r.window?.makeKeyAndOrderFront(nil)
    }

    init(title: String, current s: Shortcut) {
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 130), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = title
        super.init(window: w)
        w.delegate = self
        let label = NSTextField(wrappingLabelWithString: "Press the new shortcut (use ⌘, ⌥, ⌃ or ⇧ with a key).\nNow: \(s.display)     Esc to cancel")
        label.alignment = .center
        label.frame = NSRect(x: 20, y: 30, width: 340, height: 70)
        w.contentView?.addSubview(label)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            // Only keys meant for this window: the library and editor may be open too.
            guard let self, e.window === self.window else { return e }
            if e.keyCode == 53 { self.finish(nil); return nil }
            let mods = Shortcut.carbonMods(e.modifierFlags)
            guard mods != 0 else { NSSound.beep(); return nil }
            self.finish(Shortcut(keyCode: UInt32(e.keyCode), modifiers: mods))
            return nil
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) { finish(nil) }      // the red button

    private func finish(_ s: Shortcut?) {
        guard let callback = done else { return }
        done = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if ShortcutRecorder.current === self { ShortcutRecorder.current = nil }
        close()
        callback(s)
    }
}

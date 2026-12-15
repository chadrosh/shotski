import AppKit
import AVFoundation

/// After you pick an area for a video or GIF: the area stays outlined, and a bar under it
/// has the microphone choice, computer sound, and a Start button. Nothing records until you press Start (or ↩).
final class RecordSetup: NSObject {
    static var current: RecordSetup?

    private let rect: NSRect
    private let windowID: CGWindowID?       // set when you clicked a window rather than dragging an area
    private let gif: Bool
    private let sourceApp: String, windowTitle: String
    private var outline: NSWindow?
    private var bar: SetupBar?
    private var micPopup: NSPopUpButton!
    private var systemBox: NSButton!
    private var waitingForPermission = false

    static func show(rect: NSRect, windowID: CGWindowID? = nil, gif: Bool, sourceApp: String, windowTitle: String) {
        current?.dismiss()
        let s = RecordSetup(rect: rect, windowID: windowID, gif: gif, sourceApp: sourceApp, windowTitle: windowTitle)
        current = s
        s.present()
    }

    private init(rect: NSRect, windowID: CGWindowID?, gif: Bool, sourceApp: String, windowTitle: String) {
        self.rect = rect; self.windowID = windowID; self.gif = gif; self.sourceApp = sourceApp; self.windowTitle = windowTitle
    }

    static func microphones() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }

    private func present() {
        // Dashed outline of the chosen area (ignores clicks; our windows are left out of the recording).
        let r = rect.insetBy(dx: -3, dy: -3)
        let o = NSWindow(contentRect: r, styleMask: .borderless, backing: .buffered, defer: false)
        o.isOpaque = false; o.backgroundColor = .clear; o.ignoresMouseEvents = true
        o.level = .statusBar; o.hasShadow = false
        o.collectionBehavior = [.canJoinAllSpaces, .stationary]
        let v = DashedBox(frame: NSRect(origin: .zero, size: r.size))
        o.contentView = v
        o.orderFrontRegardless()
        outline = o

        // Control bar.
        let stack = NSStackView()
        stack.orientation = .horizontal; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 10)

        let label = NSTextField(labelWithString: "\(gif ? "GIF" : "Video")\(windowID == nil ? "" : " of this window")  \(Int(rect.width))×\(Int(rect.height))")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(label)

        if !gif {
            let micIcon = NSImageView(image: NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Microphone")!)
            micIcon.contentTintColor = .secondaryLabelColor
            stack.addArrangedSubview(micIcon)
            micPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            micPopup.addItem(withTitle: "No microphone")
            for m in RecordSetup.microphones() {
                // Added as items, not titles: two mics can share a name.
                let item = NSMenuItem(title: m.localizedName, action: nil, keyEquivalent: "")
                item.representedObject = m.uniqueID
                micPopup.menu?.addItem(item)
                if m.uniqueID == Settings.micID { micPopup.select(item) }
            }
            micPopup.setAccessibilityLabel("Microphone")
            micPopup.target = self; micPopup.action = #selector(micChanged)
            micPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 230).isActive = true
            stack.addArrangedSubview(micPopup)

            systemBox = NSButton(checkboxWithTitle: windowID == nil ? "Computer sound" : "This app's sound", target: self, action: #selector(systemChanged))
            systemBox.state = Settings.systemAudio ? .on : .off
            stack.addArrangedSubview(systemBox)
        } else {
            let note = NSTextField(labelWithString: "GIFs have no sound")
            note.textColor = .secondaryLabelColor; note.font = .systemFont(ofSize: 12)
            stack.addArrangedSubview(note)
        }

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelTapped))
        cancel.bezelStyle = .rounded
        stack.addArrangedSubview(cancel)

        let start = NSButton(title: "", target: self, action: #selector(startTapped))
        start.isBordered = false
        start.focusRingType = .none
        start.wantsLayer = true
        start.layer?.backgroundColor = NSColor.systemRed.cgColor
        start.layer?.cornerRadius = 7
        start.attributedTitle = NSAttributedString(string: "●  Start recording  ↩", attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
        start.widthAnchor.constraint(equalToConstant: 180).isActive = true
        start.heightAnchor.constraint(equalToConstant: 28).isActive = true
        start.keyEquivalent = "\r"
        stack.addArrangedSubview(start)

        let size = stack.fittingSize
        let b = SetupBar(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        b.setup = self
        b.isOpaque = false; b.backgroundColor = .clear; b.hasShadow = true
        b.level = .screenSaver
        b.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow; bg.state = .active; bg.blendingMode = .behindWindow
        bg.wantsLayer = true; bg.layer?.cornerRadius = 12; bg.layer?.masksToBounds = true
        stack.frame = bg.bounds; stack.autoresizingMask = [.width, .height]
        bg.addSubview(stack)
        b.contentView = bg

        // Under the area if there's room, else above it, else inside the bottom edge. Always on screen.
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
        b.makeFirstResponder(start)
        bar = b
    }

    /// The mic showing in the menu. A remembered mic that's unplugged isn't in the menu, so it can't be recorded by surprise.
    private var chosenMic: String? { gif ? nil : micPopup.selectedItem?.representedObject as? String }

    @objc private func micChanged() {
        Settings.micID = chosenMic
        if chosenMic != nil { RecordSetup.askMicPermission { _ in } }
    }
    @objc private func systemChanged() { Settings.systemAudio = systemBox.state == .on }
    @objc func cancelTapped() { dismiss() }

    @objc func startTapped() {
        guard !waitingForPermission else { return }
        guard let mic = chosenMic else { begin(mic: nil); return }
        waitingForPermission = true
        RecordSetup.askMicPermission { [self] allowed in
            waitingForPermission = false
            guard RecordSetup.current === self else { return }      // cancelled while macOS was asking
            guard allowed else {
                // Don't quietly record a silent video. Let the person decide.
                Toast.show("Microphone is blocked. Allow Shotski in System Settings → Privacy & Security → Microphone, or pick No microphone.", seconds: 6)
                return
            }
            guard chosenMic == mic, RecordSetup.microphones().contains(where: { $0.uniqueID == mic }) else {
                Toast.show("That microphone isn't connected any more. Pick another one.", seconds: 4)
                return
            }
            begin(mic: mic)
        }
    }

    private func begin(mic: String?) {
        let sys = !gif && systemBox.state == .on
        dismiss()
        // A beat for our windows to leave the screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
            Task { @MainActor in
                do {
                    try await Recorder.shared.start(rect: rect, windowID: windowID, gif: gif, sourceApp: sourceApp, windowTitle: windowTitle,
                                                    micID: mic, systemAudio: sys)
                    if windowID != nil { Toast.show("Recording this window. Click the menu-bar icon to stop.", seconds: 2.5) }
                } catch {
                    Toast.show("Couldn't start recording: \(error.localizedDescription)", seconds: 4)
                }
            }
        }
    }

    static func askMicPermission(_ done: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: done(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
        default: done(false)
        }
    }

    func dismiss() {
        outline?.orderOut(nil); outline = nil
        bar?.orderOut(nil); bar = nil
        if RecordSetup.current === self { RecordSetup.current = nil }
    }
}

final class SetupBar: NSPanel {
    var onCancel: (() -> Void)?
    weak var setup: RecordSetup? { didSet { onCancel = { [weak setup] in setup?.cancelTapped() } } }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }
}

private final class DashedBox: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        p.lineWidth = 2
        p.setLineDash([8, 5], count: 2, phase: 0)
        NSColor.systemRed.setStroke()
        p.stroke()
    }
}

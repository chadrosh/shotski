import AppKit
import SwiftUI
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var status: NSStatusItem!
    private var timer: Timer?
    private var captureHotkeyOK = false
    private var panel: RecentsPanel!
    private let recents = RecentsModel()
    private var debugWindow: NSWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateIcon()
        // Left click: recent captures. Right click (or ⌃-click): the settings menu.
        status.button?.target = self
        status.button?.action = #selector(statusClicked)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        panel = RecentsPanel(view: RecentsView(model: recents, actions: RecentsActions(
            capture: { [weak self] in self?.panel.orderOut(nil); self?.captureShot() },
            video: { [weak self] in self?.panel.orderOut(nil); self?.captureVideo() },
            gif: { [weak self] in self?.panel.orderOut(nil); self?.captureGIF() },
            scroll: { [weak self] in self?.panel.orderOut(nil); self?.captureScroll() },
            library: { [weak self] in self?.panel.orderOut(nil); self?.openLibrary() },
            settings: { [weak self] in self?.panel.orderOut(nil); self?.showMenu() },
            close: { [weak self] in self?.panel.orderOut(nil) })))

        registerHotkeys()
        NotificationCenter.default.addObserver(forName: Recorder.stateChanged, object: nil, queue: .main) { [weak self] _ in
            self?.recordingChanged()
        }

        // If another app held the shortcut, grab it as soon as that app quits.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.captureHotkeyOK else { return }
            self.quietHotkeyFailure = true; self.registerHotkeys(); self.quietHotkeyFailure = false
            if self.captureHotkeyOK { Toast.show("Shotski now has \(Settings.captureShortcut.display)") }
        }

        // Index whatever is already in the save folder, then OCR it in the background.
        DispatchQueue.global(qos: .utility).async {
            let added = Library.shared.importFolder()
            if added > 0 { NSLog("Shotski imported \(added) existing captures") }
            Library.shared.backfillOCR()
        }

        if CommandLine.arguments.contains("--library") { LibraryWindowController.show() }
        if let i = CommandLine.arguments.firstIndex(of: "--scrolltest"), CommandLine.arguments.count > i + 4 {
            let n = CommandLine.arguments[(i + 1)...(i + 4)].compactMap { Double($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { ScrollCapture.debugRun(NSRect(x: n[0], y: n[1], width: n[2], height: n[3])) }
        }
        if CommandLine.arguments.contains("--setup-test") {   // debug: the record setup bar
            RecordSetup.show(rect: NSRect(x: 400, y: 400, width: 700, height: 400), gif: false, sourceApp: "", windowTitle: "")
        }
        if CommandLine.arguments.contains("--open-dropdown") {   // debug: click the icon programmatically
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.statusClicked()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSLog("after 2s visible=\(self.panel.isVisible) key=\(self.panel.isKeyWindow)") }
                NSLog("icon frame \(self.status.button?.window?.frame ?? .zero)  panel frame \(self.panel.frame)  screens \(NSScreen.screens.map(\.frame))")
            }
        }
        if CommandLine.arguments.contains("--recents") {   // debug: the dropdown in a plain window
            recents.reload()
            let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 430, height: 520), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Recents test"; w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: RecentsView(model: recents, actions: RecentsActions(capture: {}, video: {}, gif: {}, scroll: {}, library: {}, settings: {}, close: {})))
            w.center(); w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            debugWindow = w
        }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--edit"), i + 1 < args.count,
           let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            EditorWindowController.open(image: img, pointScale: 2, sourceApp: "Test", windowTitle: "")
        }
    }

    private var quietHotkeyFailure = false

    func registerHotkeys() {
        let ok = HotKeys.shared.register(id: 1, Settings.captureShortcut) { CaptureController.shared.start() }
        NSLog("Shotski capture hotkey \(Settings.captureShortcut.display) registered: \(ok)")
        captureHotkeyOK = ok
        HotKeys.shared.register(id: 2, Settings.libraryShortcut) { LibraryWindowController.show() }
        if !ok && !quietHotkeyFailure {
            Toast.show("\(Settings.captureShortcut.display) is taken by another app. Quit it or pick a new shortcut from the menu bar.", seconds: 6)
        }
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if !captureHotkeyOK { quietHotkeyFailure = true; registerHotkeys(); quietHotkeyFailure = false }
        if !captureHotkeyOK {
            let warn = NSMenuItem(title: "⚠︎ \(Settings.captureShortcut.display) is held by another app", action: nil, keyEquivalent: "")
            warn.isEnabled = false; menu.addItem(warn); menu.addItem(.separator())
        }
        if Recorder.shared.isRecording {
            add(menu, "Stop recording (\(Int(Recorder.shared.elapsed))s)", #selector(stopRecording), key: "")
            menu.addItem(.separator())
        }
        add(menu, "Capture area / window\t\(Settings.captureShortcut.display)", #selector(captureShot))
        add(menu, "Record video", #selector(captureVideo))
        add(menu, "Record GIF", #selector(captureGIF))
        add(menu, "Scrolling capture (long page)", #selector(captureScroll))
        menu.addItem(.separator())
        add(menu, "Open library\t\(Settings.libraryShortcut.display)", #selector(openLibrary))
        add(menu, "Open captures folder", #selector(openFolder))
        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        add(sub, "Capture shortcut: \(Settings.captureShortcut.display)…", #selector(changeCaptureShortcut))
        add(sub, "Library shortcut: \(Settings.libraryShortcut.display)…", #selector(changeLibraryShortcut))
        add(sub, "Save to: \(Settings.saveFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))…", #selector(changeFolder))
        let vq = NSMenuItem(title: "Video quality", action: nil, keyEquivalent: "")
        let vqMenu = NSMenu()
        for q in VideoQuality.allCases {
            let i = add(vqMenu, q.label, #selector(pickVideoQuality(_:)))
            i.representedObject = q.rawValue
            i.state = Settings.videoQuality == q ? .on : .off
        }
        vq.submenu = vqMenu; sub.addItem(vq)
        let gq = NSMenuItem(title: "GIF width", action: nil, keyEquivalent: "")
        let gqMenu = NSMenu()
        for (w, label) in [(1000.0, "Small: 1000 px wide (Slack, email)"), (1600.0, "Large: 1600 px wide"), (4000.0, "Full size (largest files)")] {
            let i = add(gqMenu, label, #selector(pickGIFWidth(_:)))
            i.representedObject = w
            i.state = Settings.gifMaxWidth == CGFloat(w) ? .on : .off
        }
        gq.submenu = gqMenu; sub.addItem(gq)
        let copy = add(sub, "Copy to clipboard after saving", #selector(toggleCopy))
        copy.state = Settings.copyAfterSave ? .on : .off
        let login = add(sub, "Open at login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        sub.addItem(.separator())
        add(sub, "Re-scan captures folder", #selector(rescan))
        settings.submenu = sub
        menu.addItem(settings)
        menu.addItem(.separator())
        add(menu, "Quit Shotski", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        menu.addItem(i)
        return i
    }

    @objc func captureShot() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { CaptureController.shared.start(mode: .screenshot) } }
    @objc func captureVideo() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { CaptureController.shared.start(mode: .video) } }
    @objc func captureScroll() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { CaptureController.shared.start(mode: .scroll) } }
    @objc func captureGIF() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { CaptureController.shared.start(mode: .gif) } }
    @objc func stopRecording() { Recorder.shared.stop() }
    @objc func openLibrary() { LibraryWindowController.show() }
    @objc func openFolder() { NSWorkspace.shared.open(Settings.saveFolder) }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func pickVideoQuality(_ i: NSMenuItem) {
        if let r = i.representedObject as? String, let q = VideoQuality(rawValue: r) { Settings.videoQuality = q }
    }
    @objc func pickGIFWidth(_ i: NSMenuItem) {
        if let w = i.representedObject as? Double { Settings.gifMaxWidth = CGFloat(w) }
    }
    @objc func toggleCopy() { Settings.copyAfterSave.toggle() }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { Toast.show("Couldn't change login item: \(error.localizedDescription)", seconds: 4) }
    }

    @objc func rescan() {
        DispatchQueue.global(qos: .utility).async {
            let n = Library.shared.importFolder()
            Library.shared.backfillOCR()
            Toast.show(n == 0 ? "Library is up to date" : "Added \(n) captures")
        }
    }

    @objc func changeCaptureShortcut() {
        ShortcutRecorder.ask(title: "Capture shortcut", current: Settings.captureShortcut) { s in
            guard let s else { return }
            Settings.captureShortcut = s
            self.registerHotkeys()
            Toast.show("Capture shortcut is now \(s.display)")
        }
    }
    @objc func changeLibraryShortcut() {
        ShortcutRecorder.ask(title: "Library shortcut", current: Settings.libraryShortcut) { s in
            guard let s else { return }
            Settings.libraryShortcut = s
            self.registerHotkeys()
            Toast.show("Library shortcut is now \(s.display)")
        }
    }

    @objc func changeFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = Settings.saveFolder
        p.prompt = "Save captures here"
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK, let u = p.url {
            Settings.saveFolder = u
            rescan()
        }
    }

    // MARK: menu-bar clicks

    @objc func statusClicked() {
        if Recorder.shared.isRecording { stopRecording(); return }
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true { showMenu(); return }
        if panel.isVisible { panel.orderOut(nil); return }
        recents.reload()
        panel.show(below: status.button?.window?.frame)
    }

    func showMenu() {
        let menu = NSMenu(); menu.delegate = self
        status.menu = menu
        status.button?.performClick(nil)
        status.menu = nil
    }

    // MARK: recording state in the menu bar

    private func updateIcon() {
        let rec = Recorder.shared.isRecording
        let img = NSImage(systemSymbolName: rec ? "stop.circle.fill" : "camera.viewfinder", accessibilityDescription: "Shotski")
        img?.isTemplate = !rec
        status.button?.image = img
        status.button?.contentTintColor = rec ? .systemRed : nil
        status.button?.title = rec ? " \(Int(Recorder.shared.elapsed))s" : ""
        status.button?.imagePosition = .imageLeading
    }

    private func recordingChanged() {
        timer?.invalidate(); timer = nil
        if Recorder.shared.isRecording {
            // Click the red icon to stop (handled in statusClicked).
            panel.orderOut(nil)
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateIcon() }
        }
        updateIcon()
    }
}

if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
    SelfTest.run(input: CommandLine.arguments[i + 1], output: CommandLine.arguments[i + 2]); exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--text-styles") {
    SelfTest.textStyles(input: CommandLine.arguments[i + 1], output: CommandLine.arguments[i + 2]); exit(0)
}
let app = NSApplication.shared
if SelfTest.runAsync(CommandLine.arguments) { app.setActivationPolicy(.prohibited); app.run() }
let delegate = AppDelegate()
app.delegate = delegate
app.run()

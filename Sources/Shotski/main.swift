import AppKit
import SwiftUI
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var status: NSStatusItem!
    private var timer: Timer?
    private var captureHotkeyOK = false, libraryHotkeyOK = false
    private var hotkeysOK: Bool { captureHotkeyOK && libraryHotkeyOK }
    private var quitting = false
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
            guard let self, !self.hotkeysOK else { return }
            let had = self.captureHotkeyOK
            self.registerHotkeys(quiet: true)
            if self.captureHotkeyOK, !had { Toast.show("Shotski now has \(Settings.captureShortcut.display)") }
        }

        // Index whatever is already in the save folder, then OCR it in the background.
        let folder = Settings.autoImport ? Settings.saveFolder : nil
        DispatchQueue.global(qos: .utility).async {
            let added = folder.map { Library.shared.importFolder($0) } ?? 0
            if added > 0 { NSLog("Shotski imported \(added) existing captures") }
            Library.shared.backfillOCR()
        }
        Task { await Recorder.recoverLeftovers() }
        if openedByHand { LibraryWindowController.show() }

        #if !SHOTSKI_APP
        openTestWindows()
        #endif
    }

    #if !SHOTSKI_APP
    private func openTestWindows() {
        if CommandLine.arguments.contains("--library") { LibraryWindowController.show() }
        if let i = CommandLine.arguments.firstIndex(of: "--scrolltest"), CommandLine.arguments.count > i + 4 {
            let n = SelfTest.numbers(CommandLine.arguments, after: i, count: 4)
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
    #endif

    /// Opening Shotski always shows something: on a Mac with a notch and a full menu bar, its icon can be out of sight.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        LibraryWindowController.show()
        return false
    }

    /// Opened from Finder, Spotlight or the Dock, rather than started by macOS at login.
    private var openedByHand: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == AEEventID(kAEOpenApplication) else { return false }
        return e.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue != OSType(keyAELaunchedAsLogInItem)
    }

    func registerHotkeys(quiet: Bool = false) {
        captureHotkeyOK = HotKeys.shared.register(id: 1, Settings.captureShortcut) { CaptureController.shared.start() }
        libraryHotkeyOK = HotKeys.shared.register(id: 2, Settings.libraryShortcut) { LibraryWindowController.show() }
        NSLog("Shotski hotkeys registered: capture \(captureHotkeyOK), library \(libraryHotkeyOK)")
        if !hotkeysOK && !quiet {
            let taken = captureHotkeyOK ? Settings.libraryShortcut : Settings.captureShortcut
            Toast.show("\(taken.display) is taken by another app. Quit it or pick a new shortcut from the menu bar.", seconds: 6)
        }
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if !hotkeysOK { registerHotkeys(quiet: true) }
        for (ok, s) in [(captureHotkeyOK, Settings.captureShortcut), (libraryHotkeyOK, Settings.libraryShortcut)] where !ok {
            let warn = NSMenuItem(title: "⚠︎ \(s.display) is held by another app", action: nil, keyEquivalent: "")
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
        for (w, label) in [(1000.0, "Small: 1000 px wide (Slack, email)"), (1600.0, "Large: 1600 px wide"), (4000.0, "Largest: up to 4000 px wide (big files)")] {
            let i = add(gqMenu, label, #selector(pickGIFWidth(_:)))
            i.representedObject = w
            i.state = Settings.gifMaxWidth == CGFloat(w) ? .on : .off
        }
        gq.submenu = gqMenu; sub.addItem(gq)
        let copy = add(sub, "Copy to clipboard after saving", #selector(toggleCopy))
        copy.state = Settings.copyAfterSave ? .on : .off
        let titles = add(sub, "Save window titles for searching", #selector(toggleTitles))
        titles.state = Settings.storeWindowTitles ? .on : .off
        let trash = add(sub, "Ask before moving to Trash", #selector(toggleTrash))
        trash.state = Settings.confirmTrash ? .on : .off
        let login = add(sub, "Open at login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        sub.addItem(.separator())
        add(sub, "Re-scan captures folder", #selector(rescan))
        settings.submenu = sub
        menu.addItem(settings)
        menu.addItem(.separator())
        add(menu, "About Shotski", #selector(about))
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
    /// On the next pass of the run loop: quitting from inside a main-queue block would stop a recording from finishing its save.
    @objc func quit() { NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0) }
    @objc func about() { NSApp.activate(ignoringOtherApps: true); NSApp.orderFrontStandardAboutPanel(nil) }

    /// Quitting (or logging out) never throws away edits, a scrolling capture or a recording: it asks about the first and finishes the other two.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // First, because if it can't be saved it opens in the editor, which then asks.
        if let s = ScrollCapture.current, s.isRunning { s.finish() }
        guard EditorWindowController.closeAll() else { return .terminateCancel }
        guard Recorder.shared.isBusy else { return .terminateNow }
        quitting = true
        Recorder.shared.stop(because: "Saving your recording, then quitting…")
        return .terminateLater      // recordingChanged() replies once it's saved
    }
    @objc func pickVideoQuality(_ i: NSMenuItem) {
        if let r = i.representedObject as? String, let q = VideoQuality(rawValue: r) { Settings.videoQuality = q }
    }
    @objc func pickGIFWidth(_ i: NSMenuItem) {
        if let w = i.representedObject as? Double { Settings.gifMaxWidth = CGFloat(w) }
    }
    @objc func toggleCopy() { Settings.copyAfterSave.toggle() }
    @objc func toggleTitles() { Settings.storeWindowTitles.toggle() }
    @objc func toggleTrash() { Settings.confirmTrash.toggle() }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { Toast.show("Couldn't change login item: \(error.localizedDescription)", seconds: 4) }
    }

    @objc func rescan() {
        let folder = Settings.saveFolder
        var addNew = true
        // You said no to the files that were already in this folder, so don't add them now without asking.
        if !Settings.autoImport {
            let n = (Library.media(in: folder) ?? []).filter { DB.shared.known($0.path) == nil }.count
            if n > 0 {
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = n == 1 ? "Add 1 file in “\(folder.lastPathComponent)” that isn't in your library?" : "Add \(n) files in “\(folder.lastPathComponent)” that aren't in your library?"
                a.informativeText = "Shotski would list them and read the words in the pictures, on this Mac. The files stay where they are."
                a.addButton(withTitle: "Don't Add")
                a.addButton(withTitle: n == 1 ? "Add It" : "Add Them")
                addNew = a.runModal() == .alertSecondButtonReturn
            }
        }
        DispatchQueue.global(qos: .utility).async {
            let n = Library.shared.importFolder(folder, addNew: addNew)
            DB.shared.retryFailedOCR()
            Library.shared.backfillOCR()
            Toast.show(n == 0 ? "Library is up to date" : "Added \(n) captures")
        }
    }

    @objc func changeCaptureShortcut() {
        change("Capture shortcut", get: { Settings.captureShortcut }, set: { Settings.captureShortcut = $0 },
               other: Settings.libraryShortcut, works: { self.captureHotkeyOK })
    }
    @objc func changeLibraryShortcut() {
        change("Library shortcut", get: { Settings.libraryShortcut }, set: { Settings.libraryShortcut = $0 },
               other: Settings.captureShortcut, works: { self.libraryHotkeyOK })
    }

    /// Tries the new shortcut, and puts the old one back if macOS won't give it to us.
    private func change(_ name: String, get: @escaping () -> Shortcut, set: @escaping (Shortcut) -> Void, other: Shortcut, works: @escaping () -> Bool) {
        ShortcutRecorder.ask(title: name, current: get()) { s in
            guard let s else { return }
            guard s != other else { Toast.show("Shotski already uses \(s.display) for something else", seconds: 4); return }
            let old = get()
            set(s)
            self.registerHotkeys(quiet: true)
            if works() { Toast.show("\(name) is now \(s.display)"); return }
            set(old)
            self.registerHotkeys(quiet: true)
            Toast.show("\(s.display) is taken by another app, so it's still \(old.display)", seconds: 4)
        }
    }

    @objc func changeFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = Settings.saveFolder
        p.prompt = "Save captures here"
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url, u.standardizedFileURL != Settings.saveFolder.standardizedFileURL else { return }
        // Picking a place to save isn't the same as asking to have everything there read, so ask.
        let found = Library.media(in: u), n = found?.count ?? 0
        var index = found != nil        // if the folder can't be read yet, don't add what turns up in it later
        if n > 0 {
            let a = NSAlert()
            a.messageText = "Add the \(n) pictures and videos already in “\(u.lastPathComponent)” to your library?"
            a.informativeText = "Shotski would list them and read the words in the pictures, on this Mac. The files stay where they are. New captures are always added."
            a.addButton(withTitle: "Only New Captures")
            a.addButton(withTitle: "Add Them")
            index = a.runModal() == .alertSecondButtonReturn
        }
        Settings.saveFolder = u
        Settings.autoImport = index
        if index { rescan() } else { Toast.show("New captures go to “\(u.lastPathComponent)”") }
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
        panel.orderOut(nil)         // a dropdown left open by a click would cover the menu
        let menu = NSMenu(); menu.delegate = self
        status.menu = menu
        status.button?.performClick(nil)
        status.menu = nil
    }

    // MARK: recording state in the menu bar

    private func updateIcon() {
        let rec = Recorder.shared.isRecording, saving = Recorder.shared.phase == .saving
        let img = NSImage(systemSymbolName: rec ? "stop.circle.fill" : saving ? "hourglass" : "camera.viewfinder",
                          accessibilityDescription: rec ? "Shotski: stop recording" : saving ? "Shotski: saving the recording" : "Shotski")
        img?.isTemplate = !rec
        status.button?.image = img
        status.button?.contentTintColor = rec ? .systemRed : nil
        status.button?.title = rec ? " \(Int(Recorder.shared.elapsed))s" : ""
        status.button?.imagePosition = .imageLeading
    }

    private func recordingChanged() {
        if quitting {
            if Recorder.shared.isRecording { Recorder.shared.stop() }       // it was still starting when Quit was chosen
            if !Recorder.shared.isBusy { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        timer?.invalidate(); timer = nil
        if Recorder.shared.isRecording {
            // Click the red icon to stop (handled in statusClicked).
            panel.orderOut(nil)
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateIcon() }
        }
        updateIcon()
    }
}

let app = NSApplication.shared
#if !SHOTSKI_APP
if SelfTest.run(CommandLine.arguments) { app.setActivationPolicy(.prohibited); app.run() }
#endif
let delegate = AppDelegate()
app.delegate = delegate
app.run()

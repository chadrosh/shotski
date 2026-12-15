import AppKit
import Carbon.HIToolbox

/// A global shortcut stored as a Carbon key code + Carbon modifier mask.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Shortcut.keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        let map: [UInt32: String] = [
            18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K",
            37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U",
            9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z", 49: "Space",
        ]
        return map[code] ?? "#\(code)"
    }

    /// Converts an NSEvent's modifier flags to the Carbon mask RegisterEventHotKey wants.
    static func carbonMods(_ f: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if f.contains(.command) { m |= UInt32(cmdKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.control) { m |= UInt32(controlKey) }
        return m
    }
}

enum VideoQuality: String, CaseIterable {
    case high, best
    var fps: Int { self == .best ? 60 : 30 }
    var label: String { self == .best ? "Best: 60 fps, smoothest scrolling (bigger files)" : "High: 30 fps, sharp text" }
}

enum TextEffect: String, CaseIterable {
    case plain, outline, shadow, box
    var label: String { ["Plain", "Outline", "Shadow", "Box"][TextEffect.allCases.firstIndex(of: self)!] }
}

/// How a text mark looks. `pt` is the size in screen points (Retina shots draw it at 2× pixels).
struct TextStyle: Equatable {
    var family: String
    var pt: CGFloat
    var bold: Bool
    var italic: Bool
    var effect: TextEffect
}

/// Command-line test hooks exist only in the bare SwiftPM binary (`.build/release/Shotski`). build.sh compiles them out of
/// Shotski.app: otherwise another program could launch the installed app with `--grab` and borrow the Screen Recording
/// permission you gave it.
enum Tools {
    /// Tests only: where the library, settings and clipboard live instead of the real ones.
    private(set) static var sandbox: URL?

    #if !SHOTSKI_APP
    static func useSandbox(_ dir: URL) {
        sandbox = dir
        Settings.d = UserDefaults(suiteName: dir.appendingPathComponent("settings").path)!
        Settings.saveFolder = dir.appendingPathComponent("Captures", isDirectory: true)
        Library.pasteboard = NSPasteboard(name: .init("shotski.tests.\(UUID().uuidString)"))
        Toast.enabled = false
    }
    #endif
}

enum Settings {
    fileprivate(set) static var d = UserDefaults.standard

    /// Where captures are written: ~/Pictures/Shotski unless you pick another folder in Settings.
    /// Files already in the folder are indexed where they sit.
    static var saveFolder: URL {
        get {
            if let p = d.string(forKey: "saveFolder") { return URL(fileURLWithPath: p) }
            return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Shotski")
        }
        set { d.set(newValue.path, forKey: "saveFolder") }
    }

    private static func shortcut(_ key: String, _ def: Shortcut) -> Shortcut {
        guard let data = d.data(forKey: key), let s = try? JSONDecoder().decode(Shortcut.self, from: data) else { return def }
        return s
    }
    private static func setShortcut(_ key: String, _ s: Shortcut) {
        d.set(try? JSONEncoder().encode(s), forKey: key)
    }

    /// ⌥⌘Z by default. If another app already uses it, change it from the menu bar (Settings).
    static var captureShortcut: Shortcut {
        get { shortcut("captureShortcut", Shortcut(keyCode: 6, modifiers: UInt32(cmdKey | optionKey))) }
        set { setShortcut("captureShortcut", newValue) }
    }
    /// ⌥⇧⌘L opens the library.
    static var libraryShortcut: Shortcut {
        get { shortcut("libraryShortcut", Shortcut(keyCode: 37, modifiers: UInt32(cmdKey | shiftKey | optionKey))) }
        set { setShortcut("libraryShortcut", newValue) }
    }

    /// Scrolling capture scrolls the page itself (needs Accessibility); off = you scroll by hand.
    static var autoScroll: Bool {
        get { d.object(forKey: "autoScroll") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoScroll") }
    }
    static var copyAfterSave: Bool {
        get { d.object(forKey: "copyAfterSave") as? Bool ?? true }
        set { d.set(newValue, forKey: "copyAfterSave") }
    }

    /// Pick up files that appear in the save folder by themselves. Off when you chose a folder that already
    /// had files in it and said not to index them.
    static var autoImport: Bool {
        get { d.object(forKey: "autoImport") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoImport") }
    }
    /// Window titles can hold names that aren't in the picture (or that you blacked out), so they're only kept if you ask.
    static var storeWindowTitles: Bool {
        get { d.bool(forKey: "storeWindowTitles") }
        set { d.set(newValue, forKey: "storeWindowTitles") }
    }
    static var confirmTrash: Bool {
        get { d.object(forKey: "confirmTrash") as? Bool ?? true }
        set { d.set(newValue, forKey: "confirmTrash") }
    }

    /// Microphone for videos: a device uniqueID, or nil for none.
    static var micID: String? {
        get { d.string(forKey: "micID") }
        set { d.set(newValue, forKey: "micID") }
    }
    static var systemAudio: Bool {
        get { d.bool(forKey: "systemAudio") }
        set { d.set(newValue, forKey: "systemAudio") }
    }

    static var videoQuality: VideoQuality {
        get { VideoQuality(rawValue: d.string(forKey: "videoQuality") ?? "") ?? .high }
        set { d.set(newValue.rawValue, forKey: "videoQuality") }
    }
    static var gifFPS: Double { 15 }
    static let gifWidths: [Double] = [1000, 1600, 4000]
    static var gifMaxWidth: CGFloat {
        get {
            let w = d.object(forKey: "gifMaxWidth") as? Double ?? 1600
            return gifWidths.contains(w) ? CGFloat(w) : 1600
        }
        set { d.set(Double(newValue), forKey: "gifMaxWidth") }
    }

    static var lastSizeIndex: Int {
        get { min(max(d.object(forKey: "lastSizeIndex") as? Int ?? 1, 0), sizeSteps.count - 1) }
        set { d.set(newValue, forKey: "lastSizeIndex") }
    }

    static var textFontName: String { "HelveticaNeue-Bold" }

    static var textStyle: TextStyle {
        get {
            let pt = d.object(forKey: "textPt") as? Double ?? 24
            return TextStyle(family: d.string(forKey: "textFamily") ?? "Helvetica Neue",
                             pt: (6.0...400.0).contains(pt) ? CGFloat(pt) : 24,
                             bold: d.object(forKey: "textBold") as? Bool ?? true,
                             italic: d.bool(forKey: "textItalic"),
                             effect: TextEffect(rawValue: d.string(forKey: "textEffect") ?? "") ?? .outline)
        }
        set {
            d.set(newValue.family, forKey: "textFamily"); d.set(Double(newValue.pt), forKey: "textPt")
            d.set(newValue.bold, forKey: "textBold"); d.set(newValue.italic, forKey: "textItalic")
            d.set(newValue.effect.rawValue, forKey: "textEffect")
        }
    }

    static var lastColorIndex: Int {
        get { min(max(d.integer(forKey: "lastColorIndex"), 0), palette.count - 1) }
        set { d.set(newValue, forKey: "lastColorIndex") }
    }
}

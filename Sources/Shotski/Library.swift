import AppKit
import Vision
import AVFoundation
import ImageIO

/// Writes captures to disk, records them in the DB, and runs OCR in the background.
final class Library {
    static let shared = Library()
    private let ocrQueue = DispatchQueue(label: "shotski.ocr", qos: .utility)
    private var ocrRunning = false      // only touched on ocrQueue
    static let changed = Notification.Name("ShotskiLibraryChanged")

    // MARK: names

    /// "Screen Shot 2026-12-08 at 3.05.59 PM.png" — same pattern the folder already uses.
    static func fileName(prefix: String, ext: String, date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        return "\(prefix) \(f.string(from: date)).\(ext)"
    }

    static func uniqueURL(_ name: String, in folder: URL) -> URL {
        var url = folder.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(n)).\(ext)"); n += 1
        }
        return url
    }

    /// A private spot on the same disk as `folder` to write a file before it shows up there finished.
    static func stage(for folder: URL, ext: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        return dir.appendingPathComponent("output.\(ext)")
    }
    static func unstage(_ staged: URL) { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }

    /// Moves a finished file into `folder` under a free name. Never replaces a file; on error the source is still there.
    static func place(_ file: URL, as name: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for attempt in 0... {
            let dest = uniqueURL(name, in: folder)
            do { try FileManager.default.moveItem(at: file, to: dest); return dest }
            catch CocoaError.fileWriteFileExists where attempt < 20 { continue }   // someone took the name first
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Image pixels per screen point. Shotski and macOS tag Retina shots 144 DPI; untagged files go by size.
    static func pxScale(_ src: CGImageSource, width: Int, height: Int) -> CGFloat {
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        if let dpi = (props?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue {
            if abs(dpi - 144) < 1 { return 2 }
            if abs(dpi - 72) < 1 { return 1 }
        }
        return (width >= 2200 || height >= 1400) ? 2 : 1
    }

    /// Opens an image file with its scale.
    static func load(_ url: URL) -> (image: CGImage, pxScale: CGFloat)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return (img, pxScale(src, width: img.width, height: img.height))
    }

    static func pixelSize(_ url: URL) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    // MARK: save

    /// Saves a PNG, adds it to the library, queues OCR. Returns the file URL.
    @discardableResult
    func savePNG(_ image: CGImage, sourceApp: String, windowTitle: String, pxScale: CGFloat = 1) -> URL? {
        let folder = Settings.saveFolder
        // Written elsewhere and moved in when complete, so a full disk can't leave half a PNG in your folder.
        guard let staged = try? Library.stage(for: folder, ext: "png") else { return nil }
        defer { Library.unstage(staged) }
        guard let dest = CGImageDestinationCreateWithURL(staged as CFURL, "public.png" as CFString, 1, nil) else { return nil }
        // Tag Retina shots at 144 DPI so they paste into docs at their real size, with every pixel kept.
        let dpi = 72 * max(pxScale, 1)
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let url = try? Library.place(staged, as: Library.fileName(prefix: "Screen Shot", ext: "png"), in: folder) else { return nil }
        let id = DB.shared.insert(path: url.path, kind: "png", createdAt: Date(), width: image.width, height: image.height,
                                  bytes: fileSize(url), sourceApp: sourceApp, windowTitle: windowTitle, modified: Library.modified(url))
        if id > 0 { ocr(id: id, url: url) } else { Library.reportNotIndexed() }
        NotificationCenter.default.post(name: Library.changed, object: nil)
        return url
    }

    /// When a file last changed, or 0 if macOS won't say.
    private static func modified(_ url: URL) -> Double {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
    }

    func addRecording(_ url: URL, kind: String, width: Int, height: Int, sourceApp: String, windowTitle: String) {
        let id = DB.shared.insert(path: url.path, kind: kind, createdAt: Date(), width: width, height: height,
                                  bytes: fileSize(url), sourceApp: sourceApp, windowTitle: windowTitle)
        if id == 0 { Library.reportNotIndexed() }
        NotificationCenter.default.post(name: Library.changed, object: nil)
    }

    /// The file itself is fine; only the library entry is missing. Shown after the "Saved" message.
    private static func reportNotIndexed() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            Toast.show("Saved to your folder, but it couldn't be added to the library. Check your disk space, then use Re-scan in Settings.", seconds: 6)
        }
    }

    func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    // MARK: import existing folder

    static let mediaTypes = ["png", "jpg", "jpeg", "gif", "mp4", "mov"]

    /// Pictures and videos sitting directly in a folder. Subfolders, hidden files and links are left out.
    /// Nil if the folder can't be read.
    static func media(in folder: URL) -> [URL]? {
        // Read through a linked folder, but name the files the way they were saved: by the path you picked.
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder.resolvingSymlinksInPath(),
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return nil }
        return items.filter { url in
            guard mediaTypes.contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return v.isRegularFile == true && v.isSymbolicLink != true
        }.map { folder.appendingPathComponent($0.lastPathComponent) }
    }

    /// Indexes every capture already in the save folder (in place — nothing is moved or renamed), and
    /// re-reads files whose contents changed since. Returns how many new files were added.
    /// With `addNew` off, it only looks at files the library already has.
    @discardableResult
    func importFolder(_ folder: URL = Settings.saveFolder, addNew: Bool = true) -> Int {
        var added = 0, changed = 0
        var dates: [(id: Int64, modified: Double)] = []
        for url in Library.media(in: folder) ?? [] {
            let vals = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
            let bytes = Int64(vals?.fileSize ?? 0), modified = Library.modified(url)
            let known = DB.shared.known(url.path)
            if known == nil, !addNew { continue }
            if let known {
                if bytes == 0 { continue }
                if known.bytes == bytes {
                    if modified == 0 || known.modified == modified { continue }
                    if known.modified == 0 || known.kind == "mp4" { dates.append((known.id, modified)); continue }
                }
            }
            let kind: String
            switch url.pathExtension.lowercased() {
            case "gif": kind = "gif"
            case "mp4", "mov": kind = "mp4"
            default: kind = "png"
            }
            let (w, h) = kind == "mp4" ? (0, 0) : Library.pixelSize(url) ?? (0, 0)
            if let known {
                // Say you blacked something out in Preview: the old words must not stay searchable.
                if kind != "mp4", DB.shared.fileChanged(known.id, width: w, height: h, bytes: bytes, modified: modified) { changed += 1 }
                continue
            }
            let date = Library.dateFromName(url.lastPathComponent) ?? vals?.creationDate ?? Date()
            guard DB.shared.insert(path: url.path, kind: kind, createdAt: date, width: w, height: h, bytes: bytes, modified: modified) > 0 else {
                Library.reportNotIndexed(); break
            }
            added += 1
        }
        DB.shared.noteDates(dates)
        if added + changed > 0 { DispatchQueue.main.async { NotificationCenter.default.post(name: Library.changed, object: nil) } }
        return added
    }

    /// Parses "Screen Shot 2026-10-02 at 3.05.59 PM.png".
    static func dateFromName(_ name: String) -> Date? {
        guard let r = name.range(of: #"\d{4}-\d{2}-\d{2} at \d{1,2}\.\d{2}\.\d{2} [AP]M"#, options: .regularExpression) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        return f.date(from: String(name[r]))
    }

    // MARK: OCR (on-device, Vision)

    func ocr(id: Int64, url: URL) {
        ocrQueue.async {
            Library.readText(id: id, url: url)
            DispatchQueue.main.async { NotificationCenter.default.post(name: Library.changed, object: id) }
        }
    }

    /// Reads one file's text into the library. False only if the library itself couldn't be written.
    @discardableResult
    private static func readText(id: Int64, url: URL) -> Bool {
        autoreleasepool {
            guard let before = DB.shared.get(id)?.modified else { return true }
            if let t = recognizeText(url) {
                // If the file changed while it was being read, these are its old words. It's still waiting, so it's read again.
                return DB.shared.update(id, ocrText: t, ifModified: before) || DB.shared.get(id)?.modified != before
            }
            return DB.shared.markOCRFailed(id)
        }
    }

    static func recognizeText(_ url: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let turned = (props?[kCGImagePropertyOrientation] as? UInt32).flatMap { CGImagePropertyOrientation(rawValue: $0) }
        return recognizeText(img, orientation: turned ?? .up)
    }

    static func recognizeText(_ img: CGImage, orientation: CGImagePropertyOrientation = .up) -> String? {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: img, orientation: orientation, options: [:])
        do { try handler.perform([req]) } catch { return nil }
        return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// Works through captures that have no OCR yet, a batch at a time, in the background.
    func backfillOCR() {
        ocrQueue.async {
            guard !self.ocrRunning else { return }
            self.ocrRunning = true
            self.backfillBatch(done: 0)
        }
    }

    private func backfillBatch(done: Int) {
        let batch = DB.shared.pendingOCR(limit: 10)
        var ok = true
        for c in batch where ok { ok = Library.readText(id: c.id, url: c.url) }
        if !batch.isEmpty { DispatchQueue.main.async { NotificationCenter.default.post(name: Library.changed, object: nil) } }
        guard !batch.isEmpty, ok else {
            // Not ok = the library can't be written (full disk?). Stop rather than spin; the next launch or re-scan resumes.
            NSLog("Shotski OCR backfill \(ok ? "finished" : "stopped early"): \(done) files")
            ocrRunning = false
            return
        }
        // Go to the back of the line, so a screenshot you just took is read before the rest of the backlog.
        ocrQueue.async { self.backfillBatch(done: done + batch.count) }
    }

    // MARK: clipboard

    static var pasteboard = NSPasteboard.general

    /// Returns false if the clipboard wasn't changed.
    @discardableResult
    static func copyImage(_ img: CGImage, pxScale: CGFloat = 1) -> Bool {
        let rep = NSBitmapImageRep(cgImage: img)
        let s = max(pxScale, 1)
        rep.size = NSSize(width: CGFloat(img.width) / s, height: CGFloat(img.height) / s)   // full pixels, right size
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        pasteboard.clearContents()
        return pasteboard.setData(data, forType: .png)
    }

    @discardableResult
    static func copyText(_ s: String) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(s, forType: .string)
    }

    /// Copies and says what happened.
    static func copyFileWithToast(_ url: URL) { Toast.show(copyFile(url) ? "Copied" : "Couldn't copy \(url.lastPathComponent)") }

    @discardableResult
    static func copyFile(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        pasteboard.clearContents()
        if ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased()), let img = NSImage(contentsOf: url) {
            return pasteboard.writeObjects([url as NSURL, img])
        }
        return pasteboard.writeObjects([url as NSURL])
    }
}

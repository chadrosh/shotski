import AppKit
import Vision
import AVFoundation
import ImageIO

/// Writes captures to disk, records them in the DB, and runs OCR in the background.
final class Library {
    static let shared = Library()
    private let ocrQueue = DispatchQueue(label: "shotski.ocr", qos: .utility)
    private var ocrRunning = false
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

    // MARK: save

    /// Saves a PNG, adds it to the library, queues OCR. Returns the file URL.
    @discardableResult
    func savePNG(_ image: CGImage, sourceApp: String, windowTitle: String, pxScale: CGFloat = 1) -> URL? {
        let folder = Settings.saveFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = Library.uniqueURL(Library.fileName(prefix: "Screen Shot", ext: "png"), in: folder)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return nil }
        // Tag Retina shots at 144 DPI so they paste into docs at their real size, with every pixel kept.
        let dpi = 72 * max(pxScale, 1)
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let id = DB.shared.insert(path: url.path, kind: "png", createdAt: Date(), width: image.width, height: image.height,
                                  bytes: fileSize(url), sourceApp: sourceApp, windowTitle: windowTitle)
        ocr(id: id, url: url)
        NotificationCenter.default.post(name: Library.changed, object: nil)
        return url
    }

    func addRecording(_ url: URL, kind: String, width: Int, height: Int, sourceApp: String, windowTitle: String) {
        DB.shared.insert(path: url.path, kind: kind, createdAt: Date(), width: width, height: height,
                         bytes: fileSize(url), sourceApp: sourceApp, windowTitle: windowTitle)
        NotificationCenter.default.post(name: Library.changed, object: nil)
    }

    func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    // MARK: import existing folder

    /// Indexes every capture already in the save folder (in place — nothing is moved or renamed).
    /// Returns how many new files were added.
    @discardableResult
    func importFolder(_ folder: URL = Settings.saveFolder) -> Int {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
                                                      options: [.skipsHiddenFiles]) else { return 0 }
        var added = 0
        for url in items {
            let ext = url.pathExtension.lowercased()
            guard ["png", "jpg", "jpeg", "gif", "mp4", "mov"].contains(ext) else { continue }
            if DB.shared.hasPath(url.path) { continue }
            let vals = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
            let date = Library.dateFromName(url.lastPathComponent) ?? vals?.creationDate ?? Date()
            var w = 0, h = 0
            let kind: String
            switch ext {
            case "gif": kind = "gif"
            case "mp4", "mov": kind = "mp4"
            default: kind = "png"
            }
            if kind != "mp4", let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
                h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            }
            DB.shared.insert(path: url.path, kind: kind, createdAt: date, width: w, height: h,
                             bytes: Int64(vals?.fileSize ?? 0))
            added += 1
        }
        if added > 0 { NotificationCenter.default.post(name: Library.changed, object: nil) }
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
            let text = Library.recognizeText(url) ?? ""
            DB.shared.update(id, ocrText: text)
            DispatchQueue.main.async { NotificationCenter.default.post(name: Library.changed, object: id) }
        }
    }

    static func recognizeText(_ url: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return recognizeText(img)
    }

    static func recognizeText(_ img: CGImage) -> String? {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        do { try handler.perform([req]) } catch { return nil }
        return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// Works through captures that have no OCR yet, a batch at a time, in the background.
    func backfillOCR() {
        guard !ocrRunning else { return }
        ocrRunning = true
        ocrQueue.async { [weak self] in
            var done = 0
            while true {
                let batch = DB.shared.pendingOCR(limit: 25)
                if batch.isEmpty { break }
                for c in batch {
                    autoreleasepool {
                        if let t = Library.recognizeText(c.url) { DB.shared.update(c.id, ocrText: t) }
                        else { DB.shared.markOCRDone(c.id) }
                    }
                    done += 1
                }
                DispatchQueue.main.async { NotificationCenter.default.post(name: Library.changed, object: nil) }
            }
            NSLog("Shotski OCR backfill finished: \(done) files")
            self?.ocrRunning = false
        }
    }

    // MARK: clipboard

    static func copyImage(_ img: CGImage, pxScale: CGFloat = 1) {
        let rep = NSBitmapImageRep(cgImage: img)
        let s = max(pxScale, 1)
        rep.size = NSSize(width: CGFloat(img.width) / s, height: CGFloat(img.height) / s)   // full pixels, right size
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
    }

    static func copyFile(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased()), let img = NSImage(contentsOf: url) {
            pb.writeObjects([url as NSURL, img])
        } else {
            pb.writeObjects([url as NSURL])
        }
    }
}

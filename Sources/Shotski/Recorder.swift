import AppKit
import ScreenCaptureKit
import AVFoundation

/// Screen recording. Frames and sound come from ScreenCaptureKit and are encoded by our own
/// writer, so we choose the bitrate (Apple's built-in recorder picks a low one).
/// GIFs are made from the finished video afterwards.
///
/// One recording at a time, from Start until its file is saved. Everything here lives on the main thread
/// except `live`, which belongs to `queue`.
final class Recorder: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    static let shared = Recorder()
    static let stateChanged = Notification.Name("ShotskiRecorderState")

    enum Phase { case idle, starting, recording, saving }
    private(set) var phase = Phase.idle {
        didSet { if phase != oldValue { NotificationCenter.default.post(name: Recorder.stateChanged, object: nil) } }
    }
    var isRecording: Bool { phase == .recording }
    var isBusy: Bool { phase != .idle }

    /// What a recording needs to know until it's saved.
    private struct Session: @unchecked Sendable {
        let stream: SCStream
        let movie: MovieWriter
        let gif: Bool, mixSound: Bool
        let sourceApp: String, windowTitle: String
        let width: Int, height: Int
    }
    private var session: Session?
    private var startingStream: SCStream?
    private var startFailure: Error?
    private var startedAt = 0.0             // by `now`, so changing the Mac's clock can't upset it
    private static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
    private var border: NSWindow?
    private(set) var lastSaved: URL?        // for the `--rec` test hook

    private let queue = DispatchQueue(label: "shotski.recorder")   // every writer call happens here
    private var live: (stream: SCStream, movie: MovieWriter)?

    enum Err: LocalizedError { case busy, tooSmall
        var errorDescription: String? { self == .busy ? "The last recording is still being saved" : "That area is too small" }
    }

    /// `windowID` records just that window, wherever it moves and whatever covers it. Otherwise `rect` is recorded as it looks on screen.
    @MainActor
    func start(rect: NSRect, windowID: CGWindowID? = nil, gif: Bool, sourceApp: String, windowTitle: String,
               micID: String? = nil, systemAudio: Bool = false) async throws {
        guard phase == .idle else { throw Err.busy }
        phase = .starting
        startFailure = nil
        var movie: MovieWriter?
        do {
            let cfg = SCStreamConfiguration()
            let filter: SCContentFilter, size: CGSize, scale: CGFloat
            if let windowID {
                let (f, s) = try await Grabber.windowFilter(windowID)
                filter = f; size = f.contentRect.size; scale = s
                cfg.ignoreShadowsSingleWindow = true
                cfg.includeChildWindows = true      // its menus and sheets
                cfg.scalesToFit = true              // if it's resized, keep all of it in the picture
            } else {
                let (f, local, s, _) = try await Grabber.setup(for: rect)
                filter = f; size = local.size; scale = s
                cfg.sourceRect = local
            }
            let q = Settings.videoQuality
            let fps = gif ? 30 : q.fps
            // Full native resolution (2× on Retina) for both video and GIF; the GIF is scaled down smoothly later.
            cfg.width = Int((size.width * scale).rounded()) & ~1
            cfg.height = Int((size.height * scale).rounded()) & ~1
            guard cfg.width >= 16, cfg.height >= 16 else { throw Err.tooSmall }
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            cfg.showsCursor = true
            cfg.queueDepth = 8
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.colorSpaceName = CGColorSpace.sRGB
            let useMic = !gif && micID != nil
            let useSystem = !gif && systemAudio
            if useMic {
                cfg.captureMicrophone = true
                cfg.microphoneCaptureDeviceID = micID
            }
            if useSystem {
                cfg.capturesAudio = true
                cfg.excludesCurrentProcessAudio = true
                cfg.sampleRate = 48000
                cfg.channelCount = 2
            }
            let micChannels = micID.flatMap { AVCaptureDevice(uniqueID: $0) }
                .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0.activeFormat.formatDescription)?.pointee.mChannelsPerFrame }

            let m = try MovieWriter(url: Recorder.workFile(), width: cfg.width, height: cfg.height, fps: fps,
                                    bitrate: Recorder.bitrate(width: cfg.width, height: cfg.height, fps: fps, quality: gif ? .best : q),
                                    system: useSystem, micChannels: useMic ? Int(micChannels ?? 1) : nil)
            movie = m
            let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if useSystem { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
            if useMic { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
            startingStream = stream
            queue.sync { live = (stream, m) }
            try await stream.startCapture()
            if let startFailure { throw startFailure }

            startingStream = nil
            session = Session(stream: stream, movie: m, gif: gif, mixSound: useMic && useSystem, sourceApp: sourceApp,
                              windowTitle: windowTitle, width: cfg.width, height: cfg.height)
            startedAt = Recorder.now
            if windowID == nil { showBorder(rect) }
            phase = .recording
        } catch {
            queue.sync { live = nil; movie?.cancel() }
            if let s = startingStream { await Recorder.waitForStop(s) }     // it may already be capturing
            startingStream = nil
            phase = .idle
            throw error
        }
    }

    /// Bits per second. Screen text needs far more than camera video at the same size.
    static func bitrate(width: Int, height: Int, fps: Int, quality: VideoQuality) -> Int {
        let bitsPerPixel: Double = quality == .best ? 0.30 : 0.20
        let raw = Double(width * height) * Double(fps) * bitsPerPixel
        return Int(min(max(raw, 6_000_000), 60_000_000))
    }

    // MARK: samples (on `queue`)

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let live, live.stream === stream, sb.isValid else { return }
        let track: MovieWriter.Track
        switch type {
        case .screen:
            // Only complete frames carry pixels; idle/blank updates are skipped.
            guard let att = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = att[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  CMSampleBufferGetImageBuffer(sb) != nil else { return }
            track = .video
        case .audio: track = .system
        case .microphone: track = .mic
        @unknown default: return
        }
        if !live.movie.append(sb, track) {
            self.live = nil         // nothing more can be written; save what's there
            DispatchQueue.main.async {
                if self.session?.stream === stream { self.stop(because: "Recording stopped: the file couldn't be written. Is the disk full?") }
                else if self.startingStream === stream { self.startFailure = CocoaError(.fileWriteUnknown) }
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            if self.startingStream === stream { self.startFailure = error }
            else if self.session?.stream === stream { self.stop(because: "Recording ended early. Saving what was recorded…") }
        }
    }

    var elapsed: TimeInterval { isRecording ? Recorder.now - startedAt : 0 }

    // MARK: stop and save

    func stop(because reason: String? = nil) {
        guard phase == .recording, let s = session else { return }
        let end = CMClockGetTime(CMClockGetHostTimeClock())     // the clock ScreenCaptureKit stamps frames with
        let longest = elapsed + 5       // starting the stream takes a moment before `startedAt`
        let clipboard = Library.pasteboard.changeCount
        phase = .saving
        border?.orderOut(nil); border = nil
        Toast.show(reason ?? (s.gif ? "Making GIF…" : "Saving video…"), seconds: reason == nil ? 1.6 : 4)
        Task { @MainActor in
            await Recorder.waitForStop(s.stream)
            let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                queue.async { self.live = nil; s.movie.finish(at: end, atMost: longest) { c.resume(returning: $0) } }
            }
            await save(s, finished: ok, clipboard: clipboard)
            session = nil
            phase = .idle
        }
    }

    /// Lets the last sound arrive, but never waits more than 3 seconds for macOS to stop the stream.
    @MainActor
    private static func waitForStop(_ stream: SCStream) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var waiting = true
            let go = { @MainActor in if waiting { waiting = false; c.resume() } }
            Task { @MainActor in try? await stream.stopCapture(); go() }
            Task { @MainActor in try? await Task.sleep(nanoseconds: 3_000_000_000); go() }
        }
    }

    @MainActor
    private func save(_ s: Session, finished: Bool, clipboard: Int) async {
        if !finished, await MovieExport.seconds(s.movie.url) <= 0 {
            if s.movie.hasFrames {      // something was recorded, so leave the file for recoverLeftovers()
                Toast.show("This recording can't be read right now. It's been kept, and Shotski will try again the next time it opens.", seconds: 8)
            } else {
                try? FileManager.default.removeItem(at: s.movie.url)
                Toast.show("Nothing was recorded", seconds: 3)
            }
            return
        }
        do {
            let r = try await MovieExport.save(s.movie.url, gif: s.gif, mixSound: s.mixSound, gifWidth: Settings.gifMaxWidth, to: Settings.saveFolder)
            let gifSize = r.kind == "gif" ? Library.pixelSize(r.url) : nil
            Library.shared.addRecording(r.url, kind: r.kind, width: gifSize?.0 ?? s.width, height: gifSize?.1 ?? s.height,
                                        sourceApp: s.sourceApp, windowTitle: s.windowTitle)
            // Saving can take a while. If you've copied something else since pressing Stop, keep that.
            let copied = Settings.copyAfterSave && Library.pasteboard.changeCount == clipboard && Library.copyFile(r.url)
            let cutShort = finished ? nil : "Saved what was recorded before it stopped"
            let note = r.note ?? cutShort
            Toast.show(note ?? (copied ? "Saved and copied" : "Saved"), detail: r.url.lastPathComponent, seconds: note == nil ? 1.6 : 5)
            lastSaved = r.url
        } catch {
            // The working file stays put and is picked up the next time Shotski opens.
            NSLog("Shotski couldn't save a recording: \(error)")
            Toast.show("Couldn't save to \(Settings.saveFolder.lastPathComponent). The recording is safe: fix the folder or disk, then reopen Shotski to save it.",
                       detail: error.localizedDescription, seconds: 10)
        }
    }

    // MARK: working files

    /// Recordings in progress live next to the library, not in the temporary folder that macOS empties.
    static var workDir: URL { DB.supportDir.appendingPathComponent("Recordings", isDirectory: true) }

    private static let unreadableMark = "-unreadable"

    private static func workFile() throws -> URL {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        return workDir.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString).mov")
    }

    /// Saves recordings left behind by a crash or a failed save. Returns how many were recovered.
    /// One that can't be read is kept and tried again on every launch; you're told about it once.
    @discardableResult
    static func recoverLeftovers() async -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil)) ?? []
        var saved = 0, unreadable = 0
        for f in files where f.pathExtension == "mov" {
            // The name starts with the process that made it. Leave it alone if that's still running.
            guard let pid = Int32(f.lastPathComponent.prefix { $0 != "-" }), kill(pid, 0) != 0 else { continue }
            guard await MovieExport.seconds(f) > 0 else {
                if let bytes = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes < 1024 {
                    try? FileManager.default.removeItem(at: f)      // too small to hold a picture
                } else if !f.lastPathComponent.contains(unreadableMark) {
                    let marked = f.deletingPathExtension().lastPathComponent + unreadableMark + ".mov"
                    if (try? FileManager.default.moveItem(at: f, to: workDir.appendingPathComponent(marked))) != nil { unreadable += 1 }
                }
                continue
            }
            let tracks = (try? await AVURLAsset(url: f).loadTracks(withMediaType: .audio).count) ?? 0
            let size = (try? await AVURLAsset(url: f).loadTracks(withMediaType: .video).first?.load(.naturalSize)) ?? .zero
            guard let r = try? await MovieExport.save(f, gif: false, mixSound: tracks > 1, gifWidth: 0, to: Settings.saveFolder) else { continue }
            Library.shared.addRecording(r.url, kind: r.kind, width: Int(size.width), height: Int(size.height), sourceApp: "", windowTitle: "")
            saved += 1
        }
        if saved > 0 { Toast.show(saved == 1 ? "Recovered a recording that wasn't saved last time" : "Recovered \(saved) recordings that weren't saved last time", seconds: 5) }
        else if unreadable > 0 { Toast.show("A recording from last time can't be read. It's been kept in \(workDir.path)", seconds: 8) }
        return saved
    }

    /// A red outline around the area being recorded. Our own windows are excluded from capture.
    private func showBorder(_ rect: NSRect) {
        let r = rect.insetBy(dx: -3, dy: -3)
        let w = NSWindow(contentRect: r, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.ignoresMouseEvents = true
        w.level = .statusBar; w.hasShadow = false
        w.collectionBehavior = [.canJoinAllSpaces, .stationary]
        let v = NSView(frame: NSRect(origin: .zero, size: r.size))
        v.wantsLayer = true
        v.layer?.borderColor = NSColor.systemRed.cgColor
        v.layer?.borderWidth = 2
        w.contentView = v
        w.orderFrontRegardless()
        border = w
    }
}

import AppKit
import ScreenCaptureKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Screen recording. Frames and sound come from ScreenCaptureKit and are encoded by our own
/// AVAssetWriter, so we choose the bitrate (Apple's built-in recorder picks a low one).
/// GIFs are made from a high-quality MP4 afterwards.
final class Recorder: NSObject, SCStreamDelegate, SCStreamOutput {
    static let shared = Recorder()
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoIn: AVAssetWriterInput?
    private var systemIn: AVAssetWriterInput?
    private var micIn: AVAssetWriterInput?
    private var sessionStarted = false
    private var stopping = false
    private let queue = DispatchQueue(label: "shotski.recorder")   // every writer call happens here
    private var tmpURL: URL?
    private var asGIF = false
    private var fps = 30
    private var sourceApp = "", windowTitle = ""
    private var pixelSize = CGSize.zero
    private var border: NSWindow?
    private(set) var isRecording = false
    private var startedAt = Date()
    /// Test only (`--rec … dual`): writes computer sound into two tracks to exercise the mixer.
    static var dualTest: Bool { CommandLine.arguments.contains("dual") }
    static let stateChanged = Notification.Name("ShotskiRecorderState")

    @MainActor
    func start(rect: NSRect, gif: Bool, sourceApp: String, windowTitle: String,
               micID: String? = nil, systemAudio: Bool = false) async throws {
        let (filter, local, scale, _) = try await Grabber.setup(for: rect)
        let q = Settings.videoQuality
        fps = gif ? 30 : q.fps
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = local
        // Full native resolution (2× on Retina) for both video and GIF; the GIF is scaled down smoothly later.
        cfg.width = Int((local.width * scale).rounded()) & ~1
        cfg.height = Int((local.height * scale).rounded()) & ~1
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
        pixelSize = CGSize(width: cfg.width, height: cfg.height)

        // Writer.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("shotski-\(UUID().uuidString).mp4")
        let w = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        let bitrate = Recorder.bitrate(width: cfg.width, height: cfg.height, fps: fps, quality: gif ? .best : q)
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: cfg.width,
            AVVideoHeightKey: cfg.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ],
        ])
        v.expectsMediaDataInRealTime = true
        w.add(v)
        var sysIn: AVAssetWriterInput?, mIn: AVAssetWriterInput?
        if useSystem {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: Recorder.aacSettings(channels: 2))
            a.expectsMediaDataInRealTime = true; w.add(a); sysIn = a
        }
        if useMic || Recorder.dualTest {
            let ch = micID.flatMap { AVCaptureDevice(uniqueID: $0) }
                .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0.activeFormat.formatDescription)?.pointee.mChannelsPerFrame }
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: Recorder.aacSettings(channels: Int(min(max(ch ?? 1, 1), 2))))
            a.expectsMediaDataInRealTime = true; w.add(a); mIn = a
        }
        guard w.startWriting() else { throw w.error ?? NSError(domain: "Shotski", code: 1) }

        let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if useSystem { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if useMic { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }

        queue.sync {
            self.writer = w; self.videoIn = v; self.systemIn = sysIn; self.micIn = mIn
            self.sessionStarted = false; self.stopping = false
        }
        try await stream.startCapture()

        self.stream = stream; self.tmpURL = tmp
        self.asGIF = gif; self.sourceApp = sourceApp; self.windowTitle = windowTitle
        isRecording = true; startedAt = Date()
        showBorder(rect)
        NotificationCenter.default.post(name: Recorder.stateChanged, object: nil)
    }

    /// Bits per second. Screen text needs far more than camera video at the same size.
    static func bitrate(width: Int, height: Int, fps: Int, quality: VideoQuality) -> Int {
        let bitsPerPixel: Double = quality == .best ? 0.30 : 0.20
        let raw = Double(width * height) * Double(fps) * bitsPerPixel
        return Int(min(max(raw, 6_000_000), 60_000_000))
    }

    static func aacSettings(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels,
         AVEncoderBitRateKey: channels == 1 ? 128_000 : 192_000]
    }

    // MARK: samples (on `queue`)

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let writer, writer.status == .writing, !stopping, sb.isValid else { return }
        switch type {
        case .screen:
            // Only complete frames carry pixels; idle/blank updates are skipped.
            guard let att = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = att[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  CMSampleBufferGetImageBuffer(sb) != nil else { return }
            if !sessionStarted {
                writer.startSession(atSourceTime: sb.presentationTimeStamp)
                sessionStarted = true
            }
            if let v = videoIn, v.isReadyForMoreMediaData { v.append(sb) }
        case .audio:
            guard sessionStarted, let a = systemIn, a.isReadyForMoreMediaData else { return }
            a.append(sb)
            if Recorder.dualTest, let m = micIn, m.isReadyForMoreMediaData { m.append(sb) }   // test: fake a second track
        case .microphone:
            guard sessionStarted, let a = micIn, a.isReadyForMoreMediaData else { return }
            a.append(sb)
        @unknown default:
            break
        }
    }

    var elapsed: TimeInterval { isRecording ? Date().timeIntervalSince(startedAt) : 0 }

    func stop() {
        guard isRecording, let stream else { return }
        isRecording = false
        border?.orderOut(nil); border = nil
        NotificationCenter.default.post(name: Recorder.stateChanged, object: nil)
        Toast.show(asGIF ? "Making GIF…" : "Saving video…")
        Task { @MainActor in
            try? await stream.stopCapture()
            let ok = await self.finishWriting()
            await self.finalize(ok: ok)
        }
    }

    private func finishWriting() async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            queue.async {
                self.stopping = true
                guard let w = self.writer, w.status == .writing, self.sessionStarted else {
                    self.writer?.cancelWriting(); c.resume(returning: false); return
                }
                self.videoIn?.markAsFinished(); self.systemIn?.markAsFinished(); self.micIn?.markAsFinished()
                w.finishWriting { c.resume(returning: w.status == .completed) }
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            if self.isRecording { self.stop() }
        }
    }

    @MainActor
    private func finalize(ok: Bool) async {
        let hadMic = micIn != nil, hadSystem = systemIn != nil
        defer { stream = nil; queue.sync { writer = nil; videoIn = nil; systemIn = nil; micIn = nil } }
        guard ok, let tmp = tmpURL, FileManager.default.fileExists(atPath: tmp.path) else {
            print("finalize: no file"); Toast.show("Recording was empty", seconds: 3); return
        }
        let folder = Settings.saveFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if asGIF {
            let dest = Library.uniqueURL(Library.fileName(prefix: "Screen Cast", ext: "gif"), in: folder)
            let ok = await Recorder.makeGIF(from: tmp, to: dest, fps: Settings.gifFPS, maxWidth: Settings.gifMaxWidth)
            try? FileManager.default.removeItem(at: tmp)
            guard ok else { Toast.show("GIF conversion failed", seconds: 3); return }
            finish(dest, kind: "gif")
        } else {
            let dest = Library.uniqueURL(Library.fileName(prefix: "Screen Cast", ext: "mp4"), in: folder)
            if hadMic && hadSystem {
                // Two sound tracks → one, so every player (Slack, browsers) hears both. Video is copied untouched.
                let mixed = await Recorder.mixAudio(tmp, to: dest)
                if mixed { try? FileManager.default.removeItem(at: tmp) }
                else { try? FileManager.default.moveItem(at: tmp, to: dest) }
            } else {
                do { try FileManager.default.moveItem(at: tmp, to: dest) } catch {
                    Toast.show("Couldn't save video: \(error.localizedDescription)", seconds: 4); return
                }
            }
            finish(dest, kind: "mp4")
        }
    }

    private func finish(_ url: URL, kind: String) {
        Library.shared.addRecording(url, kind: kind, width: Int(pixelSize.width), height: Int(pixelSize.height),
                                    sourceApp: sourceApp, windowTitle: windowTitle)
        Library.copyFile(url)
        Toast.show("Saved and copied", detail: url.lastPathComponent)
        print("saved \(url.path)")
        if CommandLine.arguments.contains("--rec") { exit(0) }
    }

    /// Copies the video track as-is and mixes every audio track into one AAC track.
    static func mixAudio(_ src: URL, to dest: URL) async -> Bool {
        let asset = AVURLAsset(url: src)
        guard let vt = try? await asset.loadTracks(withMediaType: .video).first,
              let ats = try? await asset.loadTracks(withMediaType: .audio), !ats.isEmpty,
              let reader = try? AVAssetReader(asset: asset),
              let writer = try? AVAssetWriter(outputURL: dest, fileType: .mp4) else { return false }
        let vOut = AVAssetReaderTrackOutput(track: vt, outputSettings: nil)
        let aOut = AVAssetReaderAudioMixOutput(audioTracks: ats, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(vOut); reader.add(aOut)
        let fmt = try? await vt.load(.formatDescriptions).first
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: fmt)
        let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings(channels: 2))
        writer.add(vIn); writer.add(aIn)
        guard reader.startReading(), writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        let q = DispatchQueue(label: "shotski.mix")
        await withTaskGroup(of: Void.self) { g in
            for (input, output) in [(vIn, vOut as AVAssetReaderOutput), (aIn, aOut as AVAssetReaderOutput)] {
                g.addTask {
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        input.requestMediaDataWhenReady(on: q) {
                            while input.isReadyForMoreMediaData {
                                if let sb = output.copyNextSampleBuffer() { input.append(sb) }
                                else { input.markAsFinished(); c.resume(); return }
                            }
                        }
                    }
                }
            }
        }
        await writer.finishWriting()
        return writer.status == .completed && reader.status == .completed
    }

    /// MP4 → looping GIF using ImageIO (no ffmpeg). Frames are scaled down with high-quality filtering.
    static func makeGIF(from src: URL, to dest: URL, fps: Double, maxWidth: CGFloat) async -> Bool {
        let asset = AVURLAsset(url: src)
        guard let duration = try? await asset.load(.duration) else { return false }
        let seconds = max(CMTimeGetSeconds(duration), 0.1)
        let count = max(1, Int(seconds * fps))
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)

        guard let d = CGImageDestinationCreateWithURL(dest as CFURL, UTType.gif.identifier as CFString, count, nil) else { return false }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / fps,
                                                          kCGImagePropertyGIFUnclampedDelayTime: 1.0 / fps]] as CFDictionary
        var added = 0
        for i in 0..<count {
            let t = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            guard let img = try? await gen.image(at: t).image else { continue }
            CGImageDestinationAddImage(d, scaled(img, maxWidth: maxWidth), frameProps); added += 1
        }
        return added > 0 && CGImageDestinationFinalize(d)
    }

    static func scaled(_ img: CGImage, maxWidth: CGFloat) -> CGImage {
        guard CGFloat(img.width) > maxWidth else { return img }
        let s = maxWidth / CGFloat(img.width)
        let w = Int(maxWidth), h = Int((CGFloat(img.height) * s).rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? img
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

import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Turns a finished working file into the MP4 or GIF that lands in your folder.
/// The working file is only removed once the result is in place.
enum MovieExport {
    struct Result {
        let url: URL
        let kind: String        // mp4 | gif
        var note: String?       // set when you got something other than what you asked for
    }

    static func save(_ src: URL, gif: Bool, mixSound: Bool, gifWidth: CGFloat, to folder: URL) async throws -> Result {
        func name(_ ext: String) -> String { Library.fileName(prefix: "Screen Cast", ext: ext) }

        var note: String?
        if gif {
            let staged = try Library.stage(for: folder, ext: "gif")
            defer { Library.unstage(staged) }
            if await makeGIF(from: src, to: staged, fps: Settings.gifFPS, maxWidth: gifWidth), Library.shared.fileSize(staged) > 0 {
                let url = try Library.place(staged, as: name("gif"), in: folder)
                try? FileManager.default.removeItem(at: src)
                return Result(url: url, kind: "gif")
            }
            note = "Couldn't make the GIF, so it's saved as a video"
        }

        let staged = try Library.stage(for: folder, ext: "mp4")
        defer { Library.unstage(staged) }
        // Two sound tracks → one, so every player (Slack, browsers) hears both. The picture is copied untouched either way.
        var ok = false
        if mixSound {
            ok = await mixAudio(src, to: staged)
            if ok { ok = await isComplete(staged, comparedTo: src) }
            if !ok { note = note ?? "Saved, but your mic and computer sound are on separate tracks"; try? FileManager.default.removeItem(at: staged) }
        }
        if !ok {
            ok = await rewrap(src, to: staged)
            if ok { ok = await isComplete(staged, comparedTo: src) }
        }
        if ok {
            let url = try Library.place(staged, as: name("mp4"), in: folder)
            try? FileManager.default.removeItem(at: src)
            return Result(url: url, kind: "mp4", note: note)
        }
        // Couldn't convert (a full disk, say). The working file plays fine, so hand that over as it is.
        guard await seconds(src) > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return Result(url: try Library.place(src, as: name("mov"), in: folder), kind: "mp4", note: note)
    }

    static func seconds(_ url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        guard let playable = try? await asset.load(.isPlayable), playable, let d = try? await asset.load(.duration) else { return 0 }
        return d.seconds.isFinite ? d.seconds : 0
    }
    private static func isComplete(_ out: URL, comparedTo src: URL) async -> Bool {
        let a = await seconds(src), b = await seconds(out)
        return b > 0 && abs(a - b) < max(0.5, a * 0.02)
    }

    /// Same picture and sound, in a plain MP4.
    static func rewrap(_ src: URL, to dest: URL) async -> Bool {
        guard let e = AVAssetExportSession(asset: AVURLAsset(url: src), presetName: AVAssetExportPresetPassthrough) else { return false }
        do { try await e.export(to: dest, as: .mp4); return true } catch { NSLog("Shotski rewrap failed: \(error)"); return false }
    }

    /// Copies the video track as-is and mixes every audio track into one AAC track.
    static func mixAudio(_ src: URL, to dest: URL) async -> Bool {
        let asset = AVURLAsset(url: src)
        guard let vt = try? await asset.loadTracks(withMediaType: .video).first,
              let ats = try? await asset.loadTracks(withMediaType: .audio), !ats.isEmpty,
              let length = try? await asset.load(.duration),
              let reader = try? AVAssetReader(asset: asset),
              let writer = try? AVAssetWriter(outputURL: dest, fileType: .mp4) else { return false }
        let vOut = AVAssetReaderTrackOutput(track: vt, outputSettings: nil)
        let aOut = AVAssetReaderAudioMixOutput(audioTracks: ats, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        let fmt = try? await vt.load(.formatDescriptions).first
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: fmt)
        let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: MovieWriter.aacSettings(channels: 2))
        for o in [vOut, aOut] as [AVAssetReaderOutput] { guard reader.canAdd(o) else { return false }; reader.add(o) }
        for i in [vIn, aIn] { guard writer.canAdd(i) else { return false }; writer.add(i) }
        guard reader.startReading(), writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        // Feed both tracks in turn. If nothing moves for 30 seconds the writer is stuck, so give up (the original is kept).
        var tracks: [(AVAssetWriterInput, AVAssetReaderOutput)] = [(vIn, vOut), (aIn, aOut)]
        var lastProgress = ProcessInfo.processInfo.systemUptime
        func giveUp() -> Bool {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            return false
        }
        while !tracks.isEmpty {
            guard writer.status == .writing, reader.status != .failed,
                  ProcessInfo.processInfo.systemUptime - lastProgress < 30 else { return giveUp() }
            var moved = false
            for i in tracks.indices.reversed() where tracks[i].0.isReadyForMoreMediaData {
                if let sb = tracks[i].1.copyNextSampleBuffer() {
                    guard tracks[i].0.append(sb) else { return giveUp() }
                } else {
                    tracks[i].0.markAsFinished(); tracks.remove(at: i)
                }
                moved = true
            }
            if moved { lastProgress = ProcessInfo.processInfo.systemUptime } else { try? await Task.sleep(nanoseconds: 3_000_000) }
        }
        guard reader.status == .completed else { return giveUp() }
        writer.endSession(atSourceTime: length)
        await writer.finishWriting()
        return writer.status == .completed
    }

    /// GIF delays are whole hundredths of a second. Spreading the rounding keeps a 15 fps GIF running at real speed.
    static func gifDelay(frame i: Int, fps: Double) -> Double {
        ((Double(i + 1) * 100 / fps).rounded() - (Double(i) * 100 / fps).rounded()) / 100
    }

    /// Video → looping GIF using ImageIO (no ffmpeg). Frames are scaled down with high-quality filtering.
    static func makeGIF(from src: URL, to dest: URL, fps: Double, maxWidth: CGFloat) async -> Bool {
        let asset = AVURLAsset(url: src)
        guard fps > 0, let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0, seconds < 24 * 3600 else { return false }
        let count = max(1, Int((seconds * fps).rounded()))
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        // Keep these tight. A loose "before" lets macOS return the nearest key frame, which freezes the GIF.
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)

        guard let d = CGImageDestinationCreateWithURL(dest as CFURL, UTType.gif.identifier as CFString, count, nil) else { return false }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        var last: CGImage?, missed = 0, inARow = 0
        for i in 0..<count {
            let t = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            if let img = try? await gen.image(at: t).image { last = scaled(img, maxWidth: maxWidth); inARow = 0 } else { missed += 1; inARow += 1 }
            // A frame that can't be read repeats the one before, so the timing stays right. Half a second of that
            // is a visible freeze: give up, and you get the video instead.
            guard let last, missed <= count / 10, Double(inARow) < fps / 2 else { return false }
            let delay = gifDelay(frame: i, fps: fps)
            CGImageDestinationAddImage(d, last, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                                                                 kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
        }
        return CGImageDestinationFinalize(d)
    }

    static func scaled(_ img: CGImage, maxWidth: CGFloat) -> CGImage {
        guard CGFloat(img.width) > maxWidth else { return img }
        let s = maxWidth / CGFloat(img.width)
        let w = Int(maxWidth), h = max(1, Int((CGFloat(img.height) * s).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? img
    }
}

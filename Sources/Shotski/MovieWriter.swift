import AVFoundation
import CoreVideo

/// Writes one recording to disk: H.264 video plus up to two sound tracks.
/// It knows nothing about the screen, so the self-tests can feed it made-up frames.
/// Call everything on one serial queue.
///
/// The working file is a QuickTime movie written in short pieces, so a crash or power cut loses the last
/// couple of seconds instead of the whole recording. Don't switch it to MP4 with frame reordering on: in testing,
/// writing an MP4 in pieces then failed (-16341) when frames came at uneven times, as screen frames do.
final class MovieWriter {
    enum Track { case video, system, mic }

    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private var audio: [Track: AVAssetWriterInput] = [:]
    private let frameTime: CMTime
    private var lastFrame: CMSampleBuffer?
    private var firstTime = CMTime.zero
    private var closed = false
    var hasFrames: Bool { lastFrame != nil }

    init(url: URL, width: Int, height: Int, fps: Int, bitrate: Int, system: Bool, micChannels: Int?) throws {
        self.url = url
        frameTime = CMTime(value: 1, timescale: CMTimeScale(fps))
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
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
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ])
        try add(video)
        if system { audio[.system] = try sound(channels: 2) }
        if let micChannels { audio[.mic] = try sound(channels: min(max(micChannels, 1), 2)) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private func add(_ input: AVAssetWriterInput) throws {
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
    }
    private func sound(channels: Int) throws -> AVAssetWriterInput {
        let a = AVAssetWriterInput(mediaType: .audio, outputSettings: MovieWriter.aacSettings(channels: channels))
        try add(a)
        return a
    }

    static func aacSettings(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels,
         AVEncoderBitRateKey: channels == 1 ? 128_000 : 192_000]
    }

    /// Adds a frame or a piece of sound. False means the writer has failed and nothing more can be saved.
    func append(_ sb: CMSampleBuffer, _ track: Track) -> Bool {
        guard !closed, sb.isValid else { return true }
        guard writer.status == .writing else { return false }
        if track == .video {
            if lastFrame == nil { firstTime = sb.presentationTimeStamp; writer.startSession(atSourceTime: firstTime) }
            guard video.isReadyForMoreMediaData else { return true }      // busy: skip this frame
            guard video.append(sb) else { return false }
            lastFrame = sb
            return true
        }
        // Sound before the first picture has nothing to play over.
        guard lastFrame != nil, let input = audio[track], input.isReadyForMoreMediaData else { return true }
        return input.append(sb)
    }

    /// Ends the recording at `end` (the moment you pressed Stop).
    /// The screen only sends a frame when something changes, so the last one is shown again at the end.
    /// Otherwise a recording that finishes on a still screen would stop at the last movement.
    /// `atMost` is how many seconds were really recorded. If `end` claims more, it came from some other clock and is ignored.
    func finish(at end: CMTime, atMost seconds: Double = .infinity, done: @escaping (Bool) -> Void) {
        guard !closed else { done(false); return }
        closed = true
        guard writer.status == .writing, let lastFrame else {
            if writer.status == .writing { writer.cancelWriting() }
            done(false); return
        }
        let last = lastFrame.presentationTimeStamp
        let sane = end.isNumeric && (end - firstTime).seconds <= seconds
        let stop = sane ? CMTimeMaximum(end, last + frameTime) : last + frameTime
        let closing = stop - frameTime
        if closing > last + frameTime, let copy = MovieWriter.retimed(lastFrame, to: closing) {
            let deadline = Date().addingTimeInterval(1)
            while !video.isReadyForMoreMediaData, writer.status == .writing, Date() < deadline { usleep(2000) }
            if video.isReadyForMoreMediaData { video.append(copy) }
        }
        if writer.status == .writing { writer.endSession(atSourceTime: stop) }
        guard writer.status == .writing else { done(false); return }
        video.markAsFinished()
        audio.values.forEach { $0.markAsFinished() }
        writer.finishWriting { [writer] in done(writer.status == .completed) }
    }

    /// Stops and throws the file away.
    func cancel() {
        closed = true
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }

    private static func retimed(_ sb: CMSampleBuffer, to time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: 1,
                                              sampleTimingArray: &timing, sampleBufferOut: &out)
        return out
    }
}

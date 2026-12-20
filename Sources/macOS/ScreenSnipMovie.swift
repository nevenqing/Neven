import AppKit
import AVFoundation
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

struct SnipMovieOptions {
    var gif = false
    var systemAudio = false
    var microphone = false
    var clicks = true
    var capturesSystem: Bool { !gif && systemAudio }
    var capturesMic: Bool { !gif && microphone }
}

struct SnipTimebase {
    private var origin: CMTime?
    private var pauseTime: CMTime?
    private var omitted = CMTime.zero
    var isPaused: Bool { pauseTime != nil }

    mutating func start(_ time: CMTime) { if origin == nil { origin = time } }
    mutating func pause(_ time: CMTime) { if pauseTime == nil { pauseTime = time } }
    mutating func resume(_ time: CMTime) {
        if let pauseTime, origin != nil { omitted = omitted + (time - pauseTime) }
        pauseTime = nil
    }
    func position(_ time: CMTime) -> CMTime? {
        guard let origin else { return nil }
        return (pauseTime ?? time) - origin - omitted
    }
}

final class SnipRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let url: URL
    private let writer: AVAssetWriter
    private let queue = DispatchQueue(label: "com.neven.snip.frames", qos: .userInitiated)
    private let video: AVAssetWriterInput
    private var audio: [Int: AVAssetWriterInput] = [:]
    private var stream: SCStream?
    private var clock = SnipTimebase()
    private var latest = CMTime.invalid
    private var heldFrame: CMSampleBuffer?
    private var sessionStarted = false
    private var ending = false
    private var failed = false
    private let interrupted: @MainActor (String) -> Void

    init(source: SnipSource, options: SnipMovieOptions, url: URL,
         interrupted: @escaping @MainActor (String) -> Void) throws {
        self.url = url
        self.interrupted = interrupted
        let config = source.configuration()
        let factor = min(1.0, 4096 / Double(max(config.width, config.height)), 2304 / Double(min(config.width, config.height)))
        config.width = max(2, Int(Double(config.width) * factor) / 2 * 2)
        config.height = max(2, Int(Double(config.height) * factor) / 2 * 2)
        config.queueDepth = 5
        config.showsCursor = true
        config.minimumFrameInterval = CMTime(value: 1, timescale: options.gif ? 15 : 30)
        config.capturesAudio = options.capturesSystem
        config.excludesCurrentProcessAudio = true
        if #available(macOS 15.0, *) {
            config.captureMicrophone = options.capturesMic
            config.showMouseClicks = options.clicks
        }
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: config.width, AVVideoHeightKey: config.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: min(24_000_000, max(1_200_000, config.width * config.height * 5)),
                                              AVVideoMaxKeyFrameIntervalKey: 60]])
        super.init()
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw SnipError("无法创建视频轨道，请缩小选区。") }
        writer.add(video)
        let stream = SCStream(filter: source.filter, configuration: config, delegate: self)
        self.stream = stream
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        func addAudio(_ type: SCStreamOutputType, channels: Int) throws {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels * 96000])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw SnipError("无法启用录音，请检查声音设置。") }
            writer.add(input)
            audio[type.rawValue] = input
            try stream.addStreamOutput(self, type: type, sampleHandlerQueue: queue)
        }
        if options.capturesSystem { try addAudio(.audio, channels: 2) }
        if #available(macOS 15.0, *), options.capturesMic { try addAudio(.microphone, channels: 1) }
    }

    func start() async throws {
        guard let stream, writer.startWriting() else { throw writer.error ?? SnipError("无法开始录屏。") }
        do { try await stream.startCapture() }
        catch { self.stream = nil; writer.cancelWriting(); throw error }
    }

    func setPaused(_ pause: Bool) {
        queue.async { [self] in
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if pause { clock.pause(now) } else { clock.resume(now) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [self] in report(error.localizedDescription) }
    }

    private func report(_ message: String) {
        guard !ending, !failed else { return }
        failed = true
        Task { @MainActor in interrupted(message) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !ending, !failed, !clock.isPaused, sample.isValid, sample.dataReadiness == .ready else { return }
        let pts = sample.presentationTimeStamp
        let input: AVAssetWriterInput
        if type == .screen {
            guard sample.imageBuffer != nil,
                  let tags = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let value = tags.first?[.status] as? Int, value == SCFrameStatus.complete.rawValue else { return }
            if !sessionStarted {
                sessionStarted = true
                clock.start(pts)
                writer.startSession(atSourceTime: .zero)
            }
            input = video
        } else {
            guard latest.isValid, let channel = audio[type.rawValue] else { return }
            input = channel
        }
        guard let adjusted = clock.position(pts), adjusted >= .zero else { return }
        if writer.status == .failed { report(writer.error?.localizedDescription ?? "编码失败。"); return }
        guard input.isReadyForMoreMediaData else { return }
        do {
            var timing = try sample.sampleTimingInfos()
            for i in timing.indices {
                timing[i].presentationTimeStamp = timing[i].presentationTimeStamp - pts + adjusted
                if timing[i].decodeTimeStamp.isValid {
                    timing[i].decodeTimeStamp = timing[i].decodeTimeStamp - pts + adjusted
                }
            }
            let retimed = try CMSampleBuffer(copying: sample, withNewTiming: timing)
            guard input.append(retimed) else { report(writer.error?.localizedDescription ?? "录制已中断。"); return }
            if type == .screen {
                latest = adjusted
                heldFrame = retimed
            }
        } catch { report(error.localizedDescription) }
    }

    func finish(discard: Bool) async throws {
        let end: CMTime = queue.sync {
            ending = true
            return clock.position(CMClockGetTime(CMClockGetHostTimeClock())) ?? .zero
        }
        try? await stream?.stopCapture()
        stream = nil
        if discard { writer.cancelWriting(); return }
        guard latest.isValid, writer.status == .writing else {
            let error = writer.error
            writer.cancelWriting()
            throw error ?? SnipError("没有录到有效画面，请稍候再停止。")
        }
        // ScreenCaptureKit omits idle frames. Give the last still its real
        // duration so a stationary recording remains seekable right to the end.
        let frameDuration = CMTime(value: 1, timescale: 30)
        if let heldFrame, video.isReadyForMoreMediaData, end - latest > frameDuration + frameDuration {
            let timing = CMSampleTimingInfo(duration: frameDuration, presentationTimeStamp: end - frameDuration,
                                           decodeTimeStamp: .invalid)
            if let tail = try? CMSampleBuffer(copying: heldFrame, withNewTiming: [timing]) {
                _ = video.append(tail)
            }
        }
        heldFrame = nil
        writer.endSession(atSourceTime: max(latest + frameDuration, end))
        video.markAsFinished()
        audio.values.forEach { $0.markAsFinished() }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? SnipError("无法完成录屏。") }
    }
}

enum SnipExport {
    static func movie(_ source: URL, range: CMTimeRange, to target: URL) async throws {
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let mix = tracks.count > 1
        let preset = mix ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough
        guard let exporter = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw SnipError("无法导出视频。")
        }
        if mix {
            let audio = AVMutableAudioMix()
            audio.inputParameters = tracks.map { track in
                let input = AVMutableAudioMixInputParameters(track: track)
                input.setVolume(0.8, at: .zero)
                return input
            }
            exporter.audioMix = audio
        }
        exporter.timeRange = range
        exporter.outputURL = target
        exporter.outputFileType = .mp4
        if #available(macOS 15.0, *) {
            try await exporter.export(to: target, as: .mp4)
        } else {
            await exporter.export()
            guard exporter.status == .completed else { throw exporter.error ?? SnipError("无法导出视频。") }
        }
    }

    static func gif(_ source: URL, range: CMTimeRange, to target: URL,
                    progress: (Double) -> Void = { _ in }) throws {
        let seconds = range.duration.seconds
        guard seconds.isFinite, seconds > 0 else { throw SnipError("请重新选择时间范围。") }
        let rate = min(15.0, max(1, 900 / seconds))
        let count = max(1, Int(ceil(seconds * rate)))
        guard count <= 1200 else { throw SnipError("GIF 时长过长，请先裁剪。") }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        let side = min(1080.0, max(480, sqrt(200_000_000 / Double(count))))
        generator.maximumSize = CGSize(width: side, height: side)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5 / rate, preferredTimescale: 600)
        guard let dest = CGImageDestinationCreateWithURL(target as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { throw SnipError("无法创建 GIF。") }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<count {
            if i.isMultiple(of: max(1, count / 60)) { progress(Double(i) / Double(count)) }
            try Task.checkCancellation()
            try autoreleasepool {
                let t = range.start + CMTime(seconds: Double(i) / rate, preferredTimescale: 600)
                let frame = try generator.copyCGImage(at: t, actualTime: nil)
                let delay = (round(Double(i + 1) * 100 / rate) - round(Double(i) * 100 / rate)) / 100
                CGImageDestinationAddImage(dest, frame, [kCGImagePropertyGIFDictionary:
                    [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(dest) else { throw SnipError("GIF 编码失败。") }
        progress(1)
    }
}

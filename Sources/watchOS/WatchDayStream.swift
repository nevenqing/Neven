import AVFoundation
import Foundation

// One microphone tap for the lifetime of a session. Frames and user marks are
// ordered on the same queue. Each frame belongs to exactly one file. A marked
// interval takes the normal quick-capture path and never goes through ambient
// analysis a second time.
final class WatchDayStream: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let writer: DaySegmentWriter
    private var installed = false

    init(spool: WatchVoiceSpool, ready: @escaping @Sendable (WatchVoiceRecording) -> Void,
         failed: @escaping @Sendable () -> Void) {
        writer = DaySegmentWriter(spool: spool, ready: ready, failed: failed)
    }

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved else { throw CocoaError(.fileReadUnknown) }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [writer] buffer, _ in
            writer.append(buffer)
        }
        installed = true
        do { try engine.start() }
        catch { stop(); throw error }
    }

    func mark(_ clip: WatchVoiceRecording?) { writer.mark(clip) }
    func pause() {
        engine.pause()
        writer.seal()
    }
    func resume() throws {
        writer.reopen()
        try engine.start()
    }
    func stop() {
        if installed {
            engine.inputNode.removeTap(onBus: 0)
            installed = false
        }
        engine.stop()
        writer.seal()
    }
    var stats: DaySegmentWriter.Stats { writer.stats }
}

final class DaySegmentWriter: @unchecked Sendable {
    struct Stats {
        var seconds = 0.0
        var level = 0.0
        var lastInput = Date()
    }
    private let queue = DispatchQueue(label: "dot.watch.day", qos: .userInitiated)
    private let spool: WatchVoiceSpool
    private let ready: @Sendable (WatchVoiceRecording) -> Void
    private let failed: @Sendable () -> Void
    private var output: AVAudioFile?
    private var entry: WatchVoiceRecording?
    private var mark: WatchVoiceRecording?
    private var duration = 0.0
    private var silent = 0.0
    private var failedOnce = false
    private var accepting = true
    private var progress = Stats()
    var stats: Stats { queue.sync { progress } }

    init(spool: WatchVoiceSpool, ready: @escaping @Sendable (WatchVoiceRecording) -> Void,
         failed: @escaping @Sendable () -> Void) {
        self.spool = spool
        self.ready = ready
        self.failed = failed
    }

    func mark(_ next: WatchVoiceRecording?) {
        queue.async { [self] in
            close()
            if let mark, duration == 0, entry == nil, !failedOnce {
                // A mark shorter than a single buffer has no audio to deliver.
                ready(mark)
            }
            mark = next
            duration = 0
        }
    }

    func seal() { queue.sync { accepting = false; close(); mark = nil } }
    func reopen() { queue.sync { accepting = true } }

    func append(_ input: AVAudioPCMBuffer, at now: Date = Date()) {
        let frames = input.frameLength
        guard frames > 0 else { return }
        // The engine recycles the tap buffer after return. Copy just one channel.
        guard let data = input.floatChannelData?[0],
              let format = AVAudioFormat(standardFormatWithSampleRate: input.format.sampleRate, channels: 1),
              let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let dst = mono.floatChannelData?[0] else {
            queue.async { [self] in fail() }
            return
        }
        mono.frameLength = frames
        dst.update(from: data, count: Int(frames))
        queue.async { [self] in
            guard !failedOnce, accepting else { return }
            do { try consume(mono, at: now) } catch { fail() }
        }
    }

    private func consume(_ pcm: AVAudioPCMBuffer, at now: Date) throws {
        if output == nil {
            let clip = mark ?? WatchVoiceRecording(startedAt: now, isAmbient: true)
            let url = try spool.makeRecording(clip)
            entry = clip
            output = try AVAudioFile(forWriting: Self.partial(url), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: pcm.format.sampleRate,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000
            ])
            duration = 0
            silent = 0
        }
        try output?.write(from: pcm)
        let length = Double(pcm.frameLength) / pcm.format.sampleRate
        let samples = pcm.floatChannelData![0]
        var peak: Float = 0
        for i in 0..<Int(pcm.frameLength) { peak = max(peak, abs(samples[i])) }
        silent = peak < 0.008 ? silent + length : 0
        duration += length
        progress.seconds += length
        progress.lastInput = now
        progress.level = min(1, Double(peak) * 6)
        // Prefer a speech break; bound offline loss and phone transcription time.
        if mark == nil && ((duration >= 45 && silent >= 0.45) || duration >= 75) { close() }
    }

    // Recover a segment if the process exited between codec flush and rename.
    // Never open a live writer or mistake a truncated file for a silent take.
    static func recover(in spool: WatchVoiceSpool) {
        let files = FileManager.default
        let folders = (try? files.contentsOfDirectory(at: spool.root, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles)) ?? []
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
            let url = spool.audio(for: id)
            let temp = partial(url)
            guard files.fileExists(atPath: temp.path), !files.fileExists(atPath: url.path),
                  let clip = try? AVAudioFile(forReading: temp), clip.length > 0 else { continue }
            try? files.moveItem(at: temp, to: url)
        }
    }

    private static func partial(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("writing.m4a")
    }

    private func close() {
        guard let clip = entry else { return }
        entry = nil
        output = nil // flush AAC and its container before publishing
        let url = spool.audio(for: clip.id)
        do {
            try FileManager.default.moveItem(at: Self.partial(url), to: url)
            ready(clip)
        } catch { fail() }
    }

    private func fail() {
        guard !failedOnce else { return }
        failedOnce = true
        failed()
    }
}

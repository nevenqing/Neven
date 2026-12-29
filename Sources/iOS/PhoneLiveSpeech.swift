import AVFoundation
import Speech

#if BRACKET_PUBLIC_CN && os(iOS)
/// Probe on demand. Only the explicit download button may install a missing asset.
/// Never reuse a negative result after the user has changed system settings.
enum PublicSpeechSetup: Equatable {
    case ready, olderSystem, unsupported, needsDownload, failed

    var explanation: String {
        switch self {
        case .ready: "本机中文转写已就绪"
        case .olderSystem: "本机转写需要 iOS 26 或更高版本。"
        case .unsupported: "这台 iPhone 暂不支持本机中文转写。"
        case .needsDownload: "首次转写需要下载中文语音资源。完成前不会打开麦克风。"
        case .failed: "暂时无法准备中文语音资源，请联网重试。"
        }
    }
    var canDownload: Bool { self == .needsDownload || self == .failed }

    @MainActor private static var lastReady: Date?
    @MainActor static func check(download: Bool = false) async -> Self {
        guard #available(iOS 26, *) else { return .olderSystem }
        if !download, let lastReady, (0..<600).contains(Date.now.timeIntervalSince(lastReady)) { return .ready }
        let result = await probe(download: download)
        if result == .ready { lastReady = .now }
        return result
    }

    @available(iOS 26, *)
    private static func probe(download: Bool) async -> Self {
        let chinese = Locale(identifier: "zh-CN")
        var modules: [any SpeechModule] = []
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: chinese) {
            modules.append(DictationTranscriber(locale: locale, preset: .progressiveLongDictation))
        }
        if SpeechTranscriber.isAvailable,
           let locale = await SpeechTranscriber.supportedLocale(equivalentTo: chinese) {
            modules.append(SpeechTranscriber(locale: locale, preset: .progressiveTranscription))
        }
        var pending: AssetInstallationRequest?
        var issue = Self.unsupported
        for module in modules {
            if Task.isCancelled { return .failed }
            guard await AssetInventory.status(forModules: [module]) != .unsupported else { continue }
            do {
                guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module])
                else { return .ready }
                if pending == nil { pending = request }
            } catch { issue = .failed }
        }
        guard let pending else { return issue }
        guard download else { return .needsDownload }
        do {
            try Task.checkCancellation()
            try await pending.downloadAndInstall()
            return .ready
        } catch { return .failed }
    }
}
#endif

/// A disposable tap on the recording. The CAF remains authoritative whenever
/// a frame was lost, recognition failed or finalization took too long.
final class PhoneLiveSpeech: Sendable {
    private typealias Update = @MainActor @Sendable (String) -> Void

    // The engine owns the original buffer only for the duration of the tap.
    // Each copy is transferred to one serial consumer and never mutated again.
    private struct Frame: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer?
    }

    private let input: AsyncStream<Frame>.Continuation
    private let result: AsyncStream<String>
    private let output: AsyncStream<String>.Continuation
    private let worker: Task<Void, Never>

    init(format: AVAudioFormat, update: @escaping @MainActor @Sendable (String) -> Void,
         onFailure: (@MainActor @Sendable () -> Void)? = nil) {
        let (audio, input) = AsyncStream<Frame>.makeStream(bufferingPolicy: .bufferingOldest(64))
        let (result, output) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.input = input
        self.result = result
        self.output = output
        worker = Task.detached(priority: .userInitiated) {
            defer { input.finish(); output.finish() }
            guard #available(iOS 26, macOS 26, *), !Task.isCancelled,
                  let text = try? await Self.recognize(audio, format: format, update: update),
                  !Task.isCancelled, !text.isEmpty else {
                if !Task.isCancelled { await onFailure?() }
                return
            }
            output.yield(text)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, !worker.isCancelled else { return }
        guard let copy = buffer.copy() as? AVAudioPCMBuffer else { cancel(); return }
        guard case .enqueued = input.yield(Frame(buffer: copy)) else { cancel(); return }
    }

    func finish() async -> String? {
        // Flush the resampler after the last real buffer, then let Speech
        // finalize its last phrase before exposing a value to auto-save.
        guard case .enqueued = input.yield(Frame(buffer: nil)) else { cancel(); return nil }
        input.finish()
        let timeout = Task { [worker, output] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            worker.cancel()
            output.finish()
        }
        defer { timeout.cancel(); worker.cancel() }
        for await text in result where !Task.isCancelled && !worker.isCancelled { return text }
        return nil
    }

    func cancel() {
        worker.cancel()
        input.finish()
        output.finish()
    }

    deinit { cancel() }

    @available(iOS 26, macOS 26, *)
    private static func recognize(_ audio: AsyncStream<Frame>, format: AVAudioFormat,
                                  update: @escaping Update) async throws -> String? {
        let chinese = Locale(identifier: "zh-CN")
        // Mandarin dictation produces incremental words during a short hold.
        // Use an installed model only. The file path can provision it later.
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: chinese) {
            let module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
            if await installed(module) {
                return try await analyze(audio, format: format, module: module, results: module.results,
                                         update: update) { String($0.text.characters) }
            }
        }
        guard !Task.isCancelled, SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: chinese) else { return nil }
        let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        guard await installed(module) else { return nil }
        return try await analyze(audio, format: format, module: module, results: module.results,
                                 update: update) { String($0.text.characters) }
    }

    @available(iOS 26, macOS 26, *)
    private static func installed(_ module: any SpeechModule) async -> Bool {
        // Inventory status can still say "supported" for a usable system asset.
        do { return try await AssetInventory.assetInstallationRequest(supporting: [module]) == nil }
        catch { return false }
    }

    @available(iOS 26, macOS 26, *)
    private static func analyze<Results: AsyncSequence & Sendable>(
        _ audio: AsyncStream<Frame>, format: AVAudioFormat, module: any SpeechModule, results: Results,
        update: @escaping Update, text: @escaping @Sendable (Results.Element) -> String
    ) async throws -> String? where Results.Element: SpeechModuleResult & Sendable {
        try Task.checkCancellation()
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: format),
              let converter = Converter(from: format, to: target) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [module])
        let inputs = audio.compactMap { frame in
            try converter.convert(frame.buffer).map { AnalyzerInput(buffer: $0) }
        }
        let transcript = Task<String?, Error> {
            var committed = "", displayed = ""
            for try await result in results {
                try Task.checkCancellation()
                // Volatile updates replace the current phrase. Append it once,
                // when the analyzer marks it final.
                let next = committed + text(result)
                if result.isFinal { committed = next }
                if next != displayed {
                    displayed = next
                    await update(next)
                }
            }
            guard displayed == committed else { return nil }
            return committed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        defer { transcript.cancel() }
        return try await withTaskCancellationHandler {
            do {
                guard let end = try await analyzer.analyzeSequence(inputs), converter.flushed else {
                    throw CancellationError()
                }
                try await analyzer.finalizeAndFinish(through: end)
                return try await transcript.value
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            transcript.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    // Decode one sealed Watch AAC segment on the cooperative pool. Stream
    // through the converter in small chunks; never create a second audio file.
    static func dayPCM(_ url: URL) async throws -> Data {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard source.channelCount == 1, file.length > 0,
              Double(file.length) <= source.sampleRate * 120,
              let target = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = Converter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 8192)
        else { throw CocoaError(.fileReadCorruptFile) }
        let expected = Int((Double(file.length) * 16000 / source.sampleRate).rounded())
        var data = Data()
        data.reserveCapacity(expected * 2)
        var audible = 0
        var chunk = [Int16]()
        var finished = false
        while true {
            try Task.checkCancellation()
            let remaining = file.length - file.framePosition
            let flush = finished || remaining <= 0
            if !flush {
                let count = AVAudioFrameCount(min(remaining, AVAudioFramePosition(input.frameCapacity)))
                try file.read(into: input, frameCount: count)
                // Some AAC decoders throw eofErr on a read past a short last buffer.
                finished = input.frameLength < count
            }
            if let output = try converter.convert(flush || input.frameLength == 0 ? nil : input) {
                guard let samples = output.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
                chunk.removeAll(keepingCapacity: true)
                for index in 0..<Int(output.frameLength) {
                    let sample = samples[index]
                    guard sample.isFinite else { throw CocoaError(.fileReadCorruptFile) }
                    if abs(sample) > 0.001 { audible += 1 }
                    chunk.append(Int16(min(1, max(-1, sample)) * 32767).littleEndian)
                }
                chunk.withUnsafeBytes { data.append(contentsOf: $0) }
            }
            if flush || input.frameLength == 0 { break }
        }
        guard abs(data.count / 2 - expected) <= 1024 else { throw CocoaError(.fileReadCorruptFile) }
        // A quiet segment can still be checked by the local recognizers.
        return audible >= 80 ? data : Data()
    }

    /// Runs on the analyzer's serial input iterator, never on the audio thread.
    private final class Converter: @unchecked Sendable {
        private let converter: AVAudioConverter
        private(set) var flushed = false

        init?(from format: AVAudioFormat, to target: AVAudioFormat) {
            guard let converter = AVAudioConverter(from: format, to: target) else { return nil }
            self.converter = converter
        }

        func convert(_ buffer: AVAudioPCMBuffer?) throws -> AVAudioPCMBuffer? {
            let source = converter.inputFormat, target = converter.outputFormat
            if let buffer, buffer.format != source { throw CocoaError(.fileReadCorruptFile) }
            if buffer == nil { flushed = true }
            if source == target { return buffer }
            let capacity = ceil(Double(buffer?.frameLength ?? 0) * target.sampleRate / source.sampleRate) + 1024
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(capacity))
            else { throw CocoaError(.fileReadUnknown) }
            var pending = buffer
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                guard let chunk = pending else {
                    state.pointee = buffer == nil ? .endOfStream : .noDataNow
                    return nil
                }
                pending = nil
                state.pointee = .haveData
                return chunk
            }
            if let error { throw error }
            guard status != .error, pending == nil else { throw CocoaError(.fileReadUnknown) }
            return output.frameLength == 0 ? nil : output
        }
    }
}

import AVFoundation
import Speech

@MainActor
enum IdeaSortSpeech {
    enum Unavailable: LocalizedError, Equatable {
        case authorization, onDevice

        var errorDescription: String? {
            switch self {
            case .authorization: "请在系统设置中允许 NowDot 使用语音识别。"
            case .onDevice: "本机中文语音识别暂不可用。"
            }
        }
    }

    static func transcribe(_ urls: [URL]) async throws -> String {
        let authorization = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard authorization == .authorized else {
            throw Unavailable.authorization
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.supportsOnDeviceRecognition else {
            throw Unavailable.onDevice
        }
        var text: [String] = []
        for source in urls {
            try Task.checkCancellation()
            guard let file = AttachmentPreview.readableFile(source) else {
                throw IdeaSortFailure("找不到本机录音")
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("suishou-speech-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let parts = try await split(file, folder: folder)
            for part in parts {
                let line = try await SpeechRequest(recognizer: recognizer, url: part).transcript()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty { text.append(line) }
            }
        }
        guard !text.isEmpty else { throw IdeaSortFailure("录音里没有识别到可整理的文字") }
        return text.joined(separator: "\n")
    }

    private nonisolated static func split(_ url: URL, folder: URL) async throws -> [URL] {
        let input = try AVAudioFile(forReading: url)
        let format = input.processingFormat
        let chunkSize = AVAudioFramePosition(format.sampleRate * 40)
        guard chunkSize > 0, input.length > 0 else { throw IdeaSortFailure("录音文件没有可读取的音频") }
        if input.length <= chunkSize { return [url] }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else {
            throw IdeaSortFailure("无法读取录音格式")
        }
        var parts: [URL] = []
        while input.framePosition < input.length {
            let part = folder.appendingPathComponent("\(parts.count).caf")
            let end = min(input.framePosition + chunkSize, input.length)
            let output = try AVAudioFile(forWriting: part, settings: format.settings,
                                         commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            while input.framePosition < end {
                try Task.checkCancellation()
                try input.read(into: buffer, frameCount: AVAudioFrameCount(min(8192, end - input.framePosition)))
                guard buffer.frameLength > 0 else { throw IdeaSortFailure("录音中有一段无法读取") }
                try output.write(from: buffer)
            }
            parts.append(part)
        }
        return parts
    }
}

@MainActor
private final class SpeechRequest {
    let recognizer: SFSpeechRecognizer
    let url: URL
    private var speech: SFSpeechRecognitionTask?
    private var continuation: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?

    init(recognizer: SFSpeechRecognizer, url: URL) {
        self.recognizer = recognizer
        self.url = url
    }

    func transcript() async throws -> String {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let request = SFSpeechURLRecognitionRequest(url: url)
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = false
                request.addsPunctuation = true
                speech = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    let final = result?.isFinal == true ? result?.bestTranscription.formattedString : nil
                    let failed = error != nil
                    Task { @MainActor in
                        if let final { self?.finish(.success(final)) }
                        else if failed { self?.finish(.failure(IdeaSortFailure("本机未能转写这段录音"))) }
                    }
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(90)) } catch { return }
                    self?.finish(.failure(IdeaSortFailure("本机转写超时")))
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        speech?.cancel()
        speech = nil
        continuation.resume(with: result)
    }
}

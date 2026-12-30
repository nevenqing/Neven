import Accelerate
import AVFoundation
import OSLog
import Speech
import SwiftUI

// All times are monotonic. A quiet room, a stream of zero samples and a
// missing audio callback are different conditions. A transcript always takes
// priority over a timeout.
private struct RecallMicSample {
    var frame: TimeInterval = 0
    var signal: TimeInterval = 0
    var activity: TimeInterval = 0
    var level: Float = 0

    func meter(at now: TimeInterval) -> CGFloat {
        guard now - frame < 0.20, level > 0 else { return 0 }
        return CGFloat(max(0, min(1, (20 * log10(level) + 60) / 44)))
    }
}

private struct RecallMicCheck {
    enum Status { case waiting, quiet, audible, unclear, stalled, silent, noText }
    var since: TimeInterval
    var firstActivity: TimeInterval?

    mutating func status(_ sample: RecallMicSample, at now: TimeInterval) -> Status {
        if now - max(since, sample.frame) >= 1.4 { return .stalled }
        if now - max(since, sample.signal) >= 2.5 { return .silent }
        if sample.activity > since, firstActivity == nil { firstActivity = sample.activity }
        guard let firstActivity else { return now - since >= 5 ? .quiet : .waiting }
        if now - firstActivity >= 4.5, sample.activity - firstActivity >= 0.35 { return .noText }
        if now - firstActivity >= 3 { return .unclear }
        return .audible
    }
}

/// Keep real-time callbacks off the UI actor. Only one recognizer consumes a buffer.
private final class RecallInput: @unchecked Sendable {
    private let lock = NSLock()
    private var sample = RecallMicSample()
    var snapshot: RecallMicSample { lock.withLock { sample } }
    private var noise: Float = 0.002
    private var strongSince: TimeInterval?
    private var strongUntil: TimeInterval = 0

    /// This is only a hint to pause TTS. It cannot submit, cancel a reply or
    /// write any text. Require continuous input from a voice-processed route.
    func speaking(since start: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let since = strongSince, strongUntil - max(since, start) >= 0.12 else { return false }
        return ProcessInfo.processInfo.systemUptime - strongUntil < 0.10
    }

    var heardRecently: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ProcessInfo.processInfo.systemUptime - sample.activity < 0.32
    }

    func stillTalking(after pause: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // Reject the loudspeaker tail. Give dictation time to resolve a word
        // that sounds like part of the answer, even if the user just stopped.
        return sample.activity - pause >= 0.16 && ProcessInfo.processInfo.systemUptime - sample.activity < 0.55
    }

    private var active: SFSpeechAudioBufferRecognitionRequest?
    #if os(macOS)
    private var streaming: PhoneLiveSpeech?

    func startStream(_ stream: PhoneLiveSpeech) {
        lock.withLock { streaming = stream }
    }
    #endif

    func replace(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        let old = active
        #if os(macOS)
        let previousStream = streaming
        streaming = nil
        #endif
        active = request
        lock.unlock()
        old?.endAudio()
        #if os(macOS)
        previousStream?.cancel()
        #endif
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, let ch = buffer.floatChannelData?[0] else { return }
        var rms: Float = 0
        vDSP_rmsqv(ch, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
        guard rms.isFinite else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            sample.frame = now
            if rms > 0.000001 { sample.signal = now }
            sample.level = max(rms, sample.level * 0.80)
            if rms > max(0.028, noise * 6) {
                if strongSince == nil || now - strongUntil > 0.08 { strongSince = now }
                strongUntil = now
            } else if now - strongUntil > 0.065 {
                strongSince = nil
            }
            if rms > max(0.008, noise * 3.5) {
                sample.activity = now
            } else {
                noise = 0.95 * noise + 0.05 * rms
            }
            active?.append(buffer)
            #if os(macOS)
            streaming?.append(buffer)
            #endif
        }
    }
}

enum RecallSpeechRule {
    static func spoken(_ answer: String) -> String {
        let clean = answer
            .replacingOccurrences(of: #"https?://[^\s）)]+|\[\d+\]|[*#_\x{60}>]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count <= 260 ? clean : String(clean.prefix(248)) + "。其余内容可以在屏幕上查看。"
    }

    /// Voice processing suppresses the loudspeaker. Filter recognizable residual
    /// output as well, including a transcript that begins with an echo.
    static func userText(_ partial: String, during playback: String, priorEcho: String? = nil) -> String {
        let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !playback.isEmpty else { return text }
        let words = VoicePlaybackEchoPolicy.words(playback)
        guard VoiceBargeInPolicy.shouldInterrupt(isUser: true, speaker: 0, text: text,
                                                isSpeaking: true, spokenWords: words) else { return "" }
        // Chinese dictation often emits a prefix without punctuation. Separate
        // an exact prefix before alignment so “……明天见，等等” keeps “等等”.
        let heard = VoicePlaybackEchoPolicy.words(text)
        if heard.count > 3 {
            let joined = words.joined()
            if joined.contains(heard.joined()) { return "" }
            // A short partial such as “第二” can be the beginning of the
            // user's “第二条呢”. Suppress it while ambiguous, never strip it.
            if let echo = priorEcho, text.hasPrefix(echo), VoicePlaybackEchoPolicy.words(echo).count >= 4 {
                let addition = String(VoiceBargeInPolicy.newSpeech(in: text, alreadyHeard: echo))
                if !addition.isEmpty && !joined.contains(VoicePlaybackEchoPolicy.words(addition).joined()) {
                    return addition
                }
            }
            if heard.count > 5 {
                let tail = String(text.suffix(2))
                if ["等等","停下","暂停","打住","先停"].contains(tail),
                   joined.contains(heard.dropLast(2).joined()) { return tail }
            }
        }
        switch VoicePlaybackEchoPolicy.classify(transcript: text, spokenWords: words) {
        case .drop: return ""
        case .keepResidue(let residue): return residue
        case .keep: return text
        }
    }

    private static let commands = ["先停一下", "停一下", "听一下", "别说了", "等一下", "等等", "停下", "暂停", "打住", "先停", "停"]

    #if os(macOS)
    // The Mac transcriber returns the entire segment again, sometimes
    // well after TTS finished. Compare against what was read, including
    // numbers spoken as words and separators read as 年/月/日. Never
    // use this normalized form for a user's actual question.
    private static func echoKey(_ text: String) -> [Character] {
        var key: [Character] = []
        for c in text.lowercased() where c.isNumber || c.isLetter {
            if c.isNumber || "两〇".contains(c) {
                if key.last != "#" { key.append("#") }
            } else if "年月日号点分秒".contains(c) && (key.last == "#" || key.isEmpty) {
                continue
            } else { key.append(c) }
        }
        return key
    }

    // Minimum edits to match any contiguous span in the bounded TTS prefix.
    // A leading or trailing ASR substitution must not become a new question.
    private static func resemblesPlayback(_ heard: [Character], _ spoken: [Character]) -> Bool {
        guard !heard.isEmpty, !spoken.isEmpty else { return false }
        if String(spoken).contains(String(heard)) { return true }
        guard heard.count >= 3 else { return false }
        let limit = max(1, heard.count / 5)
        guard heard.count <= spoken.count + limit else { return false }
        var costs = Array(repeating: 0, count: spoken.count + 1)
        for (i, letter) in heard.enumerated() {
            var previous = costs[0]
            costs[0] = i + 1
            for j in spoken.indices {
                let old = costs[j + 1]
                costs[j + 1] = min(previous + (letter == spoken[j] ? 0 : 1), min(costs[j], old) + 1)
                previous = old
            }
            if !costs.contains(where: { $0 <= limit }) { return false }
        }
        return costs.contains(where: { $0 <= limit })
    }

    /// Chinese dictation revises punctuation on the previous phrase as soon
    /// as the next words arrive. Keep the boundary in the original text so
    /// user words, dates and punctuation remain intact.
    static func splitEcho(_ text: String, prefix: String) -> (rest: String, revised: Bool)? {
        var i = text.startIndex
        var count = 0
        let expected = prefix.filter { $0.isLetter || $0.isNumber }
        guard !expected.isEmpty else { return nil }
        for letter in expected {
            while i != text.endIndex, !(text[i].isLetter || text[i].isNumber) { i = text.index(after: i) }
            guard i != text.endIndex, text[i] == letter else { break }
            count += 1
            i = text.index(after: i)
        }
        let revised = count < expected.count
        if revised && !(count >= 5 && expected.count - count <= 2) { return nil }
        return (String(text[i...].drop(while: { $0.isPunctuation || $0.isWhitespace })), revised)
    }

    static func afterEcho(_ text: String, revised: Bool) -> String {
        // During overlap, the end of the old phrase and the start of a
        // stop request can be revised together. Only trim an uncertain
        // command when a long confirmed playback prefix was rewritten.
        if revised, text.dropFirst(2).hasPrefix("一下") {
            return String(text.dropFirst(4).drop(while: { $0.isPunctuation || $0.isWhitespace }))
        }
        for command in ["停一下一下", "听一下一下", "请一下"] where text.hasPrefix(command) {
            return String(text.dropFirst(command.count).drop(while: { $0.isPunctuation || $0.isWhitespace }))
        }
        return text
    }

    /// nil means wait for the decoder to finish an ambiguous prefix. An
    /// empty string is a confirmed echo we can strip on the next callback.
    static func directMicText(_ raw: String, during playback: String, echo: String?, speaking: Bool) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !playback.isEmpty else { return text }
        let spoken = echoKey(playback)
        let heard = echoKey(text)
        if heard.isEmpty || String(spoken).contains(String(heard)) { return "" }
        if stopsPlayback(text) { return text }
        // A short command appended to a long echo is easy for a fuzzy
        // matcher to swallow. Check the command before testing similarity.
        for command in commands where command.count > 1 && !playback.contains(command) {
            if let range = text.range(of: command),
               resemblesPlayback(echoKey(String(text[..<range.lowerBound])), spoken) {
                return String(text[range.lowerBound...])
            }
        }
        if let echo, echoKey(echo).count >= 3, let split = splitEcho(text, prefix: echo) {
            let rest = split.rest
            let extra = echoKey(rest)
            if stopsPlayback(rest) { return rest }
            if extra.isEmpty || String(spoken).contains(String(extra)) { return "" }
            if extra.count < 3 && speaking { return nil }
            // A one-character revision of the last syllable, followed by a
            // phrase break, still belongs to the answer (e.g. "28天，明天…").
            if rest.count > 2, rest.dropFirst().first?.isPunctuation == true,
               resemblesPlayback(echoKey(String(text.dropLast(rest.count - 1))), spoken) {
                let following = String(rest.dropFirst().drop(while: { $0.isWhitespace || $0.isPunctuation }))
                if !following.isEmpty && !resemblesPlayback(echoKey(following), spoken) { return following }
            }
            if split.revised && resemblesPlayback(heard, spoken) { return nil }
            if !resemblesPlayback(extra, spoken) { return rest }
        }
        if resemblesPlayback(heard, spoken) { return heard.count < 5 ? nil : "" }
        if speaking && heard.count < 3 { return nil }
        return userText(text, during: playback, priorEcho: echo)
    }
    #endif

    static func stopsPlayback(_ text: String) -> Bool {
        commands.contains(text.filter { $0.isLetter || $0.isNumber })
    }

    static func afterInterruption(_ text: String) -> String {
        let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if stopsPlayback(phrase) { return "" }
        for command in commands where text.hasPrefix(command) {
            let rest = text.dropFirst(command.count)
            let separated = rest.first.map { $0.isPunctuation || $0.isWhitespace } == true
            if command == "停" && !separated { continue } // 停车、停电
            return String(rest.drop(while: { $0.isPunctuation || $0.isWhitespace }))
        }
        return text
    }

    static func pause(_ text: String) -> Duration {
        if text.last.map({ "！？?!".contains($0) }) == true { return .milliseconds(440) }
        let words = text.filter { $0.isLetter || $0.isNumber }
        if ["呢","吗","么","几项","几个","几条","多少","什么","哪些","怎么样"].contains(where: words.hasSuffix) {
            return .milliseconds(540)
        }
        if text.last.map({ "，,、…".contains($0) }) == true ||
            ["然后","还有","其中","那个","这个","就是","我想","关于","帮我","给我","我想问","有没有","以及","如果","的"].contains(where: words.hasSuffix) ||
            words.wholeMatch(of: #/(?:那|在|我想问)?(?:昨天|今天|明天|前天|后天|[上这本下]?(?:周|星期)[一二三四五六日天]?)(?:上午|早上|晚上|下午|中午)?/#) != nil {
            return .milliseconds(1550)
        }
        if text.hasSuffix("。") { return .milliseconds(570) }
        return .milliseconds(970)
    }
}

@MainActor
final class RecallVoice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Phase: Equatable { case off, preparing, listening, waiting, speaking }
    @Published private(set) var phase = Phase.off
    @Published private(set) var partial = ""
    @Published private(set) var issue: String?
    var onQuestion: ((String) -> Void)?
    var onInterrupt: (() -> Void)?
    private var engine: AVAudioEngine?
    private static let log = Logger(subsystem: "com.neven.suishouinbox", category: "RecallVoice")
    private var input = RecallInput()
    private var monitor: Task<Void, Never>?
    private var check = RecallMicCheck(since: 0)
    private var recovered = false
    #if os(macOS)
    private var liveFormat: AVAudioFormat?
    private var useLegacy = false
    #endif
    @Published private(set) var inputHint: String?
    var inputLevel: CGFloat { input.snapshot.meter(at: ProcessInfo.processInfo.systemUptime) }
    private let speaker = AVSpeechSynthesizer()
    private var spoken: AVSpeechUtterance?
    private var playback = ""
    private var lastEcho: String?
    private var interruptedPrefix: String?
    private var carriedPhrase = ""
    private var interrupting = false
    private var quickPause: Task<Void, Never>?
    private var tailUntil: TimeInterval = 0
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var silence: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var prepare: Task<Void, Never>?
    private var generation = 0
    private var failures = 0
    private var observers: [NSObjectProtocol] = []
    #if os(iOS)
    private var savedRoute: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    #endif

    func start() {
        guard phase == .off else { return }
        phase = .preparing
        issue = nil
        failures = 0
        recovered = false
        inputHint = nil
        #if os(macOS)
        useLegacy = false
        #endif
        #if PHONE_INBOX_SNAPSHOTS
        // The UI fixture exercises the real launcher without capturing audio.
        phase = .listening
        #else
        prepare = Task { [weak self] in
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled, let self, phase == .preparing else { return }
            guard mic else { stop("请在系统设置中允许括号清单使用麦克风。"); return }
            let access = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard !Task.isCancelled, phase == .preparing else { return }
            guard access == .authorized else { stop("请在系统设置中允许括号清单使用语音识别。"); return }
            guard let service = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
                  service.supportsOnDeviceRecognition, service.isAvailable else {
                stop("本机中文语音识别暂不可用，可以继续打字。"); return
            }
            recognizer = service
            speaker.delegate = self
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            savedRoute = (session.category, session.mode, session.categoryOptions)
            speaker.usesApplicationAudioSession = true
            do { try openInput(processed: true) }
            catch {
                closeInput()
                do { try openInput(processed: false) }
                catch { stop("麦克风暂不可用，请检查输入设备后重试。"); return }
            }
            #else
            // On Mac, the synthesizer renders independently of our input
            // engine. Avoid routing the mic through the VoiceProcessingIO
            // aggregate, which can produce energy but no intelligible words.
            do { try openInput(processed: false) }
            catch { stop("麦克风暂不可用，请检查输入设备后重试。"); return }
            #endif
            phase = .listening
            listen()
            resetIdle()
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                    guard let self, phase != .off else { return }
                    inspectInput()
                }
            }
        }
        #endif
    }

    private enum MicError: Error { case invalidFormat }

    private func openInput(processed: Bool) throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: processed ? .voiceChat : .default,
                                options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        #endif
        let audio = AVAudioEngine()
        let node = audio.inputNode
        if node.isVoiceProcessingEnabled != processed { try node.setVoiceProcessingEnabled(processed) }
        // VoiceProcessingIO needs output render cycles even though TTS has
        // its own player. Never connect the microphone to the speaker.
        if processed { _ = audio.mainMixerNode }
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32
            else { throw MicError.invalidFormat }
        engine = audio
        Self.tap(node, input)
        audio.prepare()
        try audio.start()
        #if os(iOS)
        observeAudio(audio)
        #elseif os(macOS)
        liveFormat = node.outputFormat(forBus: 0)
        #endif
        check = RecallMicCheck(since: ProcessInfo.processInfo.systemUptime)
        Self.log.notice("input started processed=\(processed, privacy: .public) channels=\(format.channelCount, privacy: .public) hz=\(format.sampleRate, privacy: .public)")
    }

    private func closeInput() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        retire()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        #if os(macOS)
        liveFormat = nil
        #endif
        // A late callback from the old graph must never feed the new request.
        input = RecallInput()
    }

    private func inspectInput() {
        guard phase == .listening, partial.isEmpty else { return }
        let first = check.firstActivity == nil
        let status = check.status(input.snapshot, at: ProcessInfo.processInfo.systemUptime)
        if first && check.firstActivity != nil { Self.log.notice("input activity") }
        let hint: String?
        switch status {
        case .stalled, .silent:
            recoverInput(status)
            return
        case .noText where !recovered:
            recoverInput(status)
            return
        case .noText, .unclear: hint = "听到了声音，没听清，请再说一次"
        case .quiet: hint = "还没听到说话声，请靠近麦克风"
        case .waiting: return
        case .audible: hint = nil
        }
        if inputHint != hint { inputHint = hint }
    }

    private func recoverInput(_ reason: RecallMicCheck.Status) {
        guard phase == .listening, partial.isEmpty else { return }
        Self.log.notice("input problem \(String(describing: reason), privacy: .public)")
        #if os(macOS)
        // Keep a working microphone open. Changing VoiceProcessingIO on
        // a live Mac route can stop frames while the device reconfigures.
        if reason == .noText, !recovered {
            recovered = true
            failures = 0
            check = RecallMicCheck(since: ProcessInfo.processInfo.systemUptime)
            inputHint = "已重新启动识别，请再说一次"
            listen()
            return
        }
        #endif
        guard !recovered else {
            stop(reason == .noText ? "语音识别暂不可用，请点麦克风重试。" : "没有收到声音，请检查输入设备后重试。")
            return
        }
        recovered = true
        failures = 0
        silence?.cancel()
        closeInput()
        do {
            try openInput(processed: false)
            inputHint = "已重新连接麦克风，请再说一次"
            listen()
        } catch { stop("未能连接麦克风，请检查输入设备后重试。") }
    }

    nonisolated private static func tap(_ node: AVAudioInputNode, _ input: RecallInput) {
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in input.append(buffer) }
    }

    #if os(iOS)
    private func observeAudio(_ audio: AVAudioEngine) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self, weak audio] event in
            guard event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                guard let self, let audio, self.engine === audio else { return }
                self.stop("语音已中断，可点麦克风继续。")
            }
        })
    }
    #endif

    private func resetIdle() {
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(50)) } catch { return }
            self?.stop("一段时间没有说话，已关闭麦克风。")
        }
    }

    private func retire() {
        lastEcho = nil
        interruptedPrefix = nil
        carriedPhrase = ""
        interrupting = false
        generation += 1
        input.replace(nil)
        recognition?.cancel()
        recognition = nil
    }

    private func listen() {
        retire()
        #if os(macOS)
        // Use the same incremental Mandarin transcriber and off-thread
        // resampler as quick capture. No asset installation or network.
        if #available(macOS 26, *), let format = liveFormat, !useLegacy, phase != .off {
            let current = generation
            let stream = PhoneLiveSpeech(format: format) { [weak self] text in
                guard let self, self.generation == current, self.phase != .off else { return }
                self.receive(text)
            } onFailure: { [weak self] in
                guard let self, self.generation == current, self.phase != .off else { return }
                self.useLegacy = true
                let prefix = self.partial
                Self.log.notice("stream unavailable, using local recognizer")
                self.listen()
                self.carriedPhrase = prefix
            }
            input.startStream(stream)
            return
        }
        #endif
        guard let recognizer, phase != .off else { return }
        let current = generation
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        input.replace(request)
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in
                guard let self, current == self.generation, self.phase != .off else { return }
                if let text { self.receive(text) }
                if final || failed { self.recognitionEnded(failed: failed) }
            }
        }
    }

    private func recognitionEnded(failed: Bool) {
        guard !partial.isEmpty else {
            failures = failed ? failures + 1 : 0
            if failures >= 3 && phase == .listening { recoverInput(.noText) }
            else if failures >= 3 { stop("语音识别中断，请点麦克风重试。") }
            else { listen() }
            return
        }
        // The recognizer can finalize a fragment before a speaker has finished
        // thinking. Keep the existing silence deadline and splice in the next
        // recognition segment, instead of dispatching a premature request.
        if !failed && RecallSpeechRule.pause(partial) > .seconds(1) {
            listen()
            carriedPhrase = partial
        } else { submit() }
    }

    private func receive(_ text: String) {
        guard phase == .waiting || phase == .speaking || phase == .listening else { return }
        if phase == .listening && !playback.isEmpty && ProcessInfo.processInfo.systemUptime >= tailUntil {
            playback = ""
            if let echo = lastEcho, VoicePlaybackEchoPolicy.words(echo).count >= 4 { interruptedPrefix = echo }
            lastEcho = nil
        }
        #if os(macOS)
        let suffix = interruptedPrefix.flatMap { RecallSpeechRule.splitEcho(text, prefix: $0) }
        let fresh = suffix?.rest ?? text
        guard let value = RecallSpeechRule.directMicText(fresh, during: playback, echo: lastEcho,
                                                        speaking: phase == .speaking) else { return }
        #else
        let fresh = String(VoiceBargeInPolicy.newSpeech(in: text, alreadyHeard: interruptedPrefix))
        let value = RecallSpeechRule.userText(fresh, during: playback, priorEcho: lastEcho)
        #endif
        if value.isEmpty {
            if !playback.isEmpty && !fresh.isEmpty { lastEcho = fresh }
            return
        }
        if phase == .waiting || phase == .speaking {
            guard RecallSpeechRule.stopsPlayback(value) ||
                    value.filter({ $0.isLetter || $0.isNumber }).count >= 2 else { return }
            // Stop the answer immediately but leave the current recognizer
            // intact. “停一下” is often only the first half of the question.
            interrupt(reset: false)
            interrupting = true
        }
        if value != text, text.hasSuffix(value) {
            #if os(macOS)
            // Keep the original boundary through punctuation revisions.
            if suffix == nil { interruptedPrefix = String(text.dropLast(value.count)) }
            #else
            interruptedPrefix = String(text.dropLast(value.count))
            #endif
        }
        playback = ""
        lastEcho = nil
        if partial.isEmpty { Self.log.notice("recognized speech") }
        inputHint = nil
        recovered = false
        #if os(macOS)
        let utterance = interrupting && interruptedPrefix != nil ?
            RecallSpeechRule.afterEcho(value, revised: suffix?.revised == true) : value
        #else
        let utterance = value
        #endif
        let next = interrupting ? RecallSpeechRule.afterInterruption(utterance) : utterance
        let question = carriedPhrase.isEmpty || next.hasPrefix(carriedPhrase) ? next : carriedPhrase + next
        if question.isEmpty {
            partial = ""
            silence?.cancel()
            resetIdle()
            silence = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                guard let self, phase == .listening, partial.isEmpty, !input.heardRecently else { return }
                listen()
            }
            return
        }
        guard question != partial else { return }
        failures = 0
        partial = question
        resetIdle()
        silence?.cancel()
        silence = Task { [weak self] in
            do { try await Task.sleep(for: RecallSpeechRule.pause(question)) } catch { return }
            // Dictation partials may lag speech; avoid cutting an active phrase.
            for _ in 0..<12 where self?.input.heardRecently == true {
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.submit()
        }
    }

    func submit() {
        guard phase == .listening, !partial.isEmpty else { return }
        let text = partial
        silence?.cancel()
        idle?.cancel()
        partial = ""
        phase = .waiting
        Self.log.notice("question submitted")
        listen()
        onQuestion?(text)
    }

    func interrupt(reset: Bool = true) {
        guard phase == .waiting || phase == .speaking else { return }
        quickPause?.cancel()
        spoken = nil
        playback = ""
        speaker.stopSpeaking(at: .immediate)
        phase = .listening
        check = RecallMicCheck(since: ProcessInfo.processInfo.systemUptime)
        Self.log.notice("interrupted manual=\(reset, privacy: .public)")
        onInterrupt?()
        if reset { listen() }
        resetIdle()
    }

    /// Stop talking over the user even if dictation is still preparing its
    /// first partial. A noise or cough alone only causes a short, reversible
    /// pause. Never use energy alone to discard an answer or start a question.
    private func watchForSpeech() {
        quickPause?.cancel()
        guard engine?.inputNode.isVoiceProcessingEnabled == true else { return }
        quickPause = Task { [weak self] in
            var start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                guard let self, phase == .speaking else { return }
                guard input.speaking(since: start), speaker.isSpeaking,
                      speaker.pauseSpeaking(at: .immediate) else { continue }
                let pausedAt = ProcessInfo.processInfo.systemUptime
                // A fixed timeout can resume TTS in the middle of a real
                // question when dictation has not returned any words yet.
                do {
                    try await Task.sleep(for: .milliseconds(600))
                    while input.stillTalking(after: pausedAt), ProcessInfo.processInfo.systemUptime - pausedAt < 2.5 {
                        try await Task.sleep(for: .milliseconds(70))
                    }
                } catch { return }
                guard phase == .speaking, !Task.isCancelled else { return }
                speaker.continueSpeaking()
                // Don't keep pausing for a noisy route.
                start = ProcessInfo.processInfo.systemUptime + 1.2
            }
        }
    }

    func answer(_ text: String) {
        guard phase == .waiting else { return }
        let words = RecallSpeechRule.spoken(text)
        guard !words.isEmpty, let voice = AVSpeechSynthesisVoice(language: "zh-CN") else {
            phase = .listening
            check = RecallMicCheck(since: ProcessInfo.processInfo.systemUptime)
            resetIdle()
            issue = "暂时无法朗读，请查看文字回答。"
            return
        }
        issue = nil
        let utterance = AVSpeechUtterance(string: words)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        spoken = utterance
        playback = String(words.prefix(32))
        phase = .speaking
        Self.log.notice("playback requested")
        resetIdle()
        speaker.speak(utterance)
        watchForSpeech()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                                       utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let words = utterance.speechString as NSString
        let end = min(words.length, NSMaxRange(range) + 8)
        #if os(macOS)
        let start = 0  // The native dictation stream includes already finalized phrases.
        #else
        let start = max(0, end - 80)
        #endif
        let fragment = words.substring(with: words.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start)))
        Task { @MainActor [weak self] in
            guard let self, let active = self.spoken, ObjectIdentifier(active) == id else { return }
            self.playback = fragment
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.phase == .speaking, let active = self.spoken, ObjectIdentifier(active) == id else { return }
            self.quickPause?.cancel()
            self.spoken = nil
            // Do not throw away the microphone window at the playback boundary.
            // Dictation may not yet have delivered the first user syllable.
            #if os(macOS)
            // Only filter matching speech during this interval. A distinct
            // follow-up can still be received on the first callback.
            self.tailUntil = ProcessInfo.processInfo.systemUptime + 2.2
            #else
            self.tailUntil = ProcessInfo.processInfo.systemUptime + 0.55
            #endif
            self.phase = .listening
            self.check = RecallMicCheck(since: self.tailUntil)
            Self.log.notice("playback finished")
            self.resetIdle()
        }
    }

    func stop(_ message: String? = nil) {
        if phase == .waiting { onInterrupt?() }
        prepare?.cancel()
        quickPause?.cancel()
        silence?.cancel()
        idle?.cancel()
        monitor?.cancel()
        monitor = nil
        inputHint = nil
        phase = .off
        partial = ""
        issue = message
        spoken = nil
        playback = ""
        speaker.stopSpeaking(at: .immediate)
        speaker.delegate = nil
        closeInput()
        recognizer = nil
        #if os(iOS)
        if let (category, mode, options) = savedRoute {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(category, mode: mode, options: options)
            savedRoute = nil
        }
        #endif
    }
}

import Accelerate
import AVFoundation
import Speech
import SwiftUI

/// Keep real-time callbacks off the UI actor. Only one recognizer consumes a buffer.
private final class RecallInput: @unchecked Sendable {
    private let lock = NSLock()
    private var lastActivity: TimeInterval = 0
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
        return ProcessInfo.processInfo.systemUptime - lastActivity < 0.32
    }

    func stillTalking(after pause: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // Reject the loudspeaker tail. Give dictation time to resolve a word
        // that sounds like part of the answer, even if the user just stopped.
        return lastActivity - pause >= 0.16 && ProcessInfo.processInfo.systemUptime - lastActivity < 0.55
    }

    private var active: SFSpeechAudioBufferRecognitionRequest?

    func replace(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        let old = active
        active = request
        lock.unlock()
        old?.endAudio()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            var rms: Float = 0
            vDSP_rmsqv(ch, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
            let now = ProcessInfo.processInfo.systemUptime
            if rms > max(0.028, noise * 6) {
                if strongSince == nil || now - strongUntil > 0.08 { strongSince = now }
                strongUntil = now
            } else if now - strongUntil > 0.065 {
                strongSince = nil
            }
            if rms > max(0.008, noise * 3.5) {
                lastActivity = now
            } else {
                noise = 0.95 * noise + 0.05 * rms
            }
        }
        active?.append(buffer)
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
    private let input = RecallInput()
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
            do {
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                savedRoute = (session.category, session.mode, session.categoryOptions)
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try session.setActive(true)
                #endif
                let audio = AVAudioEngine()
                let node = audio.inputNode
                // Enable acoustic echo cancellation before installing the input tap.
                if !node.isVoiceProcessingEnabled {
                    // Some USB audio interfaces cannot run VoiceProcessingIO.
                    // Keep transcript echo filtering on those routes as well.
                    try? node.setVoiceProcessingEnabled(true)
                }
                let format = node.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { stop("没有可用的麦克风。"); return }
                engine = audio
                Self.tap(node, input)
                speaker.delegate = self
                #if os(iOS)
                speaker.usesApplicationAudioSession = true
                #endif
                audio.prepare()
                try audio.start()
                observeAudio(audio)
                phase = .listening
                listen()
                resetIdle()
            } catch { stop("麦克风或扬声器暂不可用，请检查音频设备后重试。") }
        }
        #endif
    }

    nonisolated private static func tap(_ node: AVAudioInputNode, _ input: RecallInput) {
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in input.append(buffer) }
    }

    private func observeAudio(_ audio: AVAudioEngine) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: audio, queue: .main) { [weak self] _ in
            Task { @MainActor in
                if self?.engine?.isRunning == false { self?.stop("音频设备已切换，请重新开启语音。") }
            }
        })
        #if os(iOS)
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] event in
            guard event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.stop("语音已中断，可点麦克风继续。") }
        })
        #endif
    }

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
            if failures >= 3 { stop("暂时无法听清，请检查麦克风后重试。") }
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
        let fresh = String(VoiceBargeInPolicy.newSpeech(in: text, alreadyHeard: interruptedPrefix))
        let value = RecallSpeechRule.userText(fresh, during: playback, priorEcho: lastEcho)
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
            interruptedPrefix = String(text.dropLast(value.count))
        }
        playback = ""
        lastEcho = nil
        let next = interrupting ? RecallSpeechRule.afterInterruption(value) : value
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
        resetIdle()
        speaker.speak(utterance)
        watchForSpeech()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                                       utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let words = utterance.speechString as NSString
        let end = min(words.length, NSMaxRange(range) + 8)
        let start = max(0, end - 80)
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
            self.tailUntil = ProcessInfo.processInfo.systemUptime + 0.55
            self.phase = .listening
            self.resetIdle()
        }
    }

    func stop(_ message: String? = nil) {
        if phase == .waiting { onInterrupt?() }
        prepare?.cancel()
        quickPause?.cancel()
        silence?.cancel()
        idle?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        phase = .off
        partial = ""
        issue = message
        spoken = nil
        playback = ""
        speaker.stopSpeaking(at: .immediate)
        speaker.delegate = nil
        retire()
        recognizer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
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

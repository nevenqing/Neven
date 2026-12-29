import AVFoundation
import SwiftUI
import UIKit

/// Keep the draft ID across interruptions until a successful save or a confirmed empty recording.
struct PhoneVoiceDraft {
    let url: URL
    let id: UUID
    let date: Date
    let target: Target

    struct Target: Codable, Equatable, Sendable {
        let category: CaptureCategory
        let topicID: String?
        let fallbackDay: Date?
        let inferDate: Bool

        static let note = Self(category: .idea, topicID: nil, fallbackDay: nil, inferDate: true)
    }

    func persistDestination() throws {
        try JSONEncoder().encode(Context(date: date, target: target)).write(to: contextURL, options: .atomic)
    }

    private struct Context: Codable {
        let date: Date
        let target: Target
    }

    private var contextURL: URL { url.deletingPathExtension().appendingPathExtension("json") }

    var reviewURL: URL { url.deletingPathExtension().appendingPathExtension("review") }

    func removeContext() {
        try? FileManager.default.removeItem(at: contextURL)
        try? FileManager.default.removeItem(at: reviewURL)
    }

    var hasReview: Bool { FileManager.default.fileExists(atPath: reviewURL.path) }

    // A review can contain user edits even if the audio itself is empty.
    func discardUnrecognized() throws {
        guard !hasReview else { throw CocoaError(.fileWriteNoPermission) }
        try discard()
    }

    func discard() throws {
        try FileManager.default.removeItem(at: url)
        removeContext()
    }

    static func directory(_ root: URL) -> URL {
        root.appendingPathComponent("PhoneVoiceDrafts", isDirectory: true)
    }

    static func make(in root: URL, target: Target = .note) throws -> Self {
        let folder = directory(root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID()
        let draft = Self(url: folder.appendingPathComponent(id.uuidString + ".caf"), id: id, date: Date(), target: target)
        if target != .note {
            try draft.persistDestination()
        }
        return draft
    }

    @MainActor static func pending(in store: CaptureStore) throws -> [Self] {
        let folder = directory(store.localDirectory)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])
        return files.compactMap { url -> Self? in
            guard ["caf", "m4a"].contains(url.pathExtension), let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
            else { return nil }
            let contextURL = url.deletingPathExtension().appendingPathExtension("json")
            if store.hasProcessed(id) {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: contextURL)
                try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("review"))
                return nil
            }
            // Legacy recordings had no destination metadata and were always notes.
            let context = try? JSONDecoder().decode(Context.self, from: Data(contentsOf: contextURL))
            let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
            return Self(url: url, id: id, date: context?.date ?? date ?? Date(), target: context?.target ?? .note)
        }.sorted { $0.date < $1.date }
    }

    @MainActor func commit(_ text: String, to store: CaptureStore, audio: RecordAttachmentPicker.Selection? = nil) throws -> Capture {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = content.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let category = target.category.unified
        let kind = category.kind(for: content, hasAttachment: audio != nil)
        guard !content.isEmpty, let first = parts.first, let record = store.add(content, id: id, capturedAt: date, kindOverride: kind,
            attachment: audio?.attachment, inferDueDate: category == .task && target.inferDate,
            fallbackDueDate: target.fallbackDay,
            formattedBody: (String(first), String(parts.dropFirst().first ?? "")), topicID: target.topicID,
            quickMemoText: category == .idea ? content : nil, origin: .phoneVoice) else {
            audio?.discard()
            throw CocoaError(.fileWriteUnknown)
        }
        audio?.finish(keeping: record.attachment)
        try? discard()
        return record
    }
}

// The input tap owns the audio samples. Publish only successfully written frames.
private final class PhoneAudioSink: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var frames: Int64 = 0
    private var peak: Float = 0
    private var hasSignal = false
    private var failed = false
    private let rate: Double

    init(_ url: URL, format: AVAudioFormat) throws {
        rate = format.sampleRate
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        file = try AVAudioFile(forWriting: url, settings: settings,
                               commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    }

    static func amplitude(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        var maxSample: Float = 0
        for c in 0..<Int(buffer.format.channelCount) {
            for f in 0..<Int(buffer.frameLength) {
                let sample = channels[c][f * buffer.stride]
                guard sample.isFinite else { return 1 } // Never classify invalid data as silence.
                maxSample = max(maxSample, abs(sample))
            }
        }
        return maxSample
    }

    func attach(to input: AVAudioInputNode, onAudio: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil) {
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [self] buffer, _ in
            lock.lock()
            defer { lock.unlock() }
            guard let file, !failed else { return }
            do {
                try file.write(from: buffer)
                onAudio?(buffer)
                frames += Int64(buffer.frameLength)
                peak = max(peak, Self.amplitude(buffer))
                hasSignal = hasSignal || peak > 0
            } catch { failed = true }
        }
    }

    func read() -> (seconds: Double, peak: Float, hasSignal: Bool, failed: Bool) {
        lock.lock()
        defer { peak = 0; lock.unlock() }
        return (Double(frames) / rate, peak, hasSignal, failed)
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        file = nil
    }

    // A quiet recording can still contain speech. Only skip digital zeroes.
    static func silent(_ url: URL) -> Bool {
        guard let audio = try? AVAudioFile(forReading: url), audio.length >= 0 else { return false }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4096) else { return false }
        while audio.framePosition < audio.length {
            do { try audio.read(into: buffer) } catch { return false }
            guard buffer.frameLength > 0, buffer.floatChannelData != nil, amplitude(buffer) == 0 else { return false }
        }
        return true
    }

    private struct FileStamp: Equatable {
        let number: UInt64
        let size: UInt64
        let modified: Date

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let number = attributes[.systemFileNumber] as? NSNumber,
                  let size = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            self.number = number.uint64Value
            self.size = size.uint64Value
            self.modified = modified
        }
    }

    // Recheck legacy silent drafts before removing them. Failed probes, edits and
    // files that changed during the probe must remain recoverable.
    static func firstRecoverable(_ drafts: [PhoneVoiceDraft], probe: (URL) -> Bool = silent) -> PhoneVoiceDraft? {
        drafts.first { draft in
            guard !draft.hasReview, let stamp = FileStamp(draft.url),
                  probe(draft.url), stamp == FileStamp(draft.url) else { return true }
            do { try draft.discardUnrecognized(); return false }
            catch { return true }
        }
    }
}

@MainActor
final class PhoneRecorder: ObservableObject {
    enum Phase: Equatable { case preparing, recording, paused, saving, review, draft, empty, blocked, error }
    #if BRACKET_PUBLIC_CN
    @Published private(set) var speechSetup: PublicSpeechSetup?
    private(set) var audioOnly = false
    #else
    let audioOnly = false
    #endif
    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var message = ""
    @Published private(set) var draft: PhoneVoiceDraft?
    @Published private(set) var review: VoiceTaskPlan?
    @Published private(set) var liveText = ""
    @Published private(set) var preview: QuickVoiceTake?
    private var speech: PhoneLiveSpeech?
    private var previewWork: Task<Void, Never>?
    private var heldCatalog: CaptureBrowseCatalog?
    private var isQuick = false
    private var restoreHaptics = false
    @Published var seconds = 0
    @Published var levels = Array(repeating: CGFloat(0), count: 31)
    @Published private(set) var storedFromIsland: Capture?
    private var activity: PhoneLiveSession?
    var canContinueInBackground: Bool { activity?.visible == true }
    var inSession: Bool { phase == .recording || phase == .paused }
    private var engine: AVAudioEngine?
    private var sink: PhoneAudioSink?
    private var monitor: Task<Void, Never>?
    private var backgroundID = UIBackgroundTaskIdentifier.invalid
    private var work: Task<Void, Never>?

    private var target: PhoneVoiceDraft.Target = .note

    func open(_ store: CaptureStore, target: PhoneVoiceDraft.Target, quick: Bool = false,
              catalog: CaptureBrowseCatalog? = nil) async {
        isQuick = quick
        heldCatalog = catalog
        self.target = target
        do {
            // An unfinished task review belongs to task capture. It must
            // not intercept the next note, bookmark or shortcut recording.
            let candidates = try PhoneVoiceDraft.pending(in: store).filter {
                $0.target.category == target.category || !$0.hasReview
            }
            // A normal press has no interrupted audio to probe. Don't schedule
            // a worker or wait for its result on that path.
            let pending = candidates.isEmpty ? nil : await Task.detached(priority: .userInitiated) {
                PhoneAudioSink.firstRecoverable(candidates)
            }.value
            guard !Task.isCancelled else { return }
            if let pending {
                draft = pending
                if pending.target.category == .task, let plan = VoiceTaskPlan.load(pending) {
                    review = plan
                    phase = .review
                    return
                }
                message = "有一段录音还没存入" + pending.target.category.label
                phase = .draft
                return
            }
        } catch {
            phase = .error
            message = "暂时无法读取录音，请稍后重试"
            return
        }
        await start(store)
    }

    func start(_ store: CaptureStore) async {
        #if BRACKET_PUBLIC_CN
        guard engine == nil, work == nil else { return }
        audioOnly = false
        phase = .preparing
        let setup = await PublicSpeechSetup.check()
        guard !Task.isCancelled else { return }
        if setup != .ready {
            speechSetup = setup
            message = setup.explanation
            phase = .error
            return
        }
        speechSetup = nil
        #endif
        await startMicrophone(store)
    }

    #if BRACKET_PUBLIC_CN
    func prepareSpeech() async {
        let result = await PublicSpeechSetup.check(download: true)
        guard !Task.isCancelled else { return }
        speechSetup = result
        message = result.explanation
    }

    func startAudioOnly(_ store: CaptureStore) async {
        guard engine == nil, work == nil else { return }
        isQuick = false
        audioOnly = true
        speechSetup = nil
        await startMicrophone(store)
    }
    #endif

    private func startMicrophone(_ store: CaptureStore) async {
        guard engine == nil, work == nil else { return }
        phase = .preparing
        review = nil
        draft = nil
        if AVAudioApplication.shared.recordPermission != .granted {
            guard await AVAudioApplication.requestRecordPermission() else { phase = .blocked; return }
        }
        // The first permission dialog can dismiss just before UIKit becomes active.
        for _ in 0..<15 where !Task.isCancelled && UIApplication.shared.applicationState == .inactive {
            try? await Task.sleep(for: .milliseconds(80))
        }
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active else {
            phase = .error
            message = "请回到 括号清单 再开始录音"
            return
        }
        begin(store, retry: false)
    }

    private func begin(_ store: CaptureStore, retry: Bool) {
        guard UIApplication.shared.applicationState == .active else {
            phase = .error
            message = "请回到 括号清单 再试"
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            if retry {
                try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker])
            } else {
                try session.setCategory(.record, mode: .default)
            }
            if isQuick, !session.allowHapticsAndSystemSoundsDuringRecording {
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                restoreHaptics = session.allowHapticsAndSystemSoundsDuringRecording
            }
            try session.setActive(true)
            if retry, let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                if let front = builtIn.dataSources?.first(where: { $0.orientation == .front }) {
                    try? builtIn.setPreferredDataSource(front)
                }
                try session.setPreferredInput(builtIn)
            }
            if AVAudioApplication.shared.isInputMuted {
                deactivate()
                phase = .error
                message = "括号清单 的麦克风已静音，请取消静音后重试"
                return
            }
            guard session.isInputAvailable, !session.currentRoute.inputs.isEmpty else {
                deactivate()
                if retry {
                    phase = .error
                    message = "麦克风暂不可用，请结束通话或断开外接设备后重试"
                } else {
                    retryStart(store, retry: false)
                }
                return
            }
            let ready = isQuick ? UIImpactFeedbackGenerator(style: .light) : nil
            ready?.prepare()
            let audio = AVAudioEngine()
            let input = audio.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32
            else { throw CocoaError(.fileReadUnknown) }
            let item = try PhoneVoiceDraft.make(in: store.localDirectory, target: target)
            let writer: PhoneAudioSink
            do { writer = try PhoneAudioSink(item.url, format: format) }
            catch { item.removeContext(); throw error }
            if isQuick {
                let stream = PhoneLiveSpeech(format: format) { [weak self] text in
                    guard let self, self.phase == .recording, self.draft?.id == item.id else { return }
                    self.updatePreview(text, draft: item)
                }
                speech = stream
                writer.attach(to: input) { buffer in stream.append(buffer) }
            } else {
                writer.attach(to: input)
            }
            engine = audio
            sink = writer
            draft = item
            audio.prepare()
            try audio.start()
            seconds = 0
            levels = Array(repeating: 0, count: 31)
            message = retry ? "已切换录音输入，请对着手机顶部再说一遍" : ""
            phase = .recording
            ready?.impactOccurred()
            if !isQuick { beginActivity(store) }
            monitor = Task { [weak self] in
                var last = 0.0
                var stalled = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard let self, self.sink === writer else { return }
                    guard phase == .recording else { stalled = 0; continue }
                    let sample = writer.read()
                    stalled = sample.seconds > last ? 0 : stalled + 1
                    last = sample.seconds
                    seconds = Int(last)
                    let level = CGFloat(max(0, min(1, (20 * log10(max(0.000001, sample.peak)) + 65) / 55)))
                    levels = Array(levels.dropFirst()) + [level]
                    if sample.hasSignal {
                        let hint = isQuick && liveText.isEmpty && sample.seconds >= 2.5 ? "正在录音，松开后完成转写" : ""
                        if message != hint { message = hint }
                    } else if sample.seconds >= 2, message.isEmpty {
                        message = "还没收到声音，请对着麦克风说话"
                    }
                    if sample.failed || stalled >= 15 || (!sample.hasSignal && sample.seconds >= 5) {
                        let muted = AVAudioApplication.shared.isInputMuted
                        let port = AVAudioSession.sharedInstance().currentRoute.inputs.first
                        let route = port?.selectedDataSource?.dataSourceName ?? port?.portName ?? "无输入"
                        let status = "retry=\(retry) muted=\(muted) route=\(route) seconds=\(last) writeFailed=\(sample.failed) stalled=\(stalled)"
                        try? status.write(to: URL.cachesDirectory.appendingPathComponent("phone-input-status.txt"), atomically: true, encoding: .utf8)
                        deactivate()
                        if writer.read().hasSignal {
                            phase = .draft
                            message = "录音中断，已保留录到的部分"
                        } else if muted {
                            phase = .error
                            message = "麦克风已静音，请取消静音后重试"
                        } else {
                            retryStart(store, retry: retry)
                        }
                        return
                    }
                }
            }
        } catch {
            deactivate()
            retryStart(store, retry: retry)
        }
    }

    private func updatePreview(_ text: String, draft: PhoneVoiceDraft) {
        guard text != liveText else { return }
        liveText = text
        guard previewWork == nil else { return }
        // Coalesce partial revisions. Never queue a parse for every audio frame.
        previewWork = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.phase == .recording {
                let source = self.liveText, catalog = self.heldCatalog
                let take = await Task.detached(priority: .userInitiated) {
                    QuickVoiceTake(text: source, draft: draft, catalog: catalog)
                }.value
                guard !Task.isCancelled, self.draft?.id == draft.id else { return }
                self.preview = take
                do { try await Task.sleep(for: .milliseconds(115)) } catch { return }
                if source == self.liveText { break }
            }
            if !Task.isCancelled { self.previewWork = nil }
        }
    }

    // Neither an old recoverable draft nor a previous review belongs to this touch.
    func abandonHold(keep: Bool) {
        guard isQuick, inSession || phase == .preparing else { return }
        let current = draft
        isQuick = false
        if engine != nil || monitor != nil { deactivate() }
        if keep, let current, FileManager.default.fileExists(atPath: current.url.path) {
            message = "录音中断，已保留录到的部分"
            phase = .draft
        } else {
            if let current, FileManager.default.fileExists(atPath: current.url.path) {
                do { try current.discardUnrecognized() }
                catch { message = "未能清理录音，已保留草稿"; phase = .draft; return }
            }
            draft = nil
            phase = .empty
        }
    }

    func finishQuick(_ store: CaptureStore, editing: Bool, catalog: CaptureBrowseCatalog?,
                     completed: @escaping (QuickVoiceResult) -> Void) {
        guard isQuick, phase == .recording, let draft, work == nil else { completed(.recover); return }
        isQuick = false
        phase = .saving
        let stream = speech
        speech = nil
        let writer = sink
        deactivate()
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "保存语音输入") { [weak self] in
            self?.work?.cancel()
            self?.endBackground()
        }
        work = Task {
            defer { endBackground(); work = nil }
            do {
                guard let sample = writer?.read(), !sample.failed else { stream?.cancel(); throw CocoaError(.fileWriteUnknown) }
                guard sample.hasSignal else { stream?.cancel(); throw PhoneWatchVoiceInbox.TranscriptionError.empty }
                // The last partial can miss the final word or a spoken date correction.
                // Only accept the recognizer's finalized result, with file recovery on failure.
                let text: String
                if let final = await stream?.finish(), final.contains(where: { $0.isNumber || $0.isLetter }) {
                    text = final.trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    try Task.checkCancellation()
                    text = try await PhoneWatchVoiceInbox.transcribePhoneRecording(draft.url)
                }
                try Task.checkCancellation()
                guard text.contains(where: { $0.isLetter || $0.isNumber }) else { throw PhoneWatchVoiceInbox.TranscriptionError.empty }
                let take = await Task.detached(priority: .userInitiated) {
                    QuickVoiceTake(text: text, draft: draft, catalog: catalog)
                }.value
                try Task.checkCancellation()
                if editing && take.intent.items.count <= 1 {
                    completed(.edit(.init(draft: take.draft, text: text, task: take.intent.items.first)))
                    return
                }
                if !editing {
                    do {
                        completed(.saved(try take.commit(to: store, catalog: catalog)))
                        return
                    } catch {
                        guard take.draft.target.category == .task, !store.hasProcessed(draft.id) else { throw error }
                    }
                }
                // Keep the resolved task(s) in the editor even when a write fails.
                // The original audio remains recoverable until a successful commit.
                let plan = take.plan()
                self.draft = take.draft
                review = plan
                phase = .review
                do {
                    try take.draft.persistDestination()
                    try plan.persist(take.draft)
                } catch {
                    message = "任务草稿暂未写入，录音已保留"
                }
                completed(.recover)
            } catch PhoneWatchVoiceInbox.TranscriptionError.empty where !Task.isCancelled {
                do {
                    try draft.discardUnrecognized()
                    self.draft = nil
                    phase = .empty
                    completed(.empty)
                } catch {
                    message = "录音暂时无法清理，已保留草稿"
                    phase = .draft
                    completed(.recover)
                }
            } catch {
                message = "未能完成转写或保存，录音已保留在本机"
                phase = .draft
                completed(.recover)
            }
        }
    }

    func presentRecorder() { isQuick = false }

    private func beginActivity(_ store: CaptureStore) {
        let session = PhoneLiveSession(.voice)
        activity = session
        session.onDismiss = { [weak self] in
            guard let self, inSession else { return }
            save(store) { [weak self] record in self?.storedFromIsland = record }
        }
        session.command = { [weak self] stop, resume in
            guard let self, inSession else { throw PhoneTodayActivity.CommandError.changed }
            if stop {
                save(store) { [weak self] record in self?.storedFromIsland = record }
            } else if resume == (phase == .paused) {
                togglePause()
            }
        }
        session.show(.init(phase: .recording, label: "正在录音", started: Date()))
    }

    func togglePause() {
        guard let engine, let sink, let activity, inSession else { return }
        if phase == .recording {
            engine.pause()
            seconds = Int(sink.read().seconds)
            phase = .paused
            activity.show(.init(phase: .paused, label: "录音已暂停", seconds: seconds))
        } else {
            do {
                try engine.start()
                message = ""
                phase = .recording
                activity.show(.init(phase: .recording, label: "正在录音",
                                    started: Date().addingTimeInterval(-sink.read().seconds)))
            } catch {
                message = "请回到 括号清单 继续录音，或停止并保存"
                activity.show(.init(phase: .paused, label: "打开 括号清单 继续录音", seconds: seconds))
            }
        }
    }

    private func retryStart(_ store: CaptureStore, retry: Bool) {
        draft = nil
        if retry {
            message = "未收到麦克风声音，请结束通话或断开外接设备后重试"
            phase = .error
            return
        }
        phase = .preparing
        monitor = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard UIApplication.shared.applicationState == .active else {
                self?.phase = .error
                self?.message = "未收到声音，回到 括号清单 再试一次"
                return
            }
            self?.begin(store, retry: true)
        }
    }

    func deactivate() {
        speech?.cancel()
        speech = nil
        previewWork?.cancel()
        previewWork = nil
        activity?.cancel()
        activity = nil
        monitor?.cancel()
        monitor = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        sink?.finish()
        // A microphone retry can close an all-zero file before save() is called.
        if phase != .saving, let final = sink?.read(), !final.hasSignal, !final.failed {
            try? draft?.discardUnrecognized()
        }
        engine = nil
        sink = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        if restoreHaptics {
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(false)
            restoreHaptics = false
        }
    }

    func save(_ store: CaptureStore, keepAudio: Bool = false, didSave: @escaping (Capture) -> Void) {
        guard let draft, inSession || phase == .draft, work == nil else { return }
        let keepAudio = keepAudio || (inSession && audioOnly)
        let progress = activity ?? PhoneLiveSession(.voice)
        activity = nil
        phase = .saving
        progress.show(.init(phase: .working, label: keepAudio ? "正在保存音频" : "正在转写录音"))
        if engine != nil { deactivate() }
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "保存语音速记") { [weak self] in
            self?.work?.cancel()
            progress.finish("录音已保留，打开重试", failed: true)
            self?.endBackground()
        }
        work = Task {
            defer { progress.cancel(); endBackground(); work = nil }
            do {
                let silent = await Task.detached { PhoneAudioSink.silent(draft.url) }.value
                try Task.checkCancellation()
                if silent { throw PhoneWatchVoiceInbox.TranscriptionError.empty }
                let record: Capture
                if keepAudio {
                    let folder = store.localDirectory.appendingPathComponent("Attachments", isDirectory: true)
                    let selection = try await Task.detached {
                        try RecordAttachmentPicker.importFiles([draft.url], addingTo: nil, directory: folder)
                    }.value
                    record = try draft.commit("语音速记", to: store, audio: selection)
                } else {
                    let text = try await PhoneWatchVoiceInbox.transcribePhoneRecording(draft.url)
                    try Task.checkCancellation()
                    if draft.target.category == .task {
                        let ai = UserDefaults.standard.object(forKey: VoiceTaskModel.modeKey) as? Bool ?? true
                        let plan = VoiceTaskPlan(recordingID: draft.id, text: text, ai: ai)
                        // Background stops must never publish unconfirmed tasks.
                        try plan.persist(draft)
                        review = plan
                        phase = .review
                        progress.finish("已转写，打开应用确认任务")
                        return
                    }
                    record = try draft.commit(text, to: store)
                }
                progress.finish("已存入" + record.category.label)
                didSave(record)
            } catch PhoneWatchVoiceInbox.TranscriptionError.empty where !Task.isCancelled {
                do {
                    try draft.discardUnrecognized()
                    self.draft = nil
                    message = "未识别到文字，本次未保存"
                    phase = .empty
                    progress.cancel()
                } catch {
                    message = "录音暂时无法清理，已保留草稿"
                    phase = .draft
                    progress.finish(message, failed: true)
                }
            } catch {
                progress.finish("录音已保留，打开重试", failed: true)
                phase = .draft
                message = (error as? LocalizedError)?.errorDescription ?? "未能完成转写或保存，录音已保留在本机"
            }
        }
    }

    private func endBackground() {
        guard backgroundID != .invalid else { return }
        let id = backgroundID
        backgroundID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    func discard() -> Bool {
        guard let draft, phase == .draft || phase == .review else { return false }
        do { try draft.discard(); return true }
        catch { message = "删除失败，录音仍在本机"; return false }
    }
}

struct PhoneVoiceCapture: View {
    let store: CaptureStore
    let target: PhoneVoiceDraft.Target
    @ObservedObject var sync: CaptureFolderSync
    private let alreadyStarted: Bool
    private let saved: (Capture, Int) -> Void
    @StateObject private var mic: PhoneRecorder
    @AppStorage(VoiceTaskModel.modeKey) private var ai = true
    @State private var opened = false

    @MainActor init(store: CaptureStore, target: PhoneVoiceDraft.Target, sync: CaptureFolderSync,
                    recorder: PhoneRecorder?, saved: @escaping (Capture, Int) -> Void) {
        self.store = store
        self.target = target
        self.sync = sync
        self.alreadyStarted = recorder != nil
        self.saved = saved
        _mic = StateObject(wrappedValue: recorder ?? PhoneRecorder())
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var confirmDelete = false
    #if BRACKET_PUBLIC_CN
    @State private var preparingSpeech = false
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize

    private var busy: Bool { [.preparing, .recording, .paused, .saving].contains(mic.phase) }

    var body: some View {
        Group {
            if let plan = mic.review, let draft = mic.draft, mic.phase == .review {
                VoiceTaskReview(store: store, draft: draft, plan: plan, sync: sync, saved: saved,
                                recordAgain: { Task { await mic.start(store) } })
                    .id(draft.id)
            } else {
                recording
            }
        }
        .presentationDetents(mic.phase == .review || typeSize.isAccessibilitySize ? [.large] : [.height(340), .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(busy)
        .task {
            guard !opened else { return }
            opened = true
            if !alreadyStarted { await mic.open(store, target: target) }
        }
        .onDisappear { if mic.phase != .saving { mic.deactivate() } }
        .onChange(of: mic.storedFromIsland?.id) { _, _ in
            if let record = mic.storedFromIsland { complete(record) }
        }
        .onChange(of: scene) { _, new in
            if new == .background, mic.inSession, !mic.canContinueInBackground { save() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
            guard event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
            if mic.inSession { save() }
        }
        .confirmationDialog("删除这段尚未保存的录音？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除录音", role: .destructive) { if mic.discard() { dismiss() } }
        }
    }

    private var recording: some View {
        VStack(spacing: 12) {
            HStack {
                if !mic.audioOnly && (mic.draft?.target ?? target).category == .task && mic.inSession {
                    VoiceAIModeButton(enabled: $ai)
                    Spacer()
                    Text("语音任务").font(.headline)
                } else {
                    Text("语音录入 · " + (mic.draft?.target ?? target).category.label).font(.headline)
                    Spacer()
                }
                if !busy {
                    Button { dismiss() } label: {
                        NevenActionIcon.close.image().foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel("关闭")
                }
            }.frame(height: 44)
            Spacer(minLength: 0)
            switch mic.phase {
            case .review:
                EmptyView()
            case .preparing:
                ProgressView("正在准备麦克风…")
            case .recording, .paused:
                Text(String(format: "%02d:%02d", mic.seconds / 60, mic.seconds % 60))
                    .font(.system(size: 36, weight: .medium, design: .rounded)).monospacedDigit()
                PhoneVoiceLevel(levels: mic.levels).opacity(mic.phase == .paused ? 0.35 : 1)
                HStack(spacing: 30) {
                    Button(action: mic.togglePause) {
                        (mic.phase == .paused ? NevenActionIcon.play : .pause).control(24, target: 52)
                            .background(.quaternary, in: Circle())
                    }
                    .accessibilityLabel(mic.phase == .paused ? "继续录音" : "暂停录音")
                    .accessibilityIdentifier("phoneVoicePause")
                    Button(action: save) {
                        NevenActionIcon.stop.control(28, target: 60)
                            .foregroundStyle(.white).background(.red, in: Circle())
                    }.accessibilityLabel(mic.audioOnly ? "停止并保存音频" : "停止录音并转写").accessibilityIdentifier("phoneVoiceStop")
                }
                Text(mic.audioOnly ? "仅录音，停止后保存为音频附件" : mic.message.isEmpty ? (mic.phase == .paused ? "已暂停，点播放继续" :
                    mic.canContinueInBackground ? "切到后台继续录音，停止后自动转写" : "离开时自动停止并转写") : mic.message)
                    .font(.footnote).foregroundStyle(.secondary)
            case .saving:
                ProgressView(mic.audioOnly ? "正在保存音频…" : "正在转写录音…")
            case .empty:
                Text(mic.message).font(.callout).foregroundStyle(.secondary)
                    .task {
                        do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
                        if mic.phase == .empty { dismiss() }
                    }
            case .blocked:
                Text("需要允许访问麦克风才能录音").font(.callout)
                Button("打开设置") {
                    if let settings = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(settings) }
                    dismiss()
                }.buttonStyle(.borderedProminent)
            case .error:
                Text(mic.message).multilineTextAlignment(.center)
                #if BRACKET_PUBLIC_CN
                if let setup = mic.speechSetup {
                    if preparingSpeech {
                        ProgressView("正在准备中文语音…").task {
                            await mic.prepareSpeech()
                            preparingSpeech = false
                        }
                    } else if setup == .ready {
                        Button("开始录音") { Task { await mic.start(store) } }.buttonStyle(.borderedProminent)
                    } else {
                        if setup.canDownload {
                            Button("准备中文转写") { preparingSpeech = true }.buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("prepareChineseSpeech")
                        }
                        Button("仅录音，保存为附件") { Task { await mic.startAudioOnly(store) } }
                            .accessibilityIdentifier("voiceAudioOnly")
                    }
                } else {
                    Button("重试") { Task { await mic.open(store, target: target) } }.buttonStyle(.borderedProminent)
                }
                #else
                Button("重试") { Task { await mic.open(store, target: target) } }.buttonStyle(.borderedProminent)
                #endif
            case .draft:
                if let draft = mic.draft {
                    Text(draft.date.formatted(date: .abbreviated, time: .shortened)).font(.footnote).foregroundStyle(RecordTimeColor.metadata)
                }
                Text(mic.message).font(.callout).multilineTextAlignment(.center)
                HStack(spacing: 14) {
                    if #available(iOS 26.0, *) {
                        Button("重新转写", action: save).buttonStyle(.borderedProminent)
                    }
                    Button("保存为音频") { mic.save(store, keepAudio: true, didSave: complete) }.buttonStyle(.bordered)
                }
                HStack(spacing: 28) {
                    Button("另录一条") { Task { await mic.start(store) } }
                    Button("删除录音", role: .destructive) { confirmDelete = true }
                }.font(.callout).frame(minHeight: 44)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24).padding(.vertical, 16)
    }

    private func save() { mic.save(store, didSave: complete) }
    private func complete(_ record: Capture) { dismiss(); saved(record, 1) }
}

struct PhoneVoiceLevel: View {
    let levels: [CGFloat]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule().fill(PhonePalette.accent.opacity(0.3 + 0.7 * Double(index + 1) / Double(levels.count)))
                    .frame(width: 3, height: 4 + levels[index] * 26)
            }
        }.frame(height: 30)
            .accessibilityHidden(true)
    }
}

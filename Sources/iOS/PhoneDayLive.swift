import AVFoundation
import OSLog
import Combine
import Foundation

// Only live, volatile text is held here. A final recording is matched by
// clip ID, even when it arrives after leaving the sheet or after a retry.
protocol DayLocalSpeech: AnyObject {
    func append(_ buffer: AVAudioPCMBuffer)
    func cancel()
}
extension PhoneLiveSpeech: DayLocalSpeech {}

// The preview may cover only the middle of the file. Align a corrected phrase
// to a *unique* nearby spelling. Preserve untouched text and punctuation on
// either side, including words dictated while the HTTP request was in flight.
enum DaySpeechRevision {
    static func merge(_ source: String, with correction: String, live: Bool = false) -> String {
        let clean = correction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return source }
        if source.isEmpty { return clean }
        let original = Array(source)
        let indices = original.indices.filter { original[$0].isLetter || original[$0].isNumber }
        let phrase = clean.filter { $0.isLetter || $0.isNumber }
        guard !indices.isEmpty, !phrase.isEmpty else { return source }
        let target = Array(phrase)
        let base = indices.map { original[$0] }
        if base == target { return source }
        if live && target.starts(with: base) { return clean }
        if live && base.count < target.count, base.count >= 3 {
            let mismatches = zip(base, target).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
            if mismatches * 3 <= base.count { return clean }
        }
        // Bound work for untrusted or unexpectedly long results.
        guard target.count <= 640, base.count <= 1024, target.count >= 3 else { return source }
        // Semi-global edit distance. A free prefix and suffix allow both a
        // late join and a newer, as yet uncorrected tail on the phone.
        var costs = [Int](repeating: 0, count: base.count + 1)
        var starts = Array(0...base.count)
        for (i, character) in target.enumerated() {
            var diagonal = costs[0], origin = 0
            costs[0] = i + 1
            for j in base.indices {
                let old = costs[j + 1], oldStart = starts[j + 1]
                let change = diagonal + (character == base[j] ? 0 : 1)
                if change <= min(old, costs[j]) + 1 {
                    costs[j + 1] = change
                    starts[j + 1] = origin
                } else if old <= costs[j] {
                    costs[j + 1] = old + 1
                } else {
                    costs[j + 1] = costs[j] + 1
                    starts[j + 1] = starts[j]
                }
                diagonal = old
                origin = oldStart
            }
        }
        guard let cost = costs.min(), cost * 3 <= target.count,
              let end = costs.lastIndex(of: cost), end > starts[end] else { return source }
        let start = starts[end]
        guard !costs.indices.contains(where: { costs[$0] == cost && starts[$0] != start }) else { return source }
        // Do not duplicate a shared prefix or drop the rest of a recording
        // if only the beginning of a phrase has been recognized locally.
        let completeMatch = end - start == target.count && cost * 4 <= target.count
        guard target.first == base[start] || (start == 0 && (live || completeMatch)),
              target.last == base[end - 1] || (end == base.count && (live || completeMatch)) else { return source }
        let body = clean.drop(while: { !$0.isLetter && !$0.isNumber })
        guard let last = body.lastIndex(where: { $0.isLetter || $0.isNumber }) else { return source }
        let lower = indices[start], upper = indices[end - 1] + 1
        return String(original[..<lower]) + String(body[...last]) + String(original[upper...])
    }
}

@MainActor
final class PhoneDayLive: ObservableObject {
    struct Line: Identifiable, Equatable {
        enum Source: String {
            case local = "本机"
            case corrected = "本机 + DeepSeek"
            case precision = "DeepSeek 整段"
            case fallback = "整段识别未完成 · 已用本机"
        }
        let id: UUID
        let start: Date
        var text: String
        var final: Bool
        var source: Source
    }
    @Published private(set) var state: WatchDayState?
    @Published private(set) var lines = [Line]()
    @Published private(set) var reachable = false
    @Published private(set) var lastPacket: Date?
    @Published private(set) var pendingControl: WatchDayRequest?
    var pending: WatchDayRequest.Action? { pendingControl?.action }
    // A published recording state can arrive minutes after the watch went
    // out of range. Only expose controls with a working interactive route.
    func controlsAvailable(at now: Date) -> Bool {
        guard state?.active == true else { return false }
        if pending != nil { return true }
        guard issue == nil else { return false }
        return reachable || (watching && state?.phase == .recording &&
                             now.timeIntervalSince(lastPacket ?? .distantPast) < 2.4)
    }
    var controlHint: String? {
        switch pending {
        case .pause: return "正在暂停，等待手表确认…"
        case .resume: return "正在继续，等待手表确认…"
        case .beginMark: return "正在开始单次记录…"
        case .saveMark: return "正在保存这一条…"
        case .stop: return "正在结束，等待手表确认…"
        default: return nil
        }
    }
    @Published private(set) var issue: String?
    @Published private(set) var unavailable = false
    @Published private(set) var watching = false
    private(set) var panelPreview = false
    @Published private(set) var cloud: CaptureModelConfig?
    private let log = Logger(subsystem: "com.neven.suishouinbox", category: "DayPreview")
    private var previewID = UUID()
    private var asr: Task<Void, Never>?
    private var window = PreviewWindow()
    typealias SpeechFactory = (@escaping @MainActor @Sendable (String) -> Void,
                               @escaping @MainActor @Sendable () -> Void) -> any DayLocalSpeech
    private let makeSpeech: SpeechFactory
    private var speech: (any DayLocalSpeech)?
    private var localText = ""
    private var correctedText = ""
    private var priorText = ""
    private var lastVoice: Date?
    private var heardAt: Date?
    private var openedAt = Date.distantPast
    @Published private(set) var localFailed = false
    @Published private(set) var cloudFailed = false
    @Published private(set) var correcting = false
    private struct Revision {
        let generation: UUID
        var text: String
    }
    private var revisions = [UUID: [Revision]]()
    private var recent = [UUID]()

    // The recognizer starts warming while the watch negotiates its lease.
    private func prepareSpeech() {
        guard speech == nil, !localFailed else { return }
        let token = generation
        speech = makeSpeech({ [weak self] text in
            guard let self, generation == token, watching, current != nil, !text.isEmpty else { return }
            localText = text
            log.notice("Local partial received")
            render()
        }, { [weak self] in
            guard let self, generation == token, watching else { return }
            localFailed = true
            log.error("Local preview unavailable")
            if cloud == nil || cloudFailed { fallBack() }
        })
    }

    func didPresentPreview() {
        log.notice("Preview text presented")
    }

    private func render() {
        guard let current else { return }
        let result = DaySpeechRevision.merge(localText, with: correctedText, live: true)
        guard !result.isEmpty else { return }
        display(current.clip, at: current.start, text: priorText + result, final: false,
                source: result == localText ? .local : .corrected)
    }

    private func remember(_ text: String, for clip: UUID) {
        if revisions[clip] == nil {
            if recent.count >= 32 { revisions[recent.removeFirst()] = nil }
            recent.append(clip)
        }
        if revisions[clip]?.last?.generation == generation { revisions[clip]?.removeLast() }
        revisions[clip, default: []].append(Revision(generation: generation, text: text))
        if (revisions[clip]?.count ?? 0) > 12 { revisions[clip]?.removeFirst() }
    }

    // Called before saving and when a retry arrives. Hold only the correction
    // until the diary queue accepts the clip. Never store or re-send its audio.
    func revised(_ clip: UUID, original: String) -> String {
        guard let edits = revisions[clip] else { return original }
        if original.isEmpty { return edits.map(\.text).joined(separator: "\n") }
        return edits.reduce(original) { DaySpeechRevision.merge($0, with: $1.text) }
    }

    func forget(_ id: UUID) {
        revisions[id] = nil
        recent.removeAll { $0 == id }
    }

    private func stopCloud() {
        log.error("Cloud correction unavailable")
        asr?.cancel()
        asr = nil
        correcting = false
        cloudFailed = true
        window = PreviewWindow()
        if localFailed { fallBack() }
    }


    private var failures = 0
    private let configuration: () -> CaptureModelConfig?
    private let transcribe: (CaptureModelConfig, Data) async throws -> String

    init(configuration: @escaping () -> CaptureModelConfig? = { CaptureModelPreferences.liveSpeechConfig() },
         makeSpeech: @escaping SpeechFactory = { PhoneLiveSpeech(format: WatchDayAudio.pcm, update: $0, onFailure: $1) },
         transcribe: @escaping (CaptureModelConfig, Data) async throws -> String = {
             try await CaptureModelService.transcribePreview($0, pcm16: $1)
         }) {
        self.makeSpeech = makeSpeech
        self.configuration = configuration
        self.transcribe = transcribe
    }

    func retryCloud() {
        guard watching, cloudFailed, cloud != nil else { return }
        cloudFailed = false
        refreshService(restart: true)
    }

    func refreshService(restart: Bool = false) {
        guard !panelPreview else { return }
        let next = configuration()
        guard restart || next != cloud else { return }
        releasePreview()
        resetSpeech()
        previewID = UUID()
        cloud = next
        cloudFailed = false
        unavailable = false
        renew()
    }

    var send: ((WatchDayRequest) -> Void)?
    private var commandTimeout: Task<Void, Never>?
    private var leaseEnd = Date.distantPast
    private var current: (clip: UUID, start: Date, offset: Int)?
    private var confirmed = [UUID: Date]()
    private var generation = UUID()

    func link(_ available: Bool) {
        guard available != reachable else { return }
        reachable = available
        if available {
            issue = nil
            if let pendingControl, pendingControl.expires > Date() { send?(pendingControl) }
            else if watching { renew() }
            else if let state, state.active { send?(.init(session: state.session, action: .status)) }
        }
    }

    func receive(_ next: WatchDayState) {
        guard next.updated > (state?.updated ?? .distantPast),
              state?.session != next.session || state?.active == true else { return }
        let changedSession = state?.session != next.session
        let changedPhase = state?.phase != next.phase || state?.limited != next.limited || state?.previewUnavailable != next.previewUnavailable
        if changedSession || changedPhase { resetSpeech(); previewID = UUID() }
        if changedSession {
            cloudFailed = false
            unavailable = false
            lines.removeAll { $0.start < next.start }
            confirmed = confirmed.filter { $0.value >= next.start }
        }
        let transitioned = changedSession || state?.phase != next.phase || state?.phaseID != next.phaseID
        state = next
        if transitioned {
            if let request = pendingControl {
                let ms = Int(Date().timeIntervalSince(request.sent) * 1000)
                log.notice("Control \(request.action.rawValue, privacy: .public) → \(next.phase.rawValue, privacy: .public) in \(ms, privacy: .public) ms")
                pendingControl = nil
                commandTimeout?.cancel()
            }
            issue = nil
        }
        if !next.active {
            leaseEnd = .distantPast
            if !watching { clearText() }
        } else if watching && (changedSession || changedPhase) {
            renew()
        }
    }

    // A disappearing panel must never cancel the full transcript that
    // just took its place. Only the latter may use the cloud approval.
    func setWatching(_ value: Bool, panel: Bool = false) {
        if !value && panel != panelPreview { return }
        if value && watching && panel != panelPreview {
            if panel { return }
            setWatching(false, panel: true)
        }
        guard watching != value else { return }
        panelPreview = value && panel
        watching = value
        if value {
            log.notice("Phone preview opened")
            cloud = panel ? nil : configuration()
            cloudFailed = false
            previewID = UUID()
            unavailable = false
            renew()
        } else {
            log.notice("Phone preview closed")
            releasePreview()
            resetSpeech()
            if state?.active != true { clearText() }
        }
    }

    private func clearText() {
        lines.removeAll()
        confirmed.removeAll()
    }

    var renewalSeconds: Int {
        // Fast, bounded retry for the initial connection. Once audio is
        // flowing, or the watch is out of range, use the normal heartbeat.
        watching && lastPacket == nil && Date().timeIntervalSince(openedAt) < 8 ? 2 : 8
    }

    func renew() {
        guard watching, let state, state.active else { return }
        guard !unavailable, !state.limited, state.previewUnavailable != true, state.phase == .recording else { releasePreview(); return }
        // The watch stops by itself if the phone is suspended before sending leave.
        let request = WatchDayRequest(session: state.session, action: .listen, previewID: previewID)
        if leaseEnd == .distantPast { openedAt = Date() }
        prepareSpeech()
        leaseEnd = request.expires
        send?(request)
    }

    private func releasePreview() {
        guard leaseEnd != .distantPast else { return }
        leaseEnd = .distantPast
        if let state, state.active { send?(.init(session: state.session, action: .leave)) }
    }

    func control(_ action: WatchDayRequest.Action) {
        guard let state, pending == nil, !action.subscription, action != .status,
              state.active else { return }
        let request = WatchDayRequest(session: state.session, action: action, markID: state.markID,
                                      phaseID: state.phaseID, commandID: UUID())
        guard request.accepts(state, after: .distantPast, now: .now) else { return }
        pendingControl = request
        issue = nil
        commandTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.commandFailed(request)
        }
        send?(request)
    }

    func commandFailed(_ request: WatchDayRequest) {
        guard let id = request.commandID, pendingControl?.commandID == id else { return }
        pendingControl = nil
        issue = "手表未确认，请在 Apple Watch 上核对并操作"
        log.notice("Control timed out: \(request.action.rawValue, privacy: .public)")
        commandTimeout?.cancel()
    }

    private func resetSpeech() {
        generation = UUID()
        asr?.cancel()
        asr = nil
        window = PreviewWindow()
        failures = 0
        correcting = false
        localFailed = false
        localText = ""
        correctedText = ""
        lastVoice = nil
        heardAt = nil
        priorText = ""
        speech?.cancel()
        speech = nil
        current = nil
        lastPacket = nil
    }

    private func fallBack() {
        log.error("Preview unavailable. Segment sync only")
        unavailable = true
        resetSpeech()
        releasePreview()
    }

    // One in-flight request, one coalesced update. Re-evaluate the unfinished
    // phrase with more context, replacing it instead of appending duplicates.
    private func updateASR() {
        guard asr == nil, !cloudFailed, let cloud, let current, watching,
              let audio = window.next() else { return }
        let token = generation
        correcting = true
        let operation = transcribe
        asr = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let started = Date()
                let text = try await operation(cloud, audio)
                guard let self, generation == token, watching, !Task.isCancelled else { return }
                guard configuration() == cloud else { refreshService(); return }
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                log.notice("ASR completed in \(ms, privacy: .public) ms")
                asr = nil
                correcting = false
                let result = window.apply(text)
                if !result.isEmpty, result != correctedText {
                    correctedText = result
                    remember(result, for: current.clip)
                    log.notice("DeepSeek revision received")
                    render()
                }
                updateASR()
            } catch {
                guard let self, generation == token, watching, !Task.isCancelled else { return }
                if let reason = error as? CaptureModelService.Failure {
                    log.error("ASR unavailable: \(String(describing: reason), privacy: .public)")
                }
                stopCloud()
            }
        }
    }

    func accept(_ packet: WatchDayPacket) -> Bool {
        guard watching, !unavailable, Date() < leaseEnd, let state,
              state.session == packet.session, state.phase == .recording, !state.limited,
              packet.start.timeIntervalSince(state.start) >= -1, packet.start.timeIntervalSinceNow < 5 else { return false }
        // Never upload audio from an earlier page visit or pre-consent lease.
        guard packet.previewID == previewID || (cloud == nil && packet.previewID == nil) else { return true }
        guard confirmed[packet.clip] == nil else { return true }
        if let current {
            if current.clip == packet.clip && current.offset >= packet.offset { return true }
            if current.clip != packet.clip && current.start >= packet.start { return true }
        }
        guard let audio = WatchDayAudio.decode(packet.bytes) else {
            failures += 1
            if failures >= 3 { fallBack() }
            return !unavailable
        }
        failures = 0
        if current?.clip != packet.clip {
            if current != nil { resetSpeech() }
            priorText = lines.first(where: { $0.id == packet.clip })?.text ?? ""
            log.notice("First preview packet for clip")
        }
        let now = Date()
        lastPacket = now
        current = (packet.clip, packet.start, packet.offset)
        let voiced = PreviewWindow.hasVoice(audio)
        if voiced {
            if now.timeIntervalSince(lastVoice ?? .distantPast) > 1.4 {
                heardAt = now
                log.notice("Speech onset in preview")
            }
            lastVoice = now
        }
        prepareSpeech()
        if !localFailed { speech?.append(audio) }
        if let cloud, !cloudFailed {
            guard configuration() == cloud else { refreshService(); return true }
            guard window.push(audio, voiced: voiced) else { stopCloud(); return !unavailable }
            updateASR()
        }
        return !unavailable
    }

    func complete(_ clip: WatchVoiceRecording, text: String, source: Line.Source = .local) {
        guard clip.isAmbient, clip.startedAt.timeIntervalSinceNow > -86400 else { return }
        if let state {
            guard clip.startedAt >= state.start,
                  state.active || (watching && clip.startedAt <= state.updated) else { return }
        }
        if current?.clip == clip.id { resetSpeech() }
        confirmed[clip.id] = clip.startedAt
        if confirmed.count > 1024, let id = confirmed.min(by: { $0.value < $1.value })?.key { confirmed[id] = nil }
        display(clip.id, at: clip.startedAt, text: text, final: true, source: source)
    }

    private func display(_ id: UUID, at start: Date, text: String, final: Bool, source: Line.Source) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = Line(id: id, start: start, text: clean, final: final, source: source)
        if !final, lines.last?.text != clean, let heardAt {
            log.notice("Preview changed after \(Int(Date().timeIntervalSince(heardAt) * 1000), privacy: .public) ms since voiced packet")
            self.heardAt = nil
        }
        if let index = lines.firstIndex(where: { $0.id == id }) {
            if clean.isEmpty { lines.remove(at: index) }
            else if lines[index] != line { lines[index] = line }
        } else if !clean.isEmpty {
            lines.insert(line, at: lines.firstIndex(where: { $0.start > start }) ?? lines.count)
            if lines.count > 960 { lines.removeFirst() }
        }
    }
}

// Coalesce 0.8 s packets before sending. Flush even a short utterance on silence.
// A slow network can retain one pending phrase. Never queue a backlog to replay.
private struct PreviewWindow {
    private var samples = Data()
    private var committed = ""
    private var partial = ""
    private var pending = false
    private var boundary = false
    private var inFlight = false

    private var sentBytes = 0

    static func hasVoice(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let input = buffer.floatChannelData?[0] else { return false }
        let count = Int(buffer.frameLength)
        // Drop quiet packets entirely and prefer a break between phrases.
        var loud = 0
        for i in 0..<count where abs(input[i]) > 0.004 { loud += 1 }
        return loud >= max(1, count / 200)
    }

    mutating func push(_ buffer: AVAudioPCMBuffer, voiced: Bool) -> Bool {
        guard let input = buffer.floatChannelData?[0] else { return false }
        let count = Int(buffer.frameLength)
        if !voiced {
            boundary = true
            if !pending && !inFlight { commit() }
            return true
        }
        guard samples.count + count * 2 <= 8 * 32000 else { return false }
        var pcm = [Int16](repeating: 0, count: count)
        for i in 0..<count { pcm[i] = Int16(max(-1, min(1, input[i])) * 32767).littleEndian }
        pcm.withUnsafeBytes { samples.append(contentsOf: $0) }
        pending = true
        return true
    }

    mutating func next() -> Data? {
        guard pending, !inFlight, boundary || samples.count - sentBytes >= 44800 else { return nil }
        sentBytes = samples.count
        pending = false
        inFlight = true
        return samples
    }

    private mutating func commit() {
        committed += partial
        partial = ""
        samples.removeAll()
        sentBytes = 0
        boundary = false
    }

    mutating func apply(_ text: String) -> String {
        inFlight = false
        if !text.isEmpty { partial = text }
        if !pending && (boundary || samples.count >= 4 * 32000) { commit() }
        return committed + partial
    }
}

extension PhoneDayLive {
    func waitingForWatch(at now: Date) -> Bool {
        guard let state, state.active else { return false }
        return now.timeIntervalSince(max(state.updated, lastPacket ?? .distantPast)) > 150
    }

    func status(at now: Date) -> String {
        guard let state, state.active else { return "记录已结束" }
        if state.phase == .paused { return "已暂停" }
        if state.phase == .marked { return "正在记一条" }
        guard watching else { return waitingForWatch(at: now) ? "等待手表同步" : "正在记录" }
        if state.limited || state.previewUnavailable == true || unavailable { return "分段同步中" }
        guard let lastPacket else {
            return now.timeIntervalSince(openedAt) < 5 ? "正在连接手表" : "等待手表同步"
        }
        guard now.timeIntervalSince(lastPacket) < 5 else { return "实时连接中断" }
        if now.timeIntervalSince(lastVoice ?? .distantPast) < 2.4 || correcting { return "正在识别" }
        return "正在收音"
    }

    func hint(at now: Date) -> String {
        guard let state, state.active else { return "转写仅供临时查看，日记保留有价值的摘录。" }
        if state.phase == .marked { return "对着手表说话，保存到笔记或任务" }
        if state.phase == .paused { return "继续后将恢复转写" }
        if state.limited { return "手表正在省电，按段更新" }
        if state.previewUnavailable == true { return "手表预览不可用，全天录音仍在继续" }
        if unavailable { return "实时识别暂不可用，录音按段同步" }
        guard let lastPacket, now.timeIntervalSince(lastPacket) < 5 else {
            return "等待手表传来声音，完整录音按段同步"
        }
        if cloudFailed { return "DeepSeek 暂不可用 · 本机转写中" }
        if localFailed { return "本机听写不可用 · 仅用 DeepSeek" }
        if cloud == nil { return panelPreview ? "本机实时预览" : "本机转写" }
        return correcting ? "本机转写 · DeepSeek 校正中" : "本机先出字 · DeepSeek 随后校正"
    }
}

#if os(iOS)
import SwiftUI
import UIKit


// Only this small control observes live packets. The enclosing workspace
// observes the session identity, not audio, clock ticks or transcript edits.
struct DayPanelLink {
    let live: PhoneDayLive
    let open: () -> Void
}
private struct DayPanelKey: EnvironmentKey {
    static let defaultValue: DayPanelLink? = nil
}
extension EnvironmentValues {
    var dayPanel: DayPanelLink? {
        get { self[DayPanelKey.self] }
        set { self[DayPanelKey.self] = newValue }
    }
}

struct DayCapsuleButton: View {
    let link: DayPanelLink
    var body: some View {
        Button(action: link.open) {
            DaySignal(live: link.live)
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("dayCapsule")
    }
}

private struct DaySignal: View {
    @ObservedObject var live: PhoneDayLive
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { tick in
            if let state = live.state {
                let stale = live.waitingForWatch(at: tick.date)
                let paused = state.phase == .paused
                let marked = state.phase == .marked
                let icon: NevenActionIcon = stale ? .warning : paused ? .pause : marked ? .microphone : .waveform
                let tint: Color = stale ? .secondary : paused ? .primary : .red
                let pulse = !stale && !paused && !reduce && phase == .active
                icon.image(21)
                    .foregroundStyle(tint)
                    .phaseAnimator(pulse ? [false, true] : [false]) { view, high in
                        view.scaleEffect(x: 1, y: high ? 1.07 : 0.89)
                            .opacity(high || !pulse ? 1 : 0.76)
                    } animation: { _ in .easeInOut(duration: 0.88) }
                    .frame(width: 32, height: 32)
                    .background(tint.opacity(0.10), in: Circle())
                    .accessibilityLabel(stale ? "等待手表同步" : paused ? "全天录音已暂停" : marked ? "正在记一条" : "全天录音中")
                    .accessibilityHint("打开手表录音面板")
            }
        }
    }
}

struct DayWorkspace: ViewModifier {
    let live: PhoneDayLive
    let save: (String, Bool) -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var active: UUID?
    @State private var panel: UUID?
    @State private var transcript = false
    @State private var destination: UUID?

    private var animation: Animation {
        reduce ? .easeOut(duration: 0.14) : .spring(duration: 0.36, bounce: 0.09)
    }
    private func open() {
        guard let active, active == live.state?.session, live.state?.active == true else { return }
        withAnimation(animation) { panel = active }
    }
    private func close() {
        live.setWatching(false, panel: true)
        withAnimation(reduce ? .easeOut(duration: 0.12) : .spring(duration: 0.26, bounce: 0)) { panel = nil }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.dayPanel, active == nil ? nil : DayPanelLink(live: live, open: open))
            .accessibilityHidden(panel != nil)
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if let panel, panel == active {
                        Color.black.opacity(0.17).ignoresSafeArea()
                            .onTapGesture { close() }.accessibilityHidden(true)
                            .transition(.opacity)
                        DayQuickPanel(live: live, session: panel, dismiss: close) {
                            close()
                            transcript = true
                        }
                        .accessibilityAction(.escape, close)
                        .frame(maxWidth: 440)
                        .padding(.horizontal, 12).padding(.top, 3)
                        .transition(reduce ? .opacity : .asymmetric(
                            insertion: .scale(scale: 0.22, anchor: UnitPoint(x: 0.16, y: 0.06)).combined(with: .opacity),
                            removal: .scale(scale: 0.34, anchor: UnitPoint(x: 0.16, y: 0.06)).combined(with: .opacity)))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(panel != nil)
            }
            .sheet(isPresented: $transcript) { DayTranscriptView(live: live, save: save) }
            .onReceive(live.$state.map { $0.flatMap { $0.active ? $0.session : nil } }.removeDuplicates()) { value in
                guard value != active else { return }
                if panel != nil { close() }
                // Published emits before live.state is assigned on a cold launch.
                // Route using the incoming identity, never a previous session.
                withAnimation(animation) {
                    active = value
                    if let value, destination == value { panel = value }
                }
                if value != nil { destination = nil }
            }
            .onOpenURL { url in
                #if BRACKET_PUBLIC_CN
                let scheme = PublicEdition.phoneScheme
                #else
                let scheme = "dotlist"
                #endif
                guard url.scheme == scheme, url.host == "day-recording",
                      let id = UUID(uuidString: url.lastPathComponent) else { return }
                if active == id, !transcript, !live.watching { open() }
                else if active == nil { destination = id }
            }
    }
}

private struct DayQuickPanel: View {
    @ObservedObject var live: PhoneDayLive
    let session: UUID
    let dismiss: () -> Void
    let read: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var confirmEnd = false
    @GestureState private var lift: CGFloat = 0

    private var valid: Bool { live.state?.session == session && live.state?.active == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                DaySignal(live: live).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Watch").font(.caption).foregroundStyle(.secondary)
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        Text(title(tick.date)).font(.headline).lineLimit(1).minimumScaleFactor(0.82)
                    }
                }
                Spacer(minLength: 0)
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    let state = live.state
                    let stale = live.waitingForWatch(at: tick.date)
                    let seconds = Int(min(360000, stale ? state?.elapsed ?? 0 : state?.duration(at: tick.date) ?? 0))
                    Text(String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
                        .monospacedDigit().font(.body.weight(.medium)).foregroundStyle(.secondary)
                }
                Button(action: dismiss) { NevenActionIcon.close.control(17).foregroundStyle(.secondary) }
                    .accessibilityLabel("收起录音面板").accessibilityIdentifier("dayPanelClose")
            }
            Button(action: read) {
                VStack(alignment: .leading, spacing: 9) {
                    if phase == .active, let last = live.lines.last {
                        Text(last.start, style: .time).font(.caption).monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(last.text).lineLimit(3).truncationMode(.head)
                            .multilineTextAlignment(.leading).privacySensitive()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 4) {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            Text(live.controlHint ?? live.hint(at: tick.date))
                                .foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 2)
                        Text("查看全文").fixedSize().foregroundStyle(PhonePalette.accent)
                        NevenActionIcon.forward.image(13).foregroundStyle(PhonePalette.accent)
                    }.font(.footnote)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("dayPanelRead")
            DayRecordingControls(live: live, session: session, prefix: "dayPanel") { confirmEnd = true }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.primary.opacity(0.07), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.13), radius: 22, y: 8)
        .offset(y: reduce ? 0 : lift * 0.5)
        .simultaneousGesture(DragGesture(minimumDistance: 12)
            .updating($lift) { value, state, _ in state = min(0, value.translation.height) }
            .onEnded { if $0.translation.height < -34 { dismiss() } })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dayPanel")
        .alert("结束手表上的全天录音？", isPresented: $confirmEnd) {
            Button("结束录音", role: .destructive) { if valid { live.control(.stop) } }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: phase, initial: true) { _, value in
            live.setWatching(value == .active && valid, panel: true)
        }
        .onDisappear { live.setWatching(false, panel: true) }
        .task(id: phase) {
            while phase == .active && valid && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(live.renewalSeconds)) } catch { return }
                if live.panelPreview { live.renew() }
            }
        }
    }

    private func title(_ now: Date) -> String {
        if live.waitingForWatch(at: now) { return "等待手表同步" }
        let label = live.status(at: now)
        if label == "正在收音" { return "全天录音中" }
        if label == "正在识别" { return "正在转写" }
        return label
    }

}

private struct DayRecordingControls: View {
    @ObservedObject var live: PhoneDayLive
    let session: UUID
    let prefix: String
    let confirm: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var valid: Bool { live.state?.session == session && live.state?.active == true }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            if live.controlsAvailable(at: tick.date) {
                controls
            } else {
                HStack(spacing: 7) {
                    NevenActionIcon.watch.image(17).accessibilityHidden(true)
                    Text(live.issue ?? "请在 Apple Watch 上操作录音")
                        .multilineTextAlignment(.center)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(live.issue == nil ? Color.secondary : .orange)
                .frame(maxWidth: .infinity, minHeight: 46)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(prefix + "WatchOnly")
            }
        }
    }

    private var controls: some View {
        let paused = live.state?.phase == .paused
        let marked = live.state?.phase == .marked
        return HStack(spacing: 8) {
            if !marked {
                action(paused ? "继续" : "暂停", paused ? .play : .pause, .blue, "Pause") {
                    live.control(paused ? .resume : .pause)
                }
            }
            if !paused && (!marked || live.state?.markID != nil) {
                action(marked ? "保存这一条" : "记一条", marked ? .done : .microphone, PhonePalette.accent, "Mark") {
                    live.control(marked ? .saveMark : .beginMark)
                }
            }
            if !marked { action("结束", .stop, .red, "Stop", perform: confirm) }
        }
        .disabled(!valid || live.pending != nil)
        .opacity(!valid || live.pending != nil ? 0.5 : 1)
        .animation(reduce ? nil : .spring(duration: 0.26, bounce: 0), value: live.state?.phase)
    }

    private func action(_ title: String, _ icon: NevenActionIcon, _ tint: Color, _ id: String,
                        perform: @escaping () -> Void) -> some View {
        let primary = id == "Mark"
        let busy = (id == "Mark" && [.beginMark, .saveMark].contains(live.pending)) ||
            (id == "Pause" && [.pause, .resume].contains(live.pending)) ||
            (id == "Stop" && live.pending == .stop)
        return Button { if valid && live.controlsAvailable(at: .now) { perform() } } label: {
            HStack(spacing: 4) {
                if busy { ProgressView().controlSize(.small) }
                else { icon.image(17) }
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(primary ? Color.white : tint)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(tint.opacity(primary ? 1 : 0.11), in: Capsule())
            .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier(prefix + id)
    }
}

private struct DayRecordingLabel: View {
    @ObservedObject var live: PhoneDayLive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let status = live.status(at: context.date)
            let running = status == "正在记录" || status == "正在收音" || status == "正在识别"
            HStack(spacing: 9) {
                (live.state?.phase == .paused ? NevenActionIcon.pause : .waveform).image(20)
                    .opacity(running && !reduceMotion && Int(context.date.timeIntervalSinceReferenceDate).isMultiple(of: 2) ? 0.6 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: context.date)
                    .foregroundStyle(running ? PhonePalette.accent : PhonePalette.icon)
                    .accessibilityHidden(true)
                Text(status).font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                if let state = live.state {
                    let seconds = Int(min(999 * 3600, status == "等待手表同步" ? state.elapsed : state.duration(at: context.date)))
                    Text(String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct DayRecordingCard: View {
    @ObservedObject var live: PhoneDayLive
    let open: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let state = live.state, state.active, state.updated.timeIntervalSinceNow > -86400 {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 9) {
                    DayRecordingLabel(live: live)
                    if let last = live.lines.last, phase == .active {
                        Text(last.text).font(.body).lineLimit(2, reservesSpace: true)
                            .truncationMode(.head).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentTransition(.opacity)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: last.id)
                            .privacySensitive()
                    }
                    HStack(spacing: 5) {
                        NevenActionIcon.watch.image(16).accessibilityHidden(true)
                        Text("Apple Watch")
                        if let last = live.lines.last {
                            Text("·")
                            Text(last.start, style: .time)
                        }
                        Spacer()
                        Text("查看转写").foregroundStyle(PhonePalette.accent)
                        NevenActionIcon.forward.image(14).accessibilityHidden(true)
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 13)
                .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 17))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("diaryLiveCard")
            .padding(.bottom, 10)
        }
    }
}

// Both entrances edit the same device-local grant. Selecting a provider in
// AI settings alone must never grant access to ambient audio.
struct DaySpeechMenu: View {
    var inSettings = false
    var liveSession: PhoneDayLive? = nil
    @AppStorage(CaptureModelPreferences.liveSpeechApprovalKey) private var preview = ""
    @AppStorage(CaptureModelPreferences.daySpeechApprovalKey) private var grant = Data()
    @State private var proposal: Proposal?

    private struct Proposal: Identifiable {
        let config: CaptureModelConfig
        let high: Bool
        let id = UUID()
    }

    var body: some View {
        if let config = CaptureModelPreferences.workspaceConfig, config.provider == .deepSeek {
            let high = !grant.isEmpty && CaptureModelPreferences.daySpeechConfig() != nil
            let live = !preview.isEmpty && CaptureModelPreferences.liveSpeechConfig() != nil
            let title = high ? "高精度" : live ? "实时校正" : "本机"
            Menu {
                Button {
                    grant = Data()
                    preview = ""
                    liveSession?.refreshService()
                } label: { (!high && !live ? NevenActionIcon.check : .phone).label("标准 · 本机转写") }
                Button {
                    if !live || high { proposal = Proposal(config: config, high: false) }
                } label: {
                    if live && !high { NevenActionIcon.check.label("标准 · DeepSeek 实时校正") }
                    else { config.provider.menuLabel("标准 · DeepSeek 实时校正") }
                }
                Button {
                    if !high { proposal = Proposal(config: config, high: true) }
                } label: {
                    if high { NevenActionIcon.check.label("高精度 · DeepSeek 整段转写") }
                    else { config.provider.menuLabel("高精度 · DeepSeek 整段转写") }
                }
                if let liveSession, liveSession.cloudFailed {
                    Divider()
                    Button("重试实时校正") { liveSession.retryCloud() }
                }
            } label: {
                HStack(spacing: 4) {
                    if inSettings {
                        Text("全天记录").foregroundStyle(.primary)
                        Spacer()
                    }
                    if inSettings && (live || high) {
                        config.provider.icon(18).frame(width: 18, height: 18).accessibilityHidden(true)
                    }
                    Text(title)
                    NevenActionIcon.down.image(14)
                }.font(inSettings ? .body : .subheadline)
            }
            .accessibilityIdentifier("dayLiveService")
            .alert(item: $proposal) { request in
                Alert(title: Text(request.high ? "开启高精度转写？" : "开启 DeepSeek 实时校正？"),
                      message: Text(request.high
                          ? "从下一个新分段起，iPhone 会将手表全天录音的完整分段发送给 DeepSeek，退出页面后也会继续。查看全文时另发实时短片段。可能包含他人语音，请先征得同意。按上传时长计费，可随时切回标准模式。"
                          : "仅在转写全文页打开时，iPhone 会把新收到的手表语音短片段发给 DeepSeek 校正。可能包含他人语音，请先征得同意。片段可能重叠，按上传时长计费。退出后只用本机转写。"),
                      primaryButton: .default(Text("同意并开启")) {
                          guard request.config == CaptureModelPreferences.workspaceConfig,
                                let id = request.config.approvalID else { return }
                          if request.high {
                              CaptureModelPreferences.enableDaySpeech(for: request.config)
                              preview = ""
                          } else {
                              grant = Data()
                              preview = id.uuidString
                          }
                          liveSession?.refreshService()
                      }, secondaryButton: .cancel(Text("取消")))
            }
        } else if inSettings {
            LabeledContent("全天记录", value: "本机").accessibilityIdentifier("dayLiveService")
        } else {
            Text("本机").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct DayTranscriptView: View {
    @ObservedObject var live: PhoneDayLive
    let save: (String, Bool) -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var following = true
    @State private var confirmEnd = false
    @AppStorage(CaptureModelPreferences.approvalIDKey) private var approval = ""
    @State private var endingSession: UUID?
    @State private var feedback: String?
    @State private var feedbackID = UUID()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                DayRecordingLabel(live: live).padding(.horizontal, 22).padding(.vertical, 12)
                Divider()
                if phase == .active {
                    transcript
                } else {
                    Color.clear
                }
                Divider()
                footer
            }
            .navigationTitle("全天记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    DaySpeechMenu(liveSession: live)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { live.setWatching(false); dismiss() }.accessibilityIdentifier("dayLiveDone")
                }
            }
            .alert("结束手表上的全天录音？", isPresented: $confirmEnd) {
                Button("结束录音", role: .destructive) {
                    if endingSession == live.state?.session { live.control(.stop) }
                }
                Button("取消", role: .cancel) {}
            }
        }
        .tint(PhonePalette.accent)
        .onChange(of: phase, initial: true) { _, current in live.setWatching(current == .active) }
        .onChange(of: approval) { _, _ in live.refreshService() }
        .onDisappear { live.setWatching(false) }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(live.renewalSeconds)) } catch { return }
                live.renew()
            }
        }
        .task(id: feedbackID) {
            guard feedback != nil else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            feedback = nil
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(live.lines) { line in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 7) {
                                Text(line.start, style: .time).monospacedDigit()
                                if line.final {
                                    Text(line.source.rawValue)
                                        .foregroundStyle(line.source == .fallback ? Color.orange : .secondary)
                                } else {
                                    NevenActionIcon.waveform.image(15).foregroundStyle(PhonePalette.accent)
                                        .accessibilityLabel("正在转写")
                                }
                            }.font(.footnote).foregroundStyle(.secondary)
                            TranscriptParagraph(text: line.text, draft: !line.final, selecting: { following = false }) { text, task in
                                feedback = save(text, task) ? (task ? "已存入任务" : "已存入笔记") : "保存失败，请重试"
                                feedbackID = UUID()
                            }.privacySensitive()
                        }
                    }
                    Color.clear.frame(height: 1).id("tail")
                }
                .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 16)
            }
            .defaultScrollAnchor(.bottom)
            .accessibilityIdentifier("dayLiveTranscript")
            .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { value in
                if value.translation.height > 8 { following = false }
            })
            .onAppear { proxy.scrollTo("tail", anchor: .bottom) }
            .onChange(of: live.lines.last) { _, line in
                if let line, !line.final { live.didPresentPreview() }
                if following { proxy.scrollTo("tail", anchor: .bottom) }
            }
            .onChange(of: phase) { _, newPhase in
                if newPhase == .active && following { proxy.scrollTo("tail", anchor: .bottom) }
            }
            .modifier(DayTranscriptAnchor(following: $following, proxy: proxy))
            .overlay {
                if live.lines.isEmpty {
                    ContentUnavailableView {
                        NevenActionIcon.waveform.label("等待转写", size: 42)
                    } description: {
                        Text("说话后，文字会自动出现在这里。")
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if !following && !live.lines.isEmpty {
                    Button {
                        following = true
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("tail", anchor: .bottom) }
                    } label: {
                        Label { Text("回到最新") } icon: { NevenActionIcon.send.image(17).rotationEffect(.degrees(180)) }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14).frame(minHeight: 44).background(.regularMaterial, in: Capsule())
                    }
                    .accessibilityIdentifier("dayLiveFollow").padding(.bottom, 8)
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                Text(footerText(tick.date)).font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let state = live.state, state.active {
                DayRecordingControls(live: live, session: state.session, prefix: "dayLive") {
                    endingSession = state.session
                    confirmEnd = true
                }
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 12)
    }

    private func footerText(_ now: Date) -> String {
        live.controlHint ?? feedback ?? live.hint(at: now)
    }
}

// UIKit lays out a revised paragraph after the text callback. Follow the
// resulting height, including delayed inserts above the last paragraph.
private struct DayTranscriptAnchor: ViewModifier {
    @Binding var following: Bool
    let proxy: ScrollViewProxy
    @State private var scrolling = false

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollPhaseChange { _, next, context in
                    scrolling = next != .idle
                    if next == .idle {
                        let g = context.geometry
                        if g.contentSize.height - g.visibleRect.maxY < 16 { following = true }
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                    if following && !scrolling { proxy.scrollTo("tail", anchor: .bottom) }
                }
        } else {
            content
        }
    }
}

// Use the system selection handles and Copy action. A highlighted phrase
// stays stable even if the recognizer revises that paragraph underneath it.
private struct TranscriptParagraph: UIViewRepresentable {
    let text: String
    let draft: Bool
    let selecting: () -> Void
    let save: (String, Bool) -> Void

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: TranscriptParagraph
        init(_ parent: TranscriptParagraph) { self.parent = parent }
        func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.selectedRange.length > 0 { parent.selecting() }
            else if textView.text != parent.text { textView.text = parent.text }
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let selection = Range(range, in: textView.text), !selection.isEmpty else { return nil }
            let excerpt = String(textView.text[selection]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !excerpt.isEmpty else { return nil }
            let actions = [false, true].map { task in
                UIAction(title: task ? "存为任务" : "存为笔记",
                         image: (task ? NevenModule.task : .note).menuImage()) { [weak self] _ in
                    self?.parent.save(excerpt, task)
                }
            }
            return UIMenu(children: actions + suggestedActions)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        view.textColor = draft ? .secondaryLabel : .label
        if view.selectedRange.length == 0 && view.text != text { view.text = text }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiView.sizeThatFits(.init(width: width, height: .greatestFiniteMagnitude))
    }
}
#endif

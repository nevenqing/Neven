import AVFoundation
import OSLog
import Combine
import Foundation

// No transcript storage, app-group copy or cloud queue. The only writer of
// diary entries remains PhoneWatchVoiceInbox.saveDay, using the original file.
@MainActor
final class PhoneDayLive: ObservableObject {
    struct Line: Identifiable, Equatable {
        let id: UUID
        let start: Date
        var text: String
        var final: Bool
    }
    @Published private(set) var state: WatchDayState?
    @Published private(set) var lines = [Line]()
    @Published private(set) var reachable = false
    @Published private(set) var lastPacket: Date?
    @Published private(set) var pending: WatchDayRequest.Action?
    @Published private(set) var issue: String?
    @Published private(set) var unavailable = false
    @Published private(set) var watching = false
    @Published private(set) var cloud: CaptureModelConfig?
    private let log = Logger(subsystem: "com.neven.suishouinbox", category: "DayPreview")
    private var previewID = UUID()
    private var asr: Task<Void, Never>?
    private var window = PreviewWindow()
    private var transcribedAt: Date?
    private var failures = 0
    private let configuration: () -> CaptureModelConfig?
    private let transcribe: (CaptureModelConfig, Data) async throws -> String

    init(configuration: @escaping () -> CaptureModelConfig? = { CaptureModelPreferences.liveSpeechConfig() },
         transcribe: @escaping (CaptureModelConfig, Data) async throws -> String = {
             try await CaptureModelService.transcribePreview($0, pcm16: $1)
         }) {
        self.configuration = configuration
        self.transcribe = transcribe
    }

    func refreshService() {
        let next = configuration()
        guard next != cloud else { return }
        releasePreview()
        resetSpeech()
        previewID = UUID()
        cloud = next
        unavailable = false
        renew()
    }

    var send: ((WatchDayRequest) -> Void)?
    private var commandTimeout: Task<Void, Never>?
    private var requestedAt = Date.distantPast
    private var leaseEnd = Date.distantPast
    private var speech: PhoneLiveSpeech?
    private var current: (clip: UUID, start: Date, offset: Int)?
    private var confirmed = [UUID: Date]()
    private var generation = UUID()

    func link(_ available: Bool) {
        guard available != reachable else { return }
        reachable = available
        if available {
            if watching { renew() }
            else if let state, state.active { send?(.init(session: state.session, action: .status)) }
        } else {
            // Watch-to-phone audio can still arrive while iOS cannot initiate controls.
            if pending != nil { commandFailed() }
        }
    }

    func receive(_ next: WatchDayState) {
        guard next.updated > (state?.updated ?? .distantPast),
              state?.session != next.session || state?.active == true else { return }
        let changedSession = state?.session != next.session
        let changedPhase = state?.phase != next.phase || state?.limited != next.limited || state?.previewUnavailable != next.previewUnavailable
        if changedSession || changedPhase { resetSpeech(); previewID = UUID() }
        if changedSession {
            unavailable = false
            lines.removeAll { $0.start < next.start }
            confirmed = confirmed.filter { $0.value >= next.start }
        }
        state = next
        if let pending, changedSession || next.phase == .ended ||
            (pending == .pause && next.phase == .paused) || (pending == .resume && next.phase == .recording) {
            self.pending = nil
            commandTimeout?.cancel()
        }
        if changedPhase || changedSession { issue = nil }
        if !next.active {
            leaseEnd = .distantPast
            if !watching { clearText() }
        } else if watching && (changedSession || changedPhase) {
            renew()
        }
    }

    func setWatching(_ value: Bool) {
        guard watching != value else { return }
        watching = value
        if value {
            log.notice("Phone preview opened")
            cloud = configuration()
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

    func renew() {
        guard watching, let state, state.active else { return }
        guard !unavailable, !state.limited, state.previewUnavailable != true, state.phase == .recording else { releasePreview(); return }
        // The watch stops by itself if the phone is suspended before sending leave.
        let request = WatchDayRequest(session: state.session, action: .listen, previewID: previewID)
        leaseEnd = request.expires
        send?(request)
    }

    private func releasePreview() {
        guard leaseEnd != .distantPast else { return }
        leaseEnd = .distantPast
        if let state, state.active { send?(.init(session: state.session, action: .leave)) }
    }

    func control(_ action: WatchDayRequest.Action) {
        guard let state, reachable, pending == nil, !action.subscription,
              state.phase != .marked, state.active else { return }
        let request = WatchDayRequest(session: state.session, action: action)
        guard request.accepts(state, after: .distantPast, now: .now) else { return }
        pending = action
        requestedAt = request.sent
        issue = nil
        commandTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.commandFailed()
        }
        send?(request)
    }

    func commandFailed(_ request: WatchDayRequest? = nil) {
        guard pending != nil, request == nil || request?.sent == requestedAt else { return }
        pending = nil
        issue = "手表未确认，请在手表上查看"
        commandTimeout?.cancel()
    }

    private func resetSpeech() {
        generation = UUID()
        asr?.cancel()
        asr = nil
        window = PreviewWindow()
        failures = 0
        transcribedAt = nil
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
        guard asr == nil, let cloud, let current, watching,
              let audio = window.next() else { return }
        let token = generation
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
                transcribedAt = Date()
                let result = window.apply(text)
                if !result.isEmpty { display(current.clip, at: current.start, text: result, final: false) }
                updateASR()
            } catch {
                guard let self, generation == token, watching, !Task.isCancelled else { return }
                fallBack()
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
            resetSpeech()
            log.notice("First preview packet for clip")
        }
        lastPacket = Date()
        current = (packet.clip, packet.start, packet.offset)
        if cloud != nil {
            guard configuration() == cloud else { refreshService(); return true }
            guard window.push(audio) else { fallBack(); return false }
            updateASR()
            return true
        }
        if speech == nil {
            let token = generation
            speech = PhoneLiveSpeech(format: WatchDayAudio.pcm, update: { [weak self] text in
                guard let self, generation == token, watching, confirmed[packet.clip] == nil else { return }
                display(packet.clip, at: packet.start, text: text, final: false)
            }, onFailure: { [weak self] in
                guard let self, generation == token, watching else { return }
                fallBack()
            })
        }
        speech?.append(audio)
        return true
    }

    func complete(_ clip: WatchVoiceRecording, text: String) {
        guard clip.isAmbient, clip.startedAt.timeIntervalSinceNow > -86400 else { return }
        if let state {
            guard clip.startedAt >= state.start,
                  state.active || (watching && clip.startedAt <= state.updated) else { return }
        }
        if current?.clip == clip.id { resetSpeech() }
        confirmed[clip.id] = clip.startedAt
        if confirmed.count > 1024, let id = confirmed.min(by: { $0.value < $1.value })?.key { confirmed[id] = nil }
        display(clip.id, at: clip.startedAt, text: text, final: true)
    }

    private func display(_ id: UUID, at start: Date, text: String, final: Bool) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = Line(id: id, start: start, text: clean, final: final)
        if let index = lines.firstIndex(where: { $0.id == id }) {
            if clean.isEmpty { lines.remove(at: index) }
            else if lines[index] != line { lines[index] = line }
        } else if !clean.isEmpty {
            lines.insert(line, at: lines.firstIndex(where: { $0.start > start }) ?? lines.count)
            if lines.count > 960 { lines.removeFirst() }
        }
    }
}

// At most three adjacent preview packets (4.2 s) under normal conditions.
// A slow network can retain one pending phrase. Never queue a backlog to replay.
private struct PreviewWindow {
    private var samples = Data()
    private var committed = ""
    private var partial = ""
    private var pending = false
    private var boundary = false
    private var inFlight = false

    mutating func push(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let input = buffer.floatChannelData?[0] else { return false }
        let count = Int(buffer.frameLength)
        // Drop quiet packets entirely and prefer a break between phrases.
        var loud = 0
        for i in 0..<count where abs(input[i]) > 0.004 { loud += 1 }
        if loud < count / 200 {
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
        guard pending, !inFlight else { return nil }
        pending = false
        inFlight = true
        return samples
    }

    private mutating func commit() {
        committed += partial
        partial = ""
        samples.removeAll()
        boundary = false
    }

    mutating func apply(_ text: String) -> String {
        inFlight = false
        if !text.isEmpty { partial = text }
        if !pending && (boundary || samples.count >= 4 * 32000) { commit() }
        return committed + partial
    }
}

#if os(iOS)
import SwiftUI
import UIKit

private extension PhoneDayLive {
    func status(at now: Date) -> String {
        guard let state, state.active else { return "记录已结束" }
        if state.phase == .paused { return "已暂停" }
        if state.phase == .marked { return "正在记一条" }
        let contact = max(lastPacket ?? .distantPast, state.updated)
        if now.timeIntervalSince(contact) > 125 { return "等待手表同步" }
        guard watching else { return "正在记录" }
        guard !state.limited, state.previewUnavailable != true, !unavailable,
              let lastPacket, now.timeIntervalSince(lastPacket) < 5 else { return "分段同步中" }
        if cloud != nil && transcribedAt == nil { return asr == nil ? "等待说话" : "正在识别" }
        return "实时转写中"
    }

    func hint(at now: Date) -> String {
        guard let state, state.active else { return "转写仅供临时查看，日记保留有价值的摘录。" }
        if state.phase == .marked { return "这条将单独保存为笔记或任务" }
        if state.phase == .paused { return "继续后将恢复转写" }
        if status(at: now) == "等待手表同步" { return "连接恢复后会自动补传" }
        if state.limited { return "手表正在省电，按段更新" }
        if state.previewUnavailable == true { return "手表预览不可用，全天录音仍在继续" }
        if unavailable { return cloud == nil ? "本机听写暂不可用，按段更新" : "DeepSeek 暂不可用，已停止上传，按段更新" }
        if let lastPacket, now.timeIntervalSince(lastPacket) < 5 {
            return cloud == nil ? "正在本机转写" : "DeepSeek · 仅在此页发送语音片段"
        }
        return "等待实时连接，录音仍按段同步"
    }
}

private struct DayRecordingLabel: View {
    @ObservedObject var live: PhoneDayLive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let status = live.status(at: context.date)
            let running = status == "正在记录" || status == "实时转写中"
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

struct DayTranscriptView: View {
    @ObservedObject var live: PhoneDayLive
    let save: (String, Bool) -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var following = true
    @State private var confirmEnd = false
    @State private var confirmCloud = false
    @AppStorage(CaptureModelPreferences.liveSpeechApprovalKey) private var liveApproval = ""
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
                    if CaptureModelPreferences.workspaceConfig?.provider == .deepSeek {
                        Menu {
                            Button {
                                liveApproval = ""
                                live.refreshService()
                            } label: { (live.cloud == nil ? NevenActionIcon.check : .phone).label("本机转写") }
                            Button {
                                if live.cloud == nil { confirmCloud = true }
                            } label: { (live.cloud != nil ? NevenActionIcon.check : .cloud).label("DeepSeek 实时转写") }
                        } label: {
                            HStack(spacing: 4) {
                                Text(live.cloud == nil ? "本机" : "DeepSeek")
                                NevenActionIcon.down.image(14)
                            }.font(.subheadline)
                        }
                        .accessibilityIdentifier("dayLiveService")
                        .alert("使用 DeepSeek 实时转写？", isPresented: $confirmCloud) {
                            Button("开启") {
                                guard let value = CaptureModelPreferences.workspaceConfig, value.provider == .deepSeek,
                                      let id = value.approvalID else { return }
                                liveApproval = id.uuidString
                                live.refreshService()
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("仅在此页处于前台时发送新收到的手表环境声音，可能包含他人说话。短片段会部分重叠，按上传时长计费。退出即停，设置保留至手动关闭或切换服务。")
                        }
                    }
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
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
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
                                if !line.final { Text("初稿").foregroundStyle(PhonePalette.accent) }
                            }.font(.footnote).foregroundStyle(.secondary)
                            TranscriptParagraph(text: line.text, selecting: { following = false }) { text, task in
                                feedback = save(text, task) ? (task ? "已存入任务" : "已存入笔记") : "保存失败，请重试"
                                feedbackID = UUID()
                            }.privacySensitive()
                        }
                    }
                    Color.clear.frame(height: 1).id("tail")
                }
                .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 16)
            }
            .accessibilityIdentifier("dayLiveTranscript")
            .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { value in
                if abs(value.translation.height) > 8 { following = false }
            })
            .onAppear { proxy.scrollTo("tail", anchor: .bottom) }
            .onChange(of: live.lines.last) { _, _ in
                if following { proxy.scrollTo("tail", anchor: .bottom) }
            }
            .overlay {
                if live.lines.isEmpty {
                    ContentUnavailableView {
                        NevenActionIcon.waveform.label("等待转写", size: 42)
                    } description: {
                        Text("说话后会在这里显示文字。\n实时文字为初稿，整段到达后以本机转写为准。")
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
            TimelineView(.periodic(from: .now, by: 2)) { tick in
                Text(footerText(tick.date)).font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let state = live.state, state.active && state.phase != .marked {
                HStack(spacing: 16) {
                    let paused = state.phase == .paused
                    Button { live.control(paused ? .resume : .pause) } label: {
                        (paused ? NevenActionIcon.play : .pause).label(paused ? "继续" : "暂停")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }.accessibilityIdentifier("dayLivePause")
                    Button(role: .destructive) { endingSession = state.session; confirmEnd = true } label: {
                        NevenActionIcon.stop.label("结束").frame(maxWidth: .infinity, minHeight: 34)
                    }.accessibilityIdentifier("dayLiveStop")
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .disabled(!live.reachable || live.pending != nil)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 12)
    }

    private func footerText(_ now: Date) -> String {
        if let feedback { return feedback }
        if let issue = live.issue { return issue }
        if live.pending != nil { return "等待手表确认…" }
        let hint = live.hint(at: now)
        if live.state?.active == true && live.state?.phase != .marked && !live.reachable {
            return hint + " · 请在手表上控制录音"
        }
        return hint
    }
}

// Use the system selection handles and Copy action. A highlighted phrase
// stays stable even if the recognizer revises that paragraph underneath it.
private struct TranscriptParagraph: UIViewRepresentable {
    let text: String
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
        if view.selectedRange.length == 0 && view.text != text { view.text = text }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiView.sizeThatFits(.init(width: width, height: .greatestFiniteMagnitude))
    }
}
#endif

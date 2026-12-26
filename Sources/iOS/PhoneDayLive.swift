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
    private(set) var watching = false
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
            resetSpeech()
            if pending != nil { commandFailed() }
        }
    }

    func receive(_ next: WatchDayState) {
        guard next.updated > (state?.updated ?? .distantPast),
              state?.session != next.session || state?.active == true else { return }
        let changedSession = state?.session != next.session
        let changedPhase = state?.phase != next.phase || state?.limited != next.limited
        if changedSession || changedPhase { resetSpeech() }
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
            unavailable = false
            renew()
        } else {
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
        guard !unavailable, !state.limited, state.phase == .recording else { releasePreview(); return }
        // The watch stops by itself if the phone is suspended before sending leave.
        let request = WatchDayRequest(session: state.session, action: .listen)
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
        speech?.cancel()
        speech = nil
        current = nil
        lastPacket = nil
    }

    func accept(_ packet: WatchDayPacket) -> Bool {
        guard watching, !unavailable, Date() < leaseEnd, let state,
              state.session == packet.session, state.phase == .recording, !state.limited,
              packet.start.timeIntervalSince(state.start) >= -1, packet.start.timeIntervalSinceNow < 5 else { return false }
        guard confirmed[packet.clip] == nil else { return true }
        if let current {
            if current.clip == packet.clip && current.offset >= packet.offset { return true }
            if current.clip != packet.clip && current.start >= packet.start { return true }
        }
        guard let audio = WatchDayAudio.decode(packet.bytes) else { return true }
        if current?.clip != packet.clip {
            resetSpeech()
            let token = generation
            speech = PhoneLiveSpeech(format: WatchDayAudio.pcm, update: { [weak self] text in
                guard let self, generation == token, watching, confirmed[packet.clip] == nil else { return }
                display(packet.clip, at: packet.start, text: text, final: false)
            }, onFailure: { [weak self] in
                guard let self, generation == token, watching else { return }
                unavailable = true
                resetSpeech()
                renew()
            })
        }
        lastPacket = Date()
        current = (packet.clip, packet.start, packet.offset)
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

#if os(iOS)
import SwiftUI
import UIKit

private extension PhoneDayLive {
    func status(at now: Date) -> String {
        guard let state, state.active else { return "记录已结束" }
        if state.phase == .paused { return "已暂停" }
        if state.phase == .marked { return "正在记一条" }
        let contact = max(lastPacket ?? .distantPast, state.updated)
        if now.timeIntervalSince(contact) > 125 || (!reachable && now.timeIntervalSince(contact) > 20) {
            return "等待手表同步"
        }
        return "正在记录"
    }

    func hint(at now: Date) -> String {
        guard let state, state.active else { return "转写仅供临时查看，日记保留有价值的摘录。" }
        if state.phase == .marked { return "这条将单独保存为笔记或任务" }
        if state.phase == .paused { return "继续后将恢复转写" }
        if status(at: now) == "等待手表同步" { return "连接恢复后会自动补传" }
        if state.limited { return "手表正在省电，按段更新" }
        if unavailable { return "实时听写暂不可用，按段更新" }
        if let lastPacket, now.timeIntervalSince(lastPacket) < 8 { return "正在本机转写" }
        return "等待手表传来下一段声音"
    }
}

private struct DayRecordingLabel: View {
    @ObservedObject var live: PhoneDayLive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let status = live.status(at: context.date)
            let running = status == "正在记录"
            HStack(spacing: 9) {
                Image(systemName: live.state?.phase == .paused ? "pause.circle" : "waveform")
                    .font(.body.weight(.semibold))
                    .symbolEffect(.pulse, options: .repeating, isActive: running && !reduceMotion)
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
                        Image(systemName: "applewatch")
                        Text("Apple Watch")
                        if let last = live.lines.last {
                            Text("·")
                            Text(last.start, style: .time)
                        }
                        Spacer()
                        Text("查看转写").foregroundStyle(PhonePalette.accent)
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("dayLiveDone")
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
                    ContentUnavailableView("等待转写", systemImage: "waveform",
                        description: Text("说话后会在这里显示文字。\n转写只在本机临时显示，日记保留摘录。"))
                }
            }
            .overlay(alignment: .bottom) {
                if !following && !live.lines.isEmpty {
                    Button {
                        following = true
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("tail", anchor: .bottom) }
                    } label: {
                        Label("回到最新", systemImage: "arrow.down").font(.subheadline.weight(.medium))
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
                        Label(paused ? "继续" : "暂停", systemImage: paused ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }.accessibilityIdentifier("dayLivePause")
                    Button(role: .destructive) { endingSession = state.session; confirmEnd = true } label: {
                        Label("结束", systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 34)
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
                         image: UIImage(systemName: task ? "checkmark.circle" : "note.text")) { [weak self] _ in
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

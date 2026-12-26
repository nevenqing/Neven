import Combine
import ActivityKit
import OSLog
import SwiftUI

/// No in-window presentation. These commands remain available from the
/// list title menu even if the user dismisses or disables Live Activities.
@MainActor
struct PhoneIslandNotice {
    struct Action {
        let label: String
        let identifier: String
        let perform: @MainActor () -> Void
    }

    let id: String
    let title: String
    let symbol: String
    var actions: [Action] = []

    static func undo(_ event: String, _ title: String, symbol: String = "checkmark.circle.fill",
                     perform: @escaping @MainActor () -> Void) -> Self {
        .init(id: event, title: title, symbol: symbol,
              actions: [.init(label: "撤销", identifier: "phoneUndoFeedback", perform: perform)])
    }

    static func saved(_ feedback: PhoneSaveFeedback, view: (@MainActor () -> Void)? = nil,
                      another: (@MainActor () -> Void)? = nil) -> Self {
        var commands: [Action] = []
        if feedback.offersAnother, let another { commands.append(.init(label: "继续添加", identifier: "phoneAddAnother", perform: another)) }
        if feedback.offersView, let view { commands.append(.init(label: "查看", identifier: "phoneViewSavedRecord", perform: view)) }
        return .init(id: feedback.id.uuidString, title: feedback.message, symbol: "checkmark.circle.fill", actions: commands)
    }

    @ViewBuilder var menu: some View {
        ForEach(actions, id: \.identifier) { action in
            Button(action.label, action: action.perform).accessibilityIdentifier(action.identifier)
        }
    }

    var delivery: some View {
        Color.clear.frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
            .task(id: id) {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                await PhoneTransientIsland.shared.present(self, seconds: actions.isEmpty ? 2 : 8)
            }
    }
}

/// One temporary activity per foreground interaction. A different attributes
/// type prevents dismissal or replacement of the ongoing daily task activity.
@MainActor
private final class PhoneTransientIsland {
    static let shared = PhoneTransientIsland()
    private typealias Live = Activity<IslandNoticeAttributes>
    private var active: Live?
    private var token: String?
    private let logger = Logger(subsystem: "com.neven.suishouinbox.ios", category: "TransientIsland")

    func present(_ notice: PhoneIslandNotice, seconds: Int) async {
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
        guard #available(iOS 18, *), ActivityAuthorizationInfo().areActivitiesEnabled else {
            UIAccessibility.post(notification: .announcement, argument: notice.title)
            return
        }
        let key = UUID().uuidString
        token = key
        IslandActionIntent.handler = nil
        if let previous = active {
            active = nil
            await previous.end(nil, dismissalPolicy: .immediate)
        }
        guard token == key, !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
        let duration = UIAccessibility.isVoiceOverRunning ? max(8, seconds) : seconds
        let deadline = Date().addingTimeInterval(TimeInterval(duration))
        let state = IslandNoticeAttributes.ContentState(title: String(notice.title.prefix(80)),
                                                        symbol: notice.symbol, actions: notice.actions.map(\.label))
        let live: Live
        do {
            // Today stays active underneath. Equal scores favor the older activity.
            let content = ActivityContent(state: state, staleDate: deadline, relevanceScore: 1)
            live = try Live.request(attributes: .init(token: key), content: content, pushType: nil, style: .transient)
        } catch {
            logger.error("Temporary Live Activity unavailable: \(error.localizedDescription, privacy: .public)")
            UIAccessibility.post(notification: .announcement, argument: notice.title)
            return
        }
        active = live
        IslandActionIntent.handler = { [weak self] received, index in
            guard let self, self.token == key, received == key, Date() < deadline,
                  UIApplication.shared.applicationState != .background, notice.actions.indices.contains(index) else { return }
            self.token = nil
            self.active = nil
            IslandActionIntent.handler = nil
            Task { await live.end(nil, dismissalPolicy: .immediate) }
            notice.actions[index].perform()
        }
        // SwiftUI cancels this task when the corresponding context leaves
        // the viewport, e.g. on an immediate switch to a different category.
        do {
            try await Task.sleep(for: .seconds(duration))
        } catch {
            logger.debug("Transient activity context changed")
        }
        guard token == key else { return }
        IslandActionIntent.handler = nil
        active = nil
        token = nil
        await live.end(nil, dismissalPolicy: .immediate)
    }
}

struct PhoneIslandActivityFeedback: View {
    @ObservedObject var watch: PhoneWatchVoiceInbox
    @ObservedObject var sync: CaptureFolderSync
    @State private var message: String?
    @State private var savedRecording = false
    @State private var failure: String?
    @State private var lastReportedFailure: String?
    @State private var expiry: UUID?

    var body: some View {
        Group {
            if failure != nil {
                PhoneIslandNotice(id: "sync", title: "同步未完成", symbol: "exclamationmark.icloud",
                                  actions: [.init(label: "重试", identifier: "phoneRetrySync") {
                    failure = nil
                    lastReportedFailure = nil
                    sync.syncNow()
                }]).delivery
            } else if let message {
                PhoneIslandNotice(id: message, title: message, symbol: savedRecording ? "checkmark.circle.fill" : "applewatch").delivery
            }
        }
        .onChange(of: sync.state) { _, state in
            switch state {
            case .failed(let text) where text != lastReportedFailure:
                lastReportedFailure = text
                failure = text
                expiry = UUID()
            case .finished:
                lastReportedFailure = nil
                failure = nil
            default: break
            }
        }
        .onChange(of: watch.lastOutcome) { _, outcome in
            guard let outcome else { return }
            savedRecording = outcome.saved
            message = outcome.saved ? (outcome.isTask ? "手表录音已存入任务" : "手表录音已存入笔记") : "手表录音已保留，转写待重试"
            expiry = UUID()
        }
        .task(id: expiry) {
            guard expiry != nil else { return }
            do { try await Task.sleep(for: .seconds(failure == nil ? 3 : 7)) } catch { return }
            failure = nil
            message = nil
        }
    }
}

/// One live activity for one actual operation. No audio, text content or
/// transcript is ever sent to the extension. A short job never flashes a card.
@MainActor
final class PhoneLiveSession {
    typealias Live = Activity<SessionAttributes>
    typealias State = SessionAttributes.ContentState
    private static weak var microphone: PhoneLiveSession?
    private let token = UUID().uuidString
    private let kind: SessionAttributes.Kind
    private var live: Live?
    private var delay: Task<Void, Never>?
    private var observation: Task<Void, Never>?
    private var transition: Task<Void, Never>?
    private var lease: UIBackgroundTaskIdentifier = .invalid
    private var ended = false
    var command: ((Bool, Bool) async throws -> Void)?
    var onDismiss: (() -> Void)?
    var visible: Bool { live?.activityState == .active }

    init(_ kind: SessionAttributes.Kind) {
        self.kind = kind
    }

    static func recordingAction(token: String, stop: Bool, resume: Bool) async throws {
        guard let owner = microphone, owner.token == token, !owner.ended,
              let command = owner.command else { throw PhoneTodayActivity.CommandError.changed }
        try await command(stop, resume)
    }

    func beginWork(_ label: String) {
        if kind == .insights && UIApplication.shared.applicationState != .background {
            lease = UIApplication.shared.beginBackgroundTask(withName: "Neven analysis") { [weak self] in
                self?.cancel()
            }
        }
        delay = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            // A Watch transfer can start in the background. If it is still
            // processing when the user opens Neven, publish the real state then.
            if UIApplication.shared.applicationState != .active {
                for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                    if Task.isCancelled || self == nil { return }
                    if UIApplication.shared.applicationState == .active { break }
                }
            }
            guard !Task.isCancelled else { return }
            self?.show(.init(phase: .working, label: label))
        }
    }

    func show(_ state: State) {
        guard !ended else { return }
        let stale = Date().addingTimeInterval(kind == .voice && state.phase != .working ? 8 * 3600 : 300)
        let content = ActivityContent(state: state, staleDate: stale, relevanceScore: kind == .voice ? 100 : 40)
        if let live {
            let previous = transition
            transition = Task {
                await previous?.value
                await live.update(content)
            }
            return
        }
        guard UIApplication.shared.applicationState == .active, ActivityAuthorizationInfo().areActivitiesEnabled,
              let activity = try? Live.request(attributes: .init(token: token, kind: kind), content: content, pushType: nil)
        else { return }
        live = activity
        if kind == .voice {
            Self.microphone = self
            observation = Task { [weak self] in
                for await state in activity.activityStateUpdates {
                    guard !Task.isCancelled, let self, !self.ended else { return }
                    if state == .dismissed || state == .ended || state == .stale {
                        self.onDismiss?()
                        return
                    }
                }
            }
        }
    }

    func finish(_ label: String, failed: Bool = false) {
        close(.init(phase: failed ? .failed : .saved, label: label))
    }

    func cancel() { close(nil) }

    private func close(_ final: State?) {
        guard !ended else { return }
        ended = true
        command = nil
        onDismiss = nil
        delay?.cancel()
        observation?.cancel()
        if Self.microphone === self { Self.microphone = nil }
        let activity = live
        live = nil
        let pending = transition
        let background = lease
        lease = .invalid
        Task {
            defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
            guard let activity else { return }
            await pending?.value
            let content = final.map { ActivityContent(state: $0, staleDate: nil) }
            await activity.end(content, dismissalPolicy: final == nil ? .immediate : .after(Date().addingTimeInterval(4)))
        }
    }

    static func clearInterruptedSessions() {
        let abandoned = Live.activities
        Task { for activity in abandoned { await activity.end(nil, dismissalPolicy: .immediate) } }
    }
}

// Its type and lifecycle are separate from Today, phone dictation and
// short-lived notifications. The system draws the clock without wake-ups.
@MainActor
final class PhoneRecordingActivity {
    static let shared = PhoneRecordingActivity()
    private typealias Live = Activity<WatchRecordingAttributes>
    private weak var live: PhoneDayLive?
    private weak var sync: CaptureFolderSync?
    private var observers = Set<AnyCancellable>()
    private var requested: UUID?
    private var refreshing = false
    private var queued = false

    func attach(_ source: PhoneDayLive, sync: CaptureFolderSync) {
        live = source
        self.sync = sync
        observers.removeAll()
        source.$state
            .sink { [weak self] _ in Task { @MainActor in await self?.refresh() } }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in Task { @MainActor in await self?.refresh() } }
            .store(in: &observers)
    }

    private func refresh() async {
        if refreshing { queued = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            queued = false
            guard let live, let state = live.state else { return }
            let phase: DayRecordingPresence.Phase
            switch state.phase {
            case .paused: phase = .paused
            case .recording: phase = .recording
            case .marked: phase = .marked
            case .ended: phase = .ended
            }
            let report = DayRecordingPresence(session: state.session, phase: phase, start: state.start,
                                              updated: state.updated, elapsed: state.elapsed)
            sync?.publishRecording(report)
            var current: Live?
            for item in Live.activities {
                if current == nil, report.visible(at: .now), item.attributes.session == report.session {
                    current = item
                } else {
                    await item.end(nil, dismissalPolicy: .immediate)
                }
            }
            guard report.visible(at: .now), let mode = WatchRecordingAttributes.Phase(rawValue: phase.rawValue) else {
                requested = nil
                continue
            }
            let value = WatchRecordingAttributes.ContentState(phase: mode, updated: report.updated,
                seconds: Int(min(report.elapsed, 3_600_000)), controlsAvailable: state.phaseID != nil || live.reachable, markID: state.markID)
            let content = ActivityContent(state: value, staleDate: report.updated.addingTimeInterval(150), relevanceScore: 0.98)
            if let current {
                requested = report.session
                if current.content.state != value { await current.update(content) }
            } else if requested != report.session, UIApplication.shared.applicationState == .active,
                      ActivityAuthorizationInfo().areActivitiesEnabled, !report.stale(at: .now) {
                do {
                    _ = try Live.request(attributes: .init(session: report.session), content: content, pushType: nil)
                    requested = report.session
                } catch {
                    Logger(subsystem: "com.neven.suishouinbox.ios", category: "RecordingActivity")
                        .error("Watch recording Live Activity unavailable")
                }
            }
        } while queued
    }

    func perform(token: String, action: String, mark: String) async throws {
        guard let live, let state = live.state, state.active, state.session.uuidString == token,
              state.updated.timeIntervalSinceNow > -150, live.pending == nil,
              let command = WatchDayRequest.Action(rawValue: action),
              [.pause, .resume, .beginMark, .saveMark].contains(command),
              command != .saveMark || state.markID?.uuidString == mark,
              WatchDayRequest(session: state.session, action: command, markID: state.markID)
                .accepts(state, after: .distantPast, now: .now) else { throw PhoneTodayActivity.CommandError.changed }
        live.control(command)
        // Wait for the actual transition even if the app is on the watch face.
        for _ in 0..<60 where live.pending == command { try await Task.sleep(for: .milliseconds(100)) }
        await refresh()
        let target: WatchDayState.Phase = command == .pause ? .paused : command == .beginMark ? .marked : .recording
        guard live.pending == nil, live.issue == nil, live.state?.session == state.session,
              live.state?.phase == target else { throw PhoneTodayActivity.CommandError.changed }
    }
}

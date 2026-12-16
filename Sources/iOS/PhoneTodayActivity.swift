import ActivityKit
import SwiftUI

enum TodayIslandMode: String, CaseIterable {
    case off = "关闭", count = "仅显示数量", titles = "轮播任务标题"
}

extension TodayAttributes {
    static func snapshot(_ records: [Capture], showTitles: Bool, now: Date,
                         calendar: Calendar = .current) -> ContentState {
        let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
        let relevant = records.filter {
            $0.category == .task && InboxSmartFilter.taskToday.matches($0, hasTopic: false, dates: dates)
        }
        var items = [Item]()
        if showTitles {
            let today = calendar.startOfDay(for: now)
            // Keep user list order for ties. A time approaching in the next
            // hour takes precedence over explicit urgency, then other times.
            let ranked = relevant.enumerated().map { offset, task -> (Int, Date, Int, Capture) in
                let due = task.dueDate ?? today
                let timed = task.deadlinePrecision == .time && due >= today
                let soon = timed && due >= now.addingTimeInterval(-300) && due <= now.addingTimeInterval(3600)
                let urgent = LocalInsights.isUrgent(task.taskDisplayTitle)
                let group = soon ? 0 : urgent ? 1 : timed && due >= now ? 2 : timed ? 3 : due >= today ? 4 : 5
                return (group, timed ? due : .distantFuture, offset, task)
            }
            let first = ranked.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }.prefix(6)
            for (_, _, _, record) in first {
                items.append(item(record, today: today))
            }
        }
        return .init(items: items, count: relevant.count, index: 0, start: now, showTitles: showTitles)
    }

    static func item(_ record: Capture, today: Date) -> Item {
        let overdue = (record.dueDate ?? today) < today
        let suffix = record.deadlineSuffix.trimmingCharacters(in: .whitespaces)
        let raw = record.taskDisplayTitle.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var title = ""
        for char in raw.prefix(46) {
            guard title.utf8.count + char.utf8.count <= 144 else { break }
            if !char.isWhitespace || title.last != " " { title.append(char.isWhitespace ? " " : char) }
        }
        if title.trimmingCharacters(in: .whitespaces).isEmpty { title = "未命名任务" }
        return .init(title: title, time: overdue ? "已过期" : suffix.isEmpty ? "今天" : suffix,
                     id: record.id, revision: record.updatedAt,
                     deadline: record.deadlinePrecision == .time ? record.dueDate : nil)
    }
}

@MainActor
final class PhoneTodayActivity: ObservableObject {
    static let shared = PhoneTodayActivity()
    typealias Live = Activity<TodayAttributes>
    private var acting = false
    @Published private(set) var countdownError: String?
    @Published private(set) var trackedID: UUID? = PhoneTodayActivity.countdownID()

    enum CommandError: LocalizedError {
        case changed, failed
        var errorDescription: String? {
            self == .changed ? "这条待办已更新，请重新查看。" : "操作未保存，请打开 Neven 重试。"
        }
    }

    // Validate both the displayed item and its stored revision. Never toggle a
    // completed item back on, or apply a late tap to the next rotating item.
    static func apply(_ command: TodayCommand, item: TodayAttributes.Item, store: CaptureStore, now: Date) throws {
        guard let id = item.id, let task = store.records.first(where: { $0.id == id }),
              task.kind == .task, !task.completed, task.archivedTaskStatus == nil,
              task.updatedAt == item.revision else { throw CommandError.changed }
        switch command {
        case .complete:
            store.toggleCompleted(id, now: now, offerUndo: true)
            guard store.records.first(where: { $0.id == id })?.completed == true else { throw CommandError.failed }
        case .later:
            let base = max(now, item.deadline ?? now)
            guard let date = Calendar.current.date(byAdding: .minute, value: 10, to: base),
                  store.rescheduleTask(id, to: date, precision: .time) else { throw CommandError.failed }
        case .next: break
        }
    }

    func perform(_ command: TodayCommand, activityID: String, token: String, store: CaptureStore) async throws {
        guard !acting, let live = Live.activities.first(where: { $0.id == activityID }),
              live.activityState == .active || live.activityState == .stale,
              live.attributes.expires > Date(), let item = live.content.state.current,
              !token.isEmpty, item.token == token else { throw CommandError.changed }
        acting = true
        defer { acting = false }
        rotation?.cancel()
        update?.cancel()
        do {
            try Self.apply(command, item: item, store: store, now: Date())
        } catch {
            refresh(store.records)
            throw error
        }
        if command == .next {
            var state = live.content.state
            guard state.items.count > 1 else { return }
            state.index = (state.index + 1) % state.items.count
            state.start = Date()
            await live.update(.init(state: state, staleDate: live.attributes.expires))
            snapshot = state
        } else {
            refresh(store.records)
            await update?.value
        }
    }

    static func canCountDown(_ date: Date?, now: Date = Date()) -> Bool {
        guard let date else { return false }
        return date > now && date.timeIntervalSince(now) < 8 * 3600
    }

    static func countdownID() -> UUID? {
        Live.activities.first { $0.attributes.countdown == true }?.content.state.current?.id
    }

    func toggleCountdown(_ record: Capture) {
        let now = Date()
        let clocks = Live.activities.filter { $0.attributes.countdown == true }
        if let existing = clocks.first(where: { $0.content.state.current?.id == record.id }) {
            trackedID = nil
            Task { await existing.end(nil, dismissalPolicy: .immediate) }
            return
        }
        guard !record.completed, record.archivedTaskStatus == nil, record.kind == .task,
              record.deadlinePrecision == .time, Self.canCountDown(record.dueDate, now: now) else { return }
        let state = clockState(record, now: now)
        do {
            let attributes = TodayAttributes(day: Calendar.current.startOfDay(for: now),
                                             expires: now.addingTimeInterval(8 * 3600), countdown: true)
            _ = try Live.request(attributes: attributes,
                                 content: .init(state: state, staleDate: record.dueDate, relevanceScore: 20), pushType: nil)
            trackedID = record.id
            Task { for clock in clocks { await clock.end(nil, dismissalPolicy: .immediate) } }
        } catch {
            countdownError = "未能开启倒计时。任务已保留，请检查实时活动权限。"
        }
    }

    private func clockState(_ record: Capture, now: Date) -> TodayAttributes.ContentState {
        let item = TodayAttributes.item(record, today: Calendar.current.startOfDay(for: now))
        return .init(items: [item], count: 1, index: 0, start: now, showTitles: true)
    }

    private func syncClocks(_ records: [Capture]) async {
        defer {
            let active = Self.countdownID()
            if trackedID != active { trackedID = active }
        }
        for clock in Live.activities where clock.attributes.countdown == true {
            guard !Task.isCancelled else { return }
            let old = clock.content.state.current
            guard let record = records.first(where: { $0.id == old?.id }),
                  record.category == .task, !record.completed, record.archivedTaskStatus == nil,
                  let end = record.dueDate, end < clock.attributes.expires,
                  clock.attributes.expires > Date(), record.deadlinePrecision == .time else {
                await clock.end(nil, dismissalPolicy: .immediate)
                continue
            }
            guard record.updatedAt != old?.revision else { continue }
            await clock.update(.init(state: clockState(record, now: Date()), staleDate: end, relevanceScore: 20))
        }
    }
    private static let modeKey = "today.activity.mode"
    private static let dayKey = "today.activity.lastStartedDay"
    @Published private(set) var mode = TodayIslandMode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .off
    @Published private(set) var snapshot: TodayAttributes.ContentState?
    @Published private(set) var issue: String?
    @Published private(set) var stopped = false
    private var update: Task<Void, Never>?
    private var rotation: Task<Void, Never>?

    func select(_ value: TodayIslandMode, records: [Capture]) {
        mode = value
        UserDefaults.standard.set(value.rawValue, forKey: Self.modeKey)
        refresh(records, restart: true)
    }

    func refresh(_ records: [Capture], restart: Bool = false) {
        guard mode != .off || restart || trackedID != nil || Self.countdownID() != nil else { return }
        rotation?.cancel()
        update?.cancel()
        let requested = mode
        update = Task {
            await syncClocks(records)
            guard !Task.isCancelled else { return }
            let now = Date()
            let showTitles = requested == .titles
            let state = await Task.detached(priority: .utility) {
                TodayAttributes.snapshot(records, showTitles: showTitles, now: now)
            }.value
            guard !Task.isCancelled else { return }
            await reconcile(state, now: now, restart: restart)
        }
    }

    private func reconcile(_ prepared: TodayAttributes.ContentState, now: Date, restart: Bool) async {
        let calendar = Calendar.current
        guard let day = calendar.dateInterval(of: .day, for: now) else { return }
        let allowed = ActivityAuthorizationInfo().areActivitiesEnabled
        let enabled = mode != .off && allowed && prepared.count > 0
        var live: Live?
        issue = nil
        stopped = false
        for activity in Live.activities where activity.attributes.countdown != true {
            guard !Task.isCancelled else { return }
            if enabled, live == nil, activity.activityState == .active,
               activity.attributes.day == day.start, activity.attributes.expires > now {
                live = activity
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        guard !Task.isCancelled else { return }
        snapshot = mode == .off ? nil : prepared
        if mode == .off || prepared.count == 0 { UserDefaults.standard.removeObject(forKey: Self.dayKey) }
        guard mode != .off else { return }
        guard allowed else { issue = "请在系统设置中允许 Neven 使用实时活动。"; return }
        guard enabled else { return }
        var state = prepared
        if let live {
            let previous = live.content.state
            if previous.items == state.items, let item = previous.current, let position = state.items.firstIndex(of: item) {
                state.index = position
            }
            if previous.items != state.items || previous.count != state.count || previous.showTitles != state.showTitles {
                await live.update(.init(state: state, staleDate: live.attributes.expires))
            } else {
                state = previous
            }
        } else {
            // A removed activity stays dismissed for this day, even on subsequent syncs.
            if !restart, UserDefaults.standard.object(forKey: Self.dayKey) as? Date == day.start {
                stopped = true
                return
            }
            guard UIApplication.shared.applicationState == .active else { return }
            let expires = min(day.end, now.addingTimeInterval(8 * 3600))
            do {
                live = try Live.request(attributes: .init(day: day.start, expires: expires),
                                        content: .init(state: state, staleDate: expires), pushType: nil)
                UserDefaults.standard.set(day.start, forKey: Self.dayKey)
            } catch {
                issue = "实时活动暂时无法启动，请稍后重试。"
                return
            }
        }
        guard !Task.isCancelled, let live else { return }
        snapshot = state
        rotate(live)
    }

    // One pass, only during time granted by iOS. No artificial background
    // keep-alive. A manual Next from the lock screen takes priority over the timer.
    func rotateOnLeaving() {
        guard mode == .titles, let live = Live.activities.first(where: { $0.attributes.countdown != true && $0.activityState == .active }) else { return }
        rotate(live)
    }

    private func rotate(_ live: Live) {
        rotation?.cancel()
        let initial = live.content.state
        if let end = initial.current?.deadline, (-300...3600).contains(end.timeIntervalSinceNow) { return }
        guard initial.items.count > 1, initial.showTitles, !UIAccessibility.isReduceMotionEnabled else { return }
        rotation = Task { [weak self] in
            var expected = initial
            for _ in initial.items.indices {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                guard let self, self.mode == .titles, live.activityState == .active,
                      live.attributes.expires > Date(), live.content.state == expected else { return }
                expected.index = (expected.index + 1) % expected.items.count
                await live.update(.init(state: expected, staleDate: live.attributes.expires))
                guard !Task.isCancelled else { return }
                self.snapshot = expected
            }
        }
    }
}

struct PhoneTodayLifecycle: ViewModifier {
    let activity: PhoneTodayActivity
    @State private var error: String?
    let store: CaptureStore
    let now: Date
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .onReceive(activity.$countdownError.dropFirst().compactMap { $0 }) { problem in
                // Let the quick-entry sheet finish dismissing after committing the task.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    error = problem
                }
            }
            .alert("倒计时未开启", isPresented: Binding(
                get: { error != nil },
                set: { if !$0 { error = nil } }
            )) {
                Button("知道了", role: .cancel) { error = nil }
            } message: {
                Text(error ?? "")
            }
            .onChange(of: phase, initial: true) { _, state in
                if state == .active { activity.refresh(store.records) }
                if state == .background { activity.rotateOnLeaving() }
            }
            .onChange(of: Calendar.current.startOfDay(for: now)) { _, _ in activity.refresh(store.records) }
            .onChange(of: store.recordsRevision) { _, _ in activity.refresh(store.records) }
    }
}

struct PhoneTodaySettings: View {
    @ObservedObject var activity: PhoneTodayActivity
    let records: [Capture]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("今日待办", selection: Binding(get: { activity.mode }, set: { activity.select($0, records: records) })) {
                        ForEach(TodayIslandMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }
                    .pickerStyle(.inline)
                } footer: {
                    Text("开启后，每天首次打开 Neven 时启动，最长 8 小时。任务标题可能出现在锁屏上，也可以只显示数量。单条任务可在截止前 8 小时内单独开启倒计时，锁屏会显示该条标题。")
                }
                if activity.mode != .off {
                    Section {
                        if let issue = activity.issue {
                            Text(issue)
                            if !ActivityAuthorizationInfo().areActivitiesEnabled,
                               let url = URL(string: UIApplication.openSettingsURLString) {
                                Button("打开系统设置") { openURL(url) }
                            }
                        } else if let state = activity.snapshot, !activity.stopped {
                            if state.count == 0 {
                                Text("今天没有未完成的待办").foregroundStyle(.secondary)
                            } else {
                                HStack {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                                    Text(state.current?.title ?? "今日待办")
                                        .lineLimit(2).contentTransition(.opacity)
                                    Spacer()
                                    Text("还剩 \(state.count) 件").foregroundStyle(.secondary).font(.subheadline)
                                }
                                .animation(.easeOut(duration: 0.2), value: state.index)
                            }
                        }
                        if activity.stopped || activity.issue != nil {
                            Button(activity.stopped ? "重新开启今天的活动" : "重试") {
                                activity.refresh(records, restart: true)
                            }
                        }
                    } footer: {
                        if activity.mode == .titles {
                            Text("优先展示临近到期和紧急的任务。临近到期时暂停轮播，其余时间最多轮播 6 条。长按灵动岛可完成、稍后 10 分钟或查看下一条。后台轮换由系统调度。")
                        }
                    }
                }
            }
            .navigationTitle("今日灵动岛")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

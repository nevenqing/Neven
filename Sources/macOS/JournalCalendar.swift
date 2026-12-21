import EventKit
import SwiftUI

struct JournalCalendarPlan: Sendable {
    let title: String
    let start: Date
    let allDay: Bool
    let work: Bool

    var subject: String {
        String(title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(100))
    }
}

extension JournalDay {
    mutating func addCalendarPlans(_ plans: [JournalCalendarPlan], day: String) {
        for plan in plans.sorted(by: {
            ($0.start, $0.title, $0.work ? 0 : 1) < ($1.start, $1.title, $1.work ? 0 : 1)
        }) {
            let title = plan.subject
            guard DiaryBrowser.key(plan.start) == day, !title.isEmpty else { continue }
            let minute = plan.allDay ? nil : DiaryActivity.minute(plan.start)
            // Shared invitations can appear in several calendars or in Feishu.
            let key = "calendar:" + JournalSignal.fingerprint([day, String(minute ?? -1), title.lowercased()])
            guard seenEvidence.insert(key).inserted else { continue }
            let text = "日历安排「\(title)」"
            let evidence = JournalEvidence(source: .init(rawValue: DiaryActivity.calendar.rawValue),
                                           title: title, text: text, links: [],
                                           context: plan.allDay ? "全天安排 · 未确认出席" : "仅日程安排",
                                           eventID: key, eventMinute: minute, localOnly: true)
            let item = JournalItem(id: JournalItem.plannedID(key), section: plan.work ? .work : .life,
                                   text: text, evidence: [evidence], minuteOfDay: minute)
            if manuallyEdited { pending.append(item) } else { items.append(item) }
        }
    }

    // Join only a uniquely matching, timed title. Keep the underlying entries separate
    // so regrouping a chat can neither discard calendar evidence nor send it to a model.
    var timelineItems: [JournalItem] {
        let calendarID = DiaryActivity.calendar.rawValue
        let plans = items.filter { $0.evidence.first?.source.rawValue == calendarID }
        guard !plans.isEmpty else { return items }
        var result = items
        var hidden = Set<UUID>()
        for plan in plans {
            guard let evidence = plan.evidence.first, plan.text == evidence.text,
                  evidence.title.count >= 4, let minute = plan.minuteOfDay else { continue }
            let matches = result.indices.filter { i in
                let entry = result[i]
                guard let time = entry.minuteOfDay, abs(time - minute) <= 15,
                      !entry.evidence.isEmpty, !entry.evidence.contains(where: { $0.source.rawValue == calendarID }) else { return false }
                return entry.sentence.localizedCaseInsensitiveContains(evidence.title)
            }
            guard matches.count == 1, let index = matches.first else { continue }
            result[index].evidence.append(evidence)
            hidden.insert(plan.id)
        }
        return result.filter { !hidden.contains($0.id) }
    }
}

enum DiarySettings {
    static let calendarIDs = "journal.system.calendarIDs"
    static let calendarEnabled = "journal.system.calendarEnabled"
    static let firstDay = "journal.system.firstDay"
    static let captures: [DiaryActivity] = [.note, .task, .bookmark, .watch]
    static func key(_ activity: DiaryActivity) -> String { "journal.activity." + activity.rawValue }
    static func enabled(_ defaults: UserDefaults) -> Set<DiaryActivity> {
        var result = Set(captures.filter { defaults.object(forKey: key($0)) as? Bool ?? true })
        if result.contains(.task) { result.insert(.createdTask) }
        if defaults.bool(forKey: calendarEnabled) { result.insert(.calendar) }
        return result
    }
}

enum JournalCalendarReader {
    static var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    // No implicit prompts from the scheduler. Only explicit selections are eligible.
    static func plans(day: Date, selected: Set<String>) async -> [JournalCalendarPlan] {
        guard !selected.isEmpty, EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              let interval = DiaryBrowser.calendar.dateInterval(of: .day, for: day) else { return [] }
        let store = EKEventStore()
        let calendars = store.calendars(for: .event).filter { selected.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }
        // All-day events float with the local civil date. Read both day windows
        // while travelling and apply the diary's day boundary after conversion.
        let predicate = store.predicateForEvents(withStart: interval.start.addingTimeInterval(-86400),
                                                 end: interval.end.addingTimeInterval(86400), calendars: calendars)
        return store.events(matching: predicate).compactMap { event in
            guard event.status != .canceled,
                  let start = event.startDate, let title = event.title,
                  event.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true else { return nil }
            let label = event.calendar.title.lowercased()
            var anchor = start
            if event.isAllDay {
                let civil = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: start)
                guard let aligned = DiaryBrowser.calendar.date(from: civil) else { return nil }
                anchor = aligned
            }
            guard anchor >= interval.start, anchor < interval.end else { return nil }
            return JournalCalendarPlan(title: title, start: anchor, allDay: event.isAllDay,
                                       work: label.contains("工作") || label.contains("work") || title.hasPrefix("【工作】"))
        }
    }
}

@MainActor
struct DiaryActivitySettings: View {
    @AppStorage(DiarySettings.calendarEnabled) private var enabled = false
    @State private var store = EKEventStore()
    @State private var choices: [EKCalendar] = []
    @State private var selected = Set(UserDefaults.standard.stringArray(forKey: DiarySettings.calendarIDs) ?? [])
    @State private var state = EKEventStore.authorizationStatus(for: .event)
    @State private var requesting = false
    @State private var message = ""
    @State private var busy = false
    @ObservedObject private var schedule = WeChatJournalSchedule.shared

    private func refresh() {
        state = EKEventStore.authorizationStatus(for: .event)
        choices = enabled && state == .fullAccess ? store.calendars(for: .event) : []
    }

    var body: some View {
        Section {
            ForEach(DiarySettings.captures, id: \.self) { activity in
                SourceSwitch(activity: activity)
            }
            Toggle(isOn: $enabled) { Label("苹果日历", systemImage: "calendar") }
                .disabled(requesting)
                .onChange(of: enabled) { _, value in
                    message = ""
                    refresh()
                    guard value, state == .notDetermined || state == .writeOnly else { return }
                    requesting = true
                    Task {
                        defer { requesting = false; refresh() }
                        do { _ = try await store.requestFullAccessToEvents() }
                        catch { message = "无法读取日历，请检查系统权限。" }
                    }
                }
            if enabled && !requesting {
                if state == .fullAccess {
                    if choices.isEmpty { Text("未找到可用日历").foregroundStyle(.secondary) }
                    else if choices.allSatisfy({ !selected.contains($0.calendarIdentifier) }) {
                        Text("请选择要写入日记的日历").foregroundStyle(.secondary)
                    }
                    ForEach(choices, id: \.calendarIdentifier) { calendar in
                        Toggle(calendar.title + " · " + calendar.source.title, isOn: Binding(
                            get: { selected.contains(calendar.calendarIdentifier) },
                            set: { use in
                                if use { selected.insert(calendar.calendarIdentifier) }
                                else { selected.remove(calendar.calendarIdentifier) }
                                UserDefaults.standard.set(selected.sorted(), forKey: DiarySettings.calendarIDs)
                                message = ""
                            }
                        )).toggleStyle(.checkbox).padding(.leading, 22)
                    }
                } else {
                    Text("请在系统设置 → 隐私与安全性 → 日历中允许完全访问。仅用于读取选中的日历。")
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent {
                Text("在 iPhone 头像 → 日记来源中开启停留和足迹地图").foregroundStyle(.secondary)
            } label: { Label("地点停留", systemImage: "mappin.and.ellipse") }
            HStack {
                Button(busy ? "正在补充…" : "补充昨天的记录") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let count = try await schedule.supplementYesterday()
                            message = count == 0 ? "没有新增记录" : "已补充 \(count) 条"
                        } catch { message = "补充失败，请检查本机数据后重试。" }
                    }
                }.disabled(busy)
                Text(message).foregroundStyle(.secondary)
            }
        } header: { Text("记录与行程") } footer: {
            Text("按记录时间或实际完成时间写入。日历只表示计划。新增来源在本机整理，摘要随日记同步，不会随定时任务发送给 AI。关闭后保留已有日记。")
        }
        .toggleStyle(.switch)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in refresh() }
    }

    private struct SourceSwitch: View {
        let activity: DiaryActivity
        @AppStorage private var on: Bool
        init(activity: DiaryActivity) {
            self.activity = activity
            _on = AppStorage(wrappedValue: true, DiarySettings.key(activity))
        }
        var body: some View {
            Toggle(isOn: $on) { Label(activity == .task ? "任务（新建与完成）" : activity.rawValue, systemImage: activity.symbol) }
        }
    }
}

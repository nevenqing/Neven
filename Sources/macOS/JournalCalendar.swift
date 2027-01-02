import EventKit
import SwiftUI

struct JournalCalendarPlan: Sendable {
    let title: String
    let start: Date
    let allDay: Bool
    let work: Bool
    var feishu = false

    var subject: String {
        String(title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(100))
    }
}

extension JournalDay {
    mutating func addCalendarPlans(_ plans: [JournalCalendarPlan], day: String, replacing: Bool = false) {
        // Replace only unchanged generated plans. Deleted IDs remain tombstones
        // and manually revised sentences are never discarded.
        if replacing {
            var removed = Set<String>()
            func generated(_ item: JournalItem) -> Bool {
                guard item.evidence.count == 1, let e = item.evidence.first, e.localOnly == true,
                      let key = e.eventID, key.hasPrefix("calendar:"), e.text == item.text, item.title.isEmpty, item.minuteOfDay == e.eventMinute,
                      item.id == JournalItem.plannedID(key) else { return false }
                removed.insert(key)
                return true
            }
            items.removeAll(where: generated)
            pending.removeAll(where: generated)
            seenEvidence.subtract(removed)
        }
        for plan in plans.sorted(by: {
            ($0.start, $0.title, $0.work ? 0 : 1) < ($1.start, $1.title, $1.work ? 0 : 1)
        }) {
            let title = plan.subject
            guard DiaryBrowser.key(plan.start) == day, !title.isEmpty else { continue }
            let minute = plan.allDay ? nil : DiaryActivity.minute(plan.start)
            // Shared invitations can appear in several calendars or in Feishu.
            let key = DiaryBrowser.Line.calendarKey(day: day, minute: minute, title: title)
            guard seenEvidence.insert(key).inserted else { continue }
            let text = "日历安排「\(title)」"
            let evidence = JournalEvidence(source: .init(rawValue: plan.feishu ? DiaryActivity.feishuCalendar.rawValue : DiaryActivity.calendar.rawValue),
                                           title: title, text: text, links: [],
                                           context: plan.allDay ? "全天安排 · 未确认出席" : "仅日程安排",
                                           eventID: key, eventMinute: minute, localOnly: true)
            let item = JournalItem(id: JournalItem.plannedID(key), section: plan.work ? .work : .life,
                                   text: text, evidence: [evidence], minuteOfDay: minute)
            guard removedIDs?.contains(item.id) != true else { continue }
            items.append(item)
        }
    }

    // Only a recorded completion can consume a matching plan here. Keep chats
    // and recordings separate until the shared clock has passed the start time.
    // Creating a task or saving a note never establishes that a meeting happened.
    var timelineItems: [JournalItem] {
        let calendarIDs = [DiaryActivity.calendar.rawValue, DiaryActivity.feishuCalendar.rawValue]
        let plans = items.filter { calendarIDs.contains($0.evidence.first?.source.rawValue ?? "") }
        guard !plans.isEmpty else { return items }
        var result = items
        var hidden = Set<UUID>()
        for plan in plans {
            guard let evidence = plan.evidence.first, plan.text == evidence.text,
                  evidence.title.count >= 4, let minute = plan.minuteOfDay else { continue }
            let matches = result.indices.filter { i in
                let entry = result[i]
                guard let time = entry.minuteOfDay, (0...15).contains(time - minute),
                      entry.evidence.contains(where: { $0.source.rawValue == DiaryActivity.task.rawValue }),
                      !entry.evidence.contains(where: { calendarIDs.contains($0.source.rawValue) }) else { return false }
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
        if let choice = DiaryCalendarChoice.saved(defaults) {
            if choice.provider != .off { result.insert(.calendar) }
        } else if defaults.bool(forKey: calendarEnabled) { result.insert(.calendar) }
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
struct JournalCalendarSettings: View {
    @ObservedObject private var calendars = DiaryCalendarCoordinator.shared
    @State private var expanded = false
    private var enabled: Bool { calendars.choice.provider == .apple }
    @State private var store = EKEventStore()
    @State private var choices: [EKCalendar] = []
    @State private var selected = Set(UserDefaults.standard.stringArray(forKey: DiarySettings.calendarIDs) ?? [])
    @State private var state = EKEventStore.authorizationStatus(for: .event)
    @State private var requesting = false
    @State private var message = ""
    @ObservedObject private var schedule = WeChatJournalSchedule.shared

    private func refresh() {
        state = EKEventStore.authorizationStatus(for: .event)
        choices = enabled && state == .fullAccess ? store.calendars(for: .event) : []
    }

    private func requestAppleAccess() {
        guard !requesting, state == .notDetermined || state == .writeOnly else { return }
        requesting = true
        Task {
            defer { requesting = false; refresh(); calendars.refresh() }
            do { _ = try await store.requestFullAccessToEvents() }
            catch { message = "无法读取日历，请检查系统权限。" }
        }
    }

    @ViewBuilder private var calendarMenu: some View {
        Picker(selection: Binding(get: { calendars.choice.provider }, set: { next in
            expanded = false
            calendars.choose(calendars.choice.choosing(next))
            if next == .apple { requestAppleAccess() }
        })) {
            ForEach(DiaryCalendarChoice.Provider.allCases, id: \.self) { provider in
                if provider != .feishu || WorkspaceConfiguration.current.allowsPersonalConnections {
                    Text(provider.rawValue).tag(provider)
                        .disabled(provider == .feishu && schedule.sources == .local)
                }
            }
        } label: { NevenActionIcon.calendar.label("日历") }
            .pickerStyle(.menu)
            .disabled(requesting)
            .onChange(of: enabled) { _, _ in message = ""; refresh() }
        if calendars.choice.provider == .feishu && schedule.sources == .local {
            Text("仅本机模式已暂停读取飞书日历。原来的日历选择会保留。").foregroundStyle(.secondary)
        } else if calendars.choice.provider == .feishu {
            DisclosureGroup("选择日历 · 已选 " + String(calendars.choice.ids.count), isExpanded: $expanded) {
                ForEach(calendars.books) { book in
                    Toggle(book.name, isOn: Binding(get: { calendars.choice.ids.contains(book.id) }, set: { _ in
                        calendars.choose(calendars.choice.toggling(book.id))
                    })).toggleStyle(.checkbox)
                    .disabled(calendars.choice.ids == [book.id])
                }
                Button(calendars.busy ? "更新中…" : "刷新日程") { calendars.refresh() }.disabled(calendars.busy)
            }
            if let issue = calendars.issue { Text(issue).foregroundStyle(.secondary) }
        }
        if enabled && !requesting {
            DisclosureGroup("选择日历 · 已选 " + String(selected.count), isExpanded: $expanded) {
                appleCalendars
            }
        }
    }

    private func appleSelection(_ identifier: String) -> Binding<Bool> {
        Binding(get: { selected.contains(identifier) }, set: { use in
            if use { selected.insert(identifier) }
            else { selected.remove(identifier) }
            UserDefaults.standard.set(selected.sorted(), forKey: DiarySettings.calendarIDs)
            calendars.refresh()
            message = ""
        })
    }

    @ViewBuilder private var appleCalendars: some View {
        if state == .fullAccess {
            if choices.isEmpty { Text("未找到可用日历").foregroundStyle(.secondary) }
            else if choices.allSatisfy({ !selected.contains($0.calendarIdentifier) }) {
                Text("请选择要写入日记的日历").foregroundStyle(.secondary)
            }
            ForEach(choices, id: \.calendarIdentifier) { calendar in
                Toggle(calendar.title + " · " + calendar.source.title, isOn: appleSelection(calendar.calendarIdentifier))
                    .toggleStyle(.checkbox).padding(.leading, 22)
            }
        } else if state == .notDetermined || state == .writeOnly {
            Button("允许访问日历") { requestAppleAccess() }
        } else {
            Text("请在系统设置 → 隐私与安全性 → 日历中允许完全访问。仅用于读取选中的日历。")
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            calendarMenu
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in refresh() }
    }
}

@MainActor
struct DiaryActivitySettings: View {
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Self.captureSwitches
            HStack {
                Button(busy ? "正在补充…" : "补充昨天的记录") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let count = try await schedule.supplementYesterday()
                            message = count == 0 ? "没有新增记录" : "已补充 \(count) 条"
                        } catch let error as IdeaSortFailure { message = error.localizedDescription }
                        catch { message = "补充失败，请检查本机数据后重试。" }
                    }
                }.disabled(busy)
                Text(message).foregroundStyle(.secondary)
            }
            Text("按记录或完成时间写入，日历仅表示计划。这些内容在本机整理，摘要随日记同步。关闭后保留已有日记。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch)
    }

    static var captureSwitches: some View {
        ForEach(DiarySettings.captures, id: \.self) { activity in
            SourceSwitch(activity: activity)
        }
    }

    private struct SourceSwitch: View {
        let activity: DiaryActivity
        @AppStorage private var on: Bool
        init(activity: DiaryActivity) {
            self.activity = activity
            _on = AppStorage(wrappedValue: true, DiarySettings.key(activity))
        }
        var body: some View {
            Toggle(isOn: $on) {
                Label {
                    Text(activity == .task ? "任务（新建与完成）" : activity.rawValue)
                } icon: {
                    SidebarIcon.activity(activity.symbol).glyph(CGFloat(NevenActionIcon.menuSide), selected: false)
                }
            }
        }
    }
}

/// The native OAuth session and the existing personal CLI connection return
/// the same v4 payload. Never fall through from a disconnected account to CLI.
struct FeishuCalendarReader {
    typealias Book = DiaryCalendarChoice.Book
    typealias JSON = [String: Any]
    let api: FeishuAPI?

    private func request(_ path: String, query: [URLQueryItem], cli: [String]) async throws -> JSON {
        try Task.checkCancellation()
        if let api { return try await api.request("GET", "/open-apis/calendar/v4/calendars" + path, query: query) }
        guard let tool = FeishuAccountChatClient.findExecutable() else { throw FeishuFailure.accountToolMissing }
        let data = try await FeishuAccountChatClient.request(tool, arguments: ["calendar"] + cli + ["--as","user","--format","json"])
        guard let result = try JSONSerialization.jsonObject(with: data) as? JSON, result["ok"] as? Bool == true,
              let payload = result["data"] as? JSON else { throw FeishuFailure.invalidResponse }
        return payload
    }

    func calendars() async throws -> [Book] {
        var result = [Book.primary], tokens = Set<String>(), ids = Set(["primary"])
        var token: String?
        repeat {
            var query = [URLQueryItem(name: "page_size", value: "500")]
            var cli = ["calendars","list","--page-size","500"]
            if let token { query.append(.init(name: "page_token", value: token)); cli += ["--page-token",token] }
            let page = try await request("", query: query, cli: cli)
            guard let list = page["calendar_list"] as? [JSON] else { throw FeishuFailure.invalidResponse }
            for book in list {
                guard let role = book["role"] as? String, ["owner","writer","reader"].contains(role),
                      !(role == "owner" && book["type"] as? String == "primary"),
                      book["is_deleted"] as? Bool != true, let id = book["calendar_id"] as? String,
                      DiaryCalendarChoice(provider: .feishu, ids: [id]).valid, ids.insert(id).inserted,
                      let name = [book["summary_alias"], book["summary"]].compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) else { continue }
                result.append(.init(id: id, name: String(name.prefix(96))))
            }
            if page["has_more"] as? Bool != true { break }
            guard let next = page["page_token"] as? String, !next.isEmpty, tokens.insert(next).inserted else {
                throw FeishuFailure.invalidResponse
            }
            token = next
        } while true
        return result
    }

    func plans(_ date: Date, choice: DiaryCalendarChoice) async throws -> [JournalCalendarPlan] {
        guard choice.provider == .feishu, choice.valid,
              let span = DiaryBrowser.calendar.dateInterval(of: .day, for: date) else { throw FeishuFailure.invalidResponse }
        let start = String(Int(span.start.timeIntervalSince1970)), end = String(Int(span.end.timeIntervalSince1970) - 1)
        var plans = [JournalCalendarPlan]()
        for id in choice.ids {
            let page = try await request("/" + id + "/events/instance_view",
                query: [.init(name: "start_time", value: start), .init(name: "end_time", value: end)],
                cli: ["events","instance_view","--calendar-id",id,"--start-time",start,"--end-time",end])
            let items = try FeishuDailySource.calendarInstances(page)
            for item in items {
                guard item["status"] as? String != "cancelled", item["self_rsvp_status"] as? String != "decline",
                      let title = item["summary"] as? String, let stamp = item["start_time"] as? JSON else { continue }
                let anchor: Date
                let allDay: Bool
                if let raw = stamp["timestamp"], let seconds = Double(String(describing: raw)) {
                    anchor = Date(timeIntervalSince1970: seconds)
                    allDay = false
                } else if let day = stamp["date"] as? String, let parsed = DiaryBrowser.date(day) {
                    anchor = parsed
                    allDay = true
                } else { continue }
                guard anchor >= span.start, anchor < span.end else { continue }
                plans.append(.init(title: title, start: anchor, allDay: allDay, work: true, feishu: true))
            }
        }
        return plans
    }
}

@MainActor
final class DiaryCalendarCoordinator: ObservableObject {
    static let shared = DiaryCalendarCoordinator()
    @Published private(set) var choice = DiaryCalendarChoice.saved(.standard) ??
        DiaryCalendarChoice(provider: UserDefaults.standard.bool(forKey: DiarySettings.calendarEnabled) ? .apple : .off,
                            changed: .distantPast)
    @Published private(set) var books = [DiaryCalendarChoice.Book.primary]
    @Published private(set) var issue: String?
    @Published private(set) var busy = false
    private weak var sync: CaptureFolderSync?
    private var worker: Task<Void, Never>?
    private var periodic: Task<Void, Never>?

    func start(_ sync: CaptureFolderSync) {
        self.sync = sync
        sync.acceptCalendar = { [weak self] value in self?.choose(value) }
        if DiaryCalendarChoice.saved(.standard) == nil {
            if choice.provider == .apple {
                choose(.init(provider: .apple))
            } else if WorkspaceConfiguration.current.allowsPersonalConnections,
                      WeChatJournalSchedule.shared.enabled && WeChatJournalSchedule.shared.sources.usesFeishu {
                choose(.init(provider: .feishu))
            }
        }
        periodic = Task {
            while !Task.isCancelled {
                refresh()
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
            }
        }
    }

    func choose(_ value: DiaryCalendarChoice) {
        guard value.newer(than: choice), let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: DiaryCalendarChoice.key)
        choice = value
        issue = nil
        sync?.schedule()
        if periodic != nil { refresh() }
    }

    func journalSourcesDidChange() {
        if periodic != nil, choice.provider == .feishu { refresh() }
    }

    func refresh() {
        worker?.cancel()
        let selected = choice
        if selected.provider == .feishu, WeChatJournalSchedule.shared.sources == .local {
            busy = false
            issue = "仅本机模式下，已暂停读取飞书日历。"
            return
        }
        guard selected.provider != .off || selected.changed != .distantPast else { busy = false; return }
        busy = true
        worker = Task {
            defer { if !Task.isCancelled { busy = false; sync?.schedule() } }
            let now = Date(), day = DiaryBrowser.key(now)
            let store = JournalDocumentStore.shared
            let active = DiarySettings.enabled(.standard)
            do {
                var plans = [JournalCalendarPlan]()
                var note: String?
                if selected.provider == .feishu {
                    let reader = try await FeishuCalendarReader(api: FeishuConnection.shared.authorizedAPI())
                    do {
                        let fetched = try await reader.calendars()
                        try Task.checkCancellation()
                        books = fetched
                    } catch {
                        try Task.checkCancellation()
                        note = "日历列表读取失败，请在 Mac 检查飞书授权。"
                    }
                    plans = try await reader.plans(now, choice: selected)
                } else if selected.provider == .apple {
                    let ids = Set(UserDefaults.standard.stringArray(forKey: DiarySettings.calendarIDs) ?? [])
                    if JournalCalendarReader.authorized, !ids.isEmpty {
                        plans = await JournalCalendarReader.plans(day: now, selected: ids)
                    } else {
                        note = "请在 Mac 允许日历访问并选择日历。"
                    }
                }
                try Task.checkCancellation()
                guard selected == choice, DiaryBrowser.key(.now) == day else { return }
                try await store.importLocalTimeline(day: day, enabled: active.union([.calendar]), plans: plans,
                                                    live: true, replaceCalendar: true) {
                    !Task.isCancelled && self.choice == selected && active == DiarySettings.enabled(.standard)
                }
                issue = note
            } catch {
                guard !Task.isCancelled, selected == choice else { return }
                issue = selected.provider == .feishu ? "日程未更新，请在 Mac 检查飞书连接与日历权限。" : error.localizedDescription
            }
        }
    }
}

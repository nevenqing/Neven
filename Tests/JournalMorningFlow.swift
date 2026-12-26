import Foundation

@MainActor
enum JournalMorningFlow {
    private static func interruptedCalendar(_ root: URL) async throws {
        let suite = "CalendarRetry." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let day = "2024-09-10"
        let date = DiaryBrowser.date(day)!
        var now = date.addingTimeInterval(31 * 3600)
        let choice = DiaryCalendarChoice(provider: .feishu)
        defaults.set(try JSONEncoder().encode(choice), forKey: DiaryCalendarChoice.key)
        let dir = root.appendingPathComponent("interrupted-calendar")
        let pages = JournalDocumentStore(directory: dir)
        let note = Capture(id: UUID(), text: "测试记录", kind: .thought, link: nil, createdAt: date,
                           dueDate: nil, completed: false, updatedAt: date)
        pages.localRecords = { [note] }
        let old = JournalCalendarPlan(title: "旧安排", start: date, allDay: true, work: true, feishu: true)
        pages.update(day) { $0.addCalendarPlans([old], day: day) }
        var wechatReads = 0, feishuReads = 0
        let store = WeChatJournalStore(directory: root.appendingPathComponent("isolated-calendar"), documents: pages,
                                       loadDay: { _ in
            wechatReads += 1
            return .init(messages: [], latest: nil, coverage: "完整")
        })
        var offline = true
        let schedule = WeChatJournalSchedule(defaults: defaults, store: store, now: { now },
            localJournalSourcesEnabled: true, readCalendar: { _, config in
                precondition(config == choice)
                if offline { throw FeishuOAuth.Failure.authorization }
                return [.init(title: "更新的安排", start: date, allDay: true, work: true, feishu: true)]
            }, refreshFeishu: { key in
                feishuReads += 1
                pages.update(key) { $0.coverage["飞书"] = "完整" }
                return true
            })
        schedule.setSources(.both)
        schedule.setStartMinute(30)
        schedule.setEnabled(true)
        await schedule.processWorkerTick()
        let partial = JournalDocumentStore(directory: dir).days[day]!
        precondition(partial.items.count == 2 && partial.items.contains { $0.text.contains("旧安排") })
        precondition(partial.items.contains { $0.text.contains("测试记录") })
        precondition(partial.generation?.waitingForLocal != true && partial.generation?.waitingForFeishuCalendar == true)
        precondition(partial.generation?.label == "飞书需重新授权" && schedule.retryDate(for: day) != nil)
        offline = false
        now.addTimeInterval(900)
        await schedule.processWorkerTick()
        let repaired = JournalDocumentStore(directory: dir).days[day]!
        precondition(wechatReads == 1 && feishuReads == 1, "日历补跑不应重读已完成的聊天来源")
        precondition(repaired.items.count == 2 && repaired.items.contains { $0.text.contains("更新的安排") })
        precondition(repaired.items.contains { $0.text.contains("测试记录") })
        precondition(repaired.generation?.incomplete == false && schedule.retryDate(for: day) == nil)
        schedule.setEnabled(false)
        #if !NEVEN_STANDALONE
        let fixture = #"echo '{"ok":false,"error":{"type":"authentication","subtype":"token_missing"}}' >&2; exit 3"#
        do {
            _ = try await FeishuAccountChatClient.request(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", fixture])
            preconditionFailure("missing login should be detected")
        } catch FeishuOAuth.Failure.authorization {}
        #endif
        print("通过：飞书授权失效时保留原日程并保存本机笔记，恢复后补齐新日程，记录无重复。")
    }

    static func run(_ root: URL) async throws {
        try await interruptedCalendar(root)
        let suite = "JournalMorning." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "2024-09-10"
        let start = ISO8601DateFormatter().date(from: "2024-09-11T00:00:00+08:00")!
        func at(_ h: Int, _ m: Int) -> Date { start.addingTimeInterval(Double(h * 3600 + m * 60)) }
        var now = at(6, 44)
        var reads = 0
        var alerts = [String]()
        var cleared = [String]()
        var available = true
        let pages = JournalDocumentStore(directory: root.appendingPathComponent("morning"))
        let store = WeChatJournalStore(directory: root.appendingPathComponent("morning-chat"), documents: pages,
                                       loadDay: { _ in fatalError("不能访问未启用的微信") })
        func make() -> WeChatJournalSchedule {
            WeChatJournalSchedule(defaults: defaults, store: store, now: { now }, localJournalSourcesEnabled: true,
                                  clearAlert: { cleared.append($0) },
                                  notify: { day, text in
                precondition(day == key)
                alerts.append(text)
                return .sent
            }, refreshFeishu: { day in
                precondition(day == key)
                reads += 1
                return available
            })
        }
        var schedule = make()
        schedule.setSources(.feishu)
        schedule.setStartMinute(30)
        await schedule.processWorkerTick()
        precondition(reads == 0)
        schedule.setEnabled(true)
        await schedule.processWorkerTick()
        precondition(reads == 1 && pages.days[key]?.items.isEmpty == true)
        now = at(6, 45)
        await schedule.processWorkerTick()
        precondition(reads == 1 && alerts.isEmpty, "完整空日记不得重复处理")
        // An old partial run lost its queued retry. Only a checkpoint repairs it.
        pages.recordRun(day: key, wechat: true, feishu: false, latest: nil)
        available = false
        schedule = make()
        await schedule.processWorkerTick()
        precondition(reads == 1, "重启不能重复复核")
        now = at(7, 30)
        await schedule.processWorkerTick()
        precondition(reads == 2 && schedule.retryDate(for: key) == at(7, 45) && alerts.isEmpty)
        now = at(7, 44)
        await schedule.processWorkerTick()
        precondition(reads == 2, "尊重重试间隔")
        now = at(8, 0)
        await schedule.processWorkerTick()
        precondition(reads == 3 && alerts.count == 1 && alerts[0].contains("飞书") && alerts[0].contains("08:15"))
        schedule = make()
        await schedule.processWorkerTick()
        precondition(alerts.count == 1 && reads == 3 && cleared.isEmpty)
        available = true
        now = at(8, 15)
        await schedule.processWorkerTick()
        precondition(reads == 4 && schedule.retryDate(for: key) == nil && alerts.count == 1 && cleared == [key])
        schedule = make()
        await schedule.processWorkerTick()
        precondition(reads == 4 && alerts.count == 1 && cleared == [key], "恢复后清除对应日期的旧提醒，重启不重复")
        schedule.setEnabled(false)
        schedule.setStartMinute(600)
        schedule.setEnabled(true)
        await schedule.processWorkerTick()
        precondition(reads == 4 && alerts.count == 1, "不得提前执行")
        schedule.setEnabled(false)
        schedule.setStartMinute(30)
        schedule.setEnabled(true)
        now = at(9, 10)
        await schedule.processWorkerTick()
        precondition(reads == 5 && alerts.count == 1, "睡眠后合并检查，先补跑再通知")
        schedule.setEnabled(false)
        await schedule.processWorkerTick()
        precondition(reads == 5 && !make().enabled)
        // A live backoff must not turn a clock boundary into a second import.
        now = at(6, 44)
        available = false
        schedule.setEnabled(true)
        await schedule.processWorkerTick()
        now = at(6, 45)
        await schedule.processWorkerTick()
        precondition(reads == 6 && schedule.retryDate(for: key) == at(6, 59))
        available = true
        now = at(7, 30)
        await schedule.processWorkerTick()
        precondition(reads == 7 && schedule.retryDate(for: key) == nil)
        now = at(8, 0)
        await schedule.processWorkerTick()
        precondition(reads == 7 && alerts.count == 1)
        schedule.setEnabled(false)
        print("通过：06:45 空日记免补跑、07:30 恢复丢失队列、08:00 失败只报一次、重启去重、延迟恢复、禁用和睡眠补跑。")
    }
}

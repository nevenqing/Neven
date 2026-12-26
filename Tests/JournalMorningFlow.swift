import Foundation

@MainActor
enum JournalMorningFlow {
    static func run(_ root: URL) async throws {
        let suite = "JournalMorning." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "2024-09-10"
        let start = ISO8601DateFormatter().date(from: "2024-09-11T00:00:00+08:00")!
        func at(_ h: Int, _ m: Int) -> Date { start.addingTimeInterval(Double(h * 3600 + m * 60)) }
        var now = at(6, 44)
        var reads = 0
        var alerts = [String]()
        var available = true
        let pages = JournalDocumentStore(directory: root.appendingPathComponent("morning"))
        let store = WeChatJournalStore(directory: root.appendingPathComponent("morning-chat"), documents: pages,
                                       loadDay: { _ in fatalError("不能访问未启用的微信") })
        func make() -> WeChatJournalSchedule {
            WeChatJournalSchedule(defaults: defaults, store: store, now: { now }, localJournalSourcesEnabled: true,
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
        precondition(alerts.count == 1 && reads == 3)
        available = true
        now = at(8, 15)
        await schedule.processWorkerTick()
        precondition(reads == 4 && schedule.retryDate(for: key) == nil && alerts.count == 1)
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

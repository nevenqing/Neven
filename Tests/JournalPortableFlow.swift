import CryptoKit
import Foundation

/// Exercises the installed app's source resolver, saved journals and scheduler with an
/// isolated home, preferences suite and deterministic summarizer. No real data or AI calls.
@main
struct JournalPortableFlowTest {
    @MainActor
    static func main() async throws {
        NSTimeZone.default = TimeZone(identifier: "Asia/Shanghai")!
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let suite = "JournalPortableFlowTest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://example.feishu.cn/docx/example", forKey: "journal.feishu.document")
        let journals = root.appendingPathComponent("Library/Application Support/SuishouInbox/Journals")
        let dates = ISO8601DateFormatter()
        func date(_ stamp: String) -> Date { dates.date(from: stamp)! }
        var now = date("2024-09-11T08:01:00+08:00")
        var fetches = [String]()
        var feishuFetches = [String]()
        var summaries = [String]()

        func publish(_ day: String, _ text: String) throws {
            let folder = root.appendingPathComponent(".local/share/vchat-diary/" + day)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let row: [String: Any] = [
                "kind": "message", "account_id": "user", "record_id": "one", "conversation_id": "contact",
                "conversation": "同事", "sender_id": "user", "sender": "使用者", "is_self": true,
                "message_type": 1, "text": text, "occurred_at": day + "T17:00:00+08:00"
            ]
            let data = try JSONSerialization.data(withJSONObject: [row])
            try data.write(to: folder.appendingPathComponent("messages.json"), options: .atomic)
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let receipt: [String: Any] = ["complete": true, "day": day, "timezone": "Asia/Shanghai",
                                          "message_count": 1, "messages_sha256": hash]
            try JSONSerialization.data(withJSONObject: receipt).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
        }

        let pages = root.appendingPathComponent("JournalPages")
        let documents = JournalDocumentStore(directory: pages)
        func newStore() -> WeChatJournalStore {
            WeChatJournalStore(directory: journals, documents: documents) { day in
                fetches.append(WeChatJournalStore.dayKey(for: day))
                return try WeChatJournalSource.readAutomatic(day: day, home: root, live: root.appendingPathComponent("live"))
            } writeFacts: { prompt in
                let events = ["寄出样品", "确认收货"].filter { prompt.contains($0) }
                precondition(events.count == 1)
                summaries.append(events[0])
                if events[0] == "寄出样品" {
                    let messages = prompt.components(separatedBy: .newlines).compactMap { line in
                        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: String]
                    }
                    let reference = messages.first!["reference"]!
                    return ["【工作】@\(reference)｜样品｜我寄出样品。",
                            "【工作】@\(reference)~下午｜寄送｜下午寄出样品。",
                            "【工作】@\(reference)~凌晨｜寄送｜凌晨寄出样品。"]
                }
                return ["【工作】12:20｜收货｜我确认收货。"]
            }
        }
        let store = newStore()
        let schedule = WeChatJournalSchedule(defaults: defaults, store: store, now: { now }, refreshFeishu: { day in
            feishuFetches.append(day)
            return true
        })
        schedule.setEnabled(true)
        // Tick the production worker ourselves so that no real clock, delay or launch agent is needed.
        var success = await schedule.processNextDay()
        precondition(!success && fetches == ["2024-09-10"] && summaries.isEmpty && store.entries.isEmpty)
        let missing = JournalDocumentStore(directory: pages).days["2024-09-10"]
        precondition(missing?.items.isEmpty == true && missing?.visibleStatus?.label == "微信待补全")
        try publish("2024-09-10", "寄出样品")
        now = date("2024-09-11T08:15:59+08:00")
        success = await schedule.processNextDay()
        precondition(!success && fetches.count == 1)
        now = date("2024-09-11T08:16:00+08:00")
        success = await schedule.processNextDay()
        precondition(success && summaries == ["寄出样品"] && store.entries.map(\.day) == ["2024-09-10"])
        let recovered = JournalDocumentStore(directory: pages).days["2024-09-10"]
        precondition(recovered?.visibleStatus == nil && recovered?.items.isEmpty == false)
        let firstFile = journals.appendingPathComponent("2024-09-10.json")
        let firstWrite = try Data(contentsOf: firstFile)
        schedule.sourceDidChange(days: ["2024-09-10"])
        now = now.addingTimeInterval(120)
        success = await schedule.processNextDay()
        let secondWrite = try Data(contentsOf: firstFile)
        precondition(success && firstWrite == secondWrite && summaries.count == 1)

        try publish("2024-09-11", "确认收货")
        schedule.setStartMinute(10 * 60 + 15)
        now = date("2024-09-12T08:00:00+08:00")
        success = await schedule.processNextDay()
        precondition(summaries.count == 1 && !fetches.contains("2024-09-11"))
        now = date("2024-09-12T10:15:00+08:00")
        success = await schedule.processNextDay()
        precondition(success && summaries == ["寄出样品", "确认收货"])
        precondition(store.entries.map(\.day) == ["2024-09-11", "2024-09-10"])
        let reopened = newStore()
        precondition(reopened.entries == store.entries)
        precondition(reopened.entries.map(\.text) == ["【工作】收货｜我确认收货。", """
        【工作】17:00｜样品｜我寄出样品。
        【工作】~下午｜寄送｜下午寄出样品。
        【工作】寄送｜凌晨寄出样品。
        """])
        precondition(reopened.entries.last?.contexts?.values.first == "同事")
        precondition(feishuFetches == fetches)
        defaults.removeObject(forKey: "journal.daily.sources") // Simulate a pre-selection schedule.
        let resumed = WeChatJournalSchedule(defaults: defaults, store: reopened, now: { now },
                                           refreshFeishu: { _ in true })
        precondition(resumed.enabled && resumed.sources == .both && resumed.minuteOfDay == 10 * 60 + 15)
        _ = await resumed.processNextDay()
        precondition(summaries.count == 2 && reopened.entries == store.entries)
        let weekend = date("2026-12-13T08:00:00+08:00")
        now = weekend
        let late = WeChatJournalStore(directory: journals, documents: documents, loadDay: { _ in
            .init(messages: [], latest: nil, coverage: "完整", needsSourceRefresh: false)
        })
        schedule.setEnabled(false)
        var feishuOK = false
        let queued = WeChatJournalSchedule(defaults: defaults, store: late, now: { now }, refreshFeishu: { _ in feishuOK })
        queued.setStartMinute(8 * 60)
        queued.setEnabled(true)
        success = await queued.processNextDay()
        precondition(!success && documents.days["2026-12-12"]?.visibleStatus?.label == "飞书待补全")
        now = date("2026-12-14T10:15:00+08:00")
        feishuOK = true
        success = await queued.processNextDay()
        precondition(success && documents.days["2026-12-13"]?.visibleStatus?.incomplete == false)
        success = await queued.processNextDay()
        precondition(success && documents.days["2026-12-12"]?.visibleStatus?.incomplete == false)
        precondition(queued.retryDate(for: "2026-12-12") == nil)
        precondition(documents.days["2026-12-14"] == nil)
        print("通过：无窗口发布、来源延迟、周末漏日补跑、空日核对、同日去重、准点运行、重启恢复。")
        try await checkSourceSelection(root: root.appendingPathComponent("Selection"))
    }

    @MainActor
    private static func checkSourceSelection(root: URL) async throws {
        let suite = "JournalSources." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pages = root.appendingPathComponent("JournalPages")
        let day = "2024-09-10"
        var now = ISO8601DateFormatter().date(from: "2024-09-11T00:29:59+08:00")!
        var wechatReads = [String]()
        var feishuReads = [String]()
        var feishuReady = false
        // An optional document must not let an unavailable account count as a completed day.
        let documents = JournalDocumentStore(directory: pages) { key in
            feishuReads.append(key)
            guard feishuReady else { throw CocoaError(.fileReadNoPermission) }
            return ([], "已核对")
        }
        let store = WeChatJournalStore(directory: root.appendingPathComponent("Journals"), documents: documents) { date in
            wechatReads.append(WeChatJournalStore.dayKey(for: date))
            return .init(messages: [], latest: nil, coverage: "完整")
        } writeFacts: { _ in preconditionFailure("空导出不应请求摘要") }
        func scheduler() -> WeChatJournalSchedule {
            WeChatJournalSchedule(defaults: defaults, store: store, now: { now })
        }

        let initial = scheduler()
        precondition(!initial.enabled && initial.sources == .wechat)
        initial.setEnabled(true)
        precondition(scheduler().sources == .wechat, "未配置飞书时不能自动增加访问渠道")
        initial.setStartMinute(30)
        initial.setSources(.feishu)
        let schedule = scheduler()
        precondition(schedule.enabled && schedule.sources == .feishu && schedule.minuteOfDay == 30)
        var success = await schedule.processNextDay()
        precondition(!success && wechatReads.isEmpty && feishuReads.isEmpty)
        now.addTimeInterval(1)
        success = await schedule.processNextDay()
        precondition(!success && wechatReads.isEmpty && feishuReads == [day])
        precondition(documents.days[day]?.visibleStatus?.label == "飞书待补全")
        precondition(schedule.retryDate(for: day) == now.addingTimeInterval(900))
        feishuReady = true
        now.addTimeInterval(900)
        success = await schedule.processNextDay()
        precondition(success && wechatReads.isEmpty && feishuReads == [day, day])
        precondition(documents.days[day]?.generation?.incomplete == false)
        schedule.sourceDidChange(days: [day])
        precondition(schedule.retryDate(for: day) == nil, "仅选飞书时，微信更新不应重新排队")

        // Changing the sources may revisit yesterday, but must not erase previously saved entries.
        try documents.importFeishu("# \(day)\n## 工作\n- 确认了送货时间。", day: day,
                                   document: URL(string: "https://example.feishu.cn/docx/example")!)
        documents.edit(day) { $0.items[0].text = "改到下午送货。" }
        let previous = documents.days[day]!.items
        schedule.setSources(.wechat)
        feishuReady = false
        success = await schedule.processNextDay()
        precondition(success && wechatReads == [day] && feishuReads.count == 2)
        precondition(documents.days[day]?.generation?.incomplete == false && schedule.retryDate(for: day) == nil)
        precondition(JournalDocumentStore(directory: pages).days[day]?.items == previous)

        schedule.setSources(.feishu)
        schedule.setEnabled(false)
        let reopened = scheduler()
        precondition(!reopened.enabled && reopened.sources == .feishu && reopened.minuteOfDay == 30)
        success = await reopened.processNextDay()
        precondition(!success && wechatReads.count == 1 && feishuReads.count == 2)
        reopened.setEnabled(true)
        precondition(reopened.sources == .feishu && reopened.minuteOfDay == 30)
        reopened.setSources(.both)
        feishuReady = true
        success = await reopened.processNextDay()
        precondition(success && wechatReads == [day, day] && feishuReads == [day, day, day])

        // A retry created before the change must not fetch a source the user has since excluded.
        feishuReady = false
        reopened.sourceDidChange(days: [day])
        now.addTimeInterval(120)
        success = await reopened.processNextDay()
        precondition(!success && reopened.retryDate(for: day) != nil && feishuReads.count == 4)
        reopened.setSources(.wechat)
        now.addTimeInterval(900)
        _ = await reopened.processNextDay()
        precondition(feishuReads.count == 4 && reopened.retryDate(for: day) == nil)
        precondition(documents.days[day]?.generation?.incomplete == false && documents.days[day]?.items == previous)
        print("通过：定时来源单选与双选、准点和重试、切换补读、历史编辑保护、关闭及重新开启。")
    }
}

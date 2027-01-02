import Foundation

@main
struct JournalDocumentFlowTest {
    @MainActor
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let day = "2026-12-10"
        let document = URL(string: "https://example.feishu.cn/docx/example")!
        let store = JournalDocumentStore(directory: root)
        let legacy = WeChatJournalEntry(day: day, text: "我确认了试用范围。\n【生活】周末｜约好周末出门。", updatedAt: .now)
        store.importWeChat([legacy])
        try store.importFeishu("""
        # 2026-12-09
        ## 工作
        - 不应导入这天。
        # 2026-12-10
        ## 工作
        - 我确认了试用范围。[项目沟通](https://applink.feishu.cn/client/chat/open?position=1)
        ## 生活
        - 晚上确认了行程。
        ## 来源覆盖
        - 聊天已读取。
        # 2026-12-11
        ## 工作
        - 不应导入后一天。
        """, day: day, document: document)
        let first = store.days[day]!
        precondition(first.items.count == 3 && first.items.filter { $0.section == .life }.count == 2)
        let shared = first.items.first!
        precondition(shared.passages(for: .wechat).count == 1)
        precondition(shared.passages(for: .feishu).first?.links.first?.title == "项目沟通")
        precondition(first.coverage["飞书"] == "- 聊天已读取。")

        store.edit(day) {
            $0.items[0].title = "我改过的标题"
            $0.items.remove(at: 1)
        }
        let refreshed = WeChatJournalEntry(day: day, text: legacy.text + "\n【工作】反馈｜收到试用反馈。", updatedAt: .now)
        store.importWeChat([refreshed])
        store.importWeChat([refreshed])
        let reopened = JournalDocumentStore(directory: root).days[day]!
        precondition(reopened.items.count == 3 && reopened.items.first?.title == "我改过的标题")
        precondition(reopened.pending.isEmpty && reopened.items.last?.title == "反馈")
        precondition(!JournalInput.validDay("2026-02-30"))

        let wechat = JournalInput.wechat("""
        【工作】未注明时间｜会议纪要。
        【工作】18:05｜提交修改｜发出修订版。
        【生活】08:10｜散步｜去了公园。
        【生活】也未注明时间｜整理旧照片。
        """)
        let feishu = try JournalInput.feishu("""
        # 2026-12-10
        ## 工作
        - 08:10｜完成检查。
        ### 12:45 联调
        验证了同步。
        """, day: day, document: document).items
        let chronological = JournalItem.chronological(wechat + feishu)
        precondition(chronological.map(\.timeLabel) == ["08:10", "08:10", "12:45", "18:05", nil, nil])
        precondition(chronological.prefix(2).map(\.section) == [.life, .work])
        precondition(chronological.suffix(2).map(\.title) == ["未注明时间", "也未注明时间"])
        precondition(feishu.map(\.text) == ["完成检查。", "验证了同步。"])
        precondition(wechat[2].sentence == "去了公园。" && wechat[2].evidence.first?.sentence == "去了公园。")
        precondition(JournalItem(section: .work, title: "只有标题的旧记录").sentence == "只有标题的旧记录")
        precondition(JournalInput.minuteOfDay("24:00") == nil && JournalInput.minuteOfDay("12:60") == nil)
        precondition(JournalInput.minuteOfDay("0：00") == 0 && JournalInput.minuteOfDay("23:59") == 1439)
        let oldItem = try JSONDecoder().decode(JournalItem.self, from: Data(#"{"id":"EFB22C5E-542D-4676-ACA2-233C0A19A228","section":"生活","title":"旧日记","text":"旧内容","evidence":[]}"#.utf8))
        precondition(oldItem.minuteOfDay == nil && oldItem.title == "旧日记")
        var edited = JournalDay(manuallyEdited: true)
        var pendingFeishu = feishu[0]
        pendingFeishu.minuteOfDay = nil
        edited.incorporate([pendingFeishu])
        precondition(edited.pending.isEmpty && edited.items == [pendingFeishu])
        edited.incorporate([feishu[0]], verifiedFeishu: true)
        edited.incorporate([feishu[0]], verifiedFeishu: true)
        precondition(edited.pending.isEmpty && edited.items.count == 1 && edited.items[0].timeLabel == "08:10")
        let approximate = JournalInput.wechat("【工作】~下午｜阅读资料｜下午读了材料。").first!
        precondition(approximate.timeLabel == "下午" && approximate.minuteOfDay == nil && approximate.title == "阅读资料")
        let evening = JournalItem(section: .life, minuteOfDay: 18 * 60)
        let lateAfternoon = JournalItem(section: .life, minuteOfDay: 18 * 60 - 1)
        precondition(JournalItem.chronological([oldItem, evening, approximate, lateAfternoon]).map(\.timeLabel) == ["17:59", "下午", "18:00", nil])
        precondition(!approximate.agreesInTime(with: evening) && approximate.agreesInTime(with: lateAfternoon))
        let simple = JournalInput.wechat("【生活】晚上和家人商量出游。\n【工作】09:30｜确认了试用安排。")
        precondition(simple.map(\.section) == [.life, .work])
        precondition(simple.map(\.sentence) == ["晚上和家人商量出游。", "确认了试用安排。"])
        precondition(simple.last?.timeLabel == "09:30")
        print("通过：来源合并、手动编辑保护、跨分类的时间顺序、同一时刻与无时间的稳定顺序、旧日记兼容。")
        try checkAutomaticSupplements(root: root.appendingPathComponent("Supplements"))
        try checkInlineEntry(root: root.appendingPathComponent("Inline"))
    }

    @MainActor
    private static func checkAutomaticSupplements(root: URL) throws {
        let day = "2026-12-11"
        let manual = JournalItem(section: .life, text: "自己写的。", minuteOfDay: 660)
        func entry(_ source: String, _ text: String, _ minute: Int) -> JournalItem {
            let e = JournalEvidence(source: .init(rawValue: source), title: "", text: text, links: [])
            return JournalItem(section: .life, text: text, evidence: [e], minuteOfDay: minute)
        }
        let wechat = entry("微信", "约好去公园。", 626)
        let feishu = entry("飞书", "讨论了交付时间。", 662)
        let visit = entry("地点停留", "在公园停留。", 720)
        let calendar = entry("飞书日历", "日历安排「例会」", 780)
        let again = entry("地点停留", "在公园停留。", 800)
        let apple = entry("苹果日历", "日历安排「例会」", 840)
        let removed = entry("微信", "已删除。", 800)
        var duplicate = wechat
        duplicate.id = UUID()
        var old = JournalDay(items: [manual], pending: [wechat, feishu, visit, calendar, removed, duplicate, again, visit, apple], manuallyEdited: true)
        old.removedIDs = [removed.id]
        let file = root.appendingPathComponent(day + ".json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bytes = try JSONEncoder().encode(old)
        try bytes.write(to: file)
        let store = JournalDocumentStore(directory: root)
        let page = store.days[day]!
        precondition(JournalItem.chronological(page.timelineItems) == [wechat, manual, feishu, visit, calendar, again, apple])
        precondition(page.pending.isEmpty && page.manuallyEdited)
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == bytes)
        precondition(store.removeEntry(wechat.id, day: day, receipt: UUID()))
        precondition(store.removeEntry(visit.id, day: day))
        precondition(store.removeEntry(calendar.id, day: day))
        let reopened = JournalDocumentStore(directory: root)
        reopened.update(day) { $0.incorporate([duplicate, wechat, feishu, removed]) }
        precondition(reopened.days[day]?.items == [manual, feishu, again, apple])
        precondition(reopened.days[day]?.pending.isEmpty == true)
        print("PASS legacy chat, visits and calendar supplements, source boundaries, offline removal and restart")
    }

    @MainActor
    private static func checkInlineEntry(root: URL) throws {
        let day = "2026-12-10"
        let pages = root.appendingPathComponent("Pages")
        let store = JournalDocumentStore(directory: pages)
        func draft(_ scope: JournalSection?, date: String = day) -> JournalInlineDraft {
            JournalInlineDraft(day: date, section: scope, directory: root, documents: store)
        }
        let work = draft(.work)
        precondition(work.item.section == .work && work.item.minuteOfDay == nil)
        work.item.text = "  \n"
        precondition(work.submit(to: store) == nil && store.days.isEmpty)
        work.item.text = " 上午开会。\n讨论了交付计划。 "
        work.item.minuteOfDay = 9 * 60
        precondition(draft(.life).isEmpty && draft(.work, date: "2026-12-11").isEmpty)
        let resumed = draft(.work)
        precondition(resumed.item == work.item && store.days.isEmpty)
        // Auto-generated data arriving during entry must not turn into pending supplements.
        store.importWeChat([.init(day: day, text: "【生活】18:10｜散步｜晚饭后散步。", updatedAt: .now)])
        let saved = resumed.submit(to: store)!
        precondition(saved.id == work.item.id && saved.text == "上午开会。\n讨论了交付计划。")
        precondition(store.insertManual(saved, day: day) && draft(.work).isEmpty)
        let personal = draft(nil)
        personal.item.text = "阅读新书。"
        precondition(personal.submit(to: store)?.section == .life)
        let page = JournalDocumentStore(directory: pages).days[day]!
        precondition(page.items.count == 3 && page.pending.isEmpty && page.manuallyEdited)
        precondition(JournalItem.chronological(page.items).map(\.timeLabel) == ["09:00", "18:10", nil])
        precondition(page.items.first?.evidence.first?.source == .wechat)

        // The app can close after saving the page, before deleting the draft.
        let nextDay = "2026-12-11"
        let interrupted = draft(nil, date: nextDay)
        interrupted.item.text = "记录下一次评审。"
        interrupted.item.section = .work
        precondition(store.insertManual(interrupted.item, day: nextDay))
        precondition(draft(nil, date: nextDay).isEmpty && store.days[nextDay]?.items == [interrupted.item])

        // Simulate an unwritable destination without touching system permissions.
        let blocked = root.appendingPathComponent("Blocked")
        try Data().write(to: blocked)
        let unavailable = JournalDocumentStore(directory: blocked)
        let retry = draft(.life)
        retry.item.text = "保留这条。"
        precondition(retry.submit(to: unavailable) == nil && unavailable.days.isEmpty)
        precondition(draft(.life).item == retry.item && retry.error != nil)
        try FileManager.default.removeItem(at: blocked)
        precondition(retry.submit(to: unavailable) != nil && unavailable.days[day]?.items.count == 1)
        precondition(draft(.life).isEmpty)
        print("通过：日记行内补记、日期和类型草稿隔离、后台合并、空时间排序、写入失败后重试。")
    }
}

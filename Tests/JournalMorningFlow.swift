import Foundation

@MainActor
enum JournalMorningFlow {
    // Exercise the actual subscription, reader and saved pages. Only the
    // publisher and Feishu transport are simulated, with no external process.
    @MainActor
    private final class DailyPublisher {
        let root: URL
        let first = "2024-09-10", second = "2024-09-11"
        var calls = [String]()

        init(root: URL) { self.root = root }

        func publish(_ day: String) throws {
            precondition(day == first || day == second)
            let folder = root.appendingPathComponent(day + "/run-1", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let row: [String: Any] = [
                "kind": "message", "record_id": day, "account_id": "fixture", "sender_id": "fixture",
                "conversation_id": "peer", "conversation_kind": "contact-or-service", "conversation": "测试同事",
                "message_type": 1, "content_state": "text", "authored_by_self": true,
                "occurred_at": day + "T11:00:00+08:00", "text": day == first ? "已经寄出测试样品" : "已经确认测试样品收货"
            ]
            let manifest: [String: Any] = [
                "schema_version": 1, "source_identity": ["verified": true, "id": "fixture"] as [String: Any],
                "date": day, "timezone": "Asia/Shanghai", "export_complete": true, "reused_snapshot": false,
                "pages": 1, "unique_messages": 1, "coverage": ["all_snapshot_message_shards_counted": true],
                "snapshot_created_at": (day == first ? second : "2024-09-12") + "T00:11:00+08:00"
            ]
            try JSONSerialization.data(withJSONObject: [row]).write(to: folder.appendingPathComponent("messages.json"), options: .atomic)
            try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
        }

        func collect(_ date: Date, approval: String) throws -> Int {
            precondition(approval == "fixture-pin")
            let day = WeChatJournalStore.dayKey(for: date)
            let fail = day == second && !calls.contains(second)
            calls.append(day)
            if fail { throw JournalMaterialUpdater.Failure.failed }
            try publish(day)
            return 1
        }
    }

    private static func newInstallation(_ root: URL) async throws {
        let suite = "JournalSetup." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        WorkspaceConfiguration.prepareInstallation(hasLocalData: false, defaults: defaults)
        let publisher = DailyPublisher(root: root.appendingPathComponent("fresh-export", isDirectory: true))
        let pages = root.appendingPathComponent("fresh-pages")
        let start = ISO8601DateFormatter().date(from: "2024-09-12T00:00:00+08:00")!
        var now = start.addingTimeInterval(-4 * 3600)
        let note = Capture(id: UUID(), text: "去公园拍了照片", kind: .thought, link: nil, createdAt: now,
                           dueDate: nil, completed: false, updatedAt: now)
        let updater = JournalMaterialUpdater(approval: {
            WeChatSubscription.hasBinding(in: defaults) ? "fixture-pin" : nil
        }, collect: { date, pin in try await publisher.collect(date, approval: pin) })
        func restart() -> WeChatJournalSchedule {
            let documents = JournalDocumentStore(directory: pages) { day in
                ([.init(time: "09:30", source: "我发送 测试群", text: "飞书版本已经完成核对",
                        url: URL(string: "https://example.feishu.cn/docx/" + day)!)], "完整")
            }
            documents.localRecords = { [note] }
            let store = WeChatJournalStore(directory: root.appendingPathComponent("fresh-chat"),
                                           documents: documents, loadDay: { day in
                guard let binding = try WeChatSubscription.load(from: defaults), binding.localOnly else {
                    preconditionFailure("未确认来源或本机整理方式被修改")
                }
                return try binding.read(day: day)
            })
            return WeChatJournalSchedule(defaults: defaults, store: store, now: { now },
                localJournalSourcesEnabled: true, materialUpdater: updater,
                notify: { _, _ in preconditionFailure("已补齐的日记不应告警") })
        }
        var schedule = restart()
        precondition(!schedule.enabled && schedule.minuteOfDay == 30 && !schedule.canEnableLocalUpdate)
        precondition(schedule.sources == .local && schedule.allowsChatSources)
        let yesterday = DiaryBrowser.date(publisher.first)!
        let count = try publisher.collect(yesterday, approval: "fixture-pin")
        schedule.rememberInitialUpdate(day: yesterday, pin: "fixture-pin", count: count)
        let binding = try WeChatSubscription.inspect(root: publisher.root, day: DiaryBrowser.date(publisher.first)!)
        try schedule.connectWeChat(binding.processing(onDevice: true), time: schedule.suggestedWeChatTime, startIfDisabled: false)
        schedule.setSources(.both)
        precondition(!schedule.enabled && schedule.canEnableLocalUpdate && !schedule.updatesWeChatLocally)
        try schedule.setLocalUpdate(true)
        let complete = try await schedule.enableAndRunYesterday(grant: nil)
        precondition(complete && publisher.calls == [publisher.first])
        let first = JournalDocumentStore(directory: pages).days[publisher.first]!
        precondition(first.generation?.incomplete == false && first.items.contains { $0.text.contains("已经寄出测试样品") })

        // No fixture for the next date is pre-installed. A failed automatic
        // publication must survive restart and retry exactly one minute later.
        func tick(_ seconds: Int) async {
            now = start.addingTimeInterval(Double(seconds))
            await schedule.processWorkerTick()
        }
        await tick(599)
        precondition(publisher.calls == [publisher.first])
        await tick(600)
        precondition(publisher.calls == [publisher.first, publisher.second])
        schedule = restart()
        precondition(schedule.enabled && schedule.minuteOfDay == 30 && schedule.sources == .both && schedule.updatesWeChatLocally)
        await tick(659)
        precondition(publisher.calls.count == 2)
        await tick(660)
        precondition(publisher.calls == [publisher.first, publisher.second, publisher.second])
        schedule = restart()
        await tick(1799)
        precondition(JournalDocumentStore(directory: pages).days[publisher.second] == nil)
        await tick(1800)
        let page = JournalDocumentStore(directory: pages).days[publisher.second]!
        precondition(page.generation?.incomplete == false && schedule.retryDate(for: publisher.second) == nil)
        // Low-priority events can be folded into the other-records section.
        let all = page.items + (page.otherRecords ?? [])
        precondition(all.count == 3 && all.contains { $0.text.contains("已经确认测试样品收货") })
        precondition(all.contains { $0.text.contains("飞书版本已经完成核对") } && all.contains { $0.text.contains(note.text) })
        for minute in [405, 450, 480] {
            schedule = restart()
            await tick(minute * 60)
            let checked = JournalDocumentStore(directory: pages).days[publisher.second]!
            precondition(checked.generation?.incomplete == false && (checked.items + (checked.otherRecords ?? [])).map(\.id) == all.map(\.id))
            precondition(publisher.calls.count == 3, "日记复核和重启都不应重复采集")
        }
        schedule.setEnabled(false)
        await tick(86400 + 600)
        precondition(publisher.calls.count == 3)
        print("通过：新用户首次试跑，次日 00:10 自动更新失败后 00:11 重试，00:30 微信、飞书、本机记录合并保存，重启和复核不重采。")
    }

    private static func reconnect(_ root: URL) async throws {
        let suite = "Reconnect." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        WorkspaceConfiguration.prepareInstallation(hasLocalData: false, defaults: defaults)
        let publisher = DailyPublisher(root: root.appendingPathComponent("reconnect-export"))
        let yesterday = DiaryBrowser.date(publisher.first)!
        let now = yesterday.addingTimeInterval(34 * 3600)
        var approval = "fixture-pin"
        let updater = JournalMaterialUpdater(approval: {
            WeChatSubscription.hasBinding(in: defaults) ? approval : nil
        }, collect: { date, pin in try await publisher.collect(date, approval: pin) })
        let pages = JournalDocumentStore(directory: root.appendingPathComponent("reconnect-pages"))
        pages.localRecords = { [] }
        let store = WeChatJournalStore(directory: root.appendingPathComponent("reconnect-chat"), documents: pages) { day in
            try WeChatSubscription.load(from: defaults)!.read(day: day)
        }
        let schedule = WeChatJournalSchedule(defaults: defaults, store: store, now: { now },
            localJournalSourcesEnabled: true, materialUpdater: updater, refreshFeishu: { _ in true })
        schedule.setSources(.feishu)
        let done = try await schedule.enableAndRunYesterday(grant: nil)
        precondition(done)
        let previous = defaults.data(forKey: "journal.wechat.dailySchedule.v1")
        let count = try publisher.collect(yesterday, approval: approval)
        schedule.rememberInitialUpdate(day: yesterday, pin: approval, count: count)
        let binding = try WeChatSubscription.inspect(root: publisher.root, day: yesterday).processing(onDevice: true)
        try schedule.connectWeChat(binding, time: now, startIfDisabled: false)
        precondition(schedule.canConfigureLocalUpdate && !schedule.canEnableLocalUpdate)
        try schedule.setLocalUpdate(true)
        precondition(schedule.sources == .feishu && defaults.data(forKey: "journal.wechat.dailySchedule.v1") == previous)
        schedule.setSources(.both)
        await schedule.processWorkerTick()
        precondition(publisher.calls.count == 1 && pages.days[publisher.first]?.items.count == 1)
        let service = CaptureModelService.Client(vault: .init(read: { _ in nil }, write: { _, _ in }), suite: suite) { request in
            let data = Data(#"{"choices":[{"message":{"content":"{\"ok\":true}"}}]}"#.utf8)
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let verified = try await service.verify(.init(provider: .deepSeek), apiKey: UUID().uuidString)
        let config = try await service.save(verified)
        CaptureModelPreferences.select(config, in: defaults)
        let grant = schedule.journalRequest(for: config)
        try schedule.authorizeJournal(grant)
        let before = defaults.data(forKey: "journal.wechat.dailySchedule.v1")
        try schedule.connectWeChat(binding, time: now, startIfDisabled: false)
        let reloaded = try WeChatSubscription.load(from: defaults)!
        precondition(!reloaded.localOnly && JournalModelAccess.active(in: defaults) == grant)
        precondition(schedule.updatesWeChatLocally && !schedule.needsPublisherConfirmation)
        precondition(before == defaults.data(forKey: "journal.wechat.dailySchedule.v1"))
        schedule.setSources(.local)
        await schedule.processWorkerTick()
        precondition(JournalModelAccess.active(in: defaults) == nil && publisher.calls.count == 1)
        precondition(pages.days[publisher.first]?.items.count == 1)
        schedule.setSources(.both)
        await schedule.processWorkerTick()
        precondition(schedule.updatesWeChatLocally && publisher.calls.count == 1)
        approval = "changed"
        precondition(schedule.needsPublisherConfirmation)
        let other = DailyPublisher(root: root.appendingPathComponent("other-export"))
        try other.publish(other.first)
        let replacement = try WeChatSubscription.inspect(root: other.root, day: yesterday).processing(onDevice: true)
        precondition(replacement.fingerprint == binding.fingerprint && !binding.refersToSameSource(as: replacement))
        try schedule.authorizeJournal(schedule.journalRequest(for: config))
        try schedule.connectWeChat(replacement, time: now, startIfDisabled: false)
        precondition(!schedule.updatesWeChatLocally && JournalModelAccess.active(in: defaults) == nil)
        schedule.setEnabled(false)
        print("通过：先开飞书再接微信，预检不改计划，同源复核保留授权，暂停后恢复不重采，工具或目录变化需重新确认。")
    }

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
        try await WorkspaceIntelligence.$provider.withValue(nil) {
            try await newInstallation(root)
            try await reconnect(root)
        }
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

import Foundation

@MainActor
enum WeChatSubscriptionFlowTests {
    static func run() async throws {
        let original = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Shanghai")!
        defer { NSTimeZone.default = original }
        try await WorkspaceIntelligence.$provider.withValue(nil) {
            try await localPublisher()
            try await exercise(supplied: nil)
            if let flag = CommandLine.arguments.firstIndex(of: "--synthetic-root") {
                guard CommandLine.arguments.indices.contains(flag + 1) else { throw CocoaError(.fileNoSuchFile) }
                try await exercise(supplied: URL(fileURLWithPath: CommandLine.arguments[flag + 1], isDirectory: true))
            }
        }
    }

    // Exercise a real local subprocess against an isolated, synthetic publisher.
    // No external account, actual source, production preferences or model.
    private static func localPublisher() async throws {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        let home = temporary.resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        func write(_ relative: String, _ text: String) throws {
            let file = home.appendingPathComponent(relative)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        let config = ["expected_source_id": "fixture", "data_dir": home.appendingPathComponent(".vchat/data").path,
                      "output_root": home.appendingPathComponent(".local/share/vchat-diary").path]
        typealias Publisher = JournalMaterialUpdater.Publisher
        func issue() -> Publisher.SetupIssue? {
            if case .failure(let reason) = Publisher.inspectInstallation(home: home) { return reason }
            return nil
        }
        precondition(issue() == .missingTool)
        let scripts = ".local/share/wechat-diary/scripts/"
        try write(scripts + "collect.py", "# fixture")
        precondition(issue() == .missingAccount)
        try write(".config/wechat-diary/config.json", String(decoding: try JSONEncoder().encode(config), as: UTF8.self))
        precondition(issue() == .incomplete)
        try write(scripts + "refresh_cached.py", "# fixture")
        try write(scripts + "collect.py", """
        import datetime, json, pathlib, sys
        assert sys.argv[1:3] == ['collect','--date'] and sys.argv[4:] == ['--timezone','Asia/Shanghai']
        day = sys.argv[3]
        batch = pathlib.Path(__file__).resolve().parents[2] / 'vchat-diary' / day / 'run-one'
        if batch.exists(): sys.exit(0)
        batch.mkdir(parents=True)
        receipt = dict(date=day, timezone='Asia/Shanghai', schema_version=1, pages=1, unique_messages=0,
                       snapshot_created_at=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                       source_identity=dict(id='fixture', verified=True), export_complete=True, reused_snapshot=False,
                       coverage=dict(all_snapshot_message_shards_counted=True))
        (batch / 'manifest.json').write_text(json.dumps(receipt))
        (batch / 'messages.json').write_text('[]')
        """)
        precondition(issue() == nil)
        let tool = try Publisher.discover(home: home)
        precondition(!fm.fileExists(atPath: tool.output.path), "检查安装不能运行更新工具")
        let date = Date.now.addingTimeInterval(-86400)
        let count = try await tool.run(date)
        precondition(count == 0 && tool.hasFreshBatch(date))
        precondition(!tool.hasFreshBatch(.now))
        precondition(JournalMaterialUpdater.Failure.classify(Data("WECHAT_SOURCE_NOT_FOUND".utf8)) == .folder)
        precondition(JournalMaterialUpdater.Failure.classify(Data("unknown diagnostic".utf8)) == .failed)
        do {
            _ = try await tool.run(date)
            preconditionFailure("不能把上次的素材当作刚更新的结果")
        } catch JournalMaterialUpdater.Failure.incomplete {}
        // A newer incomplete batch must not borrow the previous one's receipt.
        let folder = tool.output.appendingPathComponent(DiaryBrowser.key(date))
        let second = folder.appendingPathComponent("run-two")
        try fm.copyItem(at: folder.appendingPathComponent("run-one"), to: second)
        let file = second.appendingPathComponent("manifest.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        json["coverage"] = ["all_snapshot_message_shards_counted": false]
        json["snapshot_created_at"] = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(2))
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        precondition(!tool.hasFreshBatch(date))
        try write(scripts + "refresh_cached.py", "# revised fixture")
        let changed = try Publisher.discover(home: home)
        precondition(changed.approval != tool.approval)
        try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: home.appendingPathComponent(scripts + "collect.py").path)
        precondition(issue() == .incomplete)
        do {
            _ = try Publisher.discover(home: home)
            preconditionFailure("不能自动执行其他用户可写的工具")
        } catch JournalMaterialUpdater.Failure.changed {}
    }

    private static func exercise(supplied: URL?) async throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }
        let suite = "WeChatSubscriptionTest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = sandbox.appendingPathComponent("fresh-user", isDirectory: true)
        func stub(_ file: String) throws {
            let url = home.appendingPathComponent(file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("placeholder".utf8).write(to: url)
        }
        precondition(WeChatSubscription.initialRoot(in: defaults, home: home) == nil)
        precondition(WeChatSubscription.missingSourceHint(home: home).contains("没有找到按日导出"))
        try stub(".codex/skills/wechat-diary/SKILL.md")
        precondition(WeChatSubscription.missingSourceHint(home: home).contains("未找到本机账号配置"))
        try stub(".config/wechat-diary/config.json")
        precondition(WeChatSubscription.missingSourceHint(home: home).contains("未找到本机账号配置") == false)
        let suggested = home.appendingPathComponent(".local/share/vchat-diary", isDirectory: true)
        try fm.createDirectory(at: suggested, withIntermediateDirectories: true)
        precondition(WeChatSubscription.initialRoot(in: defaults, home: home)?.path == suggested.path)
        let pages = sandbox.appendingPathComponent("JournalPages")
        let journals = sandbox.appendingPathComponent("Journals")
        let root = supplied ?? sandbox.appendingPathComponent("按日导出", isDirectory: true)
        let first = "2026-12-08", second = "2026-12-09"
        let words = [first: "已经寄出测试样品", second: "已经确认测试样品收货"]
        let formatter = ISO8601DateFormatter()
        func date(_ stamp: String) -> Date { formatter.date(from: stamp + "+08:00")! }
        func publish(_ day: String, account: String = "fixture") throws {
            precondition(supplied == nil)
            let folder = root.appendingPathComponent(day + "/run-1", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let row: [String: Any] = [
                "kind": "message", "record_id": day, "account_id": account, "sender_id": account,
                "conversation_id": "peer", "conversation_kind": "contact-or-service", "conversation": "测试同事",
                "message_type": 1, "content_state": "text", "authored_by_self": true,
                "occurred_at": day + "T11:00:00+08:00", "text": words[day]!
            ]
            let manifest: [String: Any] = [
                "schema_version": 1, "source_identity": ["verified": true, "id": account] as [String: Any],
                "date": day, "timezone": "Asia/Shanghai", "export_complete": true, "reused_snapshot": false,
                "pages": 1, "unique_messages": 1,
                "snapshot_created_at": (day == first ? second : "2026-12-10") + "T00:15:00+08:00"
            ]
            try JSONSerialization.data(withJSONObject: [row]).write(to: folder.appendingPathComponent("messages.json"), options: .atomic)
            try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
        }

        var now = date(second + "T03:23:59")
        let minute = 3 * 60 + 24
        var reads = [String](), written = [String]()
        func restart() -> WeChatJournalSchedule {
            let documents = JournalDocumentStore(directory: pages)
            let store = WeChatJournalStore(directory: journals, documents: documents) { date in
                reads.append(WeChatJournalStore.dayKey(for: date))
                guard let binding = try WeChatSubscription.load(from: defaults) else {
                    preconditionFailure("取消订阅后不能读取微信")
                }
                return try binding.read(day: date)
            } writeEvents: { events in
                precondition(events.count == 1 && events[0].messages.count == 1)
                let fact = events[0], message = fact.messages[0]
                precondition(fact.source == .wechat && fact.section == .work && fact.minuteOfDay == 660)
                precondition(message.speaker == "我" && message.text == words[fact.day])
                written.append(fact.day)
                return [fact.item(text: message.text)]
            }
            return WeChatJournalSchedule(defaults: defaults, store: store, launchAgent: nil, now: { now },
                                         localJournalSourcesEnabled: true, refreshFeishu: { _ in
                preconditionFailure("绑定微信不应启用原本关闭的飞书")
            })
        }

        if supplied == nil { try publish(first) }
        let initial = restart()
        precondition(!initial.enabled)
        initial.setStartMinute(minute)
        initial.setSources(.feishu) // A saved choice while disabled is not an active channel.
        let binding = try WeChatSubscription.inspect(root: root, day: date(first + "T11:00:00"))
        try binding.commit(to: defaults)
        precondition(WeChatSubscription.initialRoot(in: defaults, home: home)?.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path)
        initial.includeWeChat()
        initial.sourceDidChange(days: [first])
        var schedule = restart()
        precondition(schedule.enabled && schedule.sources == .wechat && schedule.minuteOfDay == minute)
        var success = await schedule.processNextDay()
        precondition(!success && reads.isEmpty)
        now.addTimeInterval(1)
        success = await schedule.processNextDay()
        precondition(success && written == [first] && reads == [first])

        // No worker or launch agent runs in this test. Drive exactly the production
        // scheduler's due-day and retry logic, reopening its persisted state each day.
        schedule = restart()
        now = date("2026-12-10T03:24:00")
        success = await schedule.processNextDay()
        if supplied == nil {
            precondition(!success && written == [first])
            let retry = now.addingTimeInterval(900)
            precondition(schedule.retryDate(for: second) == retry)
            let pending = JournalDocumentStore(directory: pages).days[second]
            precondition(pending?.generation?.waitingForWeChat == true && pending?.items.isEmpty == true)
            try publish(second, account: "other")
            // An earlier day may be due for its periodic review. It must neither
            // run the writer twice nor bypass the retry delay for the new day.
            now = retry.addingTimeInterval(-1)
            _ = await schedule.processNextDay()
            precondition(reads.filter { $0 == second }.count == 1 && written == [first])
            now = retry
            success = await schedule.processNextDay()
            precondition(!success && written == [first] && schedule.retryDate(for: second) == now.addingTimeInterval(900))
            try publish(second)
            schedule = restart()
            now.addTimeInterval(900)
            success = await schedule.processNextDay()
        }
        precondition(success && written == [first, second] && schedule.retryDate(for: second) == nil)
        let saved = JournalDocumentStore(directory: pages).days
        for day in [first, second] {
            let page = saved[day]!
            let others = page.otherRecords ?? []
            let entries = page.items + others
            precondition(page.generation?.incomplete == false && entries.count == 1 && page.pending.isEmpty)
            precondition(entries[0].minuteOfDay == 660 && entries[0].text == words[day] && entries[0].section == .work)
            print("\(supplied == nil ? "内置" : "指定")合成导出 \(day) 11:00 · 正文 \(page.items.count) 条，其他记录 \(others.count) 条")
        }

        schedule.excludeWeChat()
        precondition(!restart().enabled)
        schedule.includeFeishu()
        schedule.includeWeChat()
        let both = restart()
        precondition(both.enabled && both.sources == .both && both.minuteOfDay == minute)
        both.excludeWeChat()
        WeChatSubscription.clear(from: defaults)
        precondition(WeChatSubscription.initialRoot(in: defaults, home: home) == nil)
        let disconnected = restart()
        let cleared = try WeChatSubscription.load(from: defaults)
        precondition(cleared == nil && disconnected.enabled && disconnected.sources == .feishu)
        precondition(disconnected.minuteOfDay == minute && JournalDocumentStore(directory: pages).days == saved)
        print("通过：微信订阅跨日恢复、时间和飞书选择保留、断开后保留日记。")
    }
}

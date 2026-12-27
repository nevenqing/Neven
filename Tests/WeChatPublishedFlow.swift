import CryptoKit
import Foundation
import SQLite3

/// Only the upstream publisher and the clock are simulated. Neither a CLI nor
/// personal account data, a launch agent or a model is used by these fixtures.
@MainActor
enum WeChatPublishedFlowTests {
    private static let first = "2026-12-08", second = "2026-12-09", third = "2026-12-10"
    private static func date(_ day: String, _ time: String) -> Date { ISO8601DateFormatter().date(from: "\(day)T\(time)+08:00")! }

    static func run() async throws {
        let original = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Shanghai")!
        defer { NSTimeZone.default = original }
        try await WorkspaceIntelligence.$provider.withValue(nil) {
            try await exercise()
        }
    }

    /// The outer smoke-test runner launches a separate process per phase.
    /// Never use the app's defaults, the real login's source or a live scheduler.
    static func runIsolated(phase: String, home: URL, suite: String) async throws {
        let fm = FileManager.default
        let root = home.resolvingSymlinksInPath().standardizedFileURL
        guard root.path.range(of: #"^/(private/)?tmp/neven-published-check\.[A-Za-z0-9_-]+(/|$)"#, options: .regularExpression) != nil,
              fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path == root.path,
              suite.hasPrefix("NevenPublishedTest."), suite.count > "NevenPublishedTest.".count,
              let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadNoPermission) }
        let control = root.appendingPathComponent(".vchat/data", isDirectory: true)
        let storage = root.appendingPathComponent(".local/share/vchat-snapshots", isDirectory: true)
        let pages = root.appendingPathComponent("JournalPages"), journals = root.appendingPathComponent("Journals")
        guard [control, storage, pages, journals].allSatisfy({ $0.resolvingSymlinksInPath().path == $0.path }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let original = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Shanghai")!
        defer { NSTimeZone.default = original }
        try await WorkspaceIntelligence.$provider.withValue(nil) {
            try await localFirst(phase: phase, root: root.appendingPathComponent("fresh-local"), suite: suite + ".local")
            let times = ["install": "00:30:00", "wait": "00:30:00", "publish": "00:44:59",
                         "verify": "00:45:00", "disconnect": "00:46:00"]
            guard let time = times[phase] else { throw CocoaError(.fileReadUnknown) }
            var now = date(phase == "install" ? second : third, time)
            WorkspaceConfiguration.prepareInstallation(hasLocalData: phase != "install", defaults: defaults)
            let store = WeChatJournalStore(directory: journals, documents: JournalDocumentStore(directory: pages))
            let schedule = WeChatJournalSchedule(defaults: defaults, store: store, launchAgent: nil,
                now: { now }, localJournalSourcesEnabled: true,
                refreshFeishu: { _ in preconditionFailure("本机微信测试不应读取飞书") })
            @MainActor func saved() -> [String: JournalDay] { JournalDocumentStore(directory: pages).days }
            if phase == "install" {
                precondition(!schedule.enabled && saved().isEmpty && !WeChatSubscription.hasBinding(in: defaults))
                precondition(!fm.fileExists(atPath: control.path))
                try publish(1, control: control, storage: storage)
                guard let suggested = WeChatSubscription.suggestedRoot(home: root),
                      suggested.resolvingSymlinksInPath().path == control.path else { throw CocoaError(.fileNoSuchFile) }
                let binding = try WeChatSubscription.inspectPublished(root: suggested, day: date(first, "12:00:00"), localOnly: true)
                precondition(binding.count == 1 && !schedule.enabled)
                try schedule.connectWeChat(binding, time: schedule.suggestedWeChatTime)
            }
            precondition(schedule.enabled && schedule.minuteOfDay == 30 && schedule.sources == .wechat)
            // Use a process-local search list for the production resolver. Only
            // the random test suite is ever written to, never standard defaults.
            guard Bundle.main.bundleIdentifier == nil,
                  let binding = try WeChatSubscription.load(from: defaults), binding.published, binding.localOnly,
                  WeChatSubscription.initialRoot(in: defaults, home: root)?.resolvingSymlinksInPath().path == control.path
            else { throw CocoaError(.fileReadNoPermission) }
            let processDefaults = UserDefaults.standard
            guard !WeChatSubscription.hasBinding(in: processDefaults) else { throw CocoaError(.fileWriteNoPermission) }
            precondition(defaults.synchronize())
            processDefaults.addSuite(named: suite)
            defer { processDefaults.removeSuite(named: suite) }
            guard try WeChatSubscription.load(from: processDefaults)?.fingerprint == binding.fingerprint,
                  WeChatSubscription.initialRoot(in: processDefaults, home: root)?.resolvingSymlinksInPath().path == control.path
            else { throw CocoaError(.fileReadNoPermission) }
            @MainActor func runWorker(day: String) async throws {
                schedule.start()
                for _ in 0..<250 {
                    if !store.isWorking, store.statusDay == day, schedule.retryDate(for: day) == nil,
                       store.documents?.days[day]?.generation?.incomplete == false { return }
                    try await Task.sleep(for: .milliseconds(20))
                }
                throw CocoaError(.fileReadUnknown)
            }
            let retry = date(third, "00:45:00")
            switch phase {
            case "install":
                try await runWorker(day: first)
                let day = saved()[first]!
                let items = day.items + (day.otherRecords ?? [])
                precondition(items.count == 1 && items[0].sentence.contains("样品"))
                print("首次发现并确认合成来源，00:30 保存首日私聊 1 条。")
            case "wait":
                let done = await schedule.processNextDay()
                precondition(!done && schedule.retryDate(for: second) == retry)
                precondition(saved()[second]?.generation?.waitingForWeChat == true)
                _ = await schedule.processNextDay() // clear the periodic recheck for day one
                print("第二天 00:30 旧快照未覆盖目标日期，等待 00:45 重试。")
            case "publish":
                try publish(2, control: control, storage: storage)
                let done = await schedule.processNextDay()
                precondition(!done && schedule.retryDate(for: second) == retry && saved()[second]?.items.isEmpty == true)
                print("已模拟发布第二份快照，重试前没有提前写入。")
            case "verify":
                try await runWorker(day: second)
                precondition(schedule.retryDate(for: second) == nil && saved().count == 2)
                checkSecondDay(saved()[second]!)
                print("00:45 原绑定自动补读，新增 10:25 私聊工作、19:05 群聊生活各 1 条。")
            case "disconnect":
                let before = saved()
                checkSecondDay(before[second]!)
                schedule.sourceDidChange(days: [second])
                now.addTimeInterval(121)
                let done = await schedule.processNextDay()
                precondition(done && before == saved())
                schedule.disconnectWeChat()
                precondition(!schedule.enabled && WeChatSubscription.disconnected(in: defaults))
                precondition(WeChatSubscription.initialRoot(in: defaults, home: root) == nil && before == saved())
                defaults.removePersistentDomain(forName: suite)
                print("重启复查无重复，断开后停止读取并保留两天的日记。")
            default: preconditionFailure()
            }
            precondition(defaults.synchronize())
        }
    }

    /// Five fresh processes, a real capture store and real persisted diary
    /// pages. No system launch agent, cloud account or chat transport.
    private static func localFirst(phase: String, root: URL, suite: String) async throws {
        let defaults = UserDefaults(suiteName: suite)!
        let file = root.appendingPathComponent("captures.json")
        let pages = root.appendingPathComponent("JournalPages")
        let ticks = ["install": "11:00:00", "wait": "00:30:00", "publish": "06:45:00",
                     "verify": "07:30:00", "disconnect": "08:00:00"]
        let now = date(phase == "install" ? second : third, ticks[phase]!)
        let existed = FileManager.default.fileExists(atPath: file.path)
        precondition(existed == (phase != "install"))
        WorkspaceConfiguration.prepareInstallation(hasLocalData: existed, defaults: defaults)
        let captures = CaptureStore(fileURL: file)
        let documents = JournalDocumentStore(directory: pages)
        documents.localRecords = { captures.readableRecords }
        let store = WeChatJournalStore(directory: root.appendingPathComponent("Journals"),
            documents: documents, loadDay: { _ in preconditionFailure("仅本机不应读微信") },
            writeEvents: { _ in preconditionFailure("仅本机不应调用模型") })
        let schedule = WeChatJournalSchedule(defaults: defaults, store: store, now: { now },
            maintainFeishu: { preconditionFailure("仅本机不应续期飞书") },
            readCalendar: { _, _ in preconditionFailure("仅本机不应读取飞书日历") },
            notify: { _, _ in preconditionFailure("完整日记不应告警") },
            refreshFeishu: { _ in preconditionFailure("仅本机不应读飞书") })
        precondition(schedule.allowsChatSources && schedule.sources == .local && schedule.minuteOfDay == 30)
        precondition(!schedule.updatesWeChatLocally && JournalModelAccess.active(in: defaults) == nil)
        if phase == "install" {
            precondition(!schedule.enabled && captures.records.isEmpty && documents.days.isEmpty)
            // An optional calendar choice arriving from a phone grants no
            // permission to fetch external data in local-only mode.
            defaults.set(try JSONEncoder().encode(DiaryCalendarChoice(provider: .feishu)), forKey: DiaryCalendarChoice.key)
            captures.add("笔记验收", capturedAt: date(first, "09:00:00"), kindOverride: .thought)
            captures.add("检查交付", capturedAt: date(first, "11:00:00"), kindOverride: .task)
            let done = try await schedule.enableAndRunYesterday(grant: nil)
            precondition(done && documents.days[first]?.items.count == 2)
            documents.edit(first) {
                $0.items[0].text = "用户改写"
                $0.items.removeLast()
            }
            captures.add("手表验收", capturedAt: date(second, "11:00:00"), kindOverride: .thought, origin: .watchVoice)
            captures.add("https://example.com", capturedAt: date(second, "17:55:00"), kindOverride: .article)
        } else {
            precondition(schedule.enabled && captures.records.count == 4)
            await schedule.processWorkerTick()
            let latest = JournalDocumentStore(directory: pages).days[second]
            precondition(latest?.generation?.incomplete == false && latest?.items.count == 2)
            precondition(latest?.items.allSatisfy { $0.evidence.first?.localOnly == true } == true)
            precondition(schedule.retryDate(for: second) == nil)
        }
        let original = JournalDocumentStore(directory: pages).days[first]
        precondition(original?.items.map(\.text) == ["用户改写"] && original?.pending.isEmpty == true)
        precondition(defaults.synchronize())
        if phase == "disconnect" {
            let bytes = defaults.data(forKey: "journal.wechat.dailySchedule.v1")!
            let state = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            let check = state["morningReview"] as! [String: Any]
            precondition(check["day"] as? String == second && check["minute"] as? Int == 480)
            precondition((check["missing"] as? [String])?.isEmpty == true)
            schedule.setEnabled(false)
            defaults.removePersistentDomain(forName: suite)
            print("全新目录仅本机通过：笔记、任务首跑落盘，跨进程次日 00:30 收入手表和收藏，08:00 复核完整，保留手改与删除。")
        }
    }

    private static func exercise() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let suite = "WeChatPublishedFlow." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let control = home.appendingPathComponent(".vchat/data", isDirectory: true)
        let pages = home.appendingPathComponent("JournalPages"), journals = home.appendingPathComponent("Journals")
        var now = date(second, "00:29:59")

        var reads = [String]()
        func restart() -> WeChatJournalSchedule {
            let store = WeChatJournalStore(directory: journals, documents: JournalDocumentStore(directory: pages),
                loadDay: { day in
                    reads.append(WeChatJournalStore.dayKey(for: day))
                    guard let binding = try WeChatSubscription.load(from: defaults) else {
                        preconditionFailure("未确认来源时不应读取")
                    }
                    let result = try binding.read(day: day)
                    precondition(result.localOnly && !result.needsSourceRefresh)
                    return result
                })
            return WeChatJournalSchedule(defaults: defaults, store: store, launchAgent: nil, now: { now },
                                         localJournalSourcesEnabled: true, refreshFeishu: { _ in
                preconditionFailure("新用户单独连接微信时不应启动飞书")
            })
        }

        precondition(WeChatSubscription.suggestedRoot(home: home) == nil && !restart().enabled)
        // A standalone binary or a historical folder is not proof that
        // yesterday was published, even if an older copy is still present.
        try fm.createDirectory(at: control, withIntermediateDirectories: true)
        precondition(WeChatSubscription.suggestedRoot(home: home) == nil)
        try fm.createDirectory(at: control.appendingPathComponent("decrypted/message"), withIntermediateDirectories: true)
        precondition(WeChatSubscription.suggestedRoot(home: home) == nil)
        precondition((try? WeChatSubscription.inspectPublished(root: control, day: date(first, "12:00:00"), localOnly: true)) == nil)
        try publish(1, control: control)
        let suggested = WeChatSubscription.suggestedRoot(home: home)
        precondition(suggested?.resolvingSymlinksInPath().path == control.resolvingSymlinksInPath().path)
        let binding = try WeChatSubscription.inspectPublished(root: control, day: date(first, "12:00:00"), localOnly: true)
        precondition(binding.published && binding.localOnly && binding.count == 1)
        precondition(binding.publishedAt == date(second, "00:15:00"))
        precondition(!WeChatSubscription.hasBinding(in: defaults) && !restart().enabled)
        var schedule = restart()
        try schedule.connectWeChat(binding, time: schedule.suggestedWeChatTime)
        schedule = restart()
        precondition(schedule.enabled && schedule.minuteOfDay == 30 && schedule.sources == .wechat)
        var done = await schedule.processNextDay()
        precondition(!done && reads.isEmpty)
        now.addTimeInterval(1)
        done = await schedule.processNextDay()
        precondition(done && reads == [first])
        let initial = JournalDocumentStore(directory: pages).days[first]!
        let firstEntries = initial.items + (initial.otherRecords ?? [])
        precondition(firstEntries.count == 1 && firstEntries[0].sentence.contains("样品"))
        precondition(firstEntries[0].section == .work && firstEntries[0].minuteOfDay == 9 * 60 + 10)

        // The producer has not yet published day two. The old generation is
        // still readable for day one but cannot certify a quiet day two.
        now = date(third, "00:30:00")
        schedule = restart()
        done = await schedule.processNextDay()
        precondition(!done && schedule.retryDate(for: second) == now.addingTimeInterval(900))
        let pending = JournalDocumentStore(directory: pages).days[second]!
        precondition(pending.generation?.waitingForWeChat == true && pending.items.isEmpty)
        // Let a periodic review of day one finish without postponing the retry.
        _ = await schedule.processNextDay()
        try publish(2, control: control, account: "other")
        now.addTimeInterval(899)
        _ = await schedule.processNextDay()
        precondition(reads.filter { $0 == second }.count == 1)
        now.addTimeInterval(1)
        done = await schedule.processNextDay()
        precondition(!done && schedule.retryDate(for: second) == now.addingTimeInterval(900))
        precondition(JournalDocumentStore(directory: pages).days[second] == pending)
        try publish(3, control: control, verified: false)
        precondition((try? binding.read(day: date(second, "12:00:00"))) == nil)

        try publish(4, control: control)
        schedule = restart()
        now.addTimeInterval(900)
        done = await schedule.processNextDay()
        precondition(done && schedule.retryDate(for: second) == nil)
        let saved = JournalDocumentStore(directory: pages).days
        precondition(saved[first] == initial && saved.count == 2)
        checkSecondDay(saved[second]!)
        schedule.sourceDidChange(days: [second])
        now.addTimeInterval(121)
        done = await schedule.processNextDay()
        precondition(done && JournalDocumentStore(directory: pages).days == saved)
        schedule.disconnectWeChat()
        schedule = restart()
        let before = reads.count
        now.addTimeInterval(86400)
        done = await schedule.processNextDay()
        precondition(!done && !schedule.enabled && reads.count == before)
        precondition(WeChatSubscription.initialRoot(in: defaults, home: home) == nil)
        precondition(JournalDocumentStore(directory: pages).days == saved)
        // Only a group chat arrives on day two. A single private conversation
        // during onboarding is insufficient, and must never be treated as proof.
        try publish(5, control: control, groupOnly: true)
        let partial = try binding.read(day: date(second, "12:00:00"))
        precondition(partial.unresolvedGroups && partial.needsSourceRefresh)
        precondition(!JournalSourceProbe.interpret(partial).ready)
        precondition(partial.messages.allSatisfy { $0.isSelf == nil })
        try publish(6, control: control, groupOnly: true, seedOwner: true)
        let approved = try WeChatSubscription.inspectPublished(root: control, day: date(first, "00:00:00"), localOnly: true)
        try publish(7, control: control, groupOnly: true, seedOwner: true)
        let group = try approved.read(day: date(second, "12:00:00"))
        precondition(!group.unresolvedGroups && !group.needsSourceRefresh)
        precondition(group.messages.count == 1 && group.messages[0].isGroup && group.messages[0].isSelf == true)
        let empty = try approved.read(day: date("2026-12-07", "12:00:00"))
        precondition(empty.messages.isEmpty && !empty.needsSourceRefresh)
        print("通过：群聊身份未确认时提示跳过，确认后跨日沿用，静默日无虚构记录。")
        print("通过：合成快照跨日读取，首日 1 条、次日私聊和群聊各 1 条，旧快照等待、换号拦截、延迟补读、重启去重与断开。")
    }

    private static func checkSecondDay(_ next: JournalDay) {
        let entries = JournalItem.chronological(next.items + (next.otherRecords ?? []))
        precondition(next.generation?.incomplete == false && entries.count == 2 && next.pending.isEmpty)
        precondition(entries.flatMap(\.evidence).allSatisfy { $0.localOnly == true && $0.source == .wechat })
        precondition(entries[0].section == .work && entries[0].minuteOfDay == 10 * 60 + 25)
        precondition(entries[0].sentence.contains("合同") && entries[0].evidence.first?.isGroup == false)
        precondition(entries[1].section == .life && entries[1].minuteOfDay == 19 * 60 + 5)
        precondition(entries[1].sentence.contains("生日") && entries[1].evidence.first?.isGroup == true)
    }

    // Publish the new generation last so a reader never sees a half-built
    // fixture. No next-day message is needed to show that a day has closed.
    static func publish(_ number: Int, control: URL, account: String = "fixture", verified: Bool = true,
                        storage: URL? = nil, groupOnly: Bool = false, seedOwner: Bool = false) throws {
        let fm = FileManager.default
        let id = String(format: "%032x", number)
        try fm.createDirectory(at: control, withIntermediateDirectories: true)
        let root = (storage ?? control.appendingPathComponent("vchat-snapshots")).appendingPathComponent(id)
        let messages = root.appendingPathComponent("decrypted/message")
        try fm.createDirectory(at: messages, withIntermediateDirectories: true)
        let shard = messages.appendingPathComponent("message_0.db")
        try makeShard(at: shard, start: date(first, "00:00:00"), includeTomorrow: number > 1,
                      groupOnly: groupOnly, seedOwner: seedOwner)
        let size = try shard.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        let key = "message/message_0.db"
        let info: [String: Any] = [
            "version": 1, "snapshot_id": id, "snapshot_root": storage?.path ?? "vchat-snapshots",
            "created_at": ISO8601DateFormatter().string(from: date(number == 1 ? second : third, "00:15:00")),
            "source_identity": ["id": "wechat-local-source:" + account, "verified": verified, "snapshot_id": id] as [String: Any],
            "state": "complete", "output_relative": id + "/decrypted",
            "source_files": [key: [0, size, 0, 0]], "outputs": [key: [0, size, 0, 0]],
            "coverage": ["source_databases": 1, "successful_databases": 1, "local_source_complete": true,
                         "upstream_sync_complete": false, "missing_keys": [String](), "failed": [String: String]()] as [String: Any]
        ]
        let receipt = try JSONSerialization.data(withJSONObject: info, options: [.sortedKeys])
        try receipt.write(to: root.appendingPathComponent("receipt.json"), options: .atomic)
        try receipt.write(to: control.appendingPathComponent("vchat-snapshot.json"), options: .atomic)
    }

    private static func makeShard(at url: URL, start: Date, includeTomorrow: Bool,
                                  groupOnly: Bool, seedOwner: Bool) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        func exec(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        }
        func table(_ chat: String) -> String {
            "Msg_" + Insecure.MD5.hash(data: Data(chat.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        try exec("CREATE TABLE Name2Id(user_name TEXT); INSERT INTO Name2Id VALUES ('owner'),('peerA'),('peerB'),('family@chatroom')")
        for chat in ["peerA", "peerB", "family@chatroom"] {
            try exec("CREATE TABLE \(table(chat))(create_time INTEGER,real_sender_id INTEGER,message_content TEXT,local_type INTEGER)")
        }
        let seconds = Int(start.timeIntervalSince1970)
        try exec("INSERT INTO \(table("peerA")) VALUES (\(seconds + 9 * 3600 + 10 * 60),1,'已经寄出客户样品',1)")
        if seedOwner { try exec("INSERT INTO \(table("peerB")) VALUES (\(seconds + 10 * 3600),1,'收到',1)") }
        if includeTomorrow {
            let day = seconds + 86400
            if !groupOnly {
                try exec("INSERT INTO \(table("peerA")) VALUES (\(day + 10 * 3600 + 25 * 60),1,'已签订采购合同',1)")
                // A second independent direct chat disambiguates the group sender.
                try exec("INSERT INTO \(table("peerB")) VALUES (\(day + 11 * 3600),1,'谢谢',1)")
            }
            try exec("INSERT INTO \(table("family@chatroom")) VALUES (\(day + 19 * 3600 + 5 * 60),1,'已约好为妈妈庆祝生日吃晚饭',1)")
        }
    }
}

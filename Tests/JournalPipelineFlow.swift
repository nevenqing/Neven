import Foundation

/// No launch agent, local account, database, external executable or model.
@main
@MainActor
struct JournalPipelineFlowTest {
    private actor FixtureProvider: WorkspaceContentProvider {
        nonisolated let name = "日记测试"
        private var wechat = 0, feishu = 0
        var calls: [Int] { [wechat, feishu] }

        func response(for request: WorkspaceAnalysisRequest) async throws -> Data {
            switch request.purpose {
            case .journal:
                precondition(request.prompt.contains("微信原文"))
                wechat += 1
                if wechat == 1 { throw WorkspaceIntelligenceError.unavailable }
                return Data(#"{"sentences":[{"id":0,"text":"我确认了收货。"}]}"#.utf8)
            case .journalFeishuSummary:
                precondition(request.prompt.contains("飞书原文"))
                feishu += 1
                if feishu == 1 { throw WorkspaceIntelligenceError.failed }
                if feishu == 2 { return Data(#"{"sentences":[{"id":999,"text":"无效引用"}]}"#.utf8) }
                return Data(#"{"sentences":[{"id":0,"text":"核对版本。"}]}"#.utf8)
            default: preconditionFailure("定时日记不能发起其他类型的 AI 调用")
            }
        }
    }

    private static let day = "2024-09-10"
    private static let morning = ISO8601DateFormatter().date(from: "2024-09-11T08:00:00+08:00")!
    private static let document = URL(string: "https://example.feishu.cn/docx/fixture")!

    static func main() async throws {
        let empty = WeChatJournalSourceDay(messages: [], latest: nil, coverage: "完整")
        precondition(JournalSourceProbe.interpret(empty).ready)
        let message = WeChatJournalMessage(time: morning, chat: "测试", speaker: "甲", isSelf: true, text: "测试")
        let incomplete = WeChatJournalSourceDay(messages: [message], latest: morning,
                                                 coverage: "部分", needsSourceRefresh: true)
        precondition(!JournalSourceProbe.interpret(incomplete).ready)
        let invalid = try await JournalSourceProbe.feishu(morning, document: "https://example.invalid/docx/fixture")
        precondition(!invalid.ready)
        NSTimeZone.default = TimeZone(identifier: "Asia/Shanghai")!
        #if NEVEN_STANDALONE
        precondition(WorkspaceIntelligence.provider is SelectedContentProvider && !WorkspaceConfiguration.current.localJournalSourcesEnabled)
        precondition(NevenStorage.folder != "SuishouInbox")
        #else
        precondition(WorkspaceIntelligence.provider != nil && WorkspaceConfiguration.current.localJournalSourcesEnabled)
        precondition(NevenStorage.folder == "SuishouInbox")
        #endif
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "JournalPipeline." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = try JSONDecoder().decode(CaptureBrowseCatalog.DiaryStatus.self, from: Data(
            #"{"waitingForWeChat":true,"waitingForFeishu":false,"latestWeChatDay":"2024-09-09"}"#.utf8))
        precondition(old.detail == "微信待补全 · 微信记录截至 2024-09-09")
        try await JournalMorningFlow.run(root)
        try await verifyServiceConsent(root)
        let provider = FixtureProvider()
        try await WorkspaceIntelligence.$provider.withValue(provider) {
            try await verifyAnalysis(root, defaults, provider)
        }
        try await WorkspaceIntelligence.$provider.withValue(nil) {
            try await verifyWriteRecovery(root, defaults)
            try await verifyDocument(root, defaults)
            try await verifyLocalOnly(root, defaults)
        }
        print("通过：来源与 AI 失败分离、重试只读未完成来源、飞书核验降级、本机日记与个人定时设置隔离。")
    }

    private static func verifyServiceConsent(_ root: URL) async throws {
        let suite = "JournalApproval." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = CaptureModelService.Client(vault: .init(read: { _ in nil }, write: { _, _ in }),
                                                 suite: suite) { request in
            let data = try JSONSerialization.data(withJSONObject: [
                "choices": [["message": ["content": #"{"ok":true}"#]]]
            ])
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        func configure() async throws -> CaptureModelConfig {
            let verified = try await service.verify(.init(provider: .deepSeek), apiKey: UUID().uuidString)
            let value = try await service.save(verified)
            CaptureModelPreferences.select(value, in: defaults)
            return value
        }

        var now = morning
        let pages = JournalDocumentStore(directory: root.appendingPathComponent("approvalPages")) { _ in
            ([.init(time: "09:30", source: "我发送 测试群", text: "飞书版本已经完成核对", url: document)], "完整")
        }
        let store = WeChatJournalStore(directory: root.appendingPathComponent("approvalStore"),
                                       documents: pages, loadDay: { date in
            let row = WeChatJournalMessage(time: date.addingTimeInterval(3600), chat: "客户",
                                           speaker: "我", isSelf: true, text: "微信确认订单交付")
            return .init(messages: [row], latest: row.time, coverage: "完整")
        })
        let schedule = WeChatJournalSchedule(defaults: defaults, store: store, now: { now },
                                             localJournalSourcesEnabled: true)
        schedule.setSources(.both)
        schedule.setEnabled(true)
        let config = try await configure()
        let request = schedule.journalRequest(for: config)
        let api = SelectedContentProvider(selection: { journal in
            AIContentService.selected(journal: journal, in: UserDefaults(suiteName: suite)!)
        }, complete: { destination, system, prompt in
            precondition(CaptureModelService.unattended)
            precondition(destination == config && system.contains("sentences"))
            if prompt.contains("飞书版本已经完成核对") { throw CaptureModelService.Failure.timeout }
            precondition(prompt.contains("微信确认订单交付"))
            return #"{"sentences":[{"id":0,"text":"我确认了订单交付。"}]}"#
        })
        try await WorkspaceIntelligence.$provider.withValue(api) {
            // Saving an API connection never opts a journal into that service.
            precondition(!api.canWriteJournal && AIContentService.selected(in: defaults).config == config)
            let row = FeishuDailySource.Row(time: "13:30", source: "仅日程安排", text: "复盘", url: document)
            let plan = FeishuDailySource.plan([row], day: day)
            let local = try await JournalEventWriter.write(plan, purpose: .journalFeishuSummary)
            precondition(local.first?.text == "日程安排「复盘」。" && local.first?.evidence.first?.localOnly == true)
            try schedule.authorizeJournal(request)
            precondition(api.canWriteJournal && JournalModelAccess.active(in: defaults) == request)
            var done = await schedule.processNextDay()
            precondition(!CaptureModelService.unattended)
            precondition(!done && pages.days[day]?.generation?.feishuStage == .analysis)
            precondition(pages.days[day]?.items.first?.text == "我确认了订单交付。")

            // Even revalidating the exact same model changes its approval.
            let replacement = try await configure()
            precondition(config != replacement && !api.canWriteJournal)
            do {
                try schedule.authorizeJournal(request)
                preconditionFailure("stale authorization must not carry over")
            } catch CaptureModelService.Failure.changed {}
            try schedule.authorizeJournal(schedule.journalRequest(for: replacement))
            precondition(api.canWriteJournal)
            now.addTimeInterval(900)
            done = await schedule.processNextDay()
            precondition(done && pages.days[day]?.items.count == 2)
            let last = pages.days[day]?.items.last
            precondition(last?.evidence.first?.localOnly == true && last?.text == "我发了「飞书版本已经完成核对」。")
            schedule.setSources(.feishu)
            precondition(!api.canWriteJournal)
            try schedule.authorizeJournal(schedule.journalRequest(for: replacement))
            schedule.setEnabled(false)
            precondition(!api.canWriteJournal)
        }
        print("通过：日记 API 独立授权、双来源分流、无授权本机摘录、旧任务重试隔离及关闭时撤销。")
    }

    private static func verifyAnalysis(_ root: URL, _ defaults: UserDefaults, _ provider: FixtureProvider) async throws {
        var now = morning
        var wechatReads = 0, feishuReads = 0
        let pages = root.appendingPathComponent("pages")
        let journals = root.appendingPathComponent("summaries")
        func scheduler() -> WeChatJournalSchedule {
            let documents = JournalDocumentStore(directory: pages) { key in
                precondition(key == day)
                feishuReads += 1
                return ([.init(time: "10:10", source: "我发送", text: "飞书原文：已经完成版本核对", url: document)], "完整")
            }
            let store = WeChatJournalStore(directory: journals, documents: documents, loadDay: { date in
                wechatReads += 1
                let message = WeChatJournalMessage(time: date.addingTimeInterval(9 * 3600), chat: "同事",
                                                    speaker: "我", isSelf: true, text: "微信原文：确认收货")
                return .init(messages: [message], latest: message.time, coverage: "完整")
            })
            return WeChatJournalSchedule(defaults: defaults, store: store, now: { now }, localJournalSourcesEnabled: true)
        }
        func page() -> JournalDay { JournalDocumentStore(directory: pages).days[day]! }
        var schedule = scheduler()
        let priorMinute = schedule.minuteOfDay
        schedule.includeFeishu()
        precondition(schedule.enabled && schedule.sources == .feishu)
        schedule.excludeFeishu()
        precondition(!schedule.enabled)
        schedule.setSources(.wechat)
        schedule.setEnabled(true)
        schedule.includeFeishu()
        precondition(schedule.minuteOfDay == priorMinute && schedule.sources == .both)
        schedule.excludeFeishu()
        precondition(schedule.enabled && schedule.sources == .wechat)
        schedule.includeFeishu()
        let progress = defaults.data(forKey: "journal.wechat.dailySchedule.v1")
        schedule.includeFeishu()
        precondition(progress != nil && progress == defaults.data(forKey: "journal.wechat.dailySchedule.v1"))
        var done = await schedule.processNextDay()
        precondition(!done && page().visibleStatus?.detail == "微信和飞书待 AI 整理")
        precondition(page().directFeishuKeys == nil && page().items.isEmpty)
        let payload = try String(contentsOf: pages.appendingPathComponent(day + ".json"), encoding: .utf8)
        precondition(!payload.contains("微信原文") && !payload.contains("飞书原文"))
        precondition(!FileManager.default.fileExists(atPath: journals.appendingPathComponent(day + ".json").path))
        now.addTimeInterval(900)
        done = await schedule.processNextDay()
        precondition(!done && page().visibleStatus?.label == "飞书待 AI 整理" && page().items.count == 1)
        precondition(schedule.retryDate(for: day) == now.addingTimeInterval(900))
        let edited = JournalDocumentStore(directory: pages)
        edited.edit(day) { $0.items[0].text = "已人工修订。" }
        // Restart while the successful source is cached and a sibling is awaiting AI.
        schedule = scheduler()
        now.addTimeInterval(900)
        done = await schedule.processNextDay()
        precondition(done && page().visibleStatus == nil && schedule.retryDate(for: day) == nil)
        precondition(page().items.map(\.text) == ["已人工修订。", "核对版本。"])
        precondition(wechatReads == 2 && feishuReads == 3)
        schedule.sourceDidChange(days: [day])
        now.addTimeInterval(120)
        done = await schedule.processNextDay()
        let calls = await provider.calls
        precondition(done && page().items.count == 2 && calls == [2, 3])
        schedule.setEnabled(false)
    }

    private static func verifyWriteRecovery(_ root: URL, _ defaults: UserDefaults) async throws {
        var now = morning
        var reads = 0
        let documents = JournalDocumentStore(directory: root.appendingPathComponent("late")) { _ in
            reads += 1
            return ([], "已核对")
        }
        let blocked = root.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        let store = WeChatJournalStore(directory: blocked, documents: documents, readArchive: false) { date in
            let row = WeChatJournalMessage(time: date, chat: "同事", speaker: "我", isSelf: true, text: "测试原文：确认交付时间")
            return .init(messages: [row], latest: row.time, coverage: "完整")
        } writeEvents: { events in events.map { $0.item(text: "确认交付时间。") } }
        let schedule = WeChatJournalSchedule(defaults: defaults, store: store, now: { now }, localJournalSourcesEnabled: true)
        schedule.setSources(.both)
        schedule.setEnabled(true)
        var done = await schedule.processNextDay()
        precondition(!done && documents.days[day]?.visibleStatus?.label == "微信待保存")
        try FileManager.default.removeItem(at: blocked)
        now.addTimeInterval(900)
        done = await schedule.processNextDay()
        precondition(done && reads == 1 && documents.days[day]?.items.count == 1)
        schedule.setEnabled(false)
    }

    private static func verifyDocument(_ root: URL, _ defaults: UserDefaults) async throws {
        var now = morning
        var reviews = 0
        defaults.set(document.absoluteString, forKey: WeChatJournalSchedule.documentKey)
        let pipeline = JournalDocumentStore.FeishuPipeline(document: { _ in
            "# \(day)\n## 工作\n- 确认了发版。"
        }, verify: { items, _ in
            reviews += 1
            if reviews == 1 { return .init(items: items, needsAnalysis: true) }
            var timed = items
            timed[0].minuteOfDay = 560
            return .init(items: timed)
        })
        let documents = JournalDocumentStore(directory: root.appendingPathComponent("verified"), feishu: pipeline) { _ in
            preconditionFailure("时间核验失败不应触发额外的消息和日程扫描")
        }
        let store = WeChatJournalStore(directory: root, documents: documents, readArchive: false, loadDay: { _ in
            preconditionFailure("仅选飞书时不应读取微信")
        })
        let schedule = WeChatJournalSchedule(defaults: defaults, store: store, now: { now }, localJournalSourcesEnabled: true)
        schedule.setSources(.feishu)
        schedule.setEnabled(true)
        var done = await schedule.processNextDay()
        precondition(!done && documents.days[day]?.visibleStatus?.label == "飞书待 AI 整理")
        precondition(documents.days[day]?.items.count == 1 && documents.days[day]?.items.first?.minuteOfDay == nil)
        now.addTimeInterval(900)
        done = await schedule.processNextDay()
        precondition(done && reviews == 2 && documents.days[day]?.items.count == 1)
        precondition(documents.days[day]?.items.first?.minuteOfDay == 560)
        schedule.setStartMinute(32)
    }

    private static func verifyLocalOnly(_ root: URL, _ defaults: UserDefaults) async throws {
        let documents = JournalDocumentStore(directory: root.appendingPathComponent("local")) { _ in
            preconditionFailure("本机模式不能读取飞书")
        }
        var reads = 0
        documents.localRecords = { reads += 1; return [] }
        let store = WeChatJournalStore(directory: root, documents: documents, readArchive: false) { _ in
            preconditionFailure("本机模式不能读取微信")
        } writeEvents: { _ in preconditionFailure("本机时间线不应调用 AI") }
        #if NEVEN_STANDALONE
        let local = WeChatJournalSchedule(defaults: defaults, store: store, now: { morning })
        #else
        let local = WeChatJournalSchedule(defaults: defaults, store: store, now: { morning }, localJournalSourcesEnabled: false)
        #endif
        precondition(local.sources == .local && !local.enabled)
        local.setSources(.both)
        local.setStartMinute(75)
        local.setEnabled(true)
        let done = await local.processNextDay()
        precondition(done && local.sources == .local && reads == 1 && documents.days[day]?.visibleStatus?.incomplete == false)
        local.setEnabled(false)
        let personal = WeChatJournalSchedule(defaults: defaults, store: store, now: { morning },
                                             localJournalSourcesEnabled: true)
        precondition(personal.enabled && personal.sources == .feishu && personal.minuteOfDay == 32)
    }
}

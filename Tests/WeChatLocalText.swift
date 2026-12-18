import Foundation

@MainActor
enum WeChatLocalTextTests {
    private struct RemoteWriter: WorkspaceContentProvider {
        let name = "测试用模拟整理"
        func response(for request: WorkspaceAnalysisRequest) async throws -> Data {
            precondition(request.prompt.contains("飞书远程样例"))
            precondition(!request.prompt.contains("本机样例") && !request.prompt.contains("混合样例"))
            return Data(#"{"sentences":[{"id":0,"text":"只合并其他来源。"}]}"#.utf8)
        }
    }

    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let day = "2026-12-08"
        let date = ISO8601DateFormatter().date(from: day + "T08:00:00+08:00")!
        let pages = directory.appendingPathComponent("pages")
        func message(_ minute: Int, chat: String = "客户", mine: Bool = true, text: String) -> WeChatJournalMessage {
            WeChatJournalMessage(time: date.addingTimeInterval(TimeInterval(minute * 60)), chat: chat,
                                 speaker: mine ? "我" : "对方", isSelf: mine, text: text, conversationID: chat)
        }
        let initial = [
            message(0, text: "工单号 ABC-123456，本机样例已完成测试。\nhttps://example.org/secret"),
            message(2, mine: false, text: "我明天下午再验收，电话 138 0000 0000。"),
            message(4, text: "测试密码是隐私字段"),
            message(60, text: "工单号 ABC-123456，验收已通过。"),
            message(90, chat: "小区", mine: false, text: "麻烦你明晚过来取快递。")
        ]
        func load(_ messages: [WeChatJournalMessage], local: Bool) -> WeChatJournalStore {
            WeChatJournalStore(directory: directory.appendingPathComponent("journals"),
                documents: JournalDocumentStore(directory: pages), loadDay: { _ in
                    var source = WeChatJournalSourceDay(messages: messages, latest: messages.last?.time, coverage: "")
                    source.localOnly = local
                    return source
                })
        }

        let grouped = try await WorkspaceIntelligence.$provider.withValue(nil) {
            let store = load(initial, local: true)
            let status = await store.generate(for: date, now: date)
            precondition(status == .ready && store.entries.count == 1)
            let originals = store.entries[0].items
            precondition(originals.map(\.minuteOfDay) == [480, 540, 570])
            precondition(originals.map(\.section) == [.work, .work, .life])
            precondition(originals[0].text.contains("我发了「工单号") && originals[0].text.contains("对方发来「我明天下午"))
            precondition(!originals[0].text.contains("隐私字段") && !originals[0].text.contains("138") &&
                         !originals[0].text.contains("example.org") && !originals[0].text.contains("\n"))
            precondition(originals[2].text.hasPrefix("对方发来「麻烦你"))
            var page = JournalDocumentStore(directory: pages).days[day]!
            let groups = page.items.filter(\.needsDigestSentence)
            precondition(groups.count == 1 && groups[0].evidence.allSatisfy { $0.localOnly == true })
            let result = try await JournalEventWriter.combine(groups)
            page.applyDigestSentences(result, originals: groups)
            precondition(page.items[0].digestText == originals[1].text && !page.items[0].needsDigestSentence)

            // An account can reconnect with AI enabled while a delayed reply
            // extends local messages from earlier on the same day.
            let later = load(initial + [message(65, text: "验收结果我已交给团队。")], local: false)
            let repeated = await later.generate(for: date, now: date)
            precondition(repeated == .ready && later.entries.first?.items.map(\.id) == originals.map(\.id))
            precondition(later.entries[0].items[1].text.contains("交给团队"))
            return groups[0]
        }

        var mixed = grouped
        mixed.evidence.append(JournalEvidence(source: .feishu, title: "", text: "混合样例", links: []))
        let remote = JournalItem(section: .work, evidence: [.init(source: .feishu, title: "", text: "飞书远程样例", links: [])])
        let replies = try await WorkspaceIntelligence.$provider.withValue(RemoteWriter()) {
            try await JournalEventWriter.combine([mixed, remote])
        }
        precondition(replies[mixed.id]?.contains("验收已通过") == true && replies[remote.id] == "只合并其他来源。")
        print("通过：微信本机摘录、发言人归属、敏感信息过滤、重启和迟到消息保护、混合分组隔离。")
    }
}

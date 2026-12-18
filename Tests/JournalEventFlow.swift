import CryptoKit
import Foundation

@main
struct JournalEventFlowTest {
    private struct Writer: WorkspaceContentProvider {
        let name = "日记测试"
        let output: String
        func response(for request: WorkspaceAnalysisRequest) async throws -> Data {
            precondition(request.purpose == .journal)
            precondition(request.prompt.contains("客户确认订单") && request.prompt.contains("一起散步"))
            precondition(!request.prompt.contains("验证码 123456") && !request.prompt.contains("广告推送"))
            return Data(output.utf8)
        }
    }

    static func main() async throws {
        let day = "2024-09-10"
        let base = ISO8601DateFormatter().date(from: day + "T09:00:00+08:00")!
        func row(_ text: String, _ chat: String, _ seconds: Int = 0,
                 mine: Bool = true, group: Bool = false) -> WeChatJournalMessage {
            WeChatJournalMessage(time: base.addingTimeInterval(TimeInterval(seconds)), chat: "同名", speaker: mine ? "我" : "甲",
                                 isSelf: mine, text: text, conversationID: chat, isGroup: group)
        }
        let order = row("客户确认订单", "a")
        let walk = row("一起散步", "account/b")
        let text = [order, order, row("周末寄样品", "a"), walk, row("验证码 123456", "a"),
                    row("广告推送", "c", mine: false, group: true), row("好的！", "a"),
                    row("另一天的消息", "a", 86400)]
        let plan = try await WeChatEventPlan.make(text, day: day, processed: [], previous: [])
        let reversed = try await WeChatEventPlan.make(text.reversed(), day: day, processed: [], previous: [])
        precondition(plan.events.count == 2 && plan.processed.count == 3)
        precondition(plan.events.map(\.id) == reversed.events.map(\.id))
        precondition(plan.events.flatMap(\.messages).map(\.text) == reversed.events.flatMap(\.messages).map(\.text))
        precondition(plan.events.allSatisfy { $0.minuteOfDay == 540 })
        precondition(plan.events.first(where: { $0.section == .work })?.keys.count == 2)
        precondition(plan.events.first(where: { $0.section == .life })?.keys.count == 1)

        func generate(_ output: String) async throws -> [JournalItem] {
            try await WorkspaceIntelligence.$provider.withValue(Writer(output: output)) {
                try await JournalEventWriter.write(plan.events, purpose: .journal)
            }
        }
        let original = try await generate(#"{"sentences":[{"id":1,"text":"第二件事。"},{"id":0,"text":"第一件事。"}]}"#)
        let revised = try await generate(#"{"sentences":[{"id":0,"text":"改写第一句。"},{"id":1,"text":"改写第二句。"}]}"#)
        precondition(original.map(\.text) == ["第一件事。", "第二件事。"])
        precondition(original.map(\.id) == revised.map(\.id))
        precondition(original.map(\.section) == revised.map(\.section))
        precondition(original.map(\.timeLabel) == ["09:00", "09:00"] && original.map(\.timeLabel) == revised.map(\.timeLabel))
        for invalid in [
            #"{"sentences":[{"id":0,"text":"遗漏"}]}"#,
            #"{"sentences":[{"id":0,"text":"重复"},{"id":0,"text":"重复"}]}"#,
            #"{"sentences":[{"id":0,"text":"正文"},{"id":1,"text":"正文"},{"id":2,"text":"新增"}]}"#,
            #"{"sentences":[{"id":0,"text":"  "},{"id":1,"text":"正文"}]}"#,
            #"{"sentences":[{"id":0,"text":"【工作】标题"},{"id":1,"text":"正文"}]}"#
        ] {
            do {
                _ = try await generate(invalid)
                preconditionFailure("不能保存不完整的句子映射")
            } catch is JournalAnalysisFailure {}
        }

        let replay = try await WeChatEventPlan.make(text, day: day, processed: plan.processed, previous: original)
        precondition(replay.events.isEmpty && replay.processed.isEmpty)
        let late = try await WeChatEventPlan.make(text + [row("跟家人约好吃饭", "b", -300), row("回家买菜", "b", 2400)],
                                                  day: day, processed: plan.processed, previous: original)
        precondition(late.events.count == 2 && late.events[0].minuteOfDay == 540 && late.events[1].minuteOfDay == 580)
        precondition(late.events.first?.id == plan.events.first(where: { $0.section == .life })?.id)
        // On a partial export the first short reply doesn't make a standalone
        // event. A late incoming message makes the exchange meaningful.
        let partial = [row("寄了", "c")]
        let sent = try await WeChatEventPlan.make(partial, day: day, processed: [], previous: [])
        precondition(sent.events.isEmpty && sent.processed.count == 1)
        let complete = partial + [row("样品已经收到", "c", 30, mine: false)]
        let added = try await WeChatEventPlan.make(complete, day: day, processed: sent.processed, previous: [])
        let rebuilt = try await WeChatEventPlan.make(complete, day: day, processed: [], previous: [])
        precondition(added.events.count == 1 && added.events.map(\.id) == rebuilt.events.map(\.id))

        let renamed = WeChatJournalMessage(time: base, chat: "新备注", speaker: "使用者", isSelf: true,
                                            text: order.text, conversationID: "account/a")
        let afterRename = try await WeChatEventPlan.make([renamed], day: day, processed: plan.processed, previous: original)
        precondition(afterRename.events.isEmpty && afterRename.processed.isEmpty)
        let old = [order, walk, row("已经发货", "a", 2400)]
        let separated = try await WeChatEventPlan.make(old, day: day, processed: [], previous: [])
        let combined = try await WeChatEventPlan.make(old + [row("确认地址", "a", 1200), row("吃完晚饭", "b", 300)],
                                                    day: day, processed: separated.processed,
                                                    previous: separated.events.map { $0.item(text: "旧摘要") })
        precondition(combined.events.count == 2 && combined.events.map { $0.keys.count } == [2, 1])
        precondition(combined.events.first?.id == separated.events.first(where: { $0.section == .life && $0.minuteOfDay == 540 })?.id)

        let legacy = Data(#"{"chat":"同名","speaker":"我","text":"客户确认订单","time":"2024-09-10 09:00:00"}"#.utf8)
        let hash = SHA256.hash(data: legacy).map { String(format: "%02x", $0) }.joined()
        let upgraded = try await WeChatEventPlan.make([order], day: day, processed: [hash], previous: [])
        precondition(upgraded.events.isEmpty && upgraded.processed.isEmpty)
        print("通过：微信同名会话、同秒乱序、迟到消息、旧指纹、润色返回乱序和缺失/重复编号拦截。")
    }
}

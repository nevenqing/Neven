import Foundation

@main @MainActor
struct FeishuEventPlanTest {
    static func main() async throws {
        let day = "2025-06-10"
        typealias Row = FeishuDailySource.Row
        func chat(_ time: String, _ group: String, _ position: String, _ text: String,
                  _ speaker: String = "我发送") -> Row {
            let link = "https://applink.feishu.cn/client/chat/open?openChatId=oc_" + group + "&position=" + position
            return Row(time: time, source: speaker + " 测试会话", text: text, url: URL(string: link)!)
        }
        let first = chat("08:45", "a", "1", "确认试用计划。")
        let agenda = Row(time: "08:46", source: "仅日程安排", text: "试点评审",
                         url: URL(string: "https://applink.feishu.cn/client/calendar/event?id=fixture")!)
        let duplicate = Row(time: "08:45", source: "提及我或全员 测试会话", text: first.text,
                            url: URL(string: "https://applink.feishu.cn/client/chat/open?position=1&openChatId=oc_a")!)
        let earlier = chat("08:44", "a", "0", "好的。")
        let rows = [
            earlier, first, duplicate, agenda, agenda,
            chat("08:47", "b", "2", "同名会话的另外一件事。", "提及我或全员"),
            chat("08:50", "a", "3", "试用范围先定为两个门店。"),
            chat("09:24", "a", "4", "验证了线上环境。"),
            chat("09:30", "a", "5", "验证码 321456"),
            chat("25:80", "a", "6", "核对了设备状态。"),
            chat("09:40", "c", "7", "@同事"),
            chat("09:41", "c", "8", "<at id=\"one\">同事</at> 收到！"),
            chat("09:42", "c", "9", "https://example.com")
        ]
        let events = FeishuDailySource.plan(rows, day: day)
        let replay = FeishuDailySource.plan(rows.reversed(), day: day)
        precondition(events.count == 5 && events.map(\.id) == replay.map(\.id))
        precondition(events.allSatisfy { $0.source == .feishu && $0.section == .work })
        precondition(events.map(\.minuteOfDay) == [525, 526, 527, 564, nil])
        precondition(events.map(\.links) == replay.map(\.links))
        precondition(events[0].links.map(\.url) == [first.url, rows[6].url])
        precondition(events[1].messages.count == 1 && events[1].messages[0].speaker == "仅日程安排")
        precondition(events[2].messages[0].speaker.hasPrefix("提及我或全员"))
        precondition(!events.map(\.id).contains(FeishuDailySource.plan([agenda], day: "2025-06-11")[0].id))
        let long = ["10:00", "10:20", "10:40", "11:00", "12:00"]
            .enumerated().map { chat($0.element, "a", String($0.offset), "测试设计确认") }
        precondition(FeishuDailySource.plan(long, day: day).map { $0.links.count } == [3, 1, 1])

        let doc = URL(string: "https://example.feishu.cn/docx/test")!
        let content = try JournalInput.feishu("""
        # 2025-06-10
        ## 工作
        - 09:32 确认试用安排。
        - 下午读了资料。
        - 明天下午召开评审会。
        - 下午计划修改文档。
        ## 生活
        - 我和家人出门散步。
        """, day: day, document: doc)
        let checked = try await FeishuJournalVerification.check(content.items, day: day)
        precondition(checked.items.map(\.timeLabel) == ["09:32", "下午", nil, nil, nil])
        precondition(checked.items.map(\.section) == content.items.map(\.section))
        precondition(checked.items.map(\.text) == content.items.map(\.text))
        typealias Verifier = FeishuJournalVerification
        let me = Verifier.Candidate(time: "09:35", source: "测试", text: "确认试用安排。", speaker: "我")
        let other = Verifier.Candidate(time: "09:50", source: "测试", text: me.text, speaker: "他人")
        let later = Verifier.Candidate(time: "10:10", source: "测试", text: me.text, speaker: "我")
        let text = "我回复「确认试用安排」。"
        precondition(Verifier.verifiedCandidate(for: text, in: [other, me])?.minute == 575)
        precondition(Verifier.verifiedCandidate(for: text, in: [other]) == nil)
        precondition(Verifier.verifiedCandidate(for: text, in: [me, later]) == nil)
        precondition(Verifier.verifiedCandidate(for: "我阅读了确认试用安排。", in: [me]) == nil)
        let meeting = Verifier.Candidate(time: "09:35", source: "试用评审会", text: "实际会议", speaker: nil)
        precondition(Verifier.verifiedCandidate(for: "试用评审会开始。", in: [meeting])?.minute == 575)
        precondition(Verifier.verifiedCandidate(for: "我在试用评审会发言。", in: [meeting]) == nil)
        print("通过：飞书同名会话、乱序去重、分时聚合、日程隔离、缺失时间、原文与时段保留。")
    }
}

import Foundation

// Compiled together with RecallVoice.swift, never in the shipping targets.
// Inject transcript callbacks only. Never start a microphone or call a model.
extension RecallVoice {
    @MainActor static func verifyInterruptions() async throws {
        let session = RecallVoice()
        var sent = [String]()
        var cancelled = 0
        session.onQuestion = { sent.append($0) }
        session.onInterrupt = { cancelled += 1 }
        session.phase = .listening
        session.receive("周二的")
        session.receive("周二的计划？")
        try await Task.sleep(for: .milliseconds(700))
        precondition(sent == ["周二的计划？"] && session.phase == .waiting)
        session.receive("再说")
        session.receive("再说第二条")
        precondition(cancelled == 1 && session.phase == .listening && session.partial == "再说第二条")
        session.submit()
        precondition(sent == ["周二的计划？", "再说第二条"])
        session.phase = .speaking
        session.playback = "今天有两项工作。第一项是整理笔记，第二项是确认文案。"
        session.receive("今天有两项")
        session.receive("今天有两项工作。")
        precondition(session.phase == .speaking && cancelled == 1 && session.partial.isEmpty)
        session.receive("今天有两项工作。换个话题吧")
        precondition(session.phase == .listening && cancelled == 2 && session.partial == "换个话题吧")
        session.receive("今天有两项工作。换个话题吧昨天做了什么")
        precondition(session.partial == "换个话题吧昨天做了什么")
        session.stop()
        try await Task.sleep(for: .seconds(1))
        precondition(sent.count == 2 && session.phase == .off && session.partial.isEmpty)
        session.phase = .speaking
        session.playback = "有3条记录"
        session.receive("有三条记录")
        precondition(session.phase == .speaking)
        session.receive("停")
        precondition(session.phase == .listening && sent.count == 2 && cancelled == 3)
        session.stop()
        precondition(RecallSpeechRule.spoken("**第一项** [2]") == "第一项")
        precondition(RecallSpeechRule.pause("稍后还有") > RecallSpeechRule.pause("好。"))
        print("PASS partial → automatic submit → interrupt pending → follow-up → echo / overlap → stop")
    }
}

@main enum RecallFlowTests {
    static func main() async throws {
        let now = Date()
        let today = RecallSearch.day(now)
        let yesterday = RecallSearch.day(Calendar.current.date(byAdding: .day, value: -1, to: now)!)
        func item(_ kind: RecallSource.Kind, _ title: String, _ date: String, _ body: String = "", done: Bool = false) -> RecallSource {
            .init(id: UUID(), kind: kind, day: date, title: title, detail: body, topic: "",
                  status: kind == .task ? (done ? "已完成" : "未完成 · 截止 " + date) : "", revision: now, done: done)
        }
        let before = item(.note, "小林确认蓝莓先打样", yesterday)
        let after = item(.diary, "小林决定蓝莓改在周五发", today)
        let article = item(.bookmark, "蓝莓采购渠道", yesterday)
        let todo = item(.task, "给小林发蓝莓清单", today)
        let unrelated = item(.note, "无关私密记录", today)
        let rows = [before, after, article, todo, unrelated, item(.task, "开会", today, done: true)]
        func ask(_ q: String, previous: [RecallTurn] = [], records: [RecallSource]? = nil,
                 page: RecallFocus = .init()) -> RecallSearch {
            RecallSearch(q, sources: records ?? rows, previous: previous, focus: page, now: now, semantic: false)
        }
        let result = ask("蓝莓")
        precondition(Set(result.evidence.map(\.kind)).count == 4 && result.total == 4)
        precondition(!result.prompt(local: false).contains(unrelated.title))
        precondition(ask("昨天有多少条笔记").total == 1)
        precondition(ask("还有几项任务没完成？").exact?.contains("1 条") == true)
        precondition(ask("这个项目最近怎么样", page: .init(title: "样品", ids: [before.id])).evidence.map(\.id) == [before.id])
        precondition(ask("「明天」", records: [item(.note, "明天要做", yesterday)]).total == 1)
        precondition(ask("「找不到的关键词」").evidence.isEmpty)
        let cited = RecallCitation("今天 [2]，此前 [1]，也见 [2] [52]", candidates: [before, after, unrelated])
        precondition(cited.answer == "今天 [1]，此前 [2]，也见 [1] " && cited.ordered == [after, before])
        let prior = RecallTurn(question: "小林怎么决定的？", answer: cited.answer, evidence: cited.ordered,
                               dependencies: cited.ordered, provider: "fixture")
        let follow = ask("第二条具体是什么", previous: [prior])
        precondition(follow.evidence == [before] && follow.history.contains("小林"))
        precondition(ask("第二条呢", previous: [prior], records: [after]).evidence.isEmpty)
        precondition(ask("后来呢", previous: [prior], records: [before]).history.isEmpty)
        precondition(follow.prompt(local: false).contains("重编号为 [1]"))
        precondition(ask("第10条", previous: [prior]).evidence.isEmpty)
        precondition(ask("后来呢", previous: [prior], records: [before]).evidence.isEmpty)
        precondition(ask("昨天的火星基地笔记").evidence.isEmpty)
        precondition(ask("还有哪些任务没完成？").evidence == [todo])
        precondition(ask("最近有哪些值得回顾的记录？").total == rows.count)
        precondition(ask("昨天的日记里提到了什么？", records: [item(.diary,"材料",yesterday)]).evidence.count == 1)
        let long = item(.note, "较长笔记", today, String(repeating: "水", count: 3000) + "蓝莓")
        precondition(ask("蓝莓", records: [long]).prompt(local: false).contains("水蓝莓"))
        print("PASS four sources / long body / date / unfinished counts / page / ordered citations / deletion")
        try await RecallVoice.verifyInterruptions()
    }
}

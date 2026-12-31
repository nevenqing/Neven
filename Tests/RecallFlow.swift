import Foundation

// Compiled together with RecallVoice.swift, never in the shipping targets.
// Synthetic buffers and transcript callbacks only. Never start a microphone or call a model.
extension RecallVoice {
    #if os(macOS)
    @MainActor static func verifySpeakerLeakage() {
        let session = RecallVoice()
        defer { session.stop() }
        var interruptions = 0
        session.onInterrupt = { interruptions += 1 }
        session.phase = .speaking
        session.playback = "2026-12-19 用手表记录了天气。"
        for fragment in ["二零二六", "年12月10", "2026年12月19日", "2026年12月19日用手表记录了天气"] {
            session.receive(fragment)
            precondition(session.phase == .speaking && session.partial.isEmpty)
        }
        let reply = "在这个范围内没找到相关记录，试试换个关键词或时间。"
        session.playback = reply
        session.lastEcho = nil
        for end in 1...reply.count { session.receive(String(reply.prefix(end))) }
        precondition(session.phase == .speaking && interruptions == 0)
        session.phase = .listening
        session.tailUntil = ProcessInfo.processInfo.systemUptime + 0.6
        let late = "在这个范围内没找到相关记录，试试换个关键词"
        session.receive(late)
        precondition(session.partial.isEmpty)
        session.receive(late + "。明天呢？")
        precondition(session.partial == "明天呢？")
        session.stop()
        session.phase = .speaking
        session.playback = reply
        session.receive(late + "，停一下，明天有几项任务")
        precondition(interruptions == 1 && session.partial == "明天有几项任务")
        let answer = "未设置日期的任务共 28 条。"
        func overlap(_ inputs: [String], expecting query: String) {
            session.stop()
            session.phase = .speaking
            session.playback = answer
            let before = interruptions
            for fragment in inputs { session.receive(fragment) }
            precondition(interruptions == before + 1 && session.partial == query)
        }
        // Partial updates from a synthetic mix. The recognizer can rewrite
        // both the punctuation and the previous word after the stop request.
        let prefix = "未设置日期的任务共28条"
        overlap([prefix, prefix + "停一下", prefix + "，请一下明天", prefix + "停一下，明天有几项任务"],
                expecting: "明天有几项任务")
        overlap(["未设置日期的任务共28", "未设置日期的任务共28天", "未设置日期的任务共28天，明天",
                 "未设置日期的任务共28天，明天有几项任务"], expecting: "明天有几项任务")
        overlap(["未设置日期的任务共", "未设置日期的任务共同", "未设置日期的任务共同一下",
                 "未设置日期的任务供应一下"], expecting: "")
        session.receive("未设置日期的任务供应一下明天")
        precondition(session.partial == "明天")
        session.receive("未设置日期的任务供应一下明天有几项任务")
        precondition(session.partial == "明天有几项任务")
        overlap([prefix, prefix + "，列一下"], expecting: "列一下")
        print("PASS speaker date fragments, delayed echo, immediate follow-up and command during echo")
    }

    /// Feed 1024-sample buffers at actual capture cadence. A meter alone
    /// doesn't prove that the active recognizer can deliver partial words.
    @MainActor static func verifyMandarin(_ files: [String]) async throws {
        let session = RecallVoice()
        defer { session.stop() }
        var questions: [String] = []
        var interruptions = 0
        session.onQuestion = { questions.append($0) }
        session.onInterrupt = { interruptions += 1 }
        session.phase = .listening
        session.liveFormat = try AVAudioFile(forReading: URL(fileURLWithPath: files[0])).processingFormat
        session.listen()
        for (index, path) in files.enumerated() {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            session.phase = index == 2 ? .speaking : .listening
            session.playback = index == 2 ? "未设置日期的任务共二十八条，第一项是" : ""
            let start = ProcessInfo.processInfo.systemUptime
            session.check = RecallMicCheck(since: start)
            var sawPartial = false
            while questions.count == index && ProcessInfo.processInfo.systemUptime - start < 8 {
                let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024)!
                if file.framePosition < file.length {
                    try file.read(into: buffer, frameCount: 1024)
                } else {
                    buffer.frameLength = 1024
                    buffer.floatChannelData![0].update(repeating: 0, count: 1024)
                }
                session.input.append(buffer)
                try await Task.sleep(for: .seconds(Double(buffer.frameLength) / file.processingFormat.sampleRate))
                session.inspectInput()
                precondition(!session.useLegacy, "This test requires an installed Mandarin speech model")
                if !session.partial.isEmpty { sawPartial = true }
            }
            precondition(sawPartial && questions.count == index + 1 && !session.recovered)
        }
        precondition(interruptions == 1 && questions[0].contains("任务") &&
                     questions[1].contains("日期") && questions[2].hasPrefix("明天"))
        print("PASS on-device Mandarin speech → partial → submit → follow-up → interruption")
    }
    #endif

    @MainActor static func verifyMic() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        buffer.frameLength = 1024
        let input = RecallInput()
        func feed(_ amplitude: Float) -> RecallMicSample {
            buffer.floatChannelData![0].update(repeating: amplitude, count: 1024)
            input.append(buffer)
            return input.snapshot
        }
        let zero = feed(0)
        let quiet = feed(0.0001)
        let soft = feed(0.006)
        let speech = feed(0.12)
        precondition(zero.signal == 0 && zero.meter(at: zero.frame) == 0)
        precondition(quiet.signal > 0 && quiet.activity == 0 && soft.activity == 0)
        precondition(speech.activity > 0 && speech.meter(at: speech.frame) > soft.meter(at: soft.frame))
        precondition(speech.meter(at: speech.frame + 0.25) == 0)

        var check = RecallMicCheck(since: 10)
        precondition(check.status(.init(), at: 11) == .waiting)
        precondition(check.status(.init(), at: 11.5) == .stalled)
        precondition(check.status(.init(frame: 12.6), at: 12.6) == .silent)
        precondition(check.status(.init(frame: 16, signal: 16), at: 16) == .quiet)
        precondition(check.status(.init(frame: 17, signal: 17, activity: 17), at: 17) == .audible)
        precondition(check.status(.init(frame: 20, signal: 20, activity: 17), at: 20) == .unclear)
        precondition(check.status(.init(frame: 22, signal: 22, activity: 18), at: 22) == .noText)
        let test = RecallVoice()
        test.phase = .listening
        test.recovered = true
        test.partial = "明天"
        test.inspectInput()
        precondition(test.partial == "明天" && test.phase == .listening)
        test.partial = ""
        test.recoverInput(.silent)
        precondition(test.phase == .off && test.issue?.contains("没有收到声音") == true)
        test.stop()
        precondition(test.inputLevel == 0 && test.inputHint == nil)
        print("PASS mic levels / silence / stalled input / speech timeout / keep partial / bounded retry")
    }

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
        let response = "今天有两项工作。第一项是整理笔记，第二项是确认文案。"
        func speaking() {
            session.stop()
            session.phase = .speaking
            session.playback = response
        }
        speaking()
        let initial = session.generation
        for partial in ["第", "第二", "第二条", "第二条呢？"] { session.receive(partial) }
        precondition(session.generation == initial && session.partial == "第二条呢？")
        session.submit()
        precondition(sent.last == "第二条呢？")
        speaking()
        let uninterrupted = session.generation
        for partial in ["停", "停一", "停一下", "停一下，明天", "停一下，明天有几项任务？"] { session.receive(partial) }
        precondition(session.generation == uninterrupted && session.phase == .listening)
        precondition(session.partial == "明天有几项任务？")
        session.submit()
        speaking()
        session.receive("等等")
        try await Task.sleep(for: .milliseconds(580))
        precondition(session.phase == .listening && session.partial.isEmpty && sent.count == 4)
        session.receive("等等先说第二条")
        precondition(session.partial == "先说第二条")
        session.submit()
        speaking()
        session.receive("今天有两项工作")
        session.receive("今天有两项工作第二条呢")
        precondition(session.partial == "第二条呢")
        session.stop()
        session.phase = .listening
        session.receive("明天")
        try await Task.sleep(for: .milliseconds(1050))
        precondition(session.phase == .listening && session.partial == "明天")
        session.receive("明天有哪些安排？")
        try await Task.sleep(for: .milliseconds(700))
        precondition(sent.count == 6 && sent.last == "明天有哪些安排？")
        session.stop()
        session.phase = .listening
        session.receive("下周一")
        session.recognitionEnded(failed: false)
        precondition(session.phase == .listening && session.partial == "下周一")
        session.receive("有几项")
        session.receive("有几项任务？")
        session.submit()
        precondition(sent.count == 7 && sent.last == "下周一有几项任务？")
        let clock = ContinuousClock()
        var elapsed = Duration.zero
        for text in ["停", "等等", "那第二条呢？", "换个话题", "先说第二条", "明天呢？", "不对，我说的是今天"] {
            speaking()
            let before = cancelled
            let start = clock.now
            session.receive(text)
            elapsed = max(elapsed, start.duration(to: clock.now))
            precondition(cancelled == before + 1 && session.phase == .listening)
        }
        precondition(elapsed < .milliseconds(200))
        print("PASS longest detected interruption to stop request \(elapsed)")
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
        func item(_ kind: RecallSource.Kind, _ title: String, _ date: String, _ body: String = "", done: Bool = false, undated: Bool = false) -> RecallSource {
            .init(id: UUID(), kind: kind, day: date, title: title, detail: body, topic: "",
                  status: kind == .task ? (done ? "已完成" : undated ? "未完成 · 无截止日期" : "未完成 · 截止 " + date) : "",
                  revision: now, done: done, dueDay: kind == .task && !undated ? date : nil,
                  completedDay: done ? date : nil, overdue: kind == .task && !done && !undated && date < today)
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
        let noDate = item(.task, "买花", yesterday, undated: true)
        let tasks = [todo, noDate, unrelated, after, item(.task, "完成的事", yesterday, done: true)]
        func turn(_ result: RecallSearch) -> RecallTurn {
            .init(question: result.question, answer: result.exact ?? result.fallback, evidence: result.evidence,
                  dependencies: result.dependencies, provider: "fixture", context: result.context)
        }
        let pending = ask("还有几项任务没完成？", records: tasks)
        let longForm = ask("我现在还有多少个待办任务没有完成？", records: tasks)
        precondition(longForm.evidence == pending.evidence && longForm.total == 2)
        let listing = ask("把这些列出来", previous: [turn(longForm)], records: tasks)
        precondition(listing.total == 2 && listing.exact?.contains(todo.title) == true)
        let second = ask("第二个呢？", previous: [turn(listing)], records: tasks)
        let firstAgain = ask("再说第一项", previous: [turn(listing), turn(second)], records: tasks)
        precondition(second.evidence == [listing.evidence[1]] && firstAgain.evidence == [listing.evidence[0]])
        let outside = ask("第十条呢", previous: [turn(listing)], records: tasks)
        let recovered = ask("不对，第二条", previous: [turn(listing), turn(outside)], records: tasks)
        precondition(outside.evidence.isEmpty && recovered.evidence == second.evidence)
        let newTopic = ask("换个话题，今天有多少项任务？", previous: [turn(result)], records: tasks)
        let brief = ask("列一下", previous: [turn(result), turn(newTopic)], records: tasks)
        precondition(newTopic.evidence == [todo] && brief.evidence == [todo])
        let describe = ask("仔细说说第二条", previous: [turn(result), turn(listing)], records: tasks)
        precondition(!describe.history.contains(article.title))
        let undated = ask("其中有几项没有日期？", previous: [turn(pending)], records: tasks)
        for question in ["其中有几项没有日期，占比多少", "其中没有日期的占多少，帮我算成百分比", "其中没有日期的有几项，占百分之多少"] {
            let ratio = ask(question, previous: [turn(pending)], records: tasks)
            precondition(ratio.question == question && ratio.exact == undated.exact && ratio.evidence == [noDate])
        }
        precondition(ask("「百分比」有几项没有日期？", previous: [turn(pending)], records: tasks).total == 0)
        let scheduled = ask("剩下的呢", previous: [turn(undated)], records: tasks)
        precondition(scheduled.evidence == [todo] && scheduled.exact?.contains("1 条") == true)
        precondition(undated.evidence == [noDate] && undated.exact?.contains("1 条") == true)
        precondition(ask("有几项逾期任务？", records: tasks).exact?.contains("0 条") == true)
        precondition(ask("今天有几项任务？", records: tasks).evidence == [todo])
        let empty = ask("明天有几项任务？", records: tasks)
        precondition(empty.exact?.contains("0 条") == true && empty.evidence.isEmpty)
        let back = ask("那今天呢？", previous: [turn(empty)], records: tasks)
        precondition(back.evidence == [todo] && back.exact?.contains("1 条") == true)
        let selected = RecallFocus(title: "全部待办", ids: Set(tasks.map(\.id)), selectedID: todo.id)
        let work = RecallFocus(title: "今天 · 设计", ids: [todo.id, before.id], selectedID: todo.id, kind: .task)
        func scoped(_ query: String, _ scope: RecallScope, _ page: RecallFocus, previous: [RecallTurn] = []) -> RecallSearch {
            RecallSearch(query, sources: rows, previous: previous, focus: page, scope: scope, now: now, semantic: false)
        }
        let localRows = scoped("这里面还有哪些事情没有落实？", .page, work)
        precondition(localRows.evidence == [todo] && localRows.context.state == .open)
        precondition(localRows.pageHint == work.title && !localRows.prompt(local: false).contains(unrelated.title))
        precondition(scoped("有几条笔记？", .page, work).total == 0)
        precondition(scoped("有几条记录？", .selection, .init()).total == 0)
        precondition(scoped("有几条记录？", .selection, work).evidence == [todo])
        precondition(scoped("有几条记录？", .all, work).total == rows.count)
        let notePage = RecallFocus(title: "昨天 · 资料", ids: [before.id], kind: .note)
        let points = scoped("这里面还有哪些事情没有落实？", .page, notePage)
        precondition(points.evidence == [before] && points.context.state == nil)
        precondition(scoped("有多少条笔记？", .page, notePage).total == 1)
        precondition(scoped("总结一下本页的要点", .page, notePage).evidence == [before])
        precondition(scoped("第二条呢？", .page, notePage, previous: [prior]).evidence.isEmpty)
        var scopedTurn = turn(localRows)
        scopedTurn.scope = .page
        let global = RecallTurn(question: "范围外的问题", answer: unrelated.title, evidence: [unrelated],
                                dependencies: [unrelated], provider: "fixture")
        let resumed = scoped("第一条呢？", .page, work, previous: [scopedTurn, global])
        precondition(resumed.evidence == [todo] && !resumed.prompt(local: false).contains(unrelated.title))
        precondition(!resumed.prompt(local: false).contains(global.question))
        precondition(scoped("这里有多少条记录？", .kind(.diary), work).pageHint.isEmpty)
        let changed = RecallFocus(title: work.title, ids: [], kind: .task)
        let revoked = scoped("第一条呢？", .page, changed, previous: [scopedTurn])
        precondition(revoked.evidence.isEmpty && revoked.history.isEmpty)
        print("PASS scope boundaries, explicit widening, unresolved work and citation isolation")
        let deadline = ask("这条任务什么时候到期？", records: tasks, page: selected)
        precondition(deadline.evidence == [todo] && deadline.exact?.contains(today) == true)
        precondition(ask("这条任务完成了吗？", records: tasks, page: selected).exact?.contains("还没完成") == true)
        precondition(ask("我还有多少个任务？", records: tasks).total == 2)
        precondition(ask("今天需要做什么？", records: tasks).evidence == [todo])
        precondition(ask("所有任务里有几项还没有完成？", records: tasks).total == 2)
        let byName = ask("买花什么时候到期？", records: tasks, page: selected)
        precondition(byName.evidence == [noDate] && byName.exact?.contains("没有设置截止") == true)
        precondition(ask("买菜完成了吗？", records: tasks, page: selected).evidence.isEmpty)
        precondition(ask("有日期吗？", previous: [turn(byName)], records: tasks, page: selected).evidence == [noDate])
        let done = item(.task, "打样", yesterday, done: true)
        precondition(ask("打样什么时候完成的？", records: tasks + [done], page: selected).exact?.contains("已于 " + yesterday) == true)
        let named = ask("「买花」是哪一条任务？", records: tasks, page: selected)
        let none = ask("这项任务什么时候到期？", previous: [turn(named)], records: tasks, page: selected)
        precondition(none.evidence == [noDate] && none.exact?.contains("没有设置截止") == true)
        let cal = Calendar.current
        let offset = 7 - ((cal.component(.weekday, from: now) + 5) % 7)
        let monday = item(.task, "打样", RecallSearch.day(cal.date(byAdding: .day, value: offset, to: now)!))
        let tuesday = item(.task, "签字", RecallSearch.day(cal.date(byAdding: .day, value: offset + 1, to: now)!))
        let nextWeek = ask("下周一有几项任务？", records: [monday, tuesday])
        precondition(nextWeek.evidence == [monday])
        precondition(ask("那下周二呢？", previous: [turn(nextWeek)], records: [monday, tuesday]).evidence == [tuesday])
        let mixed = (0..<11).map { item(.note, "AI 产品设计 \($0)", today) }
            + (0..<3).map { item(.bookmark, "AI 工具 \($0)", yesterday) }
            + [item(.bookmark,"产品设计",today)]
        for query in ["「AI」相关的笔记和收藏有多少条？", "和AI相关的笔记和收藏有多少条？"] {
            let all = ask(query, records: mixed)
            precondition(all.total == 14 && all.evidence.count == 10 && all.exact != nil)
            let subset = ask("其中有几条是收藏？", previous: [turn(all)], records: mixed)
            precondition(subset.total == 3 && subset.evidence.allSatisfy { $0.title.contains("AI") })
        }
        let many = ask("所有笔记有多少篇", records: mixed)
        precondition(many.total == 11)
        let corpus = (0..<10_000).map { item(.note, "读书笔记 \($0)", $0.isMultiple(of: 2) ? today : yesterday) }
        let expected = corpus.sorted { a, b in
            a.day == b.day ? a.id.uuidString < b.id.uuidString : a.day > b.day
        }.prefix(10)
        let clock = ContinuousClock()
        let began = clock.now
        let bulk = ask("有多少条笔记？", records: corpus)
        let elapsed = began.duration(to: clock.now)
        precondition(bulk.total == corpus.count && bulk.evidence == Array(expected))
        let listed = ask("列出来", previous: [turn(bulk)], records: corpus)
        precondition(listed.total == corpus.count && listed.evidence == bulk.evidence)
        precondition(listed.exact?.contains("10000 条") == true)
        print("PASS 10000 prepared records, full local count and deterministic top ten", elapsed)
        precondition(ask("它们有多少篇？", previous: [turn(many)], records: mixed).total == 11)
        let priorDay = RecallSearch.day(Calendar.current.date(byAdding: .day, value: -2, to: now)!)
        let lines = [item(.diary, "日记一", yesterday), item(.diary,"日记二",priorDay), item(.task, "三",priorDay)]
        let diaries = ask("昨天有多少条日记？",records: lines)
        for q in ["那前天呢？", "那前天有多少条？", "前天呢", "前天有几条", "前天有几个？"] {
            let next = ask(q, previous: [turn(diaries)], records: lines)
            precondition(next.evidence == [lines[1]] && next.exact?.contains("1 条") == true)
        }
        print("PASS multi-turn constraints, no dates, zero results, page selection, deadlines and >10 results")
        print("PASS four sources / long body / date / unfinished counts / page / ordered citations / deletion")
        RecallVoice.verifyMic()
        try await RecallVoice.verifyInterruptions()
        #if os(macOS)
        RecallVoice.verifySpeakerLeakage()
        if CommandLine.arguments.count == 4 {
            try await RecallVoice.verifyMandarin(Array(CommandLine.arguments.dropFirst()))
        }
        #endif
    }
}

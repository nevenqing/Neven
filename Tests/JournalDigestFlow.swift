import Foundation

@main @MainActor
struct JournalDigestFlowTest {
    private actor Writer: WorkspaceContentProvider {
        nonisolated let name = "日记合并测试"
        private(set) var attempts = 0

        func response(for request: WorkspaceAnalysisRequest) async throws -> Data {
            attempts += 1
            precondition(request.purpose == .journal && request.prompt.contains("ABC-123456"))
            precondition(request.prompt.contains("飞书") && request.prompt.contains("微信"))
            precondition(!request.prompt.contains("ABC-123457"))
            if attempts == 1 { return Data(#"{"sentences":[]}"#.utf8) }
            return Data(#"{"sentences":[{"id":0,"text":"工单的导出问题已修复并通过验收。"}]}"#.utf8)
        }
    }

    static func main() async throws {
        let date = "2025-06-10"
        func event(_ key: String, _ minute: Int, _ text: String, thread: String? = nil,
                   calendar: Bool = false, life: Bool = false, wechatWork: Bool = false) -> JournalItem {
            let time = String(format: "%02d:%02d", minute / 60, minute % 60)
            let chat = life ? "家人" : (wechatWork ? "测试项目群" : nil)
            let speaker = chat != nil ? "我" : (calendar ? "仅日程安排" : "我发送 测试项目群")
            var links: [JournalEvidence.Link] = []
            if chat == nil {
                let path = calendar ? "calendar/event?id=\(key)" :
                    "chat/open?open_chat_id=oc_test&position=\(minute)" + (thread.map { "&open_thread_id=\($0)" } ?? "")
                links = [.init(title: time, url: URL(string: "https://applink.feishu.cn/client/" + path)!)]
            }
            return JournalEvent(day: date, source: chat == nil ? .feishu : .wechat, keys: [key],
                                section: life ? .life : .work, minuteOfDay: minute,
                                context: chat ?? speaker, isGroup: !life, links: links,
                                messages: [.init(time: time, speaker: speaker, text: text)],
                                conversationID: chat.map { "fixture/" + $0 }).item(text: text)
        }
        let draft = event("draft", 540, "我起草了供应合同，发给采购部审核。", thread: "omt_contract")
        let approval = event("approval", 790, "我同意按当前版本执行。", thread: "omt_contract")
        let stock = event("stock", 580, "我核对了仓库库存，确认缺少十箱零件。", thread: "omt_stock")
        let hiring = event("hiring", 590, "我确定了招聘面试名单，通知了候选人。", thread: "omt_hiring")
        let deadline = event("deadline", 860, "我确认周五下午五点前交付测试报告。")
        let reply = event("reply", 910, "当然没问题")
        let agenda = event("agenda", 960, "产品评审会", calendar: true)
        let dinner = event("dinner", 1080, "我给家人订好了周末聚餐的餐厅。", life: true)
        let repair = event("repair", 1140, "我联系了维修师傅，约好明天上门修水管。", life: true)
        let input = [draft, stock, hiring, approval, deadline, reply, agenda, dinner, repair]

        func keys(_ items: [JournalItem]) -> [String] { items.flatMap { $0.evidence.map(\.key) }.sorted() }
        func restart(_ day: JournalDay) throws -> JournalDay {
            try JSONDecoder().decode(JournalDay.self, from: JSONEncoder().encode(day))
        }
        func check(_ day: JournalDay) {
            let main = JournalItem.chronological(day.items)
            let other = day.otherRecords ?? []
            precondition(main.count == 6 && other.count == 2 && day.pending.isEmpty)
            precondition(keys(main + other) == keys(input))
            precondition(main.map(\.minuteOfDay) == [580, 590, 790, 860, 1080, 1140])
            precondition(main.map(\.section) == [.work, .work, .work, .work, .life, .life])
            let members = [[stock], [hiring], [draft, approval], [deadline], [dinner], [repair]]
            for (item, expected) in zip(main, members) {
                precondition(keys([item]) == keys(expected))
            }
            precondition(keys(other) == keys([reply, agenda]))
        }

        var day = JournalDay()
        day.incorporate(input)
        check(day)
        var replay = JournalDay()
        for item in input.reversed() {
            replay.incorporate([item], verifiedFeishu: item.evidence.first?.source == .feishu)
            replay = try restart(replay)
        }
        check(replay)
        replay.incorporate(input + input)
        check(try restart(replay))

        // Restore a muted reply, then replay both channels after relaunch.
        let replyID = day.otherRecords!.first { keys([$0]) == keys([reply]) }!.id
        day.promoteOther(replyID)
        day = try restart(day)
        day.incorporate(input, verifiedFeishu: true)
        precondition(day.items.count == 7 && keys(day.otherRecords ?? []) == keys([agenda]))
        precondition(day.items.contains { keys([$0]) == keys([reply]) })
        precondition(keys(day.items + (day.otherRecords ?? [])) == keys(input))

        // Editing a merged event protects its wording. Deleting it must also
        // suppress both underlying messages, even if they arrive separately.
        let index = day.items.firstIndex { keys([$0]) == keys([draft, approval]) }!
        day.manuallyEdited = true
        day.items[index].text = "手动补充了复核意见。"
        day = try restart(day)
        day.incorporate(input.reversed(), verifiedFeishu: true)
        let edited = day.items.firstIndex { keys([$0]) == keys([draft, approval]) }!
        precondition(day.items[edited].text == "手动补充了复核意见。")
        day.items.remove(at: edited)
        day = try restart(day)
        for item in [approval, draft] { day.incorporate([item], verifiedFeishu: true) }
        precondition(keys(day.items) == keys([stock, hiring, deadline, dinner, repair, reply]))
        precondition(day.pending.isEmpty && keys(day.otherRecords ?? []) == keys([agenda]))

        // Two otherwise similar tickets share the same chat and work category.
        // Only the exact ticket number connects Feishu to WeChat.
        let fix = event("fix", 600, "工单号 ABC-123456，我已修复导出问题，等待验收。", thread: "omt_fix")
        let acceptance = event("acceptance", 705, "工单号 ABC-123456，导出问题已通过验收。", wechatWork: true)
        let another = event("another", 710, "工单号 ABC-123457，导出问题已通过验收。", wechatWork: true)
        let tickets = [acceptance, another, fix]
        var late = JournalDay(manuallyEdited: true)
        late.incorporate([fix])
        late.incorporate([acceptance, another])
        precondition(late.pending.isEmpty && late.items.count == 2)
        precondition(keys([late.items[0]]) == keys([fix, acceptance]))
        late.removeEntry(late.items[0].id)
        late = try restart(late)
        late.incorporate(tickets)
        precondition(keys(late.items) == keys([another]) && late.pending.isEmpty)
        var offline = JournalDay(manuallyEdited: true)
        offline.removeEntry(acceptance.id)
        offline.incorporate(tickets)
        precondition(keys(offline.items) == keys([fix, another]) && offline.pending.isEmpty)
        var work = JournalDay()
        work.incorporate(tickets)
        precondition(work.items.count == 2 && work.items.map(\.minuteOfDay) == [705, 710])
        precondition(keys([work.items[0]]) == keys([fix, acceptance]))
        precondition(keys([work.items[1]]) == keys([another]))
        precondition(work.items.allSatisfy { $0.section == .work })

        let wechat = JournalVisibleEntry(work.items[0], source: .wechat)!
        let feishu = JournalVisibleEntry(work.items[0], source: .feishu)!
        precondition(wechat.sentence == acceptance.text && wechat.timeLabel == "11:45")
        precondition(feishu.sentence == fix.text && feishu.timeLabel == "10:00")
        precondition(wechat.evidence.count == 1 && feishu.evidence.count == 1)

        var steps = JournalDay()
        let change = event("word", 440, "介绍里取消一行说明。", wechatWork: true)
        let meeting = event("meeting", 490, "约好周五下午在公司见面。", wechatWork: true)
        let arrival = event("directions", 920, "我到了，在几楼？", wechatWork: true)
        let cancel = event("cancel", 930, "我取消了下周的行程。", wechatWork: true)
        let signup = event("new", 500, "商户开通了，请添加子账号。", wechatWork: true)
        let login = event("login", 810, "商户扫码登录成功。", wechatWork: true)
        let file = event("file", 820, "小程序备案材料已提交。", wechatWork: true)
        let stamp = event("stamp", 890, "小程序备案明天盖章后再上传。", wechatWork: true)
        let feeA = event("feeA", 910, "项目佣金还没到账。", wechatWork: true)
        let feeB = event("feeB", 915, "尾款还没到账。", wechatWork: true)
        let parts = [meeting, arrival, change, cancel, signup, login, file, stamp, feeA, feeB]
        steps.incorporate(parts)
        precondition(steps.items.map(\.minuteOfDay) == [490, 810, 890, 910, 915, 930])
        precondition(keys(steps.otherRecords ?? []) == keys([change]))
        var delayed = JournalDay()
        for item in parts.reversed() { delayed.incorporate([item]) }
        precondition(steps == delayed)
        precondition(keys(steps.items[0].components) == keys([meeting, arrival]))
        precondition(keys(steps.items[1].components) == keys([signup, login]))
        precondition(keys(steps.items[2].components) == keys([file, stamp]))

        let writer = Writer()
        func polish(_ originals: [JournalItem]) async throws -> [UUID: String] {
            try await WorkspaceIntelligence.$provider.withValue(writer) {
                try await JournalEventWriter.combine(originals)
            }
        }
        let originals = work.items.filter(\.needsDigestSentence)
        precondition(originals.count == 1)
        do {
            _ = try await polish(originals)
            preconditionFailure("缺少合并句子的回执不能标记为已润色")
        } catch is JournalAnalysisFailure {}
        work = try restart(work)
        work.incorporate(tickets.reversed())
        let retry = work.items.filter(\.needsDigestSentence)
        precondition(retry == originals)
        let replies = try await polish(retry)
        precondition(replies.count == 1 && replies[originals[0].id] != nil)

        var editedMeanwhile = work
        editedMeanwhile.manuallyEdited = true
        editedMeanwhile.items[0].text = "我更新了验收意见。"
        editedMeanwhile.applyDigestSentences(replies, originals: retry)
        precondition(editedMeanwhile.items[0].text == "我更新了验收意见。")
        precondition(editedMeanwhile.items[0].digestText == nil)

        work.applyDigestSentences(replies, originals: retry)
        let polished = work.items[0]
        precondition(polished.text == replies[polished.id] && polished.evidence == originals[0].evidence)
        work = try restart(work)
        work.incorporate(tickets + [dinner]) // force regrouping with an unrelated addition
        precondition(work.items.count == 3 && work.items[0] == polished)
        let cached = try await polish(work.items.filter(\.needsDigestSentence))
        let calls = await writer.attempts
        precondition(cached.isEmpty && calls == 2)
        print("通过：日记分流、按话题及跨来源工单合并、乱序重放、提升和删除保护、润色重试、缓存及迟到回执保护。")
    }
}

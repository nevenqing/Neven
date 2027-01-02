import Foundation

@main
struct JournalIdentityFlowTest {
    static func main() async throws {
        func planned(_ id: String, _ source: JournalSource, _ keys: [String], _ sentence: String = "确认交付。") -> JournalItem {
            let evidence = JournalEvidence(source: source, title: "", text: sentence, links: [],
                                           eventID: id, eventKeys: keys)
            return JournalItem(id: JournalItem.plannedID(id), section: .work, text: sentence,
                               evidence: [evidence], minuteOfDay: 600)
        }
        let wechat = planned("wechat-1", .wechat, ["a", "b"])
        let feishu = planned("feishu-1", .feishu, ["d"])
        let separate = planned("wechat-2", .wechat, ["c"])
        let rewritten = planned("wechat-1", .wechat, ["b", "a"], "已确认交付。")
        precondition(wechat.id == UUID(uuidString: "CD47A852-3CF1-82D7-97F7-709F28E10D1E"))
        precondition(wechat.id == rewritten.id && wechat.id != separate.id)
        precondition(wechat.evidence[0].key == rewritten.evidence[0].key)
        var day = JournalDay()
        day.incorporate([wechat, feishu, separate, rewritten], verifiedFeishu: true)
        precondition(day.items == [wechat, feishu, separate] && day.seenEvidence.count == 3)

        // Mixed legacy, manual and generated ties must give the same answer for
        // either completion order. Legacy items keep their original relative order.
        let manual = JournalItem(section: .life, text: "手写", minuteOfDay: 600)
        let oldJSON = #"{"source":"飞书","title":"","text":"确认交付。","links":[]}"#
        let legacy = try JSONDecoder().decode(JournalEvidence.self, from: Data(oldJSON.utf8))
        precondition(legacy.eventID == nil && legacy.eventKeys == nil)
        let old = JournalItem(section: .work, text: legacy.text, evidence: [legacy], minuteOfDay: 600)
        let left = JournalItem.chronological([wechat, manual, feishu, old, separate])
        let right = JournalItem.chronological([manual, separate, old, feishu, wechat])
        precondition(left == right && left.prefix(2).map(\.id) == [manual.id, old.id])
        for order in [[old, wechat], [wechat, old]] {
            var mixed = JournalDay()
            mixed.incorporate(order)
            precondition(mixed.items.count == 2)
        }

        var restored = try JSONDecoder().decode(JournalDay.self, from: JSONEncoder().encode(day))
        restored.incorporate([rewritten, planned("wechat-1", .wechat, ["a", "c", "d"], "操作者不同。")])
        precondition(restored == day)
        var extended = planned("wechat-1", .wechat, ["a", "b", "e"], "已确认交付和验收。")
        extended.minuteOfDay = 645
        extended.section = .life
        restored.incorporate([extended, rewritten])
        precondition(restored.items.count == 3 && restored.items[0].text == extended.text)
        precondition(restored.items[0].evidence == extended.evidence)
        precondition(restored.items[0].id == wechat.id && restored.items[0].section == .work &&
                     restored.items[0].minuteOfDay == 600)

        day.manuallyEdited = true
        day.items[0].text = "保留手改。"
        day.items.removeLast()
        let extendedFeishu = planned("feishu-1", .feishu, ["d", "g"], "已确认验收。")
        var edited = day
        edited.items[0].evidence = extended.evidence
        edited.items[1] = extendedFeishu
        day.incorporate([extended, separate, extendedFeishu], verifiedFeishu: true)
        precondition(day == edited)
        let late = planned("wechat-3", .wechat, ["f"])
        day.incorporate([late, late])
        precondition(day.pending.isEmpty && day.items == edited.items + [late])
        var newLate = planned("wechat-3", .wechat, ["f", "h"], "补充了交付日期。")
        newLate.minuteOfDay = 720
        newLate.section = .life
        day.incorporate([newLate, late, planned("wechat-3", .wechat, ["h", "f"], "不同措辞。")])
        var expectedLate = late
        expectedLate.evidence = newLate.evidence
        expectedLate.text = newLate.text
        precondition(day.pending.isEmpty && day.items == edited.items + [expectedLate])
        day.removeEntry(late.id)
        day = try JSONDecoder().decode(JournalDay.self, from: JSONEncoder().encode(day))
        day.incorporate([separate, late, newLate, planned("wechat-3", .wechat, ["f", "h", "j"])])
        precondition(day.pending.isEmpty && day.items == edited.items)
        print("通过：稳定事件标识、同文不同事件、同分钟排序、迟到证据、跨重启手改与删除保护。")
    }
}

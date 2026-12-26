import Foundation

enum VoiceTaskPlannerTests {
    static func run() throws {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 12))!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        func at(_ hour: Int, on day: Date) -> Date {
            calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        }
        let work = VoiceTaskTopic(id: "work", name: "工作")
        func input(_ text: String, day: Date? = nil, infer: Bool = true, topic: String? = nil,
                   topics: [VoiceTaskTopic]? = nil) -> VoiceTaskInput {
            VoiceTaskInput(text: text, date: now, fallbackDay: day, inferDate: infer,
                           topicID: topic, topics: topics ?? [work])
        }
        func one(_ value: VoiceTaskInput) -> VoiceTaskItem {
            let result = VoiceTaskPlanner.local(value)
            precondition(result.count == 1 && result[0].source == value.text, "Expected a single item for \(value.text.prefix(32))")
            return result[0]
        }

        let mail = one(input("明天上午九点提醒我回复重要客户的邮件，对方今天已催促。"))
        precondition(mail.title == "回复重要客户的邮件" && mail.priority == 0 && mail.tags.isEmpty)
        precondition(mail.date == at(9, on: tomorrow) && mail.precision == .time)
        let context = one(input("今天客户已经回复，明天给小王发合同。"))
        precondition(context.title == "给小王发合同" && context.date == tomorrow)
        let embedded = one(input("准备明天的会议资料"))
        precondition(embedded.title == "准备明天的会议资料" && embedded.date == nil)
        let undated = one(input("明天九点给小王打电话", infer: false))
        precondition(undated.date == nil && undated.title == undated.source)
        let selected = one(input("下午三点去看展", day: tomorrow, topic: "bound"))
        precondition(selected.date == at(15, on: tomorrow) && selected.topicID == "bound")
        let repeating = one(input("每周一早上九点检查报表。"))
        precondition(repeating.recurrence?.frequency == .weekly && repeating.precision == .time)
        let suffix = one(input("去健身，明天九点"))
        precondition(suffix.title == "去健身" && suffix.date == at(9, on: tomorrow))
        let timer = one(input("半小时后提醒我关火"))
        precondition(timer.title == "关火" && timer.date == now.addingTimeInterval(1800))
        let loose = one(input("明天下午，去见客户"))
        precondition(loose.precision == .period("下午") && loose.date == tomorrow && loose.title == "去见客户")

        for separator in ["，", "", "\n", "；"] {
            let source = ["明天九点开会", "下午三点给小李打电话", "晚上八点取快递。"].joined(separator: separator)
            let request = input(source)
            let items = VoiceTaskPlanner.local(request)
            precondition(items.map(\.title) == ["开会", "给小李打电话", "取快递"])
            precondition(items.compactMap(\.date) == [9, 15, 20].map { at($0, on: tomorrow) })
            precondition(items.map(\.source).joined() == source && Set(items.map(\.id)).count == 3)
            precondition(VoiceTaskPlanner.single(request).source == source)
            let replay = try JSONDecoder().decode([VoiceTaskItem].self, from: JSONEncoder().encode(items))
            precondition(items == replay)
        }
        let list = VoiceTaskPlanner.local(input("明天买牛奶、取快递、给爸爸打电话"))
        precondition(list.count == 3 && list.allSatisfy { $0.date == tomorrow && $0.precision == .allDay })
        let changing = VoiceTaskPlanner.local(input("明天开会，后天上午九点整理纪要，下午三点回访客户"))
        let next = calendar.date(byAdding: .day, value: 1, to: tomorrow)!
        precondition(changing.map(\.date) == [tomorrow, at(9, on: next), at(15, on: next)])
        let shopping = one(input("明天买牛奶、咖啡和鸡蛋"))
        precondition(shopping.title == "买牛奶、咖啡和鸡蛋")
        let spoken = VoiceTaskPlanner.local(input("有两件事，第一件事买牛奶，第二件事去花市"))
        precondition(spoken.map(\.title) == ["买牛奶", "去花市"])
        let errands = VoiceTaskPlanner.local(input("先整理财务预算然后去见客户"))
        precondition(errands.map(\.title) == ["整理财务预算", "去见客户"])
        precondition(errands.allSatisfy { $0.date == nil })

        let annotated = one(input("明天买咖啡，放到工作清单，高优先级，打上客户标签 #咖啡 #咖啡"))
        precondition(annotated.topicID == work.id && annotated.priority == 3 && annotated.tags == ["客户", "咖啡"])
        precondition(annotated.title == "买咖啡")
        let emoji = VoiceTaskTopic(id: "family", name: "🏠 生活")
        precondition(one(input("明天去花市，放到生活清单", topics: [emoji])).topicID == emoji.id)
        let duplicate = VoiceTaskTopic(id: "other", name: "工作")
        precondition(one(input("预约体检，放到工作清单", topics: [work, duplicate])).topicID == nil)
        precondition(one(input("预约体检，加入未知清单")).topicID == nil)
        precondition(one(input("预约体检，加入工作清单", topic: "bound")).topicID == "bound")
        precondition(one(input("去散步，优先级为低")).priority == 1)
        precondition(one(input("去散步，中优先级")).priority == 2)
        precondition(one(input("检查高优先级客户名单")).priority == 0)

        let long = "优化语音添加任务的体验，" + String(repeating: "不能丢失原文。", count: 3_000)
        let thought = one(input(long))
        precondition(thought.title == "优化语音添加任务的体验")
        precondition(VoiceTaskPlanner.local(input(" \n\t")).isEmpty)
        func quick(_ text: String, _ category: CaptureCategory = .idea) -> (items: [VoiceTaskItem], words: [String]) {
            let value = QuickVoiceIntent.resolve(input(text, topic: "bound"), category: category)
            if !value.items.isEmpty {
                precondition(value.items.map(\.source).joined() == text)
                precondition(value.items.allSatisfy { $0.topicID == (category == .task ? "bound" : nil) })
            }
            return (value.items, value.timeRanges.map { String(text[Range($0, in: text)!]) })
        }
        for narrative in ["明天的天气应该很好。", "明天天气很好", "今天发现了一个不错的产品思路",
                          "我昨天刚看到了提醒", "下周一客户可能不来", "研究竞品的交互", "今天已经给客户打电话了",
                          "不需要明天提醒我发合同", "昨天给客户发邮件", "今天下午三点开会了吗？"] {
            precondition(quick(narrative).items.isEmpty, narrative)
        }
        let call = quick("明天下午三点给客户打电话，确认合作方案。")
        precondition(call.items.count == 1 && call.items.first?.date == at(15, on: tomorrow))
        precondition(call.words == ["明天下午三点"])
        let speech = quick("明天下午 3:00给客户打电话 ，确认合作方案。")
        precondition(speech.items.count == 1 && speech.items.first?.date == at(15, on: tomorrow))
        precondition(speech.items.first?.title == "给客户打电话" && speech.words == ["明天下午 3:00"])
        precondition(quick("明天提醒我给客户打电话").items.first?.title == "给客户打电话")
        precondition(quick("提醒我给妈妈买花").items.first?.title == "给妈妈买花")
        let revised = quick("明天下午三点开会，不对，后天下午四点。")
        precondition(revised.items.count == 1 && revised.items.first?.date == at(16, on: next))
        precondition(revised.words == ["后天下午四点"])
        let changedSpeech = quick("明天下午3:00给客户打电话不对，改成后天下午5:00，下周一早上9:00提醒我去买咖啡")
        precondition(changedSpeech.items.map(\.title) == ["给客户打电话", "去买咖啡"])
        precondition(changedSpeech.items.map(\.date) == [at(17, on: next), at(9, on: next)])
        precondition(changedSpeech.words == ["后天下午5:00", "下周一早上9:00"])
        let moved = quick("明天下午三点开会，改到下午五点")
        precondition(moved.items.first?.date == at(17, on: tomorrow) && moved.words == ["下午五点"])
        let week = quick("下周一上午十点开产品会")
        precondition(week.items.first?.date == at(10, on: next) && week.words == ["下周一上午十点"])
        let pair = quick("明天买牛奶，后天取快递")
        precondition(pair.items.compactMap(\.date) == [tomorrow, next] && pair.words == ["明天","后天"])
        precondition(quick("明天给客户打电话", .collection).items.isEmpty)
        precondition(quick("研究竞品的交互", .task).items.first?.title == "研究竞品的交互")
        precondition(quick("🍎，明天给客户打电话", .task).words == ["明天"])
        precondition(quick("今天客户已经回复，明天给小王发合同。", .task).words == ["明天"])
        precondition(quick("准备明天的会议资料", .task).words.isEmpty)
        print("PASS quick voice task intent, inline UTF-16 ranges, dates, corrections and folder isolation")
        print("PASS offline voice tasks preserve source, split actions and respect dates, lists, priority and tags")
    }
}

import CryptoKit
import Foundation

enum WeChatEventPlan {
    // Preserve the exact pre-event JSON fingerprint for reading historical cursors.
    private struct LegacyLine: Encodable {
        let time: String
        let chat: String
        let speaker: String
        let text: String
    }

    private struct Row {
        let message: WeChatJournalMessage
        let line: LegacyLine
        let group: Bool?
        let key: String
        let isNew: Bool
    }

    struct Plan {
        let events: [JournalEvent]
        let processed: Set<String>
    }

    private static func conversation(_ message: WeChatJournalMessage) -> String {
        // Daily export IDs can include an account prefix, local snapshots omit it.
        message.conversationID?.split(separator: "/").last.map(String.init) ?? message.chat
    }

    private static let chatter: Set<String> = [
        "好", "好的", "好啊", "好吧", "行", "可以", "收到", "ok", "okay", "嗯", "嗯嗯", "谢谢", "谢谢你",
        "在吗", "你好", "您好", "辛苦了", "哈哈", "哈哈哈", "是的", "对", "没问题", "图片", "视频", "语音", "动画表情"
    ]
    private static let personal = ["妈妈", "爸爸", "家人", "老婆", "老公", "孩子", "家长", "女儿", "儿子", "宝宝",
                                   "生日", "晚饭", "午饭", "早餐", "吃饭", "回家", "接送", "放学", "幼儿园", "老师",
                                   "作业", "生病", "体检", "医院", "看病", "吃药", "散步", "旅游", "旅行", "度假",
                                   "出游", "聚餐", "买菜", "小区", "房租", "缴费", "快递", "球场", "电影", "健身"]
    private static let professional = ["客户", "项目", "公司", "同事", "部门", "团队", "合作", "合同", "需求", "方案",
                                       "报价", "采购", "订单", "样品", "交付", "渠道", "销售", "招商", "供应商", "发票",
                                       "报销", "商务", "预算", "回款", "数据", "产品", "用户", "版本", "接口", "技术",
                                       "开发", "上线", "测试", "发布", "投放", "运营", "推广", "营销", "商机", "线索",
                                       "汇报", "进度", "会议", "开会", "排期", "招聘", "面试", "工作", "门店", "业务"]

    private static func section(_ rows: [Row]) -> JournalSection {
        // Explicit labels outrank topical words. The conversation name only
        // breaks ties so a family plan with a colleague can still be personal.
        let body = rows.map(\.line.text).joined(separator: "\n")
        if let label = JournalSection.allCases.first(where: { body.hasPrefix("【" + $0.rawValue + "】") }) {
            return label
        }
        func score(_ text: String) -> Int {
            professional.filter(text.contains).count - personal.filter(text.contains).count
        }
        let delta = score(body)
        if delta != 0 { return delta > 0 ? .work : .life }
        return score(rows.first?.line.chat ?? "") > 0 ? .work : .life
    }

    private static func meaningful(_ text: String) -> Bool {
        let words = JournalEvent.words(in: text)
        guard !words.isEmpty, !chatter.contains(words), !words.allSatisfy(\.isNumber),
              !text.hasPrefix("<?xml"), !text.hasPrefix("<msg>"), !text.hasPrefix("BEGIN:VCARD"),
              !text.contains("验证码"), !text.contains("动态密码"), !text.contains("校验码") else { return false }
        return true
    }

    static func make(_ messages: [WeChatJournalMessage], day: String, processed: Set<String>,
                     previous: [JournalItem]) async throws -> Plan {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = WeChatJournalStore.timeZone
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var rows: [Row] = []
        var seen = Set<String>()
        var added = Set<String>()
        let groups = Dictionary(grouping: messages, by: conversation)
        for (chat, records) in groups {
            try Task.checkCancellation()
            let sorted = records.sorted { a, b in
                if a.time != b.time { return a.time < b.time }
                let left = (a.serverID ?? "", a.senderID ?? a.speaker, a.text, a.chat, a.isSelf == true ? 1 : 0)
                let right = (b.serverID ?? "", b.senderID ?? b.speaker, b.text, b.chat, b.isSelf == true ? 1 : 0)
                return left < right
            }
            let participants = Set(sorted.map(\.speaker).filter { !$0.isEmpty })
            let busyGroup = participants.count > 2 || records.contains { $0.isGroup || $0.chat.hasSuffix("@chatroom") }
            var relevant = Set<Int>()
            if busyGroup {
                for (index, record) in sorted.enumerated() where record.isSelf == true {
                    for i in max(0, index - 2)...min(sorted.count - 1, index + 3)
                        where abs(record.time.timeIntervalSince(sorted[i].time)) <= 45 * 60 {
                        relevant.insert(i)
                    }
                }
            }
            for (index, record) in sorted.enumerated() {
                guard !busyGroup || relevant.contains(index) else { continue }
                let stamp = fmt.string(from: record.time)
                guard stamp.hasPrefix(day + " ") else { continue }
                let text = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard meaningful(text) else { continue }
                let who = record.isSelf == true ? "我" :
                    record.speaker.isEmpty || record.speaker == "我" ? "身份未确认" : record.speaker
                let group: Bool? = busyGroup ? true : (record.conversationID?.isEmpty == false ? false : nil)
                let line = LegacyLine(time: stamp, chat: record.chat, speaker: who, text: String(text.prefix(1600)))
                let legacy = SHA256.hash(data: try encoder.encode(line)).map { String(format: "%02x", $0) }.joined()
                // Display names can change between exports. Prefer the original
                // message ID and fall back to the sender, timestamp and full text.
                let author = record.isSelf == true ? "self" : busyGroup ? (record.senderID ?? who) : "peer"
                let local = [stamp, author, text].joined(separator: "\n")
                let identity = chat + "\n" + (record.serverID.map { "server:" + $0 } ?? local)
                let key = JournalEvent.memberKey(day: day, source: .wechat, key: identity)
                guard seen.insert(key).inserted else { continue }
                // Reconsider context that previously had no event, e.g. a short
                // outgoing message followed by a delayed, substantive reply.
                guard !processed.contains(legacy) else { continue }
                let fresh = !processed.contains(key)
                if fresh { added.insert(key) }
                rows.append(Row(message: record, line: line, group: group, key: identity, isNew: fresh))
            }
        }
        guard !added.isEmpty else { return Plan(events: [], processed: []) }
        let candidates = sessions(rows, day: day).filter { !added.isDisjoint(with: $0.keys) }
        let events = JournalEvent.pending(candidates, existing: previous) { ambiguous in
            let affected = rows.filter {
                $0.isNew && ambiguous.contains(JournalEvent.memberKey(day: day, source: .wechat, key: $0.key))
            }
            return sessions(affected, day: day)
        }
        return Plan(events: events, processed: added)
    }

    private static func sessions(_ rows: [Row], day: String) -> [JournalEvent] {
        var events = [JournalEvent]()
        for thread in Dictionary(grouping: rows, by: { conversation($0.message) }).values {
            var session = [Row]()
            for row in thread {
                if let last = session.last, let start = session.first,
                   row.message.time.timeIntervalSince(last.message.time) > 30 * 60 ||
                   row.message.time.timeIntervalSince(start.message.time) >= 90 * 60 {
                    if let event = event(session, day: day) { events.append(event) }
                    session.removeAll(keepingCapacity: true)
                }
                session.append(row)
            }
            if let event = event(session, day: day) { events.append(event) }
        }
        return events.sorted { ($0.minuteOfDay ?? 1440, $0.id) < ($1.minuteOfDay ?? 1440, $1.id) }
    }

    private static func event(_ rows: [Row], day: String) -> JournalEvent? {
        guard let first = rows.first else { return nil }
        let mine = rows.filter { $0.message.isSelf == true }
        let substantive = rows.filter { JournalEvent.words(in: $0.line.text).count >= 4 }
        guard let firstDetail = substantive.first else { return nil }
        // No unaddressed broadcasts, unsolicited promotions or group activity
        // with no identifiable participation. Keep directed one-to-one requests.
        if mine.isEmpty {
            guard first.group != true, substantive.contains(where: {
                $0.message.isSelf == false && ["请你", "请您", "麻烦你", "麻烦您", "邀请你", "提醒你", "你确认"].contains(where: $0.line.text.contains)
            }) else { return nil }
        }
        let anchor = substantive.first(where: { $0.message.isSelf == true }) ?? firstDetail
        let minute = JournalInput.minuteOfDay(String(anchor.line.time.suffix(8).prefix(5)))
        let chat = first.line.chat
        let context = (chat.isEmpty || chat.hasSuffix("@chatroom")) ? nil : chat
        let messages = rows.map { JournalEvent.Message(time: String($0.line.time.suffix(8).prefix(5)),
                                                     speaker: $0.line.speaker, text: $0.line.text) }
        return JournalEvent(day: day, source: .wechat, keys: rows.map(\.key), section: section(rows),
                            minuteOfDay: minute, context: context, isGroup: first.group, messages: messages,
                            conversationID: conversation(first.message))
    }
}

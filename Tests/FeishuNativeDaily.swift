import Foundation

@MainActor
enum FeishuNativeDailyTests {
    static func run() async throws {
        let day = "2025-06-10"
        let start = 1_749_484_800   // Midnight in Shanghai
        let bulk = (0..<50).map { String(format: "om_%02d", $0) }
        let api = FeishuAPI(openID: "ou_me") { method, path, query, body in
            switch path {
            case "/open-apis/im/v1/messages/search":
                let params = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
                precondition(method == "POST" && params["page_size"] == "50" && body?["query"] as? String == "")
                let filter = body!["filter"] as! [String: Any]
                let range = filter["time_range"] as! [String: String]
                precondition(range == ["start_time": day + "T00:00:00+08:00", "end_time": day + "T23:59:59+08:00"])
                precondition(filter.count == 2)
                if filter["from_ids"] as? [String] == ["ou_me"] {
                    if let cursor = params["page_token"] {
                        precondition(cursor == "cursor+2")
                        return ["items": ["om_sent", "om_deleted", "om_after", "om_post"], "has_more": false]
                    }
                    return ["items": bulk.map { ["meta_data": ["message_id": $0]] },
                            "has_more": true, "page_token": "cursor+2"]
                }
                precondition(filter["at_chatter_ids"] as? [String] == ["ou_me"])
                return ["items": ["om_sent", "om_other", "om_mention", "om_all"], "has_more": false]
            case "/open-apis/im/v1/messages/mget":
                precondition(method == "GET" && body == nil && query.allSatisfy { $0.name == "message_ids" })
                let ids = query.compactMap(\.value)
                precondition(ids == bulk || ids == ["om_after", "om_all", "om_deleted", "om_mention", "om_other", "om_post", "om_sent"])
                let items = ids.reversed().map { id -> [String: Any] in
                    var row: [String: Any] = [
                        "message_id": id, "msg_type": "text", "message_position": "4", "chat_id": "oc_project",
                        "create_time": String((start + 36_000) * 1000), "sender": ["sender_type": "user", "id": "ou_me"],
                        "body": ["content": #"{"text":"我起草了合同，等待审批。"}"#]
                    ]
                    switch id {
                    case "om_after": row["create_time"] = (start + 86_400) * 1_000
                    case "om_deleted": row["deleted"] = true
                    case "om_post":
                        row["msg_type"] = "post"
                        row["create_time"] = String((start + 86_400) * 1_000 - 1)
                        row["message_position"] = 9
                        row["body"] = ["content": #"{"title":"测试","content":[[{"tag":"text","text":"周五交付"}]]}"#]
                    case "om_sent":
                        row["create_time"] = String(start * 1000)
                        row["message_app_link"] = "https://applink.feishu.cn/client/chat/open?openChatId=oc_project&position=4"
                    case "om_mention", "om_all", "om_other":
                        row["sender"] = ["sender_type": "user", "id": "ou_other"]
                        row["thread_id"] = "omt_delivery"
                        row["thread_message_position"] = id == "om_mention" ? 12 : 13
                        row["body"] = ["content": #"{"text":"@_user_1 @_user_10 请确认交付日期。"}"#]
                        let target = id == "om_all" ? "all" : (id == "om_other" ? "ou_else" : "ou_me")
                        row["mentions"] = [["key": "@_user_1", "id": "ou_other", "name": "甲"],
                                           ["key": "@_user_10", "id": target, "name": "乙"]]
                    default: row["msg_type"] = "image"
                    }
                    return row
                }
                return ["items": items]
            case "/open-apis/calendar/v4/calendars/primary/events/instance_view":
                precondition(method == "GET" && body == nil)
                let params = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
                precondition(params == ["start_time": String(start), "end_time": String(start + 86_399)])
                let agenda: [String: Any] = ["event_id": "e1", "summary": "评审会", "start_time": ["timestamp": String(start + 33_300)],
                                             "app_link": "https://applink.feishu.cn/calendar/event/1"]
                var declined = agenda, cancelled = agenda, yesterday = agenda
                declined["event_id"] = "e2"
                declined["self_rsvp_status"] = "decline"
                cancelled["event_id"] = "e3"
                cancelled["status"] = "cancelled"
                yesterday["event_id"] = "e4"
                yesterday["start_time"] = ["timestamp": start - 1]
                return ["items": [declined, cancelled, yesterday, agenda, agenda]]
            default: preconditionFailure("不应读取其他范围的飞书信息")
            }
        }
        let rows = try await FeishuDailySource.readNative(day: day, api: api).rows
        precondition(rows.map(\.time) == ["00:00", "09:15", "10:00", "10:00", "23:59"])
        precondition(rows[0].source.hasPrefix("我发送") && rows[1].isSchedule && rows[1].text == "评审会")
        precondition(Set(rows.compactMap(\.messageID)) == ["om_sent", "om_mention", "om_all", "om_post"])
        precondition(rows[2].text == "@甲 @乙 请确认交付日期。" && rows[2].threadID == "omt_delivery")
        precondition(rows[2].source.hasPrefix("提及") && rows[2].url.absoluteString.contains("thread_position=12"))
        precondition(rows[4].text.contains("周五交付") && rows[4].key.hasSuffix("openChatId=oc_project&position=9"))
        let legacy = FeishuDailySource.Row(time: "23:59", source: "我发送 测试群", text: "另一种格式",
                                           url: URL(string: "https://applink.feishu.cn/client/chat/open?position=9&openChatId=oc_project")!)
        precondition(FeishuDailySource.memberKey(rows[4], day: day) == FeishuDailySource.memberKey(legacy, day: day))

        for loop in [true, false] {
            let partial = FeishuAPI(openID: "ou_me") { _, path, _, _ in
                if path.hasSuffix("/search") {
                    return ["items": ["om_pending"], "has_more": loop, "next_page_token": "repeat"]
                }
                return ["items": []]
            }
            do {
                _ = try await FeishuDailySource.readNative(day: day, api: partial)
                preconditionFailure("重复分页或批量读取不完整时不能误报成功")
            } catch is IdeaSortFailure {}
        }
        let empty = FeishuAPI(openID: "ou_me") { _, path, _, _ in
            precondition(!path.hasSuffix("/mget"))
            return ["items": [], "has_more": false]
        }
        let quiet = try await FeishuDailySource.readNative(day: day, api: empty)
        precondition(quiet.rows.isEmpty)
        let noInstances = FeishuAPI(openID: "ou_me") { _, path, _, _ in
            if path.hasSuffix("/events/instance_view") { return [:] }
            precondition(path.hasSuffix("/search"))
            return ["items": [], "has_more": false]
        }
        let noMeetings = try await FeishuDailySource.readNative(day: day, api: noInstances)
        let plans = try await FeishuCalendarReader(api: noInstances).plans(
            DiaryBrowser.date(day)!, choice: .init(provider: .feishu))
        precondition(noMeetings.rows.isEmpty && plans.isEmpty)
        for bad: [String: Any] in [["items": "invalid"], ["items": [], "has_more": true], ["error": 1]] {
            do {
                _ = try FeishuDailySource.calendarInstances(bad)
                preconditionFailure("不能把异常或缺页当成无日程")
            } catch FeishuFailure.invalidResponse {}
        }
        print("通过：无日程空对象按零条处理，异常和缺页继续补跑。")
        print("通过：飞书原生搜索分页、跨查询去重、多人提及、主日历、时间边界、旧链接与缺页保护。")
    }
}

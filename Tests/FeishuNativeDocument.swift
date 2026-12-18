import Foundation

@MainActor
enum FeishuNativeDocumentTests {
    static func run() async throws {
        let day = "2026-03-13"
        let start = Int(JournalInput.date(from: day)!.timeIntervalSince1970)
        let doc = URL(string: "https://sample.feishu.cn/docx/Doc_01?from=test")!
        let wiki = URL(string: "https://sample.feishu.cn/wiki/Node_01/")!
        let api = FeishuAPI(openID: "ou_author") { method, path, query, body in
            precondition(method == "GET" && body == nil)
            let params = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            switch path {
            case "/open-apis/wiki/v2/spaces/get_node":
                precondition(params["token"] == "Node_01")
                return ["node": ["obj_type": "docx", "obj_token": "Doc_01"]]
            case "/open-apis/docx/v1/documents/Doc_01/blocks":
                func block(_ kind: String, _ text: String, _ source: String? = nil) -> [String: Any] {
                    var elements: [[String: Any]] = [["text_run": ["content": text]]]
                    if let source {
                        let run: [String: Any] = ["content": "出处", "text_element_style": ["link": ["url": source]]]
                        elements.append(["text_run": run])
                    }
                    return [kind: ["elements": elements]]
                }
                if params["page_token"] == nil {
                    let link = "https://applink.feishu.cn/client/chat/open?openChatId=oc_topic&position=36"
                    return ["items": [block("page", "个人日志"), block("heading1", day),
                                      block("heading2", "工作"), block("bullet", "我回复「周五安排评审」。",
                                                                     link.addingPercentEncoding(withAllowedCharacters: .alphanumerics))],
                            "has_more": true, "page_token": "next+page"]
                }
                precondition(params["page_token"] == "next+page")
                let vc = "https://applink.feishu.cn/client/vctab/open?meetingId=12345"
                return ["items": [block("ordered", "方案评审会开始。", vc),
                                  block("bullet", "我在方案评审会发言。", vc),
                                  block("heading2", "生活"), block("text", "17:30 傍晚散步。"),
                                  block("heading2", "来源覆盖"), block("text", "测试资料"),
                                  block("heading1", "2026-03-12"), block("text", "其他日期")],
                        "has_more": false]
            case "/open-apis/im/v1/messages":
                precondition(params["container_id"] == "oc_topic" && params["start_time"] == String(start))
                precondition(params["end_time"] == String(start + 86_400))
                if params["page_token"] == nil {
                    return ["items": [], "has_more": true, "page_token": "messages2"]
                }
                precondition(params["page_token"] == "messages2")
                let message: [String: Any] = [
                    "chat_id": "oc_topic", "message_id": "om_1", "message_position": Int64(36),
                    "chat_default_name": "样例会话", "create_time": String((start + 571 * 60) * 1000),
                    "sender": ["id": "ou_author", "sender_type": "user", "id_type": "open_id"],
                    "msg_type": "text", "body": ["content": #"{"text":"周五安排评审"}"#]
                ]
                return ["items": [message], "has_more": false]
            case "/open-apis/vc/v1/meetings/12345":
                return ["meeting": ["id": "12345", "topic": "方案评审会", "start_time": String(start + 625 * 60)]]
            default: preconditionFailure("Unexpected endpoint: \(path)")
            }
        }
        let native = FeishuNativeDocument(api: api)
        let markdown = try await native.markdown(at: doc)
        let fromWiki = try await native.markdown(at: wiki)
        precondition(markdown == fromWiki)
        let parsed = try JournalInput.feishu(markdown, day: day, document: doc)
        precondition(parsed.coverage == "测试资料" && parsed.items.count == 4)
        let check = try await FeishuJournalVerification.check(parsed.items, day: day) { api }
        precondition(!check.needsSource && check.items.map(\.timeLabel) == ["09:31", "10:25", nil, "17:30"])
        precondition(check.items[0].evidence.first?.context == "样例会话")
        precondition(check.items.map(\.sentence) == parsed.items.map(\.sentence))
        precondition(check.items.map(\.section) == [.work, .work, .work, .life])

        enum Denied: Error { case expired }
        do {
            _ = try await FeishuJournalVerification.check(parsed.items, day: day) { throw Denied.expired }
            preconditionFailure("An expired native authorization must not fall back to the CLI")
        } catch Denied.expired {}
        let denied = FeishuAPI(openID: "ou_author") { _, _, _, _ in throw Denied.expired }
        let retry = try await FeishuJournalVerification.check(parsed.items, day: day) { denied }
        precondition(retry.needsSource && retry.items == parsed.items)
        let loop = FeishuAPI(openID: "ou_author") { _, _, _, _ in
            ["items": [], "has_more": true, "page_token": "same"]
        }
        do {
            _ = try await FeishuNativeDocument(api: loop).markdown(at: doc)
            preconditionFailure("Repeated page token must not return an incomplete document")
        } catch FeishuFailure.invalidResponse {}
        print("PASS native docx/wiki, pagination, anchored chat and meeting times, and authorization failures")
    }
}

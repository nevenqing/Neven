import Foundation

enum FeishuDailySource {
    struct Message: Decodable {
        let message_id: String
        let create_time: String
        let content: String?
        let message_app_link: String?
        let chat_name: String?
        let chat_id: String?
        let thread_id: String?
        let deleted: Bool?
    }
    struct Page: Decodable {
        let messages: [Message]
        let has_more: Bool
        let page_token: String?
    }
    struct Event: Decodable {
        struct Start: Decodable { let datetime: String? }
        let summary: String?
        let start_time: Start?
        let app_link: String?
        let self_rsvp_status: String?
    }
    struct Response<T: Decodable>: Decodable { let ok: Bool; let data: T? }
    struct Row: Encodable {
        let time: String
        let source: String
        let text: String
        let url: URL
        var chatID: String? = nil
        var threadID: String? = nil
        var messageID: String? = nil

        // Existing diaries keep the original URL as their import cursor.
        var key: String { url.absoluteString }
        var isSchedule: Bool { source == "仅日程安排" }
        var minute: Int? { JournalInput.minuteOfDay(time) }
    }

    static func read(day: String) async throws -> (rows: [Row], coverage: String) {
        guard WorkspaceConfiguration.current.localJournalSourcesEnabled else { throw IdeaSortFailure("当前日记仅使用本机记录。") }
        guard JournalInput.validDay(day) else { throw IdeaSortFailure("日记日期无效。") }
        let legacyCalendar = DiaryCalendarChoice.saved(.standard) == nil
        if let api = try await FeishuConnection.shared.authorizedAPI() {
            return try await readNative(day: day, api: api, includeCalendar: legacyCalendar)
        }
        guard let cli = FeishuAccountChatClient.findExecutable(),
              let user = try await FeishuJournalVerification.currentUserID(executable: cli),
              user.hasPrefix("ou_") else { throw IdeaSortFailure("请检查飞书 CLI 登录状态。") }
        let range = ["--as","user","--start",day + "T00:00:00+08:00","--end",day + "T23:59:59+08:00","--format","json"]
        func fetch<T: Decodable>(_ args: [String], _ type: T.Type) async throws -> T {
            try Task.checkCancellation()
            let output = try await FeishuAccountChatClient.request(cli, arguments: args + range)
            let response = try JSONDecoder().decode(Response<T>.self, from: output)
            guard response.ok, let data = response.data else { throw FeishuFailure.invalidResponse }
            return data
        }
        var rows = [Row]()
        var ids = Set<String>()
        for filter in ["--sender", "--at-chatter-ids"] {
            var cursor = [String]()
            var tokens = Set<String>()
            while true {
                let page = try await fetch(["im","+messages-search",filter,user,"--page-size","50"] + cursor, Page.self)
                for m in page.messages where m.create_time.hasPrefix(day + " ") && m.deleted != true {
                    guard ids.insert(m.message_id).inserted, let text = m.content, !text.isEmpty,
                          !text.hasPrefix("[Image:") else { continue }
                    guard let url = m.message_app_link.flatMap(URL.init(string:)), JournalInput.validFeishuURL(url)
                    else { throw IdeaSortFailure("飞书消息缺少可核验的链接。") }
                    let speaker = filter == "--sender" ? "我发送" : "提及我或全员"
                    rows.append(Row(time: String(m.create_time.dropFirst(11).prefix(5)),
                                    source: speaker + " " + (m.chat_name ?? "飞书聊天"),
                                    text: String(text.prefix(1800)), url: url, chatID: m.chat_id,
                                    threadID: m.thread_id, messageID: m.message_id))
                }
                guard page.has_more else { break }
                guard let token = page.page_token, !token.isEmpty, tokens.insert(token).inserted else {
                    throw IdeaSortFailure("飞书消息分页不完整。")
                }
                cursor = ["--page-token",token]
            }
        }
        let events = legacyCalendar ? try await fetch(["calendar","+agenda"], [Event].self) : []
        for event in events {
            guard let date = event.start_time?.datetime, date.hasPrefix(day + "T"),
                  let title = event.summary, let url = event.app_link.flatMap(URL.init(string:)),
                  JournalInput.validFeishuURL(url), event.self_rsvp_status != "decline" else { continue }
            rows.append(Row(time: String(date.dropFirst(11).prefix(5)), source: "仅日程安排", text: title, url: url))
        }
        return (rows.sorted { ($0.time,$0.key) < ($1.time,$1.key) },
                "直接读取飞书 · 本人发送及提及去重后共 \(ids.count) 条消息，\(events.count) 项日程。日程仅表示安排。")
    }

    private struct MessageRef {
        let row: Row
        let conversation: String?
        let identity: String

        init(_ row: Row) {
            self.row = row
            let params = URLComponents(url: row.url, resolvingAgainstBaseURL: false)?.queryItems
            func field(_ key: String) -> String? { params?.first { $0.name == key }?.value }
            let chat = (field("openChatId") ?? field("open_chat_id") ?? row.chatID).flatMap { $0.isEmpty ? nil : $0 }
            // Different conversations can have identical displayed names.
            let thread = row.threadID ?? field("open_thread_id") ?? field("openthreadid")
            conversation = chat.map { $0 + "/" + (thread ?? "") }
            if row.isSchedule {
                identity = "calendar/" + row.key
            } else if let chat, let position = field("position"), !position.isEmpty {
                identity = "chat/" + chat + "/" + position
            } else {
                identity = "message/" + (row.messageID ?? row.key)
            }
        }
    }

    static func memberKey(_ row: Row, day: String) -> String {
        JournalEvent.memberKey(day: day, source: .feishu, key: MessageRef(row).identity)
    }

    private static let chatter: Set<String> = [
        "收到", "好的", "好", "好哒", "好嘞", "ok", "okay", "嗯", "嗯嗯", "谢谢", "谢谢了", "辛苦", "辛苦了",
        "图片", "表情", "动画表情", "语音", "视频", "已读", "明白", "没问题", "明白了", "已收到", "收到啦",
        "哈哈", "哈哈哈", "哈哈哈哈", "好滴", "收到谢谢", "可以的", "了解", "了解了", "知道了", "可以", "加油", "赞"
    ]

    private static func useful(_ row: Row) -> Bool {
        let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.hasPrefix("[Image:"), !text.hasPrefix("<msg>"),
              text.range(of: #"(?:验证码|动态密码|校验码)\D{0,6}\d{4,8}"#, options: .regularExpression) == nil else {
            return false
        }
        if row.isSchedule { return true }
        let words = JournalEvent.words(in: text)
        return words.count > 1 && !chatter.contains(words) && words.contains(where: \.isLetter)
    }

    /// Group each chat independently before batching for the model.
    /// Split after a 20-minute gap or one hour from the start of a discussion.
    static func plan(_ rows: [Row], day: String) -> [JournalEvent] {
        let ordered = rows.filter(useful).map(MessageRef.init).sorted { lhs, rhs in
            let a = lhs.row, b = rhs.row
            // A search hit can occur in both the "sent" and "mentioned" feeds.
            if a.source.hasPrefix("我发送") != b.source.hasPrefix("我发送") { return a.source.hasPrefix("我发送") }
            return (a.minute ?? 1440, lhs.identity, a.key, a.source, a.text) <
                   (b.minute ?? 1440, rhs.identity, b.key, b.source, b.text)
        }
        var seen = Set<String>()
        let unique = ordered.filter { seen.insert($0.identity).inserted }.sorted {
            ($0.row.minute ?? 1440, $0.identity) < ($1.row.minute ?? 1440, $1.identity)
        }
        var groups = [[MessageRef]]()
        var current = [String: Int]()
        for ref in unique {
            guard !ref.row.isSchedule, let conversation = ref.conversation, let time = ref.row.minute else {
                groups.append([ref])
                continue
            }
            if let index = current[conversation],
               let start = groups[index].first?.row.minute, let end = groups[index].last?.row.minute,
               time - end <= 20, time - start < 60 {
                groups[index].append(ref)
            } else {
                current[conversation] = groups.count
                groups.append([ref])
            }
        }
        return groups.compactMap { group in
            guard let first = group.first?.row else { return nil }
            let messages = group.map { ref in
                JournalEvent.Message(time: ref.row.minute == nil ? "" : ref.row.time,
                                     speaker: ref.row.source, text: ref.row.text)
            }
            let links = group.map { ref in
                JournalEvidence.Link(title: ref.row.minute == nil ? "飞书来源" : ref.row.time, url: ref.row.url)
            }
            return JournalEvent(day: day, source: .feishu, keys: group.map(\.identity).sorted(), section: .work,
                                minuteOfDay: first.minute, context: first.source, links: links, messages: messages,
                                conversationID: first.chatID, threadID: first.threadID)
        }
    }
}

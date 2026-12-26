import Foundation

extension FeishuDailySource {
    // Both transports validate success and a data object first. instance_view
    // omits the items field on a quiet day. Never apply this to message pages.
    static func calendarInstances(_ page: [String: Any]) throws -> [[String: Any]] {
        if page.isEmpty { return [] }
        guard let items = page["items"] as? [[String: Any]],
              page["has_more"] == nil || page["has_more"] as? Bool == false else {
            throw FeishuFailure.invalidResponse
        }
        return items
    }


    static func readNative(day: String, api: FeishuAPI, includeCalendar: Bool = true) async throws -> (rows: [Row], coverage: String) {
        guard JournalInput.validDay(day), api.openID.hasPrefix("ou_") else { throw FeishuFailure.invalidResponse }
        return try await FeishuNativeDay(day: day, api: api).read(includeCalendar: includeCalendar)
    }
}

/// Search only the two user-authorized sets, then request each message once.
/// Never treat a missing batch or truncated page as an empty day.
private struct FeishuNativeDay {
    typealias Row = FeishuDailySource.Row
    typealias Object = [String: Any]

    let day: String
    let api: FeishuAPI
    private let start: Int64
    private let clock: DateFormatter

    init(day: String, api: FeishuAPI) throws {
        self.day = day
        self.api = api
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.calendar = Calendar(identifier: .gregorian)
        clock.timeZone = TimeZone(identifier: "Asia/Shanghai")
        clock.dateFormat = "yyyy-MM-dd"
        guard let date = clock.date(from: day) else { throw FeishuFailure.invalidResponse }
        start = Int64(date.timeIntervalSince1970)
        clock.dateFormat = "HH:mm"
        self.clock = clock
    }

    func read(includeCalendar: Bool) async throws -> (rows: [Row], coverage: String) {
        let sent = try await search("from_ids")
        let mentioned = try await search("at_chatter_ids")
        let ids = sent.union(mentioned).sorted()
        var rows = [Row]()
        for offset in stride(from: 0, to: ids.count, by: 50) {
            try Task.checkCancellation()
            let batch = ids.dropFirst(offset).prefix(50)
            let result = try await api.request("GET", "/open-apis/im/v1/messages/mget",
                                               query: batch.map { URLQueryItem(name: "message_ids", value: $0) })
            guard let items = result["items"] as? [Object] else { throw FeishuFailure.invalidResponse }
            var remaining = Set(batch)
            for item in items {
                guard let id = item["message_id"] as? String, remaining.remove(id) != nil else { continue }
                if let row = try message(item, id: id, sent: sent.contains(id), mentioned: mentioned.contains(id)) {
                    rows.append(row)
                }
            }
            guard remaining.isEmpty else { throw IdeaSortFailure("部分飞书消息未返回，请检查消息读取权限。") }
        }
        let messages = rows.count
        if includeCalendar { rows += try await appointments() }
        return (rows.sorted { ($0.time, $0.key) < ($1.time, $1.key) },
                "直接读取飞书 · 本人发送及提及去重后共 \(messages) 条消息，\(rows.count - messages) 项日程。日程仅表示安排。")
    }

    private func search(_ field: String) async throws -> Set<String> {
        let range = ["start_time": day + "T00:00:00+08:00", "end_time": day + "T23:59:59+08:00"]
        let filter: Object = [field: [api.openID], "time_range": range]
        var ids = Set<String>(), tokens = Set<String>()
        var query = [URLQueryItem(name: "page_size", value: "50")]
        while true {
            try Task.checkCancellation()
            let data = try await api.request("POST", "/open-apis/im/v1/messages/search",
                                             query: query, body: ["query": "", "filter": filter])
            guard let items = data["items"] as? [Any] else { throw FeishuFailure.invalidResponse }
            for item in items {
                // IM search returns metadata. Older search responses contain bare IDs.
                let hit = item as? Object
                let meta = hit?["meta_data"] as? Object
                guard let id = (item as? String) ?? (meta?["message_id"] as? String) ?? (hit?["message_id"] as? String),
                      id.hasPrefix("om_") else { throw FeishuFailure.invalidResponse }
                ids.insert(id)
            }
            let token = (data["page_token"] as? String) ?? (data["next_page_token"] as? String)
            guard data["has_more"] as? Bool ?? (token?.isEmpty == false) else { return ids }
            guard let token, !token.isEmpty, tokens.insert(token).inserted else {
                throw IdeaSortFailure("飞书消息分页不完整。")
            }
            query = [query[0], URLQueryItem(name: "page_token", value: token)]
        }
    }

    private func message(_ item: Object, id: String, sent: Bool, mentioned: Bool) throws -> Row? {
        guard item["deleted"] as? Bool != true else { return nil }
        guard let milliseconds = number(item["create_time"]), let kind = item["msg_type"] as? String else {
            throw FeishuFailure.invalidResponse
        }
        let seconds = milliseconds / 1_000
        guard (start..<(start + 86_400)).contains(seconds), kind == "text" || kind == "post" else { return nil }
        let sender = item["sender"] as? Object
        let author = sender?["id"] as? String
        let mine = author?.hasPrefix("ou_") == true ? author == api.openID : sent
        let mentions = item["mentions"] as? [Object] ?? []
        if !mine {
            guard mentioned else { return nil }
            let users = mentions.compactMap { mention -> String? in
                (mention["id"] as? String) ?? ((mention["id"] as? Object)?["open_id"] as? String)
            }
            if !users.isEmpty && !users.contains(api.openID) && !users.contains("all") { return nil }
        }
        guard let content = (item["body"] as? Object)?["content"] as? String else {
            throw FeishuFailure.invalidResponse
        }
        let chat = item["chat_id"] as? String
        let thread = (item["thread_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let name = (item["chat_default_name"] ?? item["chat_name"]) as? String
        let position = number(item["message_position"]).map(String.init)
        let message = FeishuChatClient.Message(messageId: id, messagePosition: position, chatDefaultName: name,
                                                msgType: kind, createTime: String(milliseconds), deleted: false,
                                                sender: .init(senderType: sender?["sender_type"] as? String ?? "user"),
                                                body: .init(content: content))
        guard let draft = message.draft else { return nil }
        var text = draft.text
        // Replace the longest placeholder first so @_user_1 cannot corrupt @_user_10.
        let names = mentions.compactMap { mention -> (String, String)? in
            guard let key = mention["key"] as? String, key.hasPrefix("@_user_"),
                  let label = mention["name"] as? String else { return nil }
            return (key, label)
        }
        for (key, label) in names.sorted(by: { $0.0.count > $1.0.count }) {
            text = text.replacingOccurrences(of: key, with: "@" + label)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let link = try messageLink(item, chat: chat, thread: thread, position: position)
        return Row(time: clock.string(from: draft.createdAt),
                   source: (mine ? "我发送 " : "提及我或全员 ") + (name ?? "飞书聊天"),
                   text: String(text.prefix(1800)), url: link, chatID: chat, threadID: thread, messageID: id)
    }

    private func number(_ value: Any?) -> Int64? {
        if let value = value as? String { return Int64(value) }
        return value as? Int64 ?? (value as? Int).map(Int64.init)
    }

    // Keep the exact links used by the existing import cursor. If the API omits
    // its App Link, use the same chat/thread positions as the Feishu client.
    private func messageLink(_ item: Object, chat: String?, thread: String?, position: String?) throws -> URL {
        if let raw = item["message_app_link"] as? String, !raw.isEmpty {
            guard let url = URL(string: raw), JournalInput.validFeishuURL(url) else { throw FeishuFailure.invalidResponse }
            return url
        }
        guard let chat, chat.hasPrefix("oc_") else { throw FeishuFailure.invalidResponse }
        var link = URLComponents()
        link.scheme = "https"
        link.host = "applink.feishu.cn"
        if let thread, let offset = number(item["thread_message_position"]) {
            link.path = "/client/thread/open"
            link.queryItems = [.init(name: "open_chat_id", value: chat), .init(name: "open_thread_id", value: thread),
                               .init(name: "openchatid", value: chat), .init(name: "openthreadid", value: thread),
                               .init(name: "thread_position", value: String(offset))]
        } else if let position {
            link.path = "/client/chat/open"
            link.queryItems = [.init(name: "openChatId", value: chat), .init(name: "position", value: position)]
        } else { throw IdeaSortFailure("飞书消息缺少可核验的链接。") }
        guard let url = link.url else { throw FeishuFailure.invalidResponse }
        return url
    }

    private func appointments() async throws -> [Row] {
        try Task.checkCancellation()
        // instance_view expands recurring meetings on the user's primary calendar.
        // It returns a bounded time range, not a paginated calendar list.
        let result = try await api.request("GET", "/open-apis/calendar/v4/calendars/primary/events/instance_view",
                                           query: [.init(name: "start_time", value: String(start)),
                                                   .init(name: "end_time", value: String(start + 86_399))])
        let items = try FeishuDailySource.calendarInstances(result)
        var seen = Set<String>()
        return items.compactMap { item in
            guard item["status"] as? String != "cancelled", item["self_rsvp_status"] as? String != "decline",
                  let timestamp = number((item["start_time"] as? Object)?["timestamp"]),
                  (start..<(start + 86_400)).contains(timestamp),
                  let title = item["summary"] as? String, !title.isEmpty,
                  let raw = item["app_link"] as? String, let url = URL(string: raw), JournalInput.validFeishuURL(url),
                  seen.insert((item["event_id"] as? String) ?? raw).inserted else { return nil }
            return Row(time: clock.string(from: Date(timeIntervalSince1970: Double(timestamp))),
                       source: "仅日程安排", text: title, url: url)
        }
    }
}

import Foundation

/// Read only the document and citations requested by the existing diary parser.
/// Plain-text export drops the heading levels and links used to verify a day.
struct FeishuNativeDocument {
    let api: FeishuAPI

    private static func validToken(_ value: String) -> Bool {
        value.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil
    }

    func markdown(at document: URL) async throws -> String {
        let parts = document.pathComponents
        guard JournalInput.validFeishuURL(document), parts.count == 3,
              ["docx", "wiki"].contains(parts[1]), Self.validToken(parts[2]) else {
            throw IdeaSortFailure("请输入飞书 docx 或 wiki 文档链接。")
        }
        var token = parts[2]
        if parts[1] == "wiki" {
            let data = try await api.request("GET", "/open-apis/wiki/v2/spaces/get_node",
                                             query: [URLQueryItem(name: "token", value: token)])
            guard let node = data["node"] as? [String: Any], node["obj_type"] as? String == "docx",
                  let id = node["obj_token"] as? String, Self.validToken(id) else {
                throw IdeaSortFailure("此知识库链接未指向可读取的飞书文档。")
            }
            token = id
        }
        var blocks = [String]()
        var seen = Set<String>()
        var query = [URLQueryItem(name: "page_size", value: "500")]
        while true {
            try Task.checkCancellation()
            let data = try await api.request("GET", "/open-apis/docx/v1/documents/\(token)/blocks", query: query)
            guard let items = data["items"] as? [[String: Any]] else { throw FeishuFailure.invalidResponse }
            blocks += items.compactMap(Self.markdownBlock)
            guard data["has_more"] as? Bool == true else { break }
            guard let next = data["page_token"] as? String, !next.isEmpty, seen.insert(next).inserted else {
                throw FeishuFailure.invalidResponse
            }
            query = [query[0], URLQueryItem(name: "page_token", value: next)]
        }
        return blocks.joined(separator: "\n\n")
    }

    private static let kinds = ["text", "bullet", "ordered", "todo", "quote", "code"] + (1...9).map { "heading\($0)" }

    private static func markdownBlock(_ block: [String: Any]) -> String? {
        // Only the journal's structural Markdown matters. Suppress the page
        // title and layout containers, which are not journal paragraphs.
        guard let kind = kinds.first(where: { block[$0] != nil }),
              let body = block[kind] as? [String: Any],
              let elements = body["elements"] as? [[String: Any]] else { return nil }
        let text = elements.map(markdownElement).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        if kind.hasPrefix("heading"), let level = Int(kind.dropFirst(7)) {
            return String(repeating: "#", count: min(6, level)) + " " + text
        }
        if ["bullet", "ordered", "todo"].contains(kind) { return "- " + text }
        return text
    }

    private static func markdownElement(_ element: [String: Any]) -> String {
        let text: String
        let raw: String?
        if let run = element["text_run"] as? [String: Any] {
            text = run["content"] as? String ?? ""
            let style = run["text_element_style"] as? [String: Any]
            raw = (style?["link"] as? [String: Any])?["url"] as? String
        } else if let doc = element["mention_doc"] as? [String: Any] {
            text = doc["title"] as? String ?? "飞书文档"
            raw = doc["url"] as? String
        } else {
            return (element["mention_user"] as? [String: Any])?["name"] as? String ?? ""
        }
        // Feishu may percent-encode the entire link. Avoid double decoding
        // already valid query parameters or trusting arbitrary URL schemes.
        guard let raw, let address = raw.hasPrefix("https://") ? raw : raw.removingPercentEncoding,
              let url = URL(string: address), JournalInput.validFeishuURL(url) else { return text }
        let label = text.isEmpty ? "来源" : text.replacingOccurrences(of: "]", with: "］").replacingOccurrences(of: "\n", with: " ")
        return "[\(label)](\(url.absoluteString.replacingOccurrences(of: ")", with: "%29")))"
    }

    func page(chatID: String, start: Int, end: Int, pageToken: String?) async throws -> FeishuChatClient.Page {
        var query = [
            URLQueryItem(name: "container_id_type", value: "chat"),
            URLQueryItem(name: "container_id", value: chatID),
            URLQueryItem(name: "start_time", value: String(start)),
            URLQueryItem(name: "end_time", value: String(end)),
            URLQueryItem(name: "sort_type", value: "ByCreateTimeAsc"),
            URLQueryItem(name: "page_size", value: "50")
        ]
        if let pageToken { query.append(.init(name: "page_token", value: pageToken)) }
        var data = try await api.request("GET", "/open-apis/im/v1/messages", query: query)
        guard var messages = data["items"] as? [[String: Any]] else { throw FeishuFailure.invalidResponse }
        for i in messages.indices {
            if let chat = messages[i]["chat_id"] as? String, chat != chatID { throw FeishuFailure.invalidResponse }
            for field in ["message_position", "create_time"] {
                if let value = messages[i][field] as? Int64 { messages[i][field] = String(value) }
            }
        }
        data["items"] = messages
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(FeishuChatClient.Page.self, from: JSONSerialization.data(withJSONObject: data))
    }

    func meetings(_ ids: [String], dayStart: Int) async throws -> [String: FeishuJournalVerification.Candidate] {
        var found = [String: FeishuJournalVerification.Candidate]()
        for id in ids {
            try Task.checkCancellation()
            guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { throw FeishuFailure.invalidResponse }
            let data = try await api.request("GET", "/open-apis/vc/v1/meetings/\(id)")
            guard let meeting = data["meeting"] as? [String: Any],
                  meeting["id"] as? String == id,
                  let topic = meeting["topic"] as? String,
                  let start = meeting["start_time"] as? String,
                  let seconds = Int(start) else { throw FeishuFailure.invalidResponse }
            guard (dayStart..<(dayStart + 86_400)).contains(seconds) else { continue }
            let minute = (seconds - dayStart) / 60
            let time = String(format: "%02d:%02d", minute / 60, minute % 60)
            found[id] = .init(time: time, source: topic, text: "实际会议：\(topic)，开始 \(time)", speaker: nil)
        }
        return found
    }
}

import Foundation

enum FeishuJournalVerification {
    private struct Anchor: Hashable {
        let chatID: String?
        let position: String?
        let meetingID: String?

        init?(url: URL) {
            guard url.host == "applink.feishu.cn" || url.host == "applink.larksuite.com",
                  let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            if url.path == "/client/chat/open", let chat = value("openChatId"), chat.hasPrefix("oc_"),
               let index = value("position"), !index.isEmpty, index.allSatisfy(\.isNumber) {
                chatID = chat
                position = index
                meetingID = nil
            } else if url.path == "/client/vctab/open", let meeting = value("meetingId"),
                      !meeting.isEmpty, meeting.allSatisfy(\.isNumber) {
                chatID = nil
                position = nil
                meetingID = meeting
            } else { return nil }
        }
    }

    struct Candidate {
        let time: String
        let source: String
        let text: String
        let speaker: String?
        var minute: Int? { JournalInput.minuteOfDay(time) }
    }

    struct Check {
        let items: [JournalItem]
        var needsSource: Bool = false
        var needsAnalysis: Bool = false
    }

    static func check(_ input: [JournalItem], day: String) async throws -> Check {
        try await check(input, day: day) {
            guard WorkspaceConfiguration.current.localJournalSourcesEnabled else {
                throw IdeaSortFailure("当前日记仅使用本机记录。")
            }
            return try await FeishuConnection.shared.authorizedAPI()
        }
    }

    static func check(_ input: [JournalItem], day: String,
                      authorizedAPI: () async throws -> FeishuAPI?) async throws -> Check {
        guard let date = JournalInput.date(from: day) else { throw IdeaSortFailure("日记日期无效。") }
        var items = input
        // An explicit diary clock or period belongs to the authored event.
        // A message sent later must not replace it with the time of a link.
        for index in items.indices where items[index].timeLabel == nil {
            items[index].timePeriod = statedPeriod(items[index].sentence)
        }
        let anchors: [[Anchor]] = items.map { item in
            guard item.timeLabel == nil else { return [] }
            return item.evidence.flatMap(\.links).compactMap { Anchor(url: $0.url) }
        }
        let all = Set(anchors.flatMap { $0 })
        guard !all.isEmpty else { return Check(items: items) }
        let start = Int(date.timeIntervalSince1970)
        let ownID: String?
        let readPage: (String, Int, Int, String?) async throws -> FeishuChatClient.Page
        let readMeetings: ([String]) async throws -> [String: Candidate]
        // Choose one identity for the whole verification. A failed authorization
        // or read must never switch to an unrelated account on the machine.
        if let api = try await authorizedAPI() {
            let reader = FeishuNativeDocument(api: api)
            ownID = api.openID
            readPage = reader.page
            readMeetings = { try await reader.meetings($0, dayStart: start) }
        } else {
            guard let executable = FeishuAccountChatClient.findExecutable() else { throw FeishuFailure.accountToolMissing }
            let client = FeishuAccountChatClient(executable: executable)
            ownID = try await currentUserID(executable: executable)
            readPage = { try await client.page(chatID: $0, start: $1, end: $2, pageToken: $3) }
            readMeetings = { try await meetings($0, day: day, executable: executable) }
        }
        var found: [Anchor: Candidate] = [:]
        var retry = false
        for (chat, links) in Dictionary(grouping: all.filter { $0.chatID != nil }, by: { $0.chatID! }) {
            do {
                let messages = try await messages(in: chat, dayStart: start, positions: Set(links.compactMap(\.position)),
                                                  ownID: ownID, readPage: readPage)
                for anchor in links {
                    if let position = anchor.position, let message = messages[position] { found[anchor] = message }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { retry = true }
        }
        let meetingIDs = all.compactMap(\.meetingID).sorted()
        if !meetingIDs.isEmpty {
            do {
                let meetings = try await readMeetings(meetingIDs)
                for anchor in all {
                    if let id = anchor.meetingID, let meeting = meetings[id] { found[anchor] = meeting }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { retry = true }
        }
        for index in items.indices where !anchors[index].isEmpty {
            let evidence = anchors[index].compactMap { found[$0] }
            if let match = verifiedCandidate(for: items[index].sentence, in: evidence) {
                items[index].minuteOfDay = match.minute
                items[index].evidence[0].context = match.source
            }
        }
        return Check(items: items, needsSource: retry)
    }

    private static func statedPeriod(_ text: String) -> JournalTimePeriod? {
        let sentence = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["", "我", "今天", "我今天"]
        for period in JournalTimePeriod.allCases {
            for prefix in prefixes where sentence.hasPrefix(prefix + period.rawValue) {
                let rest = sentence.dropFirst(prefix.count + period.rawValue.count)
                    .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
                guard !rest.isEmpty, !["要", "将", "拟", "预计", "准备", "计划", "打算", "待"].contains(where: rest.hasPrefix)
                else { return nil }
                return period
            }
        }
        return nil
    }

    /// An explicit, matching communication can take its original minute. Avoid
    /// inferring when someone read a file, attended a meeting or completed work.
    static func verifiedCandidate(for text: String, in evidence: [Candidate]) -> Candidate? {
        func normalized(_ input: String) -> String { input.lowercased().filter { $0.isLetter || $0.isNumber } }
        let sentence = normalized(text)
        let communication = ["发给", "发送", "发了", "询问", "回复", "答复", "确认", "提议", "建议", "通知", "说明", "提出"]
        let matches = evidence.filter { candidate in
            guard candidate.minute != nil else { return false }
            if candidate.speaker == nil {
                // The VC API confirms the meeting start, not attendance or speech.
                let topic = normalized(candidate.source)
                return topic.count >= 3 && [topic + "开始", topic + "召开", "召开了" + topic].contains(sentence)
            }
            guard sentence.hasPrefix("我"), candidate.speaker == "我",
                  communication.contains(where: { sentence.dropFirst().hasPrefix($0) }) else { return false }
            let quote = normalized(candidate.text)
            return quote.count >= 4 && sentence.hasSuffix(quote)
        }
        // Ambiguous or unrelated links should leave the minute blank.
        guard Set(matches.compactMap(\.minute)).count == 1 else { return nil }
        return matches.min { ($0.source, $0.text) < ($1.source, $1.text) }
    }

    static func currentUserID(executable: URL) async throws -> String? {
        struct Status: Decodable {
            struct Identity: Decodable { let openId: String?; let status: String? }
            let identities: [String: Identity]?
        }
        do {
            let data = try await FeishuAccountChatClient.request(executable, arguments: ["auth", "status", "--json"])
            let user = try JSONDecoder().decode(Status.self, from: data).identities?["user"]
            // The CLI may still report an openId after losing its user grant.
            if user?.status == "missing" { throw FeishuOAuth.Failure.authorization }
            return user?.openId
        } catch is CancellationError { throw CancellationError() }
        catch FeishuOAuth.Failure.authorization { throw FeishuOAuth.Failure.authorization }
        catch { return nil }
    }

    private static func messages(in chat: String, dayStart: Int, positions: Set<String>, ownID: String?,
                                 readPage: (String, Int, Int, String?) async throws -> FeishuChatClient.Page) async throws
        -> [String: Candidate] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = WeChatJournalStore.timeZone
        formatter.dateFormat = "HH:mm"
        var result: [String: Candidate] = [:]
        var token: String?
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            let page = try await readPage(chat, dayStart, dayStart + 86_400, token)
            for message in page.items ?? [] {
                guard let position = message.messagePosition, positions.contains(position),
                      let draft = message.draft, !draft.text.isEmpty else { continue }
                guard (Double(dayStart)..<Double(dayStart + 86_400)).contains(draft.createdAt.timeIntervalSince1970) else { continue }
                let speaker = ownID.map { message.sender?.id == $0 ? "我" : "其他发言人" } ?? "身份未核实"
                result[position] = Candidate(time: formatter.string(from: draft.createdAt), source: message.chatDefaultName ?? "飞书会话",
                                             text: String(draft.text.prefix(1000)), speaker: speaker)
            }
            guard page.hasMore == true, result.count < positions.count else { break }
            guard let next = page.pageToken, !next.isEmpty, seen.insert(next).inserted else {
                throw FeishuFailure.invalidResponse
            }
            token = next
        } while token != nil
        return result
    }

    private static func meetings(_ ids: [String], day: String, executable: URL) async throws -> [String: Candidate] {
        struct Response: Decodable {
            struct Payload: Decodable {
                struct Meeting: Decodable { let meetingId: String; let topic: String; let startTime: String; let endTime: String }
                let meetings: [Meeting]
            }
            let ok: Bool
            let data: Payload?
        }
        let output = try await FeishuAccountChatClient.request(executable, arguments: [
            "vc", "+detail", "--meeting-ids", ids.joined(separator: ","), "--as", "user", "--format", "json"
        ])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(Response.self, from: output)
        guard response.ok, let rows = response.data?.meetings else { throw FeishuFailure.invalidResponse }
        var result: [String: Candidate] = [:]
        for row in rows where row.startTime.hasPrefix(day + " ") {
            let time = String(row.startTime.dropFirst(day.count + 1).prefix(5))
            result[row.meetingId] = Candidate(time: time, source: row.topic,
                                              text: "实际会议：\(row.topic)，开始 \(row.startTime)，结束 \(row.endTime)", speaker: nil)
        }
        return result
    }
}

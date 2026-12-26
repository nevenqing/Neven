import CoreFoundation
import CryptoKit
import Foundation

/// A read-only consumer of daily exports. Producers can atomically publish manifest.json
/// after messages.json to declare exactly which bytes cover the entire Shanghai day.
enum WeChatJournalDailyExport {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private struct Receipt: Decodable {
        let day: String
        let timezone: String
        let complete: Bool
        let message_count: Int
        let messages_sha256: String
    }

    private struct ID: Hashable {
        let account: String
        let conversation: String
        let record: String
    }

    private struct Run: Decodable {
        struct Identity: Decodable { let id: String; let verified: Bool }
        let source_identity: Identity
        let date, timezone, snapshot_created_at: String
        let export_complete, reused_snapshot: Bool
        let schema_version, pages, unique_messages: Int
    }

    private enum Access {
        case legacy(String?)
        case subscription(String?)

        func verify(_ source: String) throws -> String? {
            guard case .subscription(let expected) = self else { return nil }
            let actual = digest(Data(source.utf8))
            if let expected, actual != expected {
                throw Failure("这一天的微信导出与绑定账号不一致，已暂停读取。")
            }
            return actual
        }
    }

    private typealias Export = (day: WeChatJournalSourceDay, fingerprint: String?)

    static func read(day: Date, root: URL, expectedSource: String? = nil) throws -> WeChatJournalSourceDay? {
        try read(day: day, root: root, access: .legacy(expectedSource))?.day
    }

    static func inspectSubscription(day: Date, root: URL) throws -> (fingerprint: String, count: Int) {
        let result = try subscription(day: day, root: root)
        guard let fingerprint = result.fingerprint else {
            throw Failure("这份空导出缺少账号信息，首次连接需要带有来源标识的完整导出。")
        }
        return (fingerprint, result.day.messages.count)
    }

    static func readSubscription(day: Date, root: URL, fingerprint: String, requiredBatch: URL? = nil) throws -> WeChatJournalSourceDay {
        guard fingerprint.utf8.count == 64, fingerprint.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw Failure("微信导出来源未绑定，请重新连接。")
        }
        // Only a verified zero-row flat export can lack an identity after validation.
        return try subscription(day: day, root: root, fingerprint: fingerprint.lowercased(), requiredBatch: requiredBatch).day
    }

    private static func subscription(day: Date, root: URL, fingerprint: String? = nil, requiredBatch: URL? = nil) throws -> Export {
        do {
            guard root.isFileURL else { throw Failure("请选择本机的按日导出根目录。") }
            let info = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else {
                throw Failure("请选择按日导出的原始根目录。")
            }
            guard let result = try read(day: day, root: root, access: .subscription(fingerprint), requiredBatch: requiredBatch),
                  !result.day.needsSourceRefresh else {
                throw Failure("还没有这一天的完整微信导出。请确认选中的是各日期的上级文件夹，待来源工具更新后再检查。")
            }
            return result
        } catch let failure as Failure { throw failure }
        catch is CancellationError { throw CancellationError() }
        catch { throw Failure("无法读取微信导出，请检查目录是否可用或重新授权。") }
    }

    private static func read(day: Date, root: URL, access: Access, requiredBatch: URL? = nil) throws -> Export? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let interval = calendar.dateInterval(of: .day, for: day)!
        if case .subscription = access, interval.end > .now {
            throw Failure("这一天尚未结束，请选择已发布完整导出的日期。")
        }
        let local = calendar.dateComponents([.year, .month, .day], from: day)
        let dayName = String(format: "%04d-%02d-%02d", local.year!, local.month!, local.day!)
        let fm = FileManager.default
        let folder: URL
        if case .legacy = access,
           root.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
           fm.fileExists(atPath: root.appendingPathComponent("messages.json").path) {
            guard root.lastPathComponent == dayName else {
                return (.init(messages: [], latest: nil, coverage: "所选文件夹只包含 " + root.lastPathComponent + " 的导出。每日同步可选择其上一级文件夹。", needsSourceRefresh: true), nil)
            }
            folder = root
        } else {
            folder = root.appendingPathComponent(dayName, isDirectory: true)
        }
        guard fm.fileExists(atPath: folder.path) else { return nil }
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Failure("按日聊天导出目录是符号链接，请选择原始目录。")
        }
        let runs = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("run-") }
        if !runs.isEmpty {
            var bound: String?
            if case .legacy(let expectedSource) = access {
                let config = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/wechat-diary/config.json")
                struct BindingConfig: Decodable { let expected_source_id: String }
                bound = expectedSource ?? (try? JSONDecoder().decode(BindingConfig.self,
                    from: readFile(config, byteLimit: 65536)))?.expected_source_id
                guard bound?.isEmpty == false else { throw Failure("未配置微信日记的来源身份。") }
            } else if fm.fileExists(atPath: folder.appendingPathComponent("manifest.json").path),
                      fm.fileExists(atPath: folder.appendingPathComponent("messages.json").path) {
                throw Failure("这一天同时存在两种微信导出，请仅保留一种导出格式。")
            }
            var candidates: [(URL, Run, Date)] = []
            let iso = ISO8601DateFormatter()
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            for run in runs {
                guard let info = try? run.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      info.isDirectory == true, info.isSymbolicLink != true,
                      let receipt = try? JSONDecoder().decode(Run.self, from: readFile(run.appendingPathComponent("manifest.json"), byteLimit: 131072)),
                      receipt.schema_version == 1, receipt.export_complete, !receipt.reused_snapshot,
                      receipt.pages > 0, receipt.date == dayName, receipt.timezone == "Asia/Shanghai",
                      receipt.source_identity.verified,
                      let stamp = fractional.date(from: receipt.snapshot_created_at) ?? iso.date(from: receipt.snapshot_created_at),
                      stamp >= interval.end, stamp <= Date.now.addingTimeInterval(300) else { continue }
                let id = receipt.source_identity.id
                if let bound {
                    guard bound == id else { continue }
                } else {
                    guard string(id) == id else { throw Failure("微信导出的来源身份无效。") }
                    if let first = candidates.first, first.1.source_identity.id != id {
                        throw Failure("这一天的微信导出批次来自多个账号，请为每个账号使用独立的导出目录。")
                    }
                }
                candidates.append((run, receipt, stamp))
            }
            guard let best = candidates.max(by: { ($0.2, $0.0.lastPathComponent) < ($1.2, $1.0.lastPathComponent) }) else {
                throw Failure("没有覆盖当天且身份匹配的完整微信导出，等待重新发布。")
            }
            if let requiredBatch, best.0.lastPathComponent != requiredBatch.lastPathComponent {
                throw Failure("微信素材批次已变化，请重新检查。")
            }
            return try parse(best.0, root: root, interval: interval, dayName: dayName, run: best.1, access: access)
        }
        guard requiredBatch == nil, fm.fileExists(atPath: folder.appendingPathComponent("messages.json").path) else { return nil }
        return try parse(folder, root: root, interval: interval, dayName: dayName, run: nil, access: access)
    }

    private static func parse(_ folder: URL, root: URL, interval: DateInterval, dayName: String,
                              run: Run?, access: Access) throws -> Export? {
        // Batch receipts carry the account before any messages are read. Flat files
        // declare it in each row, so verify the first and require the rest to match.
        var fingerprint = try run.flatMap { try access.verify($0.source_identity.id) }
        let fm = FileManager.default
        let file = folder.appendingPathComponent("messages.json")
        let data = try readFile(file, byteLimit: 128 * 1024 * 1024)
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw Failure("按日聊天导出的 messages.json 无法解析，等待完整文件。")
        }
        // A directly selected folder can also contain the existing per-conversation JSON format.
        if let envelope = json as? [String: Any], envelope["messages"] != nil, folder == root { return nil }
        guard let records = json as? [Any] else {
            throw Failure("按日聊天导出的 messages.json 应为消息数组。")
        }
        let timestamps = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        var found = [ID: WeChatJournalMessage]()
        var latest: Date?
        var sourceAccount: String?
        var invalid = 0
        var duplicates = 0
        for record in records {
            try Task.checkCancellation()
            guard let row = record as? [String: Any], row["kind"] as? String == "message",
                  let account = string(row["account_id"]),
                  let date = timestamp(row, timestamps, fractional),
                  date >= interval.start, date < interval.end, date <= Date.now.addingTimeInterval(300),
                  let type = integer(row["message_type"]) else { invalid += 1; continue }
            if let run, account != run.source_identity.id { throw Failure("微信记录与导出账号不一致。") }
            if let sourceAccount, sourceAccount != account {
                throw Failure("这份按日聊天导出包含多个微信账号，请为每个账号使用独立的导出目录。")
            }
            if run == nil, sourceAccount == nil { fingerprint = try access.verify(account) }
            sourceAccount = account
            latest = max(date, latest ?? date)
            guard type == 1 else { continue }
            guard let chat = string(row["conversation_id"]) else { invalid += 1; continue }
            if chat.hasPrefix("gh_") || chat == "newsapp" || chat == "brandsessionholder" { continue }
            let state = row["content_state"] as? String
            guard state == nil || state == "text" || state == "zstd-utf8",
                  var text = string(row["text"]),
                  let key = string(row["record_id"]) ?? string(row["remote_id"]) else {
                invalid += 1; continue
            }
            if run != nil && bool(row["is_system"]) == true { continue }
            let selfFlag = run == nil ? bool(row["is_self"]) : bool(row["authored_by_self"])
            let senderID = string(row["sender_id"])
            let speaker = string(row["sender"]) ?? senderID
            let group = row["conversation_kind"] as? String == "group" || chat.hasSuffix("@chatroom")
            if group, let senderID, text.hasPrefix(senderID + ":\n") {
                text = String(text.dropFirst(senderID.count + 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !text.isEmpty, !text.hasPrefix("<?xml"), !text.hasPrefix("<msg>") else { continue }
            guard selfFlag == true || (speaker != nil && row["sender_resolution"] as? String != "unresolved") else { continue }
            let recordID: String
            if let serverID = string(row["server_id"]), serverID != "0" { recordID = "server:" + serverID }
            else { recordID = "record:" + key }
            let unique = ID(account: account, conversation: chat, record: recordID)
            var message = WeChatJournalMessage(time: date, chat: string(row["conversation"]) ?? chat,
                                                speaker: selfFlag == true ? "我" : speaker ?? "",
                                                isSelf: selfFlag, text: text)
            message.conversationID = account + "/" + chat
            message.isGroup = group
            message.serverID = string(row["server_id"]).flatMap { $0 == "0" ? nil : $0 }
            message.senderID = senderID
            if let previous = found[unique] {
                if previous != message { invalid += 1 } else { duplicates += 1 }
            } else { found[unique] = message }
        }
        var notes = ["按日微信导出 · " + dayName, "共 \(records.count) 条，采用 \(found.count) 条文本"]
        if duplicates > 0 { notes.append("已去重 \(duplicates) 条") }
        if invalid > 0 { notes.append("有 \(invalid) 条格式、日期或记录标识异常") }
        let manifest = folder.appendingPathComponent("manifest.json")
        var complete = false
        if let run {
            guard records.count == run.unique_messages, invalid == 0 else { throw Failure("微信导出数量或内容异常，等待重新发布。") }
            complete = true
            notes.append("本机主库快照已遍历，未合并 WAL，手机同步情况未知，仅整理文本")
        } else if fm.fileExists(atPath: manifest.path) {
            let bytes = try readFile(manifest, byteLimit: 128 * 1024)
            if let receipt = try? JSONDecoder().decode(Receipt.self, from: bytes),
               receipt.complete, receipt.day == dayName, receipt.timezone == "Asia/Shanghai",
               receipt.message_count == records.count, interval.end <= .now,
               receipt.messages_sha256.lowercased() == digest(data),
               invalid == 0 { complete = true }
            notes.append(complete ? "已核对整日导出回执" : "整日导出回执未能确认当前文件完整")
        } else { notes.append("缺少整日导出回执，当天覆盖尚待确认") }
        let sorted = found.values.sorted {
            if $0.time != $1.time { return $0.time < $1.time }
            if $0.conversationID != $1.conversationID { return ($0.conversationID ?? "") < ($1.conversationID ?? "") }
            if $0.speaker != $1.speaker { return $0.speaker < $1.speaker }
            return $0.text < $1.text
        }
        return (.init(messages: sorted, latest: latest, coverage: notes.joined(separator: "；"), needsSourceRefresh: !complete),
                fingerprint)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue == Double(number.int64Value) else { return nil }
        return number.int64Value
    }

    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func timestamp(_ row: [String: Any], _ standard: ISO8601DateFormatter,
                                  _ fractional: ISO8601DateFormatter) -> Date? {
        if let iso = string(row["occurred_at"]) {
            guard let date = standard.date(from: iso) ?? fractional.date(from: iso) else { return nil }
            if let seconds = integer(row["raw_create_time"]), abs(date.timeIntervalSince1970 - Double(seconds)) >= 1 { return nil }
            return date
        }
        return integer(row["raw_create_time"]).map { Date(timeIntervalSince1970: Double($0)) }
    }

    private static func readFile(_ file: URL, byteLimit: Int) throws -> Data {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= byteLimit else {
            throw Failure("按日聊天导出文件过大或不是普通文件：" + file.lastPathComponent)
        }
        do { return try Data(contentsOf: file) }
        catch { throw Failure("无法读取按日聊天导出文件：" + file.lastPathComponent) }
    }
}

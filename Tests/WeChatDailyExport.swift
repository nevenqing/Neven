import CryptoKit
import Foundation

@main
struct WeChatDailyExportTest {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let dayName = "2024-09-10"
        let folder = root.appendingPathComponent(dayName, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let date = ISO8601DateFormatter().date(from: "2024-09-10T12:00:00+08:00")!
        let file = folder.appendingPathComponent("messages.json")
        let manifest = folder.appendingPathComponent("manifest.json")
        func read(_ path: URL) throws -> WeChatJournalSourceDay { try WeChatJournalDailyExport.read(day: date, root: path)! }
        let fingerprint = SHA256.hash(data: Data("a".utf8)).map { String(format: "%02x", $0) }.joined()
        func inspect(_ path: URL) throws -> (fingerprint: String, count: Int) {
            try WeChatJournalDailyExport.inspectSubscription(day: date, root: path)
        }
        func subscribed(_ day: Date) throws -> WeChatJournalSourceDay {
            try WeChatJournalDailyExport.readSubscription(day: day, root: root, fingerprint: fingerprint)
        }
        func rejectsSubscription() {
            precondition((try? inspect(root)) == nil)
            precondition((try? subscribed(date)) == nil)
        }
        func write(_ object: Any) throws -> Data {
            let data = try JSONSerialization.data(withJSONObject: object)
            try data.write(to: file, options: .atomic)
            return data
        }
        func writeReceipt(_ data: Data, _ count: Int, _ timeZone: String = "Asia/Shanghai") throws {
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let receipt: [String: Any] = ["day": dayName, "timezone": timeZone, "complete": true,
                                          "message_count": count, "messages_sha256": hash]
            try JSONSerialization.data(withJSONObject: receipt).write(to: manifest, options: .atomic)
        }
        var group: [String: Any] = [
            "kind": "message", "message_type": 1, "raw_create_time": Int(date.timeIntervalSince1970),
            "record_id": "r1", "server_id": "42", "account_id": "a", "conversation_id": "room@chatroom",
            "conversation_kind": "group", "conversation": "同名", "sender_id": "s", "sender": "发送人",
            "is_self": false, "text": "s:\n约定明天讨论", "content_state": "zstd-utf8"
        ]
        var single = group
        single["conversation_id"] = "peer"
        single["conversation_kind"] = "contact-or-service"
        single["is_self"] = true
        single["text"] = "我已回复"
        single["occurred_at"] = "2024-09-10T04:00:00.123Z"
        var attachment = group
        attachment["message_type"] = 3
        var unknown = group
        unknown["record_id"] = "unknown"
        unknown["sender_resolution"] = "unresolved"
        var service = group
        service["conversation_id"] = "gh_notice"
        let rows = [group, group, single, attachment, unknown, service]
        let bytes = try write(rows)
        rejectsSubscription()
        let unverified = try read(root)
        precondition(unverified.needsSourceRefresh && unverified.messages.count == 2)
        let fromGroup = unverified.messages.first { $0.isGroup }!
        precondition(fromGroup.text == "约定明天讨论" && fromGroup.speaker == "发送人" && fromGroup.isSelf == false)
        let fromSelf = unverified.messages.first { $0.isSelf == true }!
        precondition(fromSelf.speaker == "我" && fromGroup.chat == fromSelf.chat && fromGroup.conversationID != fromSelf.conversationID)
        try writeReceipt(bytes, rows.count)
        let binding = try inspect(root)
        precondition(binding.fingerprint == fingerprint && binding.count == 2)
        precondition((try? inspect(folder)) == nil)
        precondition((try? subscribed(date))?.messages == unverified.messages)
        precondition((try? WeChatJournalDailyExport.readSubscription(day: date, root: root, fingerprint: "")) == nil)
        var result = try read(folder)
        precondition(!result.needsSourceRefresh && result.latest == fromSelf.time)
        try writeReceipt(bytes, rows.count, "UTC")
        rejectsSubscription()
        result = try read(folder)
        precondition(result.needsSourceRefresh)
        try writeReceipt(bytes, rows.count)
        let oldDate = date.addingTimeInterval(-86400)
        precondition((try? subscribed(oldDate)) == nil)
        let wrongDay = try WeChatJournalDailyExport.read(day: oldDate, root: folder)!
        precondition(wrongDay.needsSourceRefresh && wrongDay.messages.isEmpty)
        group["raw_create_time"] = Int(oldDate.timeIntervalSince1970)
        let badDates = try write([single, group])
        try writeReceipt(badDates, 2)
        rejectsSubscription()
        result = try read(root)
        precondition(result.needsSourceRefresh && result.messages.count == 1)
        let empty = try write([])
        rejectsSubscription()
        result = try read(folder)
        precondition(result.needsSourceRefresh && result.messages.isEmpty)
        try writeReceipt(empty, 0)
        precondition((try? inspect(root)) == nil)
        precondition((try? subscribed(date))?.messages.isEmpty == true)
        result = try read(root)
        precondition(!result.needsSourceRefresh && result.messages.isEmpty)
        var otherAccount = single
        otherAccount["account_id"] = "another-user"
        var anonymous = single
        anonymous["account_id"] = nil
        try writeReceipt(write([anonymous]), 1)
        rejectsSubscription()
        _ = try write([single])
        rejectsSubscription() // Same receipt count, different content.
        try writeReceipt(write([otherAccount]), 1)
        do { _ = try subscribed(date); preconditionFailure("不可接受其他账号的文本") }
        catch { precondition(!error.localizedDescription.contains("another-user")) }
        try writeReceipt(write([single, otherAccount]), 2)
        rejectsSubscription()
        do { _ = try read(root); preconditionFailure("混入两个账号不应共用一个日记身份") }
        catch { precondition(error.localizedDescription.contains("多个微信账号")) }
        try Data("{".utf8).write(to: file)
        do { _ = try read(root); preconditionFailure("损坏的 JSON 不应成功") }
        catch { precondition(error.localizedDescription.contains("无法解析")) }
        _ = try write(["chat_name": "既有导出格式", "messages": [] as [Any]])
        let legacy = try WeChatJournalDailyExport.read(day: date, root: folder)
        precondition(legacy == nil)
        rejectsSubscription()
        try fm.removeItem(at: file)
        try fm.removeItem(at: manifest)
        let run = folder.appendingPathComponent("run-1")
        try fm.createDirectory(at: run, withIntermediateDirectories: true)
        single["authored_by_self"] = true
        try JSONSerialization.data(withJSONObject: [single]).write(to: run.appendingPathComponent("messages.json"))
        var report: [String: Any] = ["schema_version": 1, "source_identity": ["verified": true, "id": "a"] as [String: Any],
            "date": dayName, "timezone": "Asia/Shanghai", "snapshot_created_at": "2024-09-11T00:01:00+08:00",
            "export_complete": true, "reused_snapshot": false, "pages": 1, "unique_messages": 1]
        func publish() throws {
            try JSONSerialization.data(withJSONObject: report).write(to: run.appendingPathComponent("manifest.json"))
        }
        try publish()
        let skill = try WeChatJournalDailyExport.read(day: date, root: root, expectedSource: "a")!
        precondition(!skill.needsSourceRefresh && skill.messages.first?.isSelf == true)
        let runBinding = try inspect(root)
        precondition(runBinding.fingerprint == fingerprint && runBinding.count == 1)
        precondition((try? subscribed(date))?.messages == skill.messages)
        try writeReceipt(write([otherAccount]), 1)
        rejectsSubscription()
        try fm.removeItem(at: file)
        try fm.removeItem(at: manifest)
        func rejects(_ account: String) {
            let result = try? WeChatJournalDailyExport.read(day: date, root: root, expectedSource: account)
            precondition(result == nil)
        }
        rejects("other")
        for (field, bad) in [("unique_messages", 2 as Any), ("reused_snapshot", true), ("export_complete", false),
                             ("snapshot_created_at","2024-09-10T15:01:00+08:00"),
                             ("source_identity", ["verified": true, "id": " "] as [String: Any]),
                             ("source_identity", ["verified": false, "id": "a"] as [String: Any])] {
            let original = report[field]
            report[field] = bad
            try publish()
            rejects("a")
            rejectsSubscription()
            report[field] = original
        }
        report["unique_messages"] = 0
        try Data("[]".utf8).write(to: run.appendingPathComponent("messages.json"))
        try publish()
        let zero = try inspect(root)
        precondition(zero.fingerprint == fingerprint && zero.count == 0)
        precondition((try? subscribed(date))?.messages.isEmpty == true)
        let second = folder.appendingPathComponent("run-2")
        try fm.copyItem(at: run, to: second)
        report["source_identity"] = ["verified": true, "id": "another-user"] as [String: Any]
        try publish()
        rejectsSubscription()
        try fm.removeItem(at: second)
        precondition((try? subscribed(date)) == nil)

        let nextDay = date.addingTimeInterval(86400)
        let nextFolder = root.appendingPathComponent("2024-09-11")
        let nextRun = nextFolder.appendingPathComponent("run-1")
        try fm.createDirectory(at: nextFolder, withIntermediateDirectories: true)
        try fm.copyItem(at: run, to: nextRun)
        report["date"] = "2024-09-11"
        report["snapshot_created_at"] = "2024-09-12T00:01:00+08:00"
        let nextReceipt = nextRun.appendingPathComponent("manifest.json")
        try JSONSerialization.data(withJSONObject: report).write(to: nextReceipt)
        precondition((try? subscribed(nextDay)) == nil)
        report["source_identity"] = ["verified": true, "id": "a"] as [String: Any]
        try JSONSerialization.data(withJSONObject: report).write(to: nextReceipt)
        precondition((try? subscribed(nextDay))?.messages.isEmpty == true)

        let isolated = root.appendingPathComponent("isolated")
        precondition((try? inspect(isolated)) == nil)
        try fm.createSymbolicLink(at: isolated, withDestinationURL: root)
        precondition((try? inspect(isolated)) == nil)
        try fm.removeItem(at: isolated)
        try fm.createDirectory(at: isolated, withIntermediateDirectories: true)
        let dayLink = isolated.appendingPathComponent("2024-09-11")
        func rejectsLink() {
            precondition((try? WeChatJournalDailyExport.readSubscription(day: nextDay, root: isolated, fingerprint: fingerprint)) == nil)
        }
        try fm.createSymbolicLink(at: dayLink, withDestinationURL: nextFolder)
        rejectsLink()
        try fm.removeItem(at: dayLink)
        try fm.createDirectory(at: dayLink, withIntermediateDirectories: true)
        let runLink = dayLink.appendingPathComponent("run-1")
        try fm.createSymbolicLink(at: runLink, withDestinationURL: nextRun)
        rejectsLink()
        try fm.removeItem(at: runLink)
        try fm.createDirectory(at: runLink, withIntermediateDirectories: true)
        try fm.copyItem(at: nextReceipt, to: runLink.appendingPathComponent("manifest.json"))
        try fm.createSymbolicLink(at: runLink.appendingPathComponent("messages.json"),
                                  withDestinationURL: nextRun.appendingPathComponent("messages.json"))
        rejectsLink()
        print("PASS export subscription: source pinning across dates, verified empty days, mismatches, incomplete receipts and symlink rejection")
        print("PASS skill batch, date coverage, identity, failed export and count validation")
        print("通过：按日目录、日期边界、去重、群聊和本人识别、去除非聊天文本、完成回执、空日与损坏文件。")
    }
}

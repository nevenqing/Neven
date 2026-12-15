import CryptoKit
import Foundation
import SQLite3

@main
struct JournalPublishedSnapshotTests {
    static func main() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let selected = temp.appendingPathComponent("搬迁后的目录")
        let id = "12345678123456781234567812345678"
        let generation = selected.appendingPathComponent("vchat-snapshots").appendingPathComponent(id)
        let messageDir = generation.appendingPathComponent("decrypted/message")
        let shard = messageDir.appendingPathComponent("message_0.db")
        try fm.createDirectory(at: messageDir, withIntermediateDirectories: true)
        let day = ISO8601DateFormatter().date(from: "2024-12-08T12:00:00+08:00")!
        let timestamp = Int(day.timeIntervalSince1970)
        var db: OpaquePointer?
        precondition(sqlite3_open(shard.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE Name2Id(user_name TEXT);
        CREATE TABLE Msg_0123456789abcdef0123456789abcdef(create_time INTEGER,real_sender_id INTEGER,message_content TEXT,local_type INTEGER);
        INSERT INTO Msg_0123456789abcdef0123456789abcdef VALUES (\(timestamp),1,'核对样例',1),(\(timestamp + 86400),1,'翌日',1);
        """
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(db) == SQLITE_OK)
        let size = try shard.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        let key = "message/message_0.db"
        let pointer = selected.appendingPathComponent("vchat-snapshot.json")
        let receipt = generation.appendingPathComponent("receipt.json")
        func publish(missing: String, recordedRoot: String = "/another/users/export/vchat-snapshots") throws {
            let value: [String: Any] = [
                "version": 1, "state": "partial", "snapshot_id": id, "snapshot_root": recordedRoot,
                "output_relative": id + "/decrypted",
                "outputs": [key: [0, size, 0, 0]], "source_files": [key: [], missing: []],
                "coverage": ["successful_databases": 1, "source_databases": 2, "upstream_sync_complete": false,
                             "local_source_complete": false, "missing_keys": [missing], "failed": [:] as [String: String]] as [String: Any]
            ]
            let data = try JSONSerialization.data(withJSONObject: value)
            try data.write(to: pointer)
            try data.write(to: receipt)
        }
        func read() throws -> WeChatJournalSourceDay { try WeChatJournalSource.readPublished(day: day, control: selected)! }
        func mustReject(_ message: String) {
            do { _ = try read(); preconditionFailure(message) }
            catch { }
        }
        try publish(missing: "message/message_resource.db")
        let moved = try read()
        precondition(moved.messages.map(\.text) == ["核对样例"] && !moved.needsSourceRefresh)
        precondition(moved.coverage.contains("1/1") && moved.coverage.contains("非聊天分库") && moved.coverage.contains("同步进度未知"))
        try publish(missing: "message/message_1.db")
        let partial = try read()
        precondition(partial.messages.count == 1 && partial.needsSourceRefresh && partial.coverage.contains("1/2"))
        try fm.createDirectory(at: selected.appendingPathComponent("decrypted/message"), withIntermediateDirectories: true)
        try "{}".data(using: .utf8)!.write(to: receipt)
        mustReject("mismatched receipt incorrectly accepted with a legacy folder present")
        try publish(missing: "message/message_resource.db", recordedRoot: "../vchat-snapshots")
        mustReject("traversal allowed")
        try publish(missing: "message/message_resource.db")
        let movedShard = temp.appendingPathComponent("outside.db")
        try fm.moveItem(at: shard, to: movedShard)
        mustReject("missing declared shard accepted")
        try fm.createSymbolicLink(at: shard, withDestinationURL: movedShard)
        mustReject("external symlink followed")
        try checkGroupSenderIdentification(in: temp.appendingPathComponent("identity-fixture"), day: day)
        print("PASS relocated snapshot, day bounds, missing chat or auxiliary shard, unknown upstream completeness, invalid receipt and path containment")
    }
    private static func checkGroupSenderIdentification(in root: URL, day: Date) throws {
        let fm = FileManager.default
        for folder in ["message", "contact"] {
            try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        var contacts: OpaquePointer?
        precondition(sqlite3_open(root.appendingPathComponent("contact/contact.db").path, &contacts) == SQLITE_OK)
        precondition(sqlite3_exec(contacts, "CREATE TABLE contact(username TEXT,nick_name TEXT,remark TEXT); INSERT INTO contact VALUES ('group@chatroom','同学群','');", nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(contacts) == SQLITE_OK)
        let file = root.appendingPathComponent("message/message_0.db")
        var db: OpaquePointer?
        precondition(sqlite3_open(file.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func exec(_ sql: String) { precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK) }
        func table(_ name: String) -> String {
            "Msg_" + Insecure.MD5.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        func insert(_ chat: String, _ sender: Int) {
            exec("INSERT INTO \(table(chat)) VALUES (\(Int(day.timeIntervalSince1970)),\(sender),'测试内容',1)")
        }
        func groups() throws -> [WeChatJournalMessage] {
            let rows = try WeChatJournalSource.readDatabase(day: day, root: root, ownUsername: nil, coverage: "合成")
            let groups = rows.messages.filter(\.isGroup)
            precondition(groups.count == 2 && groups.allSatisfy { $0.conversationID == "group@chatroom" && $0.chat == "同学群" })
            return groups
        }
        exec("CREATE TABLE Name2Id(user_name TEXT); INSERT INTO Name2Id VALUES ('owner'),('peerA'),('peerB'),('group@chatroom'),('someoneElse')")
        for name in ["peerA", "peerB", "group@chatroom"] {
            exec("CREATE TABLE \(table(name))(create_time INTEGER,real_sender_id INTEGER,message_content TEXT,local_type INTEGER)")
        }
        insert("group@chatroom", 1)
        insert("group@chatroom", 2)
        insert("peerA", 1)
        var group = try groups()
        precondition(group.allSatisfy { $0.isSelf == nil })
        insert("peerB", 1)
        group = try groups()
        precondition(group.filter { $0.isSelf == true && $0.speaker == "我" }.count == 1)
        precondition(group.filter { $0.isSelf == false }.count == 1)
        insert("peerB", 5)
        group = try groups()
        precondition(group.allSatisfy { $0.isSelf == nil })
    }
}

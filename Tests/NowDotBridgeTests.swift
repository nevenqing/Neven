import AppKit
import Foundation

@main @MainActor
enum NowDotBridgeTests {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let config = NowDotRegistration(home: root, helper: root.appendingPathComponent("nowdot-mcp"))
        let suite = "nowdot.integration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
        let folders = InboxClassificationStore(directory: root)
        let bridge = NowDotBridge.shared
        let records = NowDotRecords(store: store, folders: folders, defaults: defaults)
        records.diary = { [.init(day: "2026-05-23", section: "生活", time: "上午", text: "日记示例")] }
        bridge.start(records, registration: config)
        let initial = "# Existing configuration\n[other]\nkey = 7\n"
        let codex = config.file(.codex)
        try FileManager.default.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
        try initial.write(to: codex, atomically: true, encoding: .utf8)
        let buddy = config.file(.buddy)
        try FileManager.default.createDirectory(at: buddy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"other":{"command":"keep"}}}"#.utf8).write(to: buddy)
        try bridge.connect(.codex)
        try bridge.connect(.buddy)
        precondition(bridge.configured.count == 2)
        let a = bridge.access[.codex]!
        var b = bridge.access[.buddy]!
        b.modules = ["note", "task", "bookmark", "diary"]
        b.edit = true
        b.attachments = true
        bridge.set(b, for: .buddy)
        let row = store.add("任务原文", kindOverride: .task, formattedBody: ("任务原文", "保留这段"))!
        let note = store.add("手表原文", kindOverride: .thought, origin: .watchVoice)!
        let image = store.add("附件示例", kindOverride: .article, attachment: .image(Data([0x89, 0x50, 0x4e, 0x47])))!
        precondition(folders.addSection("测试", in: .task))
        let folder = folders.addTopic("验收", to: folders.sections(in: .task).last!.id, in: .task)!
        let task = NowDotAccess.handoff("测试", task: row.id, client: .codex, defaults: defaults)
        let ticket = String(task.components(separatedBy: "receipt=").last!)
        precondition(a.accepts(ticket, id: row.id) && !b.accepts(ticket, id: row.id) && !a.accepts(ticket, id: note.id))
        // A new client never inherits credentials, edit rights or note access.
        try bridge.connect(.jarvis)
        var voice = bridge.access[.jarvis]!
        precondition(!voice.create && !voice.results && !voice.edit && !voice.attachments && voice.modules.isEmpty)
        precondition(voice.secret != b.secret && voice.secret != a.secret)
        let voiceFile = config.file(.jarvis)
        let attributes = try FileManager.default.attributesOfItem(atPath: voiceFile.path)
        precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let memory = records.memory
        precondition(!memory.unavailable && memory.items.isEmpty)
        let entry = NowDotMemory.Entry(text: "语音回答请先说结论。")
        try memory.save(entry, replacing: nil)
        let saved = memory.items[0]
        var edit = saved
        edit.text = "请先说结论，再解释。"
        try memory.save(edit, replacing: saved)
        precondition((try? memory.save(saved, replacing: saved)) == nil)
        let disabled = NowDotMemory.Entry(kind: .profile, text: "这条记忆已停用", enabled: false)
        try memory.save(disabled, replacing: nil)
        memory.reload()
        precondition(memory.items.count == 2 && !memory.unavailable)
        let reloaded = NowDotMemory(directory: root)
        precondition(reloaded.items.count == 2 && reloaded.items.last?.text == edit.text)
        precondition((try? records.call("read_personal_memory", args: [:], client: .jarvis, access: voice)) == nil)
        voice.modules = ["memory", "task", "diary"]
        bridge.set(voice, for: .jarvis)
        let fixture: [String: String] = [
            "voice": voice.secret,
            "ticket": ticket, "task": row.id.uuidString, "note": note.id.uuidString,
            "image": image.id.uuidString, "folder": folder, "codex": a.secret, "buddy": b.secret,
        ]
        try NowDotWire.encode(fixture).write(to: root.appendingPathComponent("fixture.json"), options: .atomic)
        let until = Date().addingTimeInterval(300)
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("stop").path) && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        precondition(bridge.events.contains { $0.operation == "回传结果" && $0.success })
        voice.modules = []
        bridge.set(voice, for: .jarvis)
        precondition((try? records.call("read_personal_memory", args: [:], client: .jarvis, access: voice)) == nil)
        // Any separately authorised client can reuse the same facts without
        // copying them to notes, inheriting other scopes or the first token.
        var separate = b
        separate.modules = ["memory"]
        let authorized = try records.call("read_personal_memory", args: [:], client: .buddy, access: separate)
        let share = String(decoding: NowDotWire.encode(authorized), as: UTF8.self)
        precondition(share.contains(edit.text) && !share.contains(disabled.text))
        let file = root.appendingPathComponent("PersonalMemory/entries.json")
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: file.path)
        precondition((fileAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let good = try Data(contentsOf: file)
        let broken = Data("{".utf8)
        try broken.write(to: file)
        precondition((try? memory.read([:])) == nil)
        precondition((try? memory.remove(memory.items.last!)) == nil)
        let otherReader = NowDotMemory(directory: root)
        precondition(otherReader.unavailable && otherReader.items.isEmpty)
        precondition((try? otherReader.save(entry, replacing: nil)) == nil)
        precondition((try? Data(contentsOf: file)) == broken)
        try good.write(to: file)
        memory.reload()
        precondition((try? memory.save(.init(text: String(repeating: "字", count: 301)), replacing: nil)) == nil)
        precondition((try? memory.save(.init(text: "   "), replacing: nil)) == nil)
        try memory.remove(memory.items.last!)
        memory.reload()
        precondition(memory.items.count == 1 && !memory.items[0].enabled)
        bridge.disconnect(.jarvis)
        precondition(NowDotAccess.load(.jarvis, defaults: defaults) == nil && !config.matches(.jarvis, secret: voice.secret))
        bridge.disconnect(.codex)
        bridge.disconnect(.buddy)
        let after = try String(contentsOf: codex, encoding: .utf8)
        precondition(after == initial)
        let other = try String(contentsOf: buddy, encoding: .utf8)
        precondition(other.contains("keep") && !other.contains("nowdot"))
        precondition(bridge.configured.isEmpty && bridge.access.isEmpty && NowDotAccess.load(.codex, defaults: defaults) == nil)
        print("PASS · connection, receipts, permissions, revocation, config isolation")
    }
}

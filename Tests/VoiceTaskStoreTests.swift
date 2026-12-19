import Foundation

enum VoiceTaskStoreTests {
    @MainActor static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("phone/captures.json")
        let phone = CaptureStore(fileURL: url)
        let catalog = CaptureBrowseCatalog(sections: [
            "task": [.ungrouped(in: .task, items: [.init(id: "travel", name: "出行")])]
        ])
        let date = Date()
        func task(_ title: String) -> Capture {
            Capture(id: UUID(), text: title, kind: .task, createdAt: date, dueDate: nil,
                    completed: false, updatedAt: date, dueDateIsManual: true, origin: .phoneVoice)
        }
        var first = task("联系酒店")
        first.taskPriority = 3
        first.taskTags = ["行程", "备选"]
        first.topicAssignment = .init(category: .task, topicID: "travel", changedAt: date)
        first.originalTaskInput = "帮我联系酒店"
        var second = task("查看邮件")
        second.taskPriority = 2
        second.taskTags = ["工作"]
        second.dueDate = Calendar.current.startOfDay(for: date)
        second.taskRecurrence = .init(frequency: .daily)
        var writes = 0
        phone.onLocalSyncChange = { writes += 1 }
        func reject(_ tasks: [Capture], id: UUID, error: CaptureStore.VoiceTaskError) throws {
            let revision = phone.recordsRevision, count = writes
            do {
                _ = try phone.addVoiceTasks(tasks, recordingID: id, catalog: catalog)
                preconditionFailure("Unexpected batch commit")
            } catch let actual as CaptureStore.VoiceTaskError {
                precondition(actual == error)
            }
            precondition(phone.recordsRevision == revision && writes == count)
        }
        try reject([], id: first.id, error: .invalid)
        try reject([first, first], id: first.id, error: .invalid)
        try reject([first, task("  \n")], id: first.id, error: .invalid)
        try reject([first, second], id: UUID(), error: .invalid)
        try reject([first] + (0..<20).map { _ in task("备选") }, id: first.id, error: .invalid)
        var invalid = second
        invalid.kind = .thought
        try reject([first, invalid], id: first.id, error: .invalid)
        invalid = second
        invalid.origin = .watchVoice
        try reject([first, invalid], id: first.id, error: .invalid)
        invalid = second
        invalid.topicAssignment = .init(category: .task, topicID: "removed", changedAt: date)
        try reject([first, invalid], id: first.id, error: .missingTopic)
        precondition(writes == 0 && !FileManager.default.fileExists(atPath: url.path))

        // Simulate storage failure after validation, then retry with the same recording.
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try reject([first, second], id: first.id, error: .save)
        precondition(phone.records.isEmpty && !phone.hasProcessed(first.id))
        try FileManager.default.removeItem(at: url)
        let saved = try phone.addVoiceTasks([first, second], recordingID: first.id, catalog: catalog)
        precondition(saved == [first, second] && writes == 1)
        precondition(Set(CaptureStore(fileURL: url).records) == Set(saved))
        try reject([first, task("重试")], id: first.id, error: .processed)
        let new = task("第三条")
        try reject([new, second], id: new.id, error: .processed)
        precondition(first.matchesSearch(["高优先级", "#行程", "备选", "酒店"]))
        let old = try JSONDecoder().decode(Capture.self, from: JSONEncoder().encode(new))
        precondition(old.taskTags == nil && old.taskPriority == nil)

        let mac = CaptureStore(fileURL: root.appendingPathComponent("mac/captures.json"))
        let base = phone.folderSyncDocument!
        let applied = try mac.applyFolderSync(base)
        precondition(applied && catalog.topicID(for: mac.records.first { $0.id == first.id }!) == "travel")
        var edited = first
        edited.taskPriority = 1
        edited.taskTags = ["预算"]
        precondition(phone.update(edited))
        precondition(mac.setTaskMarkdown("确认发票", for: first.id))
        let combined = try CaptureDocument.integrating(phone.folderSyncDocument!, with: mac.folderSyncDocument!, since: base)
        let merged = combined.records.first { $0.id == first.id }!
        precondition(merged.taskMarkdown == "确认发票" && merged.matchesSearch(["低优先级", "#预算"]))
        precondition(!merged.matchesSearch(["#行程"]))
        for target in [CaptureCategory.idea, .collection, .task] { precondition(phone.setCategory(target, for: first.id)) }
        precondition(phone.records.first { $0.id == first.id }!.matchesSearch(["低优先级", "#预算"]))
        phone.toggleCompleted(second.id)
        let next = phone.records.first { $0.origin == .recurrence }
        precondition(next?.taskPriority == second.taskPriority && next?.taskTags == second.taskTags)
        precondition(phone.delete(first.id))
        precondition(phone.purgeDeleted(Set(phone.collectionDeletions.map(\.identity))))
        try reject([first, task("另一条")], id: first.id, error: .processed)
        let reloaded = CaptureStore(fileURL: url)
        precondition(reloaded.wasDeleted(first.id) && reloaded.records.count == 2)
        print("PASS voice task batch validation, atomic retry, search, sync, conversion, recurrence and replay after purge")
    }
}

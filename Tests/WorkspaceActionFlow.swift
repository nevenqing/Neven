// Appended only to the fixture copy so the test can provide proposals without a
// model, network access, sign-in or any change to the public API.
extension WorkspaceAIChat {
    static func verifyActions(in directory: URL, clipboard: ClipboardStore) async throws {
        let store = CaptureStore(fileURL: directory.appendingPathComponent("captures.json"))
        let folders = InboxClassificationStore(directory: directory)
        let chat = WorkspaceAIChat(scope: .all)
        let rule = TaskRecurrence(frequency: .monthly)
        let original = store.add("明天 16:45 复盘", kindOverride: .task, taskRecurrence: rule)!
        let target = Calendar.current.date(byAdding: .day, value: 4, to: Date())!
        func stage(_ action: WorkspaceAIReply.Action, value: String) {
            let record = store.records.first { $0.id == original.id }!
            let input = Self.item(record, group: nil, expanded: true)
            chat.revisions[original.id] = chat.revision(original.id, store: store, classifications: folders, clipboard: clipboard)
            chat.proposals = [.init(change: .init(action: action, id: original.id.uuidString, category: "task",
                                                  section: "", group: "", value: value, detail: ""), record: input)]
        }
        func apply() async throws {
            chat.apply(store: store, classifications: folders, clipboard: clipboard)
            for _ in 0..<200 where chat.applying { try await Task.sleep(for: .milliseconds(10)) }
            precondition(!chat.applying && chat.proposals.isEmpty)
        }
        stage(.schedule, value: WorkspaceAI.day(target))
        precondition(store.records.first == original)
        try await apply()
        let firstSuccess = chat.successID
        precondition(firstSuccess != nil && chat.progress == nil)
        let moved = store.records.first!
        precondition(moved.deadlineSuffix == " 16:45" && moved.taskRecurrence == rule)
        precondition(WorkspaceAI.day(moved.dueDate!) == WorkspaceAI.day(target))
        precondition(Calendar.current.isDate(moved.taskRecurrenceAnchor!, inSameDayAs: original.dueDate!))
        stage(.rename, value: "确认复盘时间")
        precondition(store.setTaskMarkdown("另一端更新过", for: original.id))
        try await apply()
        precondition(chat.error != nil && store.records.first?.text == moved.text)
        precondition(chat.successID == firstSuccess, "A failed change must not signal a successful completion")
        stage(.rename, value: "确定时间")
        try await apply()
        precondition(chat.successID != firstSuccess, "A fresh success must blink even after a conflict")
        precondition(chat.error == nil && store.records.first?.text == "确定时间" && store.records.first?.deadlineSuffix == " 16:45")
        chat.proposals = [.init(change: .init(action: .create, id: "", category: "task",
                                              section: "", group: "", value: "新任务", detail: "说明"), record: nil)]
        try await apply()
        precondition(store.records.contains { $0.text == "新任务" && $0.taskMarkdown == "说明" })
        precondition(WorkspaceAIScope.selected(.task, moved.id).records(from: store.records, list: [], in: folders)?.count == 1)
        print("PASS Mac AI preview, approved schedule, calendar anchor, revision conflict, rename, create and reference scope")
    }
}

import Foundation

/// No Keychain, network or personal records. Exercise the parser and the actual
/// single-document filing commit, including its inverse.
@main @MainActor
enum ModelOrganizationTests {
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CaptureStore(fileURL: folder.appendingPathComponent("captures.json"))
        let then = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 9))!
        let text = "花市采购\n明天下午三点买薄荷。带上购物袋。https://example.org/secret\n/private/test/private.txt\nBearer synthetic-fragment"
        let note = store.add(text, capturedAt: then, kindOverride: .thought, quickMemoText: text)!
        let other = store.add("归档私有样例", kindOverride: .thought, topicID: "plants")!
        let photo = store.add("", kindOverride: .thought, attachment: .files([folder.appendingPathComponent("私人图片.jpg")]))!
        var catalog = CaptureBrowseCatalog().unifiedNotes
        catalog.sections["idea", default: []].append(.init(id: "test", name: "主题", items: [.init(id: "plants", name: "园艺")]))
        let request = ContextInsightRequest(title: "待分类", category: .idea, filter: .ideaUnsorted, records: [note, other, photo])
        let local = InsightAnalysis.build(request, catalog: catalog, examples: store.records)
        let seen = [note.id: note]
        let reply = try await ModelOrganization.preview(local, classify: true, extract: true) { _, prompt in
            precondition(prompt.contains("园艺") && prompt.contains("买薄荷"))
            for value in ["private.txt", "synthetic-fragment", "secret", "私人图片", "私有样例", note.id.uuidString] {
                precondition(!prompt.contains(value))
            }
            return """
            ```json
            {"items":[{"id":0,"topic":0,"tasks":["明天下午三点买薄荷","带上购物袋。","带上购物袋","虚构任务"]}]}
            ```
            """
        }
        precondition(reply.count == 1 && reply.analysis.output.choices[0].topic == 0)
        let tasks = reply.tasks[0]!
        precondition(tasks.count == 2 && tasks[0].title == "买薄荷" && tasks[1].due == nil)
        let date = Calendar.current.dateComponents([.day, .hour], from: tasks[0].due!)
        precondition(date.day == 16 && date.hour == 15 && tasks[0].precision == .time)
        for invalid in [
            #"{"items":[{"id":1,"topic":0,"tasks":[]}]}"#,
            #"{"items":[{"id":0,"topic":999,"tasks":[]}]}"#,
            #"{"items":[{"id":0,"topic":0,"tasks":[]},{"id":0,"topic":0,"tasks":[]}]}"#,
            #"{"items":[]}"#, "not JSON"
        ] {
            do {
                _ = try await ModelOrganization.preview(local, classify: true, extract: true) { _, _ in invalid }
                preconditionFailure("Unverified reply was accepted")
            } catch ModelOrganization.Issue.invalid {}
        }
        let disabled = try await ModelOrganization.preview(local, classify: false, extract: false) { _, _ in
            preconditionFailure("Both switches disabled")
        }
        precondition(disabled.count == 0 && store.filingReceipts.isEmpty)
        let topic = [note.id: FilingDecision.topic("plants")]
        let revision = store.recordsRevision
        precondition(store.filePreview(topic, category: .idea, preview: seen, catalog: catalog, tasks: tasks))
        let first = store.filingReceipts[.idea]!
        precondition(store.recordsRevision == revision + 1 && first.extracted.count == 2)
        precondition(store.records.first { $0.id == note.id }?.unifiedNoteText == text)
        precondition(store.records.first { $0.id == tasks[0].id }?.workspaceDeadline?.date == tasks[0].due)
        precondition(store.undoFiling(first, catalog: catalog))
        precondition(store.records.count == 3 && store.wasDeleted(tasks[0].id))
        let next = [note.id: store.records.first { $0.id == note.id }!]
        precondition(store.filePreview([:], category: .idea, preview: next, catalog: catalog, tasks: tasks))
        let second = store.filingReceipts[.idea]!
        precondition(!store.filePreview([:], category: .idea, preview: next, catalog: catalog, tasks: tasks))
        precondition(store.records.count == 5)
        precondition(store.setTaskMarkdown("另一端刚更新", for: second.extracted[0].id))
        let before = store.records
        precondition(!store.undoFiling(second, catalog: catalog) && store.records == before)
        print("PASS local-only fallback, privacy, strict IDs, task evidence, date, mixed commit, atomic undo and replay protection")

        let collection = (0..<13).map { store.add("展览手册第\($0)辑", kindOverride: .article)! }
        let saved = ContextInsightRequest(title: "收藏", category: .collection, filter: .collectionUnsorted, records: collection)
        let result = InsightAnalysis.build(saved, catalog: catalog, examples: [])
        var calls = 0
        let preview = try await ModelOrganization.preview(result, classify: false, extract: true) { _, prompt in
            calls += 1
            let object = try JSONSerialization.jsonObject(with: Data(prompt.utf8)) as! [String: Any]
            precondition((object["topics"] as! [Any]).isEmpty)
            let items = object["items"] as! [[String: Any]]
            return String(decoding: try JSONSerialization.data(withJSONObject: ["items": items.map {
                ["id": $0["id"]!, "tasks": []] as [String: Any]
            }]), as: UTF8.self)
        }
        precondition(calls == 2 && preview.count == 13)
        print("PASS collection batches and classification opt-out")
        catalog.sections["task", default: []].append(.init(id: "task.project", name: "项目", items: [.init(id: "garden", name: "园艺")]))
        let existing = store.add("提醒我跟进园艺", capturedAt: then, kindOverride: .task,
                                 formattedBody: ("提醒我跟进园艺", "明天下午三点采购花盆 https://example.com/secret"))!
        let scheduled = store.add("明天下午五点浇花", capturedAt: then, kindOverride: .task)!
        let manual = store.add("明天浇花", capturedAt: then, kindOverride: .task, inferDueDate: false)!
        precondition(FilingDate(scheduled) == nil && FilingDate(manual) == nil)
        let dates = [existing.id: FilingDate(existing)!]
        let input = ContextInsightRequest(title: "待分类", category: .task, filter: .taskUnsorted, records: [existing, scheduled])
        let model = InsightAnalysis.build(input, catalog: catalog, examples: [])
        precondition(model.input.mode == .organize && model.output.choices.allSatisfy { !$0.actionable && $0.duplicate < 0 })
        let unchanged = store.records
        let suggestions = try await ModelOrganization.preview(model, classify: true, extract: true) { system, prompt in
            precondition(prompt.contains("采购花盆") && !prompt.contains("secret") && system.contains("tasks 必须为空数组"))
            return #"{"items":[{"id":0,"topic":0,"tasks":[]},{"id":1,"topic":0,"tasks":[]}]}"#
        }
        precondition(store.records == unchanged && suggestions.tasks.isEmpty && suggestions.analysis.output.choices.allSatisfy { $0.topic == 0 })
        let snapshot = [existing.id: existing, scheduled.id: scheduled]
        let actions = [existing.id: FilingDecision.topic("garden"), scheduled.id: .topic("garden")]
        precondition(!store.filePreview([existing.id: .task], category: .task, preview: snapshot, catalog: catalog))
        precondition(!store.filePreview([:], category: .task, preview: snapshot, catalog: catalog, tasks: tasks))
        precondition(store.filePreview(actions, category: .task, preview: snapshot, catalog: catalog, dates: dates))
        let receipt = store.filingReceipts[.task]!
        precondition(receipt.count == 2 && store.records.count == unchanged.count)
        let moved = store.records.first { $0.id == existing.id }!
        precondition(moved.dueDate == dates[existing.id]?.date && catalog.topicID(for: moved) == "garden")
        precondition(store.records.first { $0.id == scheduled.id }?.dueDate == scheduled.dueDate)
        precondition(store.undoFiling(receipt, catalog: catalog))
        let undone = store.records.first { $0.id == existing.id }!
        precondition(undone.dueDate == nil && catalog.topicID(for: undone) == nil && undone.taskMarkdown == existing.taskMarkdown)
        precondition(!store.filePreview(actions, category: .task, preview: snapshot, catalog: catalog, dates: dates))
        let words = "今天有个想法。明天给物业打电话。明天给物业打电话。"
        let mixed = store.add(words, capturedAt: then, kindOverride: .thought, quickMemoText: words, origin: .watchVoice)!
        let extracted = ModelOrganization.voiceTasks(mixed)
        precondition(extracted.count == 1 && extracted.first?.phrase == "明天给物业打电话" && mixed.unifiedNoteText == words)
        print("PASS task filing preview, opt-in dates, stale batch, undo and mixed Watch notes")
    }
}

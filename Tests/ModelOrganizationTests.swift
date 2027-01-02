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
        precondition(!store.filePreview([note.id: .trash(keeping: nil)], category: .idea, preview: seen, catalog: catalog, tasks: tasks))
        precondition(store.recordsRevision == revision && store.recentlyDeleted.isEmpty)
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
        precondition(model.input.entries.count == 2 && model.output.choices.allSatisfy { !$0.actionable && $0.duplicate < 0 })
        let unchanged = store.records
        let suggestions = try await ModelOrganization.preview(model, classify: true, extract: true) { system, prompt in
            precondition(prompt.contains("采购花盆") && !prompt.contains("secret") && system.contains("tasks 必须为空数组"))
            return #"{"items":[{"id":0,"topic":0,"tasks":[]},{"id":1,"topic":0,"tasks":[]}]}"#
        }
        precondition(store.records == unchanged && suggestions.tasks.isEmpty && suggestions.analysis.output.choices.allSatisfy { $0.topic == 0 })
        let snapshot = [existing.id: existing, scheduled.id: scheduled]
        let actions = [existing.id: FilingDecision.topic("garden"), scheduled.id: .topic("garden")]
        var datesPlan = FilingBoardPlan(suggestions.analysis, items: [])
        datesPlan.move(0, to: .topic("garden"))
        datesPlan.toggleDate(0)
        datesPlan.toggleTrash(0)
        datesPlan.toggleDate(0)
        precondition(datesPlan.selectedDates.isEmpty && datesPlan.decisions[0] == .trash(keeping: nil))
        datesPlan.toggleTrash(0)
        precondition(datesPlan.selectedDates == [0] && datesPlan.decisions[0] == .topic("garden"))
        precondition(!store.filePreview([existing.id: .trash(keeping: nil)], category: .task, preview: snapshot, catalog: catalog, dates: dates))
        precondition(store.records == unchanged && store.recentlyDeleted.isEmpty)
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
        try await verifySuggestions(store: store, catalog: catalog, then: then)
        verifyDuplicateProtection(store: store, catalog: catalog)
    }

    private static func verifyDuplicateProtection(store: CaptureStore, catalog: CaptureBrowseCatalog) {
        let copies = (0..<3).map { _ in store.add("园艺工具价格对照表", kindOverride: .article)! }
        let request = ContextInsightRequest(title: "待分类", category: .collection, filter: .collectionUnsorted, records: copies)
        var plan = FilingBoardPlan(.build(request, catalog: catalog, examples: []), items: [])
        precondition(plan.trashCount == 0)
        plan.toggleTrash(2)
        precondition(plan.isKeptForDuplicate(0) && plan.decisions[2] == .trash(keeping: copies[0].id))
        plan.toggleTrash(0)
        precondition(!plan.isMarkedForDeletion(0) && plan.trashCount == 1)
        plan.toggleTrash(2)
        plan.toggleTrash(0)
        precondition(plan.isKeptForDuplicate(1) && plan.isKeptForDuplicate(2))
        plan.toggleTrash(1)
        precondition(!plan.isMarkedForDeletion(1) && plan.trashCount == 1 && store.recentlyDeleted.isEmpty)
        print("PASS explicit filing deletion, duplicate counterpart protection in either order and preview cancellation")
    }

    private static func verifySuggestions(store: CaptureStore, catalog: CaptureBrowseCatalog, then: Date) async throws {
        func memo(_ words: String, _ offset: TimeInterval, _ origin: CaptureOrigin? = .watchVoice) -> Capture {
            store.add(words, capturedAt: then.addingTimeInterval(offset), kindOverride: .inbox,
                      quickMemoText: words, origin: origin)!
        }
        let notes = [
            memo("盆栽换土和浇水经验", 0, .phoneInput),
            memo("阳台植物的生长观察", 1, .phoneInput),
            memo("室内育苗记录", 2, .phoneInput),
            memo("录音测试。明天下午三点给物业打电话。", 3),
            memo("下周去机场接人", 30),
            memo("明天提醒我做录音测试", 40),
            memo("这是语音同步测试，明天去游泳", 60, nil),
            memo("明天去健身", 7200, nil),
            memo("明天去买水果", 7800),
            memo("记得给兰花换盆", 8000)
        ]
        let records = store.records
        let req = ContextInsightRequest(title: "待分类", category: .idea, filter: .ideaUnsorted, records: notes)
        let analysis = InsightAnalysis.build(req, catalog: catalog, examples: [], now: then.addingTimeInterval(3 * 86400))
        precondition(analysis.output.choices.filter(\.isSample).map(\.entry) == [3, 4, 6, 7])
        precondition(analysis.output.choices.filter(\.isSample).allSatisfy { !$0.actionable && !$0.confident && $0.topic < 0 })
        precondition(ModelOrganization.voiceTasks(notes[3]).isEmpty)
        precondition(!analysis.output.choices[0].confident)
        let result = try await ModelOrganization.preview(analysis, classify: true, extract: true) { system, _ in
            precondition(!system.contains("reason"))
            return """
            {"items":[
            {"id":0,"topic":0,"tasks":[],"confidence":"high","evidence":"盆栽换土"},
            {"id":1,"topic":0,"tasks":[],"confidence":"medium","evidence":"阳台植物"},
            {"id":2,"topic":0,"tasks":[],"confidence":"high","evidence":"完全虚构","reason":"记录盆栽养护经验"},
            {"id":3,"topic":0,"tasks":["明天下午三点给物业打电话"],"confidence":"high","evidence":"录音测试","reason":"错误的分类理由"},
            {"id":4,"topic":0,"tasks":["下周去机场接人"]},
            {"id":5,"topic":null,"tasks":["明天提醒我做录音测试"]},
            {"id":6,"topic":null,"tasks":["明天去游泳"]},
            {"id":7,"topic":null,"tasks":["明天去健身"]},
            {"id":8,"topic":0,"tasks":[],"confidence":"low","reason":"未明确植物种植意图"},
            {"id":9,"topic":null,"tasks":["记得给兰花换盆"],"isTest":true,"evidence":"换盆"}
            ]}
            """
        }
        let choices = result.analysis.output.choices
        // Accept the two grounded matches. Unverifiable suggestions, test
        // recordings and unsupported guesses stay in the tray.
        precondition(result.analysis.suggestedTopics == [0, 1])
        var plan = FilingBoardPlan(result.analysis, items: [])
        let key = result.analysis.targets[0]
        precondition(plan.changeCount == 2 && plan.decisions == [0: .topic(key), 1: .topic(key)])
        let initial = plan
        plan.move(0, to: nil)
        plan.move(1, to: nil)
        precondition(plan.visible == [key] && plan.changeCount == 0)
        plan.move(1, to: .topic("missing"))
        plan.move(-1, to: .topic(key))
        precondition(plan.changeCount == 0)
        let creation = try SidebarAddition("阳台", in: .idea, sectionID: "test", groups: catalog.sections["idea"]!)
        plan.add(creation)
        let other = creation.id.uuidString
        plan.move(0, to: .topic(other))
        plan.move(1, to: .topic(key))
        plan.move(1, to: .topic(other))
        precondition(plan.visible == [key, other] && plan.changeCount == 2)
        precondition(plan.decisions == [0: .topic(other), 1: .topic(other)])
        let action = result.tasks[5]![0]
        plan.toggle(action)
        precondition(plan.changeCount == 3 && !plan.filingOnly)
        plan.move(5, to: .topic(key))
        plan.toggleTrash(5)
        plan.toggle(action)
        precondition(plan.trashCount == 1 && plan.changeCount == 3 && !plan.filingOnly && plan.selectedTasks.isEmpty)
        plan.move(1, to: nil)
        plan.toggleTrash(5)
        precondition(plan.decisions[5] == .topic(key) && plan.selectedTasks == [action] && plan.decisions[1] == nil)
        plan.move(1, to: .topic(other))
        plan.move(5, to: .task)
        plan.toggleTrash(5)
        precondition(plan.conversionCount == 0 && plan.trashCount == 1)
        plan.toggleTrash(5)
        precondition(plan.selectedTasks.isEmpty && plan.conversionCount == 1)
        plan.move(5, to: nil)
        precondition(plan.changeCount == 2 && plan.filingOnly)
        precondition(initial.additions.isEmpty && initial.visible == [key] && initial.decisions[0] == .topic(key))
        precondition(store.records == records)
        print("PASS board draft, unfiled return, repeated moves, folder order, unsupported suggestions and no implicit conversion")
        precondition(choices[0].confident && !choices[0].requiresReview)
        precondition(choices[1].topic == 0 && !choices[1].confident)
        precondition(choices[2].requiresReview && choices[8].topic < 0)
        precondition(choices.filter(\.isSample).map(\.entry) == [3, 4, 6, 7, 9])
        precondition(result.tasks.keys.sorted() == [5] && store.records == records)
        print("PASS grounded confidence, manual extraction, local and remote sample exclusion, stale and real reminders")
    }
}

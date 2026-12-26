import Foundation

@main
struct VoiceTaskFlow {
    @MainActor static func main() async throws {
        try VoiceTaskPlannerTests.run()
        try VoiceTaskStoreTests.run()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureStore(fileURL: root.appendingPathComponent("captures.json"))
        let draft = try PhoneVoiceDraft.make(in: store.localDirectory, target: .init(
            category: .task, topicID: nil, fallbackDay: nil, inferDate: true))
        try Data([1]).write(to: draft.url)
        let text = "明天九点开会，下午三点给小李打电话。"
        let catalog = CaptureBrowseCatalog(sections: [
            "task": [.ungrouped(in: .task, items: [.init(id: "sensitive-id", name: "研发")])]
        ])
        let input = VoiceTaskInput(text, draft: draft, catalog: catalog)
        let result = try await VoiceTaskModel.suggest(input, useTopics: true) { _, prompt in
            precondition(prompt.contains("研发") && !prompt.contains("sensitive-id") && !prompt.contains(draft.id.uuidString))
            return #"{"tasks":[{"quote":"明天九点开会","title":"开会","topic":0,"when":"明天九点","priority":3},{"quote":"下午三点给小李打电话","title":"给小李打电话","tags":["小李","不存在"]}]}"#
        }
        precondition(result.count == 2 && result[0].topicID == "sensitive-id")
        precondition(result[0].priority == 3 && result[1].tags == ["小李"])
        let calendar = Calendar.current
        precondition(calendar.isDate(result[0].date!, inSameDayAs: result[1].date!))
        precondition(calendar.component(.hour, from: result[0].date!) == 9)
        precondition(calendar.component(.hour, from: result[1].date!) == 15)
        for bad in ["", "{}", #"{"tasks":[]}"#,
                    #"{"tasks":[{"quote":"明天九点开会","title":"开会"}]}"#,
                    #"{"tasks":[{"quote":"明天九点开会，下午三点给小李打电话。","title":"向他转账"}]}"#,
                    #"{"tasks":[{"quote":"明天九点开会，下午三点给小李打电话。","title":"开会","when":"后天"}]}"#] {
            do {
                _ = try await VoiceTaskModel.suggest(input, useTopics: false) { _, prompt in
                    precondition(!prompt.contains("研发")); return bad
                }
                preconditionFailure("unexpected model result")
            } catch VoiceTaskModel.Issue.invalid {}
        }
        precondition(!VoiceTaskModel.supports("明天查 https://example.org"))
        precondition(!VoiceTaskModel.supports(String(repeating: "字", count: 3001)))
        precondition(store.records.isEmpty && FileManager.default.fileExists(atPath: draft.url.path))
        var plan = VoiceTaskPlan(recordingID: draft.id, text: text, ai: true)
        plan.set(result, combined: VoiceTaskPlanner.single(input))
        plan.omitted = Set(plan.split.map(\.id))
        precondition(!plan.ready)
        plan.omitted.remove(plan.split[1].id)
        precondition(plan.ready && plan.tasks.count == 1 && plan.tasks.first?.title == "给小李打电话")
        plan.omitted.removeAll()
        plan.split[0].title = "开项目会"
        plan.useSplit = false
        precondition(plan.tasks.count == 1 && plan.tasks[0].source == text)
        plan.useSplit = true
        try plan.persist(draft)
        let pending = try PhoneVoiceDraft.pending(in: store)
        precondition(pending.count == 1 && VoiceTaskPlan.load(pending[0]) == plan)
        do {
            _ = try plan.commit(draft, store: store, catalog: nil)
            preconditionFailure("missing topic")
        } catch {
            precondition(store.records.isEmpty && VoiceTaskPlan.load(draft) == plan)
            precondition(FileManager.default.fileExists(atPath: draft.url.path))
        }
        let saved = try plan.commit(draft, store: store, catalog: catalog)
        precondition(saved.count == 2 && saved[0].id == draft.id && saved[0].taskDisplayTitle == "开项目会")
        precondition(saved[1].taskTags == ["小李"] && saved[0].taskPriority == 3)
        precondition(!FileManager.default.fileExists(atPath: draft.url.path) && VoiceTaskPlan.load(draft) == nil)
        let long = "讨论产品方案。我们需要在设计评审时考虑跨端同步的延迟、弱网环境下的重试和录音失败的恢复。"
        let second = try PhoneVoiceDraft.make(in: store.localDirectory, target: draft.target)
        try Data([2]).write(to: second.url)
        let idea = VoiceTaskInput(long, draft: second, catalog: nil)
        var one = VoiceTaskPlan(recordingID: second.id, text: long, ai: true)
        one.set([], combined: VoiceTaskPlanner.single(idea))
        let preserved = try one.commit(second, store: store, catalog: nil)
        precondition(preserved.first?.taskMarkdown == long)
        let note = try PhoneVoiceDraft.make(in: store.localDirectory, target: .init(
            category: .idea, topicID: "different-notebook", fallbackDay: nil, inferDate: true))
        try Data([3]).write(to: note.url)
        let phrase = "明天下午 3:00给客户打电话 ，确认合作方案。"
        let quick = QuickVoiceTake(text: phrase, draft: note, catalog: catalog)
        precondition(quick.draft.target.category == .task && quick.draft.target.topicID == nil)
        let quickRecords = try quick.commit(to: store, catalog: catalog)
        precondition(quickRecords.count == 1 && quickRecords[0].originalTaskInput == phrase)
        precondition(quickRecords[0].dueDate == quick.intent.items.first?.date)
        precondition(!FileManager.default.fileExists(atPath: note.url.path))
        precondition(QuickVoiceTake.canUndo(quickRecords, in: store))
        do {
            _ = try quick.commit(to: store, catalog: catalog)
            preconditionFailure("duplicate release")
        } catch { precondition(store.records.filter { $0.id == note.id }.count == 1) }
        var changed = quickRecords[0]
        changed.text = "修改后的标题"
        precondition(store.update(changed))
        precondition(!QuickVoiceTake.canUndo(quickRecords, in: store))
        for category in [CaptureCategory.idea, .collection, .task] {
            let target = PhoneVoiceDraft.Target(category: category, topicID: nil, fallbackDay: nil, inferDate: true)
            let audio = try PhoneVoiceDraft.make(in: store.localDirectory, target: target)
            try Data([4]).write(to: audio.url)
            let empty = QuickVoiceTake(text: "  。", draft: audio, catalog: nil)
            do {
                _ = try empty.commit(to: store, catalog: nil)
                preconditionFailure("punctuation-only take")
            } catch { precondition(!store.hasProcessed(audio.id)) }
            let take = QuickVoiceTake(text: category == .task ? "明天买牛奶，后天取快递" : "明天天气很好", draft: audio, catalog: nil)
            let batch = try take.commit(to: store, catalog: nil)
            precondition(batch.count == (category == .task ? 2 : 1))
            precondition(batch.allSatisfy { $0.category == category && $0.origin == .phoneVoice })
            precondition(QuickVoiceTake.canUndo(batch, in: store))
            precondition(store.deleteRecords(Set(batch.map(\.id))))
            precondition(!QuickVoiceTake.canUndo(batch, in: store))
        }
        print("PASS quick dictation routing, preview and save date, duplicate release, empty input, guarded batch undo")
        print("PASS mock provider, invalid replies, draft recovery, confirmation, audio cleanup and long descriptions")
    }
}

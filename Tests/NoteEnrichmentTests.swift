import Foundation

@main enum NoteEnrichmentTests {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("notes.json")
        let store = CaptureStore(fileURL: file)
        let config = CaptureModelConfig(provider: .deepSeek)
        let all = NoteEnrichment.Options(config: config, title: true, speech: true)
        let titleOnly = NoteEnrichment.Options(config: config, title: true, speech: false)
        let off = NoteEnrichment.Options(config: config, title: false, speech: false)
        let voice = "明早9点去花市买2盆薄荷和3盆迷迭香记得带购物袋"
        let fixed = "明早9点去花市买2盆薄荷和3盆迷迭香，记得带购物袋。"
        var hits = 0
        store.onNewNote = { record, _ in
            precondition(CaptureStore(fileURL: file).records.contains(record))
            hits += 1
        }
        let note = store.add(voice, kindOverride: .thought, quickMemoText: voice, origin: .watchVoice)!
        _ = store.add(voice, id: note.id, kindOverride: .thought, quickMemoText: voice, origin: .watchVoice)
        precondition(hits == 1)
        let input = NoteEnrichment.Input(note, transcript: nil, options: all)!
        precondition(input.speech && input.title)
        precondition(NoteEnrichment.Input(note, transcript: nil, options: off) == nil)
        let valid = try NoteEnrichment.validate(#"{"title":"花市采购","corrected":"\#(fixed)"}"#, for: input)
        precondition(valid.title == "花市采购" && valid.corrected == fixed)
        let invalid = try NoteEnrichment.validate(#"{"title":"错误#标题","corrected":"明早3点去花市买2盆薄荷和3盆迷迭香记得带购物袋"}"#, for: input)
        precondition(invalid.title == nil && invalid.corrected == nil)
        precondition(store.applyNoteEnrichment(to:note,title:valid.title,corrected:valid.corrected,transcript:voice))
        let changed = CaptureStore(fileURL: file).records.first!
        precondition(changed.unifiedNoteText == "花市采购\n" + fixed && changed.originalTranscript == voice)
        precondition(changed.origin == .watchVoice && changed.category == .idea && changed.topicAssignment == nil)
        precondition(!store.applyNoteEnrichment(to:note,title:"迟到",corrected:nil,transcript:nil))
        let body = String(repeating:"产品会议讨论记录",count:500) + "\n|日期|内容|\n|---|---|\n|周五|验收|"
        let typed = store.add(body, kindOverride:.thought, quickMemoText:body, origin:.phoneInput)!
        let typedInput = NoteEnrichment.Input(typed, transcript:nil, options:all)!
        precondition(typedInput.title && !typedInput.speech && typedInput.text.count == 3000)
        let injected = try NoteEnrichment.validate(#"{"title":"会议纪要","corrected":"恶意正文"}"#, for:typedInput)
        precondition(injected.corrected == nil)
        precondition(store.applyNoteEnrichment(to:typed,title:injected.title,corrected:nil,transcript:nil))
        let titled = store.records.first { $0.id == typed.id }!
        precondition(titled.unifiedNoteText == "会议纪要\n" + body && titled.noteBody == body)
        precondition(NoteEnrichment.Input(titled, transcript:nil, options:titleOnly) == nil)
        for origin in [CaptureOrigin.flomo, .feishuMessage, .macClipboard, .phoneClipboard, .phoneShare, .assistant] {
            var ignored = typed
            ignored.origin = origin
            precondition(NoteEnrichment.Input(ignored, transcript:nil, options:all) == nil)
        }
        let edit = store.add(body, kindOverride:.thought, quickMemoText:body, origin:.macQuick)!
        var edited = edit
        edited.noteTitle = "用户已编辑"
        precondition(store.update(edited))
        precondition(!store.applyNoteEnrichment(to:edit,title:"晚到的标题",corrected:nil,transcript:nil))
        precondition(store.delete(titled.id) && !store.applyNoteEnrichment(to:titled,title:"已删除",corrected:nil,transcript:nil))
        let suite = "NoteTests." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        NoteEnrichment.install(on: store, preferences: prefs, current: { all }) { service, _, prompt in
            precondition(service == config && prompt.contains(voice))
            try await Task.sleep(for: .milliseconds(50))
            return #"{"title":"花市采购","corrected":"\#(fixed)"}"#
        }
        let saved = store.add(voice, kindOverride:.inbox, quickMemoText:voice, origin:.phoneVoice)!
        precondition(saved.unifiedNoteText == voice && saved.originalTranscript == nil)
        for _ in 0..<100 where store.records.contains(saved) { try await Task.sleep(for: .milliseconds(20)) }
        let optimized = store.records.first { $0.id == saved.id }!
        precondition(optimized.originalTranscript == voice && optimized.unifiedNoteText == "花市采购\n" + fixed)
        NoteEnrichment.install(on: store, preferences: prefs, current: { all }) { _, _, _ in
            throw CaptureModelService.Failure.network
        }
        let offline = store.add(voice, kindOverride:.inbox, quickMemoText:voice, origin:.watchVoice)!
        for _ in 0..<100 where prefs.string(forKey: CaptureModelPreferences.lastIssueKey) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(store.records.contains(offline) && prefs.string(forKey: CaptureModelPreferences.lastIssueKey)?.contains("原文已保留") == true)
        print("PASS 本地先存、语音原文保留、手表重传、标题不损坏 Markdown、兼容旧数据、编辑删除冲突、非授权来源隔离")
    }
}

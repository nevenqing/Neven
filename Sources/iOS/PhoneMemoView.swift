import SwiftUI

private struct PhoneMemo: Codable, Identifiable {
    var id = UUID()
    var createdAt = Date()
    var updatedAt = Date()
    var text = ""
    var attachment: CaptureAttachment?
    var conversionID: UUID?
    var initialTopic: String?
    // Revision at the start of the edit, independent of the phone's clock.
    var baseRevision: Date?
    var recoveryID: UUID?
    private var storesMarkdown: Bool? = true

    init(id: UUID = UUID()) { self.id = id }

    init(_ record: Capture) {
        id = record.id
        createdAt = record.createdAt
        updatedAt = record.updatedAt
        text = record.unifiedNoteText
        baseRevision = record.updatedAt
        attachment = record.attachment
    }

    func capture(in directory: URL) -> Capture {
        let link = CaptureClassifier.foundLink(in: text)
        var resolved = attachment
        if case .files(let files) = attachment {
            resolved = .files(files.map { CaptureFolderExchange.relocatedImportedFile(for: $0, localDirectory: directory) ?? $0 })
        }
        let split = CaptureMarkdown.titleAndBody(text)
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = split?.title ?? (plain.isEmpty ? attachment?.title : plain)
        return Capture(id: id, text: title ?? "未命名笔记", kind: .inbox, link: link, createdAt: createdAt,
                       dueDate: nil, completed: false, updatedAt: updatedAt, attachment: resolved,
                       noteTitle: title, noteMarkdown: split?.markdown ?? "", topicAssignment: initialTopic.map { .init(category: .idea, topicID: $0, changedAt: updatedAt) },
                       quickMemoText: text, origin: .phoneInput)
    }

    var isEmpty: Bool { attachment == nil && text.allSatisfy(\.isWhitespace) }

    // Only old local journals used display glyphs as list markers. Synced records
    // and new drafts are Markdown already, including any literal glyphs.
    mutating func migrateLegacyLists() {
        guard storesMarkdown != true else { return }
        storesMarkdown = true
        let markers: [Character: String] = ["•": "-", "☐": "- [ ]", "☑": "- [x]"]
        var fence: Substring?
        var result = ""
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let indent = line.prefix(while: { $0 == " " })
            let body = line.dropFirst(indent.count)
            if indent.count < 4, fence == nil, let first = body.first, let marker = markers[first],
               body.dropFirst().first?.isWhitespace == true {
                result += indent + marker + body.dropFirst()
            } else {
                result += line
            }
            if line.endIndex < text.endIndex { result.append(text[line.endIndex]) }

            if let open = fence {
                if indent.count < 4, body.hasPrefix(open), body.drop(while: { $0 == open.first }).allSatisfy(\.isWhitespace) {
                    fence = nil
                }
            } else if indent.count < 4 {
                let content = body.replacingOccurrences(of: #"^(?:[-+*•☐☑]|[0-9]{1,9}[.)])[ \t]+"#,
                                                       with: "", options: .regularExpression)
                if let first = content.first, first == "`" || first == "~" {
                    let delimiter = content.prefix(while: { $0 == first })
                    if delimiter.count >= 3 { fence = delimiter }
                }
            }
        }
        text = result
    }
}

@MainActor
final class PhoneMemoArchive: ObservableObject {
    private var entries: [UUID: PhoneMemo] = [:]
    private let directory: URL

    init(store: CaptureStore) {
        directory = store.localDirectory.appendingPathComponent("QuickMemos", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "json" {
                do {
                    var memo = try JSONDecoder().decode(PhoneMemo.self, from: Data(contentsOf: file))
                    if let recordID = memo.conversionID, store.records.contains(where: { $0.id == recordID }) {
                        try FileManager.default.removeItem(at: file)
                    } else {
                        memo.conversionID = nil
                        memo.migrateLegacyLists()
                        if !memo.isEmpty { entries[memo.id] = memo }
                    }
                } catch {
                    // A damaged journal file is left in place for recovery.
                }
            }
        } catch {
            // Saving can retry after storage becomes available.
        }
    }

    func migrate(to store: CaptureStore) {
        guard !entries.isEmpty else { return }
        let processed = store.processedIDs
        let pending = entries.values.filter { !processed.contains($0.id) }
        let records = pending.map { $0.capture(in: store.localDirectory) }
        guard records.isEmpty || store.importRecords(records) != nil else { return }
        for memo in pending { try? remove(memo) }
        for memo in Array(entries.values) {
            let current = store.records.first { $0.id == memo.id }
            if let current, current.category == .idea,
               current.unifiedNoteText == memo.text && current.attachment == memo.attachment {
                try? remove(memo)
                continue
            }
            if let base = memo.baseRevision, current?.updatedAt != base || current?.category != .idea {
                // A restarted phone must not replace a newer edit or revive a deleted ID.
                if saveCopy(memo, in: store) != nil { try? remove(memo) }
            } else if let current, current.category == .idea,
                      memo.updatedAt > current.updatedAt, store.saveQuickMemo(memo.capture(in: store.localDirectory)) {
                try? remove(memo)
            }
        }
    }

    fileprivate func saveCopy(_ memo: PhoneMemo, in store: CaptureStore) -> Capture? {
        guard !memo.isEmpty else { return nil }
        var copy = memo
        copy.id = memo.recoveryID ?? UUID()
        copy.createdAt = Date()
        copy.updatedAt = copy.createdAt
        copy.baseRevision = nil
        copy.initialTopic = nil
        guard store.saveQuickMemo(copy.capture(in: store.localDirectory)) else { return nil }
        return store.records.first { $0.id == copy.id }
    }

    fileprivate func resume(_ id: UUID, from store: CaptureStore) -> PhoneMemo {
        if let record = store.records.first(where: { $0.id == id && $0.category == .idea }) {
            if let local = entries[id], local.updatedAt > record.updatedAt { return local }
            return PhoneMemo(record)
        }
        if store.wasDeleted(id) { return entries[id] ?? PhoneMemo(id: id) }
        return entries[id] ?? PhoneMemo(id: store.hasProcessed(id) ? UUID() : id)
    }

    fileprivate func save(_ memo: PhoneMemo) throws {
        if memo.isEmpty {
            try remove(memo)
        } else {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(memo).write(to: file(for: memo.id), options: .atomic)
            entries[memo.id] = memo
        }
    }

    fileprivate func remove(_ memo: PhoneMemo) throws {
        // Once conversion succeeds, its original is already hidden even if file cleanup needs a retry.
        do { try FileManager.default.removeItem(at: file(for: memo.id)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
        entries.removeValue(forKey: memo.id)
    }

    private func file(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }
}

struct PhoneMemoView: View {
    @Environment(\.dayPanel) private var dayPanel
    @ObservedObject var store: CaptureStore
    @ObservedObject var sync: CaptureFolderSync
    @ObservedObject var archive: PhoneMemoArchive
    let close: (Bool) -> Void
    let remember: (UUID) -> Void
    let onSaved: (Capture, String) -> Void
    let askAbout: (UUID, Bool) -> Void
    let initialTopic: String?
    @State private var moveTarget: Capture?
    @State private var conversionTarget: Capture?
    @State private var lastEdit: UUID?
    @State private var lastMessage = "笔记已保存"
    @State private var conflict = false
    @State private var confirmEmpty = false

    @State private var memo: PhoneMemo
    @StateObject private var attachments: PhoneAttachmentDraft
    @StateObject private var input = PhoneMarkdownSession()
    @State private var autoFocus: Bool
    @State private var saving = false
    @State private var published: PhoneMemo?
    @State private var newNote = false
    @State private var closed = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var failure: String?
    @State private var savedConversion: Conversion?

    private struct Conversion {
        let original: Capture
        let record: Capture
    }

    init(id: UUID, store: CaptureStore, sync: CaptureFolderSync, archive: PhoneMemoArchive, initialTopic: String?,
         close: @escaping (Bool) -> Void, remember: @escaping (UUID) -> Void,
         onSaved: @escaping (Capture, String) -> Void, askAbout: @escaping (UUID, Bool) -> Void) {
        self.askAbout = askAbout
        self.onSaved = onSaved
        self.initialTopic = initialTopic
        self.store = store
        self.sync = sync
        self.archive = archive
        self.close = close
        self.remember = remember
        var draft = archive.resume(id, from: store)
        if draft.isEmpty && !store.hasProcessed(id) { draft.initialTopic = initialTopic }
        _memo = State(initialValue: draft)
        _published = State(initialValue: store.records.first { $0.id == draft.id }.map(PhoneMemo.init))
        _newNote = State(initialValue: !store.hasProcessed(draft.id))
        _autoFocus = State(initialValue: draft.isEmpty && !store.hasProcessed(draft.id))
        _attachments = StateObject(wrappedValue: PhoneAttachmentDraft(draft.attachment))
    }

    var body: some View {
        NavigationStack {
            editor
                .navigationTitle("笔记")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { header }
                .safeAreaInset(edge: .bottom, spacing: 0) { toolbar.disabled(saving) }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
            guard drag.startLocation.x <= 16, drag.translation.width >= 55,
                  drag.translation.width > abs(drag.translation.height) * 1.5 else { return }
            saveAndPerform { leave(toMemoList: false) }
        })
    }

    private var memoText: some View {
        PhoneMarkdownEditor(
            text: Binding(
                get: { memo.text },
                set: { [id = memo.id] value in
                    guard !closed, memo.id == id, memo.text != value else { return }
                    memo.text = value
                    memo.updatedAt = Date()
                    _ = persist()
                }
            ),
            session: input, isMemo: true, autoFocus: autoFocus, placeholder: "写点什么…", externalScroll: true
        )
        .id(memo.id)
    }

    private var editor: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        // Reserve just the written text. Keep the same WebKit surface
                        // behind the whitespace so tapping below a note still edits it.
                        Color.clear.frame(height: input.height).allowsHitTesting(false)
                        if let attachment = attachments.attachment {
                            PhoneEditorAttachments(attachment: attachment, directory: store.localDirectory, sync: sync,
                                                   editing: input.focused, busy: saving || attachments.isImporting,
                                                   compact: input.focused) { attachments.remove(at: $0) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: max(0, geometry.size.height - PhoneEditorLayout.top), alignment: .topLeading)
                    .background { memoText }
                    .padding(.horizontal, PhoneEditorLayout.inset)
                    .padding(.top, PhoneEditorLayout.top)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            if let failure = failure ?? attachments.failure {
                Text(failure).font(.footnote).foregroundStyle(PhonePalette.overdue)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 4)
                    .accessibilityIdentifier("phoneMemoError")
            }
            if let conversion = savedConversion {
                HStack {
                    Text("已归入" + conversion.record.category.label).font(.subheadline)
                    Spacer()
                    NevenActionIcon.undo.button("撤销") { saveAndPerform(undoConversion) }
                        .disabled(saving || attachments.isImporting)
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("phoneMemoUndo")
                }
                .padding(.horizontal, 14)
                .background(PhonePalette.selection, in: .rect(cornerRadius: 12))
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PhonePalette.surface, ignoresSafeAreaEdges: .all)
        .sheet(item: $moveTarget) { record in
            PhoneMoveSheet(record: record, catalog: sync.browseCatalog) { id in
                guard store.moveToTopic(record.id, category: .idea, topicID: id, catalog: sync.browseCatalog) else {
                    store.clearError()
                    return false
                }
                lastEdit = record.id
                lastMessage = id == nil ? "已移到待分类" : "已移至所选主题"
                return true
            }
        }
        .sheet(item: $conversionTarget) { original in
            PhoneScheduleSheet(initial: TaskSchedule(date: nil), converting: true) { schedule, _ in
                guard store.records.contains(original) else { return false }
                return classify(as: .task, schedule: schedule)
            }
        }
        .alert("这篇笔记已经清空", isPresented: $confirmEmpty) {
            Button("继续编辑", role: .cancel) { input.focus() }
            Button("保留原文并返回") { finishLeaving(toMemoList: false) }
            Button("移到最近删除", role: .destructive) { deleteEmptyMemo() }
        } message: {
            Text("保留原文会恢复到上次保存的内容。")
        }
        .alert("这条笔记已在另一端修改", isPresented: $conflict) {
            Button("保留两份") {
                guard let copy = archive.saveCopy(memo, in: store) else {
                    failure = "副本未能保存，草稿仍保留在本机。"
                    return
                }
                try? archive.remove(memo)
                closed = true
                close(false)
                onSaved(copy, "已将本次修改另存为笔记")
            }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("保留两份会把当前修改另存到待分类，另一端的内容保持原样。")
        }
        .onChange(of: attachments.attachment) { _, attachment in
            guard !closed, memo.attachment != attachment else { return }
            _ = persist()
        }
        .onChange(of: memo.id, initial: true) { _, id in remember(id) }
        .onChange(of: store.wasDeleted(memo.id) && !attachments.isImporting, initial: true) { _, deleted in
            if deleted && !closed { saveAndPerform { leave(toMemoList: true) } }
        }
        .task(id: memo.updatedAt) {
            do { try await Task.sleep(for: .milliseconds(1000)) } catch { return }
            if !closed && !saving && !store.wasDeleted(memo.id) && !memo.isEmpty { _ = publishMemo() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { saveAndPerform {} }
        }
    }

    @ToolbarContentBuilder
    private var header: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                saveAndPerform { leave(toMemoList: false) }
            } label: {
                NevenActionIcon.back.label("返回列表", size: 22).labelStyle(.iconOnly)
            }
            .tint(PhonePalette.ink)
            .accessibilityIdentifier("phoneMemoBrowse")
            .disabled(saving || attachments.isImporting)
        }
        if let dayPanel { ToolbarItem(placement: .topBarLeading) { DayCapsuleButton(link: dayPanel) } }
        ToolbarItem(placement: .principal) {
            PhoneEditorTimestamp(date: memo.updatedAt)
        }
        if !memo.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                PhoneInsightButton(talk: { askAboutMemo(true) }) { askAboutMemo(false) }
                    .disabled(saving || attachments.isImporting)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                NevenActionIcon.compose.button("保存并新建笔记") {
                    saveAndPerform {
                        finishNewNote()
                        var next = PhoneMemo()
                        next.initialTopic = initialTopic
                        load(next)
                        savedConversion = nil
                    }
                }
                .accessibilityIdentifier("phoneMemoNext")
                if let original = store.records.first(where: { $0.id == memo.id })?.originalTranscript {
                    Button {
                        UIPasteboard.general.string = original
                        PhoneFeedback.confirm()
                    } label: { NevenActionIcon.copy.label("复制原始转写") }
                }
                Divider()
                ForEach(CaptureCategory.filingDestinations.filter { $0 != .idea }) { category in
                    Button {
                        saveAndPerform {
                            if category == .task {
                                input.dismissKeyboard()
                                conversionTarget = store.records.first { $0.id == memo.id && $0.category == .idea }
                            } else {
                                classify(as: category)
                            }
                        }
                    } label: { category.moduleGlyph.label("转为" + category.label) }
                }
            } label: {
                NevenActionIcon.more.label("更多操作", size: 22)
            }
            .tint(PhonePalette.ink)
            .disabled(saving || attachments.isImporting || memo.isEmpty)
            .accessibilityIdentifier("phoneMemoClassify")
        }
    }

    private func askAboutMemo(_ voice: Bool) {
        input.dismissKeyboard()
        saveAndPerform {
            guard !memo.isEmpty else { return }
            askAbout(memo.id, voice)
        }
    }

    private var toolbar: some View {
        PhoneEditorBar(session: input, attachments: attachments, directory: store.localDirectory,
                       category: .idea, record: store.records.first { $0.id == memo.id },
                       catalog: sync.browseCatalog, initialTopic: memo.initialTopic, canMove: !memo.isEmpty,
                       prepareFormat: {}, prepareAttachment: input.dismissKeyboard, resume: input.focus,
                       move: {
            saveAndPerform {
                input.dismissKeyboard()
                moveTarget = store.records.first { $0.id == memo.id && $0.category == .idea }
            }
        }, dismissKeyboard: input.dismissKeyboard)
    }

    private func load(_ entry: PhoneMemo) {
        newNote = !store.hasProcessed(entry.id)
        published = store.records.first { $0.id == entry.id }.map(PhoneMemo.init)
        memo = entry
        autoFocus = entry.isEmpty && !store.hasProcessed(entry.id)
        attachments.finish(keeping: entry.attachment)
        attachments.failure = nil
        failure = nil
    }

    @discardableResult
    private func persist() -> Bool {
        if memo.attachment != attachments.attachment {
            memo.attachment = attachments.attachment
            memo.updatedAt = Date()
        }
        if memo.recoveryID == nil { memo.recoveryID = UUID() }
        do {
            try archive.save(memo)
            if attachments.includesImports, attachments.attachment == memo.attachment { attachments.finish(keeping: memo.attachment) }
            failure = nil
            return true
        } catch {
            failure = "笔记未能保存，内容仍在此页。请稍后重试。"
            return false
        }
    }

    private func publishMemo(canPrompt: Bool = false) -> Bool {
        let changed = published?.text != memo.text || published?.attachment != attachments.attachment
        if !changed, !store.wasDeleted(memo.id) {
            try? archive.remove(memo)
            return true
        }
        guard persist() else { return false }
        guard !memo.isEmpty else { return true }
        if store.wasDeleted(memo.id) {
            let base = published ?? store.recentlyDeleted.first { $0.id == memo.id }.map { PhoneMemo($0.record) }
            let unchanged = base.map { $0.text == memo.text && $0.attachment == memo.attachment } ?? false
            if !unchanged {
                // Never overwrite a tombstone. Only retire the draft after its replacement commits.
                guard let copy = archive.saveCopy(memo, in: store) else {
                    failure = "新笔记保存失败，草稿已保留，请重试。"
                    return false
                }
                onSaved(copy, "原笔记已删除，修改已另存")
            }
            try? archive.remove(memo)
            closed = true
            input.dismissKeyboard()
            close(true)
            return false
        }
        var candidate = memo
        if let base = published, let current = store.records.first(where: { $0.id == memo.id }) {
            do {
                // A recovered draft may predate the version loaded on reopening.
                guard current.category == .idea, memo.baseRevision == nil || memo.baseRevision == base.baseRevision,
                      let text = CaptureEdits.text(base: base.text, local: memo.text, remote: current.unifiedNoteText)
                else { throw CaptureEdits.Conflict.overlappingEdits }
                candidate.text = text
                candidate.attachment = try CaptureEdits.files(base: base.attachment, local: memo.attachment, remote: current.attachment)
                candidate.updatedAt = max(candidate.updatedAt, current.updatedAt.addingTimeInterval(0.001))
            } catch {
                failure = "两端的修改无法自动合并，草稿已保留。返回时可保留两份。"
                if canPrompt { conflict = true }
                return false
            }
        }
        if let base = memo.baseRevision {
            candidate.updatedAt = max(candidate.updatedAt, base.addingTimeInterval(0.001))
        }
        guard store.saveQuickMemo(candidate.capture(in: store.localDirectory)) else {
            failure = store.errorMessage ?? "这条笔记已在另一端更改，当前草稿已保留在本机。"
            store.clearError()
            return false
        }
        memo = candidate
        attachments.finish(keeping: candidate.attachment)
        memo.baseRevision = store.records.first { $0.id == memo.id }?.updatedAt
        lastEdit = memo.id
        lastMessage = published == nil ? "已添加笔记" : "修改已保存"
        published = memo
        try? archive.remove(memo)
        return true
    }

    private func saveAndPerform(_ action: @escaping () -> Void) {
        guard !closed, !saving, !attachments.isImporting else { return }
        saving = true
        input.flush { [id = memo.id] ready in
            defer { saving = false }
            guard !closed, id == memo.id, !attachments.isImporting else { return }
            guard ready else {
                failure = "编辑内容暂未保存，请重试。"
                return
            }
            guard publishMemo(canPrompt: scenePhase == .active) else { return }
            action()
        }
    }

    private func leave(toMemoList: Bool) {
        if memo.isEmpty, let published, !published.isEmpty, !store.wasDeleted(memo.id) {
            input.dismissKeyboard()
            confirmEmpty = true
            return
        }
        finishLeaving(toMemoList: toMemoList)
    }

    private func deleteEmptyMemo() {
        guard memo.isEmpty, let record = store.records.first(where: { $0.id == memo.id }),
              record.category == .idea, record.updatedAt == published?.baseRevision,
              record.unifiedNoteText == published?.text, record.attachment == published?.attachment else {
            failure = "另一端已修改这篇笔记，未删除。请返回列表查看最新内容。"
            return
        }
        guard store.delete(memo.id) else {
            failure = store.errorMessage ?? "无法删除，请重试。"
            store.clearError()
            return
        }
        PhoneFeedback.confirm()
        finishLeaving(toMemoList: false)
    }

    private func finishNewNote() {
        guard newNote, let record = store.records.first(where: { $0.id == memo.id }),
              record.updatedAt == published?.baseRevision, record.unifiedNoteText == memo.text else { return }
        newNote = false
        store.onNewNote?(record, nil)
    }

    private func finishLeaving(toMemoList: Bool) {
        finishNewNote()
        closed = true
        input.dismissKeyboard()
        close(toMemoList)
        if let lastEdit, let result = store.records.first(where: { $0.id == lastEdit }) {
            onSaved(result, lastMessage)
        }
    }

    @discardableResult
    private func classify(as category: CaptureCategory, schedule: TaskSchedule? = nil) -> Bool {
        guard !memo.isEmpty,
              let original = store.records.first(where: { $0.id == memo.id && $0.category == .idea }) else { return false }
        let saved: Bool
        if let schedule, category == .task {
            var task = original
            task.changeCategory(to: .task)
            task.applyWorkspaceSchedule(schedule.date, recurrence: schedule.recurrence, precision: schedule.precision)
            saved = store.update(task, preserveDueDate: true, preserveLink: true)
        } else {
            saved = store.setCategory(category, for: original.id)
        }
        guard saved,
              let record = store.records.first(where: { $0.id == original.id && $0.category == category }) else {
            failure = store.errorMessage ?? "未能归类，请重试。"
            store.clearError()
            return false
        }
        lastEdit = record.id
        lastMessage = "已转为" + record.category.label
        var next = PhoneMemo()
        next.initialTopic = initialTopic
        load(next)
        savedConversion = Conversion(original: original, record: record)
        return true
    }

    private func undoConversion() {
        guard let conversion = savedConversion else { return }
        guard store.undoMemoConversion(conversion.original, converted: conversion.record),
              let restored = store.records.first(where: { $0.id == conversion.original.id }) else {
            failure = store.errorMessage ?? "未能撤销归类。"
            store.clearError()
            return
        }
        savedConversion = nil
        lastEdit = restored.id
        lastMessage = "已恢复为笔记"
        load(PhoneMemo(restored))
    }
}

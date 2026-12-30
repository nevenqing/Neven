import AppKit
import SwiftUI

struct MacMemoEditor: View {
    let id: UUID
    let initialDate: Date
    let focusOnOpen: Bool
    let compact: Bool
    let convert: (CaptureCategory) -> Void
    let close: () -> Void
    @ObservedObject var store: CaptureStore
    @EnvironmentObject private var detailSession: InboxDetailSession
    @State private var owner = UUID()
    @StateObject private var markdownSession = TaskMarkdownEditingSession()
    @State private var source: String
    @State private var savedSource: String
    @State private var memoHeight: CGFloat? = 44
    @State private var autosave: Task<Void, Never>?
    @State private var saving = false
    @State private var flushCallbacks: [(Bool) -> Void] = []
    @State private var importing = false
    @State private var failure: String?
    @State private var editConflict = false

    init(id: UUID, initialDate: Date, store: CaptureStore, focusOnOpen: Bool = false,
         compact: Bool = false, convert: @escaping (CaptureCategory) -> Void, close: @escaping () -> Void) {
        self.id = id
        self.focusOnOpen = focusOnOpen
        self.initialDate = initialDate
        self.store = store
        self.compact = compact
        self.convert = convert
        self.close = close
        let text = store.records.first(where: { $0.id == id })?.unifiedNoteText ?? ""
        _source = State(initialValue: text)
        _savedSource = State(initialValue: text)
    }

    private var record: Capture? { store.records.first { $0.id == id && $0.category == .idea } }

    var body: some View {
        VStack(spacing: 0) {
            RecordEditorToolbar(category: .idea, compact: compact, busy: importing || saving,
                                originalInput: record?.originalTranscript,
                                format: markdownSession.apply, attach: chooseFiles, convert: convert, close: close) {
                RecordEditorTimestamp(date: record?.updatedAt ?? initialDate)
                    .accessibilityIdentifier("macMemoTimestamp")
            }

            GeometryReader { area in
                let width = RecordEditorLayout.textWidth(in: area.size.width)
                let available = max(44, area.size.height - RecordEditorLayout.top - 8)
                let attachment = record?.attachment
                // Leave a visible strip of the attachment even in a long,
                // internally scrolling document. Source mode uses the full editor.
                let textLimit = max(44, available - min(120, floor(available * 0.3)))
                let editorHeight = attachment == nil ? available : memoHeight.map { min(textLimit, max(44, $0)) } ?? available
                ScrollView {
                    // WebKit already includes the paragraph's bottom inset.
                    VStack(alignment: .leading, spacing: 0) {
                        TaskMarkdownEditor(markdown: $source, session: markdownSession, recordID: id,
                                           automaticallyFocus: focusOnOpen || record == nil, isMemo: true,
                                           saveChanges: { flush { _ in } }, closeEditor: close,
                                           onAttachments: { importItems($0, origin: .macClipboard) },
                                           onDroppedAttachments: { importItems($0, origin: .macDrop) },
                                           onAttachmentFailure: { failure = "无法读取附件，请重新选择。" },
                                           onMemoHeight: attachment == nil ? nil : { memoHeight = $0 })
                            .frame(width: width, height: editorHeight)
                            .accessibilityIdentifier("macMemoEditor")
                        if let attachment {
                            AttachmentPreview(attachment: attachment,
                                              mediaBounds: RecordEditorLayout.mediaBounds(for: attachment, width: width,
                                                                                        viewport: available),
                                              onRemove: { removeAttachment($0, expected: attachment) })
                        }
                    }
                    .frame(width: width, alignment: .leading)
                    .padding(.top, RecordEditorLayout.top).padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            if store.attachmentRemovalUndo?.recordID == id {
                Button("撤销移除附件") { store.undoAttachmentRemoval(in: id) }
                    .buttonStyle(.link)
                    .font(.caption)
                    .padding(.vertical, 4)
            }
            if editConflict {
                HStack {
                    Text("两端的修改无法自动合并。")
                    Button("另存本机内容到笔记待分类") {
                        markdownSession.flush { ready in
                            if ready { keepEditCopy() } else { failure = "正文暂未保存，请重试。" }
                        }
                    }.buttonStyle(.link).disabled(importing || saving)
                }.font(.caption).padding(8)
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(SuishouTheme.overdue).padding(8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SuishouTheme.paper)
        .overlay(alignment: .topTrailing) {
            if importing {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("正在添加附件")
                    .padding(12)
            }
        }
        .onAppear { detailSession.register(owner, recordID: id, flush: flush) }
        .onChange(of: source) { _, _ in
            autosave?.cancel()
            guard source != savedSource else { return }
            autosave = Task {
                do { try await Task.sleep(for: .milliseconds(420)) } catch { return }
                if !importing && !saving { _ = persist() }
            }
        }
        .onChange(of: record?.unifiedNoteText) { _, latest in
            guard let latest, source == savedSource, latest != savedSource else { return }
            editConflict = false
            savedSource = latest
            source = latest
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            if !persist(), editConflict { keepEditCopy() }
        }
        .onDisappear {
            autosave?.cancel()
            if !persist(), editConflict { keepEditCopy() }
            detailSession.unregister(owner)
        }
    }

    private func keepEditCopy() {
        guard editConflict, var local = record else { return }
        local.quickMemoText = source
        let copy = CaptureEdits.copy(of: local)
        guard store.importRecords([copy]) == 1 else { failure = "副本保存失败，请重试。"; return }
        savedSource = record?.unifiedNoteText ?? savedSource
        source = savedSource
        editConflict = false
        failure = nil
    }

    private func persist(adding attachment: CaptureAttachment? = nil, origin: CaptureOrigin = .macMemo) -> Bool {
        let current = record
        guard source != savedSource || attachment != nil else { editConflict = false; return true }
        guard let merged = CaptureEdits.text(base: savedSource, local: source, remote: current?.unifiedNoteText ?? savedSource) else {
            editConflict = true
            if attachment != nil { failure = "附件未添加，请保留副本后重新添加。" }
            return false
        }
        editConflict = false
        let files = attachment ?? current?.attachment
        let plain = merged.trimmingCharacters(in: .whitespacesAndNewlines)
        if current == nil && plain.isEmpty && files == nil { return true }
        let split = QuickCaptureMarkdown.titleAndBody(merged)
        let title = split?.title ?? (plain.isEmpty ? (files?.title ?? "新笔记") : plain)
        let created = current?.createdAt ?? initialDate
        let draft = Capture(id: id, text: title, kind: .inbox,
                            link: CaptureClassifier.foundLink(in: merged), createdAt: created,
                            dueDate: nil, completed: false,
                            updatedAt: max(Date(), current?.updatedAt.addingTimeInterval(0.001) ?? created),
                            attachment: files, noteTitle: title, noteMarkdown: split?.markdown ?? "",
                            quickMemoText: merged, origin: plain.isEmpty ? origin : .macMemo)
        guard store.saveQuickMemo(draft),
              store.records.contains(where: { $0.id == id && $0.category == .idea }) else {
            failure = store.errorMessage ?? "笔记未保存，编辑内容仍留在此页。"
            store.clearError()
            return false
        }
        savedSource = merged
        if source != merged { source = merged }
        failure = nil
        return true
    }

    private func flush(_ completion: @escaping (Bool) -> Void) {
        flushCallbacks.append(completion)
        drainFlush()
    }

    private func drainFlush() {
        guard !importing, !saving, !flushCallbacks.isEmpty else { return }
        saving = true
        autosave?.cancel()
        let callbacks = flushCallbacks
        flushCallbacks.removeAll()
        markdownSession.flush { ready in
            if !ready { failure = "编辑内容暂未保存，请重试。" }
            let saved = ready && persist()
            saving = false
            callbacks.forEach { $0(saved) }
            if saved { drainFlush() } else { failPendingFlushes() }
        }
    }

    private func failPendingFlushes() {
        let callbacks = flushCallbacks
        flushCallbacks.removeAll()
        callbacks.forEach { $0(false) }
    }

    private func chooseFiles() {
        guard !importing, !saving else { return }
        RecordAttachmentPicker.chooseFiles { urls in importItems(urls.map(RecordAttachmentPicker.Input.file)) }
    }

    private func importItems(_ items: [RecordAttachmentPicker.Input], origin: CaptureOrigin = .macMemo) {
        guard !items.isEmpty, !importing, !saving else { return }
        importing = true
        let previous = record?.attachment
        let directory = store.localDirectory.appendingPathComponent("Attachments", isDirectory: true)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try RecordAttachmentPicker.importItems(items, addingTo: previous, directory: directory) }
            }.value
            importing = false
            var added = false
            defer { if added { drainFlush() } else { failPendingFlushes() } }
            switch result {
            case .success(let selection):
                // A sync update can change attachments while the files are being copied.
                guard record?.attachment == previous else {
                    selection.discard()
                    failure = "附件已在另一端更新，请重新添加。"
                    return
                }
                added = persist(adding: selection.attachment, origin: origin)
                if added { selection.finish(keeping: record?.attachment) }
                else { selection.discard() }
            case .failure(let error):
                if !(error is CancellationError) { failure = error.localizedDescription }
            }
        }
    }

    private func removeAttachment(_ index: Int, expected: CaptureAttachment) {
        flush { saved in
            guard saved, var current = record, (0..<expected.count).contains(index) else { return }
            guard current.attachment == expected else {
                failure = "附件列表已更新，请重新选择要移除的附件。"
                return
            }
            current.attachment = expected.removingItem(at: index)
            if !store.update(current, recordAttachmentRemoval: true, preserveLink: true) {
                failure = store.errorMessage ?? "无法移除附件。"
                store.clearError()
            }
        }
    }
}

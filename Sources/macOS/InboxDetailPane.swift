import AppKit
import SwiftUI

/// Serialize selection changes with the active editor. While a flush is in progress, the latest destination wins.
@MainActor
final class InboxDetailSession: ObservableObject {
    typealias Flush = (@escaping (Bool) -> Void) -> Void
    // Only the navigation highlights observe this. The list and editor keep
    // their committed selection until the current draft has actually saved.
    final class Feedback: ObservableObject {
        @Published var target: (module: String, selection: String?)?
    }

    let feedback = Feedback()
    private var owner: UUID?
    private var recordID: UUID?
    private var flush: Flush?
    private var pending: (() -> Void)?
    private var flushing = false
    private var scheduled: Task<Void, Never>?
    private var lastNavigation: ContinuousClock.Instant?

    func register(_ id: UUID, recordID: UUID, flush: @escaping Flush) {
        if owner != id, flushing { resetPending() }
        owner = id
        self.recordID = recordID
        self.flush = flush
    }

    func unregister(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        recordID = nil
        flush = nil
        resetPending()
    }

    private func resetPending() {
        scheduled?.cancel()
        scheduled = nil
        pending = nil
        flushing = false
        if feedback.target != nil { feedback.target = nil }
    }

    func flushRecord(_ id: UUID, completion: @escaping (Bool) -> Void) {
        guard recordID == id, let flush else { completion(true); return }
        flush(completion)
    }

    func navigate(module: String, selection: String? = nil, _ change: @escaping () -> Void) {
        let now = ContinuousClock.now
        let rapid = lastNavigation.map { now - $0 < .milliseconds(170) } ?? false
        lastNavigation = now
        feedback.target = (module, selection)
        scheduled?.cancel()
        scheduled = nil
        pending = change
        // Never cancel a save. Collapse a burst *before* asking the current
        // editor for its final value, so typing during the wait is included.
        guard !flushing else { return }
        guard rapid else { drain(); return }
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            scheduled = nil
            drain()
        }
    }

    func leave(_ change: @escaping () -> Void) {
        scheduled?.cancel()
        scheduled = nil
        if feedback.target != nil { feedback.target = nil }
        pending = change
        drain()
    }

    private func drain() {
        guard !flushing, let change = pending else { return }
        guard let flush else { resetPending(); change(); return }
        flushing = true
        let source = owner
        flush { [weak self] saved in
            guard let self, owner == source else { return }
            let next = pending
            resetPending()
            if saved { next?() }
        }
    }
}

struct InboxDetailPane: View {
    let record: Capture
    let focusOnOpen: Bool
    @ObservedObject var store: CaptureStore
    let toggleCompletion: (UUID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceCompletionMotion
    var isCompact: Bool = false
    let webpageTitle: String?
    let audioTranscriptionStatus: AutomaticAudioTranscription.Status?
    let retryAudioTranscription: () -> Void
    let close: () -> Void
    @EnvironmentObject private var detailSession: InboxDetailSession
    @State private var ownerID = UUID()
    @State private var draft: Capture
    @State private var lastSavedRecord: Capture
    @State private var title: String
    @State private var manualDeadline: Bool
    @State private var editingTitle = false
    @State private var editingDeadline = false
    @State private var categoryHovered = false
    @State private var editingLink = false
    @State private var linkAddress = ""
    @State private var loadedPageTitles: [URL: String] = [:]
    @State private var editingWebRemark = false
    @FocusState private var titleFocused: Bool
    @State private var autoSave: Task<Void, Never>?
    @State private var titleSave: Task<Void, Never>?
    @State private var showFailure = false
    @State private var editConflict = false
    @State private var saving = false
    @State private var flushCallbacks: [(Bool) -> Void] = []
    @State private var pendingCategory: CaptureCategory?
    @State private var attachmentError: String?
    @State private var selectingAttachments = false
    @State private var measuredHeadingHeight: CGFloat = 28
    @State private var measuredAttachmentHeight: CGFloat = 0
    @State private var editorVisible = true
    @State private var queuedAttachments: [RecordAttachmentPicker.Input] = []
    @State private var newAttachmentSelections: [RecordAttachmentPicker.Selection] = []
    @StateObject private var markdownSession = TaskMarkdownEditingSession()
    @StateObject private var webReader = CollectionWebReader()
    private let calendarAnchor: Date?

    init(record: Capture, store: CaptureStore, toggleCompletion: @escaping (UUID) -> Void,
         isCompact: Bool = false, focusOnOpen: Bool = false, webpageTitle: String? = nil,
         audioTranscriptionStatus: AutomaticAudioTranscription.Status? = nil,
         retryAudioTranscription: @escaping () -> Void = {}, close: @escaping () -> Void) {
        self.record = record
        self.focusOnOpen = focusOnOpen
        _editingWebRemark = State(initialValue: focusOnOpen && record.category == .collection)
        self.store = store
        self.toggleCompletion = toggleCompletion
        self.isCompact = isCompact
        self.webpageTitle = webpageTitle
        self.audioTranscriptionStatus = audioTranscriptionStatus
        self.retryAudioTranscription = retryAudioTranscription
        self.close = close
        _draft = State(initialValue: record)
        _lastSavedRecord = State(initialValue: record)
        _title = State(initialValue: record.displayTitle(webpageTitle: webpageTitle,
                                                        linkFallbackTitle: Self.linkFallbackTitle(for: record)))
        calendarAnchor = record.dueDate
        _manualDeadline = State(initialValue: Self.isManualDeadline(record))
    }

    private static func isManualDeadline(_ record: Capture) -> Bool {
        guard record.kind == .task else { return false }
        if let value = record.dueDateIsManual { return value }
        let inferred = CaptureClassifier.dueDate(in: record.text, capturedAt: record.createdAt, defaultDay: record.dueDate)
        return record.dueDate != inferred && record.dueDate != inferred.map(Calendar.current.startOfDay(for:))
    }

    private var selectedCategory: Binding<CaptureCategory> {
        Binding(get: { draft.category }, set: { category in
            guard category != draft.category else { return }
            pendingCategory = category
            flush { _ in }
        })
    }

    private var webPreviewURL: URL? {
        draft.category == .collection && isPreviewURL(draft.link) ? draft.link : nil
    }

    private static func linkFallbackTitle(for record: Capture) -> String? {
        record.category == .collection && isPreviewURL(record.link) ? "网页收藏" : nil
    }

    private var resolvedWebpageTitle: String? {
        let cachedTitle = draft.link == record.link ? webpageTitle : nil
        guard let url = webPreviewURL else { return cachedTitle }
        return loadedPageTitles[url] ?? SharePreview.readableTitle(cachedTitle, for: url)
    }

    private var heading: String {
        draft.displayTitle(webpageTitle: resolvedWebpageTitle, linkFallbackTitle: Self.linkFallbackTitle(for: draft))
    }

    private func changeCategory(to category: CaptureCategory) {
        draft.changeCategory(to: category)
        draft.completed = false
        manualDeadline = false
        draft.dueDate = category == .task ? inferredDeadline?.date : nil
        draft.dueDateIsManual = nil
        draft.manualPrecision = nil
        draft.taskRecurrence = nil
        draft.taskRecurrenceAnchor = nil
        title = heading
        editingTitle = false
    }

    private var inferredDeadline: CaptureClassifier.DeadlineMatch? {
        CaptureClassifier.detectedDeadline(in: draft.text, capturedAt: draft.createdAt, defaultDay: calendarAnchor)
    }

    private var markdown: Binding<String> {
        Binding(get: { draft.kind == .task ? (draft.taskMarkdown ?? "") : draft.noteBody }, set: { input in
            if draft.kind == .task { draft.taskMarkdown = input.isEmpty ? nil : input }
            else if input != draft.noteBody { draft.noteMarkdown = input }
        })
    }

    var body: some View {
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if isCompact {
                    Button(action: close) { Label("返回", systemImage: "chevron.left") }
                        .buttonStyle(WorkspaceControlStyle()).keyboardShortcut(.cancelAction)
                        .accessibilityLabel("返回记录列表")
                }
                if !isCompact, draft.kind == .task { taskControls }
                Spacer(minLength: 0)
                addAttachmentButton
                Menu {
                    if draft.category == .task, let source = draft.originalTaskInput {
                        Button("复制原始输入", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(source, forType: .string)
                        }
                        Divider()
                    }
                    ForEach(CaptureCategory.filingDestinations) { category in
                        Button {
                            selectedCategory.wrappedValue = category
                        } label: {
                            if category == draft.category { Label(category.label, systemImage: "checkmark") }
                            else { Text(category.label) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(draft.category.label).font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                    }
                    .frame(minHeight: 28).foregroundStyle(SuishouTheme.muted)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .padding(.horizontal, 4).frame(minHeight: 28)
                .background(categoryHovered ? Color.primary.opacity(0.065) : .clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onHover { categoryHovered = $0 }
                .tint(SuishouTheme.muted)
                .help("更改记录类型")
                .accessibilityLabel("记录分类 " + draft.category.label)
                .disabled(saving || selectingAttachments)
                if !isCompact {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceControlStyle()).keyboardShortcut(.cancelAction)
                    .foregroundStyle(SuishouTheme.muted)
                    .accessibilityLabel("关闭详情").help("关闭详情（Esc）")
                }
            }
            .padding(.horizontal, 12).frame(height: 44)
            Rectangle().fill(SuishouTheme.workspaceSeparator).frame(height: 0.5)
            GeometryReader { area in
                ScrollView {
                    detailContent(viewport: area.size)
                }
            }
            if editConflict {
                HStack {
                    Text("两端的修改无法自动合并。")
                    Button("另存本机内容到笔记待整理") {
                        if editingTitle { applyTitle() }
                        markdownSession.flush { ready in
                            if ready { keepEditCopy() } else { showFailure = true }
                        }
                    }
                    .buttonStyle(.link)
                    .disabled(selectingAttachments || saving)
                }
                .font(.caption).padding(8)
            }
            if showFailure {
                Text("修改尚未保存，请按 ⌘S 重试。").font(.caption).foregroundStyle(.red)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .accessibilityIdentifier("inboxDetailPane")
        .foregroundStyle(SuishouTheme.ink).tint(SuishouTheme.accent).background(SuishouTheme.paper)
        .background(DetailSaveShortcut { flush { _ in } }.frame(width: 0, height: 0))
        .onAppear {
            editorVisible = true
            detailSession.register(ownerID, recordID: record.id, flush: flush)
        }
        .onChange(of: record) { _, updated in
            guard updated.id == draft.id, updated != lastSavedRecord else { return }
            if editingTitle && title != heading { applyTitle(normalizeInput: false) }
            guard let merged = CaptureEdits.combine(base: lastSavedRecord, local: draft, remote: updated) else {
                editConflict = true
                return
            }
            let refreshTitle = !editingTitle || title == heading
            draft = merged
            editConflict = false
            if draft.dueDate != lastSavedRecord.dueDate || draft.dueDateIsManual != lastSavedRecord.dueDateIsManual {
                manualDeadline = Self.isManualDeadline(draft)
            }
            lastSavedRecord = updated
            if refreshTitle { title = heading }
        }
        .onChange(of: resolvedWebpageTitle) { previous, _ in
            let previousHeading = draft.displayTitle(webpageTitle: previous,
                                                      linkFallbackTitle: Self.linkFallbackTitle(for: draft))
            if !editingTitle || title == previousHeading { title = heading }
        }
        .alert("更改链接", isPresented: $editingLink) {
            TextField("网页地址", text: $linkAddress)
            Button("取消", role: .cancel) {}
            Button("应用") {
                guard let url = URL(string: linkAddress.trimmingCharacters(in: .whitespacesAndNewlines)),
                      let previous = draft.link else { return }
                draft.text = draft.text.replacingOccurrences(of: previous.absoluteString, with: url.absoluteString)
                draft.link = url
            }
            .disabled(!isPreviewURL(URL(string: linkAddress.trimmingCharacters(in: .whitespacesAndNewlines))))
        }
        .onChange(of: title) { _, _ in
            titleSave?.cancel()
            guard editingTitle else { return }
            titleSave = Task {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard editorVisible, editingTitle, !saving, !selectingAttachments else { return }
                applyTitle(normalizeInput: false)
                _ = persistDraft()
            }
        }
        .onChange(of: draft) { _, _ in
            autoSave?.cancel()
            guard draft != lastSavedRecord else { return }
            autoSave = Task {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard editorVisible, !saving, !selectingAttachments else { return }
                _ = persistDraft()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !saving, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            queueAttachments(urls.map(RecordAttachmentPicker.Input.file))
            return true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            if editingTitle { applyTitle() }
            if !persistDraft(), editConflict { keepEditCopy() }
        }
        .onDisappear {
            autoSave?.cancel()
            titleSave?.cancel()
            if editingTitle { applyTitle() }
            if !persistDraft(), editConflict { keepEditCopy() }
            editorVisible = false
            detailSession.unregister(ownerID)
            queuedAttachments.removeAll()
            if !editConflict { newAttachmentSelections.forEach { $0.discard() } }
        }
    }

    private var taskControls: some View {
        HStack(spacing: 5) {
            if let archive = record.archivedTaskStatus {
                Label(archive.label, systemImage: "archivebox")
                    .font(.system(size: 12))
                    .foregroundStyle(SuishouTheme.muted)
            } else {
                Button {
                    flush { saved in if saved { toggleCompletion(draft.id) } }
                } label: {
                    WorkspaceTaskMark(completed: record.completed)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceControlStyle())
                .accessibilityLabel(record.completed ? "标为未完成" : "标为完成")
                .help(record.completed ? "标为未完成" : "标为完成")
            }
            Rectangle().fill(SuishouTheme.line).frame(width: 1, height: 16)
            deadlineControls
        }
    }

    private static let titleFont = Font.system(size: 19, weight: .semibold)

    @ViewBuilder
    private var editableTitle: some View {
        if editingTitle {
            TextField(draft.category.label + "标题", text: $title, axis: .vertical)
                .font(Self.titleFont).textFieldStyle(.plain)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .focused($titleFocused).onAppear { titleFocused = true }
                .onSubmit { applyTitle(); editingTitle = false }
                .onChange(of: titleFocused) { _, focused in if !focused { applyTitle(); editingTitle = false } }
        } else {
            Button {
                title = heading
                editingTitle = true
            } label: {
                Text(heading).font(Self.titleFont)
                    .strikethrough(draft.kind == .task && draft.completed)
                    .foregroundStyle(draft.kind == .task && draft.completed ? SuishouTheme.muted : SuishouTheme.ink)
                    .animation(reduceCompletionMotion ? nil : .easeOut(duration: 0.16), value: draft.completed)
                    .lineLimit(draft.kind == .task ? nil : 2)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).multilineTextAlignment(.leading)
            .accessibilityLabel("编辑标题 " + heading).help("点按修改标题")
            .accessibilityIdentifier("editRecordTitle")
        }
    }

    private func bodyEditor(height: CGFloat) -> some View {
        TaskMarkdownEditor(markdown: markdown, session: markdownSession, recordID: draft.id,
                           automaticallyFocus: focusOnOpen || draft.kind == .task || editingWebRemark,
                           saveChanges: { flush { _ in } }, closeEditor: close, onAttachments: queueAttachments,
                           onAttachmentFailure: { attachmentError = "无法读取附件，请重新粘贴或拖入本机文件。" },
                           onFocusChanged: { focused in
                               if webPreviewURL != nil { editingWebRemark = focused }
                           })
            .frame(height: height)
            .accessibilityLabel(draft.category.label + "正文")
            .accessibilityIdentifier("recordMarkdownEditor")
    }

    private func detailContent(viewport: CGSize) -> some View {
        let audio = IdeaAudio(record: draft)
        let previewURL = webPreviewURL
        let compactRemark = previewURL != nil && !editingWebRemark
            && draft.noteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let editorMinimum: CGFloat
        if previewURL == nil {
            editorMinimum = min(144, max(100, floor(viewport.height * 0.24)))
        } else {
            editorMinimum = compactRemark ? 28 : 100
        }
        let spacing: CGFloat = showsAttachmentArea ? 24 : 12
        let inset = min(28, max(16, floor(viewport.width * 0.055)))
        let availableWidth = max(1, viewport.width - 2 * inset)
        let readingWidth = previewURL != nil || showsAttachmentArea ? availableWidth : min(730, availableWidth)
        let availableHeight = max(0, viewport.height - 36 - measuredHeadingHeight - spacing)
        let previewHeight = previewURL == nil ? 0 : max(160, floor(availableHeight - editorMinimum - 12))
        let remainingHeight = availableHeight - (previewURL == nil ? 0 : previewHeight + 12)
        let mediaBounds = CGSize(width: floor(readingWidth),
                                 height: max(90, floor(remainingHeight - editorMinimum)))
        let attachmentHeight = showsAttachmentArea ? measuredAttachmentHeight : 0
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                if draft.kind == .task && isCompact { taskControls }
                editableTitle
                if let audio {
                    Text(audio.recordedAt)
                        .font(.system(size: 12))
                        .foregroundStyle(SuishouTheme.muted)
                }
                if let audioTranscriptionStatus { transcriptionStatus(audioTranscriptionStatus) }
                if draft.kind != .task, let link = draft.link {
                    CollectionPreviewPane(url: link, webpageTitle: resolvedWebpageTitle, sourceOnly: previewURL != nil,
                                          expandPreview: previewURL == nil ? nil : { webReader.expand(title: heading) }) {
                        linkAddress = link.absoluteString
                        editingLink = true
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { measuredHeadingHeight = $0 }
            if let previewURL {
                CollectionWebPreview(url: previewURL, reader: webReader) { loadedPageTitles[previewURL] = $0 }
                    .id(previewURL)
                    .frame(height: previewHeight)
            }
            if showsAttachmentArea {
                editorAttachments(mediaBounds: mediaBounds, leadingAudio: audio?.url)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { measuredAttachmentHeight = $0 }
            }
            if compactRemark {
                HStack {
                    Button {
                        editingWebRemark = true
                    } label: {
                        Label("添加备注", systemImage: "plus")
                            .font(.system(size: 12))
                            .foregroundStyle(SuishouTheme.muted)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("addWebRemark")
                }
            } else {
                bodyEditor(height: max(editorMinimum, remainingHeight - attachmentHeight))
            }
            if draft.kind == .task, let link = draft.link {
                Link(destination: link) { Label(link.absoluteString, systemImage: "arrow.up.right").lineLimit(1) }
                    .font(.callout).truncationMode(.middle)
            }
            FeishuAttachmentStatus(receipt: draft.feishuMedia)
        }
        .frame(width: readingWidth, alignment: .leading)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var addAttachmentButton: some View {
        Button {
            RecordAttachmentPicker.chooseFiles { urls in
                queueAttachments(urls.map(RecordAttachmentPicker.Input.file))
                if !urls.isEmpty { flush { _ in } }
            }
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: 14))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceControlStyle())
        .foregroundStyle(SuishouTheme.muted)
        .accessibilityLabel("添加附件")
        .help("添加附件")
        .disabled(saving || selectingAttachments)
        .accessibilityIdentifier("recordAddAttachment")
    }

    @ViewBuilder
    private func transcriptionStatus(_ status: AutomaticAudioTranscription.Status) -> some View {
        switch status {
        case .waiting:
            Label("录音等待转写", systemImage: "waveform")
                .font(.caption).foregroundStyle(SuishouTheme.muted)
        case .running:
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text("正在转写录音")
            }
            .font(.caption).foregroundStyle(SuishouTheme.muted)
        case .failed(let reason):
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: reason).fixedSize(horizontal: false, vertical: true)
                Button("重试", action: retryAudioTranscription).buttonStyle(.link).fixedSize()
            }
            .font(.caption).foregroundStyle(SuishouTheme.muted)
        }
    }

    private func applyTitle(normalizeInput: Bool = true) {
        guard title != heading else { return }
        let edited = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.isEmpty else { if normalizeInput { title = heading }; return }
        if draft.kind != .task {
            draft.noteTitle = edited
            if normalizeInput { title = edited }
            return
        }
        let previousDeadline = draft.workspaceDeadline
        draft.text = edited
        if let detected = inferredDeadline, !manualDeadline {
            draft.dueDate = detected.date
            draft.dueDateIsManual = nil
            draft.manualPrecision = nil
        } else if draft.dueDate != nil {
            manualDeadline = true
            draft.dueDateIsManual = true
            draft.dueDate = previousDeadline?.date
            draft.manualPrecision = previousDeadline?.precision
        }
        if normalizeInput { title = draft.taskDisplayTitle }
    }

    private func keepEditCopy() {
        guard editConflict, !selectingAttachments else { return }
        let copy = CaptureEdits.copy(of: draft)
        guard store.importRecords([copy]) == 1 else { showFailure = true; return }
        newAttachmentSelections.forEach { $0.finish(keeping: copy.attachment) }
        newAttachmentSelections.removeAll()
        if let latest = store.records.first(where: { $0.id == draft.id }) {
            lastSavedRecord = latest
            draft = latest
            title = heading
            manualDeadline = Self.isManualDeadline(latest)
        }
        editConflict = false
        showFailure = false
    }

    private func persistDraft(recordAttachmentRemoval: Bool = false) -> Bool {
        guard !selectingAttachments else { return false }
        guard let current = store.records.first(where: { $0.id == draft.id }) else { return false }
        if editingTitle && title != heading { applyTitle(normalizeInput: false) }
        guard let merged = CaptureEdits.combine(base: lastSavedRecord, local: draft, remote: current) else {
            editConflict = true
            return false
        }
        editConflict = false
        let deadlineEdited = draft.text != lastSavedRecord.text || draft.kind != lastSavedRecord.kind ||
            draft.dueDate != lastSavedRecord.dueDate || draft.manualPrecision != lastSavedRecord.manualPrecision ||
            draft.dueDateIsManual != lastSavedRecord.dueDateIsManual
        let success = merged == current || store.update(merged, preserveDueDate: deadlineEdited ? manualDeadline : nil,
                                                        recordAttachmentRemoval: recordAttachmentRemoval)
        showFailure = !success
        guard success, let saved = store.records.first(where: { $0.id == draft.id }) else { return false }
        draft = saved
        lastSavedRecord = saved
        if !editingTitle { title = heading }
        newAttachmentSelections.forEach { $0.finish(keeping: saved.attachment) }
        newAttachmentSelections.removeAll()
        return true
    }

    private func flush(_ finished: @escaping (Bool) -> Void) {
        flushCallbacks.append(finished)
        drainFlush()
    }

    private func drainFlush() {
        guard !saving, !selectingAttachments, !flushCallbacks.isEmpty else { return }
        saving = true
        autoSave?.cancel()
        if editingTitle { applyTitle() }
        markdownSession.flush { ready in
            guard ready else { showFailure = true; completeFlush(false); return }
            if let pendingCategory { changeCategory(to: pendingCategory) }
            completeFlush(persistDraft())
        }
    }

    private func completeFlush(_ saved: Bool) {
        saving = false
        pendingCategory = nil
        let callbacks = flushCallbacks
        flushCallbacks.removeAll()
        callbacks.forEach { $0(saved) }
    }

    private var showsAttachmentArea: Bool {
        draft.attachment != nil || selectingAttachments || attachmentError != nil ||
            store.attachmentRemovalUndo?.recordID == draft.id
    }

    private func editorAttachments(mediaBounds: CGSize, leadingAudio: URL?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let attachment = draft.attachment {
                AttachmentPreview(attachment: attachment, mediaBounds: mediaBounds,
                                  leadingAudio: leadingAudio, onRemove: { removeAttachment($0, expected: attachment) })
            }
            if selectingAttachments { ProgressView().controlSize(.small).accessibilityLabel("正在添加附件") }
            if let attachmentError {
                Text(attachmentError).font(.caption).foregroundStyle(SuishouTheme.overdue)
            }
            if store.attachmentRemovalUndo?.recordID == draft.id {
                HStack(spacing: 8) {
                    Text("已移除附件").foregroundStyle(SuishouTheme.muted)
                    Button("撤销") { store.undoAttachmentRemoval(in: draft.id) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("撤销移除附件")
                }
                .font(.caption)
            }
        }
    }

    private func removeAttachment(_ index: Int, expected: CaptureAttachment) {
        guard editorVisible, !saving, !selectingAttachments, (0..<expected.count).contains(index) else { return }
        if !newAttachmentSelections.isEmpty, !persistDraft() { return }
        guard draft.attachment == expected else {
            attachmentError = "附件列表已更新，请重新选择要移除的附件。"
            return
        }
        let beforeRemoval = draft
        if draft.kind != .task {
            if draft.noteMarkdown == nil { draft.noteMarkdown = draft.noteBody }
            if draft.noteTitle == nil { draft.noteTitle = heading }
            if draft.kind == .inbox, draft.category == .collection { draft.kind = .article }
        }
        draft.attachment = draft.attachment?.removingItem(at: index)
        if !persistDraft(recordAttachmentRemoval: true) { draft = beforeRemoval }
    }

    private func queueAttachments(_ items: [RecordAttachmentPicker.Input]) {
        guard !saving, editorVisible, !items.isEmpty else { return }
        queuedAttachments.append(contentsOf: items)
        startQueuedImport()
    }

    private func startQueuedImport() {
        guard !selectingAttachments, !queuedAttachments.isEmpty, editorVisible else { return }
        let batch = queuedAttachments
        let existing = draft.attachment
        queuedAttachments.removeAll()
        selectingAttachments = true
        attachmentError = nil
        let directory = store.localDirectory.appendingPathComponent("Attachments", isDirectory: true)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try RecordAttachmentPicker.importItems(batch, addingTo: existing, directory: directory) }
            }.value
            finishAttachmentImport(result)
        }
    }

    private func finishAttachmentImport(_ result: Result<RecordAttachmentPicker.Selection, Error>) {
        selectingAttachments = false
        switch result {
        case .success(let selection):
            guard editorVisible else { selection.discard(); return }
            newAttachmentSelections.append(selection)
            if draft.kind == .inbox, draft.category == .idea { draft.kind = .thought }
            draft.attachment = selection.attachment
        case .failure(let error):
            completeFlush(false)
            if !(error is CancellationError) { attachmentError = error.localizedDescription }
        }
        startQueuedImport()
        if !flushCallbacks.isEmpty { drainFlush() }
    }

    private func setSchedule(_ schedule: TaskSchedule) {
        if editingTitle { applyTitle() }
        draft.applyWorkspaceSchedule(schedule.date, recurrence: schedule.recurrence, precision: schedule.precision)
        manualDeadline = draft.dueDateIsManual ?? manualDeadline
        title = draft.taskDisplayTitle
    }

    private struct DeadlineText {
        let full: String
        let standard: String
        let brief: String
        let numeric: String

        init(date: Date, precision: CaptureDeadlinePrecision) {
            let calendar = Calendar.current
            let locale = Locale(identifier: "zh_Hans_CN")
            let thisYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
            let suffix = precision.suffix(for: date)
            let monthDay = date.formatted(.dateTime.month().day().locale(locale))
            let weekday = date.formatted(.dateTime.weekday(.abbreviated).locale(locale))
            let label = thisYear ? monthDay : date.formatted(.dateTime.year().month().day().locale(locale))
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            let shortYear = thisYear ? "" : String(components.year ?? 0) + "/"
            full = Capture.exactDeadlineLabel(for: date) + suffix
            standard = weekday + "，" + label + suffix
            brief = label + suffix
            numeric = shortYear + String(components.month ?? 0) + "/" + String(components.day ?? 0)
        }
    }

    private var deadlineControls: some View {
        let dateLabel = draft.workspaceDeadline.map { DeadlineText(date: $0.date, precision: $0.precision) }
        let spokenDate = dateLabel?.full ?? "未设置"
        let spokenValue = draft.taskRecurrence.map { spokenDate + "，" + $0.label } ?? spokenDate
        let overdue = draft.deadlineIsOverdue && draft.archivedTaskStatus == nil
        return Button {
            editingDeadline.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "calendar").font(.system(size: 14))
                if let dateLabel {
                    ViewThatFits(in: .horizontal) {
                        Text(dateLabel.standard).fixedSize()
                        Text(dateLabel.brief).fixedSize()
                        Text(dateLabel.numeric).fixedSize()
                        EmptyView()
                    }
                } else {
                    Text("设置日期").lineLimit(1)
                }
                if draft.taskRecurrence != nil {
                    Image(systemName: "repeat").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SuishouTheme.muted)
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(draft.completed || draft.dueDate == nil || draft.archivedTaskStatus != nil
                ? SuishouTheme.muted : overdue ? SuishouTheme.workspaceOverdue : SuishouTheme.workspaceUpcoming)
            .padding(.horizontal, 5)
            .frame(minHeight: 28)
        }
        .buttonStyle(WorkspaceControlStyle())
        .help(spokenValue)
        .accessibilityLabel("设置日期")
        .accessibilityValue(spokenValue)
        .accessibilityIdentifier("taskDetailDate")
        .popover(isPresented: $editingDeadline) { scheduleEditor }
    }

    private var scheduleEditor: some View {
        TaskDatePicker(schedule: TaskSchedule(draft),
                       recurrenceAnchor: draft.taskRecurrenceAnchor,
                       allowsRecurrence: draft.archivedTaskStatus == nil) { schedule in
            setSchedule(schedule)
            editingDeadline = false
            flush { _ in }
        }
    }

}

private struct DetailSaveShortcut: NSViewRepresentable {
    let save: () -> Void

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.save = save }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }

    final class Surface: NSView {
        var save: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                      event.charactersIgnoringModifiers?.lowercased() == "s",
                      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else { return event }
                self.save?()
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}


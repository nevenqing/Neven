import SwiftUI
#if os(iOS)
import UIKit
import QuickLook
#endif

private struct PhoneEditorChrome<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if solid || contrast == .increased {
            content.background(PhonePalette.surface, in: shape)
                .overlay { shape.strokeBorder(PhonePalette.icon.opacity(0.6), lineWidth: 1).allowsHitTesting(false) }
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(PhonePalette.line, lineWidth: 0.5).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.10), radius: 9, y: 3)
        }
    }
}

extension View {
    func phoneEditorChrome<S: InsettableShape>(_ shape: S) -> some View {
        modifier(PhoneEditorChrome(shape: shape))
    }
}

private extension View {
    func phoneDraftDiscardAlert(isPresented: Binding<Bool>, discard: @escaping () -> Void,
                                resume: @escaping () -> Void) -> some View {
        alert("放弃修改？", isPresented: isPresented) {
            Button("继续编辑", role: .cancel, action: resume)
            Button("放弃修改", role: .destructive, action: discard)
        }
    }
}

private struct PhoneTableActions: View {
    let actions: [MarkdownTableAction]
    let apply: (String) -> Void
    var fromLongPress = false

    var body: some View {
        ForEach(actions) { action in
            action.icon.button(action.title, role: action == .deleteTable ? .destructive : nil) {
                apply((fromLongPress ? "menu." : "table.") + action.rawValue)
            }
        }
    }
}

struct PhoneMarkdownFormatMenu: View {
    @ObservedObject var session: PhoneMarkdownSession
    var includeLists = true
    var includeTable = true
    let prepare: () -> Void

    var body: some View {
        if session.isSource {
            Button { apply("source") } label: {
                Text("排版")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("返回排版")
        } else {
            Menu {
                NevenActionIcon.title.button("标题") { apply("title") }
                NevenActionIcon.heading.button("小标题") { apply("heading") }
                NevenActionIcon.paragraph.button("正文") { apply("body") }
                Divider()
                NevenActionIcon.bold.button("粗体") { apply("bold") }
                NevenActionIcon.italic.button("斜体") { apply("italic") }
                if includeLists {
                    Menu { PhoneListFormatActions(apply: apply) } label: { NevenActionIcon.list.label("列表") }
                }
                if includeTable {
                    if session.tableActions.isEmpty {
                        Button { apply("table") } label: { NevenActionIcon.table.label("插入表格") }
                    } else {
                        Menu {
                            PhoneTableActions(actions: session.tableActions, apply: apply)
                        } label: { NevenActionIcon.table.label("编辑表格") }
                    }
                }
                Divider()
                NevenActionIcon.source.button("Markdown 源码") { apply("source") }
            } label: {
                NevenActionIcon.format.control()
                    .accessibilityLabel("格式")
            }
            .confirmationDialog("编辑表格", isPresented: Binding(
                get: { !session.tableMenu.isEmpty },
                set: { if !$0 { session.tableMenu = [] } }
            )) {
                PhoneTableActions(actions: session.tableMenu, apply: apply, fromLongPress: true)
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func apply(_ format: String) {
        prepare()
        session.apply(format)
    }
}

struct PhoneListFormatActions: View {
    let apply: (String) -> Void

    var body: some View {
        Button { apply("bullets") } label: { NevenActionIcon.list.label("项目符号") }
        NevenActionIcon.numbered.button("编号列表") { apply("ordered") }
        Button { apply("checklist") } label: { NevenActionIcon.checklist.label("勾选清单") }
        Divider()
        NevenActionIcon.indent.button("增加缩进") { apply("indent") }
        NevenActionIcon.outdent.button("减少缩进") { apply("outdent") }
    }
}

/// Keep the four editing actions in the same positions in notes, tasks and bookmarks.
struct PhoneEditorTools: View {
    @ObservedObject var session: PhoneMarkdownSession
    let identifier: String
    let prepare: () -> Void

    var body: some View {
        HStack(spacing: NevenActionIcon.spacing) {
            PhoneMarkdownFormatMenu(session: session, includeTable: false, prepare: prepare)
                .accessibilityIdentifier(identifier + "Format")
            Button { apply("checklist") } label: {
                NevenActionIcon.checklist.control()
            }
            .disabled(session.isSource)
            .accessibilityLabel("插入勾选清单")
            .accessibilityIdentifier(identifier + "List")
            Group {
                if session.tableActions.isEmpty {
                    Button { apply("table") } label: { tableIcon }
                        .accessibilityLabel("插入表格")
                } else {
                    Menu {
                        PhoneTableActions(actions: session.tableActions, apply: apply)
                    } label: { tableIcon }
                    .accessibilityLabel("编辑表格")
                }
            }
            .disabled(session.isSource)
            .accessibilityIdentifier(identifier + "Table")
        }
        .font(.system(size: 18))
    }

    private var tableIcon: some View {
        NevenActionIcon.table.control()
    }

    private func apply(_ format: String) {
        prepare()
        session.apply(format)
    }
}

struct PhoneKeyboardDismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            NevenActionIcon.keyboard.control().foregroundStyle(PhonePalette.icon)
        }
        .accessibilityLabel("隐藏键盘")
    }
}

enum PhoneEditorLayout {
    static let inset: CGFloat = 20
    static let top: CGFloat = 10
    static let title = Font.title2.weight(.bold)
    static let titleGap: CGFloat = 12
}

struct PhoneEditorTimestamp: View {
    let date: Date

    var body: some View {
        let expanded = Text(date, format: .dateTime.year().month().day().hour().minute())
        ViewThatFits(in: .horizontal) {
            expanded.fixedSize()
            Text(date, format: .dateTime.month().day().hour().minute()).fixedSize()
            Text(date, format: .dateTime.month().day()).lineLimit(1)
        }
        .font(.footnote)
        .monospacedDigit()
        .foregroundStyle(RecordTimeColor.metadata)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("最后修改时间")
        .accessibilityValue(expanded)
        .accessibilityIdentifier("phoneEditorTimestamp")
    }
}

/// A single keyboard-safe bar for both WebKit notes and native record details.
struct PhoneEditorBar: View {
    @ObservedObject var session: PhoneMarkdownSession
    @ObservedObject var attachments: PhoneAttachmentDraft
    let directory: URL
    let category: CaptureCategory
    let record: Capture?
    let catalog: CaptureBrowseCatalog?
    var initialTopic: String? = nil
    var canMove = true
    var editingTitle = false
    var editSchedule: (() -> Void)? = nil
    let prepareFormat: () -> Void
    let prepareAttachment: () -> Void
    let resume: () -> Void
    let move: () -> Void
    let dismissKeyboard: () -> Void

    private var topic: String {
        let key = record.flatMap { catalog?.topicID(for: $0) } ?? (record == nil ? initialTopic : nil)
        if let key, let groups = catalog?.sections[category.rawValue],
           let item = groups.lazy.flatMap(\.items).first(where: { $0.id == key }) {
            return item.name
        }
        return "待分类"
    }

    var body: some View {
        HStack(spacing: NevenActionIcon.spacing) {
            if !editingTitle {
                PhoneEditorTools(session: session, identifier: category == .idea ? "phoneMemo" : "phoneRecord",
                                 prepare: prepareFormat)
            } else if let editSchedule {
                Button(action: editSchedule) {
                    ViewThatFits(in: .horizontal) {
                        NevenActionIcon.calendar.label("日期与重复")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 8)
                        NevenActionIcon.calendar.image()
                    }
                    .frame(minWidth: 44, idealWidth: 136, maxWidth: 136, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("设置日期和重复")
                .accessibilityIdentifier("phoneTitleSchedule")
            }
            PhoneAttachmentButton(draft: attachments, directory: directory, iconOnly: true, allowsCamera: true,
                                  prepare: prepareAttachment, resumeEditing: resume)
            Spacer(minLength: 2)
            let name = topic
            Button(action: move) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        NevenActionIcon.folder.image()
                        Text(name).font(.subheadline.weight(.medium)).lineLimit(1)
                            .truncationMode(.tail).frame(minWidth: 44, alignment: .leading)
                    }
                    .padding(.horizontal, 6)
                    NevenActionIcon.folder.image().frame(width: 44)
                }
                .font(.system(size: 17))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(!canMove || attachments.isImporting)
            .foregroundStyle(PhonePalette.secondaryText)
            .accessibilityLabel(category == .idea ? "移至主题" : "移至分类")
            .accessibilityValue(name)
            .accessibilityIdentifier("phoneEditorTopic")
            if session.focused || editingTitle {
                PhoneKeyboardDismissButton(action: dismissKeyboard)
            }
        }
        .tint(PhonePalette.ink)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .phoneEditorChrome(Capsule())
        .frame(maxWidth: 550)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}

struct PhoneRecordView: View {
    @Environment(\.dayPanel) private var dayPanel
    private enum Field { case title, description }
    private struct Draft {
        let original: Capture
        let initialTitle: String
        var title: String
        var description: String
        var editsDescription = false

        init(record: Capture, heading: String) {
            original = record
            initialTitle = heading
            title = heading
            description = record.phoneBody
        }

        var titleChanged: Bool { title != initialTitle }
        var descriptionChanged: Bool { description != original.phoneBody }
    }

    let id: UUID
    let now: Date
    @ObservedObject var store: CaptureStore
    @ObservedObject var folderSync: CaptureFolderSync
    let completionMotion: TaskCompletionMotion
    let askAbout: (UUID, Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceCompletionMotion
    var onSaved: (Capture, Bool) -> Void = { _, _ in }
    var onJournalLink: (String) -> Void = { _ in }

    @State private var draft: Draft?
    @StateObject private var attachments = PhoneAttachmentDraft()
    @StateObject private var markdown = PhoneMarkdownSession()
    @State private var editorID = UUID()
    @State private var editConflict = false
    @State private var clockID: UUID?
    @State private var failure: String?
    @State private var showingOptions = false
    @State private var managingAttachments = false
    @State private var moveTarget: Capture?
    @State private var showingSchedule = false
    @State private var confirmingDeletion = false
    @State private var confirmingDiscard = false
    @State private var feedback: PhoneSaveFeedback?
    @State private var undoAttachmentUntil: Date?
    @State private var pageTitle: String?
    #if BRACKET_PUBLIC_CN
    @AppStorage(PublicEdition.linkPreviewsKey) private var automaticPreview = false
    @State private var previewRequest: URL?
    #endif
    @State private var previousFocus: Field?
    @State private var isSaving = false
    @FocusState private var titleFocused: Bool
    @State private var titleHeight: CGFloat = 44
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar

    private var record: Capture? { store.records.first { $0.id == id } }
    private var editing: Bool { draft != nil }
    private var activeField: Field? {
        if titleFocused { return .title }
        return markdown.focused ? .description : nil
    }
    private var hasDraftChanges: Bool {
        draft?.titleChanged == true || draft?.descriptionChanged == true || attachments.hasChanges
    }

    var body: some View {
        Group {
            if let record = record ?? draft?.original {
                content(record)
                    .allowsHitTesting(!isSaving)
                    .navigationTitle(record.category.label)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(.automatic, for: .navigationBar)
                    .navigationBarBackButtonHidden(editing)
                    .toolbar { controls(record) }
                    .onReceive(PhoneTodayActivity.shared.$trackedID.removeDuplicates()) { clockID = $0 }
                    .background { if !isSaving && activeCompletion == nil { editorNotice(record)?.delivery } }
                    .safeAreaInset(edge: .bottom, spacing: 0) { footer(record).disabled(isSaving) }
                    .onChange(of: record.phonePreviewURL) { _, _ in pageTitle = nil }
                    .simultaneousGesture(draftBackSwipe, including: editing && !managingAttachments ? .all : .none)
            } else {
                ContentUnavailableView { NevenActionIcon.tray.label("这条记录已移除", size: 42) }
            }
        }
        .background(PhonePalette.surface.ignoresSafeArea())
        .interactiveDismissDisabled(editing)
        .task(id: feedback?.id) {
            guard feedback != nil else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            feedback = nil
        }
        .task(id: undoAttachmentUntil) {
            guard undoAttachmentUntil != nil else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            undoAttachmentUntil = nil
        }
        .sheet(isPresented: $showingSchedule, onDismiss: resumeEditing) {
            if let record {
                PhoneScheduleSheet(initial: TaskSchedule(record)) { next, previous in
                    guard store.applySchedule(next, for: id, replacing: previous) else {
                        store.clearError()
                        return false
                    }
                    if let updated = self.record, next != previous {
                        showSaved(updated, dateChanged: true)
                    }
                    return true
                }
            }
        }
        .sheet(item: $moveTarget) { target in
            PhoneMoveSheet(record: target, catalog: folderSync.browseCatalog) { topic in
                guard store.moveToTopic(target.id, category: target.category, topicID: topic,
                                        catalog: folderSync.browseCatalog) else {
                    store.clearError()
                    return false
                }
                if let moved = self.record { showSaved(moved, dateChanged: false) }
                PhoneFeedback.confirm()
                return true
            }
        }
        .sheet(isPresented: $showingOptions) {
            if let record {
                PhoneRecordOptions(record: record, store: store) { updated in
                    showSaved(updated, dateChanged: updated.dueDate != record.dueDate)
                }
            }
        }
        .phoneDraftDiscardAlert(isPresented: $confirmingDiscard, discard: discardDraft, resume: resumeEditing)
        .alert("无法自动合并修改", isPresented: $editConflict) {
            Button("保留两份") { keepDraftCopy() }
            Button("继续编辑", role: .cancel, action: resumeEditing)
        } message: {
            Text("原记录已在另一端修改或移除。保留两份会把本机内容和附件另存到「笔记 · 待分类」，原记录保持不变。")
        }
        .alert("移入最近删除？", isPresented: $confirmingDeletion) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { if store.delete(id) { PhoneFeedback.confirm(); dismiss() } }
        }
    }

    private func heading(_ record: Capture) -> String {
        guard let url = record.phonePreviewURL, let pageTitle, !pageTitle.isEmpty,
              record.phoneTitle == url.absoluteString || record.phoneTitle == url.host else { return record.phoneTitle }
        return pageTitle
    }

    private var draftBackSwipe: some Gesture {
        DragGesture(minimumDistance: 24).onEnded { drag in
            guard editing && !managingAttachments, drag.startLocation.x <= 16,
                  drag.translation.width >= 55,
                  drag.translation.width > abs(drag.translation.height) * 1.5 else { return }
            returnToList()
        }
    }

    private func returnToList() {
        saveChanges(returningToList: true)
    }

    private func saveChanges(returningToList: Bool = false, then afterSave: (() -> Void)? = nil) {
        guard !isSaving else { return }
        let focus = activeField
        isSaving = true
        dismissKeyboard()
        // Commit marked text before asking WebKit for the final Markdown.
        Task { @MainActor in
            await Task.yield()
            let finish: (Bool) -> Void = { ready in
                isSaving = false
                guard ready else {
                    failure = "正文尚未保存，请重试。草稿仍在此页。"
                    restoreFocus(focus)
                    return
                }
                if saveDraft() {
                    if returningToList { dismiss() }
                    afterSave?()
                } else if editConflict {
                    previousFocus = focus
                } else if !titleFocused {
                    restoreFocus(focus)
                }
            }
            if draft?.editsDescription == true || focus == .description {
                markdown.flush(finish)
            } else {
                finish(true)
            }
        }
    }

    @ToolbarContentBuilder
    private func controls(_ record: Capture) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if record.kind == .task {
                taskStatus(record)
            } else {
                PhoneEditorTimestamp(date: record.updatedAt)
            }
        }
        if editing {
            ToolbarItem(placement: .topBarLeading) {
                if !managingAttachments {
                    Button(action: returnToList) {
                        NevenActionIcon.back.label("返回列表", size: 22)
                            .labelStyle(.iconOnly)
                    }
                    .tint(PhonePalette.ink)
                    .accessibilityIdentifier("phoneSaveAndReturn")
                } else {
                    Button("取消", action: requestCancel)
                }
            }
        }
        if let dayPanel { ToolbarItem(placement: .topBarLeading) { DayCapsuleButton(link: dayPanel) } }
        if !managingAttachments && record.archivedTaskStatus == nil {
            ToolbarItem(placement: .topBarTrailing) {
                PhoneInsightButton(talk: { askAboutRecord(true) }) { askAboutRecord(false) }
                    .disabled(isSaving || attachments.isImporting)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            if managingAttachments {
                Button("保存") { saveChanges() }
                    .fontWeight(.semibold)
                    .disabled(attachments.isImporting || draft?.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true)
                    .accessibilityIdentifier("phoneSaveInlineEdit")
            } else {
                Menu {
                    editorNotice(record)?.menu
                    if record.kind == .task && !record.completed && record.archivedTaskStatus == nil {
                        let active = clockID == record.id
                        if active || (record.deadlinePrecision == .time && PhoneTodayActivity.canCountDown(record.dueDate)) {
                            NevenActionIcon.timer.button(active ? "停止倒计时" : "灵动岛倒计时") {
                                PhoneTodayActivity.shared.toggleCountdown(record)
                            }
                            .accessibilityIdentifier("phoneTaskCountdown")
                        }
                    }
                    if record.attachment != nil && !editing {
                        Button {
                            startEditing(record)
                            managingAttachments = true
                        } label: { NevenActionIcon.attachment.label("管理附件") }
                    }
                    if record.category == .task, let source = record.originalTaskInput {
                        Button { UIPasteboard.general.string = source } label: { NevenActionIcon.copy.label("复制原始输入") }
                    }
                    Button {
                        saveChanges { showingOptions = true }
                    } label: { NevenActionIcon.adjust.label(record.category == .task && record.origin == .phoneVoice ? "任务设置" : "更改类型与链接") }
                    .accessibilityIdentifier("phoneRecordOptions")
                    if hasDraftChanges {
                        Button("放弃修改", role: .destructive, action: requestCancel)
                    } else {
                        Button(role: .destructive) { confirmingDeletion = true } label: {
                            NevenActionIcon.trash.label("移入最近删除")
                        }
                    }
                } label: {
                    NevenActionIcon.more.label("更多操作", size: 22)
                }
                .tint(PhonePalette.ink)
                .disabled(isSaving || attachments.isImporting)
                .accessibilityIdentifier("phoneDetailMore")
            }
        }
    }

    private func askAboutRecord(_ voice: Bool) {
        if editing {
            saveChanges { askAbout(id, voice) }
        } else {
            askAbout(id, voice)
        }
    }

    private func article(_ link: URL, _ record: Capture, _ geometry: GeometryProxy) -> some View {
        PhoneWebArticle(url: link, savedTitle: heading(record),
                        height: max(180, geometry.size.height * 0.55), showsHeading: false,
                        compact: activeField != nil) {
            pageTitle = $0
        }
        .id(link)
    }

    private func content(_ record: Capture) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: PhoneEditorLayout.titleGap) {
                    titleView(record)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeight = $0 }
                    // Reserve the text's intrinsic height for attachments. The
                    // editable surface extends under the remaining whitespace.
                    Color.clear.frame(height: max(44, markdown.height)).allowsHitTesting(false)
                    if let attachment = editing ? attachments.attachment : record.attachment {
                        PhoneEditorAttachments(attachment: attachment, directory: store.localDirectory, sync: folderSync,
                                               editing: editing, busy: attachments.isImporting, compact: activeField != nil) {
                            removeAttachment(at: $0, from: record)
                        }
                    }
                    if let link = record.phonePreviewURL {
                        #if BRACKET_PUBLIC_CN
                        if isPreviewURL(link) {
                            if automaticPreview || previewRequest == link {
                                article(link, record, geometry)
                            } else {
                                HStack(spacing: 14) {
                                    Link(destination: link) {
                                        Text(link.host ?? link.absoluteString).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer(minLength: 0)
                                    Button("预览网页") { previewRequest = link }
                                        .accessibilityIdentifier("publicPreviewOnce")
                                }
                                .font(.subheadline).frame(minHeight: 44)
                                .foregroundStyle(PhonePalette.accent)
                            }
                        }
                        #else
                        article(link, record, geometry)
                        #endif
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: max(0, geometry.size.height - 32), alignment: .topLeading)
                .background {
                    descriptionView(record).padding(.top, titleHeight + PhoneEditorLayout.titleGap)
                }
                .padding(.horizontal, PhoneEditorLayout.inset)
                .padding(.top, PhoneEditorLayout.top)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func titleView(_ record: Capture) -> some View {
        // Keep one native text view mounted so the very first tap sets the
        // insertion point and UIKit can hand off the keyboard directly.
        let title = Binding<String>(get: { draft?.title ?? heading(record) }, set: { value in
            startEditing(record)
            draft?.title = value
            failure = nil
        })
        let completed = record.kind == .task && record.completed && !titleFocused
        let archived = record.archivedTaskStatus != nil && !titleFocused
        return TextField("标题", text: title, axis: .vertical)
            .font(PhoneEditorLayout.title)
            .textFieldStyle(.plain)
            .foregroundStyle(completed ? Color.clear : archived ? RecordTimeColor.metadata : PhonePalette.ink)
            .submitLabel(.done)
            .focused($titleFocused)
            .onChange(of: titleFocused) { _, focused in
                if focused {
                    // A still-loading body must not reclaim the caret later.
                    markdown.cancelPendingFocus()
                    startEditing(record)
                }
            }
            .onSubmit { saveChanges() }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlay(alignment: .leading) {
                if completed {
                    Text(title.wrappedValue)
                        .font(PhoneEditorLayout.title).strikethrough()
                        .foregroundStyle(RecordTimeColor.metadata)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .animation(reduceCompletionMotion ? nil : .easeOut(duration: 0.16), value: record.completed)
            .multilineTextAlignment(.leading)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(titleFocused ? "标题" : title.wrappedValue)
            .accessibilityHint("点按修改标题")
            .accessibilityIdentifier(titleFocused ? "phoneTitleInput" : "phoneEditTitle")
    }

    private func descriptionView(_ record: Capture) -> some View {
        let fieldName = record.kind == .task ? "描述" : "备注"
        let displayed = draft?.original ?? record
        // A saved link already has its own row. Keep the same empty editor
        // through first focus and leave the stored body alone until an edit.
        let body = displayed.phoneBody
        let preview = body == displayed.link?.absoluteString ? "" : body
        let generation = editorID
        let currentText = {
            if let draft, draft.descriptionChanged { return draft.description }
            return preview
        }
        let text = Binding<String>(
            get: currentText,
            set: { value in
                guard generation == editorID, currentText() != value else { return }
                beginDescription(record)
                draft?.description = value
                failure = nil
            }
        )
        return PhoneMarkdownEditor(text: text, session: markdown, isMemo: false, autoFocus: false,
                                   placeholder: "添加" + fieldName + "…", onBeginEditing: {
            guard generation == editorID else { return }
            beginDescription(record)
        }, onJournalLink: { day in
            guard generation == editorID, DiaryBrowser.date(day) != nil else { return }
            saveChanges { onJournalLink(day) }
        })
        .id(generation)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel(fieldName)
        .accessibilityHint("在当前页面编辑" + fieldName)
        .accessibilityIdentifier(draft?.editsDescription == true ? "phoneDescriptionInput" : "phoneEditDescription")
    }

    private func beginDescription(_ record: Capture) {
        guard draft?.editsDescription != true else { return }
        startEditing(record)
        draft?.editsDescription = true
    }

    private func openSchedule() {
        suspendEditing()
        showingSchedule = true
    }

    private func canSchedule(_ record: Capture) -> Bool {
        record.kind == .task && record.archivedTaskStatus == nil && !record.completed
    }

    private func taskStatus(_ record: Capture) -> some View {
        HStack(spacing: canSchedule(record) ? 16 : 2) {
            if let status = record.archivedTaskStatus {
                NevenActionIcon.archive.label(status.label)
                    .padding(.leading, 13)
            } else {
                Button { completionMotion.toggle(id, store: store, reduceMotion: reduceCompletionMotion) } label: {
                    PhoneTaskMark(completed: record.completed)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(record.completed ? "标为未完成" : "标为完成")
            }
            if canSchedule(record) {
                Button(action: openSchedule) {
                    scheduleLabel(record)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("设置日期")
                .accessibilityValue(scheduleDescription(record))
                .accessibilityIdentifier("phoneEditTaskDate")
            } else if record.dueDate != nil {
                scheduleLabel(record)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(scheduleDescription(record))
            }
        }
        .font(.subheadline)
        .foregroundStyle(RecordTimeColor.metadata)
    }

    private func scheduleDescription(_ record: Capture) -> String {
        guard let date = record.dueDate else { return "未设置" }
        let time = record.deadlineSuffix
        let recurrence = record.taskRecurrence.map { "，" + $0.label } ?? ""
        return Capture.exactDeadlineLabel(for: date) + time + recurrence
    }

    private func scheduleLabel(_ record: Capture) -> some View {
        // A navigation title has only one line. Keep time and recurrence
        // readable before spending space on the weekday or calendar icon.
        ViewThatFits(in: .horizontal) {
            if let day = record.dueDate {
                let sameYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
                let long: Date.FormatStyle = sameYear
                    ? .dateTime.month().day().weekday(.abbreviated)
                    : .dateTime.year().month().day().weekday(.abbreviated)
                let short: Date.FormatStyle = sameYear
                    ? .dateTime.month().day() : .dateTime.year(.twoDigits).month(.twoDigits).day()
                let zh = Locale(identifier: "zh_Hans_CN")
                let time = record.deadlineSuffix
                let brief = day.formatted(short.locale(zh)) + time
                deadlineText(day.formatted(long.locale(zh)) + time, rule: record.taskRecurrence)
                deadlineText(brief, rule: record.taskRecurrence, showCalendar: false)
                HStack(spacing: 5) {
                    Text(brief).monospacedDigit()
                    if record.taskRecurrence != nil {
                        NevenActionIcon.recurrence.image(16).foregroundStyle(RecordTimeColor.metadata)
                    }
                }
                .minimumScaleFactor(0.8)
            } else {
                NevenActionIcon.calendar.image()
            }
        }
        .foregroundStyle(record.deadlineColor(now: now, calendar: calendar))
        .lineLimit(1)
        .multilineTextAlignment(.leading)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }

    private func deadlineText(_ title: String, rule: TaskRecurrence?, showCalendar: Bool = true) -> some View {
        HStack(spacing: 5) {
            if showCalendar { NevenActionIcon.calendar.image(20) }
            Text(title).monospacedDigit()
            if let rule {
                HStack(spacing: 3) {
                    NevenActionIcon.recurrence.image(16)
                    Text(rule.label)
                }
                .font(.footnote)
                .foregroundStyle(RecordTimeColor.metadata)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var activeCompletion: TaskCompletionUndo? {
        guard let notice = store.undoCompletion, notice.taskID == id, notice.offeredAt == store.latestUndoDate else { return nil }
        return notice
    }

    private func editorNotice(_ record: Capture) -> PhoneIslandNotice? {
        if let undo = store.attachmentRemovalUndo, undo.recordID == id, undo.removedAt == undoAttachmentUntil,
           record.attachment == undo.remainingAttachment, !editing {
            return .undo("attachment-\(undo.removedAt.timeIntervalSince1970)", "已移除附件", symbol: "paperclip") {
                guard store.attachmentRemovalUndo?.removedAt == undo.removedAt else { return }
                if store.undoAttachmentRemoval(in: id) {
                    undoAttachmentUntil = nil
                    PhoneFeedback.confirm()
                }
            }
        } else if let notice = activeCompletion {
            return .undo("done-\(notice.offeredAt.timeIntervalSince1970)", "任务已完成") {
                guard store.undoCompletion == notice else { return }
                completionMotion.undo(notice, store: store, reduceMotion: reduceCompletionMotion)
            }
        } else if let feedback {
            return .saved(feedback)
        }
        return nil
    }

    private func footer(_ record: Capture) -> some View {
        VStack(spacing: 0) {
            if let notice = activeCompletion {
                TaskCompletionToast(title: record.taskDisplayTitle) {
                    completionMotion.undo(notice, store: store, reduceMotion: reduceCompletionMotion)
                }
                .tint(PhonePalette.accent)
                .padding(.horizontal, 14).padding(.bottom, 6)
            }
            if let failure = failure ?? attachments.failure {
                Text(failure).font(.footnote).foregroundStyle(PhonePalette.overdue)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 8)
                    .accessibilityIdentifier("phoneDraftSaveFailure")
            }
            PhoneEditorBar(session: markdown, attachments: attachments, directory: store.localDirectory,
                           category: record.category, record: record, catalog: folderSync.browseCatalog,
                           editingTitle: titleFocused, editSchedule: canSchedule(record) ? openSchedule : nil,
                           prepareFormat: {
                beginDescription(record)
            }, prepareAttachment: {
                startEditing(record)
                suspendEditing()
            }, resume: resumeEditing, move: {
                saveChanges {
                    if let latest = self.record, latest.category == record.category { moveTarget = latest }
                }
            }, dismissKeyboard: dismissKeyboard)
        }
    }

    private func startEditing(_ record: Capture) {
        guard draft == nil else { return }
        failure = nil
        feedback = nil
        attachments.startEditing(record.attachment)
        draft = Draft(record: record, heading: heading(record))
    }

    private func removeAttachment(at index: Int, from record: Capture) {
        startEditing(record)
        attachments.remove(at: index)
    }

    private func suspendEditing() {
        previousFocus = activeField
        dismissKeyboard()
    }

    private func resumeEditing() {
        restoreFocus(previousFocus)
        previousFocus = nil
    }

    private func dismissKeyboard() {
        if titleFocused {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            titleFocused = false
        }
        markdown.dismissKeyboard()
    }

    private func restoreFocus(_ focus: Field?) {
        guard editing else { return }
        switch focus {
        case .title: titleFocused = true
        case .description: markdown.focus()
        case nil: break
        }
    }

    private func requestCancel() {
        guard !isSaving else { return }
        if hasDraftChanges || attachments.isImporting {
            suspendEditing()
            confirmingDiscard = true
        } else {
            discardDraft()
        }
    }

    private func discardDraft() {
        // Ignore previously queued WebKit events once the user discards this draft.
        editorID = UUID()
        endEditing()
    }

    private func endEditing() {
        dismissKeyboard()
        previousFocus = nil
        managingAttachments = false
        attachments.discard()
        draft = nil
        failure = nil
    }

    private func keepDraftCopy() {
        guard let draft else { return }
        var local = draft.original
        local.text = draft.title
        if local.kind == .task {
            local.taskMarkdown = draft.description
        } else {
            local.noteTitle = draft.title
            local.noteMarkdown = draft.description
        }
        local.attachment = attachments.attachment
        let copy = CaptureEdits.copy(of: local)
        guard store.importRecords([copy]) == 1 else {
            failure = "副本未能保存，草稿仍在此页，请重试。"
            return
        }
        attachments.finish(keeping: copy.attachment)
        endEditing()
        onSaved(copy, false)
        dismiss()
    }

    private func saveDraft() -> Bool {
        guard let draft else { return true }
        guard !attachments.isImporting else {
            failure = "附件正在导入。完成后再返回，草稿会保留。"
            return false
        }
        guard hasDraftChanges else { endEditing(); return true }
        guard var updated = record else {
            editConflict = true
            return false
        }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            failure = "标题不能为空，草稿已保留。"
            titleFocused = true
            return false
        }
        guard updated.category == draft.original.category,
              !draft.titleChanged || updated.phoneTitle == draft.original.phoneTitle || updated.phoneTitle == title,
              let body = CaptureEdits.text(base: draft.original.phoneBody, local: draft.description,
                                           remote: updated.phoneBody) else {
            editConflict = true
            return false
        }

        let priorDeadline = updated.workspaceDeadline
        if updated.kind == .task {
            if draft.titleChanged { updated.text = title }
            if draft.descriptionChanged { updated.taskMarkdown = body.isEmpty ? nil : body }
        } else {
            if draft.titleChanged {
                if updated.noteMarkdown == nil { updated.noteMarkdown = updated.noteBody }
                updated.text = title
                updated.noteTitle = title
            }
            if draft.descriptionChanged { updated.noteMarkdown = body }
        }
        if attachments.hasChanges {
            if updated.kind == .inbox && updated.category != .memo {
                updated.kind = updated.category == .idea ? .thought : .article
            }
            if updated.kind != .task {
                if updated.noteMarkdown == nil { updated.noteMarkdown = updated.noteBody }
                if updated.noteTitle == nil { updated.noteTitle = updated.phoneTitle }
            }
            do {
                updated.attachment = try CaptureEdits.files(base: draft.original.attachment,
                                                            local: attachments.attachment, remote: updated.attachment)
            } catch {
                editConflict = true
                return false
            }
        }
        let canUndoRemoval = attachments.removedItem && !attachments.includesImports
        let keepsDate = updated.kind == .task && draft.titleChanged
        if keepsDate, let priorDeadline { updated.dueDate = priorDeadline.date; updated.manualPrecision = priorDeadline.precision }
        guard store.update(updated, preserveDueDate: keepsDate ? true : nil,
                           recordAttachmentRemoval: canUndoRemoval, preserveLink: true),
              let saved = record else {
            failure = (store.errorMessage ?? "修改暂未保存，请重试。") + "草稿仍在此页。"
            store.clearError()
            return false
        }
        attachments.finish(keeping: saved.attachment)
        if canUndoRemoval { undoAttachmentUntil = store.attachmentRemovalUndo?.removedAt }
        endEditing()
        showSaved(saved, dateChanged: false)
        return true
    }

    private func showSaved(_ record: Capture, dateChanged: Bool) {
        feedback = PhoneSaveFeedback(recordID: record.id,
                                     message: dateChanged ? PhoneSaveFeedback.dateMessage(record) : "修改已保存")
        onSaved(record, dateChanged)
    }
}

private struct PhoneRecordOptions: View {
    @State private var record: Capture
    @ObservedObject var store: CaptureStore
    let saved: (Capture) -> Void
    @State private var category: CaptureCategory
    @State private var linkText: String
    @State private var priority: Int
    @State private var tags: String
    // nil follows the title. A schedule with a nil date explicitly suppresses inference.
    @State private var conversionSchedule: TaskSchedule?
    @State private var showingConversionDate = false
    @State private var failure: String?
    @State private var confirmingDiscard = false
    @Environment(\.dismiss) private var dismiss

    init(record: Capture, store: CaptureStore, saved: @escaping (Capture) -> Void) {
        _record = State(initialValue: record)
        self.store = store
        self.saved = saved
        _category = State(initialValue: record.category)
        _linkText = State(initialValue: record.link?.absoluteString ?? "")
        _priority = State(initialValue: record.taskPriority ?? 0)
        _tags = State(initialValue: record.taskTags?.joined(separator: " ") ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("类型", selection: $category) {
                    ForEach(CaptureCategory.filingDestinations) { item in item.moduleGlyph.label(item.label).tag(item) }
                }
                .accessibilityIdentifier("phoneRecordType")
                if category == .task && record.category != .task {
                    dateButton
                }
                if category == .task && record.origin == .phoneVoice {
                    Picker("优先级", selection: $priority) {
                        ForEach(0...3, id: \.self) { level in
                            Text(["无", "低", "中", "高"][level]).tag(level)
                        }
                    }
                    TextField("标签，用空格分隔", text: $tags)
                }
                if category == .collection || record.link != nil {
                    TextField("网页链接", text: $linkText)
                        .keyboardType(.URL).autocorrectionDisabled()
                }
                if let failure { Text(failure).foregroundStyle(PhonePalette.overdue) }
            }
            .navigationTitle(category == .task && record.origin == .phoneVoice ? "任务设置" : "更改类型与链接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasChanges { confirmingDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(!hasChanges)
                        .accessibilityIdentifier("phoneRecordOptionsSave")
                }
            }
        }
        .sheet(isPresented: $showingConversionDate) {
            PhoneScheduleSheet(initial: displayedSchedule, useAutomatic: { conversionSchedule = nil }) { next, _ in
                conversionSchedule = next
                return true
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .phoneDraftDiscardAlert(isPresented: $confirmingDiscard, discard: { dismiss() }, resume: {})
    }

    private func scheduleOverride(for task: Capture) -> TaskSchedule? {
        if let conversionSchedule { return conversionSchedule }
        return task.hasGeneratedAttachmentTitle ? TaskSchedule(date: nil) : nil
    }

    private var displayedSchedule: TaskSchedule {
        var task = record
        task.changeCategory(to: .task)
        if let schedule = scheduleOverride(for: task) { return schedule }
        let match = CaptureClassifier.detectedDeadline(in: task.text, capturedAt: task.createdAt)
        return TaskSchedule(date: match?.date, precision: match?.precision ?? .allDay)
    }

    private var dateButton: some View {
        let schedule = displayedSchedule
        var title = AttributedString(schedule.label ?? "无日期")
        if let rule = schedule.recurrence {
            var repeatLabel = AttributedString(" · " + rule.label)
            repeatLabel.foregroundColor = RecordTimeColor.metadata
            title += repeatLabel
        }
        return Button { showingConversionDate = true } label: {
            HStack {
                Text("任务日期").foregroundStyle(PhonePalette.ink)
                Spacer()
                Text(title).multilineTextAlignment(.trailing)
                NevenActionIcon.calendar.image(18)
            }
            .foregroundStyle(RecordTimeColor.deadline(schedule.date))
            .contentShape(Rectangle())
        }
        .accessibilityLabel("任务日期")
        .accessibilityValue(Text(title))
        .accessibilityIdentifier("phoneConversionDate")
    }

    private var hasChanges: Bool {
        category != record.category || linkText != (record.link?.absoluteString ?? "") ||
            (category == .task && record.origin == .phoneVoice &&
                (priority != (record.taskPriority ?? 0) || VoiceTaskItem.tags(from: tags) != (record.taskTags ?? [])))
    }

    private func save() {
        guard var updated = store.records.first(where: { $0.id == record.id }) else {
            failure = "这条记录已移除。"
            return
        }
        let linkChanged = linkText != (record.link?.absoluteString ?? "")
        guard updated.category == record.category, !linkChanged || updated.link == record.link else {
            failure = "另一端已修改类型或链接，请返回后重新打开设置。"
            return
        }
        if linkChanged {
            let input = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
            let link = URL(string: input)
            guard input.isEmpty || (link?.host != nil && ["http", "https"].contains(link?.scheme?.lowercased() ?? "")) else {
                failure = "请输入以 http 或 https 开头的完整网址。"
                return
            }
            updated.link = input.isEmpty ? nil : link
        }
        if category == .task && record.origin == .phoneVoice {
            let values = VoiceTaskItem.tags(from: tags)
            let priorityChanged = priority != (record.taskPriority ?? 0)
            let tagsChanged = values != (record.taskTags ?? [])
            guard !priorityChanged || updated.taskPriority == record.taskPriority,
                  !tagsChanged || updated.taskTags == record.taskTags else {
                failure = "另一端已修改优先级或标签，请重新打开任务设置。"
                return
            }
            if priorityChanged { updated.taskPriority = priority == 0 ? nil : priority }
            if tagsChanged { updated.taskTags = values.isEmpty ? nil : values }
        }
        var preserveDueDate: Bool?
        if category != updated.category {
            updated.changeCategory(to: category)
            if category == .task, let schedule = scheduleOverride(for: updated) {
                updated.applyWorkspaceSchedule(schedule.date, recurrence: schedule.recurrence, precision: schedule.precision)
                updated.reminderMinutes = schedule.reminderMinutes
                preserveDueDate = true
            }
        }
        guard store.update(updated, preserveDueDate: preserveDueDate, preserveLink: true),
              let latest = store.records.first(where: { $0.id == record.id }) else {
            failure = store.errorMessage ?? "修改暂未保存，请重试。"
            store.clearError()
            return
        }
        dismiss()
        saved(latest)
    }
}

import AppKit
import Carbon
import SwiftUI

@MainActor
final class QuickCaptureController: ObservableObject {
    @Published var draft = "" {
        didSet {
            guard !loadingDraft else { return }
            if oldValue.isEmpty, attachment == nil { referenceDate = Date() }
            if let suppressedDeadline, deadlineText != suppressedDeadline { self.suppressedDeadline = nil }
            persistDraft()
        }
    }
    @Published var categoryOverride: CaptureCategory = .idea {
        didSet {
            guard !loadingDraft, oldValue != categoryOverride else { return }
            destinationID = nil
            persistDraft()
        }
    }
    @Published var destinationID: String? { didSet { persistDraft() } }
    @Published var expanded = false
    var destinations: [InboxClassificationItem] {
        return classifications?.topics(in: categoryOverride.unified) ?? []
    }
    var previewLink: URL? {
        guard categoryOverride == .collection || (isInline && categoryOverride == .idea) else { return nil }
        return CaptureClassifier.foundLink(in: draft)
    }

    var editorHeight: CGFloat {
        if expanded { return 312 }
        return 96 + CGFloat(min(5, max(0, draft.prefix(1200).filter(\.isNewline).count - 3))) * 22
    }

    func resizePanel() {
        guard let panel else { return }
        let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
        let targetHeight: CGFloat = 152 + editorHeight + (previewLink == nil ? 0 : 63) + (attachment == nil ? 0 : 68)
        let height = min(screen.height, targetHeight)
        guard height != panel.frame.height else { return }
        var frame = panel.frame
        frame.origin.y = max(screen.minY, frame.maxY - height)
        frame.size.height = height
        panel.setFrame(frame, display: true, animate: panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    @Published private(set) var error: String?
    private(set) var filingWarning: String?
    @Published private(set) var savedCategory: CaptureCategory?
    @Published private(set) var shortcutAvailable = false
    @Published private(set) var shortcutLabel = NativeShortcut.quickDefault.label
    @Published private(set) var attachment: CaptureAttachment?
    @Published private(set) var selectingAttachments = false
    @Published private var suppressedDeadline: String?
    @Published private(set) var calendarDate: Date?
    @Published private(set) var datePrecision: CaptureDeadlinePrecision?
    @Published private(set) var taskRecurrence: TaskRecurrence?
    @Published private(set) var reminderMinutes: Int?
    @Published private(set) var calendarDateIsManual = false
    @Published var showingDatePicker = false

    private struct Draft: Codable {
        let id: UUID
        let text: String
        let category: CaptureCategory?
        var attachment: CaptureAttachment?
        let calendarDate: Date?
        let datePrecision: CaptureDeadlinePrecision?
        let taskRecurrence: TaskRecurrence?
        let reminderMinutes: Int?
        let calendarDateIsManual: Bool?
        let suppressedDeadline: String?
        let referenceDate: Date
        var attachmentFolders: Set<UUID>
        var destination: String? = nil
        var selectionLink: URL? = nil
    }

    private struct DraftArchive: Codable {
        var active = "auto"
        var drafts: [String: Draft] = [:]
        // Absent only in archives from before list and panel drafts were separated.
        var usesInlineDrafts: Bool? = true
    }

    private let store: CaptureStore
    private let classifications: InboxClassificationStore?
    private let draftURL: URL
    private let isInline: Bool
    private(set) lazy var inlineController = QuickCaptureController(store: store, classifications: classifications, inline: true)
    private var defaultDay: Date?
    private var defaultUndated = false
    private var defaultTopic: String?
    private var importingDraft: (key: String, draft: Draft)?
    private var archive = DraftArchive()
    private var draftID = UUID()
    private static let selectionPrefix = "selection:"
    private var selectionLink: URL?
    var selectionDraftID: UUID? { archive.active.hasPrefix(Self.selectionPrefix) ? draftID : nil }
    private var referenceDate = Date()
    private var attachmentFolders: Set<UUID> = []
    private var loadingDraft = true
    private var draftReadable = true
    private var panel: NSPanel?
    private var shortcut: GlobalShortcut?
    private var shortcutBinding = NativeShortcut.quickDefault
    private var previousApp: NSRunningApplication?
    private var dismissTask: Task<Void, Never>?
    private var confirmation: NSPanel?
    private weak var previousWindow: NSWindow?
    private weak var previousResponder: NSResponder?
    private var outsideMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var deactivationObserver: NSObjectProtocol?
    var beforeShowing: (() -> Void)?

    init(store: CaptureStore, menuBar: Bool = false, classifications: InboxClassificationStore? = nil, inline: Bool = false) {
        self.store = store
        self.classifications = classifications
        isInline = inline
        draftURL = store.localDirectory.appendingPathComponent(inline ? "inline-drafts.json" :
            (menuBar ? "menu-task-draft.json" : "quick-drafts.json"))
        var removedCommittedDrafts = false
        do {
            archive = try JSONDecoder().decode(DraftArchive.self, from: Data(contentsOf: draftURL))
            // A process may have exited between saving a record and clearing its local draft.
            archive.drafts = archive.drafts.filter { key, draft in
                guard store.hasProcessed(draft.id) else { return true }
                removedCommittedDrafts = true
                // Finish a pending topic assignment after an interruption between the two local writes.
                if let topic = draft.destination ?? Self.topic(in: key), !topic.isEmpty, let saved = store.records.first(where: { $0.id == draft.id }),
                   let classifications, classifications.topicID(for: saved) == nil,
                   classifications.topics(in: saved.category).contains(where: { $0.id == topic }) {
                    _ = classifications.move(saved, to: topic)
                }
                // A committed id must never become an editable draft again.
                return false
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // First use has no draft.
        } catch {
            draftReadable = false
            self.error = "未能读取上次的草稿。"
        }
        if !inline, !menuBar, archive.usesInlineDrafts != true {
            archive.usesInlineDrafts = true
            if archive.drafts.keys.contains(where: { $0 != "auto" }) { migrateListDrafts() }
        }
        if removedCommittedDrafts { _ = writeArchive() }
        loadDraft(key: archive.active, category: menuBar ? .task : nil, date: nil)
    }

    // Older versions opened the global panel even for a specific list. Move
    // only its scoped drafts. "auto" belongs to the global keyboard shortcut.
    private func migrateListDrafts() {
        let target = inlineController
        guard target.draftReadable else { return }
        let scoped = archive.drafts.filter { key, item in
            guard key != "auto", let category = item.category else { return false }
            let prefix = key.prefix { $0 != "@" && $0 != "-" }
            return prefix == category.rawValue && target.archive.drafts[key] == nil
        }
        guard !scoped.isEmpty else { return }
        target.archive.drafts.merge(scoped) { current, _ in current }
        guard target.writeArchive() else { return }
        for key in scoped.keys { archive.drafts.removeValue(forKey: key) }
        if scoped[archive.active] != nil { archive.active = "auto" }
        _ = writeArchive()
    }

    private func loadDraft(key: String, category: CaptureCategory?, date: Date?, passage: SelectedPassage? = nil) {
        loadingDraft = true
        archive.active = key
        let item = archive.drafts[key]
        draftID = item?.id ?? UUID()
        referenceDate = item?.referenceDate ?? Date()
        selectionLink = passage?.link ?? item?.selectionLink
        draft = passage?.draftText ?? item?.text ?? ""
        categoryOverride = (item?.category ?? category ?? .idea).unified
        let savedTopic = item?.destination ?? Self.topic(in: key)
        destinationID = destinations.first { $0.id == savedTopic }?.id
        attachment = item?.attachment
        calendarDate = item == nil ? date : item?.calendarDate
        datePrecision = item?.datePrecision
        taskRecurrence = item?.taskRecurrence
        reminderMinutes = item?.reminderMinutes
        calendarDateIsManual = defaultUndated || item?.calendarDateIsManual == true
        suppressedDeadline = item?.suppressedDeadline
        attachmentFolders = item?.attachmentFolders ?? []
        loadingDraft = false
    }

    private var currentDraft: Draft {
        Draft(id: draftID, text: draft, category: categoryOverride,
                attachment: attachment, calendarDate: calendarDate, datePrecision: datePrecision, taskRecurrence: taskRecurrence, reminderMinutes: reminderMinutes,
                calendarDateIsManual: calendarDateIsManual ? true : nil,
                suppressedDeadline: suppressedDeadline,
                referenceDate: referenceDate, attachmentFolders: attachmentFolders, destination: destinationID ?? "",
                selectionLink: selectionLink)
    }

    private func persistDraft() {
        guard !loadingDraft, draftReadable else { return }
        archive.drafts[archive.active] = hasDraft ? currentDraft : nil
        _ = writeArchive()
    }

    private func writeArchive() -> Bool {
        do {
            let manager = FileManager.default
            if archive.drafts.isEmpty {
                if manager.fileExists(atPath: draftURL.path) { try manager.removeItem(at: draftURL) }
            } else {
                try manager.createDirectory(at: draftURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(archive).write(to: draftURL, options: .atomic)
            }
            return true
        } catch {
            self.error = "草稿尚未写入本机，请保存后再退出。"
            return false
        }
    }

    private static func topic(in draftKey: String) -> String? {
        draftKey.split(separator: "@", maxSplits: 1).dropFirst().first.map(String.init)
    }

    private static func draftKey(category: CaptureCategory?, date: Date?, topicID: String?, undated: Bool) -> String {
        let day = category == .task ? date.map { Calendar.current.startOfDay(for: $0) } : nil
        var key = category?.rawValue ?? "auto"
        // Explicitly undated tasks and automatic capture can both start with
        // a nil date, but their drafts and recognition policies are distinct.
        if undated { key += "-undated" }
        if let day {
            let parts = Calendar.current.dateComponents([.year, .month, .day], from: day)
            key += "-\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
        }
        if let topicID { key += "@" + topicID }
        return key
    }

    func hasDraft(category: CaptureCategory, date: Date?, topicID: String?, undated: Bool = false) -> Bool {
        let key = Self.draftKey(category: category, date: date, topicID: topicID, undated: undated)
        return archive.active == key ? hasDraft : archive.drafts[key] != nil
    }

    func prepareDraft(category: CaptureCategory?, date: Date?, topicID: String? = nil, undated: Bool = false) {
        let day = category == .task ? date.map { Calendar.current.startOfDay(for: $0) } : nil
        var key = Self.draftKey(category: category, date: day, topicID: topicID, undated: undated)
        // Older menu-bar panels had a separate draft. Resume it once the shared draft is free.
        if !isInline, key == "auto", archive.drafts[key] == nil,
           let pending = archive.drafts.removeValue(forKey: CaptureCategory.task.rawValue) {
            archive.drafts[key] = pending
        }
        // Unedited selections are previews only. Edited selections can be resumed
        // once the original global draft has been dealt with.
        if !isInline, key == "auto", archive.drafts[key] == nil,
           let pending = archive.drafts.filter({ $0.key.hasPrefix(Self.selectionPrefix) })
                .max(by: { $0.value.referenceDate < $1.value.referenceDate }) {
            key = pending.key
        }
        if isInline {
            defaultDay = day
            defaultUndated = undated
            defaultTopic = topicID
            if key != archive.active {
                if selectingAttachments, importingDraft == nil || importingDraft?.key == archive.active {
                    importingDraft = (archive.active, currentDraft)
                }
                showingDatePicker = false
                if draftReadable { error = nil }
            }
        }
        if topicID == nil, let category, archive.drafts[key] == nil, let classifications, classifications.errorMessage == nil {
            // A deleted topic no longer has a New button. Resume its unfinished drafts from the module.
            let liveTopics = Set(classifications.topics(in: category).map(\.id))
            let available = archive.drafts.filter { entry in
                guard let topic = Self.topic(in: entry.key), !liveTopics.contains(topic) else { return false }
                return entry.key.hasPrefix(key + "@") || (day == nil && entry.key.hasPrefix(key + "-"))
            }
            if let source = available.max(by: { $0.value.referenceDate < $1.value.referenceDate }) {
                archive.drafts[key] = archive.drafts.removeValue(forKey: source.key)
            }
        }
        if key != archive.active || !hasDraft {
            loadDraft(key: key, category: category, date: day)
        }
        if hasDraft { persistDraft() }
    }

    func setTaskSchedule(_ schedule: TaskSchedule) {
        calendarDateIsManual = true
        calendarDate = schedule.date
        datePrecision = schedule.precision
        taskRecurrence = schedule.recurrence
        reminderMinutes = schedule.reminderMinutes
        persistDraft()
    }

    func showSelection(_ passage: SelectedPassage) -> Bool {
        guard prepareSelection(passage) else { return false }
        openPanel(selectionCaret: passage.text.utf16.count)
        return true
    }

    func prepareSelection(_ passage: SelectedPassage) -> Bool {
        guard !isInline, draftReadable, !selectingAttachments,
              (panel?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if error != nil, hasDraft, !writeArchive() { return false }
        showingDatePicker = false
        // A new slot keeps the previous draft, attachments and schedule intact.
        // Loading doesn't persist the excerpt or trigger classification or sync.
        loadDraft(key: Self.selectionPrefix + UUID().uuidString, category: .idea, date: nil, passage: passage)
        return true
    }

    func show(returningTo app: NSRunningApplication? = nil, window: NSWindow? = nil, responder: NSResponder? = nil) {
        guard !selectingAttachments else { return }
        if panel?.isVisible != true || selectionDraftID == nil { prepareDraft(category: nil, date: nil) }
        openPanel()
        if let app, !app.isTerminated {
            previousApp = app
            previousWindow = window
            previousResponder = responder
        }
    }

    func registerShortcut(_ binding: NativeShortcut = .quickDefault) {
        guard shortcut == nil else { return }
        applyShortcut(binding)
    }

    @discardableResult
    func applyShortcut(_ binding: NativeShortcut) -> Bool {
        if shortcutAvailable && shortcutBinding == binding { return true }
        let previous = shortcutBinding
        shortcut?.unregister()
        shortcut = nil
        func register(_ value: NativeShortcut) -> GlobalShortcut {
            GlobalShortcut(keyCode: value.keyCode, modifiers: value.modifiers, identifier: 1) { [weak self] in self?.show() }
        }
        let candidate = register(binding)
        if candidate.isRegistered {
            shortcut = candidate
            shortcutBinding = binding
            shortcutLabel = binding.label
            shortcutAvailable = true
            return true
        }
        shortcut = register(previous)
        shortcutAvailable = shortcut?.isRegistered == true
        return false
    }

    private func openPanel(selectionCaret: Int? = nil) {
        beforeShowing?()
        dismissTask?.cancel()
        confirmation?.orderOut(nil)
        confirmation = nil
        savedCategory = nil
        if draftReadable { error = nil }
        let panel = panel ?? makePanel()
        expanded = false
        resizePanel()
        if !panel.isVisible {
            previousApp = NSWorkspace.shared.frontmostApplication
            previousWindow = NSApp.keyWindow
            previousResponder = previousWindow?.firstResponder
            position(panel)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        monitorDismissal(of: panel)
        focusInput(caret: selectionCaret)
    }

    func close() {
        dismiss(restoringFocus: true)
    }

    private func dismiss(restoringFocus: Bool) {
        guard !selectingAttachments else { return }
        dismissTask?.cancel()
        showingDatePicker = false
        stopMonitoringDismissal()
        let app = previousApp
        previousApp = nil
        panel?.orderOut(nil)
        if selectionDraftID != nil {
            loadDraft(key: "auto", category: nil, date: nil)
        }
        if restoringFocus, let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            app.activate()
        } else if restoringFocus, let window = previousWindow, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            if let previousResponder { window.makeFirstResponder(previousResponder) }
        }
        previousWindow = nil
        previousResponder = nil
    }

    private func monitorDismissal(of panel: NSPanel) {
        guard deactivationObserver == nil else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        deactivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss(restoringFocus: false) }
        }
        outsideMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let panel, panel.isVisible, !panel.frame.contains(NSEvent.mouseLocation) else { return }
                // An input method owns its candidate window and can draw it outside this panel.
                guard (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
                self?.dismiss(restoringFocus: false)
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak panel] event in
            MainActor.assumeIsolated {
                if let self, let panel, panel.isVisible, !self.showingDatePicker,
                   event.window !== panel, !panel.frame.contains(NSEvent.mouseLocation) {
                    self.dismiss(restoringFocus: false)
                }
            }
            return event
        }
    }

    private func stopMonitoringDismissal() {
        if let outsideMouseMonitor { NSEvent.removeMonitor(outsideMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }
        outsideMouseMonitor = nil
        localMouseMonitor = nil
        deactivationObserver = nil
    }

    func save() {
        guard savedCategory == nil, let capture = saveDraft() else { return }
        savedCategory = capture.category
        let topic = destinationID.flatMap { id in destinations.first { $0.id == id }?.name }
        let message = filingWarning ?? capture.savedMessage(topic: topic)
        let frame = panel?.frame
        close()
        guard let frame else { return }
        let width = min(frame.width, max(216, ceil((message as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 13)
        ]).width) + 142))
        let toast = NSPanel(contentRect: NSRect(x: frame.midX - width / 2, y: frame.midY - 20, width: width, height: 40),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        toast.isOpaque = false
        toast.backgroundColor = .clear
        toast.ignoresMouseEvents = false
        toast.level = .statusBar
        toast.hidesOnDeactivate = false
        toast.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        toast.contentView = NSHostingView(rootView: HStack(spacing: 14) {
            (filingWarning == nil ? NevenActionIcon.done : .warning).label(message).lineLimit(1)
            Button("继续添加") { [weak self] in self?.openPanel() }.buttonStyle(.link).fixedSize()
        }.padding(.horizontal, 14).padding(.vertical, 9).background(.regularMaterial, in: Capsule()))
        confirmation = toast
        toast.orderFrontRegardless()
        dismissTask = Task { [weak self, weak toast] in
            do { try await Task.sleep(for: .milliseconds(2600)) } catch { return }
            toast?.orderOut(nil)
            self?.confirmation = nil
        }
    }

    @discardableResult
    func saveDraft() -> Capture? {
        guard hasDraft, !selectingAttachments else { return nil }
        filingWarning = nil
        let content = draft
        let kind = categoryOverride.kind(for: content, hasAttachment: attachment != nil)
        let source = selectionLink.flatMap { link in
            content.split(whereSeparator: \.isNewline).contains(Substring(link.absoluteString)) ? link : nil
        }
        guard let capture = store.add(content, link: source, id: draftID, capturedAt: referenceDate, kindOverride: kind,
                                      attachment: attachment,
                                      inferDueDate: suppressedDeadline == nil && !calendarDateIsManual,
                                      fallbackDueDate: calendarDate, fallbackPrecision: datePrecision, reminderMinutes: reminderMinutes, taskRecurrence: taskRecurrence,
                                      formattedBody: QuickCaptureMarkdown.titleAndBody(content),
                                      quickMemoText: categoryOverride.unified == .idea ? draft : nil,
                                      origin: selectionDraftID == nil ? .macQuick : .macSelection) else {
            error = store.errorMessage ?? "保存失败，请再试一次。"
            store.clearError()
            return nil
        }
        // The record is committed. Retrying store.add with this id would
        // return the first copy and silently discard any subsequent edits.
        if let topic = destinationID, classifications?.move(capture, to: topic) != true {
            filingWarning = "记录已保存，分类未保存。请在详情中重新选择。"
        }
        if let attachment {
            for id in attachmentFolders { ownedSelection(id, attachment: attachment).finish(keeping: attachment) }
        }
        loadingDraft = true
        draft = ""
        attachment = nil
        attachmentFolders.removeAll()
        calendarDateIsManual = defaultUndated
        calendarDate = defaultDay
        if isInline { destinationID = defaultTopic }
        datePrecision = nil
        taskRecurrence = nil
        reminderMinutes = nil
        suppressedDeadline = nil
        draftID = UUID()
        referenceDate = Date()
        error = nil
        loadingDraft = false
        persistDraft()
        return capture
    }

    var hasDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachment != nil
    }

    func addAttachments() {
        guard !selectingAttachments, savedCategory == nil else { return }
        selectingAttachments = true
        error = nil
        RecordAttachmentPicker.present(addingTo: attachment) { [weak self] result in
            guard let self else {
                if case .success(let selection) = result { selection.discard() }
                return
            }
            finishAddingAttachments(result)
            panel?.makeKeyAndOrderFront(nil)
            focusInput()
        }
    }

    func pasteFiles(_ files: [URL]) {
        pasteItems(files.map(RecordAttachmentPicker.Input.file))
    }

    func pasteItems(_ items: [RecordAttachmentPicker.Input]) {
        guard !items.isEmpty, !selectingAttachments, savedCategory == nil else { return }
        selectingAttachments = true
        error = nil
        let existing = attachment
        let directory = store.localDirectory.appendingPathComponent("Attachments", isDirectory: true)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try RecordAttachmentPicker.importItems(items, addingTo: existing, directory: directory) }
            }.value
            guard let self else {
                if case .success(let selection) = result { selection.discard() }
                return
            }
            finishAddingAttachments(result)
        }
    }

    private func finishAddingAttachments(_ result: Result<RecordAttachmentPicker.Selection, Error>) {
        defer { selectingAttachments = false; importingDraft = nil }
        // A large file may finish copying after the user has opened another
        // list. Keep the original draft, including attachment-only entries.
        if let owner = importingDraft, owner.key != archive.active, case .success(let selection) = result {
            var previous = owner.draft
            previous.attachment = selection.attachment
            if let folder = UUID(uuidString: selection.directory.lastPathComponent) {
                previous.attachmentFolders.insert(folder)
            }
            archive.drafts[owner.key] = previous
            if draftReadable { _ = writeArchive() }
            return
        }
        switch result {
        case .success(let selection): receiveAttachment(selection)
        case .failure(let failure):
            if !(failure is CancellationError) { error = failure.localizedDescription }
        }
    }

    func receiveAttachment(_ selection: RecordAttachmentPicker.Selection) {
        if let folder = UUID(uuidString: selection.directory.lastPathComponent) { attachmentFolders.insert(folder) }
        attachment = selection.attachment
        persistDraft()
    }

    private func ownedSelection(_ id: UUID, attachment: CaptureAttachment) -> RecordAttachmentPicker.Selection {
        let directory = store.localDirectory.appendingPathComponent("Attachments", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        return RecordAttachmentPicker.Selection(attachment: attachment, directory: directory)
    }

    func removeAttachment(at index: Int) {
        guard !selectingAttachments, let existing = attachment, (0..<existing.count).contains(index) else { return }
        attachment = existing.removingItem(at: index)
        let retained: Set<UUID>
        if case let .files(files) = attachment {
            retained = Set(files.compactMap { UUID(uuidString: $0.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent) })
        } else {
            retained = []
        }
        let removed = attachmentFolders.subtracting(retained)
        attachmentFolders.subtract(removed)
        persistDraft()
        for id in removed { ownedSelection(id, attachment: existing).discard() }
    }

    private var deadlineText: String? {
        CaptureClassifier.detectedDeadline(in: draft, capturedAt: referenceDate, defaultDay: calendarDate).map { String(draft[$0.range]) }
    }

    var isTaskDraft: Bool { categoryOverride == .task }

    var visibleDeadline: CaptureClassifier.DeadlineMatch? {
        guard isTaskDraft, suppressedDeadline == nil, !calendarDateIsManual else { return nil }
        return CaptureClassifier.detectedDeadline(in: draft, capturedAt: referenceDate, defaultDay: calendarDate)
    }

    func dismissDeadline(at selection: NSRange) -> Bool {
        guard let match = visibleDeadline, selection.length == 0,
              selection.location == NSMaxRange(NSRange(match.range, in: draft)) else { return false }
        suppressedDeadline = String(draft[match.range])
        persistDraft()
        return true
    }

    private func makePanel() -> NSPanel {
        let panel = CapturePanel(
            contentRect: NSRect(x: 0, y: 0, width: 514, height: 248),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.title = "括号清单"
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: QuickCaptureView(controller: self))
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel) {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - panel.frame.width / 2,
            y: visible.midY + min(75, visible.height * 0.1) - panel.frame.height / 2
        ))
    }

    func focusInput() { focusInput(caret: nil) }

    private func focusInput(caret: Int?) {
        guard let panel else { return }
        let requested = draftID
        // The shortcut can be followed immediately by a keystroke. Prefer the live
        // editor, deferring only when SwiftUI is replacing a selection draft.
        if focusEditor(in: panel, caret: caret) { return }
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, self.draftID == requested, let panel else { return }
            _ = self.focusEditor(in: panel, caret: caret)
        }
    }

    func focusEditor(in panel: NSWindow, caret: Int?) -> Bool {
        guard panel.isVisible, let content = panel.contentView else { return false }
        func editor(in view: NSView) -> CaptureInputTextView? {
            if let input = view as? CaptureInputTextView { return input }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        guard let input = editor(in: content), input.string == draft,
              !input.isHiddenOrHasHiddenAncestor, panel.makeFirstResponder(input) else { return false }
        if let caret, !input.hasMarkedText() {
            let range = NSRange(location: min(caret, input.string.utf16.count), length: 0)
            input.setSelectedRange(range)
            input.scrollRangeToVisible(range)
        }
        return true
    }

    private final class CapturePanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }
}

struct QuickCaptureView: View {
    @State private var choosingTopic = false
    @ObservedObject var controller: QuickCaptureController

    private var inputHint: String {
        switch controller.categoryOverride {
        case .task: "准备做什么？"
        case .idea: "记下想法…"
        case .collection: "粘贴链接，或拖入图片和文件…"
        case .memo: "记点什么…"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                BrandMark().frame(width: 21, height: 21)
                Text(SuishouBrand.name).font(SuishouTheme.sidebarHeading)
                Spacer()
                Button { controller.expanded.toggle() } label: {
                    (controller.expanded ? NevenActionIcon.collapse : .expand).image()
                        .frame(width: 26, height: 26)
                }.buttonStyle(WorkspaceControlStyle()).help(controller.expanded ? "收起输入框" : "展开输入框")
                Button(action: controller.addAttachments) {
                    NevenActionIcon.attachment.label(controller.selectingAttachments ? "添加中…" : "添加附件")
                        .font(.system(size: 13)).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                        .padding(.horizontal, 6).frame(height: 26)
                }
                .buttonStyle(WorkspaceControlStyle())
                .disabled(controller.selectingAttachments || controller.savedCategory != nil)
            }
            .padding(.bottom, 12)

            HStack(spacing: 10) {
                if !choosingTopic {
                    Picker("记录类型", selection: $controller.categoryOverride) {
                        ForEach([CaptureCategory.idea, .task, .collection]) { category in
                            Text(category.label).tag(category)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(controller.savedCategory != nil)
                    .onChange(of: controller.categoryOverride) {
                        controller.focusInput()
                    }
                }
                CaptureDestinationMenu(category: controller.categoryOverride, topics: controller.destinations,
                                       selection: $controller.destinationID, expanded: $choosingTopic)
                    .onChange(of: choosingTopic) { _, open in if !open { controller.focusInput() } }
            }
            .padding(.bottom, 12)

            CaptureTextEditor(
                text: $controller.draft,
                highlight: controller.visibleDeadline.map { NSRange($0.range, in: controller.draft) },
                save: { if !controller.showingDatePicker { controller.save() } },
                cancel: {
                    if controller.showingDatePicker { controller.showingDatePicker = false }
                    else { controller.close() }
                },
                dismissDeadline: controller.dismissDeadline(at:),
                receiveFiles: controller.pasteFiles,
                supportsMarkdown: true,
                placeholder: inputHint, fontSize: 15, editDeadline: { controller.showingDatePicker = true },
                focusID: controller.selectionDraftID, returnInsertsNewline: controller.selectionDraftID != nil
            )
            .id(controller.selectionDraftID)
            .accessibilityLabel("记录内容")
            .frame(maxHeight: .infinity)
            .background(SuishouTheme.workspaceEntry, in: RoundedRectangle(cornerRadius: 10))

            if let attachment = controller.attachment {
                attachmentStrip(attachment).padding(.top, 8)
            }
            if let link = controller.previewLink {
                EntryLinkCard(url: link).id(link).padding(.top, 8)
            }
            HStack(spacing: 8) {
                if let error = controller.error {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(1)
                } else if let category = controller.savedCategory {
                    NevenActionIcon.done.label("已存入\(category.label)")
                        .font(.caption.weight(.semibold)).foregroundStyle(.green)
                } else if controller.isTaskDraft {
                    dateControl
                }
                if controller.error == nil, controller.savedCategory == nil {
                    let reviewing = controller.selectionDraftID != nil
                    let multiline = reviewing || QuickCaptureMarkdown.usesMultilineInput(controller.draft)
                    ViewThatFits(in: .horizontal) {
                        if reviewing {
                            Text("↵ 换行   ⌘↵ 保存")
                        } else {
                            Text(multiline ? "⌘↵ 保存   Tab 缩进列表" : "↵ 保存   ⇧↵ 换行")
                        }
                        Text(multiline ? "⌘↵ 保存" : "↵ 保存")
                    }
                    .lineLimit(1).font(.caption).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                }
                Spacer()
                Button("保存", action: controller.save)
                    .buttonStyle(.borderedProminent)
                    .disabled(!controller.hasDraft || controller.selectingAttachments || controller.savedCategory != nil)
            }
            .padding(.top, 12)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(SuishouTheme.ink)
        .tint(SuishouTheme.accent)
        .onChange(of: controller.attachment == nil) { _, _ in controller.resizePanel() }
        .onChange(of: controller.editorHeight) { _, _ in controller.resizePanel() }
        .onChange(of: controller.previewLink) { _, _ in controller.resizePanel() }
        .background(SuishouTheme.paper, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(SuishouTheme.line).allowsHitTesting(false) }
    }

    private func attachmentStrip(_ attachment: CaptureAttachment) -> some View {
        let items: [CaptureAttachment]
        switch attachment {
        case .image: items = [attachment]
        case .files(let urls): items = urls.map { .files([$0]) }
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 3) {
                        AttachmentPreview(attachment: item, mediaBounds: CGSize(width: 70, height: 48))
                            .frame(maxWidth: 190)
                        Button { controller.removeAttachment(at: index) } label: {
                            NevenActionIcon.clear.image(15).frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .disabled(controller.selectingAttachments)
                        .help("移除附件 " + item.title)
                    }
                    .padding(4)
                    .background(SuishouTheme.workspaceEntry, in: RoundedRectangle(cornerRadius: 9))
                }
            }
        }.frame(height: 60)
    }

    private var dateControl: some View {
        let inferred = controller.visibleDeadline
        let schedule = TaskSchedule(date: inferred?.date ?? controller.calendarDate,
                                    precision: inferred?.precision ?? controller.datePrecision ?? .allDay,
                                    recurrence: controller.taskRecurrence ?? inferred?.recurrence(in: controller.draft),
                                    reminderMinutes: controller.reminderMinutes ?? TaskAlertPlan.intent(controller.draft))
        let label = schedule.label
        let spoken = schedule.recurrence.map { (label ?? "设置日期") + "，" + $0.label } ?? label ?? "未设置"
        return Button {
            controller.showingDatePicker.toggle()
        } label: {
            Label {
                Text(label ?? "设置日期")
            } icon: {
                if schedule.recurrence == nil {
                    NevenActionIcon.calendar.image(NevenActionIcon.menuSide)
                } else {
                    NevenActionIcon.recurrence.image(NevenActionIcon.menuSide).foregroundStyle(RecordTimeColor.metadata)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(RecordTimeColor.deadline(schedule.date))
            .padding(.horizontal, 8).frame(height: 26)
            .background(SuishouTheme.workspaceEntry, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(WorkspaceControlStyle())
        .accessibilityLabel("设置日期")
        .accessibilityValue(spoken)
        .accessibilityIdentifier("quickCaptureDate")
        .contextMenu {
            if let match = controller.visibleDeadline {
                Button("作为普通文字") {
                    let range = NSRange(match.range, in: controller.draft)
                    _ = controller.dismissDeadline(at: NSRange(location: NSMaxRange(range), length: 0))
                    controller.focusInput()
                }
            }
        }
        .popover(isPresented: $controller.showingDatePicker, arrowEdge: .bottom) {
            TaskDatePicker(schedule: schedule) { selected in
                controller.setTaskSchedule(selected)
                controller.showingDatePicker = false
                controller.focusInput()
            }
        }
    }

}

typealias QuickCaptureMarkdown = CaptureMarkdown

extension CaptureMarkdown {
    private static let emphasis = try! NSRegularExpression(pattern: #"(?:\*\*[^*\n]+\*\*|__[^_\n]+__)"#)
    private static let inlineCode = try! NSRegularExpression(pattern: #"`+[^`\n]+`+"#)
    private static let link = try! NSRegularExpression(pattern: #"\[[^\]\n]+\]\(https?://[^)\s]+\)"#)

    static func style(_ textView: NSTextView, range: NSRange, fontSize: CGFloat) {
        guard let layout = textView.layoutManager else { return }
        for attribute in [NSAttributedString.Key.font, .foregroundColor, .underlineStyle] {
            layout.removeTemporaryAttribute(attribute, forCharacterRange: range)
        }
        for item in list.matches(in: textView.string, range: range) {
            layout.addTemporaryAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, forCharacterRange: item.range)
        }
        let styles: [(NSRegularExpression, [NSAttributedString.Key: Any])] = [
            (heading, [.font: NSFont.boldSystemFont(ofSize: fontSize), .foregroundColor: NSColor.labelColor]),
            (emphasis, [.font: NSFont.boldSystemFont(ofSize: fontSize)]),
            (inlineCode, [.font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)]),
            (link, [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue])
        ]
        for (pattern, attributes) in styles {
            for item in pattern.matches(in: textView.string, range: range) {
                layout.addTemporaryAttributes(attributes, forCharacterRange: item.range)
            }
        }
    }
}

private final class CaptureInputTextView: NSTextView {
    private var localUndo: UndoManager?
    override var undoManager: UndoManager? { localUndo ?? super.undoManager }

    func enableInlineUndo() {
        localUndo = UndoManager()
        allowsUndo = true
    }

    func resetInlineUndo() {
        guard let localUndo else { return }
        breakUndoCoalescing()
        localUndo.removeAllActions()
    }

    var placeholder = "写一句，或粘贴链接…"

    var deadlineRange: NSRange?
    var suppressDeadline: (() -> Void)?
    var editDeadline: (() -> Void)?
    var receiveFiles: (([URL]) -> Void)?
    var receiveItems: (([RecordAttachmentPicker.Input]) -> Void)?
    var saveMarkdown: (() -> Void)?
    private var lastFocus: UUID?
    private var requestedFocus: UUID?

    func requestFocus(_ id: UUID?) {
        requestedFocus = id
        guard let id, lastFocus != id, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.requestedFocus == id, self.lastFocus != id,
                  let window = self.window, !self.isHiddenOrHasHiddenAncestor,
                  window.makeFirstResponder(self) else { return }
            self.lastFocus = id
            self.scrollRangeToVisible(self.selectedRange())
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        requestFocus(requestedFocus)
    }

    override func keyDown(with event: NSEvent) {
        if let saveMarkdown, !hasMarkedText(), event.modifierFlags.contains(.command),
           event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            saveMarkdown()
        } else {
            super.keyDown(with: event)
        }
    }

    override func paste(_ sender: Any?) {
        if let receiveItems {
            let items = RecordAttachmentPicker.inputs(from: .general)
            if !items.isEmpty { receiveItems(items); return }
        }
        if let receiveFiles {
            let files = RecordAttachmentPicker.files(from: .general)
            if !files.isEmpty {
                receiveFiles(files)
                return
            }
        }
        super.paste(sender)
    }

    static let attachmentTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .png, .tiff, .init("public.jpeg"), .init("public.heic"), .init("com.compuserve.gif")
    ]

    private func acceptsAttachment(_ sender: NSDraggingInfo) -> Bool {
        receiveItems != nil && sender.draggingPasteboard.availableType(from: Self.attachmentTypes) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsAttachment(sender) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsAttachment(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptsAttachment(sender) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let receiveItems, acceptsAttachment(sender) {
            let items = RecordAttachmentPicker.inputs(from: sender.draggingPasteboard)
            if !items.isEmpty { receiveItems(items); return true }
        }
        return super.performDragOperation(sender)
    }

    override func mouseDown(with event: NSEvent) {
        if !hasMarkedText(), let range = deadlineRange, let layoutManager, let textContainer {
            let point = convert(event.locationInWindow, from: nil)
            let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            if layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).contains(local) {
                let i = layoutManager.characterIndex(for: local, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
                if NSLocationInRange(i, range) {
                    let menu = NSMenu()
                    if editDeadline != nil {
                        let change = menu.addItem(withTitle: "修改日期和时间…", action: #selector(changeDate), keyEquivalent: "")
                        change.target = self
                        change.image = NevenActionIcon.calendar.template(16)
                    }
                    let action = menu.addItem(withTitle: "作为普通文字", action: #selector(clearDate), keyEquivalent: "")
                    action.target = self
                    action.image = NevenActionIcon.paragraph.template(16)
                    NSMenu.popUpContextMenu(menu, with: event, for: self)
                    return
                }
            }
        }
        super.mouseDown(with: event)
    }

    @objc private func changeDate() { editDeadline?() }
    @objc private func clearDate() { suppressDeadline?() }

    var showsPlaceholder: Bool { string.isEmpty && !hasMarkedText() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsPlaceholder else { return }
        var origin = textContainerOrigin
        origin.x += textContainer?.lineFragmentPadding ?? 0
        (placeholder as NSString).draw(at: origin, withAttributes: [
            .font: font ?? .systemFont(ofSize: 14),
            .foregroundColor: NSColor.placeholderTextColor,
        ])
    }

    override func accessibilityPlaceholderValue() -> String? { placeholder }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let wasShowingPlaceholder = showsPlaceholder
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if wasShowingPlaceholder != showsPlaceholder { needsDisplay = true }
    }

    override func unmarkText() {
        let wasShowingPlaceholder = showsPlaceholder
        super.unmarkText()
        if wasShowingPlaceholder != showsPlaceholder { needsDisplay = true }
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

struct CaptureTextEditor: NSViewRepresentable {
    @Binding var text: String
    let highlight: NSRange?
    let save: () -> Void
    let cancel: () -> Void
    let dismissDeadline: (NSRange) -> Bool
    var receiveFiles: (([URL]) -> Void)? = nil
    var supportsMarkdown = false
    var placeholder = "写一句，或粘贴链接…"
    var fontSize: CGFloat = 14
    var verticalInset: CGFloat = 8
    var editDeadline: (() -> Void)? = nil
    var inlineCategory: CaptureCategory? = nil
    var focusID: UUID? = nil
    var returnInsertsNewline = false
    var heightRange: ClosedRange<CGFloat>? = nil
    var onEditorReady: ((NSTextView) -> Void)? = nil
    var receiveItems: (([RecordAttachmentPicker.Input]) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let editor = CaptureInputTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        editor.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.drawsBackground = false
        editor.placeholder = placeholder
        editor.font = .systemFont(ofSize: fontSize)
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.textContainerInset = NSSize(width: 7, height: verticalInset)
        editor.delegate = context.coordinator
        editor.string = text
        if receiveItems != nil { editor.registerForDraggedTypes(CaptureInputTextView.attachmentTypes) }
        if focusID != nil {
            editor.enableInlineUndo()
            editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        }
        scroll.documentView = editor
        onEditorReady?(editor)
        return scroll
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let heightRange, let width = proposal.width, width.isFinite, width > 0,
              let editor = nsView.documentView as? NSTextView, let font = editor.font else { return nil }
        let inset = editor.textContainerInset
        let padding = editor.textContainer?.lineFragmentPadding ?? 0
        // Use the proposed width, not the editor's previous frame. A trailing
        // newline also needs a visible line for the insertion point.
        let area = CGSize(width: max(1, width - 2 * (inset.width + padding)), height: heightRange.upperBound)
        let sample = text.isEmpty || text.last?.isNewline == true ? text + " " : text
        let rect = (sample as NSString).boundingRect(with: area, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                   attributes: [.font: font])
        let height = ceil(rect.height + 2 * inset.height)
        return CGSize(width: width, height: min(heightRange.upperBound, max(heightRange.lowerBound, height)))
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? CaptureInputTextView, !editor.hasMarkedText() else { return }
        if editor.placeholder != placeholder {
            editor.placeholder = placeholder
            editor.needsDisplay = true
        }
        editor.deadlineRange = highlight
        editor.editDeadline = editDeadline
        editor.receiveFiles = receiveFiles
        editor.receiveItems = receiveItems
        editor.saveMarkdown = supportsMarkdown || inlineCategory != nil || focusID != nil ? save : nil
        editor.suppressDeadline = {
            if let highlight { _ = dismissDeadline(NSRange(location: NSMaxRange(highlight), length: 0)) }
        }
        if editor.string != text {
            editor.string = text
            editor.resetInlineUndo()
            editor.needsDisplay = true
        }
        editor.requestFocus(focusID)
        guard let layout = editor.layoutManager else { return }
        let content = NSRange(location: 0, length: (editor.string as NSString).length)
        if content.length > 0 {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: content)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: content)
            if supportsMarkdown { QuickCaptureMarkdown.style(editor, range: content, fontSize: fontSize) }
        }
        if let highlight, NSMaxRange(highlight) <= content.length {
            let accent = RecordTimeColor.scheduledNative
            layout.addTemporaryAttribute(.foregroundColor, value: accent, forCharacterRange: highlight)
            layout.addTemporaryAttribute(.backgroundColor, value: accent.withAlphaComponent(0.17), forCharacterRange: highlight)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CaptureTextEditor

        init(parent: CaptureTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.deleteBackward(_:)), parent.dismissDeadline(textView.selectedRange()) {
                return true
            }
            if parent.supportsMarkdown,
               commandSelector == #selector(NSResponder.insertTab(_:)) || commandSelector == #selector(NSResponder.insertBacktab(_:)),
               let edit = QuickCaptureMarkdown.indent(in: textView.string, selection: textView.selectedRange(),
                    outdent: commandSelector == #selector(NSResponder.insertBacktab(_:))) {
                apply(edit, to: textView)
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)),
               NSApp.currentEvent?.modifierFlags.contains(.shift) != true {
                let newline = parent.returnInsertsNewline || (parent.inlineCategory.map { $0.unified == .idea }
                    ?? (parent.supportsMarkdown && QuickCaptureMarkdown.usesMultilineInput(textView.string)))
                if newline {
                    if parent.supportsMarkdown, let edit = QuickCaptureMarkdown.nextListItem(in: textView.string, selection: textView.selectedRange()) {
                        apply(edit, to: textView)
                        return true
                    }
                    return false
                }
                parent.text = textView.string
                parent.save()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.cancel()
                return true
            }
            return false
        }

        private func apply(_ edit: QuickCaptureMarkdown.Edit, to editor: NSTextView) {
            editor.insertText(edit.replacement, replacementRange: edit.range)
            editor.setSelectedRange(edit.selection)
        }
    }
}

final class GlobalShortcut {
    private static let signature: OSType = 0x53554E42
    @MainActor static var recordingHandler: ((UInt32) -> Bool)?
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let identifier: UInt32
    private let action: @MainActor () -> Void

    var isRegistered: Bool { key != nil }

    init(keyCode: UInt32, modifiers: UInt32 = UInt32(controlKey | optionKey), identifier: UInt32, action: @escaping @MainActor () -> Void) {
        self.identifier = identifier
        self.action = action
        let target = GetApplicationEventTarget()
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            var pressed = EventHotKeyID()
            let result = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed
            )
            guard result == noErr, pressed.signature == GlobalShortcut.signature, pressed.id == shortcut.identifier else {
                return OSStatus(eventNotHandledErr)
            }
            Task { @MainActor in
                if shortcut.isRegistered, GlobalShortcut.recordingHandler?(shortcut.identifier) != true { shortcut.action() }
            }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return }
        let id = EventHotKeyID(signature: Self.signature, id: identifier)
        RegisterEventHotKey(keyCode, modifiers, id, target, 0, &key)
    }

    func unregister() {
        if let key {
            UnregisterEventHotKey(key)
            self.key = nil
        }
        if let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
    }

    deinit { unregister() }
}

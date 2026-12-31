import AppKit
import SwiftUI

private enum RecordListInset {
    static let content: CGFloat = 16
    static let highlight: CGFloat = 10
    static let insideRow: CGFloat = 12
    static let glyph: CGFloat = 24
    static let glyphSpacing: CGFloat = 4
    static let rowText = insideRow + glyph + glyphSpacing
}

@MainActor
private final class InboxRowHighlights: ObservableObject {
    @Published var ids: Set<UUID> = []
}

private struct InboxHoverRow<Content: View>: View {
    @State private var hovered = false
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(hovered).onHover { hovered = $0 }
    }
}

// Changing the selected ID need only invalidate the background and accessibility
// traits, not rebuild every realized row's controls.
private struct RecordSelectionStyle: ViewModifier {
    let id: UUID
    @ObservedObject var highlights: InboxRowHighlights
    let hovered: Bool

    func body(content: Content) -> some View {
        let selected = highlights.ids.contains(id)
        content
            .accessibilityAddTraits(selected ? .isSelected : [])
            .background { WorkspaceRowHighlight(selected: selected, hovered: hovered) }
            .overlay(alignment: .bottom) {
                if !selected && !hovered {
                    Rectangle().fill(SuishouTheme.workspaceSeparator).frame(height: 0.5)
                        .padding(.leading, RecordListInset.rowText)
                        .padding(.trailing, RecordListInset.insideRow)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct TrashPurgeRequest {
    let records: Set<CaptureDeletion>
    let classifications: Set<UUID>
    var count: Int { records.count + classifications.count }
}

private struct TrashPurgeConfirmation: ViewModifier {
    @Binding var request: TrashPurgeRequest?
    let confirm: (TrashPurgeRequest) -> Void

    func body(content: Content) -> some View {
        content.alert("彻底删除？", isPresented: Binding(
            get: { request != nil },
            set: { if !$0 { request = nil } }
        ), presenting: request) { pending in
            Button("取消", role: .cancel) { request = nil }
            Button("彻底删除 \(pending.count) 项", role: .destructive) {
                request = nil
                confirm(pending)
            }
        } message: { pending in
            Text("将从最近删除中移除所选的 \(pending.count) 项。此操作不可撤销。")
        }
    }
}

private struct InboxRecordRowIdentity: Hashable {
    let id: UUID
    let category: CaptureCategory
    let archive: Capture.ArchivedTaskStatus?
}

private extension Capture {
    var inboxRowIdentity: InboxRecordRowIdentity {
        .init(id: id, category: category, archive: category == .task ? archivedTaskStatus : nil)
    }

    var canHandOffTask: Bool { category == .task && !completed && archivedTaskStatus == nil }
    var canHandOffRecord: Bool { category != .task || canHandOffTask }
}

// Per window. Hovering, resizing and dragging must not rescan the library.
// A record edit, classification change or day boundary invalidates all derived data.
@MainActor
private final class InboxListCache: ObservableObject {
    private var key: (ObjectIdentifier, UInt64, ObjectIdentifier, UInt64, Calendar, Date)?
    private var snapshot: InboxListIndex?

    func index(_ store: CaptureStore, _ model: InboxClassificationStore) -> InboxListIndex {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: Date())
        let version = (ObjectIdentifier(store), store.recordsRevision, ObjectIdentifier(model), model.revision, calendar, day)
        if let key, key == version, let snapshot { return snapshot }
        let next = InboxListIndex(records: store.records, day: day, calendar: calendar)
        key = version
        snapshot = next
        return next
    }
}

@MainActor
private final class InboxListIndex {
    private let records: [Capture]
    private let day: Date
    private let calendar: Calendar
    private var totals: [CaptureCategory: [String: Int]] = [:]
    private final class Scope {
        let records: [Capture]
        var search: ([String], UInt64, InboxSmartFilter?)?
        var results: InboxListResults?
        init(_ records: [Capture]) { self.records = records }
    }
    private var scopes: [String: Scope] = [:]
    private var recent: [String] = []
    private var rowText: [UUID: (title: String, summary: String?)] = [:]
    private var noteText: [UUID: (title: String, summary: String?)] = [:]
    private var settling: (TaskCompletionPlacement, InboxListIndex)?

    // The working index remains authoritative for selection, editing and drag
    // actions. Only the visible list holds completed rows in their old groups.
    func presenting(_ placement: TaskCompletionPlacement) -> InboxListIndex {
        guard !placement.isEmpty else {
            settling = nil
            return self
        }
        if let settling, settling.0 == placement { return settling.1 }
        let index = InboxListIndex(records: placement.forGrouping(records), day: day, calendar: calendar)
        settling = (placement, index)
        return index
    }

    init(records: [Capture], day: Date, calendar: Calendar) {
        self.records = records
        self.day = day
        self.calendar = calendar
    }

    lazy var identities = records.map(\.inboxRowIdentity)
    private lazy var positions = Dictionary(uniqueKeysWithValues: identities.enumerated().map { ($1.id, $0) })
    lazy var links = Set(records.compactMap(\.link))
    lazy var collectionLinks = records.compactMap { $0.category == .collection ? $0.link : nil }

    func record(_ id: UUID) -> Capture? {
        positions[id].map { records[$0] }
    }

    func counts(in category: CaptureCategory, model: InboxClassificationStore) -> [String: Int] {
        if let counts = totals[category] { return counts }
        let counts = model.counts(for: records, in: category, now: day, calendar: calendar)
        totals[category] = counts
        return counts
    }

    func scopedRecords(in category: CaptureCategory?, selection: String?, order: String,
                       model: InboxClassificationStore) -> [Capture] {
        scope(in: category, selection: selection, order: order, model: model).records
    }

    private func scope(in category: CaptureCategory?, selection: String?, order: String,
                       model: InboxClassificationStore) -> Scope {
        if let saved = scopes[order] {
            if recent.last != order {
                recent.removeAll { $0 == order }
                recent.append(order)
            }
            return saved
        }
        var scoped: [Capture]
        if let category {
            scoped = model.records(records, in: category, selection: selection, now: day, calendar: calendar)
            if category == .task && selection == InboxSmartFilter.taskAll.rawValue {
                scoped += records.filter { $0.category == .task && $0.completed && $0.archivedTaskStatus == nil }
            }
            if category == .task && selection != InboxSmartFilter.taskCompleted.rawValue {
                scoped.sort { ($0.dueDate ?? day) < ($1.dueDate ?? day) }
            }
        } else {
            scoped = records
        }
        // Back and forth between a handful of lists is common. Keep at most
        // one live query per list and evict the least recently used list.
        if recent.count == 6 { scopes.removeValue(forKey: recent.removeFirst()) }
        let next = Scope(scoped)
        scopes[order] = next
        recent.append(order)
        return next
    }

    func preview(_ id: UUID, memo: Bool, build: () -> (String, String?)) -> (title: String, summary: String?) {
        if let cached = memo ? noteText[id] : rowText[id] { return cached }
        let value = build()
        if memo { noteText[id] = value } else { rowText[id] = value }
        return value
    }

    func list(in category: CaptureCategory?, selection: String?, order: String,
              model: InboxClassificationStore, terms: [String], linkRevision: UInt64, time: InboxSmartFilter?,
              matches: (Capture, [String]) -> Bool, title: (Capture) -> String) -> InboxListResults {
        let bucket = scope(in: category, selection: selection, order: order, model: model)
        let source = bucket.records
        let query = (terms, terms.isEmpty ? 0 : linkRevision, time)
        if let search = bucket.search, search == query, let results = bucket.results { return results }
        let timed = time.map { filter in
            let dates = InboxSmartFilter.DateRanges(now: day, calendar: calendar)
            return source.filter { filter.matches($0, hasTopic: false, dates: dates) }
        } ?? source
        let filtered = terms.isEmpty ? timed : timed.filter { matches($0, terms) }
        let history = RecordTimeGroup.showsCompletionHistory(category, selection: selection, time: time)
        let ordered = history ? filtered.sorted(by: RecordTimeGroup.newestCompletionFirst) : model.orderedRecords(filtered, in: order)
        let rows = InboxSearchMatch.ranked(ordered, terms: terms, title: title)
        let next = InboxListResults(records: rows, day: day, calendar: calendar, completionHistory: history)
        bucket.search = query
        bucket.results = next
        return next
    }
}

private final class InboxListResults {
    let records: [Capture]
    let completionHistory: Bool
    private let day: Date
    private let calendar: Calendar

    init(records: [Capture], day: Date, calendar: Calendar, completionHistory: Bool) {
        self.records = records
        self.completionHistory = completionHistory
        self.day = day
        self.calendar = calendar
    }

    lazy var ids = records.map(\.id)
    lazy var memoGroups = QuickMemoPeriod.groups(records, now: day, calendar: calendar,
                                                separatesToday: true, separatesYesterday: true)
    lazy var memoIDs = memoGroups.flatMap { $0.records.map(\.id) }
    lazy var taskGroups: [RecordTimeGroup: [Capture]] = {
        let dates = InboxSmartFilter.DateRanges(now: day, calendar: calendar)
        return Dictionary(grouping: records) { RecordTimeGroup.task($0, dates: dates, completionHistory: completionHistory) }
    }()
    lazy var taskIDs = RecordTimeGroup.allCases.flatMap { self.taskGroups[$0] ?? [] }.map(\.id)

}

private extension VerticalAlignment {
    private enum TitleCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[VerticalAlignment.center] }
    }
    static let recordTitle = VerticalAlignment(TitleCenter.self)
}

struct InboxView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceWorkspaceMotion
    @State private var showingContextFlow = false
    private static let railWidth: CGFloat = 72
    private static let railDividerWidth: CGFloat = 1

    @ObservedObject var store: CaptureStore
    @ObservedObject var quickCapture: QuickCaptureController
    @ObservedObject var classifications: InboxClassificationStore
    @ObservedObject var audioTranscription: AutomaticAudioTranscription
    let detailSession: InboxDetailSession
    let clipboardStore: ClipboardStore
    let openClipboardHistory: () -> Void
    @Binding var weekRequest: UUID?
    @Binding var inboxRequest: InboxNavigationRequest?
    var folderSync: CaptureFolderSync? = nil
    var onDockModuleChange: ((NevenModule?) -> Void)? = nil
    @State private var insightRequest: ContextInsightRequest?
    @SceneStorage("inbox.workspace.module") private var module = CaptureCategory.task.rawValue
    @AppStorage("inbox.workspace.moduleOrder") private var moduleOrder = ""
    @AppStorage("inbox.workspace.categoryWidth") private var preferredCategoryWidth = 0.0
    @AppStorage("inbox.workspace.listWidth") private var preferredListWidth = 365.0
    @StateObject private var scrollMemory = InboxScrollMemory()
    @StateObject private var rowHighlights = InboxRowHighlights()
    @StateObject private var listCache = InboxListCache()
    @StateObject private var completionMotion = TaskCompletionMotion()
    @StateObject private var codexTasks = CodexTaskHandoff()
    @AppStorage(AITaskTarget.key) private var taskTarget = AITaskTarget.codex.rawValue
    @AppStorage(CaptureModelPreferences.providerKey) private var contentService = ""
    @AppStorage(WorkspaceConfiguration.taskConnectionKey) private var taskConnection = true
    @AppStorage(CaptureModelPreferences.approvalIDKey) private var modelApproval = ""

    private var canOpenChat: Bool { WorkspaceIntelligence.provider != nil }
    @StateObject private var journalDocuments = JournalDocumentStore.shared
    @State private var journalDay = ""
    @State private var journalMatch: UUID?
    @State private var journalSearchQuery: String?
    @State private var diaryHits = false
    @State private var journalSourceFilter = ""
    @State private var journalCategoryFilter = ""
    @State private var selections: [CaptureCategory: String] = [:]
    @State private var selectedID: UUID?
    @State private var noteSelection: Set<UUID> = []
    @State private var noteSelectionAnchor: UUID?
    @State private var noteBatchHistory: [NoteBatchUndo] = []
    @State private var noteBatchToastID: UUID?
    @State private var postponed: TaskPostponement?
    @State private var revealRecordID: UUID?
    @State private var inlineScope: InlineScope?
    @State private var inlineFocusID = UUID()
    @State private var journalCreateRequest: UUID?
    @State private var continueEditingID: UUID?
    @State private var savedOutsideFilter: UUID?
    @State private var hostedWidth: CGFloat = 0
    @AppStorage("inbox.workspace.categoriesVisible") private var categoriesVisible = true
    @State private var categoriesOpen = false
    @State private var filtersOpen = false
    @AppStorage("browse.tasks.view") private var taskView: TaskView = .list
    @AppStorage("browse.notes.cards") private var noteCards = false
    @AppStorage("browse.notes.categories") private var noteCategories = false
    private var collectionLayout = CollectionLayout()
    @State private var boardVisit: BoardVisit?
    @State private var boardUndoDate: Date?
    @State private var boardUndo: (() -> Void)?
    @State private var planAnchor: String?
    @State private var taskListSelection: UUID?
    @State private var showingAI = false
    @State private var recall: RecallLaunch?
    @State private var expandedAI = false
    @State private var aiScope: WorkspaceAIScope = .all
    @State private var followsDefaultAIScope = true
    @State private var aiChats: [WorkspaceAIScope: WorkspaceAIChat] = [:]
    @AppStorage("browse.tasks.period") private var calendarPeriod: TaskCalendarPeriod = .month
    @State private var calendarDay = Date()
    @State private var recordListRevision = 0
    @State private var recordDrag: RecordDrag?
    @State private var aiAnchor = CGRect.zero
    @State private var draftFrame = CGRect.zero
    @State private var threadRows: [CodexDestination: CGRect] = [:]
    @State private var recordDropAreas: [String: InboxRecordDropArea] = [:]
    @State private var recordReorderAreas: [UUID: InboxRecordReorderArea] = [:]
    @State private var deletionError: String?
    @State private var showingSearch = false
    @State private var searchReturn: (module: String, record: UUID?)?
    @State private var foldedPeriods = Set<String>()
    @State private var search = ""
    @State private var cachedLinkTitles: [URL: String] = [:]
    @State private var cachedLinkText: [URL: [String]] = [:]
    @State private var linkRevision: UInt64 = 0
    @State private var searchFocusRequest = 0
    @State private var searchAll = false
    @State private var selectedResult: UUID?
    @State private var trashDetail: DeletedCapture?
    @State private var selectedTrash: Set<UUID> = []
    @State private var trashPurgeRequest: TrashPurgeRequest?
    @State private var detailPurgeRequest: TrashPurgeRequest?
    @State private var workspaceWarning: String?

    @AppStorage("inbox.workspace.memoListWidth") private var memoListWidth = 365.0

    private enum TaskView: String { case list, categories, calendar }
    // Inspect a single card without overwriting the user's sidebar selection,
    // per-folder filters or preferred layout. Selecting 分类 returns to that board.
    private struct BoardVisit {
        let category: CaptureCategory
        let target: String
        var time: InboxSmartFilter?
    }
    private struct NoteBatchUndo {
        enum Change {
            case conversion(NoteConversionUndo)
            case move(NoteTopicMoveUndo)
        }

        let id = UUID()
        let offeredAt = Date()
        let change: Change

        var ids: Set<UUID> {
            switch change {
            case .conversion(let undo): undo.ids
            case .move(let undo): undo.ids
            }
        }

        var title: String {
            switch change {
            case .conversion: "\(ids.count) 条笔记已转为任务"
            case .move(let undo): undo.destination == nil ? "\(ids.count) 条笔记已移回待分类" : "\(ids.count) 条笔记已归入主题"
            }
        }
    }

    private struct RecordSelectionSnapshot: Equatable {
        let record: Capture?
        let visibleNoteIDs: [UUID]
    }

    private struct RecordDrag {
        let id: UUID
        let category: CaptureCategory
        let title: String
        let selectedNotes: Set<UUID>
        let group: Int
        let pointer = RecordDragPointer()
        let request: CodexTaskRequest?
        var offersAI = false
        var lookup: Task<[CodexDestination]?, Never>?
        var choosingThread = false
        var target: DragTarget = .none
    }

    private enum DragTarget: Equatable {
        case none, codex, currentDraft, thread(CodexDestination), topic(String), insertion(InboxRecordInsertion)
    }

    private var selectedCategory: CaptureCategory? { CaptureCategory(rawValue: module) }
    private var dockModule: NevenModule? {
        guard !searchAll, !showingContextFlow else { return nil }
        return showingJournal ? .diary : selectedCategory?.moduleGlyph
    }
    private var showingTrash: Bool { module == "trash" }
    private var showingJournal: Bool { module == "journal" }
    private var visiting: BoardVisit? {
        guard let boardVisit, boardVisit.category == selectedCategory,
              classifications.hasItem(boardVisit.target, in: boardVisit.category) else { return nil }
        return boardVisit
    }
    private var selection: String? {
        visiting?.target ?? selectedCategory.map { classifications.effectiveSelection(in: $0, selection: selections[$0]) }
    }
    private var listIndex: InboxListIndex { listCache.index(store, classifications) }
    private var selectedRecord: Capture? { selectedID.flatMap { listIndex.record($0) } }
    private var visibleNoteIDs: [UUID] {
        guard selectedCategory == .idea, !searchAll else { return [] }
        return searching ? listResults.ids : listResults.memoIDs
    }

    private var activeNoteSelection: Set<UUID> {
        noteSelection.isEmpty ? [] : noteSelection.intersection(visibleNoteIDs)
    }

    private var highlightedRecordIDs: Set<UUID> {
        if searching, let selectedResult { return [selectedResult] }
        var ids = activeNoteSelection
        if ids.isEmpty, let selectedID { ids.insert(selectedID) }
        return ids
    }

    private var recordSelectionSnapshot: RecordSelectionSnapshot {
        .init(record: selectedRecord, visibleNoteIDs: visibleNoteIDs)
    }
    private var showingCalendar: Bool { selectedCategory == .task && taskView == .calendar }
    private var isImportedHistory: Bool {
        guard selectedCategory == .task, let selection else { return false }
        return classifications.sections(in: .task).contains { section in
            section.id == "task.importedHistory" && section.items.contains { $0.id == selection }
        }
    }
    private var browseMode: BrowseMode {
        if visiting != nil { return .list }
        switch selectedCategory {
        case .task:
            if showingCalendar { return calendarPeriod == .week ? .week : .month }
            return taskView == .categories && !isImportedHistory ? .categories : .list
        case .idea: return noteCategories ? .categories : noteCards ? .cards : .list
        case .collection: return collectionLayout[selection.flatMap(InboxSmartFilter.init(rawValue:))]
        default: return .list
        }
    }
    private var showingBoard: Bool { !showingSearch && !searchAll && browseMode == .categories }
    private var todaySelection: Bool { selectedCategory == .task && selection == InboxSmartFilter.taskToday.rawValue && !searchAll }
    private var compact: Bool { hostedWidth > 0 && hostedWidth < 674 }
    @State private var timeByScope: [String: InboxSmartFilter] = [:]
    @State private var savedRows: [String: UUID] = [:]
    @State private var lastCompletionDates: [String: Date] = [:]
    private var activeTime: InboxSmartFilter? {
        if searchAll { return nil }
        if let visiting { return visiting.time }
        return timeByScope[recordOrderScope]
    }
    private func browsePanel(_ category: CaptureCategory) -> some View {
        let current = BrowseFilterSelection(category: category, selection: selection, time: activeTime)
        // The calendar has its own date range. Choosing an overview shortcut
        // there returns to a list scoped to the same project.
        return BrowseFilterPanel(category: category, sections: classifications.sections(in: category),
                                 filter: showingCalendar ? current.choosingOverview(nil) : current,
                                 accent: SuishouTheme.accent) { next in
            applyBrowseFilter(next, in: category)
        }
    }

    private func applyBrowseFilter(_ next: BrowseFilterSelection, in category: CaptureCategory) {
        detailSession.leave {
            guard selectedCategory == category, !showingSearch, !searchAll,
                  classifications.hasItem(next.selection, in: category) else { return }
            if !showingCalendar { savedRows[scrollSection] = selectedID }
            if visiting != nil {
                // Returning to 分类 must restore the board's original filters.
                boardVisit = BoardVisit(category: category, target: next.selection, time: next.time)
            } else {
                selections[category] = next.selection
                // The target may have a different remembered period. Always
                // carry over the visible choice, including an explicit 全部.
                timeByScope[category.rawValue + "/" + next.selection] = next.time
            }
            if showingCalendar, next.overview != nil {
                categoriesOpen = false
                taskView = .list
                planAnchor = nil
                filtersOpen = true
            }
            chooseFirst()
        }
    }

    private var scrollSection: String {
        [module, selection ?? "default", activeTime?.rawValue ?? "", searchAll ? "global-search" : searching ? "search" : "list"].joined(separator: "/")
    }
    private var nextTrashExpiration: Date? {
        [store.nextTrashExpiration, classifications.nextTrashExpiration].compactMap { $0 }.min()
    }

    private func expireTrash() {
        store.removeExpiredSnapshotsIfNeeded()
        classifications.removeExpiredSnapshotsIfNeeded()
    }

    private var deletedResults: [DeletedCapture] {
        store.recentlyDeleted.filter { matchesSearch($0.record, terms: searchTerms) }
    }
    private var deletedClassificationResults: [DeletedInboxClassification] {
        classifications.recentlyDeleted.filter { entry in
            searchTerms.allSatisfy { (entry.name + " " + entry.section.name + " " + entry.category.label).localizedStandardContains($0) }
        }
    }
    private var resultIDs: [UUID] {
        if showingTrash { return deletedResults.map(\.id) + deletedClassificationResults.map(\.id) }
        if selectedCategory == .task && !searching && !searchAll { return listResults.taskIDs }
        if !searching && (selectedCategory == .idea || selectedCategory == .collection) { return listResults.memoIDs }
        return listResults.ids
    }
    private var allTitle: String {
        searchAll ? "全部记录" : selectedCategory.map { classifications.title(in: $0, selection: selection) } ?? (showingTrash ? "最近删除" : "全部记录")
    }
    private var searchTerms: [String] { search.split(whereSeparator: \.isWhitespace).map(String.init) }
    private var searching: Bool { !searchTerms.isEmpty }
    private var recordOrderScope: String {
        guard !searchAll, let selectedCategory, let selection else { return "all" }
        return selectedCategory.rawValue + "/" + selection
    }
    private var scopedRecords: [Capture] {
        listIndex.scopedRecords(in: searchAll ? nil : selectedCategory, selection: selection,
                                order: recordOrderScope, model: classifications)
    }
    private var listResults: InboxListResults { results(from: listIndex) }
    private func results(from index: InboxListIndex) -> InboxListResults {
        index.list(in: searchAll ? nil : selectedCategory, selection: selection, order: recordOrderScope,
                   model: classifications, terms: searchTerms, linkRevision: linkRevision, time: activeTime,
                   matches: matchesSearch, title: previewText)
    }
    private var filtered: [Capture] { listResults.records }
    private func matchesSearch(_ record: Capture, terms: [String]) -> Bool {
        guard !terms.isEmpty else { return true }
        var fields = record.link.flatMap { cachedLinkText[$0] } ?? []
        if let topic = classifications.topicID(for: record) {
            fields.append(classifications.title(in: record.category, selection: topic))
        }
        if let audio = IdeaAudio(record: record) {
            fields.append(audio.title)
            fields.append(audio.recordedAt)
        }
        return record.matchesSearch(terms, extraFields: fields)
    }
    private var linksToSearch: Set<URL> {
        guard showingSearch else { return [] }
        if showingTrash { return Set(store.recentlyDeleted.compactMap { $0.record.link }) }
        return listIndex.links
    }
    private var collectionLinks: [URL] {
        guard selectedCategory == .collection || module == "all" || searchAll else { return [] }
        return listIndex.collectionLinks
    }
    private var selectedCollectionLink: URL? {
        guard let record = selectedRecord, record.category == .collection else { return nil }
        return record.link
    }

    private func loadLinkPreview(_ url: URL) async {
        guard cachedLinkTitles[url] == nil,
              let preview = await CollectionPreviewCache.shared.preview(for: url), !Task.isCancelled else { return }
        cachedLinkText[url] = preview.searchableFields
        cachedLinkTitles[url] = preview.title
        linkRevision &+= 1
    }

    private var workspaceContent: some View {
        GeometryReader { geometry in
            workspace(width: geometry.size.width)
                .overlay(alignment: .bottomTrailing) {
                    if !showingJournal && (usesListInsight || canOpenChat || recordDrag?.offersAI == true || codexTasks.draft != nil) {
                        aiControl(size: geometry.size)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let drag = recordDrag, !drag.choosingThread {
                        RecordDragPreview(pointer: drag.pointer, category: drag.category, title: drag.title,
                                          workspace: geometry.frame(in: .global),
                                          folder: highlightedTopic.flatMap { recordDropAreas[$0]?.frame },
                                          landing: drag.offersAI ? MacInsightLauncher.landingFrame(at: aiAnchor) : .zero,
                                          targeted: drag.target == .codex)
                    }
                }
                .onPreferenceChange(InboxRecordDropAreas.self) { areas in
                    recordDropAreas = areas
                    // Hover expansion and edge scrolling can move rows under a stationary mouse.
                    if var drag = recordDrag, !drag.choosingThread {
                        let next = target(for: drag, at: drag.pointer.point)
                        if next != drag.target {
                            drag.target = next
                            recordDrag = drag
                        }
                    }
                }
                .onPreferenceChange(InboxRecordReorderAreas.self) { recordReorderAreas = $0 }
                .onChange(of: geometry.size.width, initial: true) { _, width in
                    let initial = hostedWidth == 0
                    hostedWidth = width
                    if initial && (module == "memo" || module == "all") {
                        if module == "memo", let old = selections[.memo], old != "memo.all" { selections[.idea] = old }
                        module = CaptureCategory.idea.rawValue
                    }
                    if initial && (width >= 674 || selectedCategory == .idea) && selectedID == nil && !showingTrash && !showingCalendar && !showingJournal {
                        chooseFirst()
                    }
                }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background {
            if !showingJournal {
                InboxDeletionShortcut(undo: undoLastChange, handOffTask: handOffSelectedTask)
                    .frame(width: 0, height: 0)
            }
        }
        .task(id: classifications.undoDeletion?.id) {
            guard let notice = classifications.undoDeletion else { return }
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            classifications.dismissUndoNotice(notice)
        }
        .onChange(of: store.records.isEmpty, initial: true) { _, empty in
            if !hasRecorded && (!empty || !store.recentlyDeleted.isEmpty) { hasRecorded = true }
        }
        .onChange(of: showingTrash) { _, active in
            selectedTrash.removeAll()
            if active { expireTrash() }
        }
        .onChange(of: module) { _, _ in
            filtersOpen = false
            followsDefaultAIScope = true
            if showingAI { selectAIScope(defaultAIScope) }
        }
        .onChange(of: defaultAIScope) { _, scope in
            if showingAI && followsDefaultAIScope { selectAIScope(scope) }
        }
        .onChange(of: currentAIListScope) { _, scope in
            if showingAI, !followsDefaultAIScope, case .list = aiScope {
                selectAIScope(scope)
            }
        }
        .onChange(of: scrollSection) { _, _ in
            recordDrag = nil
            clearNoteSelection()
        }
        .onChange(of: inlineContext) { _, scope in
            if scope != inlineScope { inlineScope = nil }
            savedOutsideFilter = nil
        }
        .onChange(of: selectedID) { _, id in
            if id != continueEditingID { continueEditingID = nil }
        }
    }

    private var workspaceWithUndo: some View {
        workspaceContent
            .task(id: postponed?.id) {
                guard let id = postponed?.id else { return }
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                if postponed?.id == id { postponed = nil }
            }
            .task(id: savedOutsideFilter) {
                guard let id = savedOutsideFilter else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if savedOutsideFilter == id { savedOutsideFilter = nil }
            }
            .task(id: noteBatchToastID) {
                guard let id = noteBatchToastID else { return }
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                if noteBatchToastID == id { noteBatchToastID = nil }
            }
    }

    private var workspaceWithTrash: some View {
        workspaceWithUndo
            .task(id: nextTrashExpiration) {
                guard let deadline = nextTrashExpiration else { return }
                while deadline > Date() {
                    do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
                }
                if !Task.isCancelled { expireTrash() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in expireTrash() }
            .modifier(TrashPurgeConfirmation(request: $trashPurgeRequest, confirm: purgeTrash))
    }

    private var workspaceWithSelection: some View {
        workspaceWithTrash
        .onChange(of: recordOrderScope) { _, _ in recordDrag = nil }
        .onChange(of: search) { _, _ in
            clearNoteSelection()
            if showingTrash { selectedTrash.removeAll() }
        }
        .onChange(of: showingTrash ? resultIDs : []) { _, ids in selectedTrash.formIntersection(ids) }
        .onChange(of: listIndex.identities) { old, new in
            let previous = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
            if new.contains(where: { row in previous[row.id].map { $0 != row } ?? false }) {
                // The lazy stack can retain a realized row's old controls in long lists.
                // Rebuild the list on type changes and let the scroll anchor restore its position.
                recordListRevision += 1
            }
        }
        .foregroundStyle(SuishouTheme.ink)
        .tint(SuishouTheme.accent)
        .focusedSceneValue(\.newInboxRecord, createRecord)
        .task(id: collectionLinks) {
            for url in collectionLinks {
                guard !Task.isCancelled else { return }
                await loadLinkPreview(url)
            }
        }
        .task(id: selectedCollectionLink) {
            if let url = selectedCollectionLink { await loadLinkPreview(url) }
        }
        .task(id: linksToSearch) {
            let urls = linksToSearch
            guard !urls.isEmpty else { return }
            let cached = await CollectionPreviewCache.shared.searchFields(for: urls)
            if !Task.isCancelled, !cached.isEmpty {
                cachedLinkText.merge(cached) { _, latest in latest }
                linkRevision &+= 1
            }
        }
        .onChange(of: recordSelectionSnapshot) { before, after in
            if !noteSelection.isEmpty { noteSelection.formIntersection(after.visibleNoteIDs) }
            guard let current = after.record else {
                selectedID = nil
                return
            }
            guard let previous = before.record, previous.id == current.id, previous.category != current.category,
                  selectedCategory == previous.category, !searchAll else { return }
            if insightRequest != nil {
                selectedID = nil
                return
            }
            if previous.category == .idea, current.category == .task {
                selectNextNote(after: current.id, previous: before.visibleNoteIDs, remaining: after.visibleNoteIDs)
            } else {
                boardVisit = nil
                module = current.category.rawValue
                selections[current.category] = classifications.selection(for: current)
            }
        }
        .onChange(of: weekRequest, initial: true) { _, request in
            guard request != nil else { return }
            weekRequest = nil
            detailSession.leave {
                if selectedCategory == .task && !showingCalendar { taskListSelection = selectedID }
                endSearch()
                boardVisit = nil
                categoriesOpen = false
                module = CaptureCategory.task.rawValue
                selections[.task] = classifications.effectiveSelection(in: .task, selection: nil)
                taskView = .calendar
                calendarPeriod = .week
                calendarDay = Date()
                selectedID = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openJournalDay)) { notification in
            guard let day = notification.object as? String, JournalInput.validDay(day),
                  day <= WeChatJournalStore.dayKey(for: .now) else { return }
            detailSession.leave {
                endSearch()
                clearNoteSelection()
                categoriesOpen = false
                journalMatch = notification.userInfo?["match"] as? UUID
                journalDay = day
                journalSourceFilter = ""
                journalCategoryFilter = ""
                module = "journal"
            }
        }
        .onChange(of: inboxRequest, initial: true) { _, request in
            if let request { handleNavigation(request) }
        }
    }

    var body: some View {
        workspaceWithSelection
        .onChange(of: dockModule, initial: true) { _, value in onDockModuleChange?(value) }
        .onChange(of: taskConnection ? taskTarget : "", initial: true) { _, value in
            if recordDrag?.request != nil {
                recordDrag?.lookup?.cancel()
                recordDrag = nil
                threadRows = [:]
            }
            codexTasks.select(AITaskTarget(rawValue: value))
        }
        .onChange(of: [contentService, modelApproval]) { _, _ in
            aiChats.values.forEach { $0.cancel() }
            recall = nil
            showingAI = false
        }
        .codexTaskHandoff(codexTasks, store: store, classifications: classifications, bottomInset: aiBottomInset)
        .disabled(showingContextFlow)
        .accessibilityHidden(showingContextFlow)
        .overlay {
            if showingContextFlow {
                InlineContextFlow(store: store, clipboard: clipboardStore, documents: journalDocuments, open: { link in
                    switch link {
                    case .record(let id):
                        handleNavigation(InboxNavigationRequest(target: .record(id)))
                    case .journal(let day):
                        showingContextFlow = false
                        NotificationCenter.default.post(name: .openJournalDay, object: day)
                    }
                }) {
                    showingContextFlow = false
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
            }
        }
        .background {
            Button("连续语音对话") { openRecall(true, global: true) }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .frame(width: 0, height: 0).clipped().accessibilityHidden(true)
        }
        .sheet(item: $recall) { start in
            RecallPanel(launch: start, corpus: { recallCorpus(start) }, open: openRecallSource, close: { recall = nil },
                        pageTools: showingJournal ? nil : { recall = nil; toggleAI() })
        }
        .sheet(item: $insightRequest, onDismiss: reconcileInsightSelection) { request in
            if let folderSync {
                ContextInsightView(request: request, sync: folderSync, store: store)
            }
        }
        .sheet(item: $trashDetail) { entry in
            VStack(alignment: .leading, spacing: 12) {
                Text("最近删除").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(previewText(entry.record)).font(.headline)
                        let body = entry.record.kind == .task ? (entry.record.taskMarkdown ?? "") : entry.record.noteBody
                        if !body.isEmpty { Text(body).textSelection(.enabled) }
                        if let attachment = entry.record.attachment { AttachmentPreview(attachment: attachment) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("彻底删除", role: .destructive) { detailPurgeRequest = makeTrashPurgeRequest([entry.id]) }
                    Spacer()
                    Button("关闭") { trashDetail = nil }.keyboardShortcut(.cancelAction)
                    Button("恢复") { if store.restoreDeleted(entry.id) { trashDetail = nil } }
                }
            }.padding(18).frame(width: 440, height: 270)
                .modifier(TrashPurgeConfirmation(request: $detailPurgeRequest, confirm: purgeTrash))
        }
        .alert("收件箱", isPresented: Binding(
            get: { workspaceWarning != nil || store.errorMessage != nil || classifications.errorMessage != nil },
            set: { if !$0 { clearWorkspaceError() } }
        )) {
            Button("好", role: .cancel, action: clearWorkspaceError)
        } message: {
            Text(workspaceWarning ?? store.errorMessage ?? classifications.errorMessage ?? "")
        }
    }

    private func clearWorkspaceError() {
        workspaceWarning = nil
        store.clearError()
        classifications.clearError()
    }

    private func handleNavigation(_ request: InboxNavigationRequest) {
        inboxRequest = nil
        showingContextFlow = false
        detailSession.leave {
            endSearch()
            clearNoteSelection()
            switch request.target {
            case .journal:
                module = "journal"
                selectedID = nil
            case .all:
                if showingCalendar || showingJournal || showingTrash || (compact && selectedID != nil) {
                    searchReturn = (module, selectedID)
                    module = "all"
                    selectedID = nil
                }
                searchAll = true
                showingSearch = true
                searchFocusRequest += 1
            case .task(let id):
                guard let task = store.records.first(where: { $0.id == id && $0.category == .task }) else { return }
                boardVisit = nil
                module = CaptureCategory.task.rawValue
                let preferred = (task.completed ? InboxSmartFilter.taskCompleted : .taskAll).rawValue
                selections[.task] = classifications.hasItem(preferred, in: .task) ? preferred : classifications.selection(for: task)
                if showingCalendar { taskView = .list }
                selectedID = id
            case .record(let id):
                guard let record = store.records.first(where: { $0.id == id }) else { return }
                boardVisit = nil
                module = record.category.rawValue
                selections[record.category] = classifications.selection(for: record)
                if showingCalendar { taskView = .list }
                categoriesOpen = false
                selectedID = id
                revealRecordID = id
            }
        }
    }

    private func deletionNotice(_ message: String) -> some View {
        HStack {
            NevenActionIcon.warning.label(message)
                .foregroundStyle(SuishouTheme.overdue)
            Spacer()
            Button {
                deletionError = nil
            } label: {
                NevenActionIcon.close.image(15)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭删除失败提示")
        }
        .font(.caption)
        .padding(.horizontal, 36)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var recordContent: some View {
        if showingTrash {
            deletedRecordsList
        } else if usingTiles {
            tileList
        } else {
            // Opening 已完成 immediately should show the record even during the checkmark hold.
            let visible = completionMotion.placement.isEmpty || listResults.completionHistory
                ? listResults : results(from: listIndex.presenting(completionMotion.placement))
            if visible.records.isEmpty { emptyState }
            else { recordsList(visible) }
        }
    }

    private func workspace(width: CGFloat) -> some View {
        let inlineCategories = !showingCalendar && selectedCategory != nil && width >= 830 && categoriesVisible
        return HStack(spacing: 0) {
            moduleRail
                .padding(.top, 32)
                .frame(width: Self.railWidth)
                .background(SuishouTheme.rail, ignoresSafeAreaEdges: .vertical)
            Color.clear
                .frame(width: Self.railDividerWidth)
                .background(SuishouTheme.line, ignoresSafeAreaEdges: .vertical)
            if showingJournal {
                WeChatJournalView(documents: journalDocuments, handled: store.hasProcessed,
                                  openOriginal: { id in handleNavigation(.init(target: .record(id))) },
                                  taskTopics: classifications.topics(in: .task),
                                  createTask: { draft, title, topic, date in
                    let category = topic.flatMap { requested in
                        classifications.topics(in: .task).first { $0.id == requested }?.id
                    }
                    return store.add(title, id: draft.suggestedID ?? UUID(), kindOverride: .task, inferDueDate: false, fallbackDueDate: date,
                                     formattedBody: (title, draft.markdown), topicID: category, origin: .journalTask)?.id
                }, undoTask: { store.delete($0) }, selectedDayKey: $journalDay, sourceFilter: $journalSourceFilter,
                   categoryFilter: $journalCategoryFilter,
                   presentInsight: { insightRequest = $0 }, createRequest: journalCreateRequest,
                   draftDirectory: store.localDirectory, initialMatch: journalMatch,
                   initialSearch: journalSearchQuery, searchEverywhere: toggleGlobalSearch,
                   askRecords: { voice in openRecall(voice, global: !voice) })
                    .onDisappear { journalMatch = nil; journalSearchQuery = nil }
                    .padding(.top, 12).background(SuishouTheme.paper)
            } else if let category = selectedCategory, category == .idea || showingBoard {
                let room = width - Self.railWidth - Self.railDividerWidth
                let maximum = max(146, room - 2 * InboxColumnDivider.hitWidth - 234 - 302)
                let requested = preferredCategoryWidth > 0 ? preferredCategoryWidth : (width >= 980 ? 198 : 178)
                let column = min(max(146, requested), maximum)
                if inlineCategories {
                    classificationColumn(category)
                        .padding(.top, 12).background(SuishouTheme.sidebar)
                        .frame(width: column)
                    InboxColumnDivider(label: "调整分类栏宽度", width: column,
                                       minimum: 146, maximum: maximum, leadingBackground: SuishouTheme.sidebar) {
                        preferredCategoryWidth = $0
                    }
                }
                let contentWidth = room - (inlineCategories ? column + InboxColumnDivider.hitWidth : 0)
                if showingBoard {
                    categoryWorkspace(category: category, width: contentWidth, canDockCategories: width >= 830)
                        .padding(.top, 12).background(SuishouTheme.paper)
                } else {
                    memoWorkspace(width: contentWidth, canDockCategories: width >= 830)
                        .padding(.top, 12).background(SuishouTheme.paper)
                }
            } else if showingCalendar {
                calendarWorkspace(width: width - Self.railWidth - Self.railDividerWidth)
                    .padding(.top, 12).background(SuishouTheme.paper)
            } else {
                listWorkspace(width: width, inlineCategories: inlineCategories)
            }
        }
        .animation(reduceWorkspaceMotion ? nil : .easeInOut(duration: 0.16), value: taskView)
        .overlay(alignment: .bottom) {
            if !showingJournal, let deletionError { deletionNotice(deletionError) }
            else if !showingJournal && !hasBoardUndo && visibleCompletionUndo == nil && visibleNoteBatchUndo == nil && visiblePostponement == nil {
                if let notice = classifications.undoDeletion,
                   store.undoDeletion.map({ notice.deletedAt >= $0.deadline.addingTimeInterval(-10) }) ?? true {
                    DeletedRecordNotice(title: notice.mergeBatchID == nil ? "已删除" + notice.kind + " · " + notice.name : "已合并分类",
                                        deadline: notice.deletedAt.addingTimeInterval(10),
                                        undo: { classifications.undoClassificationDeletion(notice, store: store) },
                                        dismiss: { classifications.dismissUndoNotice(notice) })
                        .frame(maxWidth: 420).padding(12)
                } else if let notice = store.undoDeletion {
                    DeletedRecordNotice(notice: notice) { store.restoreDeleted(notice.ids) } dismiss: {
                        store.dismissUndoNotice(notice)
                    }
                    .frame(maxWidth: 420).padding(12)
                }
            }
        }
    }

    private var latestUndoDate: Date? {
        [noteBatchHistory.last?.offeredAt, store.latestUndoDate, classifications.latestUndoDate,
         postponed?.offeredAt, showingBoard ? boardUndoDate : nil].compactMap { $0 }.max()
    }

    private var hasBoardUndo: Bool {
        showingBoard && boardUndo != nil && boardUndoDate == latestUndoDate
    }

    private var visiblePostponement: TaskPostponement? {
        guard deletionError == nil, selectedCategory == .task, !showingTrash,
              let postponed, postponed.offeredAt == latestUndoDate else { return nil }
        return postponed
    }

    private var visibleCompletionUndo: TaskCompletionUndo? {
        guard deletionError == nil, !showingTrash, selectedCategory == .task || module == "all" || searchAll,
              let notice = store.undoCompletion, notice.offeredAt == latestUndoDate else { return nil }
        return notice
    }

    private var visibleNoteBatchUndo: NoteBatchUndo? {
        guard deletionError == nil, selectedCategory == .idea,
              let notice = noteBatchHistory.last,
              notice.id == noteBatchToastID, notice.offeredAt == latestUndoDate else { return nil }
        return notice
    }

    @ViewBuilder
    private var listUndoToast: some View {
        if let id = savedOutsideFilter, let record = listIndex.record(id) {
            HStack(spacing: 8) {
                Text("已保存")
                Button("查看") { detailSession.leave { showInlineDetail(record) } }.buttonStyle(.link)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule()).padding(.bottom, 12)
        } else if let notice = visibleNoteBatchUndo {
            ListUndoNotice(title: notice.title, undoLabel: "撤销批量整理", undoIdentifier: "undoNoteBatch",
                           undo: { undoNoteBatch(notice) })
                .padding(.bottom, 12)
        } else if let notice = visiblePostponement {
            ListUndoNotice(title: "已顺延 \(notice.count) 项任务", undoLabel: "撤销顺延", undoIdentifier: "undoPostponement") {
                undoPostponement(notice)
            }.padding(.bottom, 12)
        } else if let notice = visibleCompletionUndo, let task = listIndex.record(notice.taskID) {
            TaskCompletionToast(title: task.taskDisplayTitle) {
                detailSession.leave { completionMotion.undo(notice, store: store, reduceMotion: reduceWorkspaceMotion) }
            }
            .tint(SuishouTheme.accent)
            .padding(.horizontal, 10).padding(.bottom, 12)
        }
    }

    private func undoLastChange() -> Bool {
        if hasBoardUndo, let boardUndo {
            boardUndo()
            return true
        }
        let latest = latestUndoDate
        if let notice = postponed, notice.offeredAt == latest {
            undoPostponement(notice)
            return true
        }
        if let notice = noteBatchHistory.last, notice.offeredAt == latest {
            undoNoteBatch(notice)
            return true
        }
        if let classification = classifications.latestUndoDate, classification == latest {
            return classifications.undoLastDeletion(store: store)
        }
        if let notice = store.undoCompletion, notice.offeredAt == latest {
            detailSession.leave { completionMotion.undo(notice, store: store, reduceMotion: reduceWorkspaceMotion) }
            return true
        }
        return store.undoLastChange()
    }

    private func undoNoteBatch(_ notice: NoteBatchUndo) {
        detailSession.leave {
            guard noteBatchHistory.last?.id == notice.id else { return }
            let restored: Bool
            switch notice.change {
            case .conversion(let undo):
                restored = store.undoNoteConversion(undo)
            case .move(let undo):
                restored = classifications.undoNoteTopicMove(undo, records: store.records)
            }
            guard restored else { return }
            noteBatchHistory.removeLast()
            if noteBatchToastID == notice.id { noteBatchToastID = nil }
            let records = filtered
            if let selectedID, notice.ids.contains(selectedID), !records.contains(where: { $0.id == selectedID }) {
                self.selectedID = compact ? nil : records.first?.id
                if selectedResult == selectedID { selectedResult = self.selectedID }
            }
        }
    }

    private func listWorkspace(width: CGFloat, inlineCategories: Bool) -> some View {
        let narrow = width < 674
        let minimumCategoryWidth: CGFloat = 146
        let minimumListWidth: CGFloat = 234
        let minimumDetailWidth: CGFloat = 302
        let dividerCount: CGFloat = inlineCategories ? 2 : 1
        let available = width - Self.railWidth - Self.railDividerWidth
            - dividerCount * InboxColumnDivider.hitWidth - minimumDetailWidth
        let defaultCategoryWidth: CGFloat = width >= 980 ? 198 : 178
        let requestedCategoryWidth = preferredCategoryWidth > 0 ? CGFloat(preferredCategoryWidth) : defaultCategoryWidth
        let categoryWidth = inlineCategories
            ? max(minimumCategoryWidth, min(requestedCategoryWidth, available - minimumListWidth))
            : 0
        let listWidth = max(minimumListWidth, min(CGFloat(preferredListWidth), available - categoryWidth))
        let combinedWidth = categoryWidth + listWidth
        let showsList = showingTrash || !narrow || selectedRecord == nil
        return HStack(spacing: 0) {
            if inlineCategories, let category = selectedCategory {
                classificationColumn(category)
                    .padding(.top, 12).background(SuishouTheme.sidebar)
                    .frame(width: categoryWidth)
                InboxColumnDivider(label: "调整分类栏宽度", width: categoryWidth,
                                   minimum: minimumCategoryWidth, maximum: combinedWidth - minimumListWidth,
                                   leadingBackground: SuishouTheme.sidebar) {
                    preferredCategoryWidth = $0
                    preferredListWidth = combinedWidth - $0
                }
            }
            if showsList {
                VStack(alignment: .leading, spacing: 0) {
                    pageHeader(canDockCategories: width >= 830, width: narrow ? width - Self.railWidth : listWidth)
                    if showingSearch { searchField }
                    else if selectedCategory == .task { TaskAlertNotice().padding(.horizontal, RecordListInset.content) }
                    if !showingTrash && !showingSearch {
                        addRecordStrip
                    }
                    if activeNoteSelection.count > 1 { noteBatchBar }
                    recordContent.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .animation(browseAnimation, value: usingTiles)
                        .overlay(alignment: .bottom) { listUndoToast }
                }
                .padding(.top, 12)
                .frame(width: showingTrash || narrow ? nil : listWidth)
                .frame(maxWidth: showingTrash || narrow ? .infinity : nil, maxHeight: .infinity)
                .background(SuishouTheme.paper)
            }
            if !narrow && !showingTrash {
                InboxColumnDivider(label: "调整明细栏宽度", width: listWidth,
                                   minimum: minimumListWidth, maximum: available - categoryWidth) {
                    preferredListWidth = $0
                }
            }
            if !showingTrash {
                if let record = selectedRecord {
                    recordDetail(record, compact: narrow)
                        .padding(.top, 12).background(SuishouTheme.paper)
                        .overlay(alignment: .bottom) { if narrow { listUndoToast } }
                } else if !narrow {
                    emptyDetail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(SuishouTheme.paper)
                }
            }
        }
    }

    private func memoWorkspace(width: CGFloat, canDockCategories: Bool) -> some View {
        let maximum = max(150, width - InboxColumnDivider.hitWidth - (canDockCategories ? 302 : 236))
        let listWidth = min(max(150, memoListWidth), maximum)
        return VStack(spacing: 0) {
            // Keep search scope and multi-selection actions usable at the
            // minimum note column width.
            if activeNoteSelection.count > 1 { noteBatchBar }
            if showingSearch { searchField.padding(.top, 4) }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    pageHeader(canDockCategories: canDockCategories, width: listWidth)
                    if !showingSearch { addRecordStrip }
                    Group {
                        if usingTiles { tileList } else { memoList }
                    }
                        .animation(browseAnimation, value: usingTiles)
                        .overlay(alignment: .bottom) { listUndoToast }
                }
                .frame(width: listWidth)
                .frame(maxHeight: .infinity)
                .background(SuishouTheme.sidebar)
                InboxColumnDivider(label: "调整笔记列表宽度", width: listWidth,
                                   minimum: 150, maximum: maximum, leadingBackground: SuishouTheme.sidebar) {
                    memoListWidth = $0
                }
                if let record = selectedRecord {
                    recordDetail(record, compact: false)
                } else {
                    emptyDetail.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .accessibilityIdentifier("macMemoWorkspace")
    }

    private var memoGroups: [QuickMemoPeriod.Group] {
        listResults.memoGroups
    }

    private var usingTiles: Bool {
        guard !showingSearch && !searchAll else { return false }
        return browseMode == .cards || browseMode == .gallery
    }

    private var browseAnimation: Animation? {
        reduceWorkspaceMotion ? nil : .easeInOut(duration: 0.16)
    }

    private var tileList: some View {
        let groups = memoGroups
        let section = scrollSection + "/tiles"
        let notes = activeNoteSelection
        return ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8, alignment: .top)], spacing: 8) {
                    ForEach(groups) { group in
                        ForEach(group.records) { record in
                            let selected = notes.isEmpty ? selectedID == record.id : notes.contains(record.id)
                            tile(record, selected: selected).id(record.id)
                        }
                    }
                }
                .padding(.horizontal, 9).padding(.top, 6).padding(.bottom, 20)
                .background(InboxScrollAnchor(memory: scrollMemory, section: section))
            }
            .overlay { if groups.isEmpty { emptyState } }
            .onChange(of: revealRecordID, initial: true) { _, id in
                if let id { reader.scrollTo(id); revealRecordID = nil }
            }
            .onChange(of: selectedID, initial: true) { _, id in
                if let id, scrollMemory.offsets[section] == nil { reader.scrollTo(id) }
            }
        }
    }

    private func tile(_ record: Capture, selected: Bool) -> some View {
        let memo = record.category == .idea
        let preview = listIndex.preview(record.id, memo: memo) {
            if memo { return memoPreview(record) }
            let title = previewText(record)
            return (title, rowSummary(record, title: title, audio: IdeaAudio(record: record)))
        }
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return InboxHoverRow { hovered in
            Button { activateRecord(record, modifiers: NSEvent.modifierFlags) } label: {
                CaptureTile(record: record, title: preview.title, summary: preview.summary)
                    .background(selected ? SuishouTheme.accentWash : SuishouTheme.paper, in: shape)
                    .overlay {
                        if hovered && !selected { shape.fill(Color.primary.opacity(0.04)) }
                        shape.strokeBorder(selected ? SuishouTheme.accent : SuishouTheme.line, lineWidth: selected ? 1.5 : 0.5)
                    }
            }
            .buttonStyle(.plain)
            .overlay { dragSurface(record, title: preview.title, group: 0) }
        }
        .accessibilityIdentifier("macTile-" + record.id.uuidString)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .recordContextMenu(id: record.id, recordMenuActions(record), onDelete: requestDeletion)
    }

    private var memoList: some View {
        let results = listResults
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if searching {
                        memoRows(results.records)
                    } else {
                        ForEach(results.memoGroups) { group in
                            periodHeader(group.period.title, count: group.records.count)
                            if !periodFolded(group.period.title) { memoRows(group.records) }
                        }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 20)
                .background(InboxScrollAnchor(memory: scrollMemory, section: scrollSection))
            }
            .overlay { if results.records.isEmpty { emptyState } }
            .onChange(of: revealRecordID, initial: true) { _, id in
                if let id { reader.scrollTo(id); revealRecordID = nil }
            }
            .onChange(of: selectedResult) { _, id in
                if let id { reader.scrollTo(id) }
            }
            .onChange(of: selectedID, initial: true) { _, id in
                if let id, scrollMemory.offsets[scrollSection] == nil { reader.scrollTo(id) }
            }
        }
    }

    private func memoRows(_ rows: [Capture]) -> some View {
        let selectedNotes = activeNoteSelection
        let selectionID = searching ? selectedResult ?? selectedID : selectedID
        let showsFolder = searchAll || selection == InboxSmartFilter.ideaAll.rawValue ||
            selection == InboxClassificationStore.allRecordsID
        let selectedIndex = selectionID.flatMap { id in rows.firstIndex { $0.id == id } }
        let precedingID = selectedIndex.flatMap { $0 > 0 ? rows[$0 - 1].id : nil }
        return ForEach(rows) { record in
            let selected = selectedNotes.isEmpty ? selectionID == record.id : selectedNotes.contains(record.id)
            let separator = record.id != rows.last?.id && record.id != precedingID && record.id != selectionID
            memoListButton(record, selected: selected, showsFolder: showsFolder, separator: separator)
                .id(record.id)
        }
    }

    private func memoListButton(_ record: Capture, selected: Bool, showsFolder: Bool, separator: Bool) -> some View {
        let preview = listIndex.preview(record.id, memo: true) {
            memoPreview(record)
        }
        let folder: String?
        if !showsFolder { folder = nil }
        else if record.category != .idea { folder = record.category.label }
        else {
            folder = classifications.topicID(for: record).flatMap { id in
                classifications.hasItem(id, in: .idea) ? classifications.title(in: .idea, selection: id) : nil
            }
        }
        let summary = searching ? searchExcerpt(record, primary: preview.title) ?? preview.summary : preview.summary
        return InboxHoverRow { hovered in
            VStack(alignment: .leading, spacing: 0) {
                Button { activateRecord(record, modifiers: NSEvent.modifierFlags) } label: {
                    memoRow(title: preview.title, date: record.createdAt, summary: summary, folder: folder,
                            selected: selected)
                }
                .buttonStyle(.plain)
                .overlay {
                    if record.category != .task || record.canHandOffTask {
                        dragSurface(record, title: preview.title, group: 0)
                    }
                }
            }
            .background { WorkspaceRowHighlight(selected: selected, hovered: hovered) }
        }
        .overlay(alignment: .bottom) {
            if separator {
                Rectangle().fill(SuishouTheme.workspaceSeparator).frame(height: 0.5)
                    .padding(.horizontal, 10).allowsHitTesting(false)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .recordContextMenu(id: record.id, recordMenuActions(record), onDelete: requestDeletion)
    }

    private func periodFolded(_ title: String) -> Bool {
        let initiallyClosed = title == "已完成" && selection != InboxSmartFilter.taskCompleted.rawValue && activeTime != .taskCompleted
        return initiallyClosed != foldedPeriods.contains(scrollSection + "/" + title)
    }

    @ViewBuilder
    private func periodHeader(_ title: String, count: Int) -> some View {
        let folded = periodFolded(title)
        let heading = HStack(spacing: 6) {
            if !searching {
                NevenActionIcon.forward.image(14).frame(width: 12)
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .accessibilityHidden(true)
            }
            Text(title).font(SuishouTheme.sectionHeading)
                .foregroundStyle(SuishouTheme.ink)
            Spacer(minLength: 2)
            Text(String(count)).font(.system(size: 11)).monospacedDigit()
        }
        .foregroundStyle(SuishouTheme.muted)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isHeader)

        // Search keeps every matching note visible, so the heading has no disclosure control.
        if searching {
            heading
        } else {
            Button {
                let key = scrollSection + "/" + title
                withAnimation(reduceWorkspaceMotion ? nil : .easeInOut(duration: 0.18)) {
                    if !foldedPeriods.insert(key).inserted { foldedPeriods.remove(key) }
                }
            } label: { heading }
            .buttonStyle(WorkspaceControlStyle(cornerRadius: 8))
            .accessibilityValue(folded ? "已收起" : "已展开")
            .help((folded ? "展开" : "收起") + title)
        }
    }

    private func postponeMenu(_ rows: [Capture]) -> some View {
        Menu {
            Button("移到今天") { postpone(rows, offset: 0) }
            Button("移到明天") { postpone(rows, offset: 1) }
        } label: {
            Text("顺延").font(.system(size: 12, weight: .medium))
                .foregroundStyle(SuishouTheme.workspaceUpcoming)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .padding(.trailing, 12)
            .accessibilityIdentifier("macPostponeOverdue")
            .help("顺延当前列表的 \(rows.count) 条逾期任务，保留时间与重复规则")
    }

    private func postpone(_ rows: [Capture], offset: Int) {
        let revisions = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.updatedAt) })
        detailSession.leave {
            let now = Date()
            guard let date = Calendar.current.date(byAdding: .day, value: offset, to: now),
                  let receipt = store.postponeOverdue(revisions, to: date, now: now) else { return }
            postponed = receipt
            let key = scrollSection + "/" + (offset == 0 ? RecordTimeGroup.today : .tomorrow).title
            foldedPeriods.remove(key)
            if let selectedID, !resultIDs.contains(selectedID) { chooseFirst() }
        }
    }

    private func undoPostponement(_ receipt: TaskPostponement) {
        detailSession.leave {
            guard postponed?.id == receipt.id else { return }
            if store.undoPostponement(receipt) {
                foldedPeriods.remove(scrollSection + "/" + RecordTimeGroup.overdue.title)
            }
            postponed = nil
        }
    }

    private func memoRow(title: String, date: Date, summary: String?, folder: String?, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(InboxSearchMatch.highlight(title, terms: searchTerms))
                .font(.system(size: 14, weight: selected ? .medium : .regular)).lineLimit(1)
                .foregroundStyle(SuishouTheme.ink)
            HStack(spacing: 6) {
                Text(date, format: memoRowDateFormat(date)).monospacedDigit().fixedSize()
                    .foregroundStyle(RecordTimeColor.metadata)
                if let summary { Text(InboxSearchMatch.highlight(summary, terms: searchTerms)).lineLimit(1) }
            }
            .font(.system(size: 12))
            .foregroundStyle(SuishouTheme.workspaceSecondaryText)
            if let folder {
                NevenActionIcon.folder.label(folder)
                    .font(.system(size: 11)).foregroundStyle(RecordTimeColor.metadata).lineLimit(1)
            }
        }
        .padding(.horizontal, RecordListInset.insideRow).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func memoPreview(_ record: Capture) -> (String, String?) {
        let title = record.listHeading(record.noteTitle ?? record.displayTitle())
        return (title, record.listSummary(title: title))
    }

    private func memoRowDateFormat(_ date: Date) -> Date.FormatStyle {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) || calendar.isDateInYesterday(date) { return .dateTime.hour().minute() }
        return calendar.isDate(date, equalTo: .now, toGranularity: .year)
            ? .dateTime.month().day() : .dateTime.year().month().day()
    }

    private func categoryWorkspace(category: CaptureCategory, width: CGFloat, canDockCategories: Bool) -> some View {
        let results = listResults
        let topics = classifications.sections(in: category)
            .filter { $0.id != "task.importedHistory" }
            .flatMap(\.items).filter { $0.smart == nil }
        let rows: [Capture]
        if category == .task {
            // The list appends a folded completed section to 全部待办.
            // The board shows active tasks there, and finished ones in 已完成.
            rows = RecordTimeGroup.allCases.flatMap { results.taskGroups[$0] ?? [] }.filter {
                $0.archivedTaskStatus == nil && (results.completionHistory || !$0.completed)
            }
        } else {
            rows = results.memoGroups.flatMap(\.records)
        }
        return workspaceWithDetail(width: width, minimumContent: 492) { available in
            VStack(spacing: 0) {
                pageHeader(canDockCategories: canDockCategories, width: available)
                if category == .task { TaskAlertNotice().padding(.horizontal, RecordListInset.content) }
                addRecordStrip
                CategoryBoard(category: category, records: rows, topics: topics, topicID: classifications.topicID(for:),
                              selectedID: selectedID, revealID: revealRecordID,
                              title: { record in
                    if category == .task { return record.taskDisplayTitle }
                    if category == .idea, let title = record.noteTitle { return title }
                    return previewText(record)
                }, open: openRecord, openTopic: { openBoardTopic($0, in: category) }, move: moveBoardRecord,
                   onUndoChange: { date, action in
                    boardUndoDate = date
                    boardUndo = action
                })
                .id(scrollSection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("macCategoryBoard")
            }
        }
    }

    private func calendarWorkspace(width: CGFloat) -> some View {
        let results = listResults
        // A date shortcut sets the anchor, not the boundaries of the calendar.
        let allTasks = selection.flatMap(InboxSmartFilter.init(rawValue:)).map { !$0.isUnsorted } == true
        let planSelection = allTasks ? InboxSmartFilter.taskAll.rawValue : selection
        let records = listIndex.scopedRecords(in: .task, selection: planSelection,
                                              order: "task/" + (planSelection ?? "all"), model: classifications)
        return workspaceWithDetail(width: width, minimumContent: 640) { available in
            VStack(spacing: 0) {
                TaskCalendarToolbar(
                    categoryTitle: allTasks ? "全部待办" : allTitle, categoriesOpen: $categoriesOpen,
                    compact: available < 550,
                    selectedDay: $calendarDay, period: $calendarPeriod, undated: calendarPeriod == .week ? [] : records.filter { $0.dueDate == nil },
                    overdue: todaySelection ? (results.taskGroups[.overdue] ?? []) : [],
                    onOpen: openRecord, onList: { showTaskList() },
                    onCategories: isImportedHistory ? nil : { changeLayout(.categories) },
                    onSearch: toggleGlobalSearch
                ) {
                    browsePanel(.task)
                }
                addRecordStrip
                if calendarPeriod == .week {
                    WeekPlanView(store: store, records: records, selectedDay: $calendarDay,
                                 topic: { classifications.topicID(for: $0).flatMap { classifications.item($0, in: .task) } },
                                 open: openRecord, create: createCalendarTask, menuActions: recordMenuActions,
                                 requestDeletion: requestDeletion)
                } else {
                    TaskCalendarView(
                        records: records, selectedDay: $calendarDay, period: calendarPeriod,
                        topicID: classifications.topicID(for:), topicColor: { classifications.item($0, in: .task)?.appearance?.tint },
                        openTask: openRecord, createTask: createCalendarTask, menuActions: recordMenuActions,
                        requestDeletion: requestDeletion
                    )
                }
            }
            // The floating assistant sits over the editor when one is open.
            .padding(.bottom, selectedRecord == nil ? 64 : 0)
            .animation(browseAnimation, value: calendarPeriod)
        }
    }

    // Give overview layouts the full workspace until the user opens a row.
    // When both panes no longer fit, keep the editor above the board.
    private func workspaceWithDetail<Content: View>(width: CGFloat, minimumContent: CGFloat,
                                                     @ViewBuilder content: (CGFloat) -> Content) -> some View {
        let record = selectedRecord
        let detailWidth = min(380, max(310, width / 3))
        let dockDetail = width - detailWidth >= minimumContent
        let overlayOpen = record != nil && !dockDetail
        let reserved = dockDetail && record != nil ? detailWidth + 1 : 0
        return ZStack(alignment: .trailing) {
            content(width - reserved)
                .padding(.trailing, reserved)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(SuishouTheme.paper)
                .disabled(overlayOpen)
                .accessibilityHidden(overlayOpen)
            if let record {
                if overlayOpen {
                    Color.black.opacity(0.16).contentShape(Rectangle())
                        .onTapGesture { detailSession.leave { selectedID = nil } }
                        .accessibilityHidden(true)
                }
                HStack(spacing: 0) {
                    Rectangle().fill(SuishouTheme.line).frame(width: 1)
                    recordDetail(record, compact: false).frame(width: detailWidth)
                }
                .shadow(color: .black.opacity(overlayOpen ? 0.14 : 0), radius: 9, x: -2)
            }
        }
        .overlay(alignment: .bottom) { listUndoToast }
    }

    private func recordDetail(_ record: Capture, compact: Bool) -> some View {
        let close = { detailSession.leave { selectedID = nil } }
        return VStack(spacing: 0) {
            Group {
                // Use the record's type, including results opened from global search.
                if record.category == .idea {
                    MacMemoEditor(id: record.id, initialDate: record.createdAt, store: store,
                                  focusOnOpen: continueEditingID == record.id, compact: compact,
                                  convert: { target in
                        detailSession.leave { _ = store.setCategory(target, for: record.id) }
                    }, close: close)
                } else {
                    InboxDetailPane(record: record, store: store, toggleCompletion: toggleCompletion, isCompact: compact,
                                    focusOnOpen: continueEditingID == record.id,
                                    webpageTitle: record.link.flatMap { cachedLinkTitles[$0] },
                                    audioTranscriptionStatus: audioTranscription.status(for: record),
                                    retryAudioTranscription: { audioTranscription.retry(record.id) },
                                    handOffTask: handOffAction(record), close: close)
                }
            }
            .environmentObject(detailSession)
            .environment(\.recordEditorInactive, inlineScope != nil || activeNoteSelection.count > 1)
            .id(record.id)
            Divider()
            topicMenu(record)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SuishouTheme.paper)
    }

    private func topicMenu(_ record: Capture) -> some View {
        let topics = classifications.topics(in: record.category)
        let currentID = classifications.topicID(for: record)
        let current = topics.first { $0.id == currentID }
        let label = record.category.topicLabel
        let title = current?.name ?? "待分类"
        let action = record.category == .idea ? "归入主题" : "移动到分类"
        func move(to topic: String?) {
            detailSession.leave {
                guard classifications.move(record, to: topic) else { return }
                if !filtered.contains(where: { $0.id == record.id }) { chooseFirst() }
            }
        }
        return HStack {
            Menu {
                if currentID != nil { Button("移回待分类") { move(to: nil) } }
                ForEach(classifications.sections(in: record.category)) { section in
                    let custom = section.items.filter { $0.smart == nil }
                    if !custom.isEmpty {
                        Section(section.name) {
                            ForEach(custom) { topic in
                                Button {
                                    move(to: topic.id)
                                } label: {
                                    if currentID == topic.id { NevenActionIcon.check.label(topic.name) }
                                    else { Text(topic.name) }
                                }
                            }
                        }
                    }
                }
                if !topics.isEmpty { Divider() }
                Button("新建" + label + "并移入…") {
                    detailSession.leave {
                        classifications.promptForTopic(for: record)
                        if !filtered.contains(where: { $0.id == record.id }) { chooseFirst() }
                    }
                }
            } label: {
                NevenActionIcon.folder.label(title)
                    .lineLimit(1).truncationMode(.tail)
            }
            .fixedSize(horizontal: false, vertical: true)
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(WorkspaceControlStyle())
            .foregroundStyle(SuishouTheme.workspaceSecondaryText)
            .frame(maxWidth: 185, alignment: .leading)
            .accessibilityLabel(action)
            .accessibilityValue(current?.name ?? "")
            .help(action)
            Spacer(minLength: 8)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18).frame(height: 40)
    }

    private func showContextFlow() {
        detailSession.leave { showingContextFlow = true }
    }

    @AppStorage(FirstCaptureGuide.finishedKey) private var hasRecorded = false
    @AppStorage(WorkspaceConfiguration.setupHintKey) private var showSetupHint = false
    @Environment(\.openSettings) private var openSettings

    private func openCaptureSettings() {
        UserDefaults.standard.set(WorkspaceSetup.Page.capture.rawValue, forKey: WorkspaceSetup.selectionKey)
        openSettings()
    }

    @ViewBuilder private var profileActions: some View {
        NevenActionIcon.chart.button(flowTitle, action: showContextFlow)
        Divider()
        Button { quickCapture.show() } label: { NevenActionIcon.compose.label("快速记录") }
        NevenActionIcon.clipboard.button("剪贴板历史", action: openClipboardHistory)
            .accessibilityIdentifier("openClipboardHistory")
        Divider()
        Button { openSettings() } label: { NevenActionIcon.settings.label("设置…") }
            .accessibilityIdentifier("openWorkspaceSetup")
    }

    private var moduleRail: some View {
        let entries: [(id: String, label: String, module: NevenModule)] = [
            (id: "task", label: "任务", module: NevenModule.task),
            (id: "idea", label: "笔记", module: .note),
            (id: "collection", label: "收藏", module: .bookmark),
            (id: "journal", label: "日记", module: .diary)
        ]
        let defaults = entries.map(\.id)
        return VStack(spacing: 5) {
            Menu {
                profileActions
            } label: {
                BrandMark().frame(width: 30, height: 30)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) {
                        if showSetupHint { Circle().fill(.tint).frame(width: 6, height: 6).padding(3) }
                    }
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(WorkspaceControlStyle(cornerRadius: WorkspaceRailIcon.radius))
            .help("个人菜单 · 设置")
            .accessibilityLabel("个人菜单")
            .accessibilityIdentifier("contextFlow")
            .contextMenu { profileActions }
            .offset(y: 5)
            .padding(.bottom, 12)
            if let folderSync {
                MacRecordingRail(sync: folderSync) { navigate(to: "journal") }
            }
            WorkspaceModuleList(axis: .vertical, spacing: 9, order: $moduleOrder, defaults: defaults) { id in
                if let entry = entries.first(where: { $0.id == id }) {
                    railButton(entry.label, module: entry.module, active: module == id && !searchAll) { navigate(to: id) }
                        .accessibilityIdentifier(id == "journal" ? "openWeChatJournal" : "macModule-" + id)
                }
            }
            .animation(reduceWorkspaceMotion ? nil : .spring(duration: 0.27, bounce: 0.04), value: module)
            Rectangle().fill(SuishouTheme.line).frame(width: 26, height: 1).padding(.vertical, 2)
            railButton("全局搜索", symbol: "magnifyingglass", active: searchAll, action: toggleGlobalSearch)
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .accessibilityIdentifier("workspaceGlobalSearch")
            Spacer(minLength: 4)
            railButton("最近删除", symbol: "trash", active: showingTrash && !searchAll) { navigate(to: "trash") }
        }
        .padding(.top, 4).padding(.bottom, 8)
        .frame(maxHeight: .infinity)
    }

    private func railButton(_ name: String, symbol: String = "", module: NevenModule? = nil, active: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            WorkspaceRailIcon(symbol: symbol, module: module, active: active)
        }
        .buttonStyle(WorkspaceControlStyle(cornerRadius: WorkspaceRailIcon.radius)).help(name)
        .accessibilityLabel(name).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func navigate(to target: String) {
        guard target != module || showingSearch || detailSession.feedback.target != nil else { return }
        detailSession.navigate(module: target) {
            guard target != module || showingSearch else { return }
            if !searching { savedRows[scrollSection] = selectedID }
            endSearch()
            boardVisit = nil
            if target == "journal" && target != module {
                // Enter at the present. Explicit day links and search results
                // have their own route and must keep their original date.
                journalDay = DiaryBrowser.key(.now)
                journalSourceFilter = ""
                journalCategoryFilter = ""
            }
            module = target
            categoriesOpen = false
            if showingTrash { store.removeExpiredSnapshotsIfNeeded() }
            chooseFirst()
        }
    }

    private func chooseFirst() {
        if showingBoard {
            selectedID = nil
            return
        }
        // A fresh completion takes precedence over a stale scroll anchor on re-entry.
        if selectedCategory == .task, !showingCalendar, !searching, listResults.completionHistory,
           let newest = listResults.records.first {
            let date = newest.taskCompletedAt ?? newest.updatedAt
            let key = scrollSection
            if date > (lastCompletionDates[key] ?? .distantPast) {
                savedRows[key] = nil
                scrollMemory.offsets[key] = nil
                if let group = RecordTimeGroup.allCases.first(where: { listResults.taskGroups[$0] != nil }) {
                    foldedPeriods.remove(key + "/" + group.title)
                }
            }
            lastCompletionDates[key] = date
        }
        if !showingCalendar && !showingTrash && !showingJournal, let saved = savedRows[scrollSection], resultIDs.contains(saved) {
            selectedID = saved
            return
        }
        if selectedCategory == .idea {
            selectedID = resultIDs.first
        } else {
            selectedID = showingCalendar || showingTrash || showingJournal || compact ? nil : resultIDs.first
        }
    }

    private func selectNextNote(after id: UUID, previous: [UUID], remaining: [UUID]) {
        let visible = Set(remaining)
        let neighbor = previous.firstIndex(of: id).flatMap { index in
            previous.dropFirst(index + 1).first(where: visible.contains)
                ?? previous.prefix(index).last(where: visible.contains)
        }
        let next = neighbor ?? remaining.first
        selectedID = compact ? nil : next
        if searching { selectedResult = next }
    }

    private func clearNoteSelection() {
        noteSelection.removeAll()
        noteSelectionAnchor = nil
    }

    private func activateRecord(_ record: Capture, modifiers: NSEvent.ModifierFlags = []) {
        if record.category == .idea, selectedCategory == .idea, !searchAll,
           modifiers.contains(.command) || modifiers.contains(.shift) {
            let visible = visibleNoteIDs
            guard let clickedIndex = visible.firstIndex(of: record.id) else { return }
            let anchor = noteSelectionAnchor ?? selectedID
            if modifiers.contains(.shift) {
                let index = anchor.flatMap(visible.firstIndex(of:)) ?? clickedIndex
                noteSelectionAnchor = visible[index]
                noteSelection = Set(visible[min(index, clickedIndex)...max(index, clickedIndex)])
            } else {
                var ids = activeNoteSelection
                if noteSelection.isEmpty, let selectedID, visible.contains(selectedID) { ids.insert(selectedID) }
                if ids.remove(record.id) == nil { ids.insert(record.id) }
                noteSelectionAnchor = record.id
                noteSelection = ids
            }
            if !compact, !noteSelection.contains(selectedID ?? record.id) {
                let next = noteSelection.contains(record.id) ? record.id : visible.first(where: noteSelection.contains)
                detailSession.leave { selectedID = next }
            }
            selectedResult = nil
            return
        }
        clearNoteSelection()
        if searching { selectedResult = record.id }
        openRecord(record)
    }

    private var noteBatchBar: some View {
        let count = activeNoteSelection.count
        return HStack(spacing: 9) {
            Text("已选 \(count) 条").monospacedDigit().foregroundStyle(SuishouTheme.muted)
                .accessibilityIdentifier("noteBatchCount")
            Spacer(minLength: 0)
            Button("转为任务") { organizeNotes(moveTo: nil) }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("noteBatchConvert")
            Menu("归入主题") {
                let topics = classifications.topics(in: .idea)
                if selection != InboxSmartFilter.ideaUnsorted.rawValue && !topics.isEmpty {
                    Button("移回待分类") { organizeNotes(moveTo: InboxSmartFilter.ideaUnsorted.rawValue) }
                    Divider()
                }
                if topics.isEmpty { Text("还没有主题") }
                ForEach(topics) { topic in
                    Button(topic.name) { organizeNotes(moveTo: topic.id) }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("noteBatchMove")
            Button(action: clearNoteSelection) {
                NevenActionIcon.close.image(14).frame(width: 18, height: 19)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消多选")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, RecordListInset.content)
        .padding(.bottom, 7)
    }

    private func organizeNotes(moveTo topicID: String?) {
        let ids = activeNoteSelection
        guard ids.count > 1 else { return }
        detailSession.leave {
            let previous = visibleNoteIDs
            guard ids.isSubset(of: Set(previous)) else { return }
            let change: NoteBatchUndo.Change
            if let topicID {
                let destination = topicID == InboxSmartFilter.ideaUnsorted.rawValue ? nil : topicID
                guard let undo = classifications.moveNotes(ids, to: destination) else { return }
                change = .move(undo)
            } else {
                guard let undo = store.convertNotesToTasks(ids) else { return }
                change = .conversion(undo)
            }
            let notice = NoteBatchUndo(change: change)
            noteBatchHistory.append(notice)
            noteBatchToastID = notice.id
            NSApp.keyWindow?.makeFirstResponder(nil)
            clearNoteSelection()
            let remaining = visibleNoteIDs
            if selectedID.map(remaining.contains) != true, let last = previous.last(where: ids.contains) {
                selectNextNote(after: last, previous: previous, remaining: remaining)
            }
        }
    }

    private func openBoardTopic(_ topic: String?, in category: CaptureCategory) {
        let target = topic ?? InboxSmartFilter.allCases.first { $0.category == category && $0.isUnsorted }?.rawValue
        guard let target else { return }
        detailSession.leave {
            guard showingBoard, selectedCategory == category, classifications.hasItem(target, in: category) else { return }
            let time = activeTime ?? selection.flatMap(InboxSmartFilter.init(rawValue:))
            let options = InboxSmartFilter.timeOptions(for: category, selection: target)
            boardVisit = BoardVisit(category: category, target: target, time: options.first { $0 == time })
            revealRecordID = nil
            chooseFirst()
        }
    }

    private func moveBoardRecord(_ snapshot: Capture, from source: String?, to target: String?) -> Bool {
        guard showingBoard, selectedCategory == snapshot.category,
              let current = listIndex.record(snapshot.id), current.category == snapshot.category,
              current.archivedTaskStatus == nil, classifications.topicID(for: current) == source,
              classifications.moveOnBoard(current, from: source, to: target) else { return false }
        // Only membership changes. Don't interrupt a draft in a visible
        // editor. When a move removes that row from this filter, save first.
        if selectedID == current.id, !filtered.contains(where: { $0.id == current.id }) {
            detailSession.leave { if selectedID == current.id { selectedID = nil } }
        }
        return true
    }

    private func changeLayout(_ next: BrowseMode) {
        guard let category = selectedCategory else { return }
        detailSession.leave {
            guard category == selectedCategory, !showingSearch else { return }
            let wasBoard = showingBoard
            if let visiting, next != .categories {
                selections[category] = visiting.target
                timeByScope[recordOrderScope] = visiting.time
            }
            boardVisit = nil
            categoriesOpen = false
            if next == .categories {
                if !showingCalendar, let selectedID { savedRows[scrollSection] = selectedID }
                clearNoteSelection()
                selectedID = nil
                revealRecordID = nil
            }
            switch category {
            case .task:
                if next == .week || next == .month {
                    if planAnchor != scrollSection {
                        let filter = activeTime ?? selection.flatMap(InboxSmartFilter.init(rawValue:))
                        if filter == .taskTomorrow {
                            calendarDay = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                        } else if filter == .taskToday || filter == .taskNextSeven { calendarDay = Date() }
                        planAnchor = scrollSection
                    }
                    calendarPeriod = next == .week ? .week : .month
                    taskListSelection = selectedID
                    selectedID = nil
                    taskView = .calendar
                    return
                }
                taskView = next == .categories ? .categories : .list
            case .idea:
                noteCategories = next == .categories
                if !noteCategories { noteCards = next == .cards }
            case .collection: collectionLayout[selection.flatMap(InboxSmartFilter.init(rawValue:))] = next
            case .memo: break
            }
            if wasBoard, selectedID == nil { chooseFirst() }
        }
    }

    private func showTaskList() {
        detailSession.leave {
            categoriesOpen = false
            taskView = .list
            if !compact, let id = taskListSelection {
                let records = filtered
                selectedID = records.contains(where: { $0.id == id }) ? id : records.first?.id
            } else {
                selectedID = nil
            }
        }
    }

    private func classificationColumn(_ category: CaptureCategory) -> some View {
        InboxClassificationSidebar(model: classifications, feedback: detailSession.feedback, category: category, records: store.records,
                                  counts: listIndex.counts(in: category, model: classifications),
                                  selection: Binding(get: { visiting?.target ?? selections[category] }, set: { target in
            let previous = selections[category] ?? InboxSmartFilter.initial(for: category).rawValue
            let removedFilter = previous != InboxClassificationStore.allRecordsID && !classifications.hasItem(previous, in: category)
            categoriesOpen = false
            detailSession.navigate(module: category.rawValue, selection: target) {
                selectClassification(target, in: category, replacingRemovedFilter: removedFilter)
            }
        }), deleteItem: { item, contents in
            detailSession.leave {
                let wasActive = selection == item.id
                let deleted: Bool
                if let contents {
                    deleted = classifications.deleteItemAndRecords(item.id, in: category, confirmedIDs: contents, store: store)
                } else {
                    deleted = classifications.deleteItem(item.id, in: category)
                }
                if deleted && wasActive {
                    categoriesOpen = false
                    selectClassification(classifications.effectiveSelection(in: category, selection: nil),
                                         in: category, replacingRemovedFilter: true)
                }
            }
        }, recordDropTarget: highlightedTopic,
           recordPointer: recordDrag?.category == category ? recordDrag?.pointer : nil)
        .background(SuishouTheme.sidebar)
    }

    private func selectClassification(_ target: String?, in category: CaptureCategory, replacingRemovedFilter: Bool) {
        if !searching { savedRows[scrollSection] = selectedID }
        endSearch()
        boardVisit = nil
        selections[category] = target
        if showingCalendar {
            if let target, let filter = InboxSmartFilter(rawValue: target),
               [.taskCompleted, .taskUndated, .taskOverdue].contains(filter) {
                taskView = .list
                chooseFirst()
                return
            }
            if target == InboxSmartFilter.taskTomorrow.rawValue { calendarDay = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date() }
            if target == InboxSmartFilter.taskToday.rawValue || target == InboxSmartFilter.taskNextSeven.rawValue {
                calendarDay = Date()
            }
            selectedID = nil
        } else if !replacingRemovedFilter || selectedRecord.map({ classifications.includes($0, in: category, selection: target) }) != true {
            chooseFirst()
        }
    }

    private func moveDraggedRecord(_ id: UUID, to topic: String, in category: CaptureCategory) {
        detailSession.leave {
            let destination = InboxSmartFilter(rawValue: topic)?.isUnsorted == true ? nil : topic
            guard selectedCategory == category,
                  let record = store.records.first(where: { $0.id == id && $0.category == category }),
                  classifications.topicID(for: record) != destination,
                  classifications.move(record, to: destination) else { return }
            // Keep the source list open so several records can be filed in succession.
            if (selectedID == id || selectedResult == id), !filtered.contains(where: { $0.id == id }) {
                if selectedResult == id { selectedResult = nil }
                if selectedID == id { chooseFirst() }
            }
        }
    }

    private var highlightedTopic: String? {
        if case .topic(let topic) = recordDrag?.target { return topic }
        return nil
    }

    private var highlightedInsertion: InboxRecordInsertion? {
        if case .insertion(let insertion) = recordDrag?.target { return insertion }
        return nil
    }

    private func target(for drag: RecordDrag, at point: CGPoint) -> DragTarget {
        if drag.choosingThread {
            // Never let a gap, header or loading row fall through to a list
            // reorder or send to the task's previously bound conversation.
            if let row = threadRows.first(where: { $0.value.contains(point) }) {
                return .thread(row.key)
            }
            let panel = CodexThreadPanel.frame(at: aiAnchor, count: threadRows.count)
            if panel.contains(point), point.y >= panel.maxY - CodexThreadPanel.footer {
                if drag.request?.target == .workBuddy { return .thread(BuddyDesktop.newChat) }
                return point.x < panel.midX ? .thread(CodexDestination(threadID: nil, title: "新建对话", directory: "")) : .codex
            }
            return .none
        }
        if drag.offersAI, codexTasks.draft != nil, !draftFrame.isEmpty, draftFrame.contains(point) { return .currentDraft }
        if drag.offersAI, MacInsightLauncher.accepts(point, at: aiAnchor) { return .codex }
        if let topic = InboxRecordDropAreas.target(at: point, category: drag.category, in: recordDropAreas) {
            return .topic(topic)
        }
        // A chronological view must not show an insertion target or mutate project order.
        if drag.category != .task || !listResults.completionHistory,
           let insertion = InboxRecordReorderAreas.insertion(at: point, excluding: drag.id,
                                                             group: drag.group, in: recordReorderAreas) {
            return .insertion(insertion)
        }
        return .none
    }

    private func dragSurface(_ record: Capture, title: @autoclosure @escaping () -> String, group: Int) -> some View {
        GeometryReader { geometry in
            InboxRecordDragSurface(origin: geometry.frame(in: .global).origin,
                                   activate: { activateRecord(record, modifiers: $0) }, drag: { start, point, first in
                if first {
                    let request = codexTasks.preview(record, classifications: classifications)
                    let selection = record.category == .idea ? activeNoteSelection : []
                    let batch = selection.count > 1 && selection.contains(record.id) ? selection : []
                    recordDrag = RecordDrag(id: record.id, category: record.category,
                                            title: batch.isEmpty ? title() : "\(batch.count) 条笔记",
                                            selectedNotes: batch, group: group, request: request)
                }
                guard var drag = recordDrag, drag.id == record.id else { return }
                drag.pointer.point = point
                // In a single column, a vertical reorder can cross the expanded
                // pill. Require a deliberate move right or entry into the AI button.
                if drag.request != nil && (!compact || point.x - start.x > 24 || aiAnchor.contains(point)) {
                    drag.offersAI = true
                }
                if drag.offersAI, let request = drag.request, (request.target == .workBuddy || request.target == .codex), !aiAnchor.isEmpty {
                    let near = MacInsightLauncher.landingFrame(at: aiAnchor).insetBy(dx: -10, dy: 0)
                    // Begin the local metadata query on approach, not on every
                    // classification drag. Keep the same ordering until mouse-up.
                    if request.target == .workBuddy, drag.lookup == nil {
                        drag.lookup = Task.detached(priority: .userInitiated) {
                            guard let items = BuddyDesktop.recent() else { return nil }
                            return BuddyDesktop.ranked(items, topic: request.topic, category: request.categoryName, title: request.record.taskDisplayTitle)
                        }
                    } else if let client = codexTasks.client, drag.lookup == nil, near.contains(point) ||
                        (point.x > start.x + 30 && near.insetBy(dx: -155, dy: -160).contains(point)) {
                        drag.lookup = Task.detached(priority: .userInitiated) { [client,
                                prior = request.prior] in
                            guard !Task.isCancelled, let choices = try? client.choices(search: "") else { return nil }
                            return CodexDropHistory.ranked(choices, prior: prior)
                        }
                    }
                    let region = CodexThreadPanel.frame(at: aiAnchor, count: CodexDropHistory.limit)
                    drag.choosingThread = near.contains(point) ||
                        (drag.choosingThread && region.insetBy(dx: -14, dy: -14).contains(point))
                }
                if drag.choosingThread != recordDrag?.choosingThread { threadRows = [:] }
                let next = target(for: drag, at: point)
                guard next != drag.target || drag.offersAI != recordDrag?.offersAI ||
                      drag.choosingThread != recordDrag?.choosingThread || drag.lookup != recordDrag?.lookup else { return }
                drag.target = next
                recordDrag = drag
            }, finish: { finishRecordDrag(record.id, at: $0) })
            .accessibilityHidden(true)
        }
    }

    private func finishRecordDrag(_ id: UUID, at point: CGPoint?) {
        guard let drag = recordDrag, drag.id == id else { return }
        drag.lookup?.cancel()
        defer { threadRows = [:] }
        recordDrag = nil
        guard let point else { return }
        let final = target(for: drag, at: point)
        switch final {
        case .codex, .thread, .currentDraft:
            guard drag.target == final, let request = drag.request else { return }
            let destination: CodexDestination?
            if case .thread(let item) = final { destination = item }
            else if final == .currentDraft { destination = codexTasks.draft?.destination }
            else { destination = nil }
            detailSession.flushRecord(id) { saved in
                guard saved else { return }
                showingAI = false
                if !codexTasks.drop(request, into: destination, store: store, classifications: classifications, additional: drag.selectedNotes) {
                    workspaceWarning = "内容或目标已变化，请稍后重新拖动。"
                }
            }
        case .topic(let topic):
            if drag.selectedNotes.isEmpty {
                moveDraggedRecord(id, to: topic, in: drag.category)
            } else if drag.selectedNotes == activeNoteSelection {
                organizeNotes(moveTo: topic)
            }
        case .insertion(let insertion):
            classifications.reorderRecord(id, at: insertion, in: recordOrderScope, records: scopedRecords)
        case .none: break
        }
    }

    private var aiModuleScope: WorkspaceAIScope {
        if let selectedCategory { return .module(selectedCategory) }
        return showingTrash ? .trash : .all
    }

    private var currentAIListScope: WorkspaceAIScope {
        if showingTrash { return .trash }
        return .list(searchAll ? nil : selectedCategory, classificationID: searchAll ? nil : selection,
                     query: searchTerms.joined(separator: " "), time: activeTime?.title)
    }

    private var aiNoteSelection: WorkspaceAIScope? {
        let ids = activeNoteSelection
        return ids.count > 1 ? .noteSelection(ids) : nil
    }

    private var defaultAIScope: WorkspaceAIScope { aiNoteSelection ?? currentAIListScope }

    private func aiList(for scope: WorkspaceAIScope) -> [Capture]? {
        if case .list = scope { return scope == currentAIListScope ? filtered : nil }
        return []
    }

    private func selectAIScope(_ scope: WorkspaceAIScope, carryDraft: Bool = false) {
        guard scope != aiScope || aiChats[scope] == nil else { return }
        let next = aiChats[scope] ?? WorkspaceAIChat(scope: scope)
        if carryDraft, next.input.isEmpty, let previous = aiChats[aiScope], previous.progress == nil {
            next.input = previous.input
            previous.input = ""
        }
        aiChats[scope] = next
        aiScope = scope
    }

    private func aiScopeTitle(for scope: WorkspaceAIScope) -> String? {
        if case let .selected(category, id) = scope {
            guard let record = store.records.first(where: { $0.id == id && $0.category == category }) else { return nil }
            return category.label + " / " + previewText(record)
        }
        guard let title = scope.title(in: classifications) else { return nil }
        switch scope {
        case .list, .noteSelection:
            guard let list = aiList(for: scope),
                  let records = scope.records(from: store.records, list: list, in: classifications) else { return nil }
            return title + " · \(records.count) 条"
        default:
            return title
        }
    }

    private var insightFilter: InboxSmartFilter? {
        let base = selection.flatMap(InboxSmartFilter.init(rawValue:))
        if base?.isUnsorted == true { return base }
        return activeTime ?? base
    }

    private var usesListInsight: Bool {
        folderSync != nil && selectedCategory != nil && !searchAll && !showingCalendar
    }

    private func previewDescriptor(for scope: WorkspaceAIScope) -> ContextInsightRequest? {
        guard folderSync != nil, let category = scope.category else { return nil }
        let filter: InboxSmartFilter?
        switch scope {
        case .list:
            guard usesListInsight, scope == currentAIListScope else { return nil }
            filter = insightFilter
        case .noteSelection:
            filter = insightFilter
        case .classification(_, let id):
            filter = InboxSmartFilter(rawValue: id)
        case .module, .section:
            filter = nil
        default: return nil
        }
        guard let title = scope.title(in: classifications) else { return nil }
        return .init(title: title, category: category, filter: filter, records: [])
    }

    private func launchInsight(for scope: WorkspaceAIScope) {
        detailSession.leave {
            guard scope == aiScope, let descriptor = previewDescriptor(for: scope),
                  let category = descriptor.category, let list = aiList(for: scope),
                  let records = scope.records(from: store.records, list: list, in: classifications) else { return }
            insightRequest = ContextInsightRequest(title: descriptor.title, category: category, filter: descriptor.filter,
                                                   records: descriptor.filter == .taskAll ? records.filter { !$0.completed } : records)
        }
    }

    private func reconcileInsightSelection() {
        guard !showingJournal, !showingTrash, let selectedID,
              !resultIDs.contains(selectedID) else { return }
        chooseFirst()
    }

    private var recallPageKey: String {
        showingJournal ? "journal/" + journalDay : scrollSection + "/" + search
    }

    private func recallCorpus(_ start: RecallLaunch) -> RecallCorpus {
        let catalog = folderSync?.insightCatalog ?? classifications.browseCatalog
        let focus: RecallFocus
        if showingTrash || start.pageKey != recallPageKey {
            // A changed or deleted classification must not silently widen a question.
            focus = .init()
        } else if showingJournal {
            let lines = catalog.diary?[journalDay] ?? []
            focus = .init(title: "日记 " + journalDay, ids: Set(lines.map(\.id)), kind: .diary)
        } else {
            let pendingOnly = !searchAll && insightFilter == .taskAll
            let ids = Set(filtered.lazy.filter { !pendingOnly || !$0.completed }.map(\.id))
            focus = .init(title: listHeading, ids: ids, selectedID: start.selectedID.flatMap { ids.contains($0) ? $0 : nil },
                          kind: start.kind)
        }
        return RecallCorpus(records: store.records, catalog: catalog, pending: [], focus: focus)
    }

    private func primaryAI() {
        // Preserve direct access to empty-state examples, filing and private tools.
        if showingTrash || filtered.isEmpty || insightFilter?.isUnsorted == true || aiNoteSelection != nil {
            toggleAI()
        } else {
            openRecall(false)
        }
    }

    private func openRecall(_ voice: Bool, global: Bool = false) {
        guard recall == nil, recordDrag == nil else { return }
        detailSession.leave {
            showingAI = false
            // A wide list automatically selects its first row. That alone
            // should never limit a category question to one record.
            let id = showingJournal || showingTrash ? nil : selectedRecord?.id
            let detail = id != nil && (compact || showingBoard || showingCalendar)
            let page = showingJournal ? "日记 " + journalDay : listHeading
            let kind: RecallSource.Kind? = showingJournal ? .diary : searchAll ? nil : selectedCategory.map(RecallSource.Kind.init)
            let hasPage = !showingTrash && (showingJournal || searching || (!searchAll && selectedCategory != nil))
            let initial: RecallScope = global || !hasPage
                ? .all : detail ? .selection : .page
            recall = RecallLaunch(voice: voice, selectedID: id, pageTitle: hasPage ? page : nil,
                                  pageKey: recallPageKey, kind: kind, initialScope: initial)
        }
    }

    private func openRecallSource(_ source: RecallSource) {
        recall = nil
        if source.kind == .diary {
            NotificationCenter.default.post(name: .openJournalDay, object: source.day, userInfo: ["match": source.id])
        } else {
            handleNavigation(.init(target: .record(source.id)))
        }
    }

    private func toggleAI() {
        guard canOpenChat else { return }
        if !showingAI {
            followsDefaultAIScope = true
            selectAIScope(defaultAIScope)
        }
        withAnimation(reduceWorkspaceMotion ? nil : .easeOut(duration: 0.16)) { showingAI.toggle() }
    }

    private var aiBottomInset: CGFloat { selectedRecord == nil ? (showingCalendar ? 12 : 16) : 56 }

    @ViewBuilder
    private var threadPanel: some View {
        if let drag = recordDrag, drag.choosingThread, let request = drag.request, let lookup = drag.lookup {
            let selected: CodexDestination? = {
                if case .thread(let item) = drag.target { return item }
                return nil
            }()
            CodexThreadPanel(request: request, lookup: lookup, selected: selected, overMore: drag.target == .codex)
                .onPreferenceChange(CodexDropRows.self) { frames in
                    guard recordDrag?.request?.id == request.id, recordDrag?.choosingThread == true else { return }
                    threadRows = frames
                }
                .id(request.id)
                .transition(reduceWorkspaceMotion ? .opacity : .scale(scale: 0.91, anchor: .bottomTrailing).combined(with: .opacity))
        }
    }

    private func aiControl(size: CGSize) -> some View {
        let offer = recordDrag?.offersAI == true ? recordDrag?.request.map(CodexDropLabel.init) : nil
        let showChat = showingAI && offer == nil && codexTasks.request == nil
        return ZStack(alignment: .bottomTrailing) {
            if showingAI, let chat = aiChats[aiScope] {
                let activeScope = aiScope
                let activeModule = aiModuleScope
                let sections = activeModule.category.map { classifications.sections(in: $0) } ?? []
                let currentRecord = selectedRecord.flatMap { record -> WorkspaceAIScope? in
                    guard !showingTrash, activeModule.category.map({ $0 == record.category }) != false else { return nil }
                    return .selected(record.category, record.id)
                }
                WorkspaceAIPanel(chat: chat, scope: activeScope, scopeTitle: aiScopeTitle(for: activeScope),
                                 module: activeModule, sections: sections, currentRecord: currentRecord,
                                 currentList: currentAIListScope, noteSelection: aiNoteSelection,
                                 selectScope: { scope in
                    followsDefaultAIScope = scope == defaultAIScope
                    selectAIScope(scope, carryDraft: true)
                },
                                 expanded: $expandedAI, availableHeight: max(240, size.height - 52),
                                 preview: previewDescriptor(for: activeScope),
                                 suggestionRecords: {
                    aiList(for: activeScope).flatMap {
                        activeScope.records(from: store.records, list: $0, in: classifications)
                    } ?? []
                }, auxiliaryCount: activeScope == .clipboard ? clipboardStore.entries.count :
                    activeScope == .trash ? store.recentlyDeleted.count : nil,
                                 launchPreview: { launchInsight(for: activeScope) },
                                 close: { showingAI = false }, send: { shortcut in
                    detailSession.leave {
                        guard activeScope == aiScope, let list = aiList(for: activeScope) else { return }
                        chat.send(store: store, classifications: classifications, clipboard: clipboardStore, list: list, shortcut: shortcut)
                    }
                }, apply: {
                    detailSession.leave {
                        chat.apply(store: store, classifications: classifications, clipboard: clipboardStore)
                    }
                }, previewCleanup: {
                    detailSession.leave { chat.previewCleanup(store: store, classifications: classifications) }
                }, applyCleanup: {
                    detailSession.leave { chat.applyCleanup(store: store, classifications: classifications) }
                }, undoCleanup: {
                    detailSession.leave { chat.undoCleanup(store: store, classifications: classifications) }
                }, openReference: openAIReference, askAll: { openRecall(false, global: true) })
                .frame(width: min(expandedAI ? 680 : 424, max(280, size.width - Self.railWidth - 28)))
                .animation(reduceWorkspaceMotion ? nil : .easeInOut(duration: 0.18), value: expandedAI)
                .transition(reduceWorkspaceMotion ? .opacity : .scale(scale: 0.96, anchor: .bottomTrailing).combined(with: .opacity))
                .id(activeScope)
                .opacity(showChat ? 1 : 0)
                .allowsHitTesting(showChat)
                .accessibilityHidden(!showChat)
            }
            if codexTasks.draft != nil && !showChat && recordDrag?.choosingThread != true && codexTasks.request == nil {
                AgentDraftPanel(handoff: codexTasks)
                    .overlay {
                        if recordDrag?.target == .currentDraft {
                            RoundedRectangle(cornerRadius: 18).fill(Color.accentColor.opacity(0.09))
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { draftFrame = $0 }
                    .onDisappear { draftFrame = .zero }
                    .padding(.bottom, aiBottomInset + 48)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            MacInsightLauncher(hint: codexTasks.isEnabled ? "拖入笔记、任务或收藏，编辑后再发送" : "打开 括号清单 AI 对话",
                               action: primaryAI, drop: offer, targeted: recordDrag?.target == .codex,
                               chat: showChat ? nil : aiChats[defaultAIScope],
                               followsPointer: !showChat && recordDrag == nil, talk: { openRecall(true) })
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { aiAnchor = $0 }
                .opacity(showChat || recordDrag?.choosingThread == true ? 0 : 1)
                .allowsHitTesting(!showChat)
                .accessibilityHidden(showChat)
                .overlay(alignment: .bottomTrailing) { threadPanel }
                .animation(reduceWorkspaceMotion ? nil : .spring(duration: 0.2, bounce: 0.08),
                           value: recordDrag?.choosingThread == true)
                .padding(.bottom, aiBottomInset - 12)
        }
        .padding(.trailing, 14)
        .padding(.bottom, 12)
    }

    private func openAIReference(_ item: WorkspaceAIItem) {
        detailSession.leave {
            showingAI = false
            if item.category == "clipboard" {
                openClipboardHistory()
            } else if let record = store.records.first(where: { $0.id == item.id }) {
                endSearch()
                boardVisit = nil
                module = record.category.rawValue
                selections[record.category] = InboxClassificationStore.allRecordsID
                if showingCalendar { taskView = .list }
                selectedID = record.id
            } else if let deletion = store.recentlyDeleted.first(where: { $0.id == item.id }) {
                trashDetail = deletion
            }
        }
    }

    private var listHeading: String {
        searching ? "搜索结果" : (activeTime.map { $0.title + " · " } ?? "") + allTitle
    }

    private var listSearchButton: some View {
        WorkspaceSearchButton(label: showingTrash ? "搜索最近删除" : "搜索全部记录", active: showingSearch) {
            if !showingTrash && !showingSearch {
                toggleGlobalSearch()
            } else {
                detailSession.leave {
                    showingSearch = true
                    searchFocusRequest += 1
                }
            }
        }
    }

    @ViewBuilder private func viewControls(compact: Bool) -> some View {
        switch selectedCategory {
        case .task:
            BrowseSwitcher(modes: isImportedHistory ? [.list, .week, .month] : [.list, .week, .month, .categories],
                           current: browseMode, compact: compact, select: changeLayout)
        case .idea:
            BrowseSwitcher(modes: [.list, .cards, .categories], current: browseMode, compact: compact, select: changeLayout)
        case .collection:
            BrowseSwitcher(modes: [.list, .gallery, .categories], current: browseMode, compact: compact, select: changeLayout)
        default: EmptyView()
        }
    }

    private func pageHeader(canDockCategories: Bool, width: CGFloat) -> some View {
        let visible = selectedCategory != nil && !showingSearch && !searchAll
        let wrapped = width < (selectedCategory == .task ? 304 : 258)
        return VStack(spacing: 0) {
            headerLine(canDockCategories: canDockCategories, inline: visible && !wrapped,
                       compact: width < (selectedCategory == .task ? 382 : 335))
            if visible && wrapped {
                viewControls(compact: false).padding(.bottom, 6)
            }
        }
    }

    private func headerLine(canDockCategories: Bool, inline: Bool, compact: Bool) -> some View {
        // Leave room for the title even when view controls wrap below it.
        let tight = compact && (selectedCategory == .idea || selectedCategory == .collection)
        return HStack(spacing: tight ? 2 : NevenActionIcon.spacing) {
            if let category = selectedCategory {
                let toggleTitle = canDockCategories && categoriesVisible ? "收起分类栏" : "显示分类栏"
                Button {
                    if canDockCategories { categoriesVisible.toggle() }
                    else { categoriesOpen.toggle() }
                } label: {
                    NevenActionIcon.sidebar.control()
                }
                    .keyboardShortcut("s", modifiers: [.command, .control])
                    .help(toggleTitle).accessibilityLabel(toggleTitle)
                    .popover(isPresented: $categoriesOpen) {
                        // Bookmarks have a media-type section above custom folders.
                        let available = (NSScreen.main?.visibleFrame.height ?? 800) - 100
                        classificationColumn(category)
                            .frame(width: 205, height: min(max(300, available), category == .collection ? 620 : 520))
                            .scrollIndicators(.visible)
                    }
            }
            VStack(alignment: .leading, spacing: 1) {
                let heading = Text(listHeading).font(SuishouTheme.listHeading)
                    .foregroundStyle(SuishouTheme.ink)
                    .lineLimit(1).help(listHeading).accessibilityAddTraits(.isHeader)
                if let category = selectedCategory, CaptureCategory.filingDestinations.contains(category),
                   !showingSearch, !searchAll {
                    Button { filtersOpen.toggle() } label: {
                        HStack(spacing: tight ? 2 : 4) {
                            heading.minimumScaleFactor(tight ? 0.85 : 1)
                            NevenActionIcon.down.image(12)
                        }.frame(minHeight: 28).contentShape(Rectangle())
                    }
                    .help("筛选\(category.label)速览和分类").accessibilityLabel(listHeading)
                    .popover(isPresented: $filtersOpen, arrowEdge: .bottom) { browsePanel(category) }
                    .accessibilityIdentifier("inboxPageHeading")
                } else {
                    heading.accessibilityIdentifier("inboxPageHeading")
                }
            }
            if selectedCategory == .idea, !compact, selection != InboxSmartFilter.ideaUnsorted.rawValue || searching || searchAll {
                ViewThatFits(in: .horizontal) {
                    Text("\(filtered.count)").font(.system(size: 11)).monospacedDigit().fixedSize()
                        .foregroundStyle(RecordTimeColor.metadata)
                        .accessibilityLabel(searching || searchAll ? "\(filtered.count) 条结果" : "\(filtered.count) 条笔记")
                    Color.clear.frame(width: 0, height: 0)
                }.layoutPriority(-1)
            }
            if showingTrash && !searching {
                Text("保留 \(TrashRetention.days) 天，到期自动清理")
                    .font(.system(size: 12)).foregroundStyle(SuishouTheme.muted)
                    .lineLimit(1).padding(.leading, 4)
            }
            Spacer(minLength: 2)
            if inline { viewControls(compact: compact).fixedSize() }
            listSearchButton
        }
        .buttonStyle(WorkspaceControlStyle())
        .font(.system(size: 14))
        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
        .padding(.horizontal, tight ? 8 : 12).frame(height: 44)
    }

    private struct InlineScope: Hashable {
        let category: CaptureCategory
        let topic: String?
        let date: Date?
        let undated: Bool
        let section: String
        let calendar: Bool
    }

    private var inlineContext: InlineScope? {
        guard let category = selectedCategory?.unified, !showingSearch else { return nil }
        let filter = activeTime?.rawValue ?? selection
        var date: Date?
        if showingCalendar {
            date = Calendar.current.startOfDay(for: calendarDay)
        } else if category == .task {
            let today = Calendar.current.startOfDay(for: Date())
            if filter == InboxSmartFilter.taskToday.rawValue { date = today }
            if filter == InboxSmartFilter.taskTomorrow.rawValue || filter == InboxSmartFilter.taskNextSeven.rawValue {
                date = Calendar.current.date(byAdding: .day, value: 1, to: today)
            }
        }
        let topic = classifications.selectedTopic(in: category, selection: selection)
        let undated = !showingCalendar && filter == InboxSmartFilter.taskUndated.rawValue
        return InlineScope(category: category, topic: topic, date: date, undated: undated,
                           section: scrollSection, calendar: showingCalendar)
    }

    @ViewBuilder
    private var addRecordStrip: some View {
        if let scope = inlineContext {
            let controller = quickCapture.inlineController
            let note = scope.category == .idea
            let target = scope.topic == nil ? "" : "至「" + allTitle + "」"
            let day = scope.calendar ? calendarDay.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))) + " · " : ""
            Group {
                if inlineScope == scope {
                    InlineCaptureView(controller: controller, category: scope.category, focusID: inlineFocusID,
                                      dismiss: { if inlineScope == scope { inlineScope = nil } },
                                      onSaved: finishInline)
                        .id(scope)
                } else {
                    InlineRecordPrompt(controller: controller, label: day + "添加" + scope.category.label + target,
                                       category: scope.category, date: scope.date, topic: scope.topic,
                                       undated: scope.undated, action: createRecord)
                        .inlineFileDrop { beginInline(files: $0) }
                }
            }
            .padding(.horizontal, note ? 8 : RecordListInset.content)
            .padding(.top, note ? 8 : 2).padding(.bottom, note ? 6 : 12)
        }
    }

    private func createRecord() { beginInline() }
    private func createCalendarTask(_ date: Date) { beginInline(on: date) }

    private func beginInline(on day: Date? = nil, files: [URL] = []) {
        detailSession.leave {
            let restoringSearch = showingSearch
            if restoringSearch { endSearch() }
            categoriesOpen = false
            if showingTrash { quickCapture.show(); return }
            if showingJournal {
                if restoringSearch {
                    // Let the diary mount before delivering the shortcut.
                    DispatchQueue.main.async { journalCreateRequest = UUID() }
                } else { journalCreateRequest = UUID() }
                return
            }
            if let day { calendarDay = day }
            guard let scope = inlineContext else { return }
            clearNoteSelection()
            if showingCalendar || showingBoard || (compact && scope.category != .idea) { selectedID = nil }
            let controller = quickCapture.inlineController
            if inlineScope != scope {
                controller.prepareDraft(category: scope.category, date: scope.date, topicID: scope.topic,
                                        undated: scope.undated)
                inlineScope = scope
            }
            inlineFocusID = UUID()
            if !files.isEmpty { controller.pasteFiles(files) }
        }
    }

    private func finishInline(_ record: Capture, openDetail: Bool) {
        if let warning = quickCapture.inlineController.filingWarning { workspaceWarning = warning }
        let keepTyping = record.category == .task && !openDetail
        if keepTyping { inlineFocusID = UUID() } else { inlineScope = nil }
        savedOutsideFilter = nil
        guard openDetail || filtered.contains(where: { $0.id == record.id }) else {
            // A due date or an explicit destination may put this item outside the list.
            savedOutsideFilter = record.id
            return
        }
        if keepTyping {
            revealInlineRecord(record)
        } else {
            detailSession.leave {
                if openDetail { showInlineDetail(record) }
                else {
                    if !showingBoard && (!compact || record.category == .idea) { selectedID = record.id }
                    revealInlineRecord(record)
                }
            }
        }
    }

    private func showInlineDetail(_ record: Capture) {
        inlineScope = nil
        savedOutsideFilter = nil
        if !filtered.contains(where: { $0.id == record.id }) {
            boardVisit = nil
            selections[record.category] = classifications.selection(for: record)
            timeByScope[recordOrderScope] = nil
        }
        if showingCalendar, let date = record.dueDate { calendarDay = date }
        continueEditingID = record.id
        selectedID = record.id
        revealInlineRecord(record)
    }

    private func revealInlineRecord(_ record: Capture) {
        if showingBoard {
            revealRecordID = record.id
            return
        }
        if showingCalendar {
            if selectedID != record.id, record.dueDate.map({ !Calendar.current.isDate($0, inSameDayAs: calendarDay) }) ?? true {
                savedOutsideFilter = record.id
            }
            return
        }
        let result = listResults
        let period = record.category == .task
            ? result.taskGroups.first(where: { $0.value.contains { $0.id == record.id } })?.key.title
            : result.memoGroups.first(where: { $0.records.contains { $0.id == record.id } })?.period.title
        if let period { foldedPeriods.remove(scrollSection + "/" + period) }
        revealRecordID = record.id
    }

    private func toggleGlobalSearch() {
        detailSession.leave {
            if showingSearch && searchAll { endSearch(); return }
            clearNoteSelection()
            categoriesOpen = false
            if showingJournal || showingCalendar || showingTrash || (compact && selectedID != nil) {
                searchReturn = (module, selectedID)
                module = "all"
                selectedID = nil
            }
            showingSearch = true
            searchAll = true
            searchFocusRequest += 1
        }
    }

    private func endSearch() {
        search = ""
        showingSearch = false
        let wasGlobal = searchAll
        searchAll = false
        selectedResult = nil
        if let prior = searchReturn {
            searchReturn = nil
            module = prior.module
            selectedID = prior.record
            return
        }
        if wasGlobal, let selectedID, !filtered.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
    }

    private func stepSearch(_ direction: Int) -> Bool {
        let ids = resultIDs
        guard searching, !ids.isEmpty else { return false }
        let next: Int
        if let id = selectedResult, let index = ids.firstIndex(of: id) {
            next = min(max(0, index + direction), ids.count - 1)
        } else { next = direction > 0 ? 0 : ids.count - 1 }
        selectedResult = ids[next]
        return true
    }

    private func openSearchResult() -> Bool {
        guard searching else { return false }
        let ids = resultIDs
        guard let id = selectedResult.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.first else { return false }
        selectedResult = id
        if showingTrash {
            if let item = deletedResults.first(where: { $0.id == id }) {
                trashDetail = item
            } else if deletedClassificationResults.contains(where: { $0.id == id }) {
                toggleTrashSelection(id)
            }
        } else if let record = filtered.first(where: { $0.id == id }) { activateRecord(record) }
        return true
    }

    private func openRecord(_ record: Capture) {
        guard selectedID != record.id || detailSession.feedback.target != nil else { return }
        detailSession.leave { selectedID = record.id }
    }

    private func setSearchScope(all: Bool) {
        guard searchAll != all else { return }
        detailSession.leave {
            clearNoteSelection()
            searchAll = all
            selectedResult = nil
            if let selectedID, !filtered.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
            searchFocusRequest += 1
        }
    }

    @ViewBuilder private var searchField: some View {
        VStack(spacing: 0) {
            recordSearchField
            if searchAll && searching {
                let terms = searchTerms
                let pages = journalDocuments.days
                DiarySearchResults(terms: terms, revision: journalDocuments.searchRevision, find: {
                    var days = [String: [DiaryBrowser.Line]]()
                    for (day, page) in pages {
                        if Task.isCancelled { return [] }
                        let rows = page.timelineItems + page.pending + (page.otherRecords ?? [])
                        days[day] = rows.compactMap { item in
                            guard let entry = JournalVisibleEntry(item, source: nil) else { return nil }
                            return DiaryBrowser.Line(id: item.id, time: entry.timeLabel, section: item.section.rawValue,
                                                     sentence: entry.sentence, sources: entry.sources, supplemental: false)
                        }
                    }
                    return DiarySearchHit.find(terms: terms, days: days)
                }, standalone: filtered.isEmpty, hasHits: $diaryHits) { hit in
                    NotificationCenter.default.post(name: .openJournalDay, object: hit.day, userInfo: ["match": hit.line.id])
                }.padding(.horizontal, RecordListInset.content)
            }
        }
    }

    private var recordSearchField: some View {
        HStack(spacing: 7) {
            InboxSearchField(text: $search, placeholder: showingTrash ? "搜索最近删除" : "搜索" + (searchAll ? "全部记录" : selectedCategory?.label ?? "全部记录"),
                             focusRequest: searchFocusRequest, move: stepSearch, open: openSearchResult, close: endSearch)
                .frame(maxWidth: 430)
                .onChange(of: search) { selectedResult = nil }
            if selectedCategory != nil || searchReturn?.module == "journal" {
                Menu(searchAll ? "全部记录" : "当前列表") {
                    if searchReturn?.module == "journal" {
                        Button("只搜索日记") {
                            let query = search
                            detailSession.leave {
                                endSearch()
                                journalSearchQuery = query
                            }
                        }
                    } else {
                        searchScopeOption("当前列表", all: false)
                    }
                    searchScopeOption("全部记录", all: true)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("搜索范围")
                .accessibilityValue(searchAll ? "全部记录" : "当前列表")
                .accessibilityIdentifier("recordSearchScope")
            }
            Button("完成", action: endSearch).buttonStyle(.borderless)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, RecordListInset.content)
        .padding(.bottom, 10)
    }

    private func searchScopeOption(_ title: String, all: Bool) -> some View {
        Button { setSearchScope(all: all) } label: {
            if searchAll == all { NevenActionIcon.check.label(title) }
            else { Text(title) }
        }
    }

    private func searchExcerpt(_ record: Capture, primary: String) -> String? {
        record.searchExcerpt(primary: primary, terms: searchTerms,
                             extraFields: record.link.flatMap { cachedLinkText[$0] } ?? [])
    }

    @ViewBuilder
    private var deletedRecordsList: some View {
        let entries = deletedResults
        let removedClassifications = deletedClassificationResults
        let visibleIDs = Set(entries.map(\.id) + removedClassifications.map(\.id))
        let selection = selectedTrash.intersection(visibleIDs)
        let batches = Dictionary(grouping: store.recentlyDeleted.compactMap { item in item.batchID.map { ($0, item.id) } },
                                  by: \.0).mapValues { Set($0.map(\.1)) }
        if visibleIDs.isEmpty {
            emptyState
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button(selection.count == visibleIDs.count ? "取消全选" : "全选") {
                        selectedTrash = selection.count == visibleIDs.count ? [] : visibleIDs
                    }
                    .buttonStyle(.borderless)
                    if !selection.isEmpty {
                        Text("已选 \(selection.count) 项").font(.caption).foregroundStyle(SuishouTheme.muted)
                    }
                    Spacer()
                    Button("彻底删除所选", role: .destructive) {
                        trashPurgeRequest = makeTrashPurgeRequest(selection)
                    }
                    .buttonStyle(.bordered)
                    .disabled(selection.isEmpty)
                    .accessibilityIdentifier("purgeTrashSelection")
                    Button("恢复所选") { restoreTrash(selection) }
                        .buttonStyle(.borderedProminent)
                        .disabled(selection.isEmpty)
                        .accessibilityIdentifier("restoreTrashSelection")
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
                Divider()
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(entries) { item in
                                let title = previewText(item.record)
                                let batch = item.batchID.flatMap { batches[$0] } ?? []
                                HStack(spacing: 12) {
                                    trashCheckbox(item.id, title: title)
                                    DeletedRecordThumbnail(record: item.record)
                                    Button { trashDetail = item } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(InboxSearchMatch.highlight(title, terms: searchTerms)).lineLimit(2)
                                            if searching, let excerpt = searchExcerpt(item.record, primary: title) {
                                                Text(InboxSearchMatch.highlight(excerpt, terms: searchTerms))
                                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Text(item.deletedAt.formatted(date: .abbreviated, time: .shortened) + " 删除" +
                                                 (batch.count > 1 ? " · 同批 \(batch.count) 条待恢复" : ""))
                                                .font(.caption).foregroundStyle(RecordTimeColor.metadata)
                                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    if batch.count > 1 {
                                        Menu("恢复") {
                                            Button("恢复此条") { restoreTrash([item.id]) }
                                            Button("恢复同批 \(batch.count) 条") { restoreTrash(batch) }
                                        }
                                        .fixedSize()
                                        .accessibilityLabel("恢复 " + title)
                                    } else {
                                        Button("恢复") { restoreTrash([item.id]) }
                                            .accessibilityLabel("恢复 " + title)
                                    }
                                    trashActions(for: item.id, title: title)
                                }
                                .padding(.vertical, 8)
                                .background(selection.contains(item.id) || selectedResult == item.id ? SuishouTheme.accentWash : .clear)
                                .contextMenu {
                                    if batch.count > 1 { Button("恢复同批 \(batch.count) 条") { restoreTrash(batch) } }
                                    purgeTrashButton(item.id)
                                }
                                .id(item.id)
                                Divider()
                            }
                            if !removedClassifications.isEmpty {
                                Text("分区与分类")
                                    .font(.caption.weight(.semibold)).foregroundStyle(SuishouTheme.muted)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 14).padding(.bottom, 5)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(removedClassifications) { item in
                                let related = classifications.deletedRecords(for: item, store: store)
                                HStack(spacing: 12) {
                                    trashCheckbox(item.id, title: item.name)
                                    NevenActionIcon.named(item.itemID == nil ? "folder" : "tag", size: 16)
                                        .foregroundStyle(SuishouTheme.muted).frame(width: 24)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.name).lineLimit(2)
                                        Text(item.category.label + " · " + item.kind + " · " +
                                             item.deletedAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption).foregroundStyle(RecordTimeColor.metadata)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Button(related.isEmpty ? "恢复" : "恢复分类和内容") {
                                        restoreTrash(related.union([item.id]))
                                    }
                                    .accessibilityLabel("恢复" + item.kind + " " + item.name + (related.isEmpty ? "" : "和其中的记录"))
                                    trashActions(for: item.id, title: item.name)
                                }
                                .padding(.vertical, 8)
                                .background(selection.contains(item.id) || selectedResult == item.id ? SuishouTheme.accentWash : .clear)
                                .contextMenu {
                                    if !related.isEmpty { Button("仅恢复分类") { restoreTrash([item.id]) } }
                                    purgeTrashButton(item.id)
                                }
                                .id(item.id)
                                Divider()
                            }
                        }
                        .padding(.horizontal, 20)
                        .background(InboxScrollAnchor(memory: scrollMemory, section: scrollSection))
                    }
                    .onChange(of: selectedResult) { _, id in if let id { reader.scrollTo(id) } }
                }
            }
        }
    }

    private func trashActions(for id: UUID, title: String) -> some View {
        Menu {
            purgeTrashButton(id)
        } label: {
            NevenActionIcon.more.control()
        }
        .workspaceIconMenu()
        .accessibilityLabel("更多操作 · " + title)
    }

    private func purgeTrashButton(_ id: UUID) -> some View {
        Button("彻底删除", role: .destructive) { trashPurgeRequest = makeTrashPurgeRequest([id]) }
    }

    private func makeTrashPurgeRequest(_ ids: Set<UUID>) -> TrashPurgeRequest? {
        let records = Set(store.recentlyDeleted.filter { ids.contains($0.id) }.map {
            CaptureDeletion(id: $0.id, updatedAt: $0.deletedAt)
        })
        let groups = Set(classifications.recentlyDeleted.map(\.id)).intersection(ids)
        let request = TrashPurgeRequest(records: records, classifications: groups)
        guard request.count > 0, request.count == ids.count else {
            workspaceWarning = "最近删除中的内容已变化，请重新选择。"
            return nil
        }
        return request
    }

    private func purgeTrash(_ request: TrashPurgeRequest) {
        classifications.sync()
        guard classifications.errorMessage == nil else { return }
        let groups = Set(classifications.recentlyDeleted.map(\.id))
        guard request.classifications.isSubset(of: groups) else {
            workspaceWarning = "最近删除中的分区或分类已变化，请重新选择。"
            return
        }
        if !request.records.isEmpty {
            guard store.purgeDeleted(request.records) else { return }
            let removed = Set(request.records.map(\.id))
            selectedTrash.subtract(removed)
            if let id = trashDetail?.id, removed.contains(id) { trashDetail = nil }
        }
        if !request.classifications.isEmpty {
            if classifications.purgeDeleted(request.classifications) {
                selectedTrash.subtract(request.classifications)
            } else if !request.records.isEmpty {
                workspaceWarning = "已彻底删除 \(request.records.count) 条记录。其余分区或分类未删除，请重试。"
            }
        }
    }

    private func trashCheckbox(_ id: UUID, title: String) -> some View {
        Toggle(isOn: Binding(get: { selectedTrash.contains(id) }, set: { selected in
            if selected { selectedTrash.insert(id) } else { selectedTrash.remove(id) }
        })) { Text("选择 " + title) }
            .toggleStyle(.checkbox).labelsHidden()
    }

    private func toggleTrashSelection(_ id: UUID) {
        if selectedTrash.remove(id) == nil { selectedTrash.insert(id) }
    }

    private func restoreTrash(_ ids: Set<UUID>) {
        let classificationsToRestore = Set(classifications.recentlyDeleted.map(\.id)).intersection(ids)
        if !classificationsToRestore.isEmpty {
            guard classifications.restoreDeleted(classificationsToRestore) else { return }
            selectedTrash.subtract(classificationsToRestore)
        }
        let recordsToRestore = ids.subtracting(classificationsToRestore)
        if !recordsToRestore.isEmpty, store.restoreDeleted(recordsToRestore) { selectedTrash.subtract(recordsToRestore) }
    }

    private var emptyModule: NevenModule? { searchAll ? nil : selectedCategory?.moduleGlyph }

    private var showFirstCapture: Bool {
        !hasRecorded && !showingSearch && !searchAll && selectedCategory == .task &&
        selection == InboxSmartFilter.taskAll.rawValue && activeTime == nil &&
        store.records.isEmpty && store.recentlyDeleted.isEmpty && journalDocuments.days.isEmpty
    }

    private var firstCapture: some View {
        GeometryReader { geometry in
            ScrollView {
                FirstCaptureGuide(create: { category in
                    // The guide only appears in an empty workspace. Select the
                    // destination before creating the scoped draft, even on rapid taps.
                    boardVisit = nil
                    module = category.rawValue
                    selections[category] = InboxSmartFilter.initial(for: category).rawValue
                    timeByScope[recordOrderScope] = nil
                    beginInline()
                }, ask: toggleAI, explore: openCaptureSettings)
                .tint(SuishouTheme.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 24)
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var emptyDetail: some View {
        VStack(spacing: 10) {
            if showFirstCapture {
                firstCapture
            } else if !filtered.isEmpty {
                let name = searchAll ? "记录" : selectedCategory?.label ?? "记录"
                WorkspaceEmptyMessage(symbol: "tray", title: "在左侧选择一条" + name + "查看详情", module: emptyModule)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if compact && showFirstCapture {
                firstCapture
            } else if searching && searchAll && diaryHits {
                EmptyView()
            } else if searching {
                WorkspaceEmptyMessage(symbol: "magnifyingglass", title: "没有匹配的记录")
                if !searchAll && selectedCategory != nil {
                    Button("搜索全部记录") { setSearchScope(all: true) }
                } else {
                    Button("清除搜索", action: endSearch)
                }
            } else if showingTrash {
                WorkspaceEmptyMessage(symbol: "trash", title: "最近没有删除的记录")
            } else if activeTime != nil, let category = selectedCategory {
                WorkspaceEmptyMessage(symbol: "calendar", title: "这段时间没有记录")
                Button("查看全部时间") {
                    applyBrowseFilter(.init(category: category, selection: selection, time: nil), in: category)
                }
            } else if let category = selectedCategory, !searchAll {
                let filter = selection.flatMap(InboxSmartFilter.init(rawValue:))
                let initial = InboxSmartFilter.initial(for: category)
                WorkspaceEmptyMessage(symbol: "tray", title: filter == initial ? category.firstCaptureHint : "暂无" + category.label, module: emptyModule)
                if let filter, filter != initial {
                    Button("查看" + initial.title) {
                        detailSession.leave {
                            selectClassification(initial.rawValue, in: category, replacingRemovedFilter: false)
                        }
                    }
                }
            } else {
                WorkspaceEmptyMessage(symbol: "tray", title: "暂无记录")
            }
        }
        .font(.system(size: 12))
        .buttonStyle(.link)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggleCompletion(_ id: UUID) {
        savedOutsideFilter = nil
        completionMotion.toggle(id, store: store, reduceMotion: reduceWorkspaceMotion)
    }

    private func recordsList(_ results: InboxListResults) -> some View {
        let records = results.records
        let insertion = highlightedInsertion

        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if selectedCategory == .task && !searching && !searchAll {
                        ForEach(Array(RecordTimeGroup.allCases.enumerated()), id: \.element.id) { index, period in
                            if let rows = results.taskGroups[period] {
                                HStack(spacing: 0) {
                                    periodHeader(period.title, count: rows.count)
                                    if period == .overdue && !periodFolded(period.title) {
                                        let placement = completionMotion.placement
                                        let pending = placement.isEmpty ? rows : rows.filter { !placement.holds($0) }
                                        if !pending.isEmpty { postponeMenu(pending) }
                                    }
                                }
                                if !periodFolded(period.title) {
                                    recordRows(rows, group: index + 1, insertion: insertion)
                                }
                            }
                        }
                    } else if selectedCategory == .collection && !searching {
                        ForEach(Array(results.memoGroups.enumerated()), id: \.element.id) { index, group in
                            periodHeader(group.period.title, count: group.records.count)
                            if !periodFolded(group.period.title) {
                                recordRows(group.records, group: index + 1, insertion: insertion)
                            }
                        }
                    } else {
                        recordRows(records, group: 0, insertion: insertion)
                    }
                }
                .padding(.horizontal, RecordListInset.highlight).padding(.bottom, 28)
                .background(InboxScrollAnchor(memory: scrollMemory, section: scrollSection))
            }
            .onChange(of: selectedResult) { _, id in if let id { reader.scrollTo(id) } }
            .onChange(of: highlightedRecordIDs, initial: true) { _, ids in
                if rowHighlights.ids != ids { rowHighlights.ids = ids }
            }
            .onChange(of: revealRecordID, initial: true) { _, id in
                if let id, records.contains(where: { $0.id == id }) {
                    reader.scrollTo(id)
                    revealRecordID = nil
                }
            }
        }
        .id(recordListRevision)
    }

    private func recordRows(_ records: [Capture], group: Int,
                            insertion: InboxRecordInsertion?) -> some View {
        ForEach(records) { grouped in
            let record = completionMotion.placement.displayed(grouped)
            InboxHoverRow { hovered in
                VStack(alignment: .leading, spacing: 0) {
                    captureRow(record, group: group, hovered: hovered)
                }
                .padding(.horizontal, RecordListInset.insideRow)
                .frame(maxWidth: .infinity, alignment: .leading)
                .recordContextMenu(id: record.id, recordMenuActions(record), onDelete: requestDeletion)
                .modifier(RecordSelectionStyle(id: record.id, highlights: rowHighlights, hovered: hovered))
                .overlay {
                    // Bookmarks have no checkbox or date control. The whole row,
                    // including the thumbnail and margins, can start the drag.
                    if record.category == .collection {
                        dragSurface(record, title: self.previewText(record), group: group)
                    }
                }
            }
                .background {
                    GeometryReader { geometry in
                        let frame = geometry.frame(in: .global)
                        let viewport = geometry.bounds(of: .scrollView(axis: .vertical))
                            .map { $0.offsetBy(dx: frame.minX, dy: frame.minY) } ?? frame
                        Color.clear.preference(key: InboxRecordReorderAreas.self, value: [
                            record.id: .init(group: group, frame: frame, visibleFrame: frame.intersection(viewport))
                        ])
                    }
                }
                .overlay(alignment: insertion?.before == true ? .top : .bottom) {
                    if insertion?.id == record.id {
                        Capsule().fill(SuishouTheme.accent).frame(height: 2)
                            .padding(.horizontal, RecordListInset.insideRow)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .id(record.id)
        }
    }

    private func captureRow(_ record: Capture, group: Int, hovered: Bool) -> some View {
        let audio = IdeaAudio(record: record)
        let title: String
        let summary: String?
        if searching || record.link != nil || audio != nil {
            title = audio?.title ?? previewText(record)
            summary = searching ? searchExcerpt(record, primary: title) ?? audio?.subtitle
                                : rowSummary(record, title: title, audio: audio)
        } else {
            (title, summary) = listIndex.preview(record.id, memo: false) {
                let label = previewText(record)
                return (label, rowSummary(record, title: label, audio: nil))
            }
        }
        let rowHeight: CGFloat = summary == nil ? 40 : 60
        let activate = { activateRecord(record) }

        return HStack(alignment: .recordTitle, spacing: RecordListInset.glyphSpacing) {
            if let archive = record.archivedTaskStatus, record.category == .task {
                NevenActionIcon.archive.image(15)
                    .foregroundStyle(SuishouTheme.muted)
                    .frame(width: RecordListInset.glyph, height: 18)
                    .accessibilityLabel(Text(archive.label))
                    .help(archive.label)
            } else if record.category == .task {
                Button {
                    if selectedID == record.id {
                        detailSession.leave { toggleCompletion(record.id) }
                    } else {
                        toggleCompletion(record.id)
                    }
                } label: {
                    WorkspaceTaskMark(completed: record.completed)
                        .frame(width: RecordListInset.glyph, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(record.completed ? "标为未完成" : "标为完成")
            }
            Button(action: activate) {
                HStack(alignment: .recordTitle, spacing: RecordListInset.glyphSpacing) {
                    if record.category != .task {
                        Group {
                            if let symbol = record.workspaceListSymbol {
                                SidebarIcon.media(symbol).glyph(17, selected: false)
                            } else {
                                record.category.moduleGlyph.glyph(17)
                            }
                        }
                            .foregroundStyle(SuishouTheme.muted)
                            .frame(width: RecordListInset.glyph, height: 18)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        rowHeadline(record, title: title)
                            .alignmentGuide(.recordTitle) { dimensions in
                                let extraLines = dimensions[.lastTextBaseline] - dimensions[.firstTextBaseline]
                                return (dimensions.height - extraLines) / 2
                            }
                        if record.kind == .task && (record.taskPriorityLabel != nil || record.taskTags?.isEmpty == false) {
                            HStack(spacing: 8) {
                                if let priority = record.taskPriorityLabel {
                                    NevenActionIcon.priority.label(priority, size: 13)
                                        .foregroundStyle(record.taskPriority == 3 ? Color.red : SuishouTheme.accent)
                                }
                                if let tags = record.taskTags {
                                    Text(tags.map { "#" + $0 }.joined(separator: "  ")).foregroundStyle(RecordTimeColor.metadata)
                                }
                            }.font(.system(size: 11)).lineLimit(1)
                        }
                        if let summary {
                            let text = searching ? Text(InboxSearchMatch.highlight(summary, terms: searchTerms)) : Text(summary)
                            text.font(searching ? .caption : .system(size: 12))
                                .foregroundStyle(SuishouTheme.workspaceSecondaryText).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let audio {
                        IdeaAudioBadge(audio: audio)
                        if audio.containsImage { InboxAttachmentThumbnail(record: record, size: 32) }
                    } else {
                        InboxAttachmentThumbnail(record: record, size: 32)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(Rectangle()).multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .overlay {
                if record.category != .collection { dragSurface(record, title: title, group: group) }
            }
            if record.kind == .task && record.archivedTaskStatus == nil {
                if record.dueDate != nil || !record.completed {
                    WorkspaceDeadlineButton(record: record, hovered: hovered) { schedule in
                        detailSession.flushRecord(record.id) { saved in
                            guard saved, store.applySchedule(schedule, for: record.id, replacing: TaskSchedule(record)) else { return }
                            if selectedID == record.id && !filtered.contains(where: { $0.id == record.id }) {
                                selectedID = nil
                                if selectedResult == record.id { selectedResult = nil }
                            }
                        }
                    }
                    .alignmentGuide(.recordTitle) { $0[VerticalAlignment.center] }
                }
            }
        }
    }

    @ViewBuilder
    private func rowHeadline(_ record: Capture, title: String) -> some View {
        let headline = Text(InboxSearchMatch.highlight(title, terms: searchTerms))
            .font(SuishouTheme.rowTitle)
            .lineLimit(record.category == .task ? 2 : 1).strikethrough(record.completed)
            .foregroundStyle(record.completed ? RecordTimeColor.metadata : SuishouTheme.ink)
            .animation(reduceWorkspaceMotion ? nil : .easeOut(duration: 0.16), value: record.completed)
        if let topic = classifications.topicID(for: record),
           topic != selection || searchAll, let category = classifications.item(topic, in: record.category) {
            // Drop the secondary label before truncating the title on narrow lists.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    headline.fixedSize()
                    Spacer(minLength: 0)
                    HStack(spacing: 3) {
                        if let look = category.appearance, !look.isDefault {
                            SidebarIcon.topic(category.symbol).glyph(13, selected: false)
                                .foregroundStyle(look.tint ?? RecordTimeColor.metadata)
                        }
                        Text(category.name)
                    }
                    .font(.system(size: 11)).lineLimit(1).fixedSize()
                    .foregroundStyle(RecordTimeColor.metadata)
                }
                headline
            }
        } else {
            headline
        }
    }

    private func rowSummary(_ record: Capture, title: String, audio: IdeaAudio?) -> String? {
        record.listSummary(title: title, audioDate: audio?.recordedAt)
    }

    private func handOffSelectedTask() -> Bool {
        guard !showingContextFlow, !showingJournal, !showingTrash, !showingCalendar, !showingAI,
              !categoriesOpen, !filtersOpen, inlineScope == nil, insightRequest == nil, recordDrag == nil,
              detailSession.feedback.target == nil,
              let id = searching ? (selectedResult ?? selectedID) : selectedID,
              resultIDs.contains(id), let record = listIndex.record(id),
              let send = handOffAction(record) else { return false }
        send(false)
        return true
    }

    private func handOffAction(_ record: Capture) -> ((Bool) -> Void)? {
        guard record.canHandOffTask, let target = codexTasks.target else { return nil }
        return { configure in
            prepareAgentDraft(record, target: target, configure: configure)
        }
    }

    // A tracked menu can outlive its row or the current editor. Use only the
    // committed version of that same record, and recheck the chosen destination.
    private func withHandoffRecord(_ record: Capture, perform: @escaping (Capture) -> Void) {
        detailSession.flushRecord(record.id) { [id = record.id, category = record.category] saved in
            guard saved else { return }
            guard let latest = store.records.first(where: { $0.id == id }),
                  latest.category == category, latest.canHandOffRecord else {
                workspaceWarning = "记录状态已变化，请重新选择。"
                return
            }
            perform(latest)
        }
    }

    private func prepareAgentDraft(_ record: Capture, target: AITaskTarget, configure: Bool) {
        withHandoffRecord(record) { latest in
            guard codexTasks.target == target, AITaskTarget.selected() == target else { return }
            codexTasks.send(latest, classifications: classifications, configure: configure)
            if codexTasks.request != nil || codexTasks.draft != nil { showingAI = false }
        }
    }

    private func agentMenu(_ record: Capture) -> RecordMenuAction {
        var options: [RecordMenuAction] = []
        if let target = codexTasks.target {
            options.append(RecordMenuAction("加入 \(target.name) 草稿", image: NevenActionIcon.compose.template(16)) {
                prepareAgentDraft(record, target: target, configure: false)
            })
            if target == .codex, record.canHandOffTask {
                options.append(RecordMenuAction("Codex 选项…", image: NevenActionIcon.adjust.template(16)) {
                    prepareAgentDraft(record, target: target, configure: true)
                })
            }
        }
        options.append(RecordMenuAction("复制纯文本", image: NevenActionIcon.copy.template(16)) {
            withHandoffRecord(record) { latest in
                guard TaskClipboard.write(latest, to: .general) else {
                    workspaceWarning = "未能复制，请确认记录中有文字。"
                    return
                }
                ClipboardPasteFeedback.play()
            }
        })
        if codexTasks.target == nil, WorkspaceConfiguration.current.allowsPersonalConnections {
            options.append(RecordMenuAction("连接智能体…", image: NevenActionIcon.settings.template(16)) {
                UserDefaults.standard.set(WorkspaceSetup.Page.tasks.rawValue, forKey: WorkspaceSetup.selectionKey)
                openSettings()
            })
        }
        return RecordMenuAction("交给智能体", icon: .terminal, children: options)
    }

    private func recordMenuActions(_ record: Capture) -> [RecordMenuAction] {
        let actions = record.canHandOffRecord ? [agentMenu(record)] : []
        return actions + [classifications.recordMenu(for: record),
         RecordMenuAction("更改类型", icon: .grid, children: CaptureCategory.filingDestinations.map { category in
             RecordMenuAction(category.label, image: category.moduleGlyph.menuImage()) {
                 let change = { _ = store.setCategory(category, for: record.id) }
                 if selectedID == record.id { detailSession.leave(change) } else { change() }
             }
         })]
    }

    private func requestDeletion(_ id: UUID) {
        let remove = {
            guard store.delete(id) else {
                deletionError = "删除失败。" + (store.errorMessage ?? "请再试一次。")
                store.clearError()
                return
            }
            deletionError = nil
            if selectedID == id { chooseFirst() }
        }
        if selectedID == id { detailSession.leave(remove) } else { remove() }
    }

    private func previewText(_ record: Capture) -> String {
        record.listHeading(record.displayTitle(webpageTitle: record.link.flatMap { cachedLinkTitles[$0] }))
    }
}

private struct InboxColumnDivider: View {
    static let hitWidth: CGFloat = 9

    let label: String
    let width: CGFloat
    let minimum: CGFloat
    let maximum: CGFloat
    var leadingBackground = SuishouTheme.paper
    let resize: (CGFloat) -> Void
    @State private var start: CGFloat?
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.background(leadingBackground, ignoresSafeAreaEdges: .vertical)
            Color.clear.frame(width: 1).background(SuishouTheme.line, ignoresSafeAreaEdges: .vertical)
            Color.clear.background(SuishouTheme.paper, ignoresSafeAreaEdges: .vertical)
        }
        .frame(width: Self.hitWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            guard hovered != inside else { return }
            hovered = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { gesture in
                if start == nil { start = width }
                setWidth((start ?? width) + gesture.translation.width)
            }
            .onEnded { _ in start = nil })
        .onDisappear { if hovered { NSCursor.pop(); hovered = false } }
        .accessibilityElement(children: .ignore).accessibilityLabel(label)
        .accessibilityValue("\(Int(width.rounded())) 点")
        .accessibilityAdjustableAction { direction in
            setWidth(width + (direction == .increment ? 20 : -20))
        }
    }

    private func setWidth(_ requested: CGFloat) {
        resize(max(minimum, min(maximum, requested)))
    }
}

struct DeletedRecordNotice: View {
    let title: String
    let deadline: Date
    let undo: () -> Void
    let dismiss: () -> Void

    init(title: String, deadline: Date, undo: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.title = title
        self.deadline = deadline
        self.undo = undo
        self.dismiss = dismiss
    }

    init(notice: DeleteUndoNotice, undo: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.init(title: notice.ids.count == 1 ? "已删除 · " + notice.deleted.record.displayTitle()
                                              : "已删除 \(notice.ids.count) 条记录",
                  deadline: notice.deadline, undo: undo, dismiss: dismiss)
    }

    var body: some View {
        HStack(spacing: 8) {
            NevenActionIcon.trash.image(16)
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            TimelineView(.periodic(from: deadline.addingTimeInterval(-10), by: 1)) { tick in
                let remaining = min(10, max(0, Int(ceil(deadline.timeIntervalSince(tick.date)))))
                Text("\(remaining) 秒")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("剩余 \(remaining) 秒可撤销")
            }
            Button("撤销", action: undo).buttonStyle(.borderless).fontWeight(.semibold)
            Button(action: dismiss) {
                NevenActionIcon.close.image(15).frame(width: 20, height: 20)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("关闭删除提示")
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
    }
}

private struct ListUndoNotice: View {
    let title: String
    let undoLabel: String
    let undoIdentifier: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .medium))
            Button(action: undo) {
                NevenActionIcon.undo.image(17)
                    .foregroundStyle(SuishouTheme.completionUndo)
                    .frame(width: 25, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(undoLabel)
            .help(undoLabel + "（⌘Z）")
            .accessibilityIdentifier(undoIdentifier)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(SuishouTheme.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(SuishouTheme.line).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
    }
}


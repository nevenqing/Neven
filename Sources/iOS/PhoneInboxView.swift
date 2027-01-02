import AVFAudio
import CryptoKit
import SwiftUI

private enum PhonePage: String, Codable, Identifiable {
    case all, task, idea, collection, memo, journal

    static let primaryIDs = [Self.task, .idea, .collection, .journal].map(\.rawValue)

    var id: String { rawValue }
    var category: CaptureCategory? { CaptureCategory(rawValue: rawValue) }

    var module: NevenModule? {
        self == .journal ? .diary : category?.moduleGlyph
    }

    @MainActor @ViewBuilder func label(_ name: String) -> some View {
        if let module { module.label(name) }
        else { NevenActionIcon.tray.label(name) }
    }

    var title: String { self == .journal ? "日记" : category?.label ?? "全部" }


}

private typealias PhoneListGroup = RecordTimeGroup

// Keep the presentation anchored to a stable toolbar item while either row
// changes the title, the active collection layout or the visible list.
private struct PhoneFilterTitle: View {
    let width: CGFloat
    let category: CaptureCategory
    let sections: [InboxClassificationSection]
    let filter: BrowseFilterSelection
    let notice: PhoneIslandNotice?
    @Binding var presented: Bool
    let select: (BrowseFilterSelection) -> Void
    @State private var openedNotice: PhoneIslandNotice?

    var body: some View {
        let title = filter.title(in: sections)
        let panelNotice = openedNotice ?? notice
        Button {
            // Give undo and save actions the same lifetime as the open menu.
            openedNotice = notice
            presented = true
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: title).font(.headline).lineLimit(1).minimumScaleFactor(0.82)
                    .truncationMode(.middle)
                NevenActionIcon.down.image(11).foregroundStyle(PhonePalette.secondaryText)
                    .padding(3).background(.quaternary, in: Circle()).accessibilityHidden(true)
            }
            .foregroundStyle(PhonePalette.ink)
            .frame(maxWidth: min(300, max(78, width - 244)), minHeight: NevenActionIcon.target)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint("筛选速览和分类")
        .accessibilityIdentifier("phoneFilterTitle")
        .popover(isPresented: $presented, arrowEdge: .top) {
            VStack(spacing: 0) {
                if let panelNotice, !panelNotice.actions.isEmpty {
                    HStack {
                        Text(panelNotice.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        Spacer(minLength: 4)
                        ForEach(panelNotice.actions, id: \.identifier) { action in
                            Button(action.label) {
                                presented = false
                                action.perform()
                            }
                            .fixedSize()
                            .frame(minHeight: NevenActionIcon.target)
                            .accessibilityIdentifier(action.identifier)
                        }
                    }
                    .padding(.horizontal, 16)
                    Divider()
                }
                BrowseFilterPanel(category: category, sections: sections, filter: filter,
                                  accent: PhonePalette.accent) { select($0) }
            }
            .frame(width: min(410, max(1, width - 32)))
            .fixedSize(horizontal: false, vertical: true)
            .tint(PhonePalette.accent)
            .presentationCompactAdaptation(.popover)
            .onDisappear { openedNotice = nil }
        }
    }
}

private struct PhoneBrowseScope: Equatable {
    let page: PhonePage
    var catalog: CaptureBrowseCatalog?
    let selection: String?
    var time: InboxSmartFilter?
    var plannedDay: Date?
    var searchCategory: CaptureCategory?
    var key: String { page.rawValue + "/" + (item?.id ?? "") }

    // A task filter changes the proposed date (or disables date recognition).
    // Keep the unfiltered key unchanged so existing drafts remain accessible.
    var entryDraftKey: String {
        if let plannedDay { return key + "/week/" + String(Int(calendar.startOfDay(for: plannedDay).timeIntervalSince1970)) }
        guard page == .task, let time else { return key }
        return key + "/" + time.rawValue
    }

    var filter: BrowseFilterSelection? {
        guard let category = page.category else { return nil }
        return BrowseFilterSelection(category: category, selection: item?.id, time: time)
    }
    let now: Date
    let calendar: Calendar
    init(page: PhonePage, catalog: CaptureBrowseCatalog?, selection: String?, now: Date, calendar: Calendar) {
        self.page = page
        self.catalog = catalog
        self.selection = selection
        self.now = now
        self.calendar = calendar
    }

    var dates: InboxSmartFilter.DateRanges { .init(now: now, calendar: calendar) }

    var completionHistory: Bool {
        RecordTimeGroup.showsCompletionHistory(page.category, selection: selection, time: time)
    }

    func group(_ record: Capture, dates: InboxSmartFilter.DateRanges) -> PhoneListGroup {
        page == .task ? .task(record, dates: dates, completionHistory: completionHistory) : .recent
    }

    var sections: [InboxClassificationSection] {
        guard let category = page.category else { return [] }
        if let groups = catalog?.sections[category.rawValue], groups.contains(where: { !$0.items.isEmpty }) {
            return groups.filter { !$0.isUngrouped || !$0.items.isEmpty }
        }
        return InboxClassificationSection.standard([], category)
    }

    var item: InboxClassificationItem? {
        guard let category = page.category else { return nil }
        let items = sections.lazy.flatMap(\.items)
        return items.first { $0.id == selection }
            ?? items.first { $0.smart == .initial(for: category) }
    }

    var isImportedHistory: Bool {
        guard page == .task, let selection else { return false }
        return sections.contains { $0.id == "task.importedHistory" && $0.items.contains { $0.id == selection } }
    }

    var title: String { filter?.title(in: sections) ?? "全部记录" }
    // Resolve once at capture time. Retrying a recording must not use the currently visible page.
    var entryTarget: PhoneVoiceDraft.Target {
        let selected = item
        let category = page.category?.unified ?? .idea
        let filter = time ?? selected?.smart
        let today = calendar.startOfDay(for: Date())
        var day: Date?
        if category == .task {
            if filter == .taskToday { day = today }
            if filter == .taskTomorrow || filter == .taskNextSeven { day = calendar.date(byAdding: .day, value: 1, to: today) }
        }
        return .init(category: category, topicID: selected?.smart == nil ? selected?.id : nil,
                     fallbackDay: plannedDay ?? day, inferDate: plannedDay != nil || filter != .taskUndated)
    }

    func matchesSearch(_ record: Capture, terms: [String]) -> Bool {
        guard !terms.isEmpty else { return true }
        let topic = catalog?.topicID(for: record).flatMap { key in
            catalog?.sections[record.category.rawValue]?.lazy.compactMap { $0.items.first { $0.id == key }?.name }.first
        }
        return record.matchesSearch(terms, extraFields: topic.map { [$0] } ?? [])
    }

    func insightRequest(records: [Capture], terms: [String]) -> ContextInsightRequest? {
        guard let category = page.category else { return nil }
        let selected = item
        let smart = selected?.smart
        let unfiled = smart?.isUnsorted == true
        let filter = unfiled ? smart : time ?? smart
        let dates = dates
        let eligible = records.lazy.filter {
            $0.archivedTaskStatus == nil && (smart != .taskAll || !$0.completed)
                && matches($0, in: selected, dates: dates) && matchesSearch($0, terms: terms)
        }
        let scoped = Array(eligible)
        let name = title + (terms.isEmpty ? "" : " · 搜索结果")
        // Rank only the selected overdue items, never the entire Today list.
        return ContextInsightRequest(title: name, category: category, filter: filter, records: scoped)
    }

    func matches(_ record: Capture, in selected: InboxClassificationItem?, dates: InboxSmartFilter.DateRanges) -> Bool {
        if let searchCategory { return record.category == searchCategory }
        guard let category = page.category else { return true }
        guard record.category == category else { return false }
        if let time, !time.matches(record, hasTopic: false, dates: dates) { return false }
        guard let selected else { return true }
        guard let smart = selected.smart else { return catalog?.topicID(for: record) == selected.id }
        if smart == .taskAll { return record.archivedTaskStatus == nil }
        let topic = smart.isUnsorted ? catalog?.resolvedTopicID(for: record) : nil
        return matches(smart, record: record, topic: topic, dates: dates)
    }

    private func matches(_ filter: InboxSmartFilter, record: Capture, topic: String?, dates: InboxSmartFilter.DateRanges) -> Bool {
        if filter == .collectionWeb { return record.phonePreviewURL != nil }
        return filter.matches(record, hasTopic: topic != nil, dates: dates)
    }

    func counts(for records: [Capture]) -> [String: Int] {
        let sections = sections
        let items = sections.flatMap(\.items)
        let smartFilters = items.compactMap(\.smart).filter { !$0.isUnsorted }
        let historyTopics = Set(sections.filter { $0.id == "task.importedHistory" }.flatMap(\.items).map(\.id))
        let dates = dates
        let category = page.category
        var totals: [String: Int] = [:]
        for record in records where record.category == category {
            let topic = catalog?.topicID(for: record)
            if let topic, page != .task || historyTopics.contains(topic) || (!record.completed && record.archivedTaskStatus == nil) {
                totals[topic, default: 0] += 1
            }
            for filter in smartFilters where matches(filter, record: record, topic: topic, dates: dates) {
                totals[filter.rawValue, default: 0] += 1
            }
        }
        return totals
    }
}

// Hold only the active list. A drawer animation, notice or keyboard update should
// not repeat search, grouping or sorting. Neither key compares records or attachments.
private final class PhoneListCache {
    private var listKey: (UInt64, PhoneBrowseScope, [String], TaskCompletionPlacement)?
    private var current: PhoneListContent?
    // Counts depend on the day and catalog, never on the selected row or filter.
    // Keep only small totals per module, not another copy of each module's list.
    private var drawerKey: (UInt64, Date, Calendar, CaptureBrowseCatalog?)?
    private var totals: [PhonePage: [String: Int]] = [:]

    func list(_ records: [Capture], revision: UInt64, scope: PhoneBrowseScope, terms: [String],
              placement: TaskCompletionPlacement) -> PhoneListContent {
        // Do not hide a fresh completion when switching directly into its history.
        let hold = scope.completionHistory ? TaskCompletionPlacement() : placement
        let key = (revision, scope, terms, hold)
        if let listKey, listKey == key, let current { return current }
        let content = PhoneListContent(hold.forGrouping(records), scope: scope, terms: terms)
        current = content
        listKey = key
        return content
    }

    func counts(_ records: [Capture], revision: UInt64, scope: PhoneBrowseScope) -> [String: Int] {
        let key = (revision, scope.calendar.startOfDay(for: scope.now), scope.calendar, scope.catalog)
        if let drawerKey, drawerKey == key {
            if let counts = totals[scope.page] { return counts }
        } else {
            totals.removeAll(keepingCapacity: true)
            drawerKey = key
        }
        let counts = scope.counts(for: records)
        totals[scope.page] = counts
        return counts
    }
}

private final class PhoneListContent {
    let searchTerms: [String]
    let memos: [QuickMemoPeriod.Group]
    private let catalog: CaptureBrowseCatalog?
    private let topicNames: [String: [String: InboxClassificationItem]]
    private let currentTopic: String?

    func topic(for record: Capture) -> InboxClassificationItem? {
        guard let id = catalog?.topicID(for: record), currentTopic != id else { return nil }
        return topicNames[record.category.rawValue]?[id]
    }

    private var groups: [PhoneListGroup: [Capture]]
    lazy var planningTasks = groups.values.flatMap { $0 }
    private let includesCompleted: Bool
    // Reuse list filtering and ordering. A collapsed completed/history group
    // must not overwhelm active tasks when moving from the list to the board.
    lazy var boardRecords: [Capture] = {
        if !memos.isEmpty { return memos.flatMap(\.records) }
        return PhoneListGroup.allCases.filter {
            $0 != .archived && ($0 != .completed || includesCompleted)
        }.flatMap { ordered($0) }
    }()
    private var sortedGroups = Set<PhoneListGroup>()
    var isEmpty: Bool { groups.isEmpty && memos.isEmpty }

    init(_ records: [Capture], scope: PhoneBrowseScope, terms: [String]) {
        let selected = scope.item
        searchTerms = terms
        includesCompleted = scope.completionHistory
        catalog = scope.catalog
        currentTopic = selected?.smart == nil ? selected?.id : nil
        topicNames = scope.catalog?.sections.mapValues { groups in
            Dictionary(groups.flatMap(\.items).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        } ?? [:]
        let names = topicNames
        let dates = scope.dates
        let matches = records.lazy.filter { record in
            guard scope.matches(record, in: selected, dates: dates) else { return false }
            guard !terms.isEmpty else { return true }
            let topic = scope.catalog?.topicID(for: record).flatMap { names[record.category.rawValue]?[$0]?.name }
            return record.matchesSearch(terms, extraFields: topic.map { [$0] } ?? [])
        }
        if scope.page == .all, !terms.isEmpty {
            // Search uses one list even with a module filter. Rank only the
            // matching records and leave normal day and due-date groups alone.
            let rows = InboxSearchMatch.ranked(Array(matches), terms: terms) { $0.phoneListHeading.title }
            memos = []
            groups = rows.isEmpty ? [:] : [.recent: rows]
        } else if scope.page == .idea || scope.page == .collection {
            memos = QuickMemoPeriod.groups(Array(matches), now: scope.now, calendar: scope.calendar,
                                           separatesToday: true, separatesYesterday: true)
            groups = [:]
        } else {
            memos = []
            groups = Dictionary(grouping: matches) { scope.group($0, dates: dates) }
        }
    }

    func count(_ group: PhoneListGroup) -> Int { groups[group]?.count ?? 0 }

    var newestCompletion: (group: PhoneListGroup, date: Date)? {
        guard includesCompleted, let group = PhoneListGroup.allCases.first(where: { groups[$0] != nil }),
              let task = ordered(group).first else { return nil }
        return (group, task.taskCompletedAt ?? task.updatedAt)
    }

    // Leave completed/history lists untouched until they are opened.
    func ordered(_ group: PhoneListGroup) -> [Capture] {
        if sortedGroups.insert(group).inserted {
            switch group {
            case .overdue, .today, .tomorrow, .upcoming, .later:
                groups[group]?.sort { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
            case .completed, .completedToday, .completedYesterday, .completedWeek, .completedEarlier:
                groups[group]?.sort(by: RecordTimeGroup.newestCompletionFirst)
            default:
                break
            }
        }
        return groups[group] ?? []
    }
}

private struct PhoneListReveal: Identifiable, Equatable {
    let recordID: UUID
    let id = UUID()
}

struct PhoneSaveFeedback: Identifiable {
    let recordID: UUID
    let message: String
    let offersView: Bool
    fileprivate var repeatScope: PhoneBrowseScope?
    var offersAnother: Bool { repeatScope != nil }
    let id = UUID()

    init(recordID: UUID, message: String, offersView: Bool = false) {
        self.recordID = recordID
        self.message = message
        self.offersView = offersView
    }

    static func dateMessage(_ record: Capture) -> String {
        guard let date = record.dueDate else { return "日期已清除" }
        return "已改到" + Capture.deadlineLabel(for: date) + record.deadlineSuffix
    }
}

private enum PhoneRowAction: Identifiable {
    case schedule(UUID), move(UUID)

    var id: UUID {
        switch self {
        case .schedule(let id), .move(let id): id
        }
    }
}

private struct PhoneVoiceRequest: Identifiable {
    let id = UUID()
    let target: PhoneVoiceDraft.Target
    var recorder: PhoneRecorder?
    var action: PhoneVoiceRelease = .lift
    var scope: PhoneBrowseScope?
    var opening: Task<Void, Never>?
}

private struct VoiceReceipt: Identifiable {
    let id = UUID()
    let title: String
    var records = [Capture]()
}

struct PhoneInboxView: View {
    @ObservedObject var store: CaptureStore
    @ObservedObject var folderSync: CaptureFolderSync
    @ObservedObject var watchVoice: PhoneWatchVoiceInbox
    @Environment(\.calendar) private var calendar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var todayActivity = PhoneTodayActivity.shared
    @State private var pendingClockID: UUID?
    @ObservedObject private var commands = PhoneEntryCommands.shared
    @State private var showingProfile = false
    @State private var showingFirstSettings = false
    @AppStorage(FirstCaptureGuide.finishedKey) private var hasRecorded = false
    @State private var pendingToday = false
    @State private var filingNotice: FilingReceipt?
    @AppStorage("phone.workspace.moduleOrder") private var moduleOrder = ""
    @AppStorage("phone.workspace.page") private var lastPage = PhonePage.task.rawValue
    @AppStorage("phone.workspace.filters") private var storedSelections = Data()
    @AppStorage("phone.workspace.detail") private var lastDetail = ""
    @AppStorage("phone.workspace.memoEditor") private var editorID = ""
    @State private var listCache = PhoneListCache()
    @StateObject private var completionMotion = TaskCompletionMotion()
    // Reopening during a fade-out must not inherit the previous editor's
    // focus, undo history or finished flag, even in the same category.
    private struct EntryRequest: Identifiable {
        let id = UUID()
        let scope: PhoneBrowseScope
        var voice: QuickVoiceEdit? = nil
    }
    @State private var voiceReceipt: VoiceReceipt?
    @State private var finishingVoice: UUID?
    @State private var creation: EntryRequest?
    @AppStorage("browse.tasks.layout") private var taskLayout: BrowseMode = .list
    @AppStorage("browse.notes.cards") private var noteCards = false
    @AppStorage("browse.notes.categories") private var noteCategories = false
    private var collectionLayout = CollectionLayout()
    @State private var planAnchor: String?
    @State private var planDay = Date()
    private var showingPlan: Bool { (taskLayout == .week || taskLayout == .month) && page == .task && !searching }

    // Opening a board header temporarily drills into a normal list without
    // replacing the module's saved view, selection or per-folder date filter.
    private struct BoardDetail {
        let id: String
        var time: InboxSmartFilter?
    }
    @State private var boardDetail: BoardDetail?

    private var planningScope: PhoneBrowseScope {
        let selected = scope.item
        let id = selected?.smart == nil || selected?.smart?.isUnsorted == true ? selected?.id : InboxSmartFilter.taskAll.rawValue
        var result = PhoneBrowseScope(page: .task, catalog: folderSync.browseCatalog, selection: id, now: now, calendar: calendar)
        result.plannedDay = planDay
        return result
    }

    @ViewBuilder private var taskPlan: some View {
        let target = planningScope
        let scope: PhoneBrowseScope = {
            var result = target
            result.plannedDay = nil  // Paging within a topic doesn't change membership.
            return result
        }()
        let topics = Dictionary(target.sections.flatMap(\.items).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tasks = listCache.list(store.records, revision: store.recordsRevision, scope: scope,
                                   terms: [], placement: completionMotion.placement).planningTasks
        let topic: (Capture) -> InboxClassificationItem? = { task in
            target.catalog?.topicID(for: task).flatMap { topics[$0] }
        }
        let open: (Capture) -> Void = { path.append($0.id) }
        let create: (Date) -> Void = { day in
            planDay = day
            var draft = target
            draft.plannedDay = day
            creation = EntryRequest(scope: draft)
        }
        if taskLayout == .month {
            PhoneTaskMonth(records: tasks, selected: $planDay, now: now, topic: topic,
                           open: open, create: create, complete: {
                completionMotion.toggle($0, store: store, reduceMotion: reduceMotion)
            }, schedule: { rowAction = .schedule($0) })
        } else {
            WeekPlanView(store: store, records: tasks, selectedDay: $planDay,
                         topic: topic, open: open, create: create, now: now)
        }
    }
    @State private var diarySearchQuery: String?
    @State private var linkedJournalDay: String?
    @State private var linkedJournalMatch: UUID?
    @State private var diaryHits = false
    @State private var diaryReading = DiaryReading()
    @State private var diaryCategory = ""
    @State private var diarySource = ""
    @State private var diaryRange = HistoryWindow.all
    @FocusState private var diaryQueryFocused: Bool
    @State private var didRestoreWorkspace = false

    private var page: PhonePage {
        get { PhonePage(rawValue: lastPage) ?? .task }
        nonmutating set { lastPage = newValue.rawValue }
    }
    private var selections: [PhonePage: String] {
        get { (try? JSONDecoder().decode([PhonePage: String].self, from: storedSelections)) ?? [:] }
        nonmutating set { if let data = try? JSONEncoder().encode(newValue) { storedSelections = data } }
    }
    private var showingMemo: Bool { !editorID.isEmpty }
    @StateObject private var memos: PhoneMemoArchive
    @State private var sectionVisibility: [String: Bool] = [:]
    @State private var groupVisibility: [PhoneListGroup: Bool] = [:]
    @State private var path: [UUID] = []
    @State private var showingCategories = false
    @State private var showingListFilter = false
    @State private var sidebarAddition: PhoneSidebarAddition?
    @State private var newSectionID: String?
    @State private var insight: ContextInsightRequest?
    @State private var recall: RecallLaunch?
    @State private var recallDestination: RecallSource?
    @State private var conversations = ContextConversations()
    @State private var chatScope: PhoneBrowseScope?
    @State private var chatTerms: [String] = []
    @State private var chatHeight: PresentationDetent = .medium
    @State private var chatPreview: ContextInsightRequest?
    @State private var voiceRequest: PhoneVoiceRequest?
    @State private var heldVoice: PhoneVoiceRequest?
    private var showingPhoneVoice: Bool { voiceRequest != nil || heldVoice != nil || finishingVoice != nil }
    @State private var voiceHoldStart: ContinuousClock.Instant?
    @State private var rowAction: PhoneRowAction?
    @State private var searching = false
    @State private var searchType: PhonePage = .all
    @State private var search = ""
    @State private var now = Date()
    @State private var feedback: PhoneSaveFeedback?
    @State private var postponed: TaskPostponement?
    @State private var reveal: PhoneListReveal?
    @FocusState private var searchFocused: Bool

    init(store: CaptureStore, folderSync: CaptureFolderSync, watchVoice: PhoneWatchVoiceInbox) {
        self.store = store
        self.folderSync = folderSync
        self.watchVoice = watchVoice
        _memos = StateObject(wrappedValue: PhoneMemoArchive(store: store))
    }

    @State private var timeByScope: [String: InboxSmartFilter] = [:]
    @State private var memory = PhoneBrowseMemory()
    private var scope: PhoneBrowseScope {
        var scope = PhoneBrowseScope(page: page, catalog: folderSync.browseCatalog, selection: boardDetail?.id ?? selections[page],
                         now: now, calendar: calendar)
        if let boardDetail { scope.time = boardDetail.time }
        else { scope.time = timeByScope[scope.key] }
        return scope
    }

    private func setTime(_ time: InboxSmartFilter?, in scope: PhoneBrowseScope) {
        if boardDetail != nil { boardDetail?.time = time }
        else { timeByScope[scope.key] = time }
    }

    private var completionNotice: TaskCompletionUndo? {
        guard let notice = store.undoCompletion, notice.offeredAt == store.latestUndoDate else { return nil }
        return notice
    }

    @ViewBuilder private var completionToast: some View {
        if let completion = completionNotice, let task = store.records.first(where: { $0.id == completion.taskID }) {
            TaskCompletionToast(title: task.taskDisplayTitle) {
                completionMotion.undo(completion, store: store, reduceMotion: reduceMotion)
            }
            .tint(PhonePalette.accent)
            .transition(.opacity)
        }
    }

    private var feedbackClockID: UUID? {
        guard path.isEmpty, !showingMemo, completionNotice == nil, store.undoDeletion == nil else { return nil }
        return feedback?.id
    }

    private var workspace: some View {
        ZStack(alignment: .bottom) {
            browseLayout
                .overlay {
                    // Keep the countdown in the visible workspace, away from the thumb and the footer.
                    if let recorder = heldVoice?.recorder {
                        PhoneHeldVoiceIndicator(mic: recorder, action: heldVoice?.action ?? .lift,
                                                category: heldVoice?.target.category ?? .idea, release: releaseVoice)
                    } else {
                        PhoneVoiceHoldIndicator(start: $voiceHoldStart)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .ignoresSafeArea(.keyboard, edges: showingMemo ? .bottom : [])
                .allowsHitTesting(!showingMemo && heldVoice == nil)
                .accessibilityHidden(showingMemo)

            // A sibling of both navigation stacks. SwiftUI recreates overlays
            // on a replaced stack, which interrupts the in-flight indicator.
            if showsModuleBar && !showingMemo {
                VStack(spacing: 0) {
                    if page != .journal && !searching && !showingPlan {
                        addButton
                            .padding(.trailing, 20)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.bottom, 18)
                            // The keycaps are translucent. Fade the fixed
                            // button with the scrim, before the keyboard moves.
                            .opacity(creation == nil ? 1 : 0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: creation != nil)
                    }
                    HStack(spacing: 0) {
                        moduleBar
                            .allowsHitTesting(heldVoice == nil)
                        if showingPlan {
                            // Keep voice capture available without covering Sunday's drop zone or the backlog.
                            addButton
                                .padding(.trailing, 16)
                                .opacity(creation == nil ? 1 : 0)
                        }
                    }
                }
                .padding(.bottom, 4)
                .transition(.opacity)
            }

            if showsModuleBar && !showingMemo && creation == nil && !searching && !showingPhoneVoice,
               let receipt = voiceReceipt {
                voiceConfirmation(receipt)
                    .padding(.bottom, showingPlan ? 82 : 90)
                    .padding(.horizontal, 14).padding(.trailing, showingPlan ? 0 : 68)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 6)))
            } else if showsModuleBar && canRouteToday && heldVoice == nil && (page == .task || searching) {
                // Share the reserved space next to the plus. Don't shift the list on completion.
                completionToast
                    .padding(.horizontal, 14).padding(.trailing, showingPlan || searching ? 0 : 68)
                    .padding(.bottom, showingPlan || searching ? 72 : 90)
            }

            if let id = UUID(uuidString: editorID) {
                PhoneMemoView(id: id, store: store, sync: folderSync, archive: memos,
                              initialTopic: page == .idea && scope.item?.smart == nil ? scope.item?.id : nil, close: { toMemoList in
                    if toMemoList { selectPage(.idea) }
                    closeMemo()
                }, remember: { editorID = $0.uuidString }, onSaved: { saved, message in
                    showSaved(saved, message: message, locate: saved.id != id)
                },
                              askAbout: openRecordAI)
                    .transition(reduceMotion ? .identity : .move(edge: .trailing))
                    .zIndex(1)
            }
        }
        // Keep the list stationary through both edges of quick capture, even
        // during the last keyboard frame after the editor has gone away.
        .ignoresSafeArea(.keyboard, edges: showsModuleBar && !showingMemo && page != .journal ? .bottom : [])
        .tint(PhonePalette.accent)
    }

    private var islandWorkspace: some View {
        workspace
        // A category transition briefly keeps both list identities alive.
        // Drive the single system activity from the persistent workspace.
        .background { listIsland }
        .modifier(DayWorkspace(live: watchVoice.dayLive) { text, task in
            guard store.add(text, kindOverride: task ? .task : .thought, inferDueDate: task,
                            quickMemoText: task ? nil : text, origin: .watchVoice) != nil else { return false }
            folderSync.syncNow()
            return true
        })
        .modifier(PhoneTodayLifecycle(activity: todayActivity, store: store, now: now))
        .onChange(of: store.records.isEmpty, initial: true) { _, empty in
            if !hasRecorded && (!empty || !store.recentlyDeleted.isEmpty) { hasRecorded = true }
        }
        .sheet(isPresented: $showingFirstSettings) {
            NavigationStack {
                PhoneSettingsView(store: store, sync: folderSync, watch: watchVoice, today: todayActivity)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showingFirstSettings = false }
                                .accessibilityIdentifier("closeFirstExplore")
                        }
                    }
            }
        }
        .sheet(isPresented: $showingProfile) {
            PhoneProfileSheet(store: store, sync: folderSync, watch: watchVoice, today: todayActivity)
        }
        .onChange(of: readyCommand?.id, initial: true) { _, id in
            guard let id, let request = readyCommand, request.id == id else { return }
            commands.pending = nil
            openCommand(request)
        }
        .background {
            if let result = commands.result {
                PhoneIslandNotice(id: result, title: result, symbol: "doc.on.clipboard").delivery
                    .task(id: result) {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        if commands.result == result { commands.result = nil }
                    }
            }
        }
        .onReceive(TaskAlerts.shared.$route.compactMap { $0 }) { id in
            TaskAlerts.shared.consumeRoute()
            guard store.records.contains(where: { $0.id == id && $0.kind == .task }) else { return }
            pendingClockID = id
            pendingToday = true
        }
        .onOpenURL { url in
            #if BRACKET_PUBLIC_CN
            let scheme = PublicEdition.phoneScheme
            #else
            let scheme = "dotlist"
            #endif
            guard url.scheme == scheme else { return }
            if url.host == "today", url.path.isEmpty {
                pendingClockID = nil
                pendingToday = true
            } else if url.host == "task", let id = UUID(uuidString: url.lastPathComponent),
                      store.records.contains(where: { $0.id == id && $0.kind == .task }) {
                pendingClockID = id
                pendingToday = true
            }
        }
        .onChange(of: pendingToday && canRouteToday) { _, ready in
            guard ready else { return }
            pendingToday = false
            showingListFilter = false
            clearSearch()
            setCategories(open: false)
            boardDetail = nil
            selectPage(.task)
            if taskLayout != .categories { taskLayout = .list }
            planAnchor = nil
            selections[.task] = InboxSmartFilter.taskToday.rawValue
            timeByScope[scope.key] = nil
            groupVisibility = [.today: true, .overdue: true]
            reveal = nil
            if let id = pendingClockID { path = [id]; pendingClockID = nil }
        }
        .onChange(of: store.filingReceipts.mapValues(\.id)) { old, receipts in
            guard let category = insight?.category, insight?.mode == .organize, old[category] != receipts[category] else { return }
            filingNotice = store.filingReceipts[category]
        }
        .task(id: insight == nil ? filingNotice?.id : nil) {
            guard insight == nil, let id = filingNotice?.id else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            if filingNotice?.id == id { filingNotice = nil }
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            islandWorkspace
                .allowsHitTesting(creation == nil)
                .accessibilityHidden(creation != nil)
            if let request = creation {
                PhoneNewEntry(target: request.scope, store: store, sync: folderSync, voice: request.voice, close: {
                    if creation?.id == request.id { creation = nil }
                }) { record in
                    showSaved(record, message: savedMessage(record), another: request.scope)
                }
                .id(request.id)
                .zIndex(1)
                .transition(.opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.14)))
            }
        }
        .onAppear {
            guard !didRestoreWorkspace else { return }
            didRestoreWorkspace = true
            if page == .memo {
                if let old = selections[.memo], old != "memo.all" { selections[.idea] = old }
                page = .idea
            } else if page == .all { page = .idea }
            memos.migrate(to: store)
            if let id = UUID(uuidString: lastDetail), store.records.contains(where: { $0.id == id && $0.category == .idea }) {
                editorID = id.uuidString
                lastDetail = ""
            }
            if let id = UUID(uuidString: lastDetail), store.records.contains(where: { $0.id == id && $0.category != .idea }) {
                path = [id]
            }
        }
        .onChange(of: path) { _, ids in lastDetail = ids.last?.uuidString ?? "" }
        .sheet(item: $insight, onDismiss: endChat) { request in
            if let start = recall {
                RecallPanel(launch: start, corpus: { recallCorpus(request, selectedID: start.selectedID) },
                            open: { source in recallDestination = source; insight = nil },
                            close: { insight = nil }, pageTools: start.selectedID == nil ? { recall = nil } : nil)
                .tint(PhonePalette.accent)
            } else {
                conversationSheet(request)
            }
        }
        .sheet(item: $rowAction) { action in
            if let record = store.records.first(where: { $0.id == action.id }) {
                switch action {
                case .schedule:
                    PhoneScheduleSheet(initial: TaskSchedule(record)) { next, previous in
                        guard store.applySchedule(next, for: record.id, replacing: previous) else {
                            store.clearError()
                            return false
                        }
                        if let revised = store.records.first(where: { $0.id == record.id }), next != previous {
                            recordEdited(revised, true)
                        }
                        return true
                    }
                case .move:
                    PhoneMoveSheet(record: record, catalog: folderSync.browseCatalog) { topic in
                        guard store.moveToTopic(record.id, category: record.category, topicID: topic,
                                                catalog: folderSync.browseCatalog) else { return false }
                        if let moved = store.records.first(where: { $0.id == record.id }) {
                            let destination = topic.flatMap { id in folderSync.browseCatalog?.sections[moved.category.rawValue]?
                                .flatMap(\.items).first { $0.id == id }?.name } ?? "待分类"
                            showSaved(moved, message: "已移至" + destination)
                        }
                        return true
                    }
                }
            } else {
                ContentUnavailableView { NevenActionIcon.tray.label("这条记录已移除", size: 42) }
                    .presentationDetents([.medium])
            }
        }
        .sheet(item: $voiceRequest) { request in
            PhoneVoiceCapture(store: store, target: request.target, sync: folderSync,
                              recorder: request.recorder) { record, count in
                showSaved(record, message: count > 1 ? "已存入 \(count) 项任务" : savedMessage(record))
            }
        }
        .sheet(item: $sidebarAddition) { addition in
            if let category = page.category {
                PhoneSidebarNameSheet(addition: addition, category: category, sync: folderSync,
                                      selected: scope.item?.id, recentSection: newSectionID) { id in
                    switch addition {
                    case .section:
                        sectionVisibility[id] = true
                        newSectionID = id
                    case .topic:
                        if let parent = scope.sections.first(where: { $0.items.contains { $0.id == id } }) {
                            sectionVisibility[parent.id] = true
                        }
                        selectCategory(id)
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in now = Date() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            PhoneMarkdownEditor.discardBlankEditor()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            PhoneMarkdownEditor.discardBlankEditor()
        }
        .task(id: voiceReceipt?.id) {
            guard let receipt = voiceReceipt else { return }
            do { try await Task.sleep(for: .seconds(receipt.records.isEmpty ? 2 : 6)) } catch { return }
            if voiceReceipt?.id == receipt.id { voiceReceipt = nil }
        }
        .task(id: postponed?.id) {
            guard let id = postponed?.id else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            if postponed?.id == id { postponed = nil }
        }
        .task(id: feedbackClockID) {
            guard feedbackClockID != nil, let feedback else { return }
            do { try await Task.sleep(for: .seconds(feedback.offersView ? 8 : 4)) } catch { return }
            guard self.feedback?.id == feedback.id else { return }
            self.feedback = nil
            reveal = nil
        }
        .alert("括号清单", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.clearError() } }
        )) {
            Button("好", role: .cancel, action: store.clearError)
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private var readyCommand: PhoneEntryCommands.Request? {
        guard didRestoreWorkspace, scenePhase == .active, let request = commands.pending else { return nil }
        // A text editor can overlay a restored detail without popping its navigation
        // stack. Wait for modal work and any previous quick draft to finish first.
        if case .entry = request.target,
           creation != nil || showingProfile || showingFirstSettings || showingPhoneVoice || sidebarAddition != nil || insight != nil || rowAction != nil {
            return nil
        }
        return request
    }

    private func openCommand(_ request: PhoneEntryCommands.Request) {
        showingListFilter = false
        switch request.target {
        case .entry(let filter):
            guard let destination = PhonePage(rawValue: filter.category.rawValue) else { return }
            searchFocused = false
            diaryQueryFocused = false
            setCategories(open: false)
            creation = EntryRequest(scope: PhoneBrowseScope(page: destination, catalog: folderSync.browseCatalog,
                                    selection: filter.rawValue, now: Date(), calendar: calendar))
        case .voice:
            guard Date().timeIntervalSince(request.issued) < 6 else { return }
            guard canRouteToday else {
                commands.result = "请先结束当前编辑，再快速录入"
                return
            }
            clearSearch()
            setCategories(open: false)
            voiceRequest = PhoneVoiceRequest(target: .note)
        }
    }

    // Never pull the user out of a draft to service a lock-screen deep link.
    private var canRouteToday: Bool {
        didRestoreWorkspace && path.isEmpty && !showingMemo && !showingProfile && !showingFirstSettings && creation == nil &&
        !showingPhoneVoice && sidebarAddition == nil &&
        insight == nil && rowAction == nil
    }

    private var showsModuleBar: Bool {
        guard !showingCategories else { return false }
        if page == .journal && !searching { return !diaryQueryFocused }
        return path.isEmpty && !searchFocused
    }

    private var browseLayout: some View {
        GeometryReader { geometry in
            let drawerWidth = min(340, geometry.size.width * 0.83)
            ZStack(alignment: .leading) {
                navigation(width: geometry.size.width)
                    .allowsHitTesting(!showingCategories)
                    .accessibilityHidden(showingCategories)
                    .offset(x: showingCategories ? drawerWidth : 0)
                    .zIndex(1)

                if showingCategories {
                    PhoneCategoryDrawer(page: page, moduleOrder: $moduleOrder,
                                        profile: { showingProfile = true }, add: { sidebarAddition = $0 },
                                        close: { setCategories(open: false) }, selectPage: selectPage) {
                        categoryList
                    }
                    .frame(width: drawerWidth)
                    .transition(reduceMotion ? .opacity : .move(edge: .leading))
                    .zIndex(2)

                    Color.black.opacity(0.16)
                        .frame(width: geometry.size.width - drawerWidth)
                        .contentShape(Rectangle())
                        .ignoresSafeArea(.container, edges: .vertical)
                        .onTapGesture { setCategories(open: false) }
                        .gesture(phoneDrawerDismissGesture { setCategories(open: false) })
                        .accessibilityHidden(true)
                        .offset(x: drawerWidth)
                        .transition(.opacity)
                        .zIndex(3)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var categoryList: some View {
        if page == .journal {
            PhoneDiaryFilters(category: $diaryCategory, source: $diarySource, range: $diaryRange) {
                setCategories(open: false)
            }
        } else {
            let scope = scope
            PhoneCategoryList(
                sync: folderSync,
                page: page,
                sections: scope.sections,
                selected: scope.item?.id,
                newSectionID: newSectionID,
                counts: listCache.counts(store.records, revision: store.recordsRevision, scope: scope),
                visibility: $sectionVisibility,
                select: selectCategory
            )
        }
    }

    private func selectCategory(_ id: String) {
        boardDetail = nil
        if page == .task, taskLayout != .categories, let filter = InboxSmartFilter(rawValue: id), !filter.isUnsorted && filter != .taskAll {
            taskLayout = .list
            planAnchor = nil
        }
        if scope.item?.id != id {
            selections[page] = id
            groupVisibility = [:]
            reveal = nil
            clearSearch()
        }
        setCategories(open: false)
    }

    @ViewBuilder private func navigation(width: CGFloat) -> some View {
        if page == .journal && !searching {
            PhoneDiary(sync: folderSync, store: store, live: watchVoice.dayLive, linkedDay: $linkedJournalDay, linkedMatch: $linkedJournalMatch, now: now,
                       showInsight: { request, voice in
                           guard insight == nil else { return }
                           chatScope = nil
                           chatTerms = []
                           recall = voice ? RecallLaunch(voice: true, pageTitle: request.title, kind: .diary, initialScope: .page) : nil
                           insight = request
                       }, viewRecord: { id in
                viewSavedRecord(id)
                feedback = nil
                path = [id]
            }, queryFocused: $diaryQueryFocused, reading: $diaryReading,
               drawer: showingCategories, showDrawer: setCategories,
               category: $diaryCategory, source: $diarySource, range: $diaryRange,
               openGlobalSearch: toggleSearch, initialQuery: $diarySearchQuery)
        } else {
            recordsNavigation(width: width)
        }
    }

    private var browseMode: BrowseMode {
        guard !searching, boardDetail == nil else { return .list }
        switch page {
        case .task: return taskLayout == .categories && scope.isImportedHistory ? .list : taskLayout
        case .idea: return noteCategories ? .categories : noteCards ? .cards : .list
        case .collection: return collectionLayout[scope.item?.smart]
        default: return .list
        }
    }

    @ViewBuilder private func viewControls(_ scope: PhoneBrowseScope, mode: BrowseMode) -> some View {
        switch page {
        case .task:
            BrowseSwitcher(modes: scope.isImportedHistory ? [.list, .week, .month] : [.list, .week, .month, .categories],
                           current: mode) { selectLayout($0, in: scope) }
        case .idea:
            BrowseSwitcher(modes: [.list, .cards, .categories], current: mode) { selectLayout($0, in: scope) }
        case .collection:
            BrowseSwitcher(modes: [.list, .gallery, .categories], current: mode) { selectLayout($0, in: scope) }
        default: EmptyView()
        }
    }

    private func selectLayout(_ next: BrowseMode, in target: PhoneBrowseScope) {
        if boardDetail != nil {
            if next == .categories { returnToBoard(); return }
            // Choosing another layout explicitly keeps the folder being viewed.
            selections[page] = target.item?.id
            timeByScope[target.key] = target.time
            boardDetail = nil
        }
        switch page {
        case .task:
            let anchor = target.key + "/" + (target.time?.rawValue ?? "")
            if (next == .week || next == .month) && !showingPlan && planAnchor != anchor {
                if let day = target.entryTarget.fallbackDay { planDay = day }
                planAnchor = anchor
            }
            taskLayout = next
        case .idea:
            noteCategories = next == .categories
            if next != .categories { noteCards = next == .cards }
        case .collection: collectionLayout[target.item?.smart] = next
        default: break
        }
    }

    private func openBoardTopic(_ topic: String?, from source: PhoneBrowseScope) {
        guard page == source.page, let category = source.page.category else { return }
        let selected = topic ?? InboxSmartFilter.allCases.first { $0.category == category && $0.isUnsorted }?.rawValue
        guard let selected else { return }
        let options = InboxSmartFilter.timeOptions(for: category, selection: selected)
        let time = source.time ?? source.item?.smart
        memory.visibility[source.key] = groupVisibility
        groupVisibility = [:]
        reveal = nil
        boardDetail = BoardDetail(id: selected, time: options.first { $0 == time })
    }

    private func returnToBoard() {
        boardDetail = nil
        reveal = nil
        groupVisibility = memory.visibility[scope.key] ?? [:]
    }

    private func moveOnBoard(_ snapshot: Capture, from expected: String?, to target: String?) -> Bool {
        let catalog = folderSync.browseCatalog
        guard page.category == snapshot.category, browseMode == .categories,
              let current = store.records.first(where: { $0.id == snapshot.id }),
              current.category == snapshot.category, current.archivedTaskStatus == nil,
              catalog?.resolvedTopicID(for: current) == expected else { return false }
        if let target, catalog?.sections[current.category.rawValue]?.contains(where: { section in
            section.id != "task.importedHistory" && section.items.contains { $0.id == target && $0.smart == nil }
        }) != true { return false }
        // moveToTopic changes only the assignment and schedules the normal
        // store sync. A text edit received during the drag stays intact.
        return store.moveToTopic(current.id, category: current.category, topicID: target, catalog: catalog)
    }

    private func categoryBoard(_ category: CaptureCategory, scope: PhoneBrowseScope,
                               content: PhoneListContent, key: String) -> some View {
        let topics = scope.sections.filter { $0.id != "task.importedHistory" }.flatMap(\.items).filter { $0.smart == nil }
        return CategoryBoard(category: category, records: content.boardRecords, topics: topics,
                             topicID: { scope.catalog?.topicID(for: $0) }, selectedID: memory.selected[key],
                             revealID: reveal?.recordID, title: { $0.phoneListHeading.title },
                             open: { openRecord($0.id, memoryKey: key) },
                             openTopic: { openBoardTopic($0, from: scope) }, move: moveOnBoard)
            .background(PhonePalette.canvas.ignoresSafeArea())
            .id(key)
            .transition(.opacity)
    }

    private func openRecord(_ id: UUID, memoryKey: String) {
        guard let record = store.records.first(where: { $0.id == id }) else { return }
        memory.selected[memoryKey] = id
        if record.category == .idea { openMemo(id) }
        else {
            searchFocused = false
            path.append(id)
        }
    }

    private var newWorkspace: Bool {
        !hasRecorded && store.records.isEmpty && store.recentlyDeleted.isEmpty &&
            folderSync.pendingDiary.isEmpty && folderSync.browseCatalog?.diary?.isEmpty != false
    }

    private var firstCapture: some View {
        ScrollView {
            FirstCaptureGuide(create: { category in
                guard let tab = PhonePage(rawValue: category.rawValue) else { return }
                selectPage(tab)
                creation = EntryRequest(scope: scope)
            }, ask: { openConversation(scope, terms: []) }, explore: { showingFirstSettings = true })
            .padding(.horizontal, 18).padding(.top, 22)
            .tint(PhonePalette.accent)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func recordsNavigation(width: CGFloat) -> some View {
        NavigationStack(path: $path) {
            let scope = searching ? searchScope : self.scope
            let heading = showingPlan ? planningScope : scope
            let terms = searchTerms
            let mode = browseMode
            let tiles = mode == .cards || mode == .gallery
            let records = listCache.list(store.records, revision: store.recordsRevision, scope: scope, terms: terms,
                                         placement: completionMotion.placement)
            let memoryKey = searching ? "search/" + searchType.rawValue : scope.key + "/" + (scope.time?.rawValue ?? "") + (tiles ? "/tiles" : "")
            ZStack(alignment: .top) {
                if !searching, mode == .list, newWorkspace, scope.item?.smart == .taskAll, scope.time == nil {
                    firstCapture
                } else if showingPlan {
                    taskPlan
                } else if mode == .categories, let category = scope.page.category {
                    categoryBoard(category, scope: scope, content: records, key: memoryKey + "/categories")
                } else {
                    PhoneRecordList(
                        memory: memory, memoryKey: memoryKey, tiles: tiles,
                        content: records,
                        placement: completionMotion.placement,
                        page: scope.page,
                        selectedFilter: scope.time ?? scope.item?.smart,
                        searching: !terms.isEmpty,
                        now: now,
                        calendar: calendar,
                        visibility: $groupVisibility,
                        reveal: reveal,
                        emptyState: searching && searchType == .all && diaryHits ? nil : PhoneEmptyState(scope: scope, searching: searching, hasQuery: !terms.isEmpty),
                        emptyAction: handleEmptyAction,
                        open: { openRecord($0, memoryKey: memoryKey) },
                        complete: {
                            postponed = nil
                            feedback = nil
                            voiceReceipt = nil
                            reveal = nil
                            completionMotion.toggle($0, store: store, reduceMotion: reduceMotion)
                        },
                        edit: { rowAction = $0 },
                        remove: { id in
                            if store.delete(id) {
                                postponed = nil
                                feedback = nil
                                reveal = nil
                                PhoneFeedback.confirm()
                            }
                        },
                        postpone: postponeTasks
                    )
                    // The toolbar stays mounted while each layout restores its own scroll anchor.
                    .id(memoryKey)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: mode)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: page)
            .overlay(alignment: .leading) {
                if !searching && page != .all && path.isEmpty && !showingCategories {
                    Color.clear.frame(width: mode == .categories ? 12 : 16)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
                            if drag.translation.width > 42 && drag.translation.width > abs(drag.translation.height) * 1.5 {
                                if boardDetail != nil { returnToBoard() }
                                else { setCategories(open: true) }
                            }
                        })
                        .accessibilityHidden(true)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if searching { searchBar(standalone: records.isEmpty) }
                else if page == .task { TaskAlertNotice().padding(.horizontal, 16) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { footer.opacity(showingCategories ? 0 : 1) }
            .overlay(alignment: .bottom) {
                if searchFocused && canRouteToday && !showingCategories {
                    completionToast.padding(.horizontal, 16).padding(.bottom, 8)
                }
            }
            .navigationTitle(searching && searchType != .all ? "搜索" : heading.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(PhonePalette.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                DayLeadingToolbar(visible: !searching && page != .all, note: page == .idea, inBoardDetail: boardDetail != nil) {
                    if boardDetail != nil { returnToBoard() }
                    else { setCategories(open: true) }
                }
                if let category = heading.page.category, let filter = heading.filter {
                    ToolbarItem(placement: .principal) {
                        PhoneFilterTitle(width: width, category: category, sections: heading.sections,
                                         filter: filter, notice: notice, presented: $showingListFilter,
                                         select: applyListFilter)
                    }
                } else if let notice, !notice.actions.isEmpty {
                    ToolbarTitleMenu {
                        Section(notice.title) { notice.menu }
                    }
                }
                // Keep the view and search controls together. With independent items,
                // a long project + filter title can push both into the overflow menu.
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: NevenActionIcon.spacing) {
                        if !searching && page.category != nil {
                            PhoneInsightButton(talk: {
                                guard insight == nil else { return }
                                recall = RecallLaunch(voice: true, pageTitle: heading.title,
                                                      kind: heading.page.category.map(RecallSource.Kind.init), initialScope: .page)
                                openConversation(heading, terms: terms)
                            }) {
                                guard insight == nil else { return }
                                if heading.item?.smart?.isUnsorted != true && !store.records.isEmpty {
                                    recall = RecallLaunch(voice: false, pageTitle: heading.title,
                                                          kind: heading.page.category.map(RecallSource.Kind.init), initialScope: .page)
                                }
                                openConversation(heading, terms: terms)
                            }
                            viewControls(scope, mode: mode).tint(PhonePalette.ink)
                        }
                        Button(action: toggleSearch) {
                            (searching ? NevenActionIcon.close : .search).control()
                        }
                        .tint(searching ? PhonePalette.accent : PhonePalette.ink)
                        .accessibilityLabel(searching ? "关闭搜索" : "搜索")
                        .accessibilityIdentifier("phoneSearch")
                    }
                    .fixedSize()
                }
                .listToolbarBackground()
            }
            .navigationDestination(for: UUID.self) { id in
                PhoneRecordView(id: id, now: now, store: store, folderSync: folderSync, completionMotion: completionMotion,
                                askAbout: openRecordAI, onSaved: { saved, dateChanged in
                    recordEdited(saved, dateChanged, locate: dateChanged || saved.id != id)
                }, onJournalLink: { day in
                    path.removeAll()
                    lastDetail = ""
                    feedback = nil
                    linkedJournalDay = day
                    clearSearch()
                    selectPage(.journal)
                })
            }
        }
    }

    private func applyListFilter(_ next: BrowseFilterSelection) {
        if boardDetail != nil {
            // Preserve the board and its original selection until the user returns.
            boardDetail = BoardDetail(id: next.selection, time: next.time)
        } else {
            // Project changes carry the currently visible shortcut. Clear any old
            // value on the destination too, including an explicit “全部”.
            let key = page.rawValue + "/" + next.selection
            timeByScope[key] = next.time
            if selections[page] != next.selection { selections[page] = next.selection }
        }
        if showingPlan && next.overview != nil {
            taskLayout = .list
            planAnchor = nil
        }
        reveal = nil
        groupVisibility = [:]
    }

    private func setCategories(open: Bool) {
        if open {
            searchFocused = false
            diaryQueryFocused = false
        } else {
            newSectionID = nil
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
            showingCategories = open
        }
    }

    private func handleEmptyAction(_ action: PhoneEmptyState.Action) {
        switch action {
        case .clearQuery:
            search = ""
            searchFocused = true
        case .searchAll:
            searchType = .all
            searchFocused = true
        case .endSearch: clearSearch()
        case .create: creation = EntryRequest(scope: scope)
        case .clearTime, .showAll:
            reveal = nil
            groupVisibility = [:]
            if action == .showAll, let category = page.category {
                boardDetail = nil
                selections[page] = InboxSmartFilter.initial(for: category).rawValue
            }
            setTime(nil, in: scope)
        }
    }

    private func openMemo(_ id: UUID = UUID()) {
        searchFocused = false
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
            editorID = id.uuidString
        }
    }

    private func closeMemo() {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
            editorID = ""
        }
    }

    private var searchTerms: [String] { search.split(whereSeparator: \.isWhitespace).map(String.init) }

    private func savedMessage(_ record: Capture) -> String {
        let catalog = folderSync.browseCatalog
        let name = catalog?.topicID(for: record).flatMap { id in
            catalog?.sections[record.category.rawValue]?.lazy.compactMap { $0.items.first { $0.id == id }?.name }.first
        }
        return record.savedMessage(topic: name)
    }

    private func recordEdited(_ record: Capture, _ dateChanged: Bool, locate: Bool = true) {
        showSaved(record, message: dateChanged ? PhoneSaveFeedback.dateMessage(record) : "修改已保存", locate: locate)
    }

    private func postponeTasks(_ selection: [UUID: Date], offset: Int) {
        let today = Date()
        guard let target = calendar.date(byAdding: .day, value: offset, to: today),
              let undo = store.postponeOverdue(selection, to: target, now: today, calendar: calendar) else { return }
        feedback = nil
        reveal = nil
        postponed = undo
        PhoneFeedback.confirm()
        groupVisibility[offset == 0 ? .today : .tomorrow] = true
    }

    private func showSaved(_ record: Capture, message: String, another: PhoneBrowseScope? = nil, locate: Bool = true) {
        postponed = nil
        PhoneFeedback.confirm()
        let current = searching ? searchScope : scope
        let visible = current.matches(record, in: current.item, dates: current.dates) && current.matchesSearch(record, terms: searchTerms)
        var notice = PhoneSaveFeedback(recordID: record.id, message: message, offersView: !visible)
        notice.repeatScope = another
        feedback = notice
        reveal = nil
        // Returning from a plain edit should not recenter the row or unfold a group.
        if visible && locate { revealRecord(record) }
    }

    private func revealRecord(_ record: Capture) {
        let scope = scope
        groupVisibility[scope.group(record, dates: scope.dates)] = true
        reveal = PhoneListReveal(recordID: record.id)
    }

    private func viewSavedRecord(_ id: UUID) {
        feedback = nil
        guard let record = store.records.first(where: { $0.id == id }),
              let targetPage = PhonePage(rawValue: record.category.rawValue) else { return }
        boardDetail = nil
        if targetPage == .task && taskLayout != .categories { taskLayout = .list }
        let topic = folderSync.browseCatalog?.topicID(for: record)
        let defaultFilter = record.kind == .task && record.completed ? InboxSmartFilter.taskCompleted : .initial(for: record.category)
        let target = PhoneBrowseScope(page: targetPage, catalog: folderSync.browseCatalog,
                                     selection: topic ?? defaultFilter.rawValue, now: now, calendar: calendar)
        clearSearch()
        groupVisibility = [:]
        if target.matches(record, in: target.item, dates: target.dates) {
            page = targetPage
            selections[targetPage] = target.selection
            timeByScope[target.key] = targetPage == .task && record.completed && topic != nil && taskLayout == .categories ? .taskCompleted : nil
        } else {
            page = .all
        }
        revealRecord(record)
        feedback = PhoneSaveFeedback(recordID: record.id, message: "已定位到记录")
    }

    private var searchScope: PhoneBrowseScope {
        var result = PhoneBrowseScope(page: .all, catalog: folderSync.browseCatalog, selection: nil,
                                      now: now, calendar: calendar)
        result.searchCategory = searchType.category
        return result
    }

    private var searchChoices: some View {
        ForEach([PhonePage.all, .idea, .task, .collection, .journal]) { type in
            Button {
                if type == .journal {
                    diarySearchQuery = search
                    clearSearch()
                    selectPage(.journal)
                    return
                }
                searchType = type
                searchFocused = true
            } label: {
                let title = type == .all ? "全部记录" : type.title
                if searchType == type { NevenActionIcon.check.label(title) }
                else { type.label(title) }
            }
            .accessibilityIdentifier("phoneSearchType-" + type.rawValue)
        }
    }

    private func searchBar(standalone: Bool) -> some View {
        VStack(spacing: 0) {
            recordSearchBar
            if searchType == .all && !searchTerms.isEmpty {
                let terms = searchTerms
                let pending = folderSync.pendingDiary
                let days = folderSync.browseCatalog?.diary ?? [:]
                DiarySearchResults(terms: terms, revision: folderSync.diaryRevision, find: {
                    DiarySearchHit.find(terms: terms, days: days, pending: pending)
                }, standalone: standalone, hasHits: $diaryHits) { hit in
                    clearSearch()
                    linkedJournalMatch = hit.line.id
                    linkedJournalDay = hit.day
                    selectPage(.journal)
                }.padding(.horizontal, 20)
            }
        }.background(PhonePalette.canvas)
    }

    private var recordSearchBar: some View {
        HStack(spacing: 9) {
            NevenActionIcon.search.image(20).foregroundStyle(PhonePalette.icon).accessibilityHidden(true)
            TextField(searchType == .all ? "搜索笔记、任务、收藏、日记" : "搜索关键词", text: $search)
                .focused($searchFocused)
                .submitLabel(.search)
                .accessibilityIdentifier("phoneSearchInput")
                .task {
                    // The journal swaps the entire navigation stack. Request focus
                    // after the field is attached, never on the outgoing stack.
                    if page == .journal { try? await Task.sleep(for: .milliseconds(80)) }
                    guard !Task.isCancelled, searching, path.isEmpty else { return }
                    searchFocused = true
                }
            if !search.isEmpty {
                Button { search = ""; searchFocused = true } label: {
                    NevenActionIcon.clear.image(19)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .padding(.trailing, -10)
                .accessibilityLabel("清除搜索")
            }
            if searchType == .all {
                Menu { searchChoices } label: {
                    NevenActionIcon.filter.control(19)
                }
                .foregroundStyle(PhonePalette.icon)
                .accessibilityLabel("搜索范围")
                .accessibilityValue("全部记录")
                .accessibilityIdentifier("phoneSearchScope")
            } else {
                HStack(spacing: 0) {
                    Menu { searchChoices } label: {
                        Text(searchType.title).font(.subheadline.weight(.medium))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityIdentifier("phoneSearchType")
                    Button {
                        searchType = .all
                        searchFocused = true
                    } label: {
                        NevenActionIcon.close.image(14)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("移除类型筛选，搜索全部记录")
                    .accessibilityIdentifier("phoneClearSearchType")
                }
                .foregroundStyle(PhonePalette.accent)
                .background(Capsule().fill(PhonePalette.accent.opacity(0.1)).padding(.vertical, 7))
                .fixedSize(horizontal: true, vertical: false)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(PhonePalette.canvas)
    }

    private func toggleSearch() {
        if searching { clearSearch() }
        else {
            searchType = .all
            searching = true
        }
    }

    private func clearSearch() {
        searchFocused = false
        searchType = .all
        searching = false
        search = ""
    }

    private func selectPage(_ tab: PhonePage) {
        // Changing modules preserves the current navigation surface. Only a
        // category choice or an explicit dismissal leaves the drawer.
        guard page != tab else { return }
        showingListFilter = false
        if page == .journal {
            diaryQueryFocused = false
        }
        memory.visibility[scope.key] = groupVisibility
        boardDetail = nil
        reveal = nil
        clearSearch()
        page = tab
        groupVisibility = memory.visibility[scope.key] ?? [:]
    }

    private func openRecordAI(_ id: UUID, voice: Bool) {
        guard insight == nil, let current = store.records.first(where: { $0.id == id && $0.archivedTaskStatus == nil }) else { return }
        chatScope = nil
        chatTerms = []
        recall = RecallLaunch(voice: voice, selectedID: id, kind: .init(current.category), initialScope: .selection)
        insight = ContextInsightRequest(title: current.category.label, category: current.category, filter: nil, records: [current])
    }

    private func recallCorpus(_ page: ContextInsightRequest, selectedID: UUID?) -> RecallCorpus {
        var liveScope = chatScope
        liveScope?.catalog = folderSync.browseCatalog
        let context = liveScope?.insightRequest(records: store.records, terms: chatTerms) ?? page
        let ids = Set(context.records.map(\.id) + context.days.values.flatMap { $0.map(\.id) })
        // If a topic vanished during sync, the normal list falls back to the
        // module. Never let that fallback expand an already-open conversation.
        let samePage = liveScope?.item?.id == chatScope?.item?.id
        return RecallCorpus(store: store, catalog: folderSync.insightCatalog, pending: folderSync.pendingDiary,
                            focus: .init(title: page.title, ids: samePage ? ids : [], selectedID: selectedID,
                                         kind: page.category.map(RecallSource.Kind.init) ?? .diary))
    }

    private func endChat() {
        chatPreview = nil
        chatHeight = .medium
        let original = recall?.selectedID
        recall = nil
        guard let source = recallDestination else { return }
        recallDestination = nil
        if let original {
            guard source.id != original else { return }
            if showingMemo { closeMemo() }
            path.removeAll()
        }
        clearSearch()
        if source.kind == .diary {
            linkedJournalMatch = source.id
            linkedJournalDay = source.day
            selectPage(.journal)
        } else {
            viewSavedRecord(source.id)
            openRecord(source.id, memoryKey: scope.key)
        }
    }

    private func openConversation(_ scope: PhoneBrowseScope, terms: [String]) {
        searchFocused = false
        chatScope = scope
        chatTerms = terms
        insight = scope.insightRequest(records: [], terms: terms)
    }

    private func conversationSheet(_ request: ContextInsightRequest) -> some View {
        let selection = chatScope
        let terms = chatTerms
        let key = [selection?.key ?? "journal", selection?.time?.rawValue ?? "", request.title,
                   terms.joined(separator: " ")].joined(separator: "\u{1f}")
        return ContextConversationView(page: request, chat: conversations.session(key), resolve: {
            selection?.insightRequest(records: store.records, terms: terms) ?? request
        }, catalog: { folderSync.insightCatalog }, preview: { chatPreview = $0 },
           close: { insight = nil }, expand: { chatHeight = .large },
           askAll: { recall = RecallLaunch(voice: false, pageTitle: request.title,
                                           kind: request.category.map(RecallSource.Kind.init) ?? .diary) })
            .padding(.top, 8)
            .tint(PhonePalette.accent)
            .presentationDragIndicator(.visible)
            .presentationBackground(PhonePalette.surface)
            .presentationDetents([.medium, .large], selection: $chatHeight)
            .sheet(item: $chatPreview) { preview in
                ContextInsightView(request: preview, sync: folderSync, store: store,
                                   onReturnToList: { insight = nil })
                    .presentationDetents([.large])
            }
    }

    @ViewBuilder
    private var listIsland: some View {
        if page != .journal && canRouteToday && !showingCategories && scenePhase != .background &&
            !searchFocused && completionNotice == nil {
            if let notice {
                notice.delivery
            } else {
                PhoneIslandActivityFeedback(watch: watchVoice, sync: folderSync)
            }
        }
    }

    private var notice: PhoneIslandNotice? {
        if let postponed {
            return .undo(postponed.id.uuidString, "已顺延 \(postponed.count) 项任务", symbol: "calendar.badge.clock") {
                // An open title menu outlives the short-lived feedback. The
                // store validates every revision before undoing a batch.
                if let current = self.postponed, current.id != postponed.id { return }
                if store.undoPostponement(postponed) {
                    PhoneFeedback.confirm()
                    groupVisibility[.overdue] = true
                    self.postponed = nil
                }
            }
        } else if let completion = completionNotice {
            return .undo("done-\(completion.offeredAt.timeIntervalSince1970)", "任务已完成") {
                if store.undoCompletion != nil && completionNotice != completion { return }
                completionMotion.undo(completion, store: store, reduceMotion: reduceMotion)
            }
        } else if let deletion = store.undoDeletion {
            return .undo("delete-\(deletion.deadline.timeIntervalSince1970)", "已移入最近删除", symbol: "trash") {
                if store.undoDeletionFromMenu(deletion) { PhoneFeedback.confirm() }
            }
        } else if let feedback {
            return PhoneIslandNotice.saved(feedback, view: {
                if let current = self.feedback, current.id != feedback.id { return }
                viewSavedRecord(feedback.recordID)
            }, another: {
                if let current = self.feedback, current.id != feedback.id { return }
                guard creation == nil, let target = feedback.repeatScope else { return }
                self.feedback = nil
                creation = EntryRequest(scope: target)
            })
        } else if let receipt = filingNotice {
            return .undo(receipt.id.uuidString, "已整理 \(receipt.count) 条", symbol: "sparkles") {
                if store.undoFiling(receipt, catalog: folderSync.insightCatalog) {
                    _ = folderSync.publishFiling()
                    PhoneFeedback.confirm()
                }
                filingNotice = nil
            }
        }
        return nil
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if !searchFocused && !searching && !showingPlan {
                // Reserve scroll clearance without anchoring the actual plus
                // to a navigation stack's keyboard-adjusted safe area.
                Color.clear.frame(height: 78).allowsHitTesting(false).accessibilityHidden(true)
            }
            if !searchFocused { PhoneModuleBar.clearance }
        }
        .padding(.bottom, 4)
    }

    private func voiceConfirmation(_ receipt: VoiceReceipt) -> some View {
        HStack(spacing: 8) {
            (receipt.records.isEmpty ? NevenActionIcon.warning : .done).image(19)
                .foregroundStyle(PhonePalette.accent).accessibilityHidden(true)
            Text(receipt.title).lineLimit(2).minimumScaleFactor(0.86)
            if !receipt.records.isEmpty {
                Button("撤销") {
                    guard voiceReceipt?.id == receipt.id else { return }
                    let records = receipt.records
                    guard QuickVoiceTake.canUndo(records, in: store) else {
                        voiceReceipt = VoiceReceipt(title: "记录已修改，未撤销")
                        return
                    }
                    if store.deleteRecords(Set(records.map(\.id))) {
                        voiceReceipt = nil
                        reveal = nil
                        PhoneFeedback.confirm()
                    }
                }
                .fontWeight(.semibold).foregroundStyle(PhonePalette.accent)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("undoQuickVoice")
            }
        }
        .font(.subheadline.weight(.medium))
        .padding(.leading, 16).padding(.trailing, receipt.records.isEmpty ? 16 : 9)
        .frame(minHeight: 46)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.09), radius: 10, y: 3)
        .accessibilityElement(children: .contain)
    }

    private var addButton: some View {
        PhoneCaptureButton(category: page.category ?? .idea, holdStart: $voiceHoldStart,
                           available: (canRouteToday || heldVoice != nil) && !showingCategories,
                           heldVoice: $heldVoice, finishing: finishingVoice != nil, record: startVoice, release: releaseVoice) {
            switch page {
            case .journal: break
            case .memo, .idea, .all, .task, .collection:
                searchFocused = false
                creation = EntryRequest(scope: showingPlan ? planningScope : scope)
            }
        }
        .id(page)
    }

    // Keep the original gesture alive until lift. No sheet, keyboard or navigation
    // transition may intercept its last position.
    private func startVoice(holding: Bool) {
        guard !showingPhoneVoice else { return }
        let source = showingPlan ? planningScope : scope
        let initial = source.entryTarget
        voiceReceipt = nil
        guard holding else {
            voiceRequest = PhoneVoiceRequest(target: initial)
            return
        }
        let target = PhoneVoiceDraft.Target(category: initial.category, topicID: initial.topicID,
                                            fallbackDay: initial.fallbackDay, inferDate: true)
        let recorder = PhoneRecorder()
        var request = PhoneVoiceRequest(target: target, recorder: recorder, scope: source)
        request.opening = Task { await recorder.open(store, target: target, quick: true, catalog: source.catalog) }
        heldVoice = request
    }

    private func releaseVoice(_ action: PhoneVoiceRelease) {
        if action == .notReady {
            voiceReceipt = VoiceReceipt(title: "按住加号，看到计时再说话")
            return
        }
        guard let request = heldVoice, let mic = request.recorder else { return }
        heldVoice = nil
        request.opening?.cancel()
        if mic.phase == .preparing || action == .cancel || action == .interruption {
            mic.abandonHold(keep: action == .interruption)
            if mic.phase == .empty || mic.phase == .preparing {
                if action == .lift || action == .edit { voiceReceipt = VoiceReceipt(title: "按住加号，看到计时再说话") }
                return
            }
        }
        guard mic.phase == .recording, let source = request.scope else {
            mic.presentRecorder()
            voiceRequest = request
            return
        }
        finishingVoice = request.id
        mic.finishQuick(store, editing: action == .edit, catalog: folderSync.browseCatalog) { result in
            guard finishingVoice == request.id else { return }
            finishingVoice = nil
            switch result {
            case .saved(let records):
                guard let first = records.first else { return }
                PhoneFeedback.confirm()
                feedback = nil
                let title: String
                if records.count > 1 { title = "已存入 \(records.count) 项任务" }
                else { title = savedMessage(first) }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                    voiceReceipt = VoiceReceipt(title: title, records: records)
                }
                if page.category?.unified == first.category, scope.matches(first, in: scope.item, dates: scope.dates) {
                    revealRecord(first)
                }
            case .edit(let seed):
                let destination = seed.task != nil && source.page != .task
                    ? PhoneBrowseScope(page: .task, catalog: folderSync.browseCatalog,
                                       selection: InboxSmartFilter.taskAll.rawValue, now: now, calendar: calendar)
                    : source
                creation = EntryRequest(scope: destination, voice: seed)
            case .empty:
                voiceReceipt = VoiceReceipt(title: "未识别到文字")
            case .recover:
                mic.presentRecorder()
                voiceRequest = request
            }
        }
    }

    private var moduleBar: some View {
        PhoneModuleBar(order: $moduleOrder, selection: page, showFirstNames: newWorkspace) { tab in
            if searching { clearSearch() }
            selectPage(tab)
        }
    }
}

/// Visual feedback starts on touch-down. A short gap after the tap window
/// lets the user abort a hold without opening the editor or the microphone.
private struct PhoneCapturePress {
    static let cueTime = Duration.milliseconds(100)
    static let tapLimit = Duration.milliseconds(280)
    static let holdTime = Duration.milliseconds(300)
    static let travelLimit: CGFloat = 24
    enum Outcome { case create, voice, cancel }
    private(set) var start: ContinuousClock.Instant?
    private var firstTouch: Date?
    private var cancelled = false

    mutating func track(distance: CGFloat, eventTime: Date? = nil, now: ContinuousClock.Instant = .now) {
        guard !cancelled else { return }
        if distance > Self.travelLimit {
            cancel()
        } else if start == nil {
            start = now
            firstTouch = eventTime
        }
    }

    mutating func cancel() {
        start = nil
        cancelled = true
    }

    mutating func finish(distance: CGFloat, eventTime: Date? = nil, now: ContinuousClock.Instant = .now) -> Outcome {
        defer { cancel() }
        guard let start, distance <= Self.travelLimit else { return .cancel }
        // Rendering the first pressed frame may block the main actor. Measure
        // the touch itself, not the delay in delivering its end to SwiftUI.
        let elapsed: Duration
        if let firstTouch, let eventTime, eventTime >= firstTouch {
            elapsed = .seconds(eventTime.timeIntervalSince(firstTouch))
        } else {
            elapsed = start.duration(to: now)
        }
        if elapsed >= Self.holdTime { return .voice }
        return elapsed < Self.tapLimit ? .create : .cancel
    }
}

/// Only this overlay and the pressed button animate. Neither participates in list layout.
private struct PhoneVoiceHoldIndicator: View {
    @Binding var start: ContinuousClock.Instant?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let start {
            TimelineView(.animation(minimumInterval: reduceMotion ? 0.1 : 1.0 / 60)) { _ in
                indicator(elapsed: start.duration(to: .now))
            }
        }
        #if PHONE_INBOX_SNAPSHOTS
        if ["hold", "holdLarge"].contains(PhoneInboxSnapshots.scene) {
            indicator(elapsed: .milliseconds(240))
        }
        #endif
    }

    private func indicator(elapsed: Duration) -> some View {
        let entry = reduceMotion ? 1.0 : min(1, max(0, (elapsed - PhoneCapturePress.cueTime) / .milliseconds(50)))
        return PhoneVoiceHoldBadge(progress: min(1, elapsed / PhoneCapturePress.holdTime))
            .scaleEffect(0.96 + 0.04 * entry)
            .opacity(entry)
    }
}

/// Keep the same small cue while audio starts. Only the live recorder's
/// haptic and timer indicate that the microphone is actually listening.
private struct PhoneVoiceHoldBadge: View {
    var progress: Double?

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                Circle().stroke(.white.opacity(0.22), lineWidth: 2.5)
                Circle().trim(from: 0, to: progress ?? 1)
                    .stroke(Color(red: 0.47, green: 0.72, blue: 1), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                NevenActionIcon.microphone.image(18)
            }
            .frame(width: 32, height: 32)
            Text(progress == nil ? "准备录音" : "按住录音")
                .font(.headline)
        }
        .foregroundStyle(.white)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.leading, 14).padding(.trailing, 20).padding(.vertical, 12)
        .background(Color(red: 0.10, green: 0.12, blue: 0.17).opacity(0.96), in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
}

private enum PhoneVoiceRelease {
    case lift, edit, cancel, interruption, recover, notReady

    static func gesture(_ movement: CGSize) -> Self {
        let left = -movement.width, up = -movement.height
        // Prefer editing near the diagonal. Cancellation requires a deliberate horizontal swipe.
        if left >= 76 && left > 1.25 * abs(movement.height) { return .cancel }
        if up >= 64 && up >= 0.7 * abs(movement.width) { return .edit }
        return .lift
    }

    var hint: String {
        switch self {
        case .edit: "松开继续编辑"
        case .cancel: "松开取消"
        default: "松开保存"
        }
    }
}

private struct PhoneHeldVoiceIndicator: View {
    @ObservedObject var mic: PhoneRecorder
    let action: PhoneVoiceRelease
    let category: CaptureCategory
    let release: (PhoneVoiceRelease) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var transcript: AttributedString {
        var value = AttributedString(mic.liveText)
        if let result = mic.preview, mic.liveText.hasPrefix(result.text) {
            for span in result.intent.timeRanges {
                guard let range = Range(span, in: mic.liveText),
                      let attr = Range<AttributedString.Index>(range, in: value) else { continue }
                value[attr].foregroundColor = RecordTimeColor.scheduled
                value[attr].backgroundColor = RecordTimeColor.scheduled.opacity(0.12)
            }
        }
        return value
    }

    private var destination: some View {
        let tasks = mic.preview?.intent.items ?? []
        let kind: CaptureCategory = tasks.isEmpty ? category : .task
        return HStack(spacing: 9) {
            kind.moduleGlyph.label(tasks.count > 1 ? "\(tasks.count) 项任务" : kind.label, size: 17)
            if let task = tasks.last, let date = task.date {
                Divider().frame(height: 12)
                NevenActionIcon.calendar.label(Capture.deadlineLabel(for: date) + task.precision.suffix(for: date), size: 17)
                    .fontWeight(.regular).foregroundStyle(RecordTimeColor.deadline(date))
            }
        }
        .monospacedDigit()
        .font(.subheadline.weight(.medium))
        .lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("quickVoiceDestination")
    }

    private func direction(_ intent: PhoneVoiceRelease) -> some View {
        let active = action == intent
        let tint: Color = intent == .cancel ? .red : PhonePalette.action
        return Label {
            Text(intent == .cancel ? "左滑取消" : "上滑编辑")
        } icon: {
            NevenActionIcon.send.image(17).rotationEffect(.degrees(intent == .cancel ? -90 : 0))
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(active ? Color.white : Color.secondary)
        .padding(.horizontal, 13).frame(height: 38)
        .background(active ? tint : Color.secondary.opacity(0.09), in: Capsule())
        .scaleEffect(active && !reduceMotion ? 1.05 : 1)
    }

    var body: some View {
        ZStack {
            if mic.phase == .recording {
                Color.black.opacity(0.16).ignoresSafeArea()
                VStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Circle().fill(.red).frame(width: 7, height: 7)
                        Text(String(format: "%02d:%02d", mic.seconds / 60, mic.seconds % 60))
                            .monospacedDigit().font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        PhoneVoiceLevel(levels: mic.levels)
                    }
                    if mic.liveText.isEmpty {
                        Text(mic.message.isEmpty ? "请说话…" : mic.message)
                            .font(.title3).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                    } else {
                        Text(transcript)
                            .font(.title3).lineSpacing(4).lineLimit(5).truncationMode(.head)
                            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                            .accessibilityIdentifier("quickVoiceTranscript")
                    }
                    destination.frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                    Text(action.hint).font(.headline)
                        .foregroundStyle(action == .cancel ? Color.red : .primary)
                    HStack(spacing: 12) {
                        direction(.cancel)
                        Spacer(minLength: 0)
                        direction(.edit)
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .padding(22).frame(maxWidth: 370)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 24, y: 12)
                .padding(.horizontal, 20)
                .animation(reduceMotion ? nil : .snappy(duration: 0.17), value: action)
            } else {
                PhoneVoiceHoldBadge()
            }
        }
        .onChange(of: mic.phase, initial: true) { _, phase in
            if phase != .preparing && phase != .recording { release(.recover) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
            if event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                release(.interruption)
            }
        }
    }
}

private struct PhoneCaptureButton: View {
    let category: CaptureCategory
    @Binding var holdStart: ContinuousClock.Instant?
    let available: Bool
    @Binding var heldVoice: PhoneVoiceRequest?
    let finishing: Bool
    let record: (Bool) -> Void
    let release: (PhoneVoiceRelease) -> Void
    let create: () -> Void

    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("phone.capture.holdHintSeen") private var hintSeen = false
    @State private var showTip = false
    @State private var press = PhoneCapturePress()
    @State private var holdTimer: Task<Void, Never>?
    @GestureState private var touching = false

    private var enabled: Bool { available && scene == .active }
    private var holdingVoice: Bool { heldVoice != nil }

    private var canHold: Bool {
        // First use needs a permission dialog, which interrupts any touch.
        guard #available(iOS 26, *), !voiceOver else { return false }
        #if PHONE_INBOX_SNAPSHOTS
        return true
        #else
        return AVAudioApplication.shared.recordPermission == .granted
        #endif
    }

    var body: some View {
        ZStack {
            if finishing {
                Circle().fill(PhonePalette.action)
                ProgressView().tint(.white).accessibilityLabel("正在转写")
            } else if holdingVoice {
                appearance(elapsed: PhoneCapturePress.holdTime, tip: false)
            } else if let start = press.start {
                TimelineView(.animation(minimumInterval: reduceMotion ? 0.1 : 1.0 / 60)) { _ in
                    appearance(elapsed: start.duration(to: .now), tip: false)
                }
            } else {
                #if PHONE_INBOX_SNAPSHOTS
                if ["hold", "holdLarge"].contains(PhoneInboxSnapshots.scene) {
                    appearance(elapsed: .milliseconds(240), tip: false)
                } else {
                    appearance(elapsed: nil, tip: showTip)
                }
                #else
                appearance(elapsed: nil, tip: showTip)
                #endif
            }
        }
        .frame(width: 60, height: 60)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($touching) { _, down, _ in down = true }
            .onChanged { gesture in
                guard enabled else { return }
                if holdingVoice {
                    let next = PhoneVoiceRelease.gesture(gesture.translation)
                    if heldVoice?.action != next {
                        heldVoice?.action = next
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    return
                }
                showTip = false
                // Gesture timestamps are for relative durations, not wall time.
                let previous = press.start
                press.track(distance: hypot(gesture.translation.width, gesture.translation.height), eventTime: gesture.time)
                if press.start != previous {
                    if let start = press.start { scheduleHold(from: start) }
                    else { stopHoldTimer() }
                }
            }
            .onEnded { gesture in
                guard enabled else { return }
                if holdingVoice {
                    release(PhoneVoiceRelease.gesture(gesture.translation))
                    return
                }
                stopHoldTimer()
                switch press.finish(distance: hypot(gesture.translation.width, gesture.translation.height), eventTime: gesture.time) {
                case .create: create()
                case .voice:
                    // A delayed timer cannot start recording after the finger has lifted.
                    if canHold { release(.notReady) } else { beginVoice() }
                case .cancel: break
                }
            })
        .onChange(of: touching) { _, down in
            if !down {
                if let id = heldVoice?.id {
                    // SwiftUI can reset GestureState before delivering onEnded.
                    Task { @MainActor in
                        await Task.yield()
                        if !touching, heldVoice?.id == id { release(.interruption) }
                    }
                }
                resetPress()
            }
        }
        .onChange(of: enabled) { _, active in
            if !active {
                if holdingVoice { release(.interruption) }
                showTip = false
                stopHoldTimer()
                press.cancel()
            } else if !touching { resetPress() }
        }
        .onDisappear {
            if holdingVoice { release(.interruption) }
            resetPress()
            showTip = false
        }
        #if PHONE_INBOX_SNAPSHOTS
        .task {
            guard PhoneInboxSnapshots.scene == "holdDemo",
                  await PhoneInboxSnapshots.waitForDemo() else { return }
            let start = ContinuousClock.now
            press.track(distance: 0, now: start)
            do { try await Task.sleep(until: start + PhoneCapturePress.cueTime, clock: .continuous) } catch { return }
            holdStart = start
            do { try await Task.sleep(until: start + PhoneCapturePress.holdTime, clock: .continuous) } catch { return }
            resetPress()
            PhoneInboxSnapshots.finishDemo()
        }
        #endif
        .task(id: enabled) {
            guard enabled else { return }
            // Let navigation draw first. Tapping never waits for this task.
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard !touching, !Task.isCancelled else { return }
            PhoneMarkdownEditor.prepareBlankEditor(inset: PhoneEditorLayout.inset)
        }
        .task(id: enabled) {
            guard enabled, !hintSeen else { return }
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            guard !touching, !hintSeen else { return }
            hintSeen = true
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showTip = true }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { showTip = false }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(finishing ? "正在转写" : holdingVoice ? "正在录音" : "新建" + category.label)
        .accessibilityHint(finishing || holdingVoice ? "" : voiceOver ? "可通过操作菜单选择语音录入" : "轻点新建，按住录音")
        .accessibilityIdentifier("phoneNewRecord")
        .accessibilityAction { if enabled { create() } }
        .accessibilityAction(named: Text("语音录入")) { if enabled { beginVoice() } }
    }

    // Schedule from the first drag event, before SwiftUI renders the pressed
    // state. Neither showing the cue nor a slow frame restarts the deadline.
    private func scheduleHold(from start: ContinuousClock.Instant) {
        holdTimer = Task { @MainActor in
            do {
                try await Task.sleep(until: start + PhoneCapturePress.cueTime, clock: .continuous)
                guard enabled, touching, press.start == start, !Task.isCancelled else { return }
                holdStart = start
                try await Task.sleep(until: start + PhoneCapturePress.holdTime, clock: .continuous)
            } catch { return }
            guard enabled, touching, press.start == start, !Task.isCancelled else { return }
            holdStart = nil
            holdTimer = nil
            press.cancel()
            beginVoice(holding: canHold)
        }
    }

    private func stopHoldTimer() {
        holdTimer?.cancel()
        holdTimer = nil
        if holdStart != nil { holdStart = nil }
    }

    private func resetPress() {
        stopHoldTimer()
        press = PhoneCapturePress()
    }

    private func beginVoice(holding: Bool = false) {
        hintSeen = true
        record(holding)
    }

    private func appearance(elapsed: Duration?, tip: Bool) -> some View {
        let elapsedTime = elapsed ?? .zero
        let pressed = elapsed != nil
        let entry = min(1, max(0, elapsedTime / PhoneCapturePress.cueTime))
        let morph = reduceMotion ? (elapsedTime >= PhoneCapturePress.cueTime ? 1.0 : 0.0)
            : min(1, max(0, (elapsedTime - PhoneCapturePress.cueTime) / .milliseconds(100)))
        let scale = reduceMotion || !pressed ? 1.0 : 0.94 + 0.11 * morph
        return ZStack {
            Circle().fill(LinearGradient(colors: [PhonePalette.action, Color(red: 0.24, green: 0.38, blue: 0.91)],
                                         startPoint: .top, endPoint: .bottom))
            Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1)
            NevenActionIcon.add.image(30)
                .opacity(1 - morph).scaleEffect(reduceMotion ? 1 : 1 - morph * 0.35)
            NevenActionIcon.microphone.image(29)
                .opacity(morph).scaleEffect(reduceMotion ? 1 : 0.65 + morph * 0.35)
        }
        .foregroundStyle(.white)
        .frame(width: 60, height: 60)
        .shadow(color: PhonePalette.action.opacity(0.14), radius: 8, y: 3)
        .scaleEffect(scale)
        .background {
            if pressed {
                Circle().fill(PhonePalette.action.opacity(0.16))
                    .scaleEffect(reduceMotion ? 1.24 : 1.12 + 0.16 * entry)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .trailing) {
            if tip {
                HStack(spacing: 7) {
                    NevenActionIcon.microphone.image(17).foregroundStyle(PhonePalette.accent)
                    Text("轻点新建 · 按住录音")
                        .foregroundStyle(PhonePalette.ink)
                }
                .font(.footnote.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 14).frame(minHeight: 38)
                .phoneEditorChrome(Capsule())
                .padding(.trailing, 76)
                .allowsHitTesting(false)
            }
        }
    }
}

private struct PhoneModuleBar: View {
    @Binding var order: String
    let selection: PhonePage
    var showsTitle = false
    var showFirstNames = false
    let select: (PhonePage) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.layoutDirection) private var direction
    @State private var selectionTaps = 0

    static let targetHeight: CGFloat = 52
    private static let inset: CGFloat = 4
    private static let gap: CGFloat = 1

    // Preserve the list's scroll insets, without a second hit target.
    static var clearance: some View {
        Color.clear.frame(height: targetHeight + 2 * inset)
            .accessibilityHidden(true).allowsHitTesting(false)
    }

    var body: some View {
        WorkspaceModuleList(axis: .horizontal, spacing: Self.gap, order: $order, defaults: PhonePage.primaryIDs) { id in
            if let tab = PhonePage(rawValue: id) {
                PhonePageTab(page: tab, selected: selection == tab, showsTitle: showsTitle || showFirstNames) {
                    if tab != selection { selectionTaps &+= 1 }
                    select(tab)
                }
                .accessibilityIdentifier((showsTitle ? "phoneDrawerTab-" : "phoneTab-") + id)
            }
        }
        // Only the controls animate. Never animate list diffs, scroll restoration
        // or editor navigation when the user changes tabs.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selection)
        .background {
            // One continuous selection surface behind all hit targets. Resolve the
            // actual user order, so a long-press reorder also moves the indicator.
            let items = WorkspaceModuleOrder.resolve(order, defaults: PhonePage.primaryIDs)
            if let index = items.firstIndex(of: selection.rawValue) {
                GeometryReader { bounds in
                    let step = (bounds.size.width + Self.gap) / CGFloat(items.count)
                    let offset = CGFloat(index) * step * (direction == .rightToLeft ? -1 : 1)
                    Capsule().fill(PhonePalette.tabSelection)
                        .frame(width: max(0, step - Self.gap))
                        .offset(x: offset)
                        .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.06), value: index)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .sensoryFeedback(.selection, trigger: selectionTaps)
        .padding(Self.inset)
        .frame(maxWidth: 276)
        .background {
            if reduceTransparency {
                Capsule().fill(PhonePalette.surface).overlay { Capsule().strokeBorder(PhonePalette.line) }
            } else {
                Color.clear.phoneEditorChrome(Capsule())
                    .background {
                        // The sky under the tabs can be daylight in dark mode
                        // or midnight in light mode. Keep the glass legible
                        // without recolouring the tabs with every scroll.
                        if selection == .journal && !showsTitle {
                            Capsule().fill(PhonePalette.surface.opacity(0.68))
                        }
                    }
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }
}

/// A regular Button can fire on release after a short reorder drag.
/// Use tap recognition for activation and track contact only for appearance.
private struct PhoneTabPressStyle: PrimitiveButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pressed = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
            .opacity(pressed ? 0.76 : 1)
            .animation(reduceMotion ? nil : pressed
                       ? .easeOut(duration: 0.08) : .snappy(duration: 0.22), value: pressed)
            .onTapGesture { configuration.trigger() }
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressed) { value, state, _ in
                state = hypot(value.translation.width, value.translation.height) < 8
            })
            .accessibilityAction { configuration.trigger() }
    }
}

private struct PhonePageTab: View {
    let page: PhonePage
    let selected: Bool
    let showsTitle: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Group {
                    if let module = page.module {
                        module.glyph(26, selected: selected)
                    } else {
                        NevenActionIcon.tray.image(22)
                    }
                }
                .frame(height: 26)
                .accessibilityHidden(true)
                if showsTitle {
                    Text(page.title)
                        .font(.caption2.weight(selected ? .semibold : .regular))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: PhoneModuleBar.targetHeight)
            .contentShape(Rectangle())
            .foregroundStyle(selected ? PhonePalette.ink : PhonePalette.icon)
        }
        .buttonStyle(PhoneTabPressStyle())
        .accessibilityLabel(page.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { page.label(page.title) }
    }
}

private final class PhoneBrowseMemory {
    var top: [String: UUID] = [:]
    var lastCompletionDates: [String: Date] = [:]
    var selected: [String: UUID] = [:]
    var folded: [String: Set<QuickMemoPeriod>] = [:]
    var visibility: [String: [PhoneListGroup: Bool]] = [:]
}

// Only offer creation if the new record can actually appear in this list.
private struct PhoneEmptyState {
    enum Action { case create, clearTime, showAll, clearQuery, searchAll, endSearch }
    private let icon: SidebarIcon
    let title: String
    let label: String
    let action: Action

    init(scope: PhoneBrowseScope, searching: Bool, hasQuery: Bool) {
        let smart = scope.item?.smart
        if searching {
            icon = .action(.search)
            title = hasQuery ? "没有匹配的记录" : "还没有记录"
            if hasQuery && scope.searchCategory != nil {
                label = "搜索全部记录"
                action = .searchAll
            } else {
                label = hasQuery ? "清除搜索" : "返回列表"
                action = hasQuery ? .clearQuery : .endSearch
            }
        } else if let time = scope.time {
            icon = .action(.calendar)
            title = time.title + "没有匹配的记录"
            label = "清除时间筛选"
            action = .clearTime
        } else if let smart, [.taskCompleted, .taskOverdue, .taskNextSeven, .ideaYesterday, .collectionYesterday,
                              .collectionWeb, .collectionImage, .collectionFile].contains(smart) {
            icon = smart.sidebarIcon
            switch smart {
            case .taskCompleted: title = "还没有已完成的任务"
            case .taskOverdue: title = "没有逾期任务"
            case .taskNextSeven: title = "未来 7 天没有待办"
            case .ideaYesterday: title = "昨天没有新笔记"
            case .collectionYesterday: title = "昨天没有新收藏"
            default: title = "还没有收藏" + smart.title
            }
            label = "查看" + InboxSmartFilter.initial(for: smart.category).title
            action = .showAll
        } else {
            action = .create
            icon = scope.page.module.map(SidebarIcon.module) ?? .tray
            switch scope.page {
            case .task:
                title = smart == .taskAll ? CaptureCategory.task.firstCaptureHint :
                    smart == .taskToday ? "今天没有待办" : smart == .taskTomorrow ? "明天没有待办" : "这里还没有待办"
                label = "添加任务"
            case .collection:
                title = smart == .collectionAll ? CaptureCategory.collection.firstCaptureHint : "这里还没有收藏"
                label = "添加收藏"
            default:
                title = smart == .ideaAll ? CaptureCategory.idea.firstCaptureHint : "这里还没有笔记"
                label = "写笔记"
            }
        }
    }

    @MainActor func view(perform: @escaping (Action) -> Void) -> some View {
        VStack(spacing: 10) {
            icon.glyph(32, selected: false)
                .foregroundStyle(PhonePalette.icon)
                .accessibilityHidden(true)
            Text(title).font(.headline).foregroundStyle(PhonePalette.ink)
            Button { perform(action) } label: {
                Text(label).font(.callout.weight(.medium))
                    .foregroundStyle(PhonePalette.accent)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PhonePressStyle())
            .accessibilityIdentifier("phoneEmptyAction")
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

private struct PhonePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.70 : 1)
            .animation(reduceMotion || configuration.isPressed ? nil : .easeOut(duration: 0.14),
                       value: configuration.isPressed)
    }
}

private struct PhoneDisclosure: View {
    let expanded: Bool
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NevenActionIcon.down.image(16)
            .rotationEffect(.degrees(expanded ? 0 : direction == .rightToLeft ? 90 : -90))
            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: expanded)
            .accessibilityHidden(true)
    }
}

private struct PhoneRecordList: View {
    let memory: PhoneBrowseMemory
    let memoryKey: String
    let tiles: Bool
    @State private var tracking = false
    let content: PhoneListContent
    let placement: TaskCompletionPlacement
    let page: PhonePage
    let selectedFilter: InboxSmartFilter?
    let searching: Bool
    let now: Date
    let calendar: Calendar
    @Binding var visibility: [PhoneListGroup: Bool]
    let reveal: PhoneListReveal?
    let emptyState: PhoneEmptyState?
    let emptyAction: (PhoneEmptyState.Action) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let open: (UUID) -> Void
    let complete: (UUID) -> Void
    let edit: (PhoneRowAction) -> Void
    let remove: (UUID) -> Void
    let postpone: ([UUID: Date], Int) -> Void
    @State private var foldedPeriods = Set<QuickMemoPeriod>()
    @State private var pendingDates: [UUID: Date] = [:]
    @State private var choosingDate = false

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if tiles && !content.isEmpty { grid }
                else { list }
            }
            .coordinateSpace(name: memoryKey)
            .onChange(of: reveal?.id) { _, id in
                if id != nil { memory.top[memoryKey] = reveal?.recordID }
            }
            .task {
                foldedPeriods = memory.folded[memoryKey] ?? []
                if let latest = content.newestCompletion {
                    if latest.date > (memory.lastCompletionDates[memoryKey] ?? .distantPast) {
                        memory.top[memoryKey] = nil
                        visibility[latest.group] = true
                    }
                    memory.lastCompletionDates[memoryKey] = latest.date
                }
                let target = memory.top[memoryKey]
                await Task.yield()
                if !Task.isCancelled, reveal == nil, let target { proxy.scrollTo(target, anchor: .top) }
                await Task.yield()
                tracking = true
            }
            .onChange(of: foldedPeriods) { _, next in memory.folded[memoryKey] = next }
            .task(id: reveal?.id) {
                guard let reveal else { return }
                if let period = content.memos.first(where: { $0.records.contains { $0.id == reveal.recordID } })?.period {
                    foldedPeriods.remove(period)
                }
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(reveal.recordID, anchor: .center)
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), spacing: 10, alignment: .top)],
                      spacing: 10) {
                ForEach(content.memos) { group in
                    ForEach(group.records) { record in
                        tile(record).id(record.id)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }.background(PhonePalette.canvas.ignoresSafeArea())
    }

    private func tile(_ record: Capture) -> some View {
        let text = record.phoneListText
        return Button { open(record.id) } label: {
            CaptureTile(record: record, title: text.title, summary: text.summary)
                .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("phoneTile-" + record.id.uuidString)
        .contextMenu {
            Button { edit(.move(record.id)) } label: { NevenActionIcon.folder.label("移动") }
            Button(role: .destructive) { remove(record.id) } label: { NevenActionIcon.trash.label("删除") }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            let rect = proxy.frame(in: .named(memoryKey))
            return rect.minY <= 1 && rect.maxY > 1
        } action: { atTop in
            if tracking && atTop { memory.top[memoryKey] = record.id }
        }
    }

    private var list: some View {
        List {
            if content.isEmpty, let emptyState {
                emptyState.view(perform: emptyAction)
                    .padding(.top, 46)
                    .phoneListCell()
            }
            if page == .idea || page == .collection {
                ForEach(content.memos) { group in
                    memoGroup(group)
                }
            }
            ForEach(page == .idea || page == .collection ? [] : PhoneListGroup.allCases) { group in
                let count = content.count(group)
                if count > 0 {
                    let expanded = searching || (visibility[group] ?? defaultExpanded(group))
                    card(name: searching ? "搜索结果" : group.title, identifier: group.rawValue, count: count,
                         expanded: expanded, overdue: group == .overdue,
                         toggle: { visibility[group] = !expanded }) {
                        content.ordered(group)
                    }
                }
            }
        }
        .environment(\.defaultMinListRowHeight, 0)
        .listStyle(.plain)
        .contentMargins(.top, 12, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(PhonePalette.canvas.ignoresSafeArea())
    }

    private func regularRows(_ ordered: [Capture]) -> some View {
        ForEach(ordered) { grouped in
            let record = placement.displayed(grouped)
            let last = record.id == ordered.last?.id
            PhoneRecordRow(record: record, justCompleted: placement.holds(record), plainNotes: page == .idea && !searching,
                           searchTerms: content.searchTerms, topic: content.topic(for: record), now: now, calendar: calendar,
                           open: { open(record.id) }, complete: { complete(record.id) },
                           schedule: { edit(.schedule(record.id)) })
                .background(
                    PhonePalette.surface,
                    in: UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: last ? 16 : 0,
                                               bottomTrailingRadius: last ? 16 : 0, topTrailingRadius: 0)
                )
                .overlay(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(PhonePalette.accent.opacity(reveal?.recordID == record.id ? 0.09 : 0))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: reveal?.recordID == record.id)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onGeometryChange(for: Bool.self) { proxy in
                    let rect = proxy.frame(in: .named(memoryKey))
                    return rect.minY <= 1 && rect.maxY > 1
                } action: { atTop in
                    if tracking && atTop { memory.top[memoryKey] = record.id }
                }
                .overlay(alignment: .leading) {
                    if memory.selected[memoryKey] == record.id {
                        Capsule().fill(PhonePalette.accent).frame(width: 3, height: 20).allowsHitTesting(false)
                    }
                }
                .phoneListCell()
                .id(record.id)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Trailing actions are laid out from the outside edge inward.
                    Button(role: .destructive) { remove(record.id) } label: {
                        NevenActionIcon.trash.label("删除")
                    }
                    .tint(.red)
                    Button { edit(.move(record.id)) } label: {
                        NevenActionIcon.folder.label("移动")
                    }
                    .tint(PhonePalette.icon)
                    if record.category == .task && record.archivedTaskStatus == nil && !record.completed {
                        Button { edit(.schedule(record.id)) } label: {
                            NevenActionIcon.calendar.label("改日期")
                        }
                        .tint(PhonePalette.accent)
                    }
                }
        }
    }

    @ViewBuilder
    private func memoGroup(_ group: QuickMemoPeriod.Group) -> some View {
        let expanded = searching || !foldedPeriods.contains(group.period)
        card(name: group.period.title, identifier: group.period.title, count: group.records.count,
             expanded: expanded, overdue: false, toggle: {
            if !foldedPeriods.insert(group.period).inserted { foldedPeriods.remove(group.period) }
        }) { group.records }
    }

    private func defaultExpanded(_ group: PhoneListGroup) -> Bool {
        if group == .completed { return selectedFilter == .taskCompleted }
        return group != .archived
    }

    @ViewBuilder
    private func card(name: String, identifier: String, count: Int, expanded: Bool,
                      overdue: Bool, toggle: @escaping () -> Void, rows: () -> [Capture]) -> some View {
        groupHeader(name, identifier: identifier, count: count, expanded: expanded,
                    overdue: overdue, toggle: toggle)
            .background(PhonePalette.surface, in: UnevenRoundedRectangle(
                topLeadingRadius: 16, bottomLeadingRadius: expanded ? 0 : 16,
                bottomTrailingRadius: expanded ? 0 : 16, topTrailingRadius: 16))
            .phoneListCell()
        if expanded { regularRows(rows()) }
        Color.clear.frame(height: 14).phoneListCell().accessibilityHidden(true)
    }

    private func groupHeader(_ name: String, identifier: String, count: Int, expanded: Bool,
                             overdue: Bool, toggle: @escaping () -> Void) -> some View {
        let fold = { withAnimation(reduceMotion ? nil : .snappy(duration: 0.23), toggle) }
        return HStack(spacing: 2) {
            Button(action: fold) {
                Text(name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(PhonePalette.ink)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .disabled(searching)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(name)
            .accessibilityValue(searching ? "\(count) 条" : "\(count) 条，" + (expanded ? "已展开" : "已折叠"))
            .accessibilityIdentifier("phoneGroup-" + identifier)
            if overdue && expanded && !searching {
                Button {
                    let pending = content.ordered(.overdue).filter { !placement.holds($0) }
                    guard !pending.isEmpty else { return }
                    pendingDates = Dictionary(uniqueKeysWithValues: pending.map { ($0.id, $0.updatedAt) })
                    choosingDate = true
                } label: {
                    Text("顺延").font(.subheadline.weight(.regular))
                        .foregroundStyle(PhonePalette.accent)
                        .frame(minWidth: 46, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("顺延这 \(count) 条逾期任务")
                .accessibilityIdentifier("phonePostponeOverdue")
                .confirmationDialog("顺延这 \(pendingDates.count) 条逾期任务", isPresented: $choosingDate, titleVisibility: .visible) {
                    Button("移到今天") { postpone(pendingDates, 0) }
                    Button("移到明天") { postpone(pendingDates, 1) }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("只调整当前分组，保留原来的时间和重复规则。")
                }
            }
            Button(action: fold) {
                HStack(spacing: 5) {
                    Text(count, format: .number).font(.footnote).monospacedDigit()
                        .contentTransition(.numericText())
                    if !searching {
                        PhoneDisclosure(expanded: expanded)
                    }
                }
                .foregroundStyle(PhonePalette.tertiaryText)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .disabled(searching)
            .accessibilityHidden(true)
        }
        .buttonStyle(PhonePressStyle())
        .padding(.leading, 18).padding(.trailing, 14)
    }
}

private extension View {
    func phoneListCell() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

struct PhoneTaskMark: View {
    let completed: Bool
    var justCompleted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 17
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.32, style: .continuous)
        ZStack {
            shape.strokeBorder(contrast == .increased ? PhonePalette.ink : PhonePalette.checkOutline,
                               lineWidth: contrast == .increased ? 2 : 1.4)
                .opacity(completed ? 0 : 1)
            shape.fill(justCompleted ? PhonePalette.accent : PhonePalette.finished)
                .opacity(completed ? 1 : 0)
            TaskCheckStroke().trim(from: 0, to: completed ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: min(side, 30) * 0.12, lineCap: .round, lineJoin: .round))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: completed)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: completed)
        .frame(width: min(side, 30), height: min(side, 30))
        .accessibilityHidden(true)
    }
}

private struct PhoneRecordRow: View {
    let record: Capture
    let justCompleted: Bool
    var plainNotes = false
    var searchTerms: [String] = []
    @Environment(\.accessibilityReduceMotion) private var reduceCompletionMotion
    let topic: InboxClassificationItem?
    let now: Date
    let calendar: Calendar
    let open: () -> Void
    let complete: () -> Void
    let schedule: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 16.5
    @ScaledMetric(relativeTo: .body) private var firstLine: CGFloat = 21

    private func matchingText(_ text: String) -> Text {
        searchTerms.isEmpty ? Text(text) : Text(InboxSearchMatch.highlight(text, terms: searchTerms))
    }

    private func topicLabel(_ value: InboxClassificationItem) -> some View {
        HStack(spacing: 4) {
            if let look = value.appearance, !look.isDefault {
                value.phoneCategoryIcon.glyph(15, selected: false).foregroundStyle(look.tint ?? RecordTimeColor.metadata)
            }
            matchingText(value.name)
        }
    }

    private var canComplete: Bool { record.category == .task && record.archivedTaskStatus == nil }
    private var muted: Bool { record.completed || record.archivedTaskStatus != nil }
    private var canSchedule: Bool { canComplete && !record.completed }
    // Keep the original date and line height until the row leaves its group.
    private var displayedDate: Date? { justCompleted ? record.dueDate : record.phoneListDate }
    private var dated: Bool { displayedDate != nil }

    var body: some View {
        let text = record.phoneListText
        let omitIcon = plainNotes && record.category == .idea && record.attachment == nil && record.phoneListSymbol == nil
        let host = record.category == .collection ? (record.link ?? record.phonePreviewURL)?.host : nil
        let source = host == text.title ? nil : host
        let excerpt = record.searchExcerpt(primary: text.title, terms: searchTerms)
        HStack(alignment: .top, spacing: 0) {
            if canComplete {
                Button(action: complete) {
                    PhoneTaskMark(completed: record.completed, justCompleted: justCompleted)
                        .frame(width: 44, height: max(44, firstLine + 23))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(record.completed ? "标为未完成" : "标为完成")
                .accessibilityHint(text.title)
            }
            VStack(alignment: .leading, spacing: 0) {
                Button(action: open) {
                    HStack(alignment: .top, spacing: 0) {
                        if !canComplete && !omitIcon {
                            PhoneRowIcon(record: record)
                                .frame(width: 44, height: max(44, firstLine + 23))
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            matchingText(text.title)
                                .font(.system(size: titleSize)).lineSpacing(2)
                                .foregroundStyle(muted ? RecordTimeColor.metadata : PhonePalette.ink)
                                .strikethrough(record.kind == .task && record.completed)
                                .animation(reduceCompletionMotion ? nil : .easeOut(duration: 0.16), value: record.completed)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                .fixedSize(horizontal: false, vertical: true)
                            if record.kind == .task && (record.taskPriorityLabel != nil || record.taskTags?.isEmpty == false) {
                                HStack(spacing: 8) {
                                    if let priority = record.taskPriorityLabel {
                                        NevenActionIcon.priority.label(priority, size: 15)
                                            .foregroundStyle(record.taskPriority == 3 ? PhonePalette.overdue : PhonePalette.accent)
                                    }
                                    if let tags = record.taskTags {
                                        matchingText(tags.map { "#" + $0 }.joined(separator: "  ")).foregroundStyle(RecordTimeColor.metadata)
                                    }
                                }.font(.caption).lineLimit(1)
                            }
                            if let summary = excerpt ?? text.summary, summary != source,
                               excerpt != nil || summary != record.link?.absoluteString {
                                matchingText(summary).font(.footnote).foregroundStyle(PhonePalette.secondaryText)
                                    .lineLimit(typeSize.isAccessibilitySize || excerpt != nil ? 2 : 1)
                            }
                            if record.category == .idea || record.category == .collection {
                                let layout = typeSize.isAccessibilitySize
                                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                                    : AnyLayout(HStackLayout(spacing: 8))
                                layout {
                                    if let source {
                                        matchingText(source).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                                    }
                                    Text(record.createdAt, format: creationFormat).monospacedDigit().layoutPriority(2)
                                    if let topic {
                                        topicLabel(topic).lineLimit(1).frame(maxWidth: .infinity,
                                            alignment: typeSize.isAccessibilitySize ? .leading : .trailing)
                                    }
                                }.font(.footnote).foregroundStyle(RecordTimeColor.metadata)
                            }
                        }
                        .padding(.top, 11)
                        .padding(.bottom, dated ? 0 : 11)
                        .frame(maxWidth: .infinity, minHeight: dated ? 32 : 44, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PhonePressStyle())
                .accessibilityElement(children: .combine)
                if let date = displayedDate {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
                    layout {
                        if canSchedule {
                            Button(action: schedule) { deadline(date) }
                                .buttonStyle(PhonePressStyle()).layoutPriority(1)
                                .accessibilityLabel("修改日期")
                                .accessibilityValue(Capture.exactDeadlineLabel(for: date, calendar: calendar) + record.deadlineSuffix
                                    + (record.taskRecurrence == nil ? "" : "，重复"))
                                .accessibilityIdentifier("phoneListTaskDate")
                        } else {
                            deadline(date)
                        }
                        if let topic {
                            Button(action: open) {
                                topicLabel(topic).font(.footnote)
                                    .foregroundStyle(RecordTimeColor.metadata)
                                    .lineLimit(1)
                                    .padding(.top, 5)
                                    .frame(maxWidth: .infinity, minHeight: 44,
                                           alignment: typeSize.isAccessibilitySize ? .topLeading : .topTrailing)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PhonePressStyle())
                            .accessibilityLabel("分类，" + topic.name)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if canSchedule && !dated {
                Button(action: schedule) {
                    NevenActionIcon.calendar.image(19)
                        .foregroundStyle(RecordTimeColor.metadata)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PhonePressStyle())
                .padding(.trailing, -12)
                .accessibilityLabel("设置日期")
                .accessibilityIdentifier("phoneListTaskDate")
            }
        }
        .padding(.leading, omitIcon ? 16 : 2)
        .padding(.trailing, 14)
    }

    private var creationFormat: Date.FormatStyle {
        if calendar.isDate(record.createdAt, inSameDayAs: now) ||
            calendar.date(byAdding: .day, value: -1, to: now).map({ calendar.isDate(record.createdAt, inSameDayAs: $0) }) == true {
            return .dateTime.hour().minute()
        }
        return memoDateFormat(for: QuickMemoPeriod.containing(record.createdAt, now: now, calendar: calendar))
    }

    private func memoDateFormat(for period: QuickMemoPeriod) -> Date.FormatStyle {
        switch period {
        case .today, .yesterday: .dateTime.hour().minute()
        case .week: .dateTime.weekday(.wide)
        case .month, .recentMonth: .dateTime.month().day()
        case .year: .dateTime.year().month().day()
        }
    }

    private func deadline(_ day: Date) -> some View {
        let label = muted && !justCompleted ? Capture.deadlineLabel(for: day)
            : Capture.relativeDeadlineLabel(for: day, today: now, calendar: calendar) + record.deadlineSuffix
        return HStack(spacing: 8) {
            Text(label).monospacedDigit()
            if record.taskRecurrence != nil && (!muted || justCompleted) {
                NevenActionIcon.recurrence.image(15)
                    .foregroundStyle(RecordTimeColor.metadata).accessibilityHidden(true)
            }
        }
        .font(.footnote)
        .foregroundStyle(record.deadlineColor(now: now, calendar: calendar))
        .padding(.top, 5)
        .frame(minWidth: 52, minHeight: 44, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

private struct PhoneRowIcon: View {
    let record: Capture
    @State private var thumbnail: UIImage?

    private var image: PhonePreviewImage.Source? {
        guard record.archivedTaskStatus == nil else { return nil }
        switch record.attachment {
        case .image(let data): return .data(data)
        case .files(let urls):
            return urls.first { AttachmentFileKind($0) == .image }.map(PhonePreviewImage.Source.file)
        case nil: return nil
        }
    }

    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFill()
                    .frame(width: 30, height: 30)
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(PhonePalette.line, lineWidth: 0.5) }
            } else if let symbol = record.phoneListSymbol {
                SidebarIcon.media(symbol).glyph(20, selected: false).foregroundStyle(PhonePalette.icon)
            } else {
                record.category.moduleGlyph.glyph(20).foregroundStyle(PhonePalette.icon)
            }
        }
        .task(id: image) {
            thumbnail = nil
            guard let image, !Task.isCancelled else { return }
            let preview = await Task.detached(priority: .utility) { image.thumbnail(maxPixels: 100) }.value
            if !Task.isCancelled { thumbnail = preview }
        }
    }
}

struct PhoneScheduleSheet: View {
    let useAutomatic: (() -> Void)?
    let converting: Bool
    let save: (TaskSchedule, TaskSchedule) -> Bool
    @State private var initial: TaskSchedule
    @State private var day: Date
    @State private var precision: CaptureDeadlinePrecision
    @State private var clock: Date
    @State private var recurrence: TaskRecurrence?
    @State private var reminder: Int?
    @State private var failed = false
    @State private var confirmClear = false
    @State private var invalidEnd = false
    @State private var pickingBirthday = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize

    init(initial: TaskSchedule, converting: Bool = false, useAutomatic: (() -> Void)? = nil,
         save: @escaping (TaskSchedule, TaskSchedule) -> Bool) {
        self.useAutomatic = useAutomatic
        self.converting = converting
        self.save = save
        _initial = State(initialValue: initial)
        _day = State(initialValue: initial.date ?? Date())
        _precision = State(initialValue: initial.precision)
        _recurrence = State(initialValue: initial.recurrence)
        _reminder = State(initialValue: initial.reminderMinutes)
        _clock = State(initialValue: initial.precision == .time ? initial.date ?? Date() : Date())
    }

    private var options: some View {
        VStack(spacing: 0) {
            HStack {
                Toggle(isOn: Binding(get: { precision == .time }, set: { enabled in
                    precision = enabled ? .time : .allDay
                })) {
                    NevenActionIcon.clock.label("时间", size: 20)
                }.toggleStyle(.switch).fixedSize().accessibilityIdentifier("phoneDueTime")
                Spacer(minLength: 4)
                if precision == .time {
                    DatePicker("时间", selection: $clock, displayedComponents: .hourAndMinute)
                        .labelsHidden().datePickerStyle(.compact)
                } else if case .period(let text) = precision {
                    NevenActionIcon.clear.button(text) { precision = .allDay }
                        .accessibilityLabel("清除时段，当前为" + text)
                } else {
                    Text("全天").foregroundStyle(PhonePalette.secondaryText)
                }
            }.frame(minHeight: 50)
            Divider()
            TaskReminderRow(precision: precision, minutes: $reminder)
            Divider()
            Menu {
                if let rule = initial.recurrence, rule.lunar == nil, rule != TaskRecurrence(frequency: rule.frequency) {
                    Button("保留原规则 · " + rule.label) { recurrence = rule }
                    Divider()
                }
                Button("不重复") { recurrence = nil }
                ForEach(TaskRecurrence.Frequency.allCases, id: \.self) { frequency in
                    let rule = TaskRecurrence(frequency: frequency)
                    Button(rule.label) { recurrence = rule }
                }
                let lunar = recurrence?.lunar ?? LunarAnniversary.from(day, calendar: calendar)
                Button(TaskRecurrence(lunar: lunar).label) {
                    if recurrence?.lunar == nil && day < calendar.startOfDay(for: Date()),
                       let next = lunar.next(onOrAfter: Date(), calendar: calendar) { day = next }
                    recurrence = TaskRecurrence(lunar: lunar, endDate: recurrence?.endDate)
                }
                Button("选择农历生日…") { pickingBirthday = true }
            } label: {
                HStack {
                    NevenActionIcon.recurrence.label("重复", size: 20).foregroundStyle(.primary)
                    Spacer()
                    Text(recurrence?.label ?? "不重复")
                    NevenActionIcon.selector.image(15)
                }.frame(minHeight: 48).contentShape(Rectangle())
            }.accessibilityIdentifier("phoneDueRepeat")
        }.padding(.horizontal, 16).font(.callout)
            .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        shortcut("今天", icon: .today, offset: 0)
                        shortcut("明天", icon: .sunrise, offset: 1)
                        if converting {
                            Button { apply(nil) } label: {
                                Text("无日期").font(.callout.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
                            }.accessibilityIdentifier("phoneConvertUndated")
                        }
                    }
                    VStack(spacing: 0) {
                        DatePicker("日期", selection: Binding(get: { day }, set: { value in
                            if let rule = recurrence, rule.lunar != nil, !calendar.isDate(value, inSameDayAs: day) {
                                recurrence = TaskRecurrence(lunar: .from(value, calendar: calendar), endDate: rule.endDate)
                            }
                            day = value
                        }), displayedComponents: .date)
                            .datePickerStyle(.graphical).padding(.horizontal, 6)
                        Button { pickingBirthday = true } label: {
                            HStack {
                                Text("农历 " + LunarAnniversary.from(day, calendar: calendar).name)
                                    .foregroundStyle(PhonePalette.secondaryText)
                                Spacer()
                                Text("农历生日")
                                NevenActionIcon.forward.image(15)
                            }.font(.callout).padding(.horizontal, 16).frame(minHeight: 44).contentShape(Rectangle())
                        }.accessibilityIdentifier("phoneLunarBirthday")
                    }
                    .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 18))
                    options
                    if initial.date != nil || useAutomatic != nil {
                        layout {
                            if let useAutomatic {
                                Button {
                                    useAutomatic()
                                    dismiss()
                                } label: {
                                    Text("按内容识别日期")
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .contentShape(Rectangle())
                                }
                            }
                            Button(role: .destructive) {
                                if initial.recurrence != nil { confirmClear = true } else { apply(nil) }
                            } label: {
                                Text(recurrence != nil || initial.recurrence != nil ? "清除日期和重复" : "清除日期")
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .contentShape(Rectangle())
                            }
                        }
                        .font(.callout)
                        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .background(PhonePalette.canvas)
            .navigationTitle(converting ? "转为任务" : "任务日期").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $pickingBirthday) {
                PhoneLunarBirthday(initial: recurrence?.lunar ?? LunarAnniversary.from(day, calendar: calendar)) { lunar, date in
                    day = date
                    recurrence = TaskRecurrence(lunar: lunar, endDate: recurrence?.endDate)
                    pickingBirthday = false
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("确定") { apply(day) } }
            }
        }
        .confirmationDialog("清除日期会同时取消重复。", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除日期和重复", role: .destructive) { apply(nil) }
            Button("取消", role: .cancel) {}
        }
        .alert("日期晚于重复结束日", isPresented: $invalidEnd) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请选择更早的日期，或先调整重复规则。")
        }
        .alert("日期没有保存，请重新打开任务后重试。", isPresented: $failed) {
            Button("好", role: .cancel) {}
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(646), .large])
    }

    private func shortcut(_ title: String, icon: SidebarIcon, offset: Int) -> some View {
        Button {
            let today = calendar.startOfDay(for: Date())
            if let target = calendar.date(byAdding: .day, value: offset, to: today) { apply(target) }
        } label: {
            Label { Text(title) } icon: { icon.glyph(21, selected: false) }
                .font(.callout.weight(.medium))
                .foregroundStyle(PhonePalette.accent)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("点按直接保存日期")
    }

    private func apply(_ date: Date?) {
        if let date, let end = recurrence?.endDate,
           calendar.compare(date, to: end, toGranularity: .day) == .orderedDescending {
            invalidEnd = true
            return
        }
        let selected = date.map { precision.date(on: $0, clock: clock, calendar: calendar) }
        let next = TaskSchedule(date: selected, precision: precision, recurrence: recurrence, reminderMinutes: reminder)
        if save(next, initial) { dismiss() } else { failed = true }
    }
}

private struct PhoneLunarBirthday: View {
    @State private var birthday: LunarAnniversary
    @Environment(\.calendar) private var calendar
    let choose: (LunarAnniversary, Date) -> Void

    init(initial: LunarAnniversary, choose: @escaping (LunarAnniversary, Date) -> Void) {
        _birthday = State(initialValue: initial)
        self.choose = choose
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 0) {
                    Picker("农历月", selection: $birthday.month) {
                        ForEach(LunarAnniversary.months.indices, id: \.self) { i in
                            Text(LunarAnniversary.months[i]).tag(i + 1)
                        }
                    }
                    Picker("农历日", selection: $birthday.day) {
                        ForEach(LunarAnniversary.days.indices, id: \.self) { i in
                            Text(LunarAnniversary.days[i]).tag(i + 1)
                        }
                    }
                }.pickerStyle(.wheel)
                Toggle("闰月", isOn: $birthday.isLeapMonth)
            } footer: {
                if !birthday.fallbackHint.isEmpty { Text(birthday.fallbackHint) }
            }
            if let next = birthday.next(onOrAfter: Date(), calendar: calendar) {
                LabeledContent("下次", value: Capture.exactDeadlineLabel(for: next, calendar: calendar))
                Button("每年" + birthday.name + "重复") { choose(birthday, next) }
                    .frame(maxWidth: .infinity).accessibilityIdentifier("phoneLunarApply")
            }
        }
        .navigationTitle("农历生日").navigationBarTitleDisplayMode(.inline)
    }
}

struct PhoneMoveSheet: View {
    let record: Capture
    let catalog: CaptureBrowseCatalog?
    let save: (String?) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Section { destination(nil, name: "待分类") }
                    .listRowBackground(PhonePalette.surface)
                ForEach(catalog?.sections[record.category.rawValue] ?? []) { section in
                    let items = section.items.filter { $0.smart == nil }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { item in destination(item.id, name: item.name, item: item) }
                        } header: {
                            if !section.isUngrouped {
                                Text(section.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(PhonePalette.icon)
                                    .textCase(nil)
                            }
                        }
                        .listRowBackground(PhonePalette.surface)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .scrollContentBackground(.hidden)
            .background(PhonePalette.canvas)
            .navigationTitle(record.category == .idea ? "移至主题" : "移至分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .alert("记录或分类可能已更改，请重新选择。", isPresented: $failed) {
            Button("好", role: .cancel) {}
        }
        .presentationDetents([.medium, .large])
    }

    private func destination(_ id: String?, name: String, item: InboxClassificationItem? = nil) -> some View {
        let selected = catalog?.topicID(for: record) == id
        return Button {
            if selected || save(id) { dismiss() } else { failed = true }
        } label: {
            HStack(spacing: 10) {
                PhoneCategoryLabel(name: name, icon: item?.phoneCategoryIcon ?? .tray, active: selected, tint: item?.appearance?.tint)
                Spacer(minLength: 4)
                if selected {
                    NevenActionIcon.check.image(17)
                        .foregroundStyle(PhonePalette.accent).accessibilityHidden(true)
                }
            }
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
        .accessibilityLabel(name)
        .accessibilityIdentifier("phoneMove-" + (id ?? "unfiled"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension InboxClassificationItem {
    var phoneCategoryIcon: SidebarIcon {
        smart?.sidebarIcon ?? .topic(symbol)
    }
}

// The drawer and move sheet share the same icon column, including imported emoji names.
private struct PhoneCategoryLabel: View {
    let name: String
    let icon: SidebarIcon
    let active: Bool
    var tint: Color? = nil
    @ScaledMetric(relativeTo: .body) private var glyphSize: CGFloat = 20

    private var leadingEmoji: Character? {
        icon == .folder ? name.topicEmoji : nil
    }

    var body: some View {
        let emoji = leadingEmoji
        let title = emoji == nil ? name : String(name.dropFirst()).trimmingCharacters(in: .whitespaces)
        HStack(spacing: 11) {
            Group {
                if let emoji {
                    Text(String(emoji)).font(.system(size: glyphSize))
                } else {
                    icon.glyph(glyphSize, selected: active)
                }
            }
            .foregroundStyle(tint ?? (active ? PhonePalette.accent : PhonePalette.icon))
            .frame(width: glyphSize * 1.2, height: glyphSize * 1.2)
            .accessibilityHidden(true)
            if !title.isEmpty {
                Text(title)
                    .font(.body.weight(active ? .semibold : .regular))
                    .foregroundStyle(active ? PhonePalette.accent : PhonePalette.ink)
                    .multilineTextAlignment(.leading)
            }
        }
    }
}

private func phoneDrawerDismissGesture(close: @escaping () -> Void) -> some Gesture {
    DragGesture(minimumDistance: 20).onEnded { drag in
        if drag.translation.width < -42 && -drag.translation.width > abs(drag.translation.height) * 1.5 {
            close()
        }
    }
}

private struct DrawerFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private enum PhoneSidebarAddition: String, Identifiable {
    case topic = "分类", section = "分区"
    var id: Self { self }
}

private struct PhoneSidebarNameSheet: View {
    let addition: PhoneSidebarAddition
    let category: CaptureCategory
    @ObservedObject var sync: CaptureFolderSync
    let selected: String?
    let recentSection: String?
    let didCreate: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focused: Bool
    @State private var name = ""
    @State private var sectionID: String?
    @State private var look = TopicAppearance()
    @State private var editingLook = false
    @State private var failure: String?
    @State private var saved = false

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sections: [InboxClassificationSection] {
        (sync.browseCatalog?.sections[category.rawValue] ?? []).filter { !$0.reserved }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(addition.rawValue + "名称", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .onChange(of: name) { failure = nil }
                        .accessibilityIdentifier("phoneSidebarName")
                    if addition == .topic {
                        sectionPicker
                        Button { focused = false; editingLook = true } label: {
                            HStack {
                                Label { Text("图标与颜色") } icon: {
                                    SidebarIcon.topic(look.icon).glyph(22, selected: false)
                                        .foregroundStyle(look.tint ?? PhonePalette.ink)
                                }
                                .foregroundStyle(PhonePalette.ink)
                                Spacer()
                                NevenActionIcon.forward.image(16).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    if let failure {
                        Text(failure).foregroundStyle(PhonePalette.overdue)
                            .accessibilityIdentifier("phoneSidebarError")
                    }
                }
                .listRowBackground(PhonePalette.surface)
            }
            .contentMargins(.top, 12, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(PhonePalette.canvas)
            .navigationTitle("新建" + addition.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("phoneSidebarCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: save)
                        .disabled(title.isEmpty || saved)
                        .accessibilityIdentifier("phoneSidebarConfirm")
                }
            }
        }
        .tint(PhonePalette.accent)
        // A second, large detent lets the keyboard promote and then shrink
        // the sheet while typing, moving the confirmation button under a tap.
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(addition == .topic ? 285 : 180)])
        .sheet(isPresented: $editingLook) {
            EditTopicAppearance(item: .init(id: "", name: title.isEmpty ? "新建分类" : title, appearance: look)) {
                look = $0
                return true
            }
        }
        .interactiveDismissDisabled(!title.isEmpty)
        .onAppear {
            let groups = sections
            sectionID = groups.first { $0.id == recentSection }?.id
                ?? groups.first { $0.items.contains { $0.id == selected } }?.id ?? groups.first?.id
            focused = true
        }
        .onChange(of: sections.map(\.id)) { _, ids in
            guard !saved, addition == .topic, sectionID.map({ ids.contains($0) }) != true else { return }
            sectionID = ids.first
            failure = "分区已变化，请确认后再保存。"
        }
    }

    @ViewBuilder private var sectionPicker: some View {
        let groups = sections
        let value = groups.first { $0.id == sectionID }?.name ?? groups.first?.name
            ?? (category == .idea ? "我的主题" : "我的分类")
        if groups.count > 1 {
            Picker("所属分区", selection: Binding(get: { sectionID ?? groups.first?.id }, set: {
                sectionID = $0
                failure = nil
            })) {
                ForEach(groups) { group in Text(group.name).tag(Optional(group.id)) }
            }
            .pickerStyle(.menu)
            .accessibilityValue(value)
            .accessibilityIdentifier("phoneSidebarSectionPicker")
        } else {
            LabeledContent("所属分区", value: value)
                .accessibilityValue(value)
                .accessibilityIdentifier("phoneSidebarSectionPicker")
        }
    }

    private func save() {
        guard !saved else { return }
        guard !title.isEmpty else {
            failure = "请输入" + addition.rawValue + "名称。"
            focused = true
            return
        }
        do {
            let id = switch addition {
            case .section: try sync.createSidebarSection(title, in: category)
            case .topic: try sync.createSidebarTopic(title, in: category, sectionID: sectionID, appearance: look.saved(after: nil))
            }
            saved = true
            PhoneFeedback.confirm()
            dismiss()
            didCreate(id)
        } catch {
            failure = error.localizedDescription
            focused = true
        }
    }
}

private extension ToolbarContent {
    @ToolbarContentBuilder
    func listToolbarBackground() -> some ToolbarContent {
        if #available(iOS 26, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

private struct DayLeadingToolbar: ToolbarContent {
    @Environment(\.dayPanel) private var panel
    let visible: Bool
    let note: Bool
    let inBoardDetail: Bool
    let open: () -> Void
    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            if visible {
                Button(action: open) {
                    (inBoardDetail ? NevenActionIcon.back : .menu).label(inBoardDetail ? "返回分类" : note ? "切换主题" : "切换分类", size: 22)
                }
                .tint(PhonePalette.ink)
                .accessibilityIdentifier(inBoardDetail ? "phoneBoardBack" : "phoneBrowseCategories")
            }
            if let panel { DayCapsuleButton(link: panel) }
        }
        .listToolbarBackground()
    }
}

private struct PhoneCategoryDrawer<Content: View>: View {
    @Environment(\.dayPanel) private var dayPanel
    let page: PhonePage
    @Binding var moduleOrder: String
    let profile: () -> Void
    let add: (PhoneSidebarAddition) -> Void
    let close: () -> Void
    let selectPage: (PhonePage) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                PhoneProfileHeader(profile: profile) {
                    if let dayPanel { DayCapsuleButton(link: dayPanel) }
                    if let category = page.category, CaptureCategory.filingDestinations.contains(category) {
                        Menu {
                            NevenActionIcon.folderAdd.button("新建分类") { add(.topic) }
                                .accessibilityIdentifier("phoneNewTopic")
                            NevenActionIcon.sectionAdd.button("新建分区") { add(.section) }
                                .accessibilityIdentifier("phoneNewSection")
                        } label: {
                            NevenActionIcon.add.control(24).foregroundStyle(PhonePalette.icon)
                        }
                        .accessibilityLabel("添加分类或分区")
                        .accessibilityIdentifier("phoneDrawerAdd")
                    }
                }
                .zIndex(1)
                content()
            }
            .simultaneousGesture(phoneDrawerDismissGesture(close: close))

            PhoneModuleBar(order: $moduleOrder, selection: page, showsTitle: true, select: selectPage)
                .padding(.vertical, 8)
        }
        .frame(maxHeight: .infinity)
        .background(PhonePalette.drawer, ignoresSafeAreaEdges: .vertical)
        .overlay(alignment: .trailing) {
            Rectangle().fill(PhonePalette.line).frame(width: 1).ignoresSafeArea(.container, edges: .vertical)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, close)
    }
}

private extension InboxClassificationSection {
    func expandedInDrawer(_ visibility: [String: Bool], selected: String?) -> Bool {
        isHeaderless || (visibility[id] ?? (!collapsed || items.contains { $0.id == selected }))
    }
}

private struct PhoneCategoryList: View {
    let sync: CaptureFolderSync
    @ScaledMetric(relativeTo: .subheadline) private var folderSize: CGFloat = 18
    @Namespace private var drawerSpace
    @State private var editingTopic: InboxClassificationItem?
    @State private var frames: [String: CGRect] = [:]
    @GestureState private var drag: (id: String, location: CGPoint)?

    private struct Row: Identifiable {
        let section: InboxClassificationSection
        let item: InboxClassificationItem?
        let frame: CGRect
        var id: String { item?.id ?? section.id }
        var title: String { item?.name ?? section.name }
    }
    private struct Slot {
        let section: String?
        let before: String?
        let y: CGFloat
    }
    private var rows: [Row] {
        sections.flatMap { section -> [Row] in
            var list: [Row] = []
            if let frame = frames[section.id] { list.append(Row(section: section, item: nil, frame: frame)) }
            for item in section.items {
                if let frame = frames[item.id] { list.append(Row(section: section, item: item, frame: frame)) }
            }
            return list
        }
    }

    private func measured<V: View>(_ row: V, section: InboxClassificationSection, item: String? = nil) -> some View {
        let key = item ?? section.id
        return row.id(key)
            .opacity(drag?.id == key ? 0.56 : 1)
            .background(drag?.id == key ? PhonePalette.selection : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .background {
            GeometryReader { proxy in
                Color.clear.preference(key: DrawerFrames.self, value: [key: proxy.frame(in: .named(drawerSpace))])
            }
        }
    }

    private func slot(_ source: Row, y: CGFloat) -> Slot? {
        var slots: [Slot] = []
        let visible = rows
        for section in sections {
            let group = visible.filter { $0.section.id == section.id }
            guard let first = group.first, let last = group.last else { continue }
            if source.item == nil {
                guard !section.isPinned, !section.isUngrouped else { continue }
                slots.append(Slot(section: nil, before: section.id, y: first.frame.minY))
                if section.id == sections.last?.id {
                    slots.append(Slot(section: nil, before: nil, y: last.frame.maxY))
                }
            } else {
                guard section.id == source.section.id || (source.item?.isFilingDestination == true && !section.reserved) else { continue }
                for row in group where row.item != nil {
                    slots.append(Slot(section: section.id, before: row.id, y: row.frame.minY))
                }
                slots.append(Slot(section: section.id, before: nil, y: last.frame.maxY))
            }
        }
        guard let nearest = slots.min(by: { abs($0.y - y) < abs($1.y - y) }),
              abs(nearest.y - y) < (source.item == nil ? .infinity : 54) else { return nil }
        return nearest
    }

    private func iconLayer(_ size: CGSize, proxy: ScrollViewProxy) -> some View {
        let visible = rows
        let edge = drag.map { $0.location.y < 36 ? -1 : ($0.location.y > size.height - 36 ? 1 : 0) } ?? 0
        return ZStack(alignment: .topLeading) {
            ForEach(visible) { row in
                if row.item != nil || !row.section.isOverview {
                    Color.clear.frame(width: 46, height: row.frame.height)
                        .contentShape(Rectangle())
                        .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(drawerSpace))
                            .updating($drag) { value, state, _ in state = (row.id, value.location) }
                            .onEnded { value in
                                let point = value.location
                                guard let category = page.category, point.x >= 0, point.x <= size.width,
                                      point.y >= 0, point.y <= size.height, let dest = slot(row, y: point.y) else { return }
                                if sync.reorderSidebar(row.id, in: category, section: dest.section, before: dest.before) {
                                    if let to = dest.section { visibility[to] = true }
                                    UISelectionFeedbackGenerator().selectionChanged()
                                }
                            })
                        .onTapGesture {
                            if let item = row.item { select(item.id) }
                            else { visibility[row.id] = !row.section.expandedInDrawer(visibility, selected: selected) }
                        }
                        .position(x: row.frame.minX + 22, y: row.frame.midY)
                }
            }
            if let drag, let source = visible.first(where: { $0.id == drag.id }) {
                let y = drag.location.y
                if let target = slot(source, y: y) {
                    Capsule().fill(PhonePalette.accent).frame(width: size.width - 36, height: 2)
                        .overlay(alignment: .leading) { Circle().fill(PhonePalette.accent).frame(width: 7, height: 7) }
                        .position(x: size.width / 2, y: max(4, min(size.height - 4, target.y)))
                }
                Text(source.title).font(.callout.weight(.semibold)).lineLimit(1)
                    .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(PhonePalette.accent, in: Capsule()).shadow(radius: 3, y: 2)
                    .frame(maxWidth: size.width * 0.6)
                    .position(x: size.width * 0.58, y: max(22, min(size.height - 22, y < 52 ? y + 32 : y - 32)))
                    .allowsHitTesting(false)
            }
        }.frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped().accessibilityHidden(true)
            .task(id: edge) {
                guard edge != 0 else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
                    let next = edge < 0 ? rows.last { $0.frame.minY < -1 } : rows.first { $0.frame.maxY > size.height + 1 }
                    guard let next else { return }
                    proxy.scrollTo(next.id, anchor: edge < 0 ? .top : .bottom)
                }
            }
    }

    let page: PhonePage
    let sections: [InboxClassificationSection]
    let selected: String?
    let newSectionID: String?
    let counts: [String: Int]
    @Binding var visibility: [String: Bool]
    let select: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(sections) { section in
                        let expanded = section.expandedInDrawer(visibility, selected: selected)
                        if !section.isHeaderless {
                            let containsSelection = section.items.contains { $0.id == selected }
                            measured(Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                                    visibility[section.id] = !expanded
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    if !section.isOverview {
                                        SidebarIcon.folder.glyph(folderSize, selected: expanded)
                                    }
                                    Text(section.name)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 4)
                                    PhoneDisclosure(expanded: expanded)
                                        .accessibilityHidden(true)
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(!expanded && containsSelection ? PhonePalette.accent : PhonePalette.icon)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain), section: section)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityValue(expanded ? "已展开" : "已折叠")
                        }
                        if section.isUnfiledSection {
                            // A direct button has no drag overlay, including over its icon.
                            Divider().padding(.horizontal, 12).padding(.bottom, 6)
                            ForEach(section.items) { item in categoryRow(item).id(item.id) }
                            Divider().padding(.horizontal, 12).padding(.vertical, 6)
                        } else if expanded {
                            ForEach(section.items) { item in
                                measured(categoryRow(item), section: section, item: item.id)
                            }
                            Color.clear.frame(height: 12).accessibilityHidden(true)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 2)
            }
            .onPreferenceChange(DrawerFrames.self) { frames = $0 }
            .onChange(of: newSectionID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
            .overlay { GeometryReader { geo in iconLayer(geo.size, proxy: proxy) } }
            .sheet(item: $editingTopic) { item in
                EditTopicAppearance(item: item) { look in
                    guard let category = page.category else { return false }
                    do {
                        try sync.styleSidebarTopic(item, in: category, look: look)
                        PhoneFeedback.confirm()
                        return true
                    } catch { return false }
                }
            }
            .coordinateSpace(name: drawerSpace)
            .id(page)
        }
    }

    private func categoryRow(_ item: InboxClassificationItem) -> some View {
        let active = selected == item.id
        let count = counts[item.id, default: 0]
        return Button {
            select(item.id)
        } label: {
            HStack(spacing: 8) {
                PhoneCategoryLabel(name: item.name, icon: item.phoneCategoryIcon, active: active, tint: item.appearance?.tint)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                Spacer(minLength: 4)
                if count > 0, item.smart?.isUnsorted != true {
                    Text(count, format: .number).font(.subheadline).monospacedDigit().lineLimit(1)
                        .layoutPriority(1)
                        .foregroundStyle(active ? PhonePalette.accent : PhonePalette.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            .background(active ? PhonePalette.selection : .clear, in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(PhonePressStyle())
        .padding(.vertical, 1)
        .accessibilityLabel(item.name)
        .accessibilityValue(item.smart?.isUnsorted == true ? "" : "\(count) 条")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("phoneCategory-" + item.id)
        .contextMenu {
            if item.smart == nil {
                NevenActionIcon.palette.button("图标与颜色") { editingTopic = item }
            }
        }
    }
}

enum PhonePalette {
    static let canvas = adaptive(light: 0xf4f3ef, dark: 0x151516)
    static let surface = adaptive(light: 0xffffff, dark: 0x222224)
    static let drawer = adaptive(light: 0xf9f8f5, dark: 0x19191b)
    static let selection = adaptive(light: 0xeceef6, dark: 0x30384f)
    static let line = adaptive(light: 0xe7e6e2, dark: 0x39393b)
    static let accent = adaptive(light: 0x395ddd, dark: 0x93adff)
    static let action = adaptive(light: 0x4c74fa, dark: 0x476cec)
    static let overdue = adaptive(light: 0xc54e3a, dark: 0xff9780)
    static let icon = adaptive(light: 0x646560, dark: 0xbfbfbb)
    static let finished = adaptive(light: 0x6b6c69, dark: 0x99999c)
    static let ink = adaptive(light: 0x1c1d21, dark: 0xf8f7f3)
    static let secondaryText = adaptive(light: 0x62635f, dark: 0xc4c4c0)
    static let tertiaryText = adaptive(light: 0x70716d, dark: 0xaaa9a6)
    static let checkOutline = adaptive(light: 0x94958f, dark: 0x949595)
    static let tabSelection = adaptive(light: 0xebeae6, dark: 0x3a3a3b)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

private extension Capture {
    var phoneListDate: Date? {
        guard category == .task, archivedTaskStatus == nil else { return nil }
        return completed ? taskCompletedAt ?? dueDate : dueDate
    }

    var phoneListSymbol: String? {
        if archivedTaskStatus != nil { return "archivebox" }
        if category == .idea {
            if origin == .watchVoice || origin == .phoneVoice { return "waveform" }
            if attachment != nil { return "doc.text" }
        }
        if category == .collection {
            if case .files(let urls) = attachment, let first = urls.first {
                switch AttachmentFileKind(first) {
                case .image: return "photo"
                case .video: return "film"
                case .audio: return "waveform"
                case .document: return "doc.text"
                }
            }
            if attachment != nil { return "photo" }
            if phonePreviewURL != nil { return "globe" }
        }
        return nil
    }

    // The compact board only needs the title, never parse a whole Markdown
    // body to fill a one-line row.
    var phoneListHeading: (title: String, path: String?) {
        let raw = listHeading(phoneTitle)
        if !raw.contains(where: \.isWhitespace), let url = URL(string: raw), let host = url.host,
           ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            return (host, url.path.count > 1 ? url.path : nil)
        }
        return (raw.split(whereSeparator: \.isNewline).joined(separator: " "), nil)
    }

    var phoneListText: (title: String, summary: String?) {
        let (title, path) = phoneListHeading
        return (title, archivedTaskStatus?.label ?? listSummary(title: title, path: path))
    }
}

// Fired only from successful local actions, never from a sync or a draft write.
@MainActor
enum PhoneFeedback {
    static func confirm() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
    }
}

struct PhoneWatchVoiceList: View {
    @ObservedObject var inbox: PhoneWatchVoiceInbox
    @StateObject private var preview = PhoneVoicePreview()
    @State private var deletion: WatchVoiceRecording?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    private var busy: Bool { inbox.isProcessing || inbox.activeID != nil }

    var body: some View {
        List {
            WatchRecordingEntries(inbox: inbox)
            Section {
                DisclosureGroup("全天记录") {
                    Text("征得在场人同意后，在手表录音页轻点「全天记录」并确认。双指互点两下记任务或笔记，再互点两下保存。全天记录会继续，可随时暂停或结束。")
                    #if BRACKET_PUBLIC_CN
                    Text("由 iPhone 在本机转写。需要 iOS 26 或更高版本和中文语音资源。在日记「这一天」中筛选「全天记录」可查看摘录。")
                    #else
                    Text("默认在 iPhone 转写。可在「智能助手」选择高精度模式，授权 DeepSeek 转写新的完整分段。在日记「这一天」中筛选「全天记录」查看本机摘录。连接 Mac 后会合并已有摘录。")
                    #endif
                    Text("日记仅同步提取的短句，时间取自片段开头，无法区分说话人。处理成功后清理音频，不保留整段对话。")
                }.font(.callout)
            }
            if inbox.pendingItems.isEmpty {
                Section("录音同步") {
                    NevenActionIcon.waveform.label(inbox.status)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(inbox.pendingItems) { item in
                        recording(item)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                deleteButton(item).tint(.red)
                            }
                            .contextMenu { deleteButton(item) }
                    }
                } header: {
                    HStack(spacing: 12) {
                        Text("\(inbox.pendingItems.count) 条待处理")
                        Spacer(minLength: 0)
                        Button {
                            preview.stop()
                            inbox.retryPending()
                        } label: {
                            Text("重试全部").frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .disabled(busy)
                    }
                    .font(.subheadline)
                } footer: {
                    Text("文字保存后或确认未识别到文字时，自动移除录音。左滑可删除待处理的录音。")
                }
            }
            if UIApplication.shared.backgroundRefreshStatus != .available {
                Section("后台接收受限") {
                    Text(ProcessInfo.processInfo.isLowPowerModeEnabled
                         ? "低电量模式可能推迟手表录音转写。"
                         : "请在「设置 → 通用 → 后台 App 刷新」中允许 括号清单 后台接收录音。")
                    if let settings = URL(string: UIApplication.openSettingsURLString) {
                        Link("打开 括号清单 设置", destination: settings)
                    }
                }
            }
        }
        .onAppear { inbox.checkLink() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { inbox.checkLink() } }
        .navigationTitle("手表录音")
        .navigationBarTitleDisplayMode(.inline)
        .tint(PhonePalette.accent)
        .alert("删除这段手表录音？", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { item in
            Button("删除录音", role: .destructive) {
                preview.stop()
                inbox.discard(item.id)
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("录音将从 iPhone 和 Apple Watch 移除，无法恢复。已保存的笔记和任务不受影响。")
        }
        .onReceive(inbox.$isProcessing) { value in if value { preview.stop() } }
        .onChange(of: inbox.pendingItems.map(\.id)) { _, ids in
            if let id = preview.playingID, !ids.contains(id) { preview.stop() }
            if let id = deletion?.id, !ids.contains(id) { deletion = nil }
        }
        .onChange(of: inbox.activeID) { _, id in
            if let id, deletion?.id == id { deletion = nil }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { preview.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            preview.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)) { change in
            if change.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                preview.stop()
            }
        }
        .onDisappear { preview.stop() }
    }

    private func deleteButton(_ item: WatchVoiceRecording) -> some View {
        Button {
            preview.stop()
            deletion = item
        } label: { NevenActionIcon.trash.label("删除") }
        .disabled(inbox.activeID == item.id)
    }

    @ViewBuilder
    private func recording(_ item: WatchVoiceRecording) -> some View {
        let id = item.id
        let timestamp = item.startedAt.formatted(date: .numeric, time: .standard)
        let playing = preview.playingID == id
        let details = VStack(alignment: .leading, spacing: 3) {
            Text((item.isAmbient ? "全天 · " : "") + timestamp).font(.subheadline.weight(.medium)).monospacedDigit()
            Text(inbox.issueLabel(for: id)).font(.footnote).foregroundStyle(PhonePalette.icon)
            if preview.failedID == id {
                Text("暂时无法播放").font(.footnote).foregroundStyle(PhonePalette.overdue)
            }
        }
        let play = Button {
            guard !busy else { return }
            preview.toggle(id, url: inbox.audioURL(for: id))
        } label: {
            (playing ? NevenActionIcon.stop : .play).image(19)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30).background(PhonePalette.action, in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel((playing ? "停止试听 " : "试听 ") + timestamp)
        let retry = Button {
            preview.stop()
            inbox.retry(id)
        } label: {
            Group {
                if inbox.activeID == id { ProgressView() }
                else { Text("重试").font(.subheadline) }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel((inbox.activeID == id ? "处理中 " : "重试 ") + timestamp)

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    details
                    HStack { play; Spacer(); retry }
                }
            } else {
                HStack(spacing: 8) {
                    play
                    details
                    Spacer(minLength: 0)
                    retry
                }
            }
        }
        .buttonStyle(.borderless)
        .disabled(busy)
    }
}

@MainActor
private final class PhoneVoicePreview: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingID: UUID?
    @Published private(set) var failedID: UUID?
    private var player: AVAudioPlayer?

    func toggle(_ id: UUID, url: URL) {
        let wasPlaying = id == playingID
        stop()
        guard !wasPlaying else { return }
        guard let audio = try? AVAudioPlayer(contentsOf: url) else { failedID = id; return }
        audio.delegate = self
        guard audio.play() else { failedID = id; return }
        player = audio
        playingID = id
    }

    func stop() {
        guard player != nil || failedID != nil else { return }
        player?.stop()
        player = nil
        playingID = nil
        failedID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finished(ObjectIdentifier(player), failed: !flag)
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        finished(ObjectIdentifier(player), failed: true)
    }

    private nonisolated func finished(_ token: ObjectIdentifier, failed: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let player, ObjectIdentifier(player) == token else { return }
            let id = playingID
            stop()
            if failed { failedID = id }
        }
    }
}

struct PhoneTrashView: View {
    @ObservedObject var store: CaptureStore
    @State private var pending: DeletedCapture?
    @State private var feedback: String?
    @State private var failure: String?

    var body: some View {
        List {
            if store.recentlyDeleted.isEmpty {
                ContentUnavailableView { NevenActionIcon.trash.label("最近没有删除的记录", size: 42) }
            } else {
                Section {
                    ForEach(store.recentlyDeleted) { entry in
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.record.phoneTitle).lineLimit(2)
                                Text(entry.record.category.label + " · " + expiry(entry))
                                    .font(.caption).foregroundStyle(RecordTimeColor.metadata)
                            }
                            Spacer(minLength: 0)
                            Button {
                                report(store.restoreDeleted(entry.id), "已恢复到" + entry.record.category.label)
                            } label: {
                                Text("恢复").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.borderless).accessibilityHint(entry.record.phoneTitle)
                        }
                        .contentShape(Rectangle())
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { pending = entry } label: {
                                NevenActionIcon.trash.label("彻底删除")
                            }.accessibilityLabel("彻底删除")
                        }
                        .contextMenu {
                            Button(role: .destructive) { pending = entry } label: {
                                NevenActionIcon.trash.label("彻底删除")
                            }
                        }
                    }
                } footer: {
                    Text("本机保留 \(TrashRetention.days) 天，左滑可提前彻底删除。")
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let feedback {
                Text(feedback).font(.callout.weight(.medium)).padding(.horizontal, 18)
                    .padding(.vertical, 12).background(.regularMaterial, in: Capsule()).padding(.bottom, 12)
                    .allowsHitTesting(false)
            }
        }
        .task(id: feedback) {
            guard feedback != nil else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            feedback = nil
        }
        .navigationTitle("最近删除")
        .navigationBarTitleDisplayMode(.inline)
        .alert("彻底删除这条记录？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { entry in
            Button("取消", role: .cancel) {}
            Button("彻底删除", role: .destructive) {
                report(store.purgeDeleted([.init(id: entry.id, updatedAt: entry.deletedAt)]), "已从本机彻底删除")
            }
        } message: { entry in
            Text("「\(entry.record.phoneTitle.prefix(45))」将从本机的最近删除中移除，无法撤销。")
        }
        .alert("最近删除", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func expiry(_ entry: DeletedCapture) -> String {
        let remaining = entry.expiresAt.timeIntervalSinceNow
        return remaining < 86_400 ? "不足 1 天" : "剩余 \(Int(ceil(remaining / 86_400))) 天"
    }

    private func report(_ saved: Bool, _ text: String) {
        if let issue = store.errorMessage {
            failure = issue
            store.clearError()
        } else if saved { feedback = text }
        else { failure = "操作失败，请重新选择记录。" }
    }
}

// Use the system paste control so the clipboard is read only on an
// explicit tap. Match the rest of the toolbar in light and dark appearances.
private struct PhoneEntryPaste: UIViewRepresentable {
    let session: PhoneMarkdownSession

    final class Coordinator: UIResponder {
        weak var session: PhoneMarkdownSession?

        override func paste(itemProviders: [NSItemProvider]) {
            guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
            provider.loadObject(ofClass: NSString.self) { [weak self] value, _ in
                guard let text = value as? String else { return }
                Task { @MainActor in self?.session?.insertPlainText(text) }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        let target = Coordinator()
        target.pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        return target
    }

    func makeUIView(context: Context) -> UIPasteControl {
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconOnly
        configuration.baseForegroundColor = UIColor(PhonePalette.icon)
        configuration.baseBackgroundColor = UIColor(PhonePalette.surface)
        let view = UIPasteControl(configuration: configuration)
        view.target = context.coordinator
        return view
    }

    func updateUIView(_ view: UIPasteControl, context: Context) {
        context.coordinator.session = session
    }
}

/// Drafts are local to their original entry point. Only the send button
/// publishes a record. Dismissing the sheet never queues a sync.
private struct PhoneEntryDraftFile {
    private let url: URL

    init(directory: URL, scope: String) {
        let hash = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        url = directory.appendingPathComponent("EntryDrafts").appendingPathComponent(hash + ".json")
    }

    private init(url: URL) { self.url = url }

    // A swipe-up creates its own draft, even when this list already has
    // unsent text, attachments or a previous dictation.
    func voice(_ id: UUID) -> Self {
        Self(url: url.deletingPathExtension().appendingPathComponent(id.uuidString + ".json"))
    }

    var queuedVoiceIDs: [UUID] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: url.deletingPathExtension(), includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return [] }
        return files.compactMap { file -> (id: UUID, modified: Date)? in
            guard file.pathExtension == "json", let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return nil }
            let attributes = try? file.resourceValues(forKeys: [.contentModificationDateKey])
            return (id, attributes?.contentModificationDate ?? .distantPast)
        }.sorted { $0.modified > $1.modified }.map(\.id)
    }

    func load<Draft: Decodable>(_ type: Draft.Type) -> Draft? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func write<Draft: Encodable>(_ draft: Draft) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(draft).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

/// Quick capture and diary sheets share one panel. Resizing keeps the same
/// live editor, insertion point and keyboard.
private struct PhoneEntryPanel<Content: View, Tools: View>: View {
    let saveLabel: String
    let canSave: Bool
    let save: () -> Void
    var contentHeight: CGFloat = 56
    var extraHeight: CGFloat = 0
    var closeInline: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let tools: () -> Tools
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var minimumHeight: CGFloat = 44

    // Reserve the handle's entire hit area above the first line of editable text.
    private var topInset: CGFloat { typeSize.isAccessibilitySize && closeInline == nil ? 18 : 32 }

    private var compactHeight: CGFloat {
        let controls = topInset + 4 + 44 + 2
        return max(minimumHeight, min(192, contentHeight)) + controls + extraHeight
    }

    private func resize(_ full: Bool) {
        guard !typeSize.isAccessibilitySize, full != expanded else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { expanded = full }
    }

    private var handle: some View {
        Capsule().fill(.tertiary)
            .frame(width: 34, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: topInset)
            .contentShape(Rectangle())
            .onTapGesture {
                if typeSize.isAccessibilitySize { closeInline?() } else { resize(!expanded) }
            }
            // Only a pull from the handle requests a collapse. A downward
            // scroll in the editor should still let the user review earlier lines.
            .simultaneousGesture(DragGesture(minimumDistance: 12, coordinateSpace: .global).onEnded { drag in
                let delta = drag.translation
                if delta.height > 28, delta.height > abs(delta.width) * 1.4 {
                    if expanded { resize(false) } else { closeInline?() }
                }
            })
            .accessibilityElement()
            .accessibilityLabel(typeSize.isAccessibilitySize ? "收起输入框" : "输入区域")
            .accessibilityIdentifier("phoneEntryHandle")
            .accessibilityValue(expanded ? "全屏" : "紧凑")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if typeSize.isAccessibilitySize { closeInline?() } else { resize(!expanded) }
            }
            .accessibilityAdjustableAction { resize($0 == .increment) }
    }

    var body: some View {
        let small = PresentationDetent.height(compactHeight)
        let fullSize = typeSize.isAccessibilitySize
        let panel = VStack(spacing: 4) {
            content()
            HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        tools()
                    }
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(PhonePalette.icon)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: 44)
                Button(action: save) {
                    NevenActionIcon.send.image(21)
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(PhonePalette.action.opacity(canSave ? 1 : 0.27), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(saveLabel)
                .accessibilityIdentifier("phoneSaveNewRecord")
                .disabled(!canSave)
            }
            .padding(.leading, -10)
            .padding(.trailing, -5)
        }
        .padding(.horizontal, PhoneEditorLayout.inset)
        .padding(.top, topInset)
        .padding(.bottom, 2)
        .overlay(alignment: .top) {
            if !fullSize || closeInline != nil { handle }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 16, coordinateSpace: .global).onEnded { gesture in
            let delta = gesture.translation
            if delta.height < -42, -delta.height > abs(delta.width) * 1.4 { resize(true) }
        })
        if let closeInline {
            // Mount in the existing window. WebKit can focus on its first
            // layout, without waiting for a presentation controller.
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.18).ignoresSafeArea()
                    .onTapGesture(perform: closeInline)
                    .accessibilityHidden(true)
                panel
                    .frame(maxWidth: .infinity, maxHeight: expanded || fullSize ? .infinity : compactHeight)
                    .background {
                        UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22)
                            .fill(PhonePalette.surface).ignoresSafeArea(.container, edges: .bottom)
                    }
                    .padding(.top, 6)
            }
            .accessibilityAction(.escape, closeInline)
        } else {
            panel
                .presentationContentInteraction(.scrolls)
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(22)
                .presentationDetents(fullSize ? [.large] : expanded ? [small, .large] : [small], selection: Binding(
                    get: { fullSize || expanded ? .large : small },
                    set: { if !fullSize { expanded = $0 == .large } }
                ))
                .presentationBackground(PhonePalette.surface)
        }
    }
}

private struct PhoneNewEntry: View {
    let target: PhoneBrowseScope
    @ObservedObject private var commands = PhoneEntryCommands.shared
    let store: CaptureStore
    @ObservedObject var sync: CaptureFolderSync
    let journal: JournalTaskDraft?
    let voice: QuickVoiceEdit?
    let close: (() -> Void)?
    let onSaved: (Capture) -> Void

    init(target: PhoneBrowseScope, store: CaptureStore, sync: CaptureFolderSync, journal: JournalTaskDraft? = nil,
         voice: QuickVoiceEdit? = nil, close: (() -> Void)? = nil, onSaved: @escaping (Capture) -> Void) {
        self.target = target
        self.store = store
        self.sync = sync
        self.journal = journal
        self.voice = voice
        self.close = close
        self.onSaved = onSaved
        // "明天" in last week's journal is not a deadline relative to today.
        _automatic = State(initialValue: journal == nil)
        _text = State(initialValue: voice?.text ?? String((journal?.quotation.split(whereSeparator: \.isNewline).first ?? "").prefix(100)))
    }
    @StateObject private var files = PhoneAttachmentDraft()
    @State private var text = ""
    @State private var date: Date?
    @State private var automatic = true
    @State private var precision: CaptureDeadlinePrecision = .allDay
    @State private var recurrence: TaskRecurrence?
    @State private var reminder: Int?
    @State private var entryID = UUID()
    @State private var voiceDate: Date?
    @State private var topicID: String?
    @State private var showToken = false
    @State private var finished = false
    @State private var draftError = false
    @State private var persistedDraft: Draft?
    @Environment(\.scenePhase) private var phase

    private struct Draft: Codable, Equatable {
        let id: UUID
        let text: String
        let topic: String?
        let date: Date?
        let automatic: Bool
        let precision: CaptureDeadlinePrecision
        let recurrence: TaskRecurrence?
        var reminder: Int? = nil
        let attachment: CaptureAttachment?
        let folders: [UUID]
        var voiceDate: Date? = nil
    }

    private var draft: Draft {
        Draft(id: entryID, text: text, topic: topicID, date: date, automatic: automatic,
              precision: precision, recurrence: recurrence, reminder: reminder, attachment: files.attachment, folders: files.importIDs, voiceDate: voiceDate)
    }

    private var baseFile: PhoneEntryDraftFile {
        let scope = journal.map { $0.day + "/" + $0.quotation } ?? target.entryDraftKey
        return PhoneEntryDraftFile(directory: store.localDirectory, scope: scope)
    }

    private var draftFile: PhoneEntryDraftFile {
        voiceDate == nil ? baseFile : baseFile.voice(entryID)
    }

    private func restoredDraft() -> Draft? {
        let base = baseFile
        if journal == nil {
            for id in base.queuedVoiceIDs {
                let file = base.voice(id)
                if store.hasProcessed(id) { try? file.clear(); continue }
                if let saved = file.load(Draft.self), saved.id == id, saved.voiceDate != nil { return saved }
            }
        }
        return base.load(Draft.self)
    }

    private func startEditing(_ seed: QuickVoiceEdit) {
        entryID = seed.draft.id
        voiceDate = seed.draft.date
        let destination = seed.draft.target
        if let item = seed.task {
            topicID = item.topicID
            let fallback = destination.category == .task ? destination.fallbackDay : nil
            let detected = CaptureClassifier.detectedDeadline(in: text, capturedAt: seed.draft.date, defaultDay: fallback)
            // A correction can supersede the first spoken date. In that case,
            // preserve the resolved time until the user changes the date chip.
            automatic = destination.inferDate && (detected?.date ?? fallback) == item.date &&
                (detected?.precision ?? .allDay) == item.precision && detected?.recurrence(in: text) == item.recurrence
            date = automatic ? fallback : item.date
            if !automatic {
                precision = item.precision
                recurrence = item.recurrence
            }
        } else {
            topicID = destination.topicID
        }
        persist()
    }

    private func persist() {
        guard initialized, !finished, !files.isImporting else { return }
        // Debounce, focus loss and sheet dismissal can all observe the same
        // edit. Never repeat a successful disk write during the transition.
        let pending = hasContent ? draft : nil
        guard draftError || pending != persistedDraft || (pending == nil && files.includesImports) else { return }
        do {
            if let pending {
                try draftFile.write(pending)
                if persistedDraft == nil, let voice { try? voice.draft.discard() }
            } else {
                try draftFile.clear()
                if files.includesImports { files.discard() }
            }
            persistedDraft = pending
            draftError = false
        } catch { draftError = true }
    }

    private func finishDraft() {
        finished = true
        if let voice { try? voice.draft.discard() }
        try? draftFile.clear()
    }

    private var match: CaptureClassifier.DeadlineMatch? {
        guard category == .task, automatic, !text.isEmpty else { return nil }
        return CaptureClassifier.detectedDeadline(in: text, capturedAt: voiceDate ?? Date(), defaultDay: date)
    }

    private func proposal(_ match: CaptureClassifier.DeadlineMatch?) -> TaskSchedule {
        if let match {
            return TaskSchedule(date: match.date, precision: match.precision, recurrence: match.recurrence(in: text), reminderMinutes: reminder ?? TaskAlertPlan.intent(text))
        }
        return TaskSchedule(date: date, precision: precision, recurrence: recurrence, reminderMinutes: reminder ?? TaskAlertPlan.intent(text))
    }

    @State private var scheduling = false
    @State private var countdown = false
    @State private var failed = false
    @StateObject private var markdown = PhoneMarkdownSession()
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    private var category: CaptureCategory { target.page.category?.unified ?? .idea }
    private var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || files.attachment != nil
    }

    @State private var initialized = false

    private var prompt: String {
        switch category {
        case .task: "准备做什么？"
        case .collection: "粘贴链接或添加收藏内容"
        case .idea: "写下笔记…"
        case .memo: "记一笔…"
        }
    }

    private var link: URL? {
        category == .collection && !text.isEmpty ? CaptureClassifier.foundLink(in: text) : nil
    }

    private var topics: [InboxClassificationItem] {
        target.sections.flatMap(\.items).filter { $0.smart == nil }
    }

    private var destinationButton: some View {
        CaptureDestinationMenu(category: category, topics: topics, selection: $topicID, expanded: $choosingTopic)
            .accessibilityIdentifier(choosingTopic ? "phoneEntryTopics" : "phoneEntryTopic")
    }

    @State private var choosingTopic = false

    @ViewBuilder private func entryTools(_ suggested: TaskSchedule) -> some View {
        if category == .task {
            Button { markdown.dismissKeyboard(); scheduling = true } label: {
                HStack(spacing: 7) {
                    if suggested.recurrence == nil {
                        NevenActionIcon.calendar.image()
                    } else {
                        NevenActionIcon.recurrence.image().foregroundStyle(RecordTimeColor.metadata)
                    }
                    if let dateLabel = suggested.label {
                        Text(dateLabel).font(.subheadline).fixedSize()
                    }
                }
                .padding(.horizontal, 10)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("任务日期")
            .accessibilityValue([suggested.label ?? (automatic ? "自动识别" : "无日期"),
                                 suggested.recurrence?.label].compactMap { $0 }.joined(separator: "，"))
            .accessibilityIdentifier("phoneEntryDate")
            .foregroundStyle(RecordTimeColor.deadline(suggested.date))
            if suggested.precision == .time && PhoneTodayActivity.canCountDown(suggested.date) {
                Button { countdown.toggle() } label: {
                    NevenActionIcon.timer.image().frame(width: 44, height: 44)
                }
                .foregroundStyle(countdown ? PhonePalette.accent : PhonePalette.icon)
                .accessibilityLabel(countdown ? "取消灵动岛倒计时" : "保存后开启灵动岛倒计时")
                .accessibilityIdentifier("phoneEntryCountdown")
            }
        }
        if category == .collection {
            PhoneEntryPaste(session: markdown)
                .frame(width: 44, height: 44)
                .accessibilityLabel("粘贴链接或文字")
                .accessibilityIdentifier("phoneEntryPaste")
        }
        destinationButton
        PhoneMarkdownFormatMenu(session: markdown, includeLists: category != .idea, prepare: {})
            .accessibilityIdentifier("phoneNewRecordFormat")
        if category == .idea {
            Menu {
                PhoneListFormatActions { markdown.apply($0) }
            } label: {
                NevenActionIcon.list.control()
            }
            .disabled(markdown.isSource)
            .accessibilityLabel("列表")
            .accessibilityIdentifier("phoneNewRecordList")
        }
        PhoneAttachmentButton(draft: files, directory: store.localDirectory, iconOnly: true,
                              allowsCamera: true, prepare: { markdown.dismissKeyboard() }, resumeEditing: { markdown.focus() })
    }

    var body: some View {
        // Use a single parse of this text snapshot for the highlight, schedule
        // button and countdown eligibility. Commit still reads the flushed text.
        let match = match
        let token = match.map { String(text[$0.range]) }
        let proposed = proposal(match)
        let link = link
        let extraHeight: CGFloat = (files.attachment == nil ? 0 : 76) + (link == nil ? 0 : 60) +
            (files.failure == nil && !draftError ? 0 : 44)
        PhoneEntryPanel(saveLabel: "保存" + category.label, canSave: hasContent && !files.isImporting,
                        save: save, contentHeight: text.isEmpty ? 44 : markdown.height, extraHeight: extraHeight,
                        closeInline: close == nil ? nil : closeKeepingDraft) {
            PhoneQuickEntryEditor(text: $text, session: markdown, placeholder: prompt,
                                  deadlineToken: token, onDeadlineTap: { showToken = true })
                .accessibilityLabel(category.label + "内容")
                .accessibilityIdentifier("phoneNewRecordText")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let error = files.failure ?? (draftError ? "草稿未写入，请先保存" : nil) {
                Text(error).font(.caption).foregroundStyle(PhonePalette.overdue).lineLimit(2)
            }
            if let link { EntryLinkCard(url: link).id(link) }
            if let attachment = files.attachment {
                PhoneEditorAttachments(attachment: attachment, directory: store.localDirectory, sync: sync,
                                       editing: true, busy: files.isImporting, remove: files.remove)
                    .frame(height: 72)
            }
        } tools: {
            if choosingTopic { destinationButton } else { entryTools(proposed) }
        }
        .disabled(saving)
        .onChange(of: proposed.date) { _, date in
            if !PhoneTodayActivity.canCountDown(date) { countdown = false }
        }
        .interactiveDismissDisabled(saving || files.isImporting || draftError)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let voice { startEditing(voice); return }
            let destination = target.entryTarget
            topicID = destination.topicID
            persistedDraft = restoredDraft()
            if let saved = persistedDraft, !store.hasProcessed(saved.id) {
                entryID = saved.id
                voiceDate = saved.voiceDate
                text = saved.text
                topicID = topics.first { $0.id == saved.topic }?.id
                date = saved.date
                precision = saved.precision
                automatic = saved.automatic
                recurrence = saved.recurrence
                reminder = saved.reminder
                files.restore(saved.attachment, ids: saved.folders, directory: store.localDirectory)
                return
            }
            guard journal == nil else { return }
            date = destination.fallbackDay
            automatic = destination.inferDate
        }
        .task(id: draft) {
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            persist()
        }
        // Never compete with first focus or active typing for the main thread.
        .task(id: markdown.focused && phase == .active ? draft : nil) {
            guard markdown.focused, phase == .active else { return }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard !finished, !saving, !Task.isCancelled else { return }
            PhoneMarkdownEditor.prepareBlankEditor(inset: PhoneEditorLayout.inset)
        }
        .onChange(of: phase) { _, next in if next != .active { persist() } }
        .onChange(of: phase == .active && !scheduling && !files.isImporting ? commands.pending?.id : nil) { _, id in
            guard close != nil, let id, let request = commands.pending, request.id == id,
                  case .entry(let filter) = request.target else { return }
            // A Home Screen shortcut may request the same type in another
            // scope. Flush the open draft before handing off to that editor.
            if target.item?.smart == filter && target.time == nil {
                commands.pending = nil
                markdown.focus()
            } else {
                // The parent consumes the new action only once this draft is safe.
                closeKeepingDraft()
            }
        }
        .onChange(of: markdown.focused) { _, focused in if !focused { persist() } }
        .onDisappear { persist() }
        .confirmationDialog("已识别任务日期", isPresented: $showToken) {
            Button("修改日期和时间") { markdown.dismissKeyboard(); scheduling = true }
            Button("作为普通文字") { automatic = false; date = nil; precision = .allDay; recurrence = nil; reminder = nil; markdown.focus() }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $scheduling, onDismiss: { markdown.focus() }) {
            PhoneScheduleSheet(initial: proposed, useAutomatic: {
                date = nil; automatic = true; precision = .allDay; recurrence = nil; reminder = nil
            }) { next, _ in
                date = next.date; automatic = false; precision = next.precision; recurrence = next.recurrence; reminder = next.reminderMinutes
                return true
            }
        }
        .alert("保存失败，内容已保留，请重试", isPresented: $failed) { Button("好") {} }
    }

    private func closeKeepingDraft() {
        guard let close, !saving, !finished, !files.isImporting else { return }
        markdown.cancelPendingFocus()
        saving = true
        markdown.flush { ready in
            saving = false
            guard ready else { failed = true; return }
            persist()
            guard !draftError else { return }
            finished = true
            markdown.dismissKeyboard()
            close()
        }
    }

    private func save() {
        guard !saving else { return }
        markdown.cancelPendingFocus()
        saving = true
        markdown.flush { ready in
            saving = false
            guard ready else { failed = true; return }
            commit()
        }
    }

    private func commit() {
        let kind = category.kind(for: text, hasAttachment: files.attachment != nil)
        let topic = topics.first { $0.id == topicID }?.id
        var body = CaptureMarkdown.titleAndBody(text)
        if let journal {
            let details = [body?.markdown ?? "", journal.markdown].filter { !$0.isEmpty }.joined(separator: "\n\n")
            let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
            body = (body?.title ?? (plain.isEmpty ? files.attachment?.title ?? "日记任务" : plain), details)
        }
        guard let record = store.add(text, id: journal?.suggestedID ?? entryID, capturedAt: voiceDate ?? Date(),
                                     kindOverride: kind, attachment: files.attachment,
                                     inferDueDate: category == .task && automatic, fallbackDueDate: date, fallbackPrecision: precision,
                                     reminderMinutes: reminder, taskRecurrence: recurrence, formattedBody: body, topicID: topic,
                                     quickMemoText: category == .idea ? text : nil,
                                     origin: voiceDate != nil ? .phoneVoice : (journal == nil ? .phoneInput : .journalTask))
        else { failed = true; return }
        finishDraft()
        if countdown, record.deadlinePrecision == .time, PhoneTodayActivity.canCountDown(record.dueDate) {
            PhoneTodayActivity.shared.toggleCountdown(record)
        }
        files.finish(keeping: record.attachment)
        onSaved(record)
        if let close {
            markdown.dismissKeyboard()
            close()
        } else {
            dismiss()
        }
    }
}

struct PhoneInsightButton: View {
    let talk: (() -> Void)?
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        // A toolbar item must remain a native Button. Presentation is guarded
        // by the current sheet, so a hold cannot replace itself on finger-up.
        Button(action: action) {
            AIEyeGlyph(size: 22)
                .frame(width: NevenActionIcon.target, height: NevenActionIcon.target)
                .contentShape(Rectangle())
        }
            .tint(PhonePalette.accent)
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.42, maximumDistance: 12).onEnded { _ in
                guard enabled else { return }
                talk?()
            })
            .accessibilityAction(named: "开始连续语音对话") { (talk ?? action)() }
            .accessibilityLabel("打开 括号清单 AI 对话")
            .accessibilityHint("长按开始连续语音对话")
            .accessibilityIdentifier("phoneContextInsight")
    }
}

private struct PhoneDiaryFilters: View {
    @Binding var category: String
    @Binding var source: String
    @Binding var range: HistoryWindow
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if BRACKET_PUBLIC_CN
    private let sources = DiaryActivity.allCases.filter { $0 != .feishuCalendar }.map(\.rawValue) + [DiaryBrowser.manual]
    #else
    private let sources = ["微信", "飞书"] + DiaryActivity.allCases.map(\.rawValue) + [DiaryBrowser.manual, "随手记"]
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    filterHeading("速览")
                    ForEach(HistoryWindow.allCases, id: \.self) { option in
                        filterButton(option.rawValue, icon: option == .all ? .module(.diary) : option.glyphFilter.sidebarIcon,
                                     active: range == option, primary: true) { range = option }
                    }
                    filterHeading("类型")
                    filterButton("全部类型", icon: .action(.grid), active: category.isEmpty) { category = "" }
                    filterButton("工作", icon: .action(.work), active: category == "工作") { category = "工作" }
                    filterButton("生活", icon: .action(.life), active: category == "生活") { category = "生活" }
                    filterHeading("来源")
                    DiarySourcePicker(selection: source, sources: sources) { name, id, icon in
                        filterButton(name, icon: icon, active: source == id) { source = id }
                            .id(id)
                            .onAppear {
                                // Reveal the end of the newly opened group, moving only as far as needed.
                                guard sources.contains(id) else { return }
                                let group = DiarySourceGroup.containing(id)
                                guard sources.last(where: { DiarySourceGroup.containing($0) == group }) == id else { return }
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                    proxy.scrollTo(id)
                                }
                            }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
    }

    private func filterHeading(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(PhonePalette.icon)
            .padding(.horizontal, 12).frame(minHeight: 36).accessibilityAddTraits(.isHeader)
    }

    private func filterButton(_ name: String, icon: SidebarIcon, active: Bool, primary: Bool = false,
                              change: @escaping () -> Void) -> some View {
        Button {
            change()
            close()
        } label: {
            HStack(spacing: 8) {
                PhoneCategoryLabel(name: name, icon: icon, active: primary && active)
                Spacer(minLength: 0)
                if !primary && active {
                    NevenActionIcon.check.image(17)
                        .foregroundStyle(PhonePalette.icon).accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44).padding(.horizontal, 12)
            .background(primary && active ? PhonePalette.selection : .clear, in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(active ? .isSelected : [])
    }
}

// An explicitly installed local preview. It never participates in browse catalogs,
// exports, sync, activity generation, or the real day's editing actions.
private struct PhoneDiaryExample: Decodable {
    struct Illustration: Decodable {
        let minute: Int
        let caption: String
    }
    let day: String
    let lines: [DiaryBrowser.Line]
    let pictures: [Illustration]
    static var url: URL {
        URL.libraryDirectory.appendingPathComponent("DotDiaryPreview.json")
    }
    static func load() -> Self? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 256_000,
              let data = try? Data(contentsOf: url),
              let result = try? JSONDecoder().decode(Self.self, from: data),
              DiaryBrowser.date(result.day) != nil, (1...200).contains(result.lines.count),
              Set(result.lines.map(\.id)).count == result.lines.count,
              result.lines.allSatisfy({ ($0.visit?.minutes ?? 0) >= 0 && ($0.visit?.minutes ?? 0) < 1440 }),
              result.pictures.allSatisfy({ (0..<1440).contains($0.minute) }) else { return nil }
        return result
    }
}

private struct PhoneDiaryPreview: View {
    let example: PhoneDiaryExample
    @State private var lens = DiaryLens.day
    @State private var reading = DiaryReading()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 6) {
                DiaryLensPicker(selection: $lens).padding(.horizontal)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("模拟内容 · 仅本机预览，不写入日记").font(.footnote).foregroundStyle(.secondary)
                                .padding(.horizontal)
                            if lens == .day {
                                DiaryJourneyView(journey: DiaryJourney(lines: example.lines, foldChats: false), photoDay: "",
                                                 examples: example.pictures.enumerated().map {
                                                     DiaryPhoto(id: String($0.offset), minute: $0.element.minute, illustration: $0.element.caption)
                                                 }, context: DiaryDayContext(day: example.day, now: .now, reading: reading),
                                                 jump: { proxy.scrollTo($0, anchor: .top) },
                                                 showChat: { lens = .chat }) { exampleRows($0, embedded: $1) }
                                    .diaryLeaf()
                            } else {
                                exampleRows(example.lines.filter { lens.accepts($0.sources) }).padding(.horizontal)
                            }
                        }.padding(.vertical, 16)
                    }.id(lens)
                }
            }
            .navigationTitle("示例日 · " + example.day).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private func exampleRows(_ group: [DiaryBrowser.Line], embedded: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(group) { line in
                HStack(alignment: .top, spacing: 10) {
                    if !embedded {
                        Text(line.time ?? "").font(.footnote.monospacedDigit()).foregroundStyle(RecordTimeColor.metadata)
                            .frame(width: 46, alignment: .leading).padding(.top, 2)
                        DiaryMarker(symbol: DiaryMarker.symbol(for: line.sources))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(line.sentence).font(.callout).lineSpacing(3).textSelection(.enabled)
                        Text(line.sources.joined(separator: " · ")).font(.caption).foregroundStyle(RecordTimeColor.metadata)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, embedded ? 3 : 0)
            }
        }
    }
}

// Native bar items may outlive the initial light/dark trait of the bar.
// Resolve the template ink from the edge under them, including after a fling.
private struct PhoneDiaryControl: ViewModifier {
    @ObservedObject var edge: DiaryEdgeLight
    let active: Bool
    @Environment(\.colorScheme) private var theme

    func body(content: Content) -> some View {
        content
            .tint(active ? (edge.value.night ? Color.white : .black) : PhonePalette.ink)
            .environment(\.colorScheme, active ? edge.value.appearance : theme)
    }
}

private struct PhoneDiaryBars: ViewModifier {
    @ObservedObject var top: DiaryEdgeLight
    @ObservedObject var bottom: DiaryEdgeLight
    let active: Bool

    func body(content: Content) -> some View {
        let page = content
            .background((active ? bottom.value.color : PhonePalette.canvas).ignoresSafeArea())
            .toolbarBackground(active ? top.value.color : PhonePalette.canvas, for: .navigationBar)
            .toolbarBackground(active ? .visible : .automatic, for: .navigationBar)
            .toolbarColorScheme(active ? top.value.appearance : nil, for: .navigationBar)
        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            page.toolbarColorScheme(active ? top.value.appearance : nil, for: .statusBar)
                .toolbarBackground(active ? top.value.color : PhonePalette.canvas, for: .statusBar)
                .toolbarBackground(active ? .visible : .automatic, for: .statusBar)
        } else {
            page
        }
        #else
        page
        #endif
    }
}

private struct PhoneDiaryWeek: View {
    @Binding var month: Date
    let now: Date
    let dates: Set<String>
    let selected: String
    let allowsEmpty: Bool
    let open: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag: CGFloat = 0

    private var turn: Animation? { reduceMotion ? nil : .snappy(duration: 0.24) }

    private func move(_ weeks: Int) {
        let calendar = DiaryBrowser.calendar
        guard let date = calendar.date(byAdding: .weekOfYear, value: weeks, to: month),
              let first = DiaryReading.week(of: date).first, first <= now else { return }
        withAnimation(turn) { month = min(date, now) }
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let calendar = DiaryBrowser.calendar
            let current = calendar.dateInterval(of: .weekOfYear, for: month)!.start
            let weeks = (-1...1).compactMap { calendar.date(byAdding: .weekOfYear, value: $0, to: current) }
            HStack(spacing: 0) {
                ForEach(weeks, id: \.self) { date in
                    let week = DiaryReading.week(of: date)
                    HStack(spacing: 0) {
                        ForEach(week, id: \.self) { day in dayButton(day) }
                    }
                    .frame(width: width)
                    .background(alignment: .leading) {
                        if let index = week.firstIndex(where: { DiaryBrowser.key($0) == selected }) {
                            Circle().fill(PhonePalette.accent).frame(width: 31, height: 31)
                                .offset(x: width * (CGFloat(index) + 0.5) / 7 - 15.5, y: 5)
                                .animation(turn, value: index)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityHidden(date != current)
                    .allowsHitTesting(date == current)
                    .transition(.identity)
                }
            }
            .frame(height: 62)
            .offset(x: -width + (reduceMotion ? 0 : drag))
            .animation(turn, value: current)
            .gesture(DragGesture(minimumDistance: 12)
                .updating($drag) { value, offset, _ in
                    if abs(value.translation.width) > abs(value.translation.height) {
                        offset = min(width, max(-width, value.translation.width))
                    }
                }
                .onEnded { value in
                    let x = value.predictedEndTranslation.width
                    if abs(x) > max(58, abs(value.translation.height)) { move(x < 0 ? 1 : -1) }
                })
        }
        .frame(height: 62).clipped().contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diaryWeek")
        .accessibilityAction(named: "上一周") { move(-1) }
        .accessibilityAction(named: "下一周") { move(1) }
    }

    private func dayButton(_ day: Date) -> some View {
        let key = DiaryBrowser.key(day)
        let active = key == selected
        let today = key == DiaryBrowser.key(now)
        let marked = dates.contains(key)
        let parts = DiaryBrowser.calendar.dateComponents([.day, .weekday], from: day)
        return Button { open(key) } label: {
            VStack(spacing: 2) {
                Text(["日","一","二","三","四","五","六"][parts.weekday! - 1])
                    .font(.caption2).foregroundStyle(.secondary)
                Text(String(parts.day!)).font(.body.monospacedDigit().weight(active || today ? .semibold : .regular))
                    .foregroundStyle(active ? .white : today ? PhonePalette.accent : PhonePalette.ink)
                    .frame(width: 31, height: 31)
                Circle().fill(marked ? PhonePalette.accent : Color.clear).frame(width: 4, height: 4)
            }.frame(maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!marked && (!allowsEmpty || day > now))
        .accessibilityLabel(DiaryBrowser.title(key, now: now) + (marked ? "，有日记" : ""))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("diaryWeek-" + key)
    }
}

private struct PhoneDiaryPlans<Content: View>: View {
    let day: String
    let rows: [DiaryBrowser.Line]
    let enabled: Bool
    @ViewBuilder let content: ([DiaryBrowser.Line]) -> Content
    @State private var plans: [DiaryBrowser.Line] = []

    var body: some View {
        content(enabled ? plans : [])
            .task(id: [day, String(enabled)] + rows.filter { $0.sources.contains(DiaryActivity.calendar.rawValue) }.map { $0.id.uuidString }) {
                guard enabled else { plans = []; return }
                let result = await PhoneDiaryCalendar.entries(day, excluding: rows)
                if !Task.isCancelled { plans = result }
            }
    }
}

private struct PhoneDiary: View {
    @Environment(\.dayPanel) private var dayPanel
    @State private var showingTranscript = false
    @AppStorage("diary.showPhoneCalendar") private var calendarEnabled = false
    @Environment(\.scenePhase) private var calendarPhase
    @State private var example: PhoneDiaryExample?
    @State private var showingExample = false
    @State private var removeExample = false
    @State private var removingEntry: DiaryRemoval?
    @State private var entryRemovalFailed = false
    @State private var removalFailed = false
    private var sourceScope: DiarySourceFilter { DiarySourceFilter(source) }
    private var lens: DiaryLens { sourceScope.lens }
    @State private var missingOriginal = false
    @ObservedObject var sync: CaptureFolderSync
    let store: CaptureStore
    let live: PhoneDayLive
    @Binding var linkedDay: String?
    @Binding var linkedMatch: UUID?
    @State private var focusedMatch: UUID?
    let now: Date
    let showInsight: (ContextInsightRequest, Bool) -> Void
    let viewRecord: (UUID) -> Void
    @State private var taskDraft: JournalTaskDraft?
    @State private var addedTask: PhoneSaveFeedback?
    @State private var searchText = ""
    @State private var query = ""
    @State private var searching = false
    @FocusState.Binding var queryFocused: Bool
    @Binding var reading: DiaryReading
    let drawer: Bool
    let showDrawer: (Bool) -> Void
    @Binding var category: String
    @Binding var source: String
    @Binding var range: HistoryWindow
    let openGlobalSearch: () -> Void
    @Binding var initialQuery: String?
    @State private var requestedSync = false
    @State private var calendarMode = false
    @State private var weekVisible = false
    @State private var entered = false
    @State private var browsingTimeline = false
    @State private var month = Date()
    @State private var adding: String?
    @State private var needsSync = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var foldAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }

    private var filters: [String] { [category, DiaryBrowser.sourceLabel(source)].filter { !$0.isEmpty } }
    private var immersive: Bool {
        range == .all && filters.isEmpty && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && lens == .day
    }
    private func calendarTitle(_ selected: String, compact: Bool = false) -> String {
        let calendar = DiaryBrowser.calendar
        let day = DiaryBrowser.date(selected) ?? month
        if !calendar.isDate(day, equalTo: month, toGranularity: .weekOfYear) {
            return "\(calendar.component(.month, from: day))月\(calendar.component(.day, from: day))日"
        }
        let year = calendar.component(.year, from: month)
        let number = calendar.component(.month, from: month)
        if compact { return year == calendar.component(.year, from: now) ? "\(number)月" : "\(year).\(number)" }
        return "\(year)年\(number)月"
    }
    private var pages: [String: [DiaryBrowser.Line]] {
        var days = sync.browseCatalog?.diary ?? [:]
        if let provider = sync.browseCatalog?.calendarChoice?.provider {
            days[DiaryBrowser.key(.now)]?.removeAll { line in
                (provider != .apple && line.sources == [DiaryActivity.calendar.rawValue]) ||
                (provider != .feishu && line.sources == [DiaryActivity.feishuCalendar.rawValue])
            }
        }
        days = CaptureBrowseCatalog.DiaryAddition.applying(sync.pendingDiary, to: days)
        for day in Set(sync.pendingDiary.map(\.day)) {
            days[day]?.sort { DiaryBrowser.timeRank($0.time) < DiaryBrowser.timeRank($1.time) }
        }
        let statuses = sync.browseCatalog?.diaryStatus ?? [:]
        return days.filter { day, rows in
            !rows.isEmpty || (lens == .day && filters.isEmpty && statuses[day] != nil)
        }.compactMapValues { rows in
            let matching = rows.filter { line in
                sourceScope.accepts(line.sources) && (category.isEmpty || line.section == category) &&
                    !line.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return matching.isEmpty && (lens != .day || !filters.isEmpty) ? nil : matching
        }
    }

    private func open(_ key: String) {
        visit(key, focusClock: immersive)
    }

    private func visit(_ key: String, focusClock: Bool) {
        calendarMode = false
        reading.open(key, focusClock: focusClock)
        month = DiaryBrowser.date(key) ?? now
    }

    private func add(_ day: String) {
        adding = day
    }

    private func review(_ keys: [String], _ days: [String: [DiaryBrowser.Line]], title: String, voice: Bool = false) {
        var included: [String: [DiaryBrowser.Line]] = [:]
        for day in keys { included[day] = days[day] }
        showInsight(.init(title: ([title] + filters).joined(separator: " · "), days: included), voice)
    }

    var body: some View {
        let timelineDays = pages
        let terms = searchText.split(whereSeparator: \.isWhitespace).map(String.init)
        let days = terms.isEmpty ? timelineDays : matchingDays(in: timelineDays, terms: terms)
        let groups = DiaryBrowser.groups(Array(days.keys), range: range, now: now)
        let keys = groups.flatMap(\.days)
        let allowsEmpty = immersive
        let today = DiaryBrowser.key(now)
        let previousSelection = reading.selected
        let visible = DiaryReading.days(Set(keys), today: today, selected: reading.jump?.day ?? "", includeEmpty: allowsEmpty)
        return NavigationStack {
            browser(keys: keys, days: days, visible: visible, allowsEmpty: allowsEmpty)
        }
        .onChange(of: drawer, initial: true) { _, isOpen in
            // Browsing module tabs in the drawer should not start a sync.
            guard !isOpen, !requestedSync else { return }
            requestedSync = true
            sync.syncNow()
        }
        .onAppear {
            // Dismissing a full-screen photo must not reopen today's page.
            guard !entered || linkedDay != nil else { return }
            entered = true
            example = PhoneDiaryExample.load()
            if let day = linkedDay {
                focusedMatch = linkedMatch
                linkedMatch = nil
                category = ""
                source = ""
                range = .all
                linkedDay = nil
                open(day)
            } else if allowsEmpty && initialQuery == nil {
                open(today)
            } else if visible.contains(reading.selected) {
                open(reading.selected)
            } else if let first = visible.first { open(first) }
            if let initialQuery {
                query = initialQuery
                self.initialQuery = nil
                calendarMode = false
                searching = true
            }
            #if PHONE_INBOX_SNAPSHOTS
            showDiarySnapshot(keys)
            #endif
        }
        .task(id: query) {
            // Keep intermediate IME changes and result jumps out of the keyboard interaction.
            if !query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            }
            searchText = query
        }
        .onChange(of: [range.rawValue, category, source, searchText]) { _, _ in
            if let key = visible.contains(previousSelection) ? previousSelection : visible.first {
                visit(key, focusClock: false)
            }
        }
        .onChange(of: today) { old, _ in
            if allowsEmpty && reading.selected == old && reading.positions.cursors[old] == nil && adding == nil { open(today) }
        }
        .onChange(of: reading.selected) { _, day in month = DiaryBrowser.date(day) ?? now }
        .onChange(of: visible) { _, dates in
            if !dates.contains(reading.selected), let first = dates.first { visit(first, focusClock: false) }
        }
        .sheet(isPresented: $showingTranscript) {
            DayTranscriptView(live: live) { text, task in
                guard store.add(text, kindOverride: task ? .task : .thought, inferDueDate: task,
                                quickMemoText: task ? nil : text, origin: .watchVoice) != nil else { return false }
                sync.syncNow()
                return true
            }
        }
        .sheet(item: $taskDraft) { draft in
            let target = PhoneBrowseScope(page: .task, catalog: sync.browseCatalog, selection: InboxSmartFilter.taskAll.rawValue,
                                          now: now, calendar: .current)
            PhoneNewEntry(target: target, store: store, sync: sync, journal: draft) { task in
                addedTask = PhoneSaveFeedback(recordID: task.id, message: task.savedMessage(), offersView: true)
            }
        }
        .sheet(isPresented: $needsSync) {
            CaptureSyncSettings(sync: sync).phoneSheet(isPresented: $needsSync)
        }
        .sheet(isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } })) {
            if let adding {
                PhoneDiaryComposer(day: adding, category: category, now: now, directory: store.localDirectory) { entry in
                    try sync.appendDiary(entry)
                    if !sourceScope.accepts([]) { source = "" }
                    if !category.isEmpty { category = entry.section }
                    if let date = DiaryBrowser.date(entry.day), !range.contains(date, now: now, calendar: DiaryBrowser.calendar) {
                        range = .all
                    }
                    self.adding = nil
                    open(entry.day)
                }
            }
        }
    }

    private func matchingDays(in days: [String: [DiaryBrowser.Line]], terms: [String]) -> [String: [DiaryBrowser.Line]] {
        var matches: [String: [DiaryBrowser.Line]] = [:]
        for (day, rows) in days {
            let result = rows.filter {
                DiaryBrowser.matches(terms, day: day, sentence: $0.sentence, time: $0.time, section: $0.section,
                                     sources: sourceScope.specific == nil ? DiaryBrowser.sources($0) : [source])
            }
            if !result.isEmpty { matches[day] = result }
        }
        return matches
    }

    private func browser(keys: [String], days: [String: [DiaryBrowser.Line]], visible: [String], allowsEmpty: Bool) -> some View {
        let selected = reading.selected.isEmpty ? (visible.first ?? DiaryBrowser.key(now)) : reading.selected
        let marked = Set(keys)
        let reviewDay = range == .all && searchText.isEmpty && filters.isEmpty
        let lit = allowsEmpty && !calendarMode && !searching
        return VStack(spacing: 0) {
            if searching {
                HStack(spacing: 8) {
                    NevenActionIcon.search.image(20).foregroundStyle(PhonePalette.secondaryText)
                    TextField("搜索日记", text: $query).focused($queryFocused)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search).onSubmit { queryFocused = false }
                        .accessibilityIdentifier("phoneJournalQuery")
                    Button("取消") { queryFocused = false; query = ""; searchText = ""; searching = false }
                        .frame(minWidth: 44, minHeight: 44)
                }
                .padding(.leading, 14).padding(.trailing, 8)
                .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 13))
                .padding(.horizontal, 16).padding(.vertical, 6)
                .task {
                    // The system scope menu restores the old search field's focus
                    // as it dismisses. Let that transition finish first.
                    do { try await Task.sleep(for: .milliseconds(380)) } catch { return }
                    guard searching, !drawer, !queryFocused else { return }
                    queryFocused = true
                }
            }
            if !queryFocused && !calendarMode && (weekVisible || !allowsEmpty) {
                DiaryChrome(edge: reading.positions.top, active: lit) {
                    HStack(spacing: 0) {
                        PhoneDiaryWeek(month: $month, now: now, dates: marked, selected: selected, allowsEmpty: allowsEmpty, open: open)
                        if allowsEmpty {
                            Button {
                                withAnimation(foldAnimation) { calendarMode = true }
                            } label: {
                                NevenActionIcon.calendar.image(20).frame(width: 44, height: 50)
                                    .contentShape(Rectangle())
                            }.accessibilityLabel("打开月历").accessibilityIdentifier("phoneDiaryToggle")
                        }
                    }.padding(.horizontal, 8).padding(.top, 4)
                }.transition(.opacity)
            }
            let chips = [range == .all ? "" : range.rawValue] + filters
            if chips.contains(where: { !$0.isEmpty }) {
                HStack {
                    Text(chips.filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1)
                    Spacer()
                    Button("清除筛选") { range = .all; category = ""; source = "" }
                }.font(.footnote).padding(.horizontal, 22).frame(minHeight: 36)
            }
            if calendarMode {
                ScrollView {
                    VStack(spacing: 6) {
                        DiaryMonthView(month: $month, dates: marked, selected: selected, now: now, allowsEmpty: allowsEmpty, select: { key in withAnimation(foldAnimation) { open(key) } })
                        HStack {
                            Button("回到今天", action: resetToday)
                            Spacer()
                            if example != nil {
                                Button("体验示例日") { calendarMode = false; showingExample = true }
                                    .contextMenu { Button("移除示例", role: .destructive) { removeExample = true } }
                                    .confirmationDialog("仅移除本机示例，保留所有日记。", isPresented: $removeExample, titleVisibility: .visible) {
                                        Button("移除示例", role: .destructive) {
                                            do { try FileManager.default.removeItem(at: PhoneDiaryExample.url); self.example = nil }
                                            catch { removalFailed = true }
                                        }
                                    }
                                    .alert("未能移除示例", isPresented: $removalFailed) { Button("好") {} }
                            }
                        }.font(.callout).padding(.horizontal, 8).frame(minHeight: 44)
                    }
                }.scrollBounceBehavior(.basedOnSize)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.opacity)
            } else if visible.isEmpty {
                ContentUnavailableView {
                    NevenModule.diary.label(searchText.isEmpty ? "没有符合筛选的日记" : "没有找到相关日记", size: 36)
                } actions: {
                    Button("显示全部日记") { resetToday() }
                }.frame(maxHeight: .infinity)
            } else {
                DiaryStream(days: visible, now: now, reading: $reading,
                            firstRecord: allowsEmpty ? days.keys.filter { days[$0]?.isEmpty == false }.min() : nil,
                            summaryLines: { days[$0] ?? [] }, scrolling: { active in
                    browsingTimeline = active
                    if active && !calendarMode, let date = DiaryBrowser.date(reading.selected),
                       !DiaryBrowser.calendar.isDate(date, equalTo: month, toGranularity: .weekOfYear) {
                        withAnimation(foldAnimation) { month = date }
                    }
                }, immersive: allowsEmpty) { day, proxy in
                    timeline(day, days: days, proxy: proxy)
                } recap: { day in
                    let lines = days[day] ?? []
                    if lines.isEmpty {
                        Text(sync.browseCatalog?.diaryStatus?[day]?.label ?? "这一天还没有记录")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        DiaryRecap(lines: lines, source: sourceScope.specific ?? "")
                    }
                }
                .id(allowsEmpty)
                .scrollDismissesKeyboard(.never)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PhoneDiaryBars(top: reading.positions.top, bottom: reading.positions.bottom, active: lit))
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button { showDrawer(true) } label: { NevenActionIcon.menu.image() }
                    .modifier(PhoneDiaryControl(edge: reading.positions.top, active: lit))
                    .accessibilityLabel("日记分类")
                if let dayPanel { DayCapsuleButton(link: dayPanel) }
            }
            ToolbarItem(placement: .principal) {
                calendarHeader(selected: selected)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let addedTask {
                    Menu {
                        PhoneIslandNotice.saved(addedTask, view: { viewRecord(addedTask.recordID) }).menu
                    } label: { NevenModule.task.label("已添加的任务") }
                    .accessibilityIdentifier("phoneJournalTaskMenu")
                } else {
                    PhoneInsightButton(talk: {
                        review(reviewDay ? [selected] : keys, days, title: reviewDay ? selected : range.rawValue, voice: true)
                    }) {
                        review(reviewDay ? [selected] : keys, days, title: reviewDay ? selected : range.rawValue)
                    }.modifier(PhoneDiaryControl(edge: reading.positions.top, active: lit))
                    .disabled(reviewDay ? days[selected]?.isEmpty != false : keys.isEmpty)
                }
                if !searching && !allowsEmpty {
                    BrowseSwitcher(modes: [.timeline, .month], current: calendarMode ? .month : .timeline) { next in
                        withAnimation(foldAnimation) {
                            if next == .month {
                                month = DiaryBrowser.date(selected) ?? now
                                calendarMode = true
                            } else { open(selected) }
                        }
                    }.tint(PhonePalette.ink)
                }
                Button {
                    if searching { queryFocused = true }
                    else { openGlobalSearch() }
                } label: { NevenActionIcon.search.label(searching ? "搜索日记" : "搜索全部记录", size: 22) }
                    .accessibilityIdentifier("phoneDiarySearch")
                    .tint(searching ? PhonePalette.accent : PhonePalette.ink)
            }
        }
        .overlay(alignment: .leading) {
            Color.clear.frame(width: 14).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 24).onEnded {
                    if $0.translation.width > max(40, abs($0.translation.height)) { showDrawer(true) }
                })
        }
        .overlay(alignment: .bottomTrailing) {
            if !queryFocused && !calendarMode {
                Button { add(selected) } label: {
                    NevenActionIcon.add.image(30)
                        .frame(width: 60, height: 60).foregroundStyle(.white)
                        .background(PhonePalette.action, in: Circle())
                        .shadow(color: PhonePalette.action.opacity(0.2), radius: 8, y: 4)
                        .scaleEffect(browsingTimeline && !reduceMotion ? 0.76 : 1, anchor: .bottomTrailing)
                        .opacity(browsingTimeline ? 0.74 : 1)
                        .animation(foldAnimation, value: browsingTimeline)
                        .contentShape(Circle())
                }.accessibilityLabel("补记日记")
                    .padding(.trailing, 20).padding(.bottom, 18)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !queryFocused { PhoneModuleBar.clearance.padding(.bottom, 4) }
        }
        .sheet(isPresented: $showingExample) {
            if let example { PhoneDiaryPreview(example: example) }
        }
        .background {
            if let addedTask {
                PhoneIslandNotice.saved(addedTask, view: { viewRecord(addedTask.recordID) }).delivery
                    .task(id: addedTask.id) {
                        do { try await Task.sleep(for: .seconds(6)) } catch { return }
                        if self.addedTask?.id == addedTask.id { self.addedTask = nil }
                    }
            }
        }
        .diaryRemoval($removingEntry) { item in
            do {
                try sync.appendDiary(.removal(day: item.day, id: item.id))
                if focusedMatch == item.id { focusedMatch = nil }
            } catch { entryRemovalFailed = true }
        }
        .alert("未能保存更改，日记记录已保留", isPresented: $entryRemovalFailed) { Button("好") {} }
        .alert("原记录已移除或尚未同步", isPresented: $missingOriginal) { Button("好") {} }
    }

    private func calendarHeader(selected: String) -> some View {
        let showToday = !calendarMode && !queryFocused && (selected != DiaryBrowser.key(now)
            || !DiaryBrowser.calendar.isDate(month, equalTo: now, toGranularity: .weekOfYear))
        return HStack(spacing: 3) {
            if calendarMode {
                if immersive {
                    Button {
                        withAnimation(foldAnimation) { visit(selected, focusClock: false) }
                    } label: {
                        HStack(spacing: 5) {
                            Text("返回日记").font(.subheadline.weight(.medium))
                            NevenActionIcon.up.image(12)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("diaryCalendarBack")
                } else {
                    Text("日记").font(.headline)
                }
            } else if immersive {
                Button {
                    withAnimation(foldAnimation) {
                        month = DiaryBrowser.date(selected) ?? now
                        weekVisible.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        let date = DiaryBrowser.calendar.dateComponents([.month, .day], from: DiaryBrowser.date(selected) ?? now)
                        ViewThatFits(in: .horizontal) {
                            Text("\(date.month ?? 1)月\(date.day ?? 1)日").fixedSize()
                            Text("\(date.month ?? 1)/\(date.day ?? 1)").lineLimit(1).minimumScaleFactor(0.75)
                        }.font(.subheadline.weight(.semibold))
                        .diaryDateTransition(selected)
                        (weekVisible ? NevenActionIcon.up : .down).image(11)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(DiaryBrowser.title(selected))
                    .accessibilityHint(weekVisible ? "收起周历" : "展开周历")
                    .accessibilityIdentifier("diaryDate")
                    .accessibilityValue(selected)
                    .layoutPriority(1)
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(calendarTitle(selected)).fixedSize()
                    Text(calendarTitle(selected, compact: true))
                        .lineLimit(1).minimumScaleFactor(0.78)
                        .accessibilityLabel(DiaryBrowser.title(selected))
                }.font(.subheadline.weight(.semibold))
            }
            if showToday {
                Button(action: resetToday) {
                    Text(immersive ? (weekVisible && !typeSize.isAccessibilitySize ? "回到此刻" : "此刻") : "今天")
                        .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.78)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .tint(PhonePalette.accent)
                .accessibilityLabel(immersive ? "回到此刻" : "今天")
                .accessibilityIdentifier("diaryToday")
            }
            if immersive && !calendarMode && !weekVisible && !searching && dayPanel == nil && !typeSize.isAccessibilitySize {
                DiaryTimeMenu(guide: reading.positions.guide, day: selected, iconOnly: showToday)
                    .buttonStyle(.plain).foregroundStyle(.primary)
                    .frame(width: showToday ? NevenActionIcon.target : nil)
                    .padding(.leading, showToday ? 0 : 5)
            }
        }
    }

    private func resetToday() {
        queryFocused = false
        searching = false
        query = ""
        searchText = ""
        category = ""
        source = ""
        range = .all
        open(DiaryBrowser.key(now))
    }

    private func timeline(_ day: String, days: [String: [DiaryBrowser.Line]], proxy: ScrollViewProxy) -> some View {
        let lines = days[day] ?? []
        let includePlans = (sync.browseCatalog?.calendarChoice?.provider ?? .apple) == .apple && calendarEnabled && lens == .day && filters.isEmpty && searchText.isEmpty && calendarPhase == .active
        let removed = (sync.browseCatalog?.diaryRemovals?[day] ?? []).union(
            sync.pendingDiary.compactMap { $0.day == day ? $0.removedLine : nil })
        return PhoneDiaryPlans(day: day, rows: lines, enabled: includePlans) { plans in
            timelineContents(day, days: days, normal: lines.filter { !$0.supplemental } + plans.filter { !removed.contains($0.id) },
                             pending: lines.filter(\.supplemental)) { id in
                withAnimation(foldAnimation) { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private func timelineContents(_ day: String, days: [String: [DiaryBrowser.Line]],
                                  normal: [DiaryBrowser.Line], pending: [DiaryBrowser.Line],
                                  jump: @escaping (UUID) -> Void) -> some View {
        let empty = normal.isEmpty && pending.isEmpty
        let setup = empty && sync.folderName == nil && filters.isEmpty && searchText.isEmpty
        return VStack(alignment: .leading, spacing: immersive ? 0 : 12) {
            if immersive {
                journeyView(day, days: days, normal: normal, hint: empty && !setup ? "还没有记录，点右下角的加号补记。" : nil, jump: jump)
            }
            VStack(alignment: .leading, spacing: 12) {
                if let focusedMatch, let match = (normal + pending).first(where: { $0.id == focusedMatch }) {
                    DiarySearchFocus(text: match.sentence) { self.focusedMatch = nil }.padding(.horizontal, 16)
                }
                if lens != .records, filters.isEmpty, let status = sync.browseCatalog?.diaryStatus?[day], empty || status.incomplete {
                    (status.incomplete ? NevenActionIcon.clock : .done).label(status.readingStatus(hasRecords: !empty))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if lens == .day {
                    let suggestions = normal.filter { $0.suggestedTask == true && $0.display?.mode != .hide }
                    if !suggestions.isEmpty {
                        DiaryFollowUps(day: day, lines: suggestions, handled: store.hasProcessed) {
                            taskDraft = .init(day: day, quotation: $0, suggestedID: $1)
                        }.padding(.horizontal, 16)
                    }
                    if setup && day == DiaryBrowser.key(now) {
                        Button { needsSync = true } label: {
                            HStack(spacing: 12) {
                                NevenActionIcon.cloud.image(22).foregroundStyle(PhonePalette.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("连接 Mac 同步日记").font(.headline).foregroundStyle(PhonePalette.ink)
                                    Text("点右下角加号就能写日记。连接后会合并本机日记，也能查看 Mac 自动生成的内容。")
                                        .font(.footnote).foregroundStyle(PhonePalette.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                NevenActionIcon.forward.image(16).foregroundStyle(PhonePalette.tertiaryText)
                            }
                            .padding(16)
                            .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("phoneDiaryConnect")
                    }
                    if !immersive {
                        journeyView(day, days: days, normal: normal, hint: empty ? "还没有记录，点右下角的加号补记。" : nil, jump: jump)
                    }
                } else {
                    lineList(normal, day: day)
                }
                if !pending.isEmpty {
                    DisclosureGroup {
                        lineList(pending, day: day)
                    } label: {
                        Text("补充记录（\(pending.count)）").font(.callout.weight(.medium))
                            .monospacedDigit().foregroundStyle(PhonePalette.ink).frame(minHeight: 44)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
                }
            }.diaryPaper(immersive)
        }
    }

    private func journeyView(_ day: String, days: [String: [DiaryBrowser.Line]], normal: [DiaryBrowser.Line],
                             hint: String?, jump: @escaping (UUID) -> Void) -> some View {
        let carry = filters.isEmpty ? DiaryJourney.carryOver(day: day) { days[$0] ?? [] } : []
        let journey = DiaryJourney(lines: normal, carry: carry, foldChats: !immersive && source.isEmpty && searchText.isEmpty)
        let recording = day == DiaryBrowser.key(now) && !searching ? AnyView(
            DayRecordingCard(live: live) { showingTranscript = true }
        ) : nil
        let context = immersive ? DiaryDayContext(day: day, now: now, reading: reading, live: recording) : nil
        return DiaryJourneyView(journey: journey, photoDay: filters.isEmpty && searchText.isEmpty ? day : "",
                                emptyHint: sync.browseCatalog?.diaryStatus?[day] == nil ? hint : nil,
                                context: context, jump: jump, showChat: {
                                    source = DiarySourceGroup.chat.rawValue
                                    visit(day, focusClock: false)
                                }) { group, embedded in
            lineList(group, day: day, embedded: embedded, inGroup: !embedded)
        }
    }

    @ViewBuilder private func lineList(_ lines: [DiaryBrowser.Line], day: String, embedded: Bool = false, inGroup: Bool = false) -> some View {
        let stacked = inGroup || typeSize.isAccessibilitySize
        if !lines.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    HStack(alignment: .top, spacing: 8) {
                        if !embedded && !stacked {
                            Text(line.time ?? "").font(.footnote.monospacedDigit())
                                .foregroundStyle(RecordTimeColor.metadata).lineLimit(1).minimumScaleFactor(0.8)
                                .frame(width: 46, alignment: .trailing).padding(.top, 3)
                            DiaryMarker(symbol: DiaryMarker.symbol(for: line.sources)).padding(.top, 1)
                        }
                        let suggestedID = lens != .day && line.suggestedTask == true ? DayRecordingDigest.taskID(line.id) : nil
                        let handled = suggestedID.map { store.hasProcessed($0) } ?? false
                        VStack(alignment: .leading, spacing: 7) {
                            if !embedded && stacked, let time = line.time {
                                Text(time).font(.footnote.monospacedDigit()).foregroundStyle(RecordTimeColor.metadata)
                            }
                            Text(embedded && DiaryStory.calendarOnly(line.sources) ? DiaryStory.body(line) : line.sentence)
                                .font(immersive && embedded ? .body : .callout)
                                .lineSpacing(4).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            let uploading = sync.pendingDiary.contains { $0.id == line.id }
                            let details = DiaryBrowser.sources(line).map(DiaryBrowser.sourceLabel)
                            let captions = ([line.section] + details + (uploading ? [sync.folderName == nil ? "已存本机" : "待同步至 Mac"] : [])).filter { !$0.isEmpty }
                            if !captions.isEmpty {
                                Text(captions.joined(separator: " · ")).font(.footnote).foregroundStyle(RecordTimeColor.metadata)
                            }
                            if (lens == .records || (immersive && inGroup)) && DiaryLens.isCapture(line.sources) {
                                Button {
                                    if let id = DiaryJourney.original(line.id, day: day, records: store.records) {
                                        viewRecord(id)
                                    } else { missingOriginal = true }
                                } label: {
                                    NevenActionIcon.external.label("查看原记录", size: 15).font(.footnote.weight(.medium))
                                }.tint(PhonePalette.accent).frame(minHeight: 32)
                            }
                            if let suggestedID {
                                if handled {
                                    NevenActionIcon.check.label("已处理", size: 15).foregroundStyle(.secondary).font(.footnote)
                                } else {
                                    Button("建议设为任务") {
                                        taskDraft = .init(day: day, quotation: line.sentence, suggestedID: suggestedID)
                                    }.font(.subheadline.weight(.medium)).tint(PhonePalette.accent)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if lens != .day && suggestedID == nil {
                            Button { taskDraft = .init(day: day, quotation: line.sentence) } label: {
                                NevenModule.task.glyph(20)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .foregroundStyle(PhonePalette.secondaryText)
                            .accessibilityLabel("设为任务").accessibilityIdentifier("phoneDiaryTask")
                            .padding(.top, -11).padding(.trailing, -10)
                        }
                    }
                    .padding(.vertical, embedded ? 3 : (inGroup ? 9 : 13))
                    .contentShape(Rectangle())
                    .contextMenu {
                        if DiaryStory.canChooseDisplay(line.sources) {
                            DiaryDisplayMenu(current: line.display?.mode) { mode in
                                do { try sync.appendDiary(.presentation(day: day, id: line.id, mode: mode)) }
                                catch { entryRemovalFailed = true }
                            }
                        }
                        NevenActionIcon.trash.button("删除日记记录", role: .destructive) {
                            removingEntry = .init(day: day, id: line.id, sentence: line.sentence)
                        }
                    }
                    .accessibilityAction(named: "删除日记记录") {
                        removingEntry = .init(day: day, id: line.id, sentence: line.sentence)
                    }
                    .background(alignment: .topLeading) {
                        if !embedded {
                            if stacked {
                                if line.id != lines.first?.id { Divider() }
                            } else {
                                DiaryRail(first: line.id == lines.first?.id, last: line.id == lines.last?.id, center: 24)
                                    .padding(.leading, 63.5)
                            }
                        }
                    }
                }
            }.padding(.vertical, embedded || inGroup ? 0 : 6).padding(.leading, embedded || inGroup ? 0 : (stacked ? 16 : 10)).padding(.trailing, embedded || inGroup ? 6 : 16)
                .background(embedded ? Color.clear : PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

private struct PhoneDiaryComposer: View {
    private struct Draft: Codable, Equatable {
        let id: UUID
        var text: String
        var date: Date
        var category: String
        var timed: Bool
    }

    let save: (CaptureBrowseCatalog.DiaryAddition) throws -> Void
    private let file: PhoneEntryDraftFile
    @Environment(\.scenePhase) private var phase
    @State private var draft: Draft
    @State private var finished = false
    @State private var draftError = false
    @State private var error = false
    @FocusState private var focused: Bool

    init(day: String, category: String, now: Date, directory: URL,
         save: @escaping (CaptureBrowseCatalog.DiaryAddition) throws -> Void) {
        self.save = save
        // Changing the date in the editor must not orphan the original draft.
        file = PhoneEntryDraftFile(directory: directory, scope: "diary/" + day)
        let today = DiaryBrowser.key(now) == day
        _draft = State(initialValue: file.load(Draft.self) ?? Draft(
            id: UUID(), text: "", date: today ? now : DiaryBrowser.date(day) ?? now,
            category: category.isEmpty ? "生活" : category, timed: today))
    }

    private func persist() {
        guard !finished else { return }
        do {
            if isEmpty { try file.clear() }
            else { try file.write(draft) }
            draftError = false
        } catch { draftError = true }
    }

    @State private var selectingDate = false
    private var isEmpty: Bool { draft.text.allSatisfy(\.isWhitespace) }
    private var dayLabel: String {
        let date = draft.date
        let calendar = DiaryBrowser.calendar
        if calendar.isDateInToday(date) { return "今天" }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let prefix = calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? "" : "\(calendar.component(.year, from: date))年"
        return prefix + "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日"
    }

    private func submit() {
        guard !isEmpty, !finished else { return }
        let c = DiaryBrowser.calendar.dateComponents([.hour, .minute], from: draft.date)
        let minute: Int? = draft.timed ? (c.hour ?? 0) * 60 + (c.minute ?? 0) : nil
        do {
            try save(.init(id: draft.id, day: DiaryBrowser.key(draft.date), section: draft.category, minute: minute,
                           sentence: draft.text.trimmingCharacters(in: .whitespacesAndNewlines)))
            finished = true
            try? file.clear()
        } catch { self.error = true }
    }

    var body: some View {
        PhoneEntryPanel(saveLabel: "添加", canSave: !isEmpty, save: submit,
                        extraHeight: error || draftError ? 32 : 0) {
            TextEditor(text: $draft.text)
                .focused($focused)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, -5)
                .padding(.top, -4)
                .overlay(alignment: .topLeading) {
                    if draft.text.isEmpty {
                        Text("记下这一天发生的事…").foregroundStyle(.tertiary).padding(.top, 4)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("补记日记")
                .accessibilityIdentifier("phoneDiaryInput")
            if error || draftError {
                Text(error ? "保存失败，请重试。" : "草稿未写入，请先保存。")
                    .font(.caption).foregroundStyle(PhonePalette.overdue)
            }
        } tools: {
            Button {
                focused = false
                selectingDate = true
            } label: {
                HStack(spacing: 7) {
                    NevenActionIcon.calendar.image(18)
                    Text(dayLabel).font(.subheadline)
                    if draft.timed { Text(draft.date, style: .time).font(.subheadline.monospacedDigit()) }
                }
                .fixedSize().padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("phoneDiaryWhen")
            .foregroundStyle(RecordTimeColor.scheduled)
            Menu {
                Picker("类型", selection: $draft.category) {
                    Text("工作").tag("工作")
                    Text("生活").tag("生活")
                }
            } label: {
                HStack(spacing: 6) {
                    (draft.category == "工作" ? NevenActionIcon.work : .life).image()
                    Text(draft.category).font(.subheadline)
                }.fixedSize().padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("phoneDiarySection")
        }
        .interactiveDismissDisabled(draftError)
        .task(id: draft) {
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            persist()
        }
        .onChange(of: phase) { _, next in if next != .active { persist() } }
        .onDisappear { persist() }
        .sheet(isPresented: $selectingDate, onDismiss: { focused = true }) {
            NavigationStack {
                Form {
                    DatePicker("日期", selection: $draft.date, in: ...Date(), displayedComponents: .date)
                    Toggle("记录时间", isOn: $draft.timed)
                    if draft.timed { DatePicker("时间", selection: $draft.date, displayedComponents: .hourAndMinute) }
                }
                .navigationTitle("日记时间").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { selectingDate = false } }
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear { focused = true }
        .environment(\.timeZone, DiaryBrowser.calendar.timeZone)
        .environment(\.locale, Locale(identifier: "zh_CN"))
    }
}

private struct PhoneTaskMonth: View {
    let records: [Capture]
    @Binding var selected: Date
    let now: Date
    let topic: (Capture) -> InboxClassificationItem?
    let open: (Capture) -> Void
    let create: (Date) -> Void
    let complete: (UUID) -> Void
    let schedule: (UUID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let period = TaskCalendarPeriod.month

    var body: some View {
        let calendar = period.calendar
        let dates = period.dates(containing: selected)
        let byDate = Dictionary(grouping: records.filter { record in
            guard record.archivedTaskStatus == nil, let date = record.dueDate,
                  let start = dates.first, let end = dates.last else { return false }
            return date >= start && calendar.compare(date, to: end, toGranularity: .day) != .orderedDescending
        }) { calendar.startOfDay(for: $0.dueDate ?? selected) }
        let tasks = (byDate[calendar.startOfDay(for: selected)] ?? []).sorted {
            if $0.completed != $1.completed { return !$0.completed }
            if $0.dueDate != $1.dueDate { return ($0.dueDate ?? selected) < ($1.dueDate ?? selected) }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    Text(period.title(containing: selected)).font(.headline)
                    Spacer()
                    Button { choose(period.step(-1, from: selected)) } label: {
                        NevenActionIcon.back.control(target: 44)
                    }.accessibilityLabel("上个月")
                    Button("今天") { choose(now) }.frame(minHeight: 44)
                    Button { choose(period.step(1, from: selected)) } label: {
                        NevenActionIcon.forward.control(target: 44)
                    }.accessibilityLabel("下个月")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: 7), spacing: 1) {
                    ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) {
                        Text($0).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(dates, id: \.self) { date in
                        day(date, tasks: byDate[date] ?? [])
                    }
                }
                .padding(.vertical, 8)
                .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
                HStack {
                    Text(calendarText(selected, format: "\(month: .defaultDigits)月\(day: .defaultDigits)日 \(weekday: .wide)"))
                        .font(.headline)
                    Spacer()
                    Button { create(selected) } label: {
                        NevenActionIcon.add.control()
                    }.accessibilityLabel("添加当天任务").accessibilityIdentifier("phoneMonthAdd")
                }
                if tasks.isEmpty {
                    Text("当天没有任务").foregroundStyle(.secondary).padding(.vertical)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(tasks) { record in
                            PhoneRecordRow(record: record, justCompleted: false, topic: topic(record),
                                           now: now, calendar: calendar, open: { open(record) },
                                           complete: { complete(record.id) }, schedule: { schedule(record.id) })
                        }
                    }.background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 16))
                }
            }.padding(.horizontal, 16).padding(.bottom, 18)
        }
        .background(PhonePalette.canvas.ignoresSafeArea())
    }

    private func choose(_ date: Date) {
        withAnimation(reduced ? nil : .easeInOut(duration: 0.16)) { selected = date }
    }

    private func day(_ date: Date, tasks: [Capture]) -> some View {
        let cal = period.calendar
        let active = cal.isDate(selected, inSameDayAs: date)
        let today = cal.isDate(now, inSameDayAs: date)
        let inMonth = cal.isDate(selected, equalTo: date, toGranularity: .month)
        let pending = tasks.filter { !$0.completed }.sorted { $0.createdAt < $1.createdAt }
        let key = calendarText(date, format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)")
        return Button { choose(date) } label: {
            VStack(spacing: 2) {
                Text(String(cal.component(.day, from: date)))
                    .font(.body.weight(active || today ? .semibold : .regular))
                    .foregroundStyle(active ? Color.white : today ? PhonePalette.accent : PhonePalette.ink)
                    .frame(width: 30, height: 30)
                    .background(active ? PhonePalette.accent : Color.clear, in: Circle())
                HStack(spacing: 2) {
                    if !tasks.isEmpty && pending.isEmpty {
                        NevenActionIcon.check.image(10).foregroundStyle(.secondary)
                    }
                    ForEach(pending.prefix(3)) { record in
                        Circle().fill(topic(record)?.appearance?.tint ?? PhonePalette.accent).frame(width: 4, height: 4)
                    }
                }.frame(height: 6).accessibilityHidden(true)
            }
            .opacity(inMonth ? 1 : 0.35)
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel(key + "，待办 \(pending.count) 项")
        .accessibilityIdentifier("phoneMonthDay-" + key)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

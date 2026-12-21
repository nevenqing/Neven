import SwiftUI

/// Keep the saved item intact when showing a single source of a merged event.
struct JournalVisibleEntry: Identifiable {
    let item: JournalItem
    let evidence: [JournalEvidence]
    let sentence: String
    let timeLabel: String?
    var id: UUID { item.id }
    var isExcerpt: Bool { evidence.count != item.evidence.count }
    var icons: [JournalSource] { Set(evidence.map(\.source)).sorted { $0.rawValue < $1.rawValue } }
    var sources: [String] { icons.map(\.rawValue) }

    init?(_ item: JournalItem, source: JournalSource?) {
        self.item = item
        if source?.rawValue == DiaryBrowser.manual {
            guard item.evidence.isEmpty else { return nil }
            evidence = []
        } else if let source {
            evidence = item.passages(for: source)
            guard !evidence.isEmpty else { return nil }
        } else {
            evidence = item.evidence
        }
        if evidence.count != item.evidence.count {
            sentence = evidence.map(\.sentence).joined(separator: "\n")
            if let anchor = JournalItem.digestAnchor(evidence) {
                timeLabel = anchor.displayTime
            } else {
                // Legacy entries may only have a time on the shared item.
                timeLabel = evidence.compactMap(\.displayTime).min()
                    ?? (item.evidence.allSatisfy { $0.eventMinute == nil } ? item.timeLabel : nil)
            }
        } else {
            sentence = item.sentence
            timeLabel = item.timeLabel
        }
    }

    func matchesSummary(day: String, terms: [String]) -> Bool {
        terms.isEmpty || DiaryBrowser.matches(terms, day: day, sentence: sentence, time: timeLabel,
                                              section: item.section.rawValue, sources: sources)
    }

    func matches(day: String, terms: [String]) -> Bool {
        if matchesSummary(day: day, terms: terms) { return true }
        guard item.evidence.count > 1 else { return false }
        return evidence.contains { entry in
            DiaryBrowser.matches(terms, day: day, sentence: entry.sentence, time: entry.displayTime,
                                 section: item.section.rawValue, sources: [entry.source.rawValue])
        }
    }
}

extension JournalEvidence {
    var displayTime: String? { eventMinute.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) } }
}

@MainActor
struct WeChatJournalView: View {
    @ObservedObject var documents: JournalDocumentStore
    let handled: (UUID) -> Bool
    let openOriginal: (UUID) -> Void
    @State private var missingOriginal = false
    let taskTopics: [InboxClassificationItem]
    let createTask: (JournalTaskDraft, String, String?, Date?) -> UUID?
    let undoTask: (UUID) -> Bool
    @Binding var selectedDayKey: String
    @Binding var sourceFilter: String
    @Binding var categoryFilter: String
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @State private var lens = DiaryLens.day
    @State private var taskDraft: JournalTaskDraft?
    @State private var createdTask: UUID?
    @State private var openSupplements: Set<String> = []
    @State private var editedMatch: UUID?
    // Freeze only the matching text while editing. Keep the rendered content live.
    @State private var matchingLines: [UUID: DiaryBrowser.Line] = [:]
    @State private var revealItem: UUID?
    @State private var entryFocus: UUID?
    @State private var hoveredDay: String?
    @State private var showsCalendar = false
    @Environment(\.openSettings) private var openSettings
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = WeChatJournalStore.timeZone
        return calendar
    }()

    private var selectedDay: Date { JournalInput.date(from: dayKey) ?? Date() }
    private var today: String { WeChatJournalStore.dayKey(for: .now) }
    private var yesterday: String { WeChatJournalStore.dayKey(for: Self.calendar.date(byAdding: .day, value: -1, to: .now) ?? .now) }
    private var dayKey: String { JournalInput.validDay(selectedDayKey) ? selectedDayKey : yesterday }
    private var page: JournalDay { documents.days[dayKey] ?? JournalDay() }
    private var activeCategory: JournalSection? { JournalSection(rawValue: categoryFilter) }
    @SceneStorage("journal.timeWindow") private var windowFilter = HistoryWindow.all
    let scrollMemory: InboxScrollMemory
    let presentInsight: (ContextInsightRequest) -> Void
    let createRequest: UUID?
    let draftDirectory: URL
    @State private var foldedDates = Set<QuickMemoPeriod>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var foldAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }
    @State private var showsJournalChat = false
    @State private var expandsJournalChat = false
    @State private var journalConversations = ContextConversations()
    @State private var showsSearch = false
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    private var searchTerms: [String] { searchText.split(whereSeparator: \.isWhitespace).map(String.init) }
    private func visibleEntry(_ item: JournalItem, day: String, terms: [String]) -> JournalVisibleEntry? {
        guard activeCategory == nil || item.section == activeCategory,
              let entry = JournalVisibleEntry(item, source: activeSource),
              entry.id == editedMatch || entry.matches(day: day, terms: terms) else { return nil }
        return entry
    }

    private func closeSearch() {
        searchText = ""
        showsSearch = false
        searchFocused = false
    }

    private var dateGroups: [HistoryWindow.DayGroup] {
        let terms = searchTerms
        let keys = documents.days.compactMap { day, page -> String? in
            let hasLine = [page.timelineItems, page.pending, page.otherRecords ?? []].contains { records in
                records.contains {
                    guard let entry = visibleEntry($0, day: day, terms: terms) else { return false }
                    return !entry.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
            }
            let showStatus = terms.isEmpty && categoryFilter.isEmpty && sourceFilter.isEmpty && page.visibleStatus != nil
            return hasLine || showStatus ? day : nil
        }
        return DiaryBrowser.groups(keys, range: windowFilter, now: clock)
    }

    private func previewLines(_ day: String) -> [DiaryBrowser.Line] {
        guard let document = documents.days[day] else { return [] }
        func lines(_ items: [JournalItem], supplemental: Bool) -> [DiaryBrowser.Line] {
            filteredTimeline(items, day: day).compactMap { entry in
                guard !entry.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return .init(id: entry.id, time: entry.timeLabel, section: entry.item.section.rawValue,
                             sentence: entry.sentence, sources: entry.sources, supplemental: supplemental)
            }
        }
        return lines(document.timelineItems, supplemental: false) + lines(document.pending, supplemental: true)
    }

    private func filteredTimeline(_ items: [JournalItem], day: String) -> [JournalVisibleEntry] {
        let terms = searchTerms
        let entries = JournalItem.chronological(items).compactMap { visibleEntry($0, day: day, terms: terms) }
        guard entries.contains(where: \.isExcerpt) else { return entries }
        return entries.sorted { DiaryBrowser.timeRank($0.timeLabel) < DiaryBrowser.timeRank($1.timeLabel) }
    }

    private var journalChatTitle: String {
        let range = !searchTerms.isEmpty ? "搜索结果" : (windowFilter == .all ? dayKey : windowFilter.rawValue)
        return ["日记", lens.rawValue, range, categoryFilter, DiaryBrowser.sourceLabel(sourceFilter)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func journalChatRequest() -> ContextInsightRequest {
        let selectedDays = windowFilter == .all && searchTerms.isEmpty ? [dayKey] : dateGroups.flatMap(\.days)
        var days: [String: [CaptureBrowseCatalog.DiaryLine]] = [:]
        for day in selectedDays {
            let content = previewLines(day).filter { lens.accepts($0.sources) }
            if !content.isEmpty { days[day] = content }
        }
        return ContextInsightRequest(title: journalChatTitle, days: days)
    }

    private var journalChat: some View {
        let key = journalChatTitle + "/" + windowFilter.rawValue + "/" + searchText
        return ContextConversationView(page: .init(title: journalChatTitle, days: [:]),
            chat: journalConversations.session(key), resolve: journalChatRequest, catalog: { CaptureBrowseCatalog() },
            preview: presentInsight, close: { showsJournalChat = false },
            expand: { expandsJournalChat.toggle() }, expanded: expandsJournalChat)
            .frame(maxWidth: expandsJournalChat ? 680 : 424, maxHeight: expandsJournalChat ? 800 : 535)
            .background(SuishouTheme.paper, in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(SuishouTheme.line).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.16), radius: 15, y: 4)
            .animation(foldAnimation, value: expandsJournalChat)
            .padding(14)
            .id(key)
    }

    private var activeSource: JournalSource? {
        sourceFilter.isEmpty ? nil : JournalSource(rawValue: sourceFilter)
    }
    private var sourceOptions: [JournalSource] {
        let defaults: [JournalSource] = schedule.sources == .local ? [] : [.wechat, .feishu]
        var additional = Set<JournalSource>()
        for document in documents.days.values {
            for items in [document.items, document.pending, document.otherRecords ?? []] {
                for item in items { additional.formUnion(item.evidence.map(\.source)) }
            }
        }
        additional.subtract(defaults)
        return defaults + additional.sorted { $0.rawValue < $1.rawValue }
    }

    var body: some View {
        GeometryReader { proxy in
            workspace(width: proxy.size.width)
        }
    }

    @SceneStorage("journal.calendarMode") private var calendarMode = false
    @SceneStorage("journal.filtersVisible") private var showFilters = true
    @State private var filterPopover = false
    @State private var showCompactDetail = false
    @State private var month = Date()
    @State private var clock = Date()

    private func selectLens(_ next: DiaryLens) {
        if !sourceFilter.isEmpty && !next.accepts([sourceFilter]) { sourceFilter = "" }
        matchingLines.removeAll()
        lens = next
        revealItem = nil
        editedMatch = nil
    }

    private func selectDate(_ day: String) {
        selectedDayKey = day
        if let date = DiaryBrowser.date(day) { month = date }
        if let group = dateGroups.first(where: { $0.days.contains(day) }) { foldedDates.remove(group.id) }
        showCompactDetail = true
    }

    private func resetSelection() {
        filterPopover = false
        foldedDates.removeAll()
        let days = dateGroups.flatMap(\.days)
        if !days.contains(selectedDayKey) {
            switch windowFilter {
            case .today: selectedDayKey = today
            case .yesterday: selectedDayKey = yesterday
            default: selectedDayKey = days.first ?? today
            }
        }
        month = selectedDay
        showCompactDetail = false
    }

    private func workspace(width: CGFloat) -> some View {
        let inline = width >= 754 && showFilters
        let narrow = width < 576
        let filterWidth: CGFloat = width >= 918 ? 198 : 174
        let available = width - (inline ? filterWidth + 1 : 0)
        let listWidth = min(max(242, available * 0.38), min(345, available - 306))
        return HStack(spacing: 0) {
            if inline {
                filterPanel.frame(width: filterWidth)
                Divider()
            }
            if !narrow || !showCompactDetail {
                VStack(spacing: 0) {
                    HStack(spacing: NevenActionIcon.spacing) {
                        Button {
                            if width >= 754 { showFilters.toggle() } else { filterPopover.toggle() }
                        } label: {
                            NevenActionIcon.sidebar.control()
                                .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                        }
                        .help("日记筛选").accessibilityLabel("日记筛选")
                        .popover(isPresented: $filterPopover) { filterPanel.frame(width: 200, height: 460) }
                        Text(windowFilter.rawValue).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        Button {
                            month = selectedDay
                            calendarMode.toggle()
                        } label: {
                            (calendarMode ? NevenActionIcon.list : .calendar).control()
                                .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                        }
                        .help(calendarMode ? "列表视图" : "日历视图")
                        .accessibilityLabel(calendarMode ? "列表视图" : "日历视图")
                        .accessibilityIdentifier("journalViewToggle")
                        WorkspaceSearchButton(label: "搜索日记", active: showsSearch) {
                            showsSearch = true
                            searchFocused = true
                        }
                        .accessibilityIdentifier("journalSearch")
                    }
                    .buttonStyle(WorkspaceControlStyle()).font(.system(size: 14))
                    .padding(.horizontal, 12).frame(height: 44)
                    if showsSearch {
                        HStack(spacing: 6) {
                            TextField("搜索日记", text: $searchText)
                                .textFieldStyle(.plain).focused($searchFocused)
                                .accessibilityIdentifier("journalSearchField")
                                .onAppear { searchFocused = true }
                                .onChange(of: searchText) { _, _ in editedMatch = nil; resetSelection() }
                                .onExitCommand(perform: closeSearch)
                            Button(action: closeSearch) {
                                NevenActionIcon.clear.image(15).foregroundStyle(.secondary)
                                    .frame(width: 22, height: 24)
                            }.buttonStyle(WorkspaceControlStyle()).accessibilityLabel("退出日记搜索")
                        }
                        .padding(.leading, 10).padding(.trailing, 4).frame(minHeight: 30)
                        .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 12).padding(.bottom, 8)
                    }
                    if !inline && (!categoryFilter.isEmpty || !sourceFilter.isEmpty) {
                        Button { categoryFilter = ""; sourceFilter = ""; resetSelection() } label: {
                            NevenActionIcon.clear.label([categoryFilter, DiaryBrowser.sourceLabel(sourceFilter)].filter { !$0.isEmpty }.joined(separator: " · "))
                        }.buttonStyle(.plain).font(.callout).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                        .accessibilityHint("清除类型和来源筛选")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 6)
                    }
                    if narrow {
                        scheduleButton.buttonStyle(.plain)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, 16).padding(.bottom, 8)
                        entryBar.padding(.horizontal, 12).padding(.bottom, 12)
                    }
                    Divider()
                    dateSidebar
                }
                .frame(width: narrow ? nil : listWidth)
            }
            if !narrow || showCompactDetail {
                if !narrow { Divider() }
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        if narrow {
                            Button { showCompactDetail = false } label: {
                                NevenActionIcon.back.control()
                            }.accessibilityLabel("返回日记列表")
                        }
                        DiaryLensPicker(selection: Binding(get: { lens }, set: { selectLens($0) }))
                            .frame(maxWidth: 240)
                        Spacer(minLength: 0)
                        scheduleButton
                    }
                    .buttonStyle(WorkspaceControlStyle()).font(.system(size: 14))
                    .padding(.horizontal, 12).frame(height: 44)
                    Divider()
                    timelineView(compact: !narrow && available - listWidth < 408)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if !JournalInput.validDay(selectedDayKey) { resetSelection() }
            else { month = selectedDay }
        }
        .alert("原记录已移除或尚未同步", isPresented: $missingOriginal) { Button("好") {} }
        .onChange(of: sourceFilter, initial: true) { _, source in
            if !source.isEmpty && !lens.accepts([source]) { lens = .day }
        }
        .onChange(of: createRequest) { _, request in
            guard let request else { return }
            closeSearch()
            entryFocus = request
        }
        .onChange(of: [dayKey, categoryFilter, sourceFilter]) { _, _ in
            entryFocus = nil
            matchingLines.removeAll()
            editedMatch = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            clock = .now
            if windowFilter == .today || windowFilter == .yesterday { resetSelection() }
        }
        .onChange(of: dayKey) { _, newDay in
            guard let date = DiaryBrowser.date(newDay) else { return }
            month = date
            if !windowFilter.contains(date, now: clock, calendar: Self.calendar) { windowFilter = .all }
        }
        .overlay(alignment: .bottom) {
            if let createdTask {
                HStack(spacing: 14) {
                    Text("已创建任务")
                    Button("撤销") {
                        if undoTask(createdTask) { self.createdTask = nil }
                    }
                    .buttonStyle(.link)
                    .keyboardShortcut(entryFocus == nil ? KeyboardShortcut("z", modifiers: .command) : nil)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.vertical, 9).padding(.horizontal, 14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1)) }
                .shadow(color: .black.opacity(0.1), radius: 8, y: 3)
                .padding(.bottom, 16)
                .task(id: createdTask) {
                    try? await Task.sleep(for: .seconds(8))
                    if !Task.isCancelled { self.createdTask = nil }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SuishouTheme.paper)
        .overlay(alignment: .bottomTrailing) {
            if showsJournalChat {
                journalChat
            } else {
                MacInsightLauncher(hint: "打开日记 AI 对话", action: { showsJournalChat = true })
                    .padding(.trailing, 14).padding(.bottom, 16)
            }
        }
        .sheet(item: $taskDraft) { draft in
            JournalTaskSheet(draft: draft, topics: taskTopics) { title, topic, date in
                guard let task = createTask(draft, title, topic, date) else { return false }
                createdTask = task
                return true
            }
        }
    }

    private var filterPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("日记").font(.system(size: 16, weight: .semibold)).padding(.horizontal, 16).frame(height: 44)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    filterHeading("速览")
                    ForEach(HistoryWindow.allCases, id: \.self) { range in
                        let active = windowFilter == range
                        Button {
                            windowFilter = range
                            resetSelection()
                        } label: {
                            SidebarItemLabel(item: .init(id: range.glyphFilter.rawValue, name: range.rawValue),
                                             active: active,
                                             module: range == .all ? .diary : nil)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).padding(.horizontal, 9)
                                .background(active ? SuishouTheme.workspaceCategorySelection : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }.buttonStyle(WorkspaceControlStyle()).accessibilityAddTraits(active ? .isSelected : [])
                    }
                    filterHeading("类型")
                    filterRow("全部类型", value: "", icon: "square.grid.2x2", filter: $categoryFilter)
                    filterRow("工作", value: "工作", icon: "briefcase", filter: $categoryFilter)
                    filterRow("生活", value: "生活", icon: "cup.and.saucer", filter: $categoryFilter)
                    filterHeading("来源")
                    filterRow("全部来源", value: "", icon: "square.stack", filter: $sourceFilter)
                    ForEach(sourceOptions, id: \.self) { source in
                        filterRow(DiaryBrowser.sourceLabel(source.rawValue), value: source.rawValue,
                                  icon: source == .wechat ? "bubble.left.and.bubble.right" : source == .feishu ? "paperplane" : (DiaryActivity(rawValue: source.rawValue)?.symbol ?? "book.closed"), filter: $sourceFilter)
                    }
                    filterRow(DiaryBrowser.manual, value: DiaryBrowser.manual, icon: "square.and.pencil", filter: $sourceFilter)
                }.padding(.horizontal, 8).padding(.bottom, 12)
            }
        }.background(SuishouTheme.sidebar)
    }

    private func filterHeading(_ name: String) -> some View {
        Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(SuishouTheme.muted)
            .padding(.horizontal, 10).padding(.bottom, 5).padding(.top, 14)
            .accessibilityAddTraits(.isHeader)
    }

    private func filterRow(_ label: String, value: String, icon: String, filter: Binding<String>) -> some View {
        let active = filter.wrappedValue == value
        return Button {
            filter.wrappedValue = value
            resetSelection()
        } label: {
            HStack(spacing: 9) {
                SidebarIcon.symbol(icon).glyph(17, selected: false).frame(width: 18)
                    .foregroundStyle(SuishouTheme.ink.opacity(0.78))
                Text(label).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                if active {
                    NevenActionIcon.check.image(14)
                        .foregroundStyle(SuishouTheme.muted).accessibilityHidden(true)
                }
            }
            .frame(minHeight: 32).padding(.horizontal, 9).contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceControlStyle()).accessibilityLabel(label).accessibilityAddTraits(active ? .isSelected : [])
    }

    private var dateSidebar: some View {
        let groups = dateGroups
        let keys = groups.flatMap(\.days)
        let currentMonth = keys.filter { $0.hasPrefix(DiaryBrowser.key(month).prefix(7)) }
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if calendarMode {
                        DiaryMonthView(month: $month, dates: Set(keys), selected: dayKey, now: clock,
                                       allowsEmpty: windowFilter == .all && sourceFilter.isEmpty && categoryFilter.isEmpty && searchTerms.isEmpty,
                                       select: selectDate)
                            .padding(.horizontal, 4).id("diaryCalendarTop")
                        Divider().padding(.vertical, 6)
                        ForEach(currentMonth, id: \.self) { day in dateRow(day).id(day) }
                    } else {
                        ForEach(groups) { group in
                            dateGroupHeader(group)
                            if !foldedDates.contains(group.id) {
                                ForEach(group.days, id: \.self) { day in dateRow(day).id(day).transition(.opacity) }
                            }
                        }
                    }
                    if calendarMode ? currentMonth.isEmpty : keys.isEmpty {
                        emptyDates
                    }
                }.padding(9).padding(.bottom, 58)
            }
            .onChange(of: dayKey, initial: true) { _, day in
                if !calendarMode { scroll.scrollTo(day) }
            }
            .onChange(of: calendarMode) { _, enabled in
                if enabled { scroll.scrollTo("diaryCalendarTop", anchor: .top) }
                else { scroll.scrollTo(dayKey) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("journalDateSidebar")
    }

    private func dateGroupHeader(_ group: HistoryWindow.DayGroup) -> some View {
        let expanded = !foldedDates.contains(group.id)
        return Button {
            withAnimation(foldAnimation) {
                if !foldedDates.insert(group.id).inserted { foldedDates.remove(group.id) }
            }
        } label: {
            HStack(spacing: 6) {
                NevenActionIcon.forward.image(14)
                    .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 12)
                    .foregroundStyle(SuishouTheme.muted).accessibilityHidden(true)
                Text(group.id.title).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(String(group.days.count)).font(.caption).monospacedDigit().foregroundStyle(SuishouTheme.muted)
            }
            .padding(.horizontal, 7).frame(minHeight: 30).contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceControlStyle()).padding(.top, 4)
        .accessibilityValue(expanded ? "已展开" : "已折叠")
    }

    private var emptyDates: some View {
        let filtered = windowFilter != .all || !categoryFilter.isEmpty || !sourceFilter.isEmpty || !searchTerms.isEmpty
        return VStack(spacing: 10) {
            if searchTerms.isEmpty {
                NevenModule.diary.glyph(30)
            } else {
                NevenActionIcon.search.image(31).accessibilityHidden(true)
            }
            Text(filtered ? "没有符合条件的日记" : (calendarMode ? "本月没有日记" : "暂无日记"))
                .font(.system(size: 13, weight: .medium))
            if filtered {
                Button("查看全部日记") {
                    closeSearch()
                    categoryFilter = ""
                    sourceFilter = ""
                    windowFilter = .all
                    calendarMode = false
                    resetSelection()
                }.buttonStyle(.link)
            } else if calendarMode {
                Button("查看列表") { calendarMode = false }.buttonStyle(.link)
            }
        }
        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
        .frame(maxWidth: .infinity).padding(.vertical, 30)
    }

    private func dateRow(_ day: String) -> some View {
        let lines = previewLines(day)
        let selected = day == dayKey
        return Button { selectDate(day) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(DiaryBrowser.title(day, now: clock))
                    .font(.system(size: 14, weight: .semibold))
                if !lines.isEmpty {
                    DiarySummaryText(lines: lines)
                        .font(.system(size: 13)).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                        .lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                } else if let other = documents.days[day]?.otherRecords {
                    let count = filteredTimeline(other, day: day).count
                    if count > 0 {
                        Text("其他记录 · \(count)").font(.callout).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    }
                }
                let hint = categoryFilter.isEmpty && sourceFilter.isEmpty && searchTerms.isEmpty ? documents.days[day]?.visibleStatus?.label : nil
                let metadata = [DiaryBrowser.breakdown(lines, source: sourceFilter), hint].compactMap { $0 }.filter { !$0.isEmpty }
                if !metadata.isEmpty {
                    Text(metadata.joined(separator: "  ·  "))
                        .font(.system(size: 12)).foregroundStyle(SuishouTheme.muted).monospacedDigit().lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(selected ? SuishouTheme.accentWash : hoveredDay == day ? SuishouTheme.workspaceHover : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hoveredDay = day }
            else if hoveredDay == day { hoveredDay = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("journalDay-" + day)
    }

    private func timelineView(compact: Bool) -> some View {
        let inset: CGFloat = compact ? 14 : 36
        let maxWidth: CGFloat = 676
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                datePickerButton
                entryBar
            }
            .frame(maxWidth: maxWidth, alignment: .leading)
            .padding(.horizontal, inset).padding(.top, 18).padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            ScrollViewReader { scroll in
                ScrollView {
                    timelineDay(compact: compact)
                        .background(InboxScrollAnchor(memory: scrollMemory, section: "journal/" + dayKey + "/" + sourceFilter + "/" + categoryFilter + "/" + lens.rawValue))
                        .frame(maxWidth: maxWidth, alignment: .leading)
                        .padding(.horizontal, inset).padding(.bottom, 72)
                        .frame(maxWidth: .infinity)
                }
                .id([dayKey, sourceFilter, categoryFilter, lens.rawValue])
                .accessibilityIdentifier("journalTimeline")
                .task(id: revealItem) {
                    guard let id = revealItem else { return }
                    // A source change restores the previous scroll position on the next turn.
                    await Task.yield()
                    guard !Task.isCancelled, revealItem == id else { return }
                    scroll.scrollTo(id, anchor: .center)
                    revealItem = nil
                }
            }
        }
        .onChange(of: dayKey) { _, _ in revealItem = nil }
    }

    private var emptyTimelineLabel: String {
        if !searchTerms.isEmpty { return "当前日期没有匹配的记录" }
        if page.items.isEmpty && page.pending.isEmpty && (page.otherRecords ?? []).isEmpty {
            return "这一天还没有日记"
        }
        if lens != .day && categoryFilter.isEmpty && sourceFilter.isEmpty { return lens.empty }
        let category = activeCategory.map(\.rawValue) ?? ""
        if let activeSource { return "当天没有来自\(activeSource.rawValue)的\(category)记录" }
        return "当天没有\(category)记录"
    }

    private func timelineDay(compact: Bool) -> some View {
        let day = dayKey
        func selected(_ items: [JournalItem]) -> [JournalVisibleEntry] {
            filteredTimeline(items, day: day).filter { lens.accepts($0.sources) }
        }
        let items = selected(page.timelineItems)
        let pending = selected(page.pending)
        let others = selected(page.otherRecords ?? [])
        // An outer lazy stack estimates the height of the expanded footer.
        // On collapse, it may leave the clip view beyond the last journal row.
        return VStack(alignment: .leading, spacing: 14) {
            if documents.unsavedDays.contains(day) {
                Button("草稿未保存 · 重试") { documents.save(day) }.buttonStyle(.link).font(.caption)
            }
            if lens != .records, let status = page.visibleStatus, categoryFilter.isEmpty, sourceFilter.isEmpty, searchTerms.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    (status.incomplete ? NevenActionIcon.clock : .done).label(status.detail)
                        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    if status.incomplete, let retry = schedule.retryDate(for: day) {
                        Text(retry > .now ? "下次重试约 " + retry.formatted(.dateTime.month().day().hour().minute()) : "等待自动重试")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.font(.callout).padding(.top, 8)
            } else if items.isEmpty && pending.isEmpty && others.isEmpty {
                HStack(spacing: 10) {
                    Text(emptyTimelineLabel)
                        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    if !searchTerms.isEmpty {
                        Button("清除搜索", action: closeSearch).buttonStyle(.link)
                    } else if !categoryFilter.isEmpty || !sourceFilter.isEmpty {
                        Button("显示全部") { sourceFilter = ""; categoryFilter = "" }
                            .buttonStyle(.link)
                    }
                }
                .font(.callout)
                .padding(.top, 8)
            }
            if !items.isEmpty {
                if lens == .day {
                    journeyView(items, day: day, compact: compact)
                } else {
                    timelineRows(items, day: day, compact: compact)
                }
            }
            if !pending.isEmpty {
                DisclosureGroup(isExpanded: Binding(
                    get: { openSupplements.contains(day) },
                    set: { expanded in
                        withAnimation(foldAnimation) {
                            if expanded { openSupplements.insert(day) } else { openSupplements.remove(day) }
                        }
                    }
                )) {
                    pendingRecords(pending, day: day)
                } label: {
                    Text("有 \(pending.count) 条补充")
                        .font(.callout).monospacedDigit()
                        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                }
            }
            if !others.isEmpty {
                JournalOtherRecords(entries: others, searchTerms: searchTerms) { id in
                    documents.edit(day) { $0.promoteOther(id) }
                    revealItem = id
                }
            }
        }
        .padding(.top, 4)
    }

    private func journeyView(_ items: [JournalVisibleEntry], day: String, compact: Bool) -> some View {
        func line(_ entry: JournalVisibleEntry) -> DiaryBrowser.Line {
            .init(id: entry.id, time: entry.timeLabel, section: entry.item.section.rawValue,
                  sentence: entry.sentence, sources: entry.sources, supplemental: false, visit: entry.item.visit)
        }
        let unfiltered = sourceFilter.isEmpty && categoryFilter.isEmpty && searchTerms.isEmpty
        let carry = unfiltered ? DiaryJourney.carryOver(day: day) { key in
            (documents.days[key]?.items ?? []).compactMap { item in
                guard item.evidence.first?.source.rawValue == DiaryActivity.visit.rawValue,
                      let entry = JournalVisibleEntry(item, source: nil) else { return nil }
                return line(entry)
            }
        } : []
        let journey = DiaryJourney(lines: items.map(line), carry: carry, foldChats: searchTerms.isEmpty && sourceFilter.isEmpty)
        let lookup = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return DiaryJourneyView(journey: journey, photoDay: unfiltered ? day : "", matchingLines: matchingLines, jump: { revealItem = $0 }, showChat: { selectLens(.chat) }) { group, embedded in
            timelineRows(group.compactMap { lookup[$0.id] }, day: day, compact: compact, embedded: embedded)
        }
    }

    @ViewBuilder private func timelineRows(_ items: [JournalVisibleEntry], day: String, compact: Bool, embedded: Bool = false) -> some View {
        let rows = ForEach(items) { entry in
            timelineItem(entry, day: day, compact: compact, isFirst: entry.id == items.first?.id, isLast: entry.id == items.last?.id, embedded: embedded)
                .id(entry.id)
        }
        if items.count > 40 {
            LazyVStack(alignment: .leading, spacing: 0) { rows }
        } else {
            VStack(alignment: .leading, spacing: 0) { rows }
        }
    }

    private func timelineItem(_ entry: JournalVisibleEntry, day: String, compact: Bool, isFirst: Bool, isLast: Bool, embedded: Bool = false) -> some View {
        let item = entry.item
        let reveal = editedMatch != entry.id && !entry.matchesSummary(day: day, terms: searchTerms)
        let suggestedID = lens != .day && item.suggestedTask == true ? DayRecordingDigest.taskID(item.id) : nil
        let open: (() -> Void)? = lens == .records && DiaryLens.isCapture(entry.sources) ? {
            if let id = DiaryJourney.original(item.id, day: day, records: documents.localRecords?() ?? []) {
                openOriginal(id)
            } else { missingOriginal = true }
        } : nil
        return JournalItemRow(embedded: embedded, entry: entry, openOriginal: open, suggestionHandled: suggestedID.map(handled) ?? false, isFirst: isFirst, isLast: isLast, compact: compact, revealEvidence: reveal, save: { sentence in
            guard !entry.isExcerpt, sentence != item.sentence else { return }
            // Keep the active editor alive even if an edit removes the search term.
            if !searchTerms.isEmpty { editedMatch = item.id }
            if lens == .day, matchingLines[item.id] == nil {
                matchingLines[item.id] = .init(id: entry.id, time: entry.timeLabel, section: item.section.rawValue,
                                              sentence: entry.sentence, sources: entry.sources, supplemental: false)
            }
            documents.edit(day) {
                if let index = $0.items.firstIndex(where: { $0.id == item.id }) {
                    $0.items[index].text = sentence
                    $0.items[index].title = ""
                }
            }
        }, remove: {
            let related = Set(item.evidence.map(\.key))
            documents.edit(day) { page in
                page.items.removeAll { row in
                    row.id == item.id || ([DiaryActivity.calendar.rawValue, DiaryActivity.feishuCalendar.rawValue].contains(row.evidence.first?.source.rawValue ?? "") &&
                        row.evidence.contains { related.contains($0.key) })
                }
            }
        }, makeTask: lens == .day ? nil : { taskDraft = .init(day: day, quotation: $0, suggestedID: suggestedID) })
    }

    private var entryBar: some View {
        let day = dayKey
        return JournalInlineEntry(day: day, section: activeCategory, directory: draftDirectory,
                                  documents: documents, focus: $entryFocus) { item in
            closeSearch()
            if activeCategory != nil { categoryFilter = item.section.rawValue }
            if sourceFilter != DiaryBrowser.manual { sourceFilter = "" }
            if lens == .chat { selectLens(.day) }
            selectDate(day)
            revealItem = item.id
        }
        .id([day, categoryFilter])
    }

    private var datePickerButton: some View {
        Button { showsCalendar.toggle() } label: {
            HStack(spacing: 4) {
                VStack(alignment:.leading,spacing:7) {
                    HStack(spacing:8) {
                        Circle().fill(SuishouTheme.accent).frame(width:7,height:7)
                        Text(String(dayKey.prefix(4))+" 年  ·  "+selectedDay.formatted(.dateTime.weekday(.wide).locale(Locale(identifier:"zh_CN"))))
                        NevenActionIcon.down.image(13)
                    }.font(.system(size:12,weight:.medium)).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    Text(String(Self.calendar.component(.month,from:selectedDay))+"月"+String(Self.calendar.component(.day,from:selectedDay))+"日")
                        .font(.custom("Songti SC Bold",fixedSize:32)).foregroundStyle(SuishouTheme.ink)
                }
            }.frame(minHeight: 28)
        }
        .buttonStyle(.plain)
        .help("跳到日期")
        .accessibilityLabel("选择日记日期")
        .accessibilityValue(dayKey)
        .popover(isPresented: $showsCalendar, arrowEdge: .bottom) {
            DatePicker("选择日期", selection: Binding(
                get: { selectedDay },
                set: {
                    let day = WeChatJournalStore.dayKey(for: $0)
                    selectDate(day)
                    showsCalendar = false
                }
            ), in: ...Date(), displayedComponents: .date)
            .datePickerStyle(.graphical)
            .labelsHidden()
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.calendar, Self.calendar)
            .environment(\.timeZone, Self.calendar.timeZone)
            .padding(8)
        }
    }

    private var scheduleButton: some View {
        Button {
            WorkspaceSetup.openJournal()
            openSettings()
        } label: {
            NevenActionIcon.clock.label("自动生成")
                .foregroundStyle(schedule.enabled ? SuishouTheme.workspaceUpcoming : SuishouTheme.workspaceSecondaryText)
                .fixedSize().padding(.horizontal, 4).frame(minHeight: 28)
        }
        .help("自动生成日记设置")
        .accessibilityLabel("定时生成日记")
        .accessibilityValue(schedule.enabled ? "已开启" : "已关闭")
        .accessibilityIdentifier("journalScheduleSettings")
    }

    private func pendingRecords(_ items: [JournalVisibleEntry], day: String) -> some View {
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { entry in
                let item = entry.item
                VStack(alignment: .leading, spacing: 4) {
                    Text([entry.timeLabel, entry.sources.first, item.section.rawValue]
                        .compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(SuishouTheme.workspaceSecondaryText).font(.caption)
                    Text(entry.sentence).textSelection(.enabled)
                    if item.evidence.count > 1 {
                        JournalEvidenceDisclosure(entries: entry.evidence, reveal: !searchTerms.isEmpty)
                    }
                    HStack {
                        Button("加入日记") {
                            documents.edit(day) {
                                $0.pending.removeAll { $0.id == item.id }
                                $0.items.append(item)
                            }
                        }
                        Button("忽略") { documents.edit(day) { $0.pending.removeAll { $0.id == item.id } } }
                    }
                    .buttonStyle(.link)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
    }
}

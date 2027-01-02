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
    @State private var removingEntry: DiaryRemoval?
    @State private var removalFailed = false
    let taskTopics: [InboxClassificationItem]
    let createTask: (JournalTaskDraft, String, String?, Date?) -> UUID?
    let undoTask: (UUID) -> Bool
    @Binding var selectedDayKey: String
    @Binding var sourceFilter: String
    @Binding var categoryFilter: String
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    private var sourceScope: DiarySourceFilter { DiarySourceFilter(sourceFilter) }
    private var lens: DiaryLens { sourceScope.lens }
    @State private var taskDraft: JournalTaskDraft?
    @State private var createdTask: UUID?
    @State private var openSupplements: Set<String> = []
    @State private var editedMatch: UUID?
    // Freeze only the matching text while editing. Keep the rendered content live.
    @State private var matchingLines: [UUID: DiaryBrowser.Line] = [:]
    @State private var revealItem: UUID?
    @State private var entryFocus: UUID?
    @State private var reading = DiaryReading()
    @State private var composingDay: String?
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
    private var dayKey: String { JournalInput.validDay(selectedDayKey) ? selectedDayKey : today }
    private var activeCategory: JournalSection? { JournalSection(rawValue: categoryFilter) }
    @State private var windowFilter = HistoryWindow.all
    let presentInsight: (ContextInsightRequest) -> Void
    let createRequest: UUID?
    let draftDirectory: URL
    var initialMatch: UUID? = nil
    var initialSearch: String? = nil
    var searchEverywhere: (() -> Void)? = nil
    var askRecords: ((Bool) -> Void)? = nil
    @State private var focusedMatch: UUID?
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
              sourceScope.accepts(entry.sources),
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
            let showStatus = lens == .day && terms.isEmpty && categoryFilter.isEmpty && sourceFilter.isEmpty && page.visibleStatus != nil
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
                             sentence: entry.sentence, sources: entry.sources, supplemental: supplemental, visit: entry.item.visit, display: document.displayChoices?[entry.id])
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
        return ["日记", sourceFilter.isEmpty ? lens.rawValue : DiaryBrowser.sourceLabel(sourceFilter), range, categoryFilter].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func journalChatRequest() -> ContextInsightRequest {
        let selectedDays = windowFilter == .all && searchTerms.isEmpty ? [dayKey] : dateGroups.flatMap(\.days)
        var days: [String: [CaptureBrowseCatalog.DiaryLine]] = [:]
        for day in selectedDays {
            let content = previewLines(day)
            if !content.isEmpty { days[day] = content }
        }
        return ContextInsightRequest(title: journalChatTitle, days: days)
    }

    private var journalChat: some View {
        let key = journalChatTitle + "/" + windowFilter.rawValue + "/" + searchText
        return ContextConversationView(page: .init(title: journalChatTitle, days: [:]),
            chat: journalConversations.session(key), resolve: journalChatRequest, catalog: { CaptureBrowseCatalog() },
            preview: presentInsight, close: { showsJournalChat = false },
            expand: { expandsJournalChat.toggle() }, expanded: expandsJournalChat,
            askAll: { showsJournalChat = false; askRecords?(false) })
            .frame(maxWidth: expandsJournalChat ? 680 : 424, maxHeight: expandsJournalChat ? 800 : 535)
            .background(SuishouTheme.paper, in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(SuishouTheme.line).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.16), radius: 15, y: 4)
            .animation(foldAnimation, value: expandsJournalChat)
            .padding(14)
            .id(key)
    }

    private var activeSource: JournalSource? {
        sourceScope.specific.map { JournalSource(rawValue: $0) }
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

    @SceneStorage("journal.filtersVisible") private var showFilters = false
    @State private var filterPopover = false
    @State private var month = Date()
    @State private var clock = Date()

    private var allowsEmpty: Bool {
        windowFilter == .all && categoryFilter.isEmpty && sourceFilter.isEmpty && searchTerms.isEmpty && lens == .day
    }

    private func selectDate(_ day: String, focusClock: Bool = true) {
        selectedDayKey = day
        reading.open(day, focusClock: focusClock && allowsEmpty)
        month = DiaryBrowser.date(day) ?? clock
        filterPopover = false
        showsCalendar = false
    }

    private func resetSelection() {
        filterPopover = false
        let dates = dateGroups.flatMap(\.days)
        if !dates.contains(dayKey) && !(allowsEmpty && dayKey == today) {
            selectDate(dates.first ?? (windowFilter == .yesterday ? yesterday : today), focusClock: false)
        } else { selectDate(dayKey, focusClock: false) }
    }

    private func returnToday() {
        closeSearch()
        categoryFilter = ""
        sourceFilter = ""
        windowFilter = .all
        revealItem = nil
        selectDate(today)
    }

    private func workspace(width: CGFloat) -> some View {
        let inline = width >= 675 && showFilters
        let sideWidth: CGFloat = width >= 920 ? 260 : 232
        let paperWidth = width - (inline ? sideWidth : 0)
        let compact = paperWidth < 500
        let inset: CGFloat = compact ? 18 : 24
        let composerGap = max(0, 70 - max(inset, (paperWidth - 680) / 2))
        let dates = Set(dateGroups.flatMap(\.days))
        let days = DiaryReading.days(dates, today: today, selected: reading.jump?.day ?? "", includeEmpty: allowsEmpty)
        return HStack(spacing: 0) {
            if inline {
                filterPanel.frame(width: sideWidth)
                Divider()
            }
            VStack(spacing: 0) {
                let lit = allowsEmpty && !showsCalendar && !showsSearch
                DiaryChrome(edge: reading.positions.top, active: lit) {
                    header(width: width, compact: compact)
                }
                if showsSearch { searchBar }
                if windowFilter != .all || !sourceFilter.isEmpty || !categoryFilter.isEmpty {
                    Button {
                        categoryFilter = ""
                        sourceFilter = ""
                        windowFilter = .all
                    } label: {
                        NevenActionIcon.clear.label([windowFilter == .all ? "" : windowFilter.rawValue, categoryFilter,
                            DiaryBrowser.sourceLabel(sourceFilter)].filter { !$0.isEmpty }.joined(separator: " · "))
                    }.buttonStyle(.plain).font(.callout).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    .accessibilityHint("清除筛选")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 6)
                }
                if !lit { Divider() }
                if showsCalendar {
                    ScrollView {
                        DiaryMonthView(month: $month, dates: dates, selected: dayKey, now: clock, allowsEmpty: allowsEmpty) { key in
                            withAnimation(foldAnimation) { selectDate(key) }
                        }
                        .frame(maxWidth: 480)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                    }
                    .transition(.opacity)
                } else if days.isEmpty {
                    ContentUnavailableView {
                        Text(searchTerms.isEmpty ? "没有符合筛选的日记" : "没有找到相关日记")
                    } actions: {
                        Button("显示全部日记", action: returnToday)
                    }
                } else {
                    DiaryStream(days: days, now: clock, reading: $reading,
                                firstRecord: allowsEmpty ? dates.min() : nil, summaryLines: previewLines,
                                scrolling: { active in
                                    if active && !showsCalendar { month = DiaryBrowser.date(dayKey) ?? clock }
                                }, immersive: allowsEmpty) { day, scroll in
                        timelineDay(day, compact: compact)
                            .task(id: revealItem) {
                                guard day == dayKey, let id = revealItem else { return }
                                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                                guard revealItem == id else { return }
                                scroll.scrollTo(id, anchor: .center)
                                revealItem = nil
                            }
                    } recap: { day in
                        let lines = previewLines(day)
                        if !lines.isEmpty {
                            DiaryRecap(lines: lines, source: sourceScope.specific ?? "")
                        } else {
                            Text(documents.days[day]?.visibleStatus?.detail ?? "展开查看当天记录")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .id(allowsEmpty)
                }
                // Keep the submit target clear of the floating assistant when the pane shrinks.
                DiaryChrome(edge: reading.positions.bottom, active: lit) {
                    entryBar.padding(.trailing, composerGap).frame(maxWidth: 680)
                        .padding(.horizontal, inset).padding(.vertical, 9)
                        .frame(maxWidth: .infinity)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            focusedMatch = initialMatch
            if let initialSearch {
                showsSearch = true
                searchText = initialSearch
            }
            if !JournalInput.validDay(selectedDayKey) { selectDate(days.first ?? today) }
            else {
                if !windowFilter.contains(selectedDay, now: clock, calendar: Self.calendar) { windowFilter = .all }
                selectDate(selectedDayKey)
            }
        }
        .onChange(of: days) { _, new in
            if !new.contains(dayKey), let first = new.first, editedMatch == nil { selectDate(first) }
        }
        .onChange(of: reading.selected) { _, day in
            guard !day.isEmpty else { return }
            if selectedDayKey != day { selectedDayKey = day }
            month = DiaryBrowser.date(day) ?? clock
        }
        .onChange(of: selectedDayKey) { _, day in
            if day != reading.selected, JournalInput.validDay(day) {
                closeSearch()
                windowFilter = .all
                revealItem = nil
                selectDate(day)
            }
        }
        .onChange(of: [categoryFilter, sourceFilter, windowFilter.rawValue, searchText]) { _, _ in
            matchingLines.removeAll()
            revealItem = nil
            editedMatch = nil
            resetSelection()
        }
        .onChange(of: categoryFilter) { _, _ in entryFocus = nil; composingDay = nil }
        .onChange(of: entryFocus) { _, focus in
            // Scrolling must never rebind a text draft to a different date.
            if focus == nil { composingDay = nil }
            else if composingDay == nil { composingDay = dayKey }
        }
        .diaryRemoval($removingEntry) { target in
            if documents.removeEntry(target.id, day: target.day) {
                matchingLines.removeValue(forKey: target.id)
                if editedMatch == target.id { editedMatch = nil }
            } else { removalFailed = true }
        }
        .alert("未能保存更改，日记记录已保留", isPresented: $removalFailed) { Button("好") {} }
        .alert("原记录已移除或尚未同步", isPresented: $missingOriginal) { Button("好") {} }
        .onChange(of: createRequest) { _, request in
            guard let request else { return }
            closeSearch()
            entryFocus = request
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            let atToday = dayKey == DiaryBrowser.key(clock)
            clock = .now
            if atToday && allowsEmpty && reading.positions.cursors[dayKey] == nil && composingDay == nil { selectDate(today) }
            else if windowFilter != .all { resetSelection() }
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
                MacInsightLauncher(hint: "打开日记 AI 对话", action: { showsJournalChat = true }, talk: { askRecords?(true) })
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

    private func header(width: CGFloat, compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                if width >= 675 { showFilters.toggle() } else { filterPopover.toggle() }
            } label: {
                NevenActionIcon.sidebar.control().foregroundStyle(SuishouTheme.workspaceSecondaryText)
            }.help("日记筛选").accessibilityLabel("日记筛选")
                .popover(isPresented: $filterPopover) { filterPanel.frame(width: 254, height: 500) }
            Button {
                withAnimation(foldAnimation) {
                    if showsCalendar { selectDate(dayKey, focusClock: false) }
                    else { month = DiaryBrowser.date(dayKey) ?? clock; showsCalendar = true }
                }
            } label: {
                HStack(spacing: 7) {
                    Text(showsCalendar ? "返回日记" : DiaryBrowser.title(dayKey))
                        .diaryDateTransition(dayKey)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    (showsCalendar ? NevenActionIcon.up : .down).image(12).foregroundStyle(.secondary)
                }.frame(minHeight: 28).contentShape(Rectangle())
            }.help(showsCalendar ? "返回日记" : "打开月历").accessibilityIdentifier("diaryCalendar")
            if dayKey != today {
                Button(allowsEmpty && !showsCalendar ? "回到此刻" : "今天", action: returnToday)
                    .foregroundStyle(SuishouTheme.accent).fixedSize()
                    .accessibilityIdentifier("diaryToday")
            }
            if !compact && allowsEmpty && !showsSearch && !showsCalendar {
                DiaryTimeMenu(guide: reading.positions.guide, day: dayKey)
                    .fixedSize().help("跳到当天的其他时段")
            }
            Spacer(minLength: 0)
            WorkspaceSearchButton(label: showsSearch ? "搜索日记" : "搜索全部记录", active: showsSearch) {
                if !showsSearch, let searchEverywhere { searchEverywhere(); return }
                showsSearch = true
                searchFocused = true
            }.accessibilityIdentifier("journalSearch")
            scheduleButton.labelStyle(.iconOnly)
        }
        .buttonStyle(WorkspaceControlStyle()).font(.system(size: 14))
        .padding(.horizontal, 12).frame(height: 44)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            TextField("搜索日记", text: $searchText)
                .textFieldStyle(.plain).focused($searchFocused)
                .accessibilityIdentifier("journalSearchField")
                .onAppear { searchFocused = true }
                .onExitCommand(perform: closeSearch)
            Button(action: closeSearch) {
                NevenActionIcon.clear.image(15).foregroundStyle(.secondary).frame(width: 22, height: 24)
            }.buttonStyle(WorkspaceControlStyle()).accessibilityLabel("退出日记搜索")
        }
        .padding(.leading, 10).padding(.trailing, 4).frame(minHeight: 30)
        .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12).padding(.bottom, 8)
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
                            if range == .today && allowsEmpty { selectDate(today) }
                            else if range == .yesterday && allowsEmpty { selectDate(yesterday) }
                            else { windowFilter = range; resetSelection() }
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
                    filterRow("全部类型", value: "", icon: .action(.grid), filter: $categoryFilter)
                    filterRow("工作", value: "工作", icon: .action(.work), filter: $categoryFilter)
                    filterRow("生活", value: "生活", icon: .action(.life), filter: $categoryFilter)
                    filterHeading("来源")
                    DiarySourcePicker(selection: sourceFilter, sources: sourceOptions.map(\.rawValue) + [DiaryBrowser.manual]) { name, id, icon in
                        filterRow(name, value: id, icon: icon, filter: $sourceFilter)
                    }
                    Divider().padding(.vertical, 6)
                    DiaryPhotoSettings().padding(.horizontal, 9).padding(.bottom, 4)
                }.padding(.horizontal, 8).padding(.bottom, 12)
            }
        }.background(SuishouTheme.sidebar)
    }

    private func filterHeading(_ name: String) -> some View {
        Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(SuishouTheme.muted)
            .padding(.horizontal, 10).padding(.bottom, 5).padding(.top, 14)
            .accessibilityAddTraits(.isHeader)
    }

    private func filterRow(_ label: String, value: String, icon: SidebarIcon, filter: Binding<String>) -> some View {
        let active = filter.wrappedValue == value
        return Button {
            filter.wrappedValue = value
            filterPopover = false
        } label: {
            HStack(spacing: 9) {
                icon.glyph(17, selected: false).frame(width: 18)
                    .foregroundStyle(SuishouTheme.ink.opacity(0.78))
                Text(label).font(SuishouTheme.rowTitle).lineLimit(1)
                Spacer(minLength: 0)
                if active {
                    NevenActionIcon.check.image(14)
                        .foregroundStyle(value.isEmpty ? SuishouTheme.muted : SuishouTheme.accent).accessibilityHidden(true)
                }
            }
            .frame(minHeight: 32).padding(.horizontal, 9).contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceControlStyle()).accessibilityLabel(label).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func emptyTimelineLabel(_ page: JournalDay) -> String {
        if !searchTerms.isEmpty { return "当前日期没有匹配的记录" }
        if page.items.isEmpty && page.pending.isEmpty && (page.otherRecords ?? []).isEmpty {
            return documents.days.isEmpty ? "在上方补记今天的事，或点右上角的时钟设置自动日记。" : "这一天还没有日记"
        }
        if lens != .day && categoryFilter.isEmpty && activeSource == nil { return lens.empty }
        let category = activeCategory.map(\.rawValue) ?? ""
        if let activeSource { return "当天没有来自\(activeSource.rawValue)的\(category)记录" }
        return "当天没有\(category)记录"
    }

    private func timelineDay(_ day: String, compact: Bool) -> some View {
        let page = documents.days[day] ?? JournalDay()
        func selected(_ items: [JournalItem]) -> [JournalVisibleEntry] {
            filteredTimeline(items, day: day)
        }
        let items = selected(page.timelineItems)
        let pending = selected(page.pending)
        let others = selected(page.otherRecords ?? [])
        let hint = items.isEmpty && pending.isEmpty && others.isEmpty && page.visibleStatus == nil ? emptyTimelineLabel(page) : nil
        // An outer lazy stack estimates the height of the expanded footer.
        // On collapse, it may leave the clip view beyond the last journal row.
        return VStack(alignment: .leading, spacing: allowsEmpty ? 0 : 14) {
            if allowsEmpty { journeyView(items, day: day, compact: compact, emptyHint: hint) }
            VStack(alignment: .leading, spacing: 14) {
                if let focusedMatch, let match = (items + pending + others).first(where: { $0.id == focusedMatch }) {
                    DiarySearchFocus(text: match.sentence) { self.focusedMatch = nil }
                }
                if documents.unsavedDays.contains(day) {
                    Button("草稿未保存 · 重试") { documents.save(day) }.buttonStyle(.link).font(.caption)
                }
                if lens != .records, let status = page.visibleStatus, categoryFilter.isEmpty, sourceFilter.isEmpty, searchTerms.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        (status.incomplete ? NevenActionIcon.clock : .done)
                            .label(status.readingStatus(hasRecords: !items.isEmpty || !pending.isEmpty || !others.isEmpty))
                            .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                        if status.incomplete, let retry = schedule.retryDate(for: day) {
                            Text(retry > .now ? "下次重试约 " + retry.formatted(.dateTime.month().day().hour().minute()) : "等待自动重试")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.font(.callout).padding(.top, 8)
                } else if items.isEmpty && pending.isEmpty && others.isEmpty && lens != .day {
                    HStack(spacing: 10) {
                        Text(emptyTimelineLabel(page))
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
                if lens == .day {
                    let suggestions = items.filter { $0.item.suggestedTask == true && page.displayChoices?[$0.id]?.mode != .hide }
                    if !suggestions.isEmpty {
                        DiaryFollowUps(day: day, lines: suggestions.map {
                            .init(id: $0.id, time: $0.timeLabel, section: $0.item.section.rawValue,
                                  sentence: $0.sentence, sources: $0.sources, supplemental: false, suggestedTask: true)
                        }, handled: handled) {
                            taskDraft = .init(day: day, quotation: $0, suggestedID: $1)
                        }
                    }
                    if !allowsEmpty { journeyView(items, day: day, compact: compact, emptyHint: hint) }
                } else if !items.isEmpty {
                    timelineRows(items, day: day, compact: compact)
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
                    JournalOtherRecords(entries: others, searchTerms: searchTerms, remove: { item in
                        removingEntry = .init(day: day, id: item.id, sentence: item.sentence)
                    }) { id in
                        documents.edit(day) { $0.promoteOther(id) }
                        revealItem = id
                    }
                }
            }.diaryPaper(allowsEmpty)
        }
        .padding(.top, allowsEmpty ? 0 : 4)
    }

    private func journeyView(_ items: [JournalVisibleEntry], day: String, compact: Bool, emptyHint: String?) -> some View {
        func line(_ entry: JournalVisibleEntry) -> DiaryBrowser.Line {
            .init(id: entry.id, time: entry.timeLabel, section: entry.item.section.rawValue,
                  sentence: entry.sentence, sources: entry.sources, supplemental: false, suggestedTask: entry.item.suggestedTask, visit: entry.item.visit, display: documents.days[day]?.displayChoices?[entry.id])
        }
        let unfiltered = sourceFilter.isEmpty && categoryFilter.isEmpty && searchTerms.isEmpty
        let carry = unfiltered ? DiaryJourney.carryOver(day: day) { key in
            (documents.days[key]?.items ?? []).compactMap { item in
                guard item.evidence.first?.source.rawValue == DiaryActivity.visit.rawValue,
                      let entry = JournalVisibleEntry(item, source: nil) else { return nil }
                return line(entry)
            }
        } : []
        let journey = DiaryJourney(lines: items.map(line), carry: carry, foldChats: !allowsEmpty && searchTerms.isEmpty && sourceFilter.isEmpty)
        let lookup = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let context = allowsEmpty ? DiaryDayContext(day: day, now: clock, reading: reading) : nil
        return DiaryJourneyView(journey: journey, photoDay: unfiltered ? day : "", emptyHint: emptyHint, matchingLines: matchingLines,
                                context: context, sourceMarker: { id in
            guard let item = lookup[id], let source = item.icons.first,
                  item.icons.count == 1, DiaryLens.includesChat(item.sources) else { return nil }
            return AnyView(JournalSourceIcon(source: source, evidence: item.evidence))
        }, jump: { revealItem = $0 },
                                showChat: { sourceFilter = DiarySourceGroup.chat.rawValue; selectDate(day, focusClock: false) }) { group, embedded in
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
        let open: (() -> Void)? = (lens == .records || (allowsEmpty && !embedded)) && DiaryLens.isCapture(entry.sources) ? {
            if let id = DiaryJourney.original(item.id, day: day, records: documents.localRecords?() ?? []) {
                openOriginal(id)
            } else { missingOriginal = true }
        } : nil
        return JournalItemRow(embedded: embedded, entry: entry, openOriginal: open,
                              visibility: documents.days[day]?.displayChoices?[item.id]?.mode,
                              setVisibility: { mode in
            if !documents.setDisplay(.init(target: item.id, mode: mode), day: day) { removalFailed = true }
        }, suggestionHandled: suggestedID.map(handled) ?? false, isFirst: isFirst, isLast: isLast, compact: compact, revealEvidence: reveal, save: { sentence in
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
            removingEntry = .init(day: day, id: item.id, sentence: item.sentence)
        }, makeTask: lens == .day ? nil : { taskDraft = .init(day: day, quotation: $0, suggestedID: suggestedID) })
    }

    private var entryBar: some View {
        let day = composingDay ?? dayKey
        return JournalInlineEntry(day: day, section: activeCategory, directory: draftDirectory,
                                  documents: documents, focus: $entryFocus) { item in
            closeSearch()
            if activeCategory != nil { categoryFilter = item.section.rawValue }
            if !sourceScope.accepts([]) { sourceFilter = "" }
            selectDate(day)
            revealItem = item.id
        }
        .id([day, categoryFilter])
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
                        .foregroundStyle(RecordTimeColor.metadata).font(.caption)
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
                        Button("删除", role: .destructive) { removingEntry = .init(day: day, id: item.id, sentence: item.sentence) }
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

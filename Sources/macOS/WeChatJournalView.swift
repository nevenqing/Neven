import SwiftUI

@MainActor
struct WeChatJournalView: View {
    @ObservedObject var store: WeChatJournalStore
    @ObservedObject var documents: JournalDocumentStore
    let taskTopics: [InboxClassificationItem]
    let createTask: (JournalTaskDraft, String, String?, Date?) -> UUID?
    let undoTask: (UUID) -> Bool
    @Binding var selectedDayKey: String
    @Binding var sourceFilter: String
    @Binding var categoryFilter: String
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @ObservedObject private var database = WeChatJournalDatabaseSettings.shared
    @AppStorage("journal.feishu.document") private var feishuDocument = ""
    @State private var taskDraft: JournalTaskDraft?
    @State private var createdTask: UUID?
    @State private var importingFeishu = false
    @State private var feishuStatus: [String: String] = [:]
    @State private var openSupplements: Set<String> = []
    @State private var revealItem: UUID?
    @State private var hoveredDay: String?
    @State private var showsCalendar = false
    @State private var showsSources = false
    @State private var showsSchedule = false
    @State private var exportFolder: URL?
    @State private var sourceLabel = ""
    @State private var showsDatabaseOptions = false
    @State private var showsDatabaseFeedback = false
    @State private var readMatchesSource = true

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = WeChatJournalStore.timeZone
        return calendar
    }()

    private static func dateFormatter(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter
    }

    private static let heading = dateFormatter("yyyy年M月d日")
    private static let weekday = dateFormatter("EEEE")
    private static let timestamp = dateFormatter("yyyy年M月d日 HH:mm")
    private var selectedDay: Date { JournalInput.date(from: dayKey) ?? Date() }
    private var today: String { WeChatJournalStore.dayKey(for: .now) }
    private var yesterday: String { WeChatJournalStore.dayKey(for: Self.calendar.date(byAdding: .day, value: -1, to: .now) ?? .now) }
    private var dayKey: String { JournalInput.validDay(selectedDayKey) ? selectedDayKey : yesterday }
    private var page: JournalDay { documents.days[dayKey] ?? JournalDay() }
    private var activeCategory: JournalSection? { JournalSection(rawValue: categoryFilter) }
    @SceneStorage("journal.timeWindow") private var windowFilter = HistoryWindow.all
    let scrollMemory: InboxScrollMemory
    let presentInsight: (ContextInsightRequest) -> Void
    @State private var foldedDates = Set<QuickMemoPeriod>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var foldAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }
    @State private var showsSearch = false
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    private var searchTerms: [String] { searchText.split(whereSeparator: \.isWhitespace).map(String.init) }
    private func matchesQuery(_ item: JournalItem, day: String, terms: [String]) -> Bool {
        guard !terms.isEmpty else { return true }
        return DiaryBrowser.matches(terms, day: day, sentence: sourceExcerpt(for: item) ?? item.sentence,
                                    time: item.timeLabel, section: item.section.rawValue,
                                    sources: activeSource.map { [$0.rawValue] } ?? item.evidence.map { $0.source.rawValue })
    }

    private func closeSearch() {
        searchText = ""
        showsSearch = false
        searchFocused = false
    }

    private var dateGroups: [HistoryWindow.DayGroup] {
        let terms = searchTerms
        let keys = documents.days.compactMap { day, page -> String? in
            let hasLine = (page.items + page.pending).contains {
                (activeCategory == nil || $0.section == activeCategory) && matchesSource($0)
                    && !$0.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && matchesQuery($0, day: day, terms: terms)
            }
            let showStatus = terms.isEmpty && categoryFilter.isEmpty && sourceFilter.isEmpty && page.visibleStatus != nil
            return hasLine || showStatus ? day : nil
        }
        return DiaryBrowser.groups(keys, range: windowFilter, now: clock)
    }

    private func previewLines(_ day: String) -> [DiaryBrowser.Line] {
        guard let document = documents.days[day] else { return [] }
        let terms = searchTerms
        func lines(_ items: [JournalItem], supplemental: Bool) -> [DiaryBrowser.Line] {
            filteredTimeline(items).compactMap { item in
                guard matchesQuery(item, day: day, terms: terms) else { return nil }
                let text = sourceExcerpt(for: item) ?? item.sentence
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let sources = activeSource.map { [$0.rawValue] } ?? Set(item.evidence.map { $0.source.rawValue }).sorted()
                return .init(id: item.id, time: item.timeLabel, section: item.section.rawValue,
                             sentence: text, sources: sources, supplemental: supplemental)
            }
        }
        return lines(document.items, supplemental: false) + lines(document.pending, supplemental: true)
    }

    private func filteredTimeline(_ items: [JournalItem]) -> [JournalItem] {
        JournalItem.chronological(items.filter {
            (activeCategory == nil || $0.section == activeCategory) && matchesSource($0)
        })
    }

    private func matchesSource(_ item: JournalItem) -> Bool {
        if sourceFilter == DiaryBrowser.manual { return item.evidence.isEmpty }
        return activeSource.map { !item.passages(for: $0).isEmpty } ?? true
    }

    private func reviewJournal() {
        let selectedDays = windowFilter == .all && searchTerms.isEmpty ? [dayKey] : dateGroups.flatMap(\.days)
        var days: [String: [CaptureBrowseCatalog.DiaryLine]] = [:]
        for day in selectedDays {
            let content = previewLines(day)
            if !content.isEmpty { days[day] = content }
        }
        let range = !searchTerms.isEmpty ? "搜索结果" : (windowFilter == .all ? dayKey : windowFilter.rawValue)
        let title = ["日记", range, categoryFilter, sourceFilter].filter { !$0.isEmpty }.joined(separator: " · ")
        presentInsight(ContextInsightRequest(title: title, days: days))
    }

    private var activeSource: JournalSource? {
        sourceFilter.isEmpty ? nil : JournalSource(rawValue: sourceFilter)
    }
    private var sourceOptions: [JournalSource] {
        let additional = Set(documents.days.values.flatMap(\.items).flatMap(\.evidence).map(\.source)).subtracting([.wechat, .feishu])
        return [.wechat, .feishu] + additional.sorted { $0.rawValue < $1.rawValue }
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
                    HStack(spacing: 6) {
                        Button {
                            if width >= 754 { showFilters.toggle() } else { filterPopover.toggle() }
                        } label: {
                            Image(systemName: "sidebar.left").frame(width: 28, height: 28)
                        }
                        .help("日记筛选").accessibilityLabel("日记筛选")
                        .popover(isPresented: $filterPopover) { filterPanel.frame(width: 200, height: 460) }
                        Text(windowFilter.rawValue).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        Button {
                            month = selectedDay
                            calendarMode.toggle()
                        } label: {
                            Image(systemName: calendarMode ? "list.bullet" : "calendar")
                                .frame(width: 28, height: 28)
                                .foregroundStyle(SuishouTheme.ink)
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
                                .onChange(of: searchText) { _, _ in resetSelection() }
                                .onExitCommand(perform: closeSearch)
                            Button(action: closeSearch) {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                    .frame(width: 22, height: 24)
                            }.buttonStyle(WorkspaceControlStyle()).accessibilityLabel("退出日记搜索")
                        }
                        .padding(.leading, 10).padding(.trailing, 4).frame(minHeight: 30)
                        .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 12).padding(.bottom, 8)
                    }
                    if !inline && (!categoryFilter.isEmpty || !sourceFilter.isEmpty) {
                        Button { categoryFilter = ""; sourceFilter = ""; resetSelection() } label: {
                            Label([categoryFilter, sourceFilter].filter { !$0.isEmpty }.joined(separator: " · "), systemImage: "xmark.circle.fill")
                        }.buttonStyle(.plain).font(.callout).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                        .accessibilityHint("清除类型和来源筛选")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 6)
                    }
                    if narrow {
                        HStack {
                            settingsControls
                            Spacer()
                            Button("补记今天") { sourceFilter = ""; windowFilter = .all; selectDate(today); addEntry(in: activeCategory ?? .life) }
                        }.buttonStyle(.plain).padding(.horizontal, 16).padding(.bottom, 8)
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
                                Image(systemName: "chevron.left").frame(width: 28, height: 28)
                            }.accessibilityLabel("返回日记列表")
                        }
                        Text("时间线").font(.system(size:13,weight:.medium)).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                        Spacer(minLength: 0)
                        settingsControls
                        Menu {
                            ForEach(JournalSection.allCases) { section in
                                Button("补记" + section.rawValue) { addEntry(in: section) }
                            }
                        } label: {
                            Image(systemName: "plus").frame(width: 28, height: 28)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help("补记所选日期").accessibilityLabel("补记")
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
                    .keyboardShortcut("z", modifiers: .command)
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
            MacInsightLauncher(hint: windowFilter == .all ? "回顾所选日期的日记" : "回顾" + windowFilter.rawValue + "的日记",
                               action: reviewJournal)
                .padding(.trailing, 14).padding(.bottom, 16)
        }
        .sheet(item: $taskDraft) { draft in
            JournalTaskSheet(draft: draft, topics: taskTopics) { title, topic, date in
                guard let task = createTask(draft, title, topic, date) else { return false }
                createdTask = task
                return true
            }
        }
        .onChange(of: store.isWorking) { _, working in
            if showsSources { refreshSource() }
            if working { readMatchesSource = true }
        }
    }

    @ViewBuilder private var settingsControls: some View {
        Button { showSources() } label: {
            Image(systemName: "square.stack").frame(width: 28, height: 28)
        }
        .help("来源设置").accessibilityLabel("来源设置").accessibilityIdentifier("journalSourceSettings")
        .popover(isPresented: $showsSources, arrowEdge: .bottom) {
            ScrollView { sourceSettings }.frame(width: 385).frame(idealHeight: 460, maxHeight: 570)
        }
        scheduleButton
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
                                             active: active, today: Self.calendar.component(.day, from: clock),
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
                        filterRow(source.rawValue, value: source.rawValue,
                                  icon: source == .wechat ? "bubble.left.and.bubble.right" : "paperplane", filter: $sourceFilter)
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
                Image(systemName: icon).font(.system(size: 14)).frame(width: 18)
                    .foregroundStyle(SuishouTheme.ink.opacity(0.78)).accessibilityHidden(true)
                Text(label).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                if active {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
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
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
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
                Image(systemName: "magnifyingglass").font(.system(size: 26)).accessibilityHidden(true)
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
            ScrollViewReader { scroll in
                ScrollView {
                    Group {
                        if !searchTerms.isEmpty && previewLines(dayKey).isEmpty {
                            VStack(spacing: 10) {
                                Text("当前日期没有匹配的记录")
                                    .font(.system(size: 13, weight: .medium)).foregroundStyle(SuishouTheme.muted)
                                Button("清除搜索", action: closeSearch).buttonStyle(.link)
                            }.frame(maxWidth: .infinity).padding(.top, 30)
                        } else {
                            timelineDay(compact: compact)
                        }
                    }
                        .background(InboxScrollAnchor(memory: scrollMemory, section: "journal/" + dayKey + "/" + sourceFilter + "/" + categoryFilter))
                        .frame(maxWidth: maxWidth, alignment: .leading)
                        .padding(.horizontal, inset).padding(.bottom, 72)
                        .frame(maxWidth: .infinity)
                }
                .id([dayKey, sourceFilter, categoryFilter])
                .accessibilityIdentifier("journalTimeline")
                .onChange(of: revealItem) { _, id in
                    if let id { scroll.scrollTo(id, anchor: .center) }
                }
            }
        }
        .onChange(of: dayKey) { _, _ in revealItem = nil }
    }

    private var emptyTimelineLabel: String {
        if page.items.isEmpty && page.pending.isEmpty { return "这一天还没有日记" }
        let category = activeCategory.map(\.rawValue) ?? ""
        if let activeSource { return "当天没有来自\(activeSource.rawValue)的\(category)记录" }
        return "当天没有\(category)记录"
    }

    private func timelineDay(compact: Bool) -> some View {
        let day = dayKey
        let items = filteredTimeline(page.items)
        let pending = filteredTimeline(page.pending)
        return LazyVStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                datePickerButton
                Spacer()
            }.padding(.top,25).padding(.bottom,4)
            if documents.unsavedDays.contains(day) {
                Button("草稿未保存 · 重试") { documents.save(day) }.buttonStyle(.link).font(.caption)
            }
            if let status = page.visibleStatus, categoryFilter.isEmpty, sourceFilter.isEmpty, searchTerms.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label(status.detail, systemImage: status.incomplete ? "clock" : "checkmark.circle")
                        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    HStack(spacing: 10) {
                        if status.incomplete {
                            if schedule.enabled { Text("来源更新后自动补录").foregroundStyle(.secondary) }
                            Button("查看来源") { showSources() }.buttonStyle(.link)
                        }
                        if items.isEmpty && pending.isEmpty {
                            Button("补记") { addEntry(in: .life) }.buttonStyle(.link)
                        }
                    }.font(.caption)
                }.font(.callout).padding(.top, 8)
            } else if items.isEmpty && pending.isEmpty {
                HStack(spacing: 10) {
                    Text(emptyTimelineLabel)
                        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    if page.items.isEmpty && page.pending.isEmpty {
                        Button("补记") { addEntry(in: activeCategory ?? .life) }.buttonStyle(.link)
                    } else {
                        Button("显示全部") { sourceFilter = ""; categoryFilter = "" }
                            .buttonStyle(.link)
                    }
                }
                .font(.callout)
                .padding(.top, 8)
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    timelineItem(item, day: day, compact: compact, isFirst: item.id == items.first?.id, isLast: item.id == items.last?.id)
                        .id(item.id)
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
        }
        .padding(.top, 4)
    }

    private func sourceExcerpt(for item: JournalItem) -> String? {
        activeSource.flatMap { source -> String? in
            guard item.evidence.contains(where: { $0.source != source }),
                  let excerpt = item.passages(for: source).first?.sentence,
                  excerpt != item.sentence else { return nil }
            return excerpt
        }
    }

    private func timelineItem(_ item: JournalItem, day: String, compact: Bool, isFirst: Bool, isLast: Bool) -> some View {
        return JournalItemRow(item: item, sourceSentence: sourceExcerpt(for: item), activeSource: activeSource, isFirst: isFirst, isLast: isLast,
                              compact: compact, focusRequest: $revealItem,
                              save: { sentence in
            guard sentence != item.sentence else { return }
            documents.edit(day) {
                if let index = $0.items.firstIndex(where: { $0.id == item.id }) {
                    $0.items[index].text = sentence
                    $0.items[index].title = ""
                }
            }
        }, remove: {
            documents.edit(day) { $0.items.removeAll { $0.id == item.id } }
        }, makeTask: { taskDraft = .init(day: day, quotation: $0) })
    }

    private func addEntry(in section: JournalSection) {
        closeSearch()
        let item = JournalItem(section: section)
        if activeCategory != nil { categoryFilter = section.rawValue }
        if sourceFilter != DiaryBrowser.manual { sourceFilter = "" }
        documents.edit(dayKey) { $0.items.append(item) }
        revealItem = item.id
    }

    private func showSources() {
        refreshSource()
        showsDatabaseFeedback = false
        showsSources.toggle()
    }

    private var datePickerButton: some View {
        Button { showsCalendar.toggle() } label: {
            HStack(spacing: 4) {
                VStack(alignment:.leading,spacing:7) {
                    HStack(spacing:8) {
                        Circle().fill(SuishouTheme.accent).frame(width:7,height:7)
                        Text(String(dayKey.prefix(4))+" 年  ·  "+selectedDay.formatted(.dateTime.weekday(.wide).locale(Locale(identifier:"zh_CN"))))
                        Image(systemName:"chevron.down").font(.system(size:10,weight:.medium))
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
        Button { showsSchedule.toggle() } label: {
            Label("定时", systemImage: schedule.enabled ? "clock.fill" : "clock")
                .fixedSize().padding(.horizontal, 4).frame(minHeight: 28)
        }
        .help("自动生成日记设置")
        .accessibilityLabel("定时生成日记")
        .accessibilityValue(schedule.enabled ? "已开启" : "已关闭")
        .accessibilityIdentifier("journalScheduleSettings")
        .popover(isPresented: $showsSchedule, arrowEdge: .bottom) { scheduleSettings }
    }

    private func pendingRecords(_ items: [JournalItem], day: String) -> some View {
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text([item.timeLabel, item.evidence.first?.source.rawValue, item.section.rawValue]
                        .compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(SuishouTheme.workspaceSecondaryText).font(.caption)
                    Text(item.sentence).textSelection(.enabled)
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

    private var sourceSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Self.heading.string(from: selectedDay)).font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                Text("飞书日记").font(.headline)
                Text("文档缺少当天内容时，自动读取本人发送、提及我的飞书消息和日程，由 Codex 整理。").font(.caption).foregroundStyle(.secondary)
                TextField("粘贴豆包生成的飞书文档链接", text: $feishuDocument)
                    .accessibilityIdentifier("journalFeishuDocument")
                    .onSubmit { importFeishu() }
                Button(importingFeishu ? "正在读取…" : "读取当天飞书日记") { importFeishu() }
                    .disabled(importingFeishu || feishuDocument.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let state = feishuStatus[dayKey] {
                    Text(state).font(.callout).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                }
                if let coverage = page.coverage[JournalSource.feishu.rawValue] {
                    DisclosureGroup("查看飞书来源覆盖") {
                        Text(verbatim: coverage).font(.caption).textSelection(.enabled)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("当前微信来源")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(verbatim: sourceLabel)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("activeWeChatJournalSource")
            }
            HStack {
                Button(exportFolder == nil ? "选择导出文件夹…" : "更换导出文件夹…") {
                    if WeChatJournalSource.chooseFolder() {
                        exportSelectionChanged()
                    }
                }
                .accessibilityIdentifier("chooseWeChatJournalExport")
                if exportFolder != nil {
                    Button("移除") {
                        WeChatJournalSource.clearFolder()
                        exportSelectionChanged()
                    }
                    .help("从日记来源中移除这个文件夹")
                }
            }
            Text("选择一次导出根目录，即可读取按日存放的 messages.json、已发布的微信快照或 JSON、JSONL 聊天导出。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("使用其他数据库", isExpanded: $showsDatabaseOptions) {
                VStack(alignment: .leading, spacing: 8) {
                    if let name = database.sourceName {
                        Text(verbatim: name)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    HStack {
                        Button(database.sourceName == nil ? "选择数据库…" : "更换数据库…") {
                            refreshAfterDatabaseAction(changed: database.chooseSource())
                        }
                        .accessibilityIdentifier("chooseWeChatJournalDatabase")
                        if database.sourceName != nil {
                            Button("移除数据库") {
                                refreshAfterDatabaseAction(changed: database.forgetSource())
                            }
                        }
                    }
                    if showsDatabaseFeedback && !database.status.isEmpty {
                        Text(verbatim: database.status)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            HStack {
                if store.isWorking { ProgressView().controlSize(.small) }
                Button("生成当天微信日记") {
                    let day = selectedDay
                    Task { await store.generate(for: day) }
                }
                .disabled(store.isWorking)
                .accessibilityIdentifier("generateWeChatJournal")
            }
            if readMatchesSource && !store.status.isEmpty && (store.statusDay == nil || store.statusDay == dayKey) {
                Text(verbatim: store.status).font(.caption).foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("journalSourceStatus")
            }
            if readMatchesSource, let last = store.lastSourceDate {
                Text("最新可读微信消息 · " + Self.timestamp.string(from: last))
                    .font(.caption).foregroundStyle(SuishouTheme.workspaceSecondaryText)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var scheduleSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("每天自动生成昨天的日记", isOn: Binding(
                get: { schedule.enabled },
                set: { schedule.setEnabled($0) }
            ))
            .toggleStyle(.switch)
            .accessibilityIdentifier("enableAutomaticWeChatJournal")
            DatePicker("每天开始时间", selection: Binding(
                get: { schedule.runTime },
                set: { schedule.setRunTime($0) }
            ), displayedComponents: .hourAndMinute)
            .datePickerStyle(.stepperField)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .accessibilityIdentifier("journalDailyStartTime")
            Text(schedule.supportsBackgroundLaunch
                    ? "按 Mac 本机时间运行，整理昨天的微信和飞书记录。错过后会在唤醒或下次登录时补跑。"
                    : "按 Mac 本机时间运行。安装版支持退出后在后台自动启动。")
                .font(.callout)
                .foregroundStyle(.secondary)
            if schedule.enabled, let status = page.visibleStatus, status.incomplete {
                Divider()
                Text(dayKey + " · " + status.label).font(.callout)
                if let retry = schedule.retryDate(for: dayKey), retry > .now {
                    Text("下次补读约 " + Self.timestamp.string(from: retry)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !schedule.wakeError.isEmpty {
                Text(verbatim: schedule.wakeError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("重试后台设置") { schedule.refreshBackgroundLaunch() }
                    .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }

    private func refreshSource() {
        let current = WeChatJournalSource.currentSourceLabel
        if !sourceLabel.isEmpty && current != sourceLabel { readMatchesSource = false }
        sourceLabel = current
        exportFolder = WeChatJournalSource.customFolderURL
    }

    private func exportSelectionChanged() {
        readMatchesSource = false
        showsDatabaseFeedback = false
        showsDatabaseOptions = false
        refreshSource()
        schedule.exportFolderDidChange()
    }

    private func refreshAfterDatabaseAction(changed: Bool) {
        if changed { readMatchesSource = false }
        showsDatabaseFeedback = !database.status.isEmpty
        refreshSource()
    }

    private func importFeishu() {
        guard !importingFeishu, let url = URL(string: feishuDocument.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        let day = dayKey
        importingFeishu = true
        feishuStatus[day] = nil
        Task {
            defer { importingFeishu = false }
            do {
                try await documents.refreshFeishu(day: day, document: url)
                feishuStatus[day] = "已读取当天飞书记录。"
            } catch {
                feishuStatus[day] = error.localizedDescription
            }
        }
    }

}

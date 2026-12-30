import SwiftUI

struct TaskDatePicker: View {
    let date: Date?
    let recurrence: TaskRecurrence?
    let recurrenceAnchor: Date?
    let allowsRecurrence: Bool
    let onApply: (TaskSchedule) -> Void

    private enum Page { case calendar, lunar, repeatOptions, customRepeat, repeatEnd }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedDate: Date?
    @State private var visibleMonth: Date
    @State private var selectedRecurrence: TaskRecurrence?
    @State private var precision: CaptureDeadlinePrecision
    @State private var clock: Date
    @State private var reminder: Int?
    @State private var page: Page = .calendar

    private let cellSize: CGFloat = 32
    private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

    init(schedule: TaskSchedule, recurrenceAnchor: Date? = nil, allowsRecurrence: Bool = true,
         onApply: @escaping (TaskSchedule) -> Void) {
        let date = schedule.date
        let recurrence = schedule.recurrence
        _precision = State(initialValue: schedule.precision)
        _reminder = State(initialValue: schedule.reminderMinutes)
        _clock = State(initialValue: schedule.precision == .time ? schedule.date ?? Date() : Date())
        self.date = date
        self.recurrence = recurrence
        self.recurrenceAnchor = recurrenceAnchor
        self.allowsRecurrence = allowsRecurrence
        self.onApply = onApply
        let calendar = Calendar.current
        _selectedDate = State(initialValue: date.map { calendar.startOfDay(for: $0) })
        _selectedRecurrence = State(initialValue: date == nil || !allowsRecurrence ? nil : recurrence)
        let anchor = date ?? Date()
        _visibleMonth = State(initialValue: calendar.dateInterval(of: .month, for: anchor)?.start ?? anchor)
    }

    private var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    private var monthDays: [Date] {
        let first = calendar.component(.weekday, from: visibleMonth)
        let leadingDays = (first - calendar.firstWeekday + 7) % 7
        return (0..<42).compactMap { offset in
            calendar.date(byAdding: .day, value: offset - leadingDays, to: visibleMonth).map(calendar.startOfDay(for:))
        }
    }

    private var startDay: Date {
        selectedDate ?? calendar.startOfDay(for: Date())
    }

    private var activeAnchor: Date {
        guard let date, let recurrence, selectedRecurrence?.hasSameCadence(as: recurrence) == true else { return startDay }
        return recurrenceAnchor ?? calendar.startOfDay(for: date)
    }

    @State private var confirmClear = false

    private var endBeforeStart: Bool {
        guard let end = selectedRecurrence?.endDate else { return false }
        return calendar.compare(end, to: startDay, toGranularity: .day) == .orderedAscending
    }

    var body: some View {
        Group {
            switch page {
            case .calendar:
                calendarPage
            case .lunar:
                LunarBirthdayPicker(initial: selectedRecurrence?.lunar ?? LunarAnniversary.from(startDay),
                                    back: { page = .calendar },
                                    choose: { lunar, next in
                                        select(next)
                                        chooseRecurrence(TaskRecurrence(lunar: lunar))
                                    })
            case .repeatOptions:
                TaskRecurrenceOptions(
                    selected: selectedRecurrence, startDay: startDay, anchor: activeAnchor, choose: chooseRecurrence,
                    onCustom: { page = .customRepeat }, onBack: { page = .calendar }
                )
            case .customRepeat:
                TaskRecurrenceForm(
                    startDay: startDay, selected: selectedRecurrence,
                    onApply: { chooseRecurrence($0) }, onBack: { page = .repeatOptions }
                )
            case .repeatEnd:
                TaskRecurrenceEndForm(startDay: startDay, endDate: selectedRecurrence?.endDate,
                                      onApply: setRecurrenceEnd, onBack: { page = .calendar })
            }
        }
        .padding(15)
        .frame(width: 280)
        .foregroundStyle(SuishouTheme.ink)
        .background(SuishouTheme.paper)
        .onExitCommand {
            switch page {
            case .calendar: dismiss()
            case .repeatOptions, .repeatEnd, .lunar: page = .calendar
            case .customRepeat: page = .repeatOptions
            }
        }
        .accessibilityIdentifier("taskDatePicker")
    }

    private var calendarPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                NevenActionIcon.calendar.image(17)
                    .foregroundStyle(SuishouTheme.accent)
                    .accessibilityHidden(true)
                Text("设置日期")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if allowsRecurrence {
                    Spacer(minLength: 0)
                    let value = selectedDate.map { LunarAnniversary.from($0).name }
                    Button { page = .lunar } label: {
                        HStack(spacing: 3) {
                            Text(value.map { "农历 " + $0 } ?? "农历生日")
                            NevenActionIcon.forward.image(12)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(SuishouTheme.accent)
                        .frame(minHeight: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("按农历月、日设置每年重复的生日")
                    .accessibilityIdentifier("taskLunarBirthday")
                }
            }
            shortcuts
            calendarPanel
            VStack(spacing: 5) {
                clockRow
                if allowsRecurrence { TaskReminderRow(precision: precision, minutes: $reminder) }
                if allowsRecurrence { repeatRow }
            }
            footer
        }
    }

    private var clockRow: some View {
        HStack(spacing: 8) {
            NevenActionIcon.clock.image(17).foregroundStyle(SuishouTheme.muted)
            Text("时间").font(.system(size: 12, weight: .medium))
            Spacer(minLength: 4)
            if precision == .time {
                DatePicker("具体时间", selection: $clock, displayedComponents: .hourAndMinute)
                    .labelsHidden().datePickerStyle(.field).controlSize(.small)
            } else if case .period(let label) = precision {
                Button { precision = .allDay } label: {
                    NevenActionIcon.clear.label(label)
                }.buttonStyle(.borderless).help("清除时段")
            } else {
                Text("全天").foregroundStyle(SuishouTheme.muted)
            }
            Toggle("设置时间", isOn: Binding(get: { precision == .time }, set: { enabled in
                if enabled && selectedDate == nil { select(startDay) }
                precision = enabled ? .time : .allDay
            })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .accessibilityIdentifier("taskClockSwitch")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10).frame(height: 34)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 8))
    }

    private var repeatRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            let summary = selectedRecurrence.map { $0.displayLabel(anchor: activeAnchor, calendar: calendar) } ?? "不重复"
            Button { page = .repeatOptions } label: {
                HStack(spacing: 8) {
                    NevenActionIcon.recurrence.image(17)
                        .foregroundStyle(selectedRecurrence == nil ? SuishouTheme.muted : SuishouTheme.accent)
                    Text("重复").font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 4)
                    Text(summary).font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(selectedRecurrence == nil ? SuishouTheme.muted : SuishouTheme.accent)
                    NevenActionIcon.forward.image(14)
                        .foregroundStyle(SuishouTheme.muted)
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重复")
            .accessibilityValue(summary)
            .accessibilityIdentifier("taskDateRepeat")

            if let selectedRecurrence {
                let end = selectedRecurrence.endDate.map {
                    $0.formatted(.dateTime.year().month(.wide).day().locale(Locale(identifier: "zh_Hans_CN")))
                }
                Button { page = .repeatEnd } label: {
                    HStack(spacing: 8) {
                        NevenActionIcon.flag.image(17)
                        Text(end.map { "于 " + $0 + " 结束" } ?? "永不结束")
                            .font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 4)
                        NevenActionIcon.forward.image(14)
                    }
                    .foregroundStyle(SuishouTheme.muted)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重复结束条件")
                .accessibilityValue(end ?? "永不结束")
                .accessibilityIdentifier("taskDateRepeatEnd")
            }

            if endBeforeStart {
                Text("结束日期早于所选日期。")
                    .font(.caption)
                    .foregroundStyle(SuishouTheme.overdue)
            }
        }
    }

    private var shortcuts: some View {
        HStack(spacing: 6) {
            shortcut("今天", icon: .today, offset: 0)
            shortcut("明天", icon: .sunrise, offset: 1)
            shortcut("7 天后", icon: .week(forward: true), offset: 7)
        }
        .padding(4)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 10))
    }

    private func shortcut(_ label: String, icon: SidebarIcon, offset: Int) -> some View {
        let today = calendar.startOfDay(for: Date())
        let target = calendar.date(byAdding: .day, value: offset, to: today) ?? today
        let selected = selectedDate == target
        return Button { select(target) } label: {
            VStack(spacing: 4) {
                icon.glyph(18, selected: selected)
                    .accessibilityHidden(true)
                Text(label).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(selected ? SuishouTheme.accent : SuishouTheme.muted)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(selected ? SuishouTheme.accentWash : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceControlStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("taskDateShortcut-\(offset)")
    }

    private var calendarPanel: some View {
        let days = monthDays
        let upcoming: Set<Date>
        if let first = days.first, let last = days.last, let selectedDate, let selectedRecurrence {
            upcoming = selectedRecurrence.previewDates(after: selectedDate, in: first...last,
                                                       anchor: activeAnchor, calendar: calendar)
        } else {
            upcoming = []
        }
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                let year = calendar.component(.year, from: visibleMonth)
                let month = calendar.component(.month, from: visibleMonth)
                Text(verbatim: "\(year)年\(month)月")
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("taskDateMonth")
                Spacer(minLength: 0)
                HStack(spacing: 1) {
                    navigationButton("上个月", symbol: "chevron.left") { moveMonth(-1) }
                    navigationButton("回到本月", symbol: "circle") { showMonth(containing: Date()) }
                    navigationButton("下个月", symbol: "chevron.right") { moveMonth(1) }
                }
                .padding(2)
                .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 2), count: 7), spacing: 3) {
                ForEach(weekdays, id: \.self) { weekday in
                    Text(weekday)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(SuishouTheme.muted)
                        .frame(height: 18)
                        .accessibilityHidden(true)
                }
                ForEach(days, id: \.self) { day in
                    dayButton(day, upcoming: upcoming.contains(day))
                }
            }
        }
    }

    private func navigationButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            NevenActionIcon.named(symbol, size: 14)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 23, height: 23)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(SuishouTheme.muted)
        .accessibilityLabel(title)
        .help(title)
    }

    private func dayButton(_ day: Date, upcoming: Bool) -> some View {
        let selected = selectedDate.map { calendar.isDate($0, inSameDayAs: day) } ?? false
        let today = calendar.isDateInToday(day)
        let inMonth = calendar.isDate(day, equalTo: visibleMonth, toGranularity: .month)
        let dayNumber = calendar.component(.day, from: day)
        let lunar = LunarAnniversary.from(day, calendar: calendar)
        let spokenDate = day.formatted(.dateTime.year().month(.wide).day().weekday(.wide).locale(Locale(identifier: "zh_Hans_CN")))
        let upcomingFill = SuishouTheme.accent.opacity(colorScheme == .dark ? 0.38 : 0.17)
        let fill = selected ? SuishouTheme.accent : upcoming ? upcomingFill : .clear
        return Button { select(day) } label: {
            VStack(spacing: 0) {
                Text(verbatim: String(dayNumber))
                    .font(.system(size: 12, weight: selected || today || upcoming ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(selected ? SuishouTheme.onAccent : (inMonth || upcoming) ? SuishouTheme.ink : SuishouTheme.muted)
                Text(lunar.caption)
                    .font(.system(size: 9, weight: lunar.day == 1 ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(selected ? SuishouTheme.onAccent : lunar.day == 1 ? SuishouTheme.accent : SuishouTheme.muted)
            }
                .frame(width: cellSize, height: cellSize)
                .background(fill, in: Circle())
                .overlay {
                    if today && !selected { Circle().strokeBorder(SuishouTheme.accent.opacity(0.7), lineWidth: 1) }
                }
                .opacity(inMonth || selected || upcoming ? 1 : 0.64)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(spokenDate + " · 农历" + lunar.name)
        .accessibilityLabel(spokenDate + "，农历" + lunar.name + (today ? "，今天" : ""))
        .accessibilityValue(upcoming ? (selectedRecurrence?.basis == .completionDate ? "预计下次" : "重复日程") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("taskDateDay-\(calendar.component(.year, from: day))-\(calendar.component(.month, from: day))-\(dayNumber)")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                if recurrence != nil { confirmClear = true }
                else { onApply(.init(date: nil)) }
            } label: {
                Text(recurrence == nil ? "清除日期" : "清除日期和重复")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(SuishouTheme.field, in: Capsule())
                    .overlay { Capsule().strokeBorder(SuishouTheme.line) }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(date == nil && selectedDate == nil)
            .accessibilityIdentifier("taskDateClear")
            .confirmationDialog("清除日期会同时取消重复。", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清除日期和重复", role: .destructive) { onApply(.init(date: nil)) }
                Button("取消", role: .cancel) {}
            }

            Button {
                if let selectedDate, !endBeforeStart {
                    onApply(.init(date: precision.date(on: selectedDate, clock: clock, calendar: calendar),
                                  precision: precision, recurrence: selectedRecurrence, reminderMinutes: reminder))
                }
            } label: {
                Text("应用")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selectedDate == nil || endBeforeStart ? SuishouTheme.muted : SuishouTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(selectedDate == nil || endBeforeStart ? SuishouTheme.field : SuishouTheme.accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(selectedDate == nil || endBeforeStart)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("taskDateApply")
        }
        .padding(.top, 3)
    }

    private func chooseRecurrence(_ recurrence: TaskRecurrence?) {
        if let lunar = recurrence?.lunar, selectedRecurrence?.lunar == nil,
           startDay < calendar.startOfDay(for: Date()), let next = lunar.next(onOrAfter: Date()) {
            select(next)
        } else if recurrence != nil && selectedDate == nil { select(startDay) }
        var rule = recurrence
        rule?.endDate = selectedRecurrence?.endDate
        selectedRecurrence = rule
        page = .calendar
    }

    private func setRecurrenceEnd(_ date: Date?) {
        selectedRecurrence?.endDate = date
        page = .calendar
    }

    private func select(_ day: Date) {
        if let rule = selectedRecurrence, rule.lunar != nil, !calendar.isDate(day, inSameDayAs: startDay) {
            selectedRecurrence = TaskRecurrence(lunar: .from(day, calendar: calendar), endDate: rule.endDate)
        }
        selectedDate = calendar.startOfDay(for: day)
        showMonth(containing: day)
    }

    private func showMonth(containing day: Date) {
        if let firstDay = calendar.dateInterval(of: .month, for: day)?.start { visibleMonth = firstDay }
    }

    private func moveMonth(_ direction: Int) {
        guard let day = calendar.date(byAdding: .month, value: direction, to: visibleMonth) else { return }
        showMonth(containing: day)
    }
}

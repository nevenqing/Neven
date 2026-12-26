import SwiftUI

enum TaskCalendarPeriod: String, CaseIterable {
    case month = "月视图"
    case week = "周计划"

    fileprivate var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    fileprivate func dates(containing day: Date) -> [Date] {
        let calendar = self.calendar
        let component: Calendar.Component = self == .month ? .month : .weekOfYear
        guard let start = calendar.dateInterval(of: component, for: day)?.start else { return [] }
        let leading = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let days = self == .month ? calendar.range(of: .day, in: .month, for: start)?.count ?? 0 : 7
        let cellCount = ((leading + days + 6) / 7) * 7
        return (0..<cellCount).compactMap { calendar.date(byAdding: .day, value: $0 - leading, to: start) }
    }

    func title(containing day: Date) -> String {
        guard self == .week else { return calendarText(day, format: "\(year: .defaultDigits)年\(month: .defaultDigits)月") }
        let dates = dates(containing: day)
        guard let first = dates.first, let last = dates.last else { return "" }
        let endFormat: Date.FormatString
        if calendar.isDate(first, equalTo: last, toGranularity: .month) { endFormat = "\(day: .defaultDigits)日" }
        else if calendar.isDate(first, equalTo: last, toGranularity: .year) { endFormat = "\(month: .defaultDigits)月\(day: .defaultDigits)日" }
        else { endFormat = "\(year: .defaultDigits)年\(month: .defaultDigits)月\(day: .defaultDigits)日" }
        return calendarText(first, format: "\(year: .defaultDigits)年\(month: .defaultDigits)月\(day: .defaultDigits)日") + " – " + calendarText(last, format: endFormat)
    }

    func step(_ direction: Int, from day: Date) -> Date {
        let calendar = self.calendar
        if self == .week {
            return calendar.date(byAdding: .weekOfYear, value: direction, to: day) ?? day
        }
        guard let start = calendar.dateInterval(of: .month, for: day)?.start,
              let next = calendar.date(byAdding: .month, value: direction, to: start),
              let days = calendar.range(of: .day, in: .month, for: next) else { return day }
        let offset = min(calendar.component(.day, from: day), days.count) - 1
        return calendar.date(byAdding: .day, value: offset, to: next) ?? day
    }
}

private func calendarText(_ day: Date, format: Date.FormatString) -> String {
    day.formatted(Date.VerbatimFormatStyle(
        format: format, locale: Locale(identifier: "zh_Hans_CN"),
        timeZone: .current, calendar: .current
    ))
}

struct TaskCalendarView: View {
    let records: [Capture]
    @Binding var selectedDay: Date
    let period: TaskCalendarPeriod
    let topicID: (Capture) -> String?
    var topicColor: (String) -> Color? = { _ in nil }
    let openTask: (Capture) -> Void
    let createTask: (Date) -> Void
    let menuActions: (Capture) -> [RecordMenuAction]
    let requestDeletion: (UUID) -> Void
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let dates = period.dates(containing: selectedDay)
        let calendar = period.calendar
        let weeks = max(1, dates.count / 7)
        let hairline = 1 / displayScale
        let scheduled = Dictionary(grouping: records.compactMap { task -> (due: Date, record: Capture)? in
            task.dueDate.map { ($0, task) }
        }, by: { calendar.startOfDay(for: $0.due) })
        VStack(spacing: 0) {
            HStack(spacing: hairline) {
                ForEach(["周一", "周二", "周三", "周四", "周五", "周六", "周日"], id: \.self) { day in
                    Text(day)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(SuishouTheme.muted)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 30)
            Rectangle().fill(SuishouTheme.line).frame(height: hairline)
            GeometryReader { geometry in
                let height = max(0, (geometry.size.height - CGFloat(weeks - 1) * hairline) / CGFloat(weeks))
                let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: hairline), count: 7)
                LazyVGrid(columns: columns, spacing: hairline) {
                    ForEach(dates, id: \.self) { date in
                        let tasks = (scheduled[date] ?? []).sorted { $0.due < $1.due }.map(\.record)
                        TaskCalendarDayCell(
                            date: date, tasks: tasks, selected: calendar.isDate(selectedDay, inSameDayAs: date),
                            visibleMonth: period == .week || calendar.isDate(selectedDay, equalTo: date, toGranularity: .month),
                            height: height, topicID: topicID, topicColor: topicColor,
                            select: { selectedDay = date }, openTask: openTask, createTask: { createTask(date) },
                            menuActions: menuActions, requestDeletion: requestDeletion
                        )
                    }
                }
                .background(SuishouTheme.line)
            }
        }
        .background(SuishouTheme.paper)
    }
}

private struct TaskCalendarDayCell: View {
    let date: Date
    let tasks: [Capture]
    let selected: Bool
    let visibleMonth: Bool
    let height: CGFloat
    let topicID: (Capture) -> String?
    var topicColor: (String) -> Color? = { _ in nil }
    let select: () -> Void
    let openTask: (Capture) -> Void
    let createTask: () -> Void
    let menuActions: (Capture) -> [RecordMenuAction]
    let requestDeletion: (UUID) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var showingAgenda = false

    private let stripHeight: CGFloat = 19
    private let stripSpacing: CGFloat = 2
    private let headingHeight: CGFloat = 28
    private var today: Bool { Calendar.current.isDateInToday(date) }
    private var dayKey: String { calendarText(date, format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)") }
    private var dayTitle: String { calendarText(date, format: "\(month: .defaultDigits)月\(day: .defaultDigits)日 \(weekday: .wide)") }
    private var capacity: Int { max(1, Int((height - headingHeight - 3 + stripSpacing) / (stripHeight + stripSpacing))) }

    var body: some View {
        let visibleCount = min(tasks.count, capacity)
        let remaining = tasks.count - visibleCount
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(selected ? SuishouTheme.workspaceRecordSelection : .clear)
                .background(SuishouTheme.paper)
                .contentShape(Rectangle())
                .gesture(TapGesture(count: 2).onEnded {
                    select()
                    createTask()
                }.exclusively(before: TapGesture().onEnded { select() }))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel((today ? "今天，" : "") + dayTitle)
                .accessibilityValue("\(tasks.count) 项任务")
                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
                .accessibilityAction { select() }
                .accessibilityAction(named: Text("新建任务")) { select(); createTask() }
                .accessibilityIdentifier("taskCalendarDay-" + dayKey)
            VStack(alignment: .leading, spacing: 0) {
                dateHeading
                VStack(spacing: stripSpacing) {
                    ForEach(tasks.prefix(visibleCount)) { task in
                        HStack(spacing: 2) {
                            let showsMore = remaining > 0 && task.id == tasks[visibleCount - 1].id
                            taskButton(task, inAgenda: false)
                            if showsMore { moreButton(count: remaining) }
                        }
                    }
                }
                .padding(.horizontal, 3)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipped()
    }

    private var dateHeading: some View {
        let day = Calendar.current.component(.day, from: date)
        return HStack(spacing: 0) {
            Text(day == 1 && !today ? calendarText(date, format: "\(month: .defaultDigits)月\(day: .defaultDigits)日") : String(day))
                .font(.system(size: 13, weight: today ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(today ? SuishouTheme.paper : visibleMonth ? SuishouTheme.ink : SuishouTheme.muted)
                .frame(minWidth: 22, minHeight: 22)
                .background { if today { Circle().fill(SuishouTheme.workspaceUpcoming) } }
        }
        .padding(.leading, 4)
        .frame(height: headingHeight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func moreButton(count: Int) -> some View {
        Button {
            if visibleMonth { select() }
            showingAgenda = true
        } label: {
            Text("+\(count)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(SuishouTheme.ink)
                .padding(.horizontal, 3)
                .frame(minWidth: 21, minHeight: stripHeight)
                .background(SuishouTheme.selection, in: RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .help("查看当天全部 \(tasks.count) 项任务")
        .accessibilityLabel("查看\(dayTitle)全部 \(tasks.count) 项任务")
        .accessibilityIdentifier("taskCalendarMore-" + dayKey)
        .popover(isPresented: $showingAgenda) {
            VStack(alignment: .leading, spacing: 8) {
                Text(dayTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(tasks) { task in taskButton(task, inAgenda: true) }
                    }
                }
                .frame(height: min(CGFloat(tasks.count) * 32 - 4, 288))
            }
            .padding(12)
            .frame(width: 280)
        }
    }

    private func taskButton(_ task: Capture, inAgenda: Bool) -> some View {
        let time = task.deadlineSuffix.trimmingCharacters(in: .whitespaces)
        let title = (time.isEmpty ? "" : time + " ") + task.taskDisplayTitle
        let label = task.completed ? title + "，已完成" : title
        return Button {
            showingAgenda = false
            select()
            openTask(task)
        } label: {
            Text(verbatim: title)
            .lineLimit(1)
            .strikethrough(task.completed)
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(task.completed ? SuishouTheme.muted : SuishouTheme.ink)
            .padding(.horizontal, inAgenda ? 8 : 4)
            .frame(maxWidth: .infinity)
            .frame(height: inAgenda ? 28 : stripHeight)
            .background(tint(for: task).opacity(task.completed ? 0.09 : colorScheme == .dark ? 0.36 : 0.19), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier((inAgenda ? "taskCalendarAgenda-" : "taskCalendarTask-") + task.id.uuidString)
        .recordContextMenu(id: task.id, menuActions(task), onDelete: requestDeletion)
    }

    private static let unfiledTint = Color(red: 0.38, green: 0.55, blue: 0.69)
    private static let topicTints = [
        Color(red: 0.32, green: 0.59, blue: 0.58),
        Color(red: 0.49, green: 0.53, blue: 0.70),
        Color(red: 0.45, green: 0.59, blue: 0.42),
        Color(red: 0.68, green: 0.53, blue: 0.37),
        Color(red: 0.59, green: 0.46, blue: 0.65),
        Color(red: 0.68, green: 0.46, blue: 0.49),
        Color(red: 0.61, green: 0.59, blue: 0.39)
    ]

    private func tint(for task: Capture) -> Color {
        guard let topic = topicID(task) else { return Self.unfiledTint }
        if let color = topicColor(topic) { return color }
        // Category IDs survive renaming and reordering. Swift's randomized hash does not survive relaunch.
        let hash = topic.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        return Self.topicTints[Int(hash) % Self.topicTints.count]
    }
}

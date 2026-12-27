import Foundation

enum CaptureDeadlinePrecision: Codable, Hashable, Sendable {
    case allDay
    case time
    case period(String)

    func suffix(for date: Date, calendar: Calendar = .current) -> String {
        switch self {
        case .allDay: return ""
        case .period(let name): return " " + name
        case .time:
            return String(format: " %02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        }
    }

    func date(on day: Date, clock: Date, calendar: Calendar = .current) -> Date {
        guard self == .time else { return calendar.startOfDay(for: day) }
        return calendar.date(bySettingHour: calendar.component(.hour, from: clock),
                             minute: calendar.component(.minute, from: clock), second: 0, of: day)
            ?? calendar.startOfDay(for: day)
    }
}

extension CaptureClassifier.DeadlineMatch {
    func recurrence(in text: String) -> TaskRecurrence? {
        let token = text[range]
        if token.hasPrefix("每月") { return .init(frequency: .monthly) }
        if token.hasPrefix("每周") || token.hasPrefix("每星期") { return .init(frequency: .weekly) }
        if token.hasPrefix("每天") { return .init(frequency: .daily) }
        return nil
    }

    var precision: CaptureDeadlinePrecision {
        if let periodLabel { return .period(periodLabel) }
        return hasTime ? .time : .allDay
    }
}

extension Capture {
    // Some older versions kept the clock only in the unedited title.
    var workspaceDeadline: (date: Date, precision: CaptureDeadlinePrecision)? {
        guard let dueDate else { return nil }
        if dueDateIsManual != true,
           let match = CaptureClassifier.detectedDeadline(in: text, capturedAt: createdAt, defaultDay: dueDate),
           match.date == dueDate || Calendar.current.startOfDay(for: match.date) == dueDate {
            return (match.date, match.precision)
        }
        let fallback: CaptureDeadlinePrecision = dueDate == Calendar.current.startOfDay(for: dueDate) ? .allDay : .time
        return (dueDate, dueDateIsManual == true ? manualPrecision ?? fallback : fallback)
    }

    var deadlinePrecision: CaptureDeadlinePrecision { workspaceDeadline?.precision ?? .allDay }
    var deadlineSuffix: String { workspaceDeadline.map { $0.precision.suffix(for: $0.date) } ?? "" }

    // A date-only gesture moves this occurrence. Explicitly selecting "all day"
    // is the only way to clear the clock without clearing the date.
    mutating func applyWorkspaceSchedule(_ date: Date?, recurrence: TaskRecurrence?,
                                         precision: CaptureDeadlinePrecision? = nil,
                                         calendar: Calendar = .current) {
        let old = workspaceDeadline
        let rule = date == nil ? nil : recurrence
        let selectedPrecision = precision ?? old?.precision ?? .allDay
        let scheduled = date.map { day in
            selectedPrecision.date(on: day, clock: precision == nil ? old?.date ?? day : day, calendar: calendar)
        }
        guard scheduled != dueDate || taskRecurrence != rule ||
                (scheduled == nil ? dueDateIsManual != true : old?.precision != selectedPrecision) else { return }
        if dueDateIsManual != true, dueDate != nil {
            let title = taskDisplayTitle
            if title != "未命名任务" { text = title }
        }
        if let rule, let date {
            if taskRecurrence?.hasSameCadence(as: rule) == true, let old {
                taskRecurrenceAnchor = taskRecurrenceAnchor ?? calendar.startOfDay(for: old.date)
            } else {
                taskRecurrenceAnchor = calendar.startOfDay(for: date)
            }
        } else {
            taskRecurrenceAnchor = nil
        }
        taskRecurrence = rule
        dueDateIsManual = true
        manualPrecision = scheduled == nil ? nil : selectedPrecision
        dueDate = scheduled
        if scheduled == nil { reminderMinutes = nil }
    }

    var deadlineLabel: String? {
        dueDate.map(Self.deadlineLabel(for:))
    }

    static func deadlineLabel(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "今天" }
        if calendar.isDateInTomorrow(date) { return "明天" }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.calendar = calendar
        formatter.dateFormat = calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? "M月d日" : "yyyy年M月d日"
        return formatter.string(from: date)
    }

    static func exactDeadlineLabel(for date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy年M月d日 EEEE"
        return formatter.string(from: date)
    }

    static func relativeDeadlineLabel(for date: Date, today: Date = Date(), calendar: Calendar = .current) -> String {
        let from = calendar.startOfDay(for: today)
        let to = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: from, to: to).day ?? 0
        switch days {
        case 0: return "今天"
        case 1: return "明天"
        case ..<0: return "逾期 \(-days) 天"
        default: return "剩余 \(days) 天"
        }
    }
}

struct TaskSchedule: Equatable {
    let date: Date?
    let precision: CaptureDeadlinePrecision
    let recurrence: TaskRecurrence?
    let reminderMinutes: Int?

    init(date: Date?, precision: CaptureDeadlinePrecision = .allDay, recurrence: TaskRecurrence? = nil, reminderMinutes: Int? = nil) {
        self.date = date
        self.precision = date == nil ? .allDay : precision
        self.recurrence = date == nil ? nil : recurrence
        self.reminderMinutes = date == nil ? nil : reminderMinutes
    }

    init(_ task: Capture) {
        let value = task.workspaceDeadline
        self.init(date: value?.date, precision: value?.precision ?? .allDay, recurrence: task.taskRecurrence, reminderMinutes: task.effectiveReminder)
    }

    var label: String? {
        date.map { Capture.deadlineLabel(for: $0) + precision.suffix(for: $0) }
    }
}

extension CaptureStore {
    /// Re-read the schedule when committing. A simultaneous edit to the body can survive.
    @MainActor
    func applySchedule(_ selection: TaskSchedule, for id: UUID, replacing expected: TaskSchedule) -> Bool {
        guard var latest = records.first(where: { $0.id == id }), latest.kind == .task,
              latest.archivedTaskStatus == nil, !latest.completed, TaskSchedule(latest) == expected else {
            scheduleConflict()
            return false
        }
        if selection == expected { return true }
        latest.applyWorkspaceSchedule(selection.date, recurrence: selection.recurrence, precision: selection.precision)
        latest.reminderMinutes = selection.reminderMinutes
        return update(latest, preserveDueDate: true, preserveLink: true)
    }
}

extension Capture {
    var effectiveReminder: Int? {
        guard kind == .task, dueDate != nil else { return nil }
        return reminderMinutes ?? TaskAlertPlan.intent(originalTranscript ?? originalTaskInput ?? text)
    }
}

struct TaskAlertPlan: Equatable, Sendable {
    let id: UUID
    let fire: Date
    let title: String
    let detail: String

    static func intent(_ text: String) -> Int? {
        guard text.contains("提醒") || text.localizedCaseInsensitiveContains("remind me") else { return nil }
        if ["不用提醒", "无需提醒", "不要提醒", "取消提醒", "不提醒"].contains(where: text.contains) { return -1 }
        if let range = text.range(of: #"提前\s*(?:半个?小时|[0-9一二三四五六七八九十两]{1,4}\s*(?:分钟|个?小时))\s*提醒"#, options: .regularExpression) {
            let phrase = text[range]
            if phrase.contains("半") { return 30 }
            if let number = CaptureClassifier.number(String(phrase.filter { $0.isNumber || "一二三四五六七八九十两".contains($0) })),
               (1...1440).contains(number) {
                return min(1440, number * (phrase.contains("小时") ? 60 : 1))
            }
        }
        return text.contains("提醒我") || text.localizedCaseInsensitiveContains("remind me") ? 0 : nil
    }

    static func hour(_ precision: CaptureDeadlinePrecision) -> Int {
        if case .period(let part) = precision {
            if part.contains("中午") { return 12 }
            if part.contains("下午") { return 15 }
            if part.contains("晚") { return 19 }
        }
        return 9
    }

    static func make(_ task: Capture, timedByDefault: Bool, now: Date, calendar: Calendar = .current) -> Self? {
        guard task.kind == .task, !task.completed, task.archivedTaskStatus == nil, task.dueDate != nil,
              let due = task.workspaceDeadline else { return nil }
        let minutes = task.effectiveReminder ?? (timedByDefault && due.precision == .time ? 0 : -1)
        guard (0...1440).contains(minutes) else { return nil }
        let time = due.precision == .time ? due.date :
            calendar.date(bySettingHour: hour(due.precision), minute: 0, second: 0, of: due.date) ?? due.date
        let fire = time.addingTimeInterval(-Double(minutes * 60))
        guard fire > now else { return nil }
        return Self(id: task.id, fire: fire, title: String(task.taskDisplayTitle.prefix(150)),
                    detail: minutes == 0 ? "任务提醒" : "提前 \(minutes) 分钟提醒")
    }

    static func upcoming(_ records: [Capture], timedByDefault: Bool, now: Date, phone: [UUID: Date]) -> [Self] {
        var result = [Self]()
        for task in records {
            if Task.isCancelled { return [] }
            guard let alert = make(task, timedByDefault: timedByDefault, now: now),
                  phone[alert.id] != alert.fire else { continue }
            result.append(alert)
        }
        return result.sorted { $0.fire == $1.fire ? $0.id.uuidString < $1.id.uuidString : $0.fire < $1.fire }
    }
}

import SwiftUI

extension TaskRecurrence {
    private static let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]
    static let workweek: Set<Int> = Set(1...5)

    static func shortWeekday(_ weekday: Int) -> String {
        guard weekdayNames.indices.contains(weekday - 1) else { return "" }
        return weekdayNames[weekday - 1]
    }

    func displayLabel(anchor: Date, calendar: Calendar = .current) -> String {
        if basis == .completionDate { return label + " · 按完成日" }
        switch frequency {
        case .daily:
            return label
        case .weekly:
            guard weekdays.isEmpty else { return label }
            return label + "（周" + Self.shortWeekday(Self.weekday(of: anchor, calendar: calendar)) + "）"
        case .monthly:
            return label + "（\(calendar.component(.day, from: anchor))日）"
        case .yearly:
            return label + "（\(calendar.component(.month, from: anchor))月\(calendar.component(.day, from: anchor))日）"
        }
    }
}

private extension TaskRecurrence.Basis {
    var title: String {
        switch self {
        case .dueDate: "按到期日期"
        case .completionDate: "按完成日期"
        }
    }
}

private extension TaskRecurrence.Frequency {
    var unit: String {
        switch self {
        case .daily: "天"
        case .weekly: "周"
        case .monthly: "月"
        case .yearly: "年"
        }
    }
}

struct TaskRecurrenceOptions: View {
    let selected: TaskRecurrence?
    let startDay: Date
    let anchor: Date
    let choose: (TaskRecurrence?) -> Void
    let onCustom: () -> Void
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RecurrencePageHeading(title: "重复", backLabel: "返回设置日期", action: onBack)
            VStack(spacing: 2) {
                row("不重复", id: "taskRecurrenceNone", chosen: selected == nil) { choose(nil) }
                preset(.daily, id: "taskRecurrenceDaily")
                preset(.weekly, id: "taskRecurrenceWeekly")
                preset(.monthly, id: "taskRecurrenceMonthly")
                preset(.yearly, id: "taskRecurrenceYearly")
                preset(.weekly, weekdays: TaskRecurrence.workweek, id: "taskRecurrenceWeekdays")
                Rectangle().fill(SuishouTheme.line).frame(height: 1).padding(.vertical, 3)
                row("自定义", id: "taskRecurrenceCustom", chosen: isCustom, disclosure: true, action: onCustom)
            }
            .padding(4)
            .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var isCustom: Bool {
        guard let selected else { return false }
        return selected.basis == .completionDate || selected.skipsHolidays || selected.interval != 1 ||
            (selected.frequency == .weekly && !selected.weekdays.isEmpty && selected.weekdays != TaskRecurrence.workweek)
    }

    private func preset(_ frequency: TaskRecurrence.Frequency, weekdays: Set<Int> = [], id: String) -> some View {
        let rule = TaskRecurrence(frequency: frequency, weekdays: weekdays)
        let chosen = selected?.skipsHolidays == false && selected?.hasSameCadence(as: rule) == true
        let labelDay = chosen ? anchor : startDay
        return row(rule.displayLabel(anchor: labelDay), id: id, chosen: chosen) { choose(rule) }
    }

    private func row(_ label: String, id: String, chosen: Bool, disclosure: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(label).font(.system(size: 13, weight: chosen ? .semibold : .medium))
                Spacer(minLength: 4)
                if chosen {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SuishouTheme.accent)
                }
                if disclosure {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(SuishouTheme.muted)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 31)
            .background(chosen ? SuishouTheme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

struct TaskRecurrenceForm: View {
    let onApply: (TaskRecurrence) -> Void
    let onBack: () -> Void

    private enum Selector { case basis, frequency }

    @State private var intervalText: String
    @State private var basis: TaskRecurrence.Basis
    @State private var frequency: TaskRecurrence.Frequency
    @State private var weekdays: Set<Int>
    @State private var skipsHolidays: Bool
    @State private var expandedSelector: Selector?

    init(startDay: Date, selected: TaskRecurrence?, onApply: @escaping (TaskRecurrence) -> Void,
         onBack: @escaping () -> Void) {
        self.onApply = onApply
        self.onBack = onBack
        _intervalText = State(initialValue: String(selected?.interval ?? 1))
        _basis = State(initialValue: selected?.basis ?? .dueDate)
        _frequency = State(initialValue: selected?.frequency ?? .weekly)
        _skipsHolidays = State(initialValue: selected?.skipsHolidays ?? false)
        let selectedDays = selected?.weekdays ?? []
        let anchorDay = TaskRecurrence.weekday(of: startDay)
        let validDays = selectedDays.intersection(1...7)
        _weekdays = State(initialValue: validDays.isEmpty ? [anchorDay] : validDays)
    }

    private var interval: Int? {
        guard let number = Int(intervalText.trimmingCharacters(in: .whitespaces)),
              TaskRecurrence.allowedIntervals.contains(number) else { return nil }
        return number
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onBack) {
                HStack(spacing: 8) {
                    Image(systemName: "repeat").font(.system(size: 13, weight: .medium))
                    Text("自定义重复").fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .frame(height: 33)
                .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回重复选项")
            .accessibilityIdentifier("taskRecurrenceBack")

            VStack(alignment: .leading, spacing: 11) {
                selector(.basis, value: basis.title, label: "重复依据", id: "taskRecurrenceBasis")
                if expandedSelector == .basis {
                    options(TaskRecurrence.Basis.allCases, selected: basis, title: \.title) { basis = $0 }
                }
                HStack(spacing: 8) {
                    intervalControl
                    selector(.frequency, value: frequency.unit, label: "重复单位", id: "taskRecurrenceFrequency")
                }
                if expandedSelector == .frequency {
                    options(TaskRecurrence.Frequency.allCases, selected: frequency, title: \.unit) { frequency = $0 }
                }
                if frequency == .weekly && basis == .dueDate {
                    weekdayControls
                } else if basis == .completionDate {
                    Text("每次从实际完成的那一天起算。")
                        .font(.caption)
                        .foregroundStyle(SuishouTheme.muted)
                }
                holidayControl
                if interval == nil {
                    Text("请输入 1–365 之间的整数。")
                        .font(.caption)
                        .foregroundStyle(SuishouTheme.overdue)
                }
                footer
            }
            .padding(10)
            .background(SuishouTheme.paper, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(SuishouTheme.line).allowsHitTesting(false) }
        }
        .font(.system(size: 13))
    }

    private func selector(_ field: Selector, value: String, label: String, id: String) -> some View {
        Button {
            expandedSelector = expandedSelector == field ? nil : field
        } label: {
            HStack(spacing: 6) {
                Text(value).fontWeight(.medium)
                Spacer(minLength: 3)
                Image(systemName: expandedSelector == field ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(SuishouTheme.muted)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
            .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(SuishouTheme.line).allowsHitTesting(false) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }

    private func options<Option: Hashable>(_ values: [Option], selected: Option,
                                           title: KeyPath<Option, String>, choose: @escaping (Option) -> Void) -> some View {
        VStack(spacing: 2) {
            ForEach(values, id: \.self) { option in
                Button {
                    choose(option)
                    expandedSelector = nil
                } label: {
                    HStack {
                        Text(option[keyPath: title])
                        Spacer()
                        if option == selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(SuishouTheme.accent)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(option == selected ? SuishouTheme.selection : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option == selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
    }

    private var intervalControl: some View {
        HStack(spacing: 3) {
            Text("每").fontWeight(.semibold)
            TextField("重复间隔", text: $intervalText)
                .textFieldStyle(.plain)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier("taskRecurrenceInterval")
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, minHeight: 32)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Text("取消")
                    .frame(maxWidth: .infinity, minHeight: 31)
                    .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(SuishouTheme.line).allowsHitTesting(false) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("taskRecurrenceCustomCancel")
            Button(action: apply) {
                Text("确定").fontWeight(.semibold)
                    .foregroundStyle(interval == nil ? SuishouTheme.muted : Color.white)
                    .frame(maxWidth: .infinity, minHeight: 31)
                    .background(interval == nil ? SuishouTheme.field : SuishouTheme.accent,
                                in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(interval == nil)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("taskRecurrenceCustomApply")
        }
    }

    private var holidayControl: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("跳过法定节假日", isOn: $skipsHolidays)
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("taskRecurrenceSkipHolidays")
            if skipsHolidays {
                let years = MainlandChinaHolidays.coveredYears.map(String.init).joined(separator: "、")
                Text("按中国大陆已公布的 \(years) 年放假安排")
                    .font(.caption)
                    .foregroundStyle(SuishouTheme.muted)
            }
        }
        .padding(.leading, 2)
        .padding(.vertical, 3)
    }

    private var weekdayControls: some View {
        HStack(spacing: 3) {
            ForEach(1...7, id: \.self) { weekday in
                let selected = weekdays.contains(weekday)
                let name = TaskRecurrence.shortWeekday(weekday)
                Button {
                    if selected {
                        if weekdays.count > 1 { weekdays.remove(weekday) }
                    } else {
                        weekdays.insert(weekday)
                    }
                } label: {
                    Text(name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? Color.white : SuishouTheme.ink)
                        .frame(width: 26, height: 26)
                        .background(selected ? SuishouTheme.accent : .clear, in: Circle())
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("周" + name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("taskRecurrenceWeekday-\(weekday)")
            }
        }
    }

    private func apply() {
        guard let interval else { return }
        let days = frequency == .weekly && basis == .dueDate ? weekdays : []
        onApply(.init(frequency: frequency, interval: interval, weekdays: days, basis: basis, skipsHolidays: skipsHolidays))
    }
}

struct TaskRecurrenceEndForm: View {
    let startDay: Date
    let onApply: (Date?) -> Void
    let onBack: () -> Void

    @State private var hasEndDate: Bool
    @State private var endDate: Date

    init(startDay: Date, endDate: Date?, onApply: @escaping (Date?) -> Void, onBack: @escaping () -> Void) {
        self.startDay = startDay
        self.onApply = onApply
        self.onBack = onBack
        _hasEndDate = State(initialValue: endDate != nil)
        _endDate = State(initialValue: max(startDay, endDate ?? startDay))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RecurrencePageHeading(title: "重复结束条件", backLabel: "返回设置日期", action: onBack)
            VStack(alignment: .leading, spacing: 8) {
                Toggle("指定结束日期", isOn: $hasEndDate)
                    .accessibilityIdentifier("taskRecurrenceSetEndDate")
                if hasEndDate {
                    DatePicker("结束于", selection: $endDate, in: startDay..., displayedComponents: .date)
                        .datePickerStyle(.stepperField)
                        .accessibilityIdentifier("taskRecurrenceEndDate")
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 8))
            Button("应用结束条件") {
                onApply(hasEndDate ? Calendar.current.startOfDay(for: endDate) : nil)
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("taskRecurrenceEndApply")
        }
        .font(.system(size: 12))
    }
}

private struct RecurrencePageHeading: View {
    let title: String
    let backLabel: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Button(action: action) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 25, height: 25)
                    .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(backLabel)
            .accessibilityIdentifier("taskRecurrenceBack")

            Text(title).font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }
}

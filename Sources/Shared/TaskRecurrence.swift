import Foundation

struct TaskRecurrence: Codable, Hashable, Sendable {
    enum Frequency: String, Codable, CaseIterable, Hashable, Sendable {
        case daily, weekly, monthly, yearly

        var calendarUnit: Calendar.Component {
            switch self {
            case .daily: .day
            case .weekly: .weekOfYear
            case .monthly: .month
            case .yearly: .year
            }
        }
    }

    enum Basis: String, Codable, CaseIterable, Hashable, Sendable {
        case dueDate, completionDate
    }

    static let allowedIntervals = 1...365

    var frequency: Frequency
    var interval: Int
    // Monday is 1 and Sunday is 7. An empty selection follows the anchor's weekday.
    var weekdays: Set<Int>
    var endDate: Date?
    private var calculationBasis: Basis?
    private var holidayExclusion: Bool?
    var basis: Basis { calculationBasis ?? .dueDate }
    var skipsHolidays: Bool { holidayExclusion ?? false }

    init(frequency: Frequency, interval: Int = 1, weekdays: Set<Int> = [], endDate: Date? = nil,
         basis: Basis = .dueDate, skipsHolidays: Bool = false) {
        self.frequency = frequency
        self.interval = interval
        self.weekdays = weekdays
        self.endDate = endDate
        calculationBasis = basis == .dueDate ? nil : basis
        holidayExclusion = skipsHolidays ? true : nil
    }

    static func weekday(of date: Date, calendar: Calendar = .current) -> Int {
        (calendar.component(.weekday, from: date) + 5) % 7 + 1
    }

    var label: String {
        if frequency == .weekly, interval == 1, weekdays == Set(1...5) { return "周一至周五" }
        let label: String
        switch frequency {
        case .daily: label = interval == 1 ? "每天" : "每 \(interval) 天"
        case .weekly: label = interval == 1 ? "每周" : "每 \(interval) 周"
        case .monthly: label = interval == 1 ? "每月" : "每 \(interval) 个月"
        case .yearly: label = interval == 1 ? "每年" : "每 \(interval) 年"
        }
        if frequency != .weekly || weekdays.isEmpty { return label }
        let names = ["一", "二", "三", "四", "五", "六", "日"]
        let selection = weekdays.filter { (1...7).contains($0) }.sorted().map { names[$0 - 1] }
        return selection.isEmpty ? label : label + " · 周" + selection.joined(separator: "、")
    }

    func previewDates(after selectedDay: Date, in days: ClosedRange<Date>, anchor: Date,
                      calendar: Calendar = .current) -> Set<Date> {
        if basis == .completionDate {
            guard let next = nextDate(scheduled: selectedDay, completed: selectedDay, anchor: anchor, calendar: calendar),
                  days.contains(next) else { return [] }
            return [next]
        }
        guard let previousDay = calendar.date(byAdding: .day, value: -1, to: days.lowerBound) else { return [] }
        var cursor = max(selectedDay, previousDay)
        var matches: Set<Date> = []
        while let next = nextDate(scheduled: cursor, completed: cursor, anchor: anchor, calendar: calendar),
              next <= days.upperBound {
            matches.insert(next)
            cursor = next
        }
        return matches
    }

    func nextDate(scheduled: Date, completed: Date, anchor: Date, calendar: Calendar = .current) -> Date? {
        guard Self.allowedIntervals.contains(interval),
              [scheduled, completed, anchor, endDate].compactMap({ $0 }).allSatisfy({ $0.timeIntervalSinceReferenceDate.isFinite })
        else { return nil }
        let firstDay = calendar.startOfDay(for: anchor)
        let cutoff = calendar.startOfDay(for: basis == .completionDate ? completed : max(scheduled, completed))
        if let endDate, calendar.startOfDay(for: endDate) <= cutoff { return nil }
        var cursor = cutoff
        var completionOffset = interval
        while true {
            let next: Date?
            if basis == .completionDate {
                next = calendar.date(byAdding: frequency.calendarUnit, value: completionOffset, to: cutoff)
                    .map(calendar.startOfDay(for:))
            } else {
                switch frequency {
                case .daily: next = nextDaily(anchor: firstDay, after: cursor, calendar: calendar)
                case .weekly: next = nextWeekly(anchor: firstDay, after: cursor, calendar: calendar)
                case .monthly, .yearly: next = nextMonthOrYear(anchor: firstDay, after: cursor, calendar: calendar)
                }
            }
            guard let next, next > cursor else { return nil }
            if let endDate, next > calendar.startOfDay(for: endDate) { return nil }
            if !skipsHolidays || !MainlandChinaHolidays.contains(next, timeZone: calendar.timeZone) { return next }
            cursor = next
            completionOffset += interval
        }
    }

    private func nextDaily(anchor: Date, after cutoff: Date, calendar: Calendar) -> Date? {
        if cutoff < anchor { return anchor }
        guard let elapsed = calendar.dateComponents([.day], from: anchor, to: cutoff).day else { return nil }
        let offset = elapsed - elapsed % interval + interval
        return calendar.date(byAdding: .day, value: offset, to: anchor).map(calendar.startOfDay(for:))
    }

    private func nextWeekly(anchor: Date, after cutoff: Date, calendar: Calendar) -> Date? {
        var calendar = calendar
        calendar.firstWeekday = 2
        let reference = max(anchor, cutoff)
        guard let anchorWeek = calendar.dateInterval(of: .weekOfYear, for: anchor)?.start,
              let referenceWeek = calendar.dateInterval(of: .weekOfYear, for: reference)?.start,
              let elapsed = calendar.dateComponents([.weekOfYear], from: anchorWeek, to: referenceWeek).weekOfYear
        else { return nil }
        let activeWeek = elapsed - elapsed % interval
        let validWeekdays = weekdays.filter { (1...7).contains($0) }.sorted()
        let schedule = validWeekdays.isEmpty ? [Self.weekday(of: anchor, calendar: calendar)] : validWeekdays

        for weekOffset in [activeWeek, activeWeek + interval] {
            guard let week = calendar.date(byAdding: .weekOfYear, value: weekOffset, to: anchorWeek) else { return nil }
            for weekday in schedule {
                guard let date = calendar.date(byAdding: .day, value: weekday - 1, to: week) else { continue }
                let candidate = calendar.startOfDay(for: date)
                if candidate >= anchor && candidate > cutoff { return candidate }
            }
        }
        return nil
    }

    private func nextMonthOrYear(anchor: Date, after cutoff: Date, calendar: Calendar) -> Date? {
        let unit: Calendar.Component = frequency == .monthly ? .month : .year
        let reference = max(anchor, cutoff)
        guard let anchorPeriod = calendar.dateInterval(of: unit, for: anchor)?.start,
              let referencePeriod = calendar.dateInterval(of: unit, for: reference)?.start,
              let elapsed = calendar.dateComponents([unit], from: anchorPeriod, to: referencePeriod).value(for: unit),
              let anchorMonth = calendar.dateInterval(of: .month, for: anchor)?.start else { return nil }
        let activePeriod = elapsed - elapsed % interval
        let anchorDay = calendar.component(.day, from: anchor)

        for offset in [activePeriod, activePeriod + interval] {
            guard let month = calendar.date(byAdding: unit, value: offset, to: anchorMonth),
                  let monthDays = calendar.range(of: .day, in: .month, for: month),
                  let day = calendar.date(byAdding: .day, value: min(anchorDay, monthDays.upperBound - 1) - monthDays.lowerBound, to: month)
            else { return nil }
            let candidate = calendar.startOfDay(for: day)
            if candidate >= anchor && candidate > cutoff { return candidate }
        }
        return nil
    }
}

extension TaskRecurrence {
    func hasSameCadence(as other: Self) -> Bool {
        basis == other.basis && frequency == other.frequency && interval == other.interval && weekdays == other.weekdays
    }
}

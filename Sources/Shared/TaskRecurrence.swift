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

    private(set) var lunar: LunarAnniversary?

    init(lunar: LunarAnniversary, endDate: Date? = nil) {
        self.init(frequency: .yearly, endDate: endDate)
        self.lunar = lunar
    }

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
        if let lunar { return "农历每年（" + lunar.name + "）" }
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
        if let lunar {
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: cutoff),
                  let next = lunar.next(onOrAfter: max(firstDay, tomorrow), calendar: calendar), next > cutoff,
                  endDate.map({ next <= calendar.startOfDay(for: $0) }) ?? true else { return nil }
            return next
        }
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
        lunar == other.lunar && basis == other.basis && frequency == other.frequency && interval == other.interval && weekdays == other.weekdays
    }
}

/// A birthday has one occurrence per Chinese year. Keep the requested month
/// and day even in a year with no matching leap month or no thirtieth day.
struct LunarAnniversary: Codable, Hashable, Sendable {
    var month: Int
    var day: Int
    var isLeapMonth = false

    static let months = ["正月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "冬月", "腊月"]
    static let days = ["初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
                       "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
                       "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"]
    private var valid: Bool { (1...12).contains(month) && (1...30).contains(day) }
    var monthName: String { valid ? (isLeapMonth ? "闰" : "") + Self.months[month - 1] : "" }
    var dayName: String { valid ? Self.days[day - 1] : "" }
    var name: String { monthName + dayName }
    var caption: String { day == 1 ? monthName : dayName }
    var fallbackHint: String {
        [isLeapMonth ? "无对应闰月时按同名月份" : nil, day == 30 ? "小月按廿九" : nil]
            .compactMap { $0 }.joined(separator: "，")
    }

    private static let chinese: Calendar = {
        var result = Calendar(identifier: .chinese)
        result.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return result
    }()

    // Map the user's civil day to the Chinese calendar without shifting
    // the birthday to the previous/next day when outside China.
    private static func civil(_ calendar: Calendar) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = calendar.timeZone
        return result
    }
    private static let beijing = civil(chinese)

    static func from(_ date: Date, calendar: Calendar = .current) -> Self {
        let components = civil(calendar).dateComponents([.year, .month, .day], from: date)
        let value = chinese.dateComponents([.month, .day, .isLeapMonth], from: beijing.date(from: components) ?? date)
        return Self(month: value.month ?? 1, day: value.day ?? 1, isLeapMonth: value.isLeapMonth == true)
    }

    func next(onOrAfter date: Date, calendar: Calendar = .current) -> Date? {
        guard valid else { return nil }
        let local = Self.civil(calendar)
        let lunar = Self.chinese
        guard let start = Self.beijing.date(from: local.dateComponents([.year, .month, .day], from: date)) else { return nil }
        var reference = start
        for _ in 0..<2 {
            var components = lunar.dateComponents([.era, .year], from: reference)
            components.month = month
            components.day = 1
            for leap in isLeapMonth ? [true, false] : [false] {
                components.isLeapMonth = leap
                guard let first = lunar.date(from: components) else { continue }
                // Foundation may normalize an absent leap month to the following month.
                let resolved = lunar.dateComponents([.month, .isLeapMonth], from: first)
                guard resolved.month == month, resolved.isLeapMonth == leap,
                      let length = lunar.range(of: .day, in: .month, for: first)?.count,
                      let candidate = lunar.date(byAdding: .day, value: min(length, day) - 1, to: first) else { continue }
                if candidate >= start {
                    return local.date(from: Self.beijing.dateComponents([.year, .month, .day], from: candidate))
                }
                break
            }
            guard let following = lunar.dateInterval(of: .year, for: reference)?.end else { return nil }
            reference = following
        }
        return nil
    }
}

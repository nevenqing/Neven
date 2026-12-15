import Foundation

enum MainlandChinaHolidays {
    // 国办发明电〔2025〕7 号、〔2026〕10 号公布的放假日期，含调休形成的假期。
    private static let days: [Int: [Int: ClosedRange<Int>]] = [
        2026: [1: 1...3, 2: 15...23, 4: 4...6, 5: 1...5, 6: 19...21, 9: 25...27, 10: 1...7],
        2027: [1: 1...3, 2: 5...13, 4: 3...5, 5: 1...5, 6: 9...9, 9: 15...15, 10: 1...7]
    ]

    static let coveredYears = days.keys.sorted()

    static func contains(_ date: Date, timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else { return false }
        return days[year]?[month]?.contains(day) == true
    }
}

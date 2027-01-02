import Foundation
import CoreLocation
import WeatherKit

/// The signed Mac helper and iPhone use the same request. No page ID, place
/// name, diary sentence, user identifier or precise GPS fix crosses this boundary.
struct DiaryWeather: Codable, Sendable {
    struct Query: Codable, Hashable, Sendable {
        let start: Date
        let end: Date
        let latitude: Int
        let longitude: Int
        var valid: Bool {
            (-9000...9000).contains(latitude) && (-18000...18000).contains(longitude)
            && (82800...90000).contains(end.timeIntervalSince(start))
            && start.timeIntervalSince1970 >= 1627689600 && start <= Date.now
        }
    }

    struct Hour: Codable, Sendable {
        let date: Date
        let degrees: Int
        let condition: WeatherCondition
        let cloud: Double
        let daylight: Bool
    }

    struct Day: Codable, Sendable {
        let date: Date
        let dawn: Date?
        let dusk: Date?
        let low: Int
        let high: Int
        let condition: WeatherCondition
    }

    let days: [Day]
    let hours: [Hour]
    let credit: WeatherAttribution?

    func hour(at time: Date) -> Hour? {
        guard let value = hours.last(where: { $0.date <= time }),
              time.timeIntervalSince(value.date) < 3600 else { return nil }
        return value
    }

    func day(at time: Date) -> Day? {
        guard let value = days.last(where: { $0.date <= time }),
              time.timeIntervalSince(value.date) < 90000 else { return nil }
        return value
    }

    #if CLOUD_RELAY || os(iOS)
    static func request(_ query: Query) async throws -> Self {
        guard query.valid else { throw URLError(.badURL) }
        let service = WeatherService.shared
        let location = CLLocation(latitude: Double(query.latitude) / 100, longitude: Double(query.longitude) / 100)
        // A visit can be on the other side of midnight in the destination's
        // time zone. Include the local day already underway at the first hour.
        let since = max(Date(timeIntervalSince1970: 1627776000), query.start.addingTimeInterval(-86400))
        async let credit = service.attribution
        let (daily, hourly) = try await service.weather(for: location, including:
            .daily(startDate: since, endDate: query.end),
            .hourly(startDate: query.start, endDate: query.end))
        func celsius(_ number: Measurement<UnitTemperature>) -> Int {
            Int(number.converted(to: .celsius).value.rounded())
        }
        let days = daily.map {
            Day(date: $0.date, dawn: $0.sun.sunrise, dusk: $0.sun.sunset,
                low: celsius($0.lowTemperature), high: celsius($0.highTemperature), condition: $0.condition)
        }
        let hours = hourly.map {
            Hour(date: $0.date, degrees: celsius($0.temperature), condition: $0.condition,
                 cloud: min(1, max(0, $0.cloudCover)), daylight: $0.isDaylight)
        }
        return try await Self(days: days, hours: hours, credit: credit)
    }
    #endif
}

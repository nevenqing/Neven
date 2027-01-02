import SwiftUI
import WeatherKit

extension DiaryWeather {
    typealias Stop = DiaryJourney.Stop
    typealias Cell = CaptureBrowseCatalog.DiaryVisit.Cell

    struct Route: Equatable {
        let day: String
        let stops: [Stop]
        let interval: DateInterval?

        init(_ day: String, _ stops: [Stop]) {
            self.day = day
            self.stops = stops
            interval = DiaryBrowser.date(day).flatMap { DiaryBrowser.calendar.dateInterval(of: .day, for: $0) }
        }

        func instant(_ minute: Int) -> Date? {
            guard let interval, (0..<1440).contains(minute) else { return nil }
            if interval.duration == 86400 { return interval.start.addingTimeInterval(Double(minute * 60)) }
            let date = DiaryBrowser.calendar.date(bySettingHour: minute / 60, minute: minute % 60,
                                                   second: 0, of: interval.start, matchingPolicy: .strict)
            guard let date, date < interval.end else { return nil }
            return date
        }

        func query(_ stop: Stop?) -> Query? {
            guard let interval, let stop, let cell = stop.line.visit?.cell, stop.coordinate != nil,
                  stop.start < 1440, stop.end > 0 else { return nil }
            let key = Query(start: interval.start, end: interval.end,
                            latitude: cell.latitudeHundredths, longitude: cell.longitudeHundredths)
            return key.valid ? key : nil
        }

        // Only foreground days initiate work. A daily summary names the longest
        // stop; an exact cursor never borrows it outside that visit.
        var primary: Stop? {
            func duration(_ s: Stop) -> Int { min(s.end, 1440) - max(s.start, 0) }
            return stops.filter { query($0) != nil }.max { duration($0) < duration($1) }
        }

        func visit(_ minute: Int) -> Stop? { stops.uniqueVisit(at: minute) }
    }

    struct Sky: Equatable {
        let condition: WeatherCondition
        let degrees: Int
        let lightMinute: Double
        let cloud: Double
        let daylight: Bool

        var rain: Bool { condition.wet }
        var snow: Bool { condition.snowy }
        var haze: Bool { [.foggy, .haze, .smoky, .blowingDust].contains(condition) }
        var caption: String { "\(condition.chinese)  \(degrees)°" }
    }

    /// Warp the old illustrator's clock to local dawn, solar noon and dusk.
    /// Dates in the weather response are absolute, even on a trip abroad.
    func sky(at date: Date) -> Sky? {
        guard let hour = hour(at: date) else { return nil }
        var light = hour.daylight ? 720.0 : 0.0
        if let day = day(at: date), var rise = day.dawn, var set = day.dusk, set != rise {
            // In the diary's clock a western stop can have sunset before
            // sunrise. The daylight interval then straddles page midnight.
            if set < rise {
                if date.timeIntervalSince(set) < rise.timeIntervalSince(date) {
                    rise = days.last(where: { $0.date < day.date })?.dawn ?? rise.addingTimeInterval(-86400)
                } else {
                    set = set.addingTimeInterval(86400)
                }
            }
            let r = date.timeIntervalSince(rise) / 60, s = date.timeIntervalSince(set) / 60
            if r < 0 { light = max(0, 355 + r) }
            else if s > 0 { light = min(1440, 1080 + s) }
            else { light = 355 + 725 * r / (r - s) }
        }
        return Sky(condition: hour.condition, degrees: hour.degrees, lightMinute: light,
                   cloud: hour.cloud, daylight: hour.daylight)
    }

    func summary(stop: Stop, route: Route) -> String? {
        let first = max(stop.start, 0), last = min(stop.end, 1440)
        guard let time = route.instant((first + last) / 2), let day = day(at: time) else { return nil }
        var forecast = day.condition.chinese
        // Do not infer the exact onset of rain from an hourly reading.
        if let start = route.interval?.start {
            for (before, after) in zip(hours, hours.dropFirst()) {
                let m = Int(after.date.timeIntervalSince(start) / 60)
                guard m - 60 >= first, m < last, after.date <= .now,
                      after.date.timeIntervalSince(before.date) == 3600,
                      !before.condition.wet && !before.condition.snowy,
                      after.condition.wet || after.condition.snowy else { continue }
                forecast = "\(m / 60) 时转" + (after.condition.snowy ? "雪" : "雨")
                break
            }
        }
        return "\(forecast)  \(day.low)°–\(day.high)°"
    }
}

private extension WeatherCondition {
    var wet: Bool {
        switch self {
        case .rain, .heavyRain, .sunShowers, .drizzle, .freezingDrizzle, .freezingRain: true
        default: false
        }
    }
    var snowy: Bool {
        switch self {
        case .snow, .flurries, .heavySnow, .sunFlurries, .blizzard, .blowingSnow: true
        default: false
        }
    }

    var chinese: String {
        switch self {
        case .clear: "晴"
        case .mostlyClear: "晴间多云"
        case .cloudy: "阴"
        case .mostlyCloudy, .partlyCloudy: "多云"
        case .blizzard: "暴雪"
        case .blowingDust: "扬沙"
        case .blowingSnow: "风吹雪"
        case .breezy: "微风"
        case .drizzle: "毛毛雨"
        case .flurries, .sunFlurries: "阵雪"
        case .foggy: "雾"
        case .freezingDrizzle, .freezingRain: "冻雨"
        case .frigid: "严寒"
        case .hail: "冰雹"
        case .haze: "霾"
        case .heavyRain: "大雨"
        case .heavySnow: "大雪"
        case .hot: "炎热"
        case .hurricane: "飓风"
        case .isolatedThunderstorms, .scatteredThunderstorms: "局部雷雨"
        case .rain: "雨"
        case .sleet, .wintryMix: "雨夹雪"
        case .smoky: "烟雾"
        case .snow: "雪"
        case .strongStorms: "强风暴"
        case .sunShowers: "太阳雨"
        case .thunderstorms: "雷暴"
        case .tropicalStorm: "热带风暴"
        case .windy: "大风"
        @unknown default: description
        }
    }
}

/// A short, bounded, memory-only performance cache. Different windows and
/// the replay share an in-flight query. No persistent weather archive.
actor DiaryWeatherCache {
    static let shared = DiaryWeatherCache()
    typealias Query = DiaryWeather.Query
    private var requests: [Query: Task<DiaryWeather?, Never>] = [:]
    private var recent: [Query: (expires: ContinuousClock.Instant, data: DiaryWeather?)] = [:]

    func read(_ key: Query) async -> DiaryWeather? {
        guard key.valid, !Task.isCancelled else { return nil }
        if let hit = recent[key], hit.expires > .now { return hit.data }
        if let running = requests[key] { return await running.value }
        guard requests.count < 4 else { return nil }
        let task = Task.detached(priority: .utility) { await Self.fetch(key) }
        requests[key] = task
        let data = await task.value
        requests[key] = nil
        if recent.count >= 16, let oldest = recent.min(by: { $0.value.expires < $1.value.expires }) {
            recent[oldest.key] = nil
        }
        let expires = ContinuousClock.now.advanced(by: .seconds(data == nil ? 45 : 900))
        recent[key] = (expires, data)
        Task { [weak self] in
            try? await Task.sleep(until: expires, clock: .continuous)
            await self?.expire(key)
        }
        return data
    }

    private func expire(_ key: Query) {
        if let hit = recent[key], hit.expires <= .now { recent[key] = nil }
    }

    private static func fetch(_ key: Query) async -> DiaryWeather? {
        #if PHONE_INBOX_SNAPSHOTS || DIARY_WEATHER_FIXTURE
        return DiaryWeatherSample.data(key)
        #elseif BRACKET_PUBLIC_CN || NEVEN_STANDALONE
        return nil
        #elseif os(iOS)
        return try? await DiaryWeather.request(key)
        #elseif os(macOS)
        // The outer Mac application retains its original signing identity.
        // Always use the fixed embedded helper, with private, one-shot pipes.
        let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/CloudRelay.app/Contents/MacOS/CloudRelay")
        guard FileManager.default.isExecutableFile(atPath: binary.path),
              let input = try? JSONEncoder().encode(key) else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process(), writer = Pipe(), reader = Pipe()
                process.executableURL = binary
                process.arguments = ["--diary-weather"]
                process.standardInput = writer
                process.standardOutput = reader
                process.standardError = FileHandle.nullDevice
                var data: DiaryWeather?
                defer { continuation.resume(returning: data) }
                do {
                    try process.run()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15) {
                        if process.isRunning { process.terminate() }
                    }
                    try writer.fileHandleForWriting.write(contentsOf: input)
                    try writer.fileHandleForWriting.close()
                    guard let bytes = try reader.fileHandleForReading.readToEnd() else { return }
                    data = try JSONDecoder().decode(DiaryWeather.self, from: bytes)
                } catch {
                    if process.isRunning { process.terminate() }
                }
            }
        }
        #endif
    }
}

/// Keep the source attached to the reading. The official mark is supplied
/// by the service. The link remains available while the image is loading.
struct DiaryWeatherCredit: View {
    let credit: WeatherAttribution?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if let credit {
            Link(destination: credit.legalPageURL) {
                // Apple names these assets for the background they sit on.
                AsyncImage(url: scheme == .dark ? credit.combinedMarkDarkURL : credit.combinedMarkLightURL) { phase in
                    if let mark = phase.image {
                        mark.resizable().scaledToFit()
                    } else {
                        Text(credit.serviceName).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .frame(width: 70, height: 16)
                .frame(minHeight: NevenActionIcon.target).contentShape(Rectangle())
            }
            .foregroundStyle(.primary).accessibilityLabel("Apple 天气数据来源")
        }
        #if PHONE_INBOX_SNAPSHOTS || DIARY_WEATHER_FIXTURE
        if credit == nil { Text("示例天气").font(.caption2) }
        #endif
    }
}

struct DiaryWeatherLine: View {
    let route: DiaryWeather.Route
    let cursor: Int?
    @State private var loaded: [DiaryWeather.Query: DiaryWeather] = [:]
    @State private var visible = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let stop = cursor == nil ? route.primary : cursor.flatMap(route.visit)
        let key = route.query(stop)
        let value = key.flatMap { loaded[$0] }
        let caption = caption(value, stop: stop)
        // Reserve a single line before loading. Asynchronous responses must
        // not move the reading position or change the selected day.
        if route.primary != nil {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                if let value, let caption, let stop {
                    HStack(spacing: 6) {
                        if cursor == nil { Text(stop.place).lineLimit(1).foregroundStyle(.secondary) }
                        Text(caption).monospacedDigit().layoutPriority(1).lineLimit(1)
                            .minimumScaleFactor(0.8).accessibilityIdentifier("diaryWeatherSummary")
                    }
                    DiaryWeatherCredit(credit: value.credit)
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, minHeight: NevenActionIcon.target, alignment: .leading)
            .onGeometryChange(for: Bool.self) { proxy in
                guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
            } action: { visible = $0 }
            .task(id: visible && phase == .active ? key : nil) {
                guard visible, phase == .active, let key else { return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let result = await DiaryWeatherCache.shared.read(key)
                if !Task.isCancelled { loaded[key] = result }
            }
            .onDisappear { loaded.removeAll() }
        }
    }

    private func caption(_ data: DiaryWeather?, stop: DiaryWeather.Stop?) -> String? {
        guard let data, let stop else { return nil }
        if let cursor {
            guard let instant = route.instant(cursor), instant <= Date.now else { return nil }
            return data.sky(at: instant)?.caption
        }
        return data.summary(stop: stop, route: route)
    }
}

/// Stable particles and clouds follow the ruler in either direction. Extra
/// frames are only needed for a moving sky, and stop on pause or Reduce Motion.
struct DiarySkyEffects: View {
    let sky: DiaryWeather.Sky
    let minute: Int
    let playing: Bool

    var body: some View {
        let wet = sky.rain || sky.snow
        TimelineView(.animation(minimumInterval: wet ? 1/20 : 1/10, paused: !playing || (!wet && sky.cloud < 0.2))) { tick in
            let seconds = playing ? tick.date.timeIntervalSinceReferenceDate : 0
            Canvas { context, size in
                let width = size.width, height = size.height
                let color: Color = sky.daylight ? .white : .init(red: 0.61, green: 0.73, blue: 0.87)
                let opacity = sky.haze ? 0.42 : sky.cloud * 0.21
                if opacity > 0.04 {
                    for i in 0..<7 {
                        let x = 0.5 + 0.74 * sin(Double(i) * 2.3 + Double(minute) / 160 + seconds * 0.024)
                        let y = 0.12 + Double(i % 4) * 0.075
                        let center = CGPoint(x: width * x, y: height * y)
                        let radius = max(140, width * 0.62)
                        var mist = context
                        mist.translateBy(x: center.x, y: center.y)
                        mist.scaleBy(x: 1, y: sky.haze ? 0.48 : 0.20)
                        mist.fill(Path(CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)),
                                  with: .radialGradient(Gradient(colors: [color.opacity(opacity), .clear]),
                                                        center: .zero, startRadius: 0, endRadius: radius))
                    }
                }
                guard wet else { return }
                for layer in 0...1 {
                    var field = Path()
                    let speed = (sky.snow ? 0.065 : 0.65) * (1 + Double(layer) * 0.55)
                    let progress = seconds * speed + Double(minute) * 0.002
                    for i in 0..<(sky.condition == .heavyRain ? 90 : 52) {
                        let seed = Double(i + layer * 121)
                        let v = (seed * 0.618033 + progress).truncatingRemainder(dividingBy: 1)
                        let drift = sky.snow ? 0.04 * sin(seed + v * 6.28) : -0.16 * v
                        let u = (seed * 0.38471 + drift + 1).truncatingRemainder(dividingBy: 1)
                        let p = CGPoint(x: width * u, y: height * (v * 0.84 - 0.03))
                        if sky.snow {
                            let r = 1.6 + CGFloat(layer) * 1.4
                            field.addEllipse(in: .init(origin: p, size: .init(width: r, height: r)))
                        } else {
                            field.move(to: p)
                            field.addLine(to: CGPoint(x: p.x - 1.4, y: p.y + 9 + CGFloat(layer) * 4))
                        }
                    }
                    let tint = GraphicsContext.Shading.color(.white.opacity((sky.snow ? 0.48 : 0.22) + 0.15 * Double(layer)))
                    if sky.snow { context.fill(field, with: tint) }
                    else { context.stroke(field, with: tint, lineWidth: 0.85) }
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

#if PHONE_INBOX_SNAPSHOTS || DIARY_WEATHER_FIXTURE
private enum DiaryWeatherSample {
    static func data(_ key: DiaryWeather.Query) -> DiaryWeather {
        let wet = key.latitude == 3025
        let day = DiaryWeather.Day(date: key.start, dawn: key.start.addingTimeInterval(27000),
                                   dusk: key.start.addingTimeInterval(62400), low: 3, high: 12,
                                   condition: wet ? .rain : .mostlyClear)
        let hours = (0..<24).map { i in
            DiaryWeather.Hour(date: key.start.addingTimeInterval(Double(i * 3600)), degrees: i < 10 ? 6 : 11,
                              condition: wet ? .rain : .mostlyClear, cloud: wet ? 0.84 : 0.18,
                              daylight: (8...16).contains(i))
        }
        return .init(days: [day], hours: hours, credit: nil)
    }
}
#endif

import Foundation

/// A snapshot made only while the flow window is visible. No database writes, raw
/// chat access, or second event log. Indexes follow 今天 / 近 7 天 / 近 30 天 / 全部.
struct FlowStatistics: Sendable, Equatable {
    struct Recent: Sendable, Equatable {
        let date: Date
        let snippet: String
    }

    struct Series: Sendable, Equatable {
        var amounts = [0, 0, 0, 0]
        var live = [0, 0, 0, 0]
        var latest: [Recent] = []

        mutating func add(date: Date, text: String, startingAt period: Int) {
            for p in period..<amounts.count { amounts[p] += 1; live[p] += 1 }
            if latest.count == 3, let oldest = latest.last, oldest.date >= date { return }
            let line = text.prefix(120).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            latest.append(Recent(date: date, snippet: line.isEmpty ? "未命名" : line))
            latest.sort { $0.date > $1.date }
            if latest.count > 3 { latest.removeLast() }
        }
    }

    var library = FlowLibrary()
    var series: [CaptureOrigin: Series] = [:]
    var totals = [0, 0, 0, 0]
    var unattributed = [0, 0, 0, 0]
    var excluded = [0, 0, 0, 0]

    func count(_ key: CaptureOrigin, _ period: Int) -> Int { series[key]?.amounts[period] ?? 0 }
    func history(_ keys: [CaptureOrigin], period: Int) -> [Recent] {
        keys.flatMap { key -> [Recent] in
            guard let values = series[key] else { return [] }
            return Array(values.latest.prefix(values.live[period]))
        }.sorted { $0.date > $1.date }.prefix(3).map { $0 }
    }

    #if os(macOS)
    static func make(
        records: [Capture], clipboardIDs: Set<UUID>, days: [String: JournalDay],
        deletions: [CaptureDeletion] = [], now: Date = .now, calendar: Calendar = .current
    ) -> Self {
        var result = captures(records, clipboardIDs, deletions, now, calendar)
        let today = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let month = calendar.date(byAdding: .day, value: -29, to: today) ?? week
        func accept(_ origin: CaptureOrigin, _ date: Date, _ label: String) {
            let first = date >= today ? 0 : date >= week ? 1 : date >= month ? 2 : 3
            result.series[origin, default: Series()].add(date: date, text: label, startingAt: first)
            for p in first...3 { result.totals[p] += 1 }
        }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        for (key, day) in days.sorted(by: { $0.key > $1.key }) {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                let dayDate = gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                dayDate <= today, gregorian.component(.day, from: dayDate) == parts[2],
                gregorian.component(.month, from: dayDate) == parts[1]
            else { continue }
            var seen = Set<UUID>()
            var contributed = Set<FlowSource>()
            var recorded = false
            let first = dayDate >= today ? 0 : dayDate >= week ? 1 : dayDate >= month ? 2 : 3
            // Count a saved fact once per distinct contributing source, even with
            // many citations. Pending suggestions and hand-written lines are not imports.
            for item in day.items where seen.insert(item.id).inserted {
                if Task.isCancelled { return result }
                let date =
                    item.minuteOfDay.flatMap { minute in
                        gregorian.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: dayDate)
                    } ?? dayDate
                var origins = [CaptureOrigin]()
                for (source, rows) in Dictionary(grouping: item.evidence, by: \.source) {
                    guard let origin = journalOrigin(source, rows) else { continue }
                    accept(origin, date, rows.first?.sentence ?? item.sentence)
                    origins.append(origin)
                }
                guard !item.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                recorded = true
                contributed.formUnion(origins.compactMap { FlowSource.byOrigin[$0] })
                result.library.add(.init(id: item.id, link: .journal(key), date: date, first: first, text: item.sentence,
                                         destination: .diary, origins: origins))
            }
            if recorded { result.library.recordDay(first: first, sources: contributed) }
        }
        result.library.sort()
        return result
    }

    static func journalMethods(_ evidence: [JournalEvidence]) -> [String: String]? {
        var methods = [String: String]()
        for (source, rows) in Dictionary(grouping: evidence, by: \.source) {
            methods[source.rawValue] = journalOrigin(source, rows)?.method
        }
        return methods.isEmpty ? nil : methods
    }

    static func journalOrigin(_ source: JournalSource, _ rows: [JournalEvidence]) -> CaptureOrigin? {
        switch source {
        case .wechat:
            let groups = Set(rows.compactMap(\.isGroup))
            guard groups.count == 1, let isGroup = groups.first else { return .wechatChat }
            return isGroup ? .wechatGroup : .wechatDirect
        case .feishu:
            // Only use structured source links. Words like “meeting” in a chat
            // don't establish that a meeting took place.
            for row in rows {
                for link in row.links where link.url.host?.lowercased() == "applink.feishu.cn" {
                    switch link.url.path.split(separator: "/").prefix(2).joined(separator: "/") {
                    case "client/chat", "client/thread": return .feishuMessage
                    case "client/vctab": return .feishuMeeting
                    case "client/calendar": return .feishuCalendar
                    default: continue
                    }
                }
                if row.context == "仅日程安排" { return .feishuCalendar }
            }
            return .feishuJournal
        default: return nil
        }
    }

    #endif
    // Older catalogs contain only the source names. Keep those counts without
    // guessing a conversation type from the text or sharing any raw evidence.
    static func synced(_ records: [Capture], _ deletions: [CaptureDeletion],
                       diary: [String: [CaptureBrowseCatalog.DiaryLine]],
                       now: Date = .now, calendar: Calendar = .current,
                       onRecentCapture: ((Date) -> Void)? = nil) -> Self {
        var result = captures(records, [], deletions, now, calendar, onRecentCapture: onRecentCapture)
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = calendar.timeZone
        let today = civil.startOfDay(for: now)
        let defaults: [String: CaptureOrigin] = ["微信": .wechatChat, "飞书": .feishuJournal]
        for (key, lines) in diary {
            if Task.isCancelled { break }
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let day = civil.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                  civil.component(.month, from: day) == parts[1], civil.component(.day, from: day) == parts[2],
                  let age = civil.dateComponents([.day], from: day, to: today).day, age >= 0 else { continue }
            let first = age == 0 ? 0 : age < 7 ? 1 : age < 30 ? 2 : 3
            var seen = Set<UUID>()
            for line in lines where !line.supplemental && seen.insert(line.id).inserted {
                for name in Set(line.sources) {
                    guard let fallback = defaults[name] else { continue }
                    let candidate = CaptureOrigin(source: fallback.source, method: line.sourceMethods?[name] ?? fallback.method)
                    let origin = FlowSource.byOrigin[candidate] == nil ? fallback : candidate
                    result.series[origin, default: Series()].add(date: day, text: line.sentence, startingAt: first)
                    for p in first...3 { result.totals[p] += 1 }
                    if first <= 1 { onRecentCapture?(day) }
                }
            }
        }
        return result
    }

    static func captures(_ records: [Capture], _ clipboardIDs: Set<UUID>, _ deletions: [CaptureDeletion],
                         _ now: Date = .now, _ calendar: Calendar = .current,
                         onRecentCapture: ((Date) -> Void)? = nil) -> Self {
        var result = Self()
        let today = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let month = calendar.date(byAdding: .day, value: -29, to: today) ?? week
        let supported = Set(FlowSource.byOrigin.keys)
        func accept(_ origin: CaptureOrigin?, _ date: Date, _ label: @autoclosure () -> String) {
            let first = date >= today ? 0 : date >= week ? 1 : date >= month ? 2 : 3
            if origin?.source == "internal" || origin?.source == "import" {
                for p in first...3 { result.excluded[p] += 1 }
            } else if let origin, supported.contains(origin) {
                if first <= 1 { onRecentCapture?(date) }
                result.series[origin, default: Series()].add(date: date, text: label(), startingAt: first)
                for p in first...3 { result.totals[p] += 1 }
            } else {
                for p in first...3 { result.unattributed[p] += 1 }
            }
        }

        var visited = Set<UUID>()
        let successors = Set(records.compactMap(\.recurringTaskSuccessorID))
        for record in records where record.createdAt <= now && visited.insert(record.id).inserted {
            if Task.isCancelled { return result }
            var origin = record.origin
            if origin == nil {
                if successors.contains(record.id) || record.inheritedTaskTopicID != nil {
                    origin = .recurrence
                } else if record.feishuMedia != nil {
                    origin = .feishuMessage
                } else if clipboardIDs.contains(record.id) {
                    origin = .macClipboard
                } else if record.archivedTaskStatus != nil || record.taskMarkdown?.contains("### 滴答清单迁移") == true {
                    origin = .migration
                }
            }
            let title = record.noteTitle ?? record.text
            accept(origin, record.createdAt, title)
            #if os(macOS)
            guard record.archivedTaskStatus == nil else { continue }
            let first = record.createdAt >= today ? 0 : record.createdAt >= week ? 1 : record.createdAt >= month ? 2 : 3
            result.library.add(.init(id: record.id, link: .record(record.id), date: record.createdAt, first: first,
                                     text: title, destination: .init(record.category), origins: origin.map { [$0] } ?? []))
            #endif
        }

        // Historical counts do not add deleted snippets to recent results.
        for deletion in deletions {
            guard let event = deletion.collection, event.date <= now, supported.contains(event.origin),
                  visited.insert(deletion.id).inserted else { continue }
            let first = event.date >= today ? 0 : event.date >= week ? 1 : event.date >= month ? 2 : 3
            if first <= 1 { onRecentCapture?(event.date) }
            for p in first...3 {
                result.series[event.origin, default: Series()].amounts[p] += 1
                result.totals[p] += 1
            }
        }

        return result
    }
}

/// The map reflects current, visible content. Historical collection receipts
/// stay in FlowStatistics for the explanation and never become clickable rows.
struct FlowRow: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Sendable { let link: FlowLink; let record: UUID }
    let id: ID
    let date: Date
    let first: Int
    let label: String
    let destination: FlowDestination
    let origins: [CaptureOrigin]
    let sources: [FlowSource]
    init(id: UUID, link: FlowLink, date: Date, first: Int, text: String,
         destination: FlowDestination, origins: [CaptureOrigin]) {
        self.id = ID(link: link, record: id)
        self.date = date
        self.first = first
        let line = text.prefix(96).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        self.label = line.isEmpty ? "未命名" + destination.name : line
        self.destination = destination
        self.origins = origins.count <= 1 ? origins : origins.sorted { $0.source < $1.source }
        self.sources = self.origins.compactMap { FlowSource.byOrigin[$0] }
    }

    func belongs(to endpoint: FlowEndpoint) -> Bool {
        switch endpoint {
        case .source(let s): sources.contains(s)
        case .destination(let d): destination == d
        }
    }
}

struct FlowCounts: Equatable, Sendable {
    var sources = [FlowSource: Int]()
    var destinations = [FlowDestination: Int]()
    var routes = [FlowSource: [FlowDestination: Int]]()
    var diaryDays = [FlowSource: Int]()
    var entries = 0
    var days: Int { destinations[.diary] ?? 0 }
    var summary: String { num(entries) + " 条记录  ·  " + num(days) + " 天日记" }
}

struct FlowLibrary: Equatable, Sendable {
    var counts = Array(repeating: FlowCounts(), count: flowPeriods.count)
    var rows: [FlowRow] = []

    mutating func add(_ row: FlowRow) {
        rows.append(row)
        for p in row.first..<counts.count {
            if row.destination != .diary {
                counts[p].entries += 1
                counts[p].destinations[row.destination, default: 0] += 1
            }
            for s in row.sources {
                counts[p].sources[s, default: 0] += 1
                counts[p].routes[s, default: [:]][row.destination, default: 0] += 1
            }
        }
    }

    mutating func recordDay(first: Int, sources: Set<FlowSource>) {
        for p in first..<counts.count {
            counts[p].destinations[.diary, default: 0] += 1
            for source in sources { counts[p].diaryDays[source, default: 0] += 1 }
        }
    }

    mutating func sort() {
        rows.sort { $0.date == $1.date ? $0.id.record.uuidString < $1.id.record.uuidString : $0.date > $1.date }
    }

    func history(_ endpoint: FlowEndpoint, period: Int) -> [FlowRow] {
        rows.filter { $0.first <= period && $0.belongs(to: endpoint) }
    }
}

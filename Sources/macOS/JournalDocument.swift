import Combine
import CryptoKit
import Foundation

/// Distinguish a missing export from analysis that can be retried using the
/// same evidence. Never store a raw transcript or model error on the timeline.
enum JournalSourceResult: Sendable {
    case ready, needsSource, needsAnalysis, needsSave, needsLogin

    var stage: CaptureBrowseCatalog.DiaryStatus.PendingStage? {
        switch self {
        case .ready, .needsSource, .needsLogin: nil
        case .needsAnalysis: .analysis
        case .needsSave: .save
        }
    }
}

struct JournalAnalysisFailure: LocalizedError {
    var errorDescription: String? { "资料已读取，AI 整理待重试。" }
}

private func journalSentence(text: String, title: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? title : text
}

enum JournalSection: String, Codable, CaseIterable, Identifiable {
    case work = "工作"
    case life = "生活"
    var id: Self { self }
}

struct JournalSource: RawRepresentable, Codable, Hashable {
    let rawValue: String
    static let wechat = Self(rawValue: "微信")
    static let feishu = Self(rawValue: "飞书")
}

struct JournalEvidence: Codable, Equatable {
    struct Link: Codable, Equatable {
        let title: String
        let url: URL
    }

    let source: JournalSource
    let title: String
    let text: String
    let links: [Link]
    var context: String? = nil
    var isGroup: Bool? = nil
    // Planned events are identified by their source anchors, never the AI wording.
    var eventID: String? = nil
    var eventKeys: [String]? = nil
    var eventMinute: Int? = nil
    var signal: JournalSignal? = nil
    // This restriction follows the evidence through regrouping and restarts.
    // Legacy entries have no field and keep their current writing policy.
    var localOnly: Bool? = nil

    var sentence: String { journalSentence(text: text, title: title) }

    // Includes schedules carried by older Feishu chat imports.
    var joinsTimeline: Bool {
        if source == .wechat || source == .feishu { return true }
        switch DiaryActivity(rawValue: source.rawValue) {
        case .visit, .calendar, .feishuCalendar: return true
        default: return false
        }
    }

    var key: String {
        if let eventID { return "event:" + eventID }
        let input = [source.rawValue, title, text].joined(separator: "\n")
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum JournalTimePeriod: String, Codable, CaseIterable {
    case earlyMorning = "凌晨"
    case morning = "上午"
    case noon = "中午"
    case afternoon = "下午"
    case dusk = "傍晚"
    case evening = "晚上"

    var minutes: ClosedRange<Int> {
        switch self {
        case .earlyMorning: 0...359
        case .morning: 360...719
        case .noon: 690...839
        case .afternoon: 720...1079
        case .dusk: 1020...1199
        case .evening: 1080...1439
        }
    }
}

struct JournalItem: Codable, Equatable, Identifiable {
    var id = UUID()
    var section: JournalSection
    var title = ""
    var text = ""
    var evidence: [JournalEvidence] = []
    var minuteOfDay: Int?
    var timePeriod: JournalTimePeriod?

    // Only automatically grouped items have a generated sentence to refresh.
    var digestText: String? = nil
    var keepInTimeline: Bool? = nil
    var suggestedTask: Bool? = nil
    var visit: CaptureBrowseCatalog.DiaryVisit? = nil

    static func plannedID(_ eventID: String) -> UUID {
        CaptureBrowseCatalog.DiaryLine.plannedID(eventID)
    }

    var sentence: String { journalSentence(text: text, title: title) }
    var timeLabel: String? { minuteOfDay.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) } ?? timePeriod?.rawValue }
    private var timeRange: ClosedRange<Int>? { minuteOfDay.map { $0...$0 } ?? timePeriod?.minutes }

    private var timelineOrder: Int {
        if let minuteOfDay { return minuteOfDay * 2 }
        if let timePeriod { return timePeriod.minutes.upperBound * 2 + 1 }
        return 2880
    }

    func agreesInTime(with item: Self) -> Bool {
        guard let timeRange, let other = item.timeRange else { return true }
        return timeRange.overlaps(other)
    }

    mutating func fillTime(from item: Self) {
        guard minuteOfDay == nil else { return }
        if let minute = item.minuteOfDay {
            minuteOfDay = minute
            timePeriod = nil
        } else if timePeriod == nil {
            timePeriod = item.timePeriod
        }
    }

    static func chronological(_ items: [Self]) -> [Self] {
        // A stable sort preserves manual and legacy ties. Give them a common
        // first slot so interleaving planned events cannot break transitivity.
        items.sorted { lhs, rhs in
            if lhs.timelineOrder != rhs.timelineOrder { return lhs.timelineOrder < rhs.timelineOrder }
            return (lhs.evidence.first?.eventID ?? "") < (rhs.evidence.first?.eventID ?? "")
        }
    }

    func passages(for source: JournalSource) -> [JournalEvidence] {
        evidence.filter { $0.source == source }
    }
}

struct JournalDay: Codable, Equatable {
    var items: [JournalItem] = []
    var pending: [JournalItem] = []
    var otherRecords: [JournalItem]? = nil
    var seenEvidence: Set<String> = []
    var manuallyEdited = false
    var coverage: [String: String] = [:]
    var feishuRevision: String?
    var directFeishuKeys: Set<String>?
    var generation: CaptureBrowseCatalog.DiaryStatus?

    var visibleStatus: CaptureBrowseCatalog.DiaryStatus? {
        guard let generation else { return nil }
        if generation.incomplete { return generation }
        return items.isEmpty && pending.isEmpty && !manuallyEdited && seenEvidence.isEmpty ? generation : nil
    }
    // Keep the receipt on deletion so an offline phone cannot bring an old entry back.
    var acceptedMobileEntries: Set<UUID>?
    var removedIDs: Set<UUID>?
    var displayChoices: [UUID: CaptureBrowseCatalog.DiaryDisplay]?

    mutating func removeEntry(_ id: UUID) {
        // A matching calendar plan is stored separately but was displayed as
        // part of this one row. Do not match on prose, time or source alone.
        var ids: Set<UUID> = [id]
        if let row = timelineItems.first(where: { $0.id == id }) {
            for evidence in row.evidence {
                if let key = evidence.eventID, key.hasPrefix("calendar:") {
                    ids.insert(JournalItem.plannedID(key))
                }
            }
        }
        removedIDs = (removedIDs ?? []).union(ids)
        items.removeAll { ids.contains($0.id) }
        pending.removeAll { ids.contains($0.id) }
        otherRecords?.removeAll { ids.contains($0.id) }
        // Retain seenEvidence and mobile receipts. Removing a row should
        // not force unrelated future imports for the day into review.
    }

    // Preserve source IDs and edits when opening older pages. Persist on
    // the next normal save rather than rewriting historical files at launch.
    mutating func includeAutomaticSupplements() {
        guard !pending.isEmpty else { return }
        let current = items + (otherRecords ?? [])
        var ids = Set(current.map(\.id))
        var keys = Set(current.flatMap { $0.evidence.map(\.key) })
        pending.removeAll { item in
            guard item.visit != nil || item.evidence.contains(where: \.joinsTimeline) else { return false }
            // Visits are identified by arrival time. Two visits can have the
            // same place, duration and sentence. Calendars use the slot ID.
            let activity = item.evidence.first.flatMap { DiaryActivity(rawValue: $0.source.rawValue) }
            if activity == .calendar || activity == .feishuCalendar {
                if let key = item.evidence.first?.eventID { seenEvidence.insert(key) }
            } else if activity != .visit && item.visit == nil {
                let evidence = item.evidence.map(\.key)
                seenEvidence.formUnion(evidence)
                guard !keys.isSuperset(of: evidence) else { return true }
                keys.formUnion(evidence)
            }
            if removedIDs?.contains(item.id) != true, ids.insert(item.id).inserted {
                items.append(item)
            }
            return true
        }
    }

    mutating func incorporate(_ incoming: [JournalItem], verifiedFeishu: Bool = false) {
        incorporateSignals(incoming.filter { $0.evidence.first?.signal != nil }, verifiedFeishu: verifiedFeishu)
        for item in incoming {
            guard let evidence = item.evidence.first, evidence.signal == nil else { continue }
            let key = evidence.key
            let needsReview = manuallyEdited && !evidence.joinsTimeline && !(verifiedFeishu && item.timeLabel != nil)
            if let eventID = evidence.eventID {
                // Late evidence can extend a published or pending event in
                // place. Never overwrite a user's wording or move the event.
                func refresh(_ current: inout JournalItem) {
                    guard let prior = current.evidence.first, let old = prior.eventKeys,
                          let new = evidence.eventKeys, new != old,
                          Set(new).isStrictSuperset(of: Set(old)) else { return }
                    if current.text == prior.text && current.title == prior.title {
                        current.text = item.text
                    }
                    current.evidence[0] = evidence
                }
                let unseen = seenEvidence.insert(key).inserted
                if let index = items.firstIndex(where: { $0.evidence.first?.eventID == eventID }) {
                    refresh(&items[index])
                } else if let index = pending.firstIndex(where: { $0.evidence.first?.eventID == eventID }) {
                    refresh(&pending[index])
                } else if unseen {
                    if needsReview { pending.append(item) } else { items.append(item) }
                }
                continue
            }
            if let existing = items.firstIndex(where: { $0.evidence.contains(where: { $0.key == key }) }) {
                if let index = items[existing].evidence.firstIndex(where: { $0.key == key }) {
                    var refreshed = evidence
                    refreshed.context = refreshed.context ?? items[existing].evidence[index].context
                    refreshed.isGroup = refreshed.isGroup ?? items[existing].evidence[index].isGroup
                    items[existing].evidence[index] = refreshed
                }
                if !manuallyEdited || verifiedFeishu { items[existing].fillTime(from: item) }
                seenEvidence.insert(key)
                continue
            }
            if verifiedFeishu, item.timeLabel != nil,
               let prior = pending.firstIndex(where: { $0.evidence.contains(where: { $0.key == key }) }) {
                var promoted = pending.remove(at: prior)
                promoted.fillTime(from: item)
                promoted.evidence = item.evidence
                items.append(promoted)
                seenEvidence.insert(key)
                continue
            }
            guard seenEvidence.insert(key).inserted else { continue }
            let text = Self.normalized(evidence.text)
            // Text matching is only for legacy evidence. Two separate events
            // can easily receive the same one-sentence summary.
            if !text.isEmpty, let index = items.firstIndex(where: { existing in
                existing.agreesInTime(with: item) && existing.evidence.contains {
                    $0.eventID == nil && $0.source != evidence.source && Self.normalized($0.text) == text
                }
            }) {
                items[index].evidence.append(evidence)
                if !manuallyEdited || verifiedFeishu { items[index].fillTime(from: item) }
            } else if needsReview {
                pending.append(item)
            } else {
                items.append(item)
            }
        }
    }

    private static func normalized(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines).joined()
            .trimmingCharacters(in: .punctuationCharacters)
    }
}

enum JournalInput {
    private static let heading = try! NSRegularExpression(pattern: #"^#{1,6}\s+(.+?)\s*$"#)
    private static let dateHeading = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}$"#)
    private static let bullet = try! NSRegularExpression(pattern: #"^(?:[-*+]\s+|\d+[.)]\s+)"#)
    private static let link = try! NSRegularExpression(pattern: #"\[([^\]\n]+)\]\((https://[^)\s]+)\)"#)
    private static let clockPrefix = try! NSRegularExpression(pattern: #"^([0-9]{1,2}[:：][0-9]{2})(?:[ \t]*[｜|—–-][ \t]*|[ \t]+)"#)

    static func validDay(_ day: String) -> Bool {
        guard dateHeading.firstMatch(in: day, range: NSRange(day.startIndex..., in: day)) != nil,
              let date = date(from: day) else { return false }
        return day == formatter.string(from: date)
    }

    static func date(from day: String) -> Date? { formatter.date(from: day) }

    static func minuteOfDay(_ value: String) -> Int? {
        let parts = value.trimmingCharacters(in: .whitespaces).split(omittingEmptySubsequences: false) { $0 == ":" || $0 == "：" }
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(parts[0]), (0..<24).contains(hour),
              let minute = Int(parts[1]), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    private static func leadingTime(in value: String) -> (time: Int?, text: String) {
        guard let match = clockPrefix.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let clock = Range(match.range(at: 1), in: value),
              let prefix = Range(match.range, in: value),
              let time = minuteOfDay(String(value[clock])) else { return (nil, value) }
        return (time, String(value[prefix.upperBound...]))
    }

    static func wechat(_ text: String, contexts: [String: String] = [:], groupFlags: [String: Bool] = [:]) -> [JournalItem] {
        text.components(separatedBy: .newlines).compactMap {
            let line = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return nil }
            for section in JournalSection.allCases {
                let marker = "【\(section.rawValue)】"
                guard line.hasPrefix(marker) else { continue }
                let content = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                let chunks = content.split(separator: "｜", maxSplits: 1)
                let period = chunks.count == 2 && chunks[0].hasPrefix("~")
                    ? JournalTimePeriod(rawValue: String(chunks[0].dropFirst())) : nil
                let timed = leadingTime(in: period == nil ? content : String(chunks[1]))
                let row = timed.text.split(separator: "｜", maxSplits: 1)
                if row.count == 2 {
                    return item(section, title: String(row[0]), text: String(row[1]), source: .wechat, time: timed.time,
                                context: contexts[line], period: period, isGroup: groupFlags[line])
                }
                guard !timed.text.isEmpty else { return nil }
                return item(section, title: "", text: timed.text, source: .wechat, time: timed.time,
                            context: contexts[line], period: period, isGroup: groupFlags[line])
            }
            return item(.work, title: "", text: line, source: .wechat)
        }
    }

    static func feishu(_ markdown: String, day: String, document: URL) throws -> (items: [JournalItem], coverage: String) {
        var foundDay = false
        var readingDay = false
        var inCoverage = false
        var section: JournalSection?
        var items: [JournalItem] = []
        var coverage: [String] = []
        var paragraphs: [String] = []
        var title = ""
        func flush() {
            defer { paragraphs.removeAll(); title = "" }
            guard let section, !paragraphs.isEmpty else { return }
            let raw = paragraphs.joined(separator: "\n")
            let sourceLinks = link.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).compactMap { match -> JournalEvidence.Link? in
                guard let label = Range(match.range(at: 1), in: raw), let address = Range(match.range(at: 2), in: raw),
                      let url = URL(string: String(raw[address])), validFeishuURL(url) else { return nil }
                return .init(title: String(raw[label]), url: url)
            }
            let body = link.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return }
            let heading = leadingTime(in: title)
            let content = title.isEmpty ? leadingTime(in: body) : (time: nil, text: body)
            guard !content.text.isEmpty else { return }
            items.append(item(section, title: heading.text, text: content.text, source: .feishu,
                              links: sourceLinks.isEmpty ? [.init(title: "飞书日记原文", url: document)] : sourceLinks,
                              time: heading.time ?? content.time))
        }
        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let range = NSRange(line.startIndex..., in: line)
            if let match = heading.firstMatch(in: line, range: range), let part = Range(match.range(at: 1), in: line) {
                let label = String(line[part])
                if validDay(label) {
                    flush()
                    if readingDay { break }
                    readingDay = label == day
                    foundDay = foundDay || readingDay
                    inCoverage = false
                    section = nil
                    continue
                }
                guard readingDay else { continue }
                flush()
                if label == "来源覆盖" {
                    inCoverage = true
                    section = nil
                } else if let next = JournalSection(rawValue: label), !inCoverage {
                    section = next
                } else if label == "日记" {
                    section = .work
                } else if inCoverage {
                    coverage.append(label)
                } else if section != nil {
                    title = label
                }
                continue
            }
            guard readingDay, !line.isEmpty else {
                if !paragraphs.isEmpty { flush() }
                continue
            }
            if inCoverage { coverage.append(line); continue }
            guard section != nil else { continue }
            if bullet.firstMatch(in: line, range: range) != nil {
                if !paragraphs.isEmpty { flush() }
                paragraphs.append(bullet.stringByReplacingMatches(in: line, range: range, withTemplate: ""))
            } else {
                paragraphs.append(line)
            }
        }
        flush()
        guard foundDay else { throw IdeaSortFailure("飞书文档里还没有 \(day) 的日记。") }
        return (items, coverage.joined(separator: "\n"))
    }

    static func validFeishuURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), url.scheme == "https", url.user == nil, url.password == nil else { return false }
        return ["feishu.cn", "larksuite.com", "doubao.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func item(_ section: JournalSection, title: String, text: String, source: JournalSource,
                             links: [JournalEvidence.Link] = [], time: Int? = nil, context: String? = nil,
                             period: JournalTimePeriod? = nil, isGroup: Bool? = nil) -> JournalItem {
        .init(section: section, title: title, text: text,
              evidence: [.init(source: source, title: title, text: text, links: links, context: context, isGroup: isGroup)], minuteOfDay: time, timePeriod: period)
    }

    private static let formatter: DateFormatter = {
        let value = DateFormatter()
        value.locale = Locale(identifier: "en_US_POSIX")
        value.calendar = Calendar(identifier: .gregorian)
        value.timeZone = DiaryBrowser.calendar.timeZone
        value.dateFormat = "yyyy-MM-dd"
        return value
    }()
}

@MainActor
final class JournalDocumentStore: ObservableObject {
    static let shared = JournalDocumentStore()
    private(set) var searchRevision = 0
    @Published private(set) var days: [String: JournalDay] = [:] {
        didSet { searchRevision &+= 1 }
    }
    @Published private(set) var unsavedDays: Set<String> = []
    var localRecords: (() -> [Capture]?)?
    var localSection: ((Capture) -> JournalSection?)?
    private let directory: URL
    private var unreadableDays: Set<String> = []
    struct FeishuPipeline {
        var document: (URL) async throws -> String = FeishuAccountChatClient.journalMarkdown
        var verify: ([JournalItem], String) async throws -> FeishuJournalVerification.Check = FeishuJournalVerification.check
    }
    typealias FeishuReader = (String) async throws -> (rows: [FeishuDailySource.Row], coverage: String)
    private let readFeishu: FeishuReader
    private let feishu: FeishuPipeline

    init(directory: URL? = nil, feishu: FeishuPipeline = .init(), readFeishu: @escaping FeishuReader = FeishuDailySource.read) {
        self.feishu = feishu
        self.readFeishu = readFeishu
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(NevenStorage.folder)/JournalPages", isDirectory: true)
        for file in (try? FileManager.default.contentsOfDirectory(at: self.directory, includingPropertiesForKeys: nil)) ?? [] {
            let day = file.deletingPathExtension().lastPathComponent
            guard file.pathExtension == "json", JournalInput.validDay(day) else { continue }
            do {
                var page = try JSONDecoder().decode(JournalDay.self, from: Data(contentsOf: file))
                page.includeAutomaticSupplements()
                days[day] = page
            } catch { unreadableDays.insert(day) }
        }
    }

    func importWeChat(_ entries: [WeChatJournalEntry]) {
        for entry in entries where JournalInput.validDay(entry.day) {
            update(entry.day) { $0.incorporate(entry.items) }
        }
    }

    @discardableResult
    func recordRun(day: String, wechat: Bool, feishu: Bool, latest: Date?) -> Bool {
        recordRun(day: day, wechat: wechat ? .ready : .needsSource,
                  feishu: feishu ? .ready : .needsSource, latest: latest)
    }

    @discardableResult
    func recordRun(day: String, wechat: JournalSourceResult, feishu: JournalSourceResult,
                   latest: Date?, localReady: Bool = true, calendar: JournalSourceResult = .ready) -> Bool {
        guard JournalInput.validDay(day), !unreadableDays.contains(day) else { return false }
        update(day) {
            $0.generation = .init(waitingForWeChat: wechat != .ready, waitingForFeishu: feishu != .ready,
                                  latestWeChatDay: wechat == .needsSource ? latest.map { WeChatJournalStore.dayKey(for: $0) } : nil,
                                  wechatStage: wechat.stage, feishuStage: feishu.stage,
                                  waitingForLocal: localReady ? nil : true,
                                  waitingForFeishuCalendar: calendar == .ready ? nil : true,
                                  requiresFeishuLogin: feishu == .needsLogin || calendar == .needsLogin ? true : nil)
        }
        if unsavedDays.contains(day) { save(day) }
        return !unsavedDays.contains(day)
    }

    func importFeishu(_ markdown: String, day: String, document: URL) throws {
        let result = try JournalInput.feishu(markdown, day: day, document: document)
        try saveFeishu(result.items, coverage: result.coverage, day: day)
    }

    private var fetchingDays = Set<String>()

    func refreshFeishu(day: String, document: URL?) async throws {
        try Task.checkCancellation()
        guard fetchingDays.insert(day).inserted else { throw IdeaSortFailure("当天飞书记录正在读取。") }
        defer { fetchingDays.remove(day) }
        // Completion for both channels is recorded together by the scheduler.
        do { try await loadFeishu(day: day, document: document) }
        catch is CancellationError { throw CancellationError() }
        catch let error as JournalAnalysisFailure { throw error }
        catch {
            try Task.checkCancellation()
            if !unsavedDays.contains(day) {
                update(day) { $0.coverage["飞书"] = "读取未完成，定时任务将重试。" + error.localizedDescription }
            }
            throw error
        }
    }

    private func loadFeishu(day: String, document: URL?) async throws {
        // Keep one source per day so a delayed document cannot duplicate a direct import.
        // A zero-row fallback must not permanently mask a later daily document.
        if let document, days[day]?.directFeishuKeys?.isEmpty != false {
            let parsed: (items: [JournalItem], coverage: String)?
            do {
                let markdown = try await feishu.document(document)
                try Task.checkCancellation()
                parsed = try JournalInput.feishu(markdown, day: day, document: document)
            } catch is CancellationError { throw CancellationError() }
            catch {
                if unsavedDays.contains(day) || days[day]?.feishuRevision != nil { throw error }
                parsed = nil
            }
            // Only a missing document can fall back to direct messages. Once a
            // document exists, a verification or storage failure must retry it.
            if let parsed, !parsed.items.isEmpty {
                try await verifyDocument(parsed.items, coverage: parsed.coverage, day: day, document: document)
                return
            }
        }
        try Task.checkCancellation()
        let source = try await readFeishu(day)
        try Task.checkCancellation()
        let previous = days[day] ?? JournalDay()
        let existing = previous.sourceComponents
        let links = Set(existing.flatMap { $0.evidence }.flatMap { $0.links }.map { $0.url.absoluteString })
        let seen = previous.directFeishuKeys ?? []
        let fresh = source.rows.filter { !seen.contains($0.key) && !links.contains($0.key) }
        let facts: [JournalItem]
        if fresh.isEmpty { facts = [] }
        else {
            do {
                // Historical URL-only rows stay imported. Reopen only planned
                // sessions when an additional message arrives for this date.
                let plannedLinks = Set(existing.flatMap(\.evidence).filter { $0.eventID != nil }
                    .flatMap(\.links).map { $0.url.absoluteString })
                let candidates = fresh + source.rows.filter { plannedLinks.contains($0.key) }
                let plan = FeishuDailySource.plan(candidates, day: day)
                let changes = JournalEvent.pending(plan, existing: existing) { ambiguous in
                    let affected = fresh.filter { ambiguous.contains(FeishuDailySource.memberKey($0, day: day)) }
                    return FeishuDailySource.plan(affected, day: day)
                }
                facts = try await JournalEventWriter.write(changes, purpose: .journalFeishuSummary)
            } catch is CancellationError { throw CancellationError() }
            catch { throw JournalAnalysisFailure() }
        }
        try Task.checkCancellation()
        update(day) {
            $0.incorporate(facts, verifiedFeishu: true)
            $0.directFeishuKeys = seen.union(source.rows.map(\.key))
            $0.coverage["飞书"] = source.coverage
        }
        if unsavedDays.contains(day) { save(day) }
        guard !unsavedDays.contains(day) else { throw IdeaSortFailure("飞书日记保存失败。") }
    }

    private func verifyDocument(_ items: [JournalItem], coverage: String, day: String, document: URL) async throws {
        let parsed = (items: items, coverage: coverage)
        let fingerprint = ["anchored-v1", document.absoluteString, parsed.coverage] + parsed.items.flatMap { item in
            [item.section.rawValue, item.timeLabel ?? ""] + item.evidence.flatMap { row in [row.key] + row.links.map { $0.url.absoluteString + " " + $0.title } }
        }
        let revision = SHA256.hash(data: Data(fingerprint.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
        if days[day]?.feishuRevision == revision, days[day]?.coverage["飞书"]?.hasPrefix("读取未完成") != true, !unsavedDays.contains(day) { return }
        let checked = try await feishu.verify(parsed.items, day)
        try Task.checkCancellation()
        try saveFeishu(checked.items, coverage: parsed.coverage, day: day, verified: true,
                       revision: checked.needsSource || checked.needsAnalysis ? nil : revision)
        if checked.needsAnalysis { throw JournalAnalysisFailure() }
        if checked.needsSource { throw IdeaSortFailure("部分飞书原始记录暂未核验，将在下次重试。") }
    }

    private func saveFeishu(_ items: [JournalItem], coverage: String, day: String,
                            verified: Bool = false, revision: String? = nil) throws {
        update(day) {
            $0.incorporate(items, verifiedFeishu: verified)
            $0.coverage[JournalSource.feishu.rawValue] = coverage.isEmpty
                ? (items.isEmpty ? "已读取，暂无可整理记录" : "已读取日记文档") : coverage
            $0.feishuRevision = revision
        }
        guard !unsavedDays.contains(day) else { throw IdeaSortFailure("写入失败，已保留草稿，可重试保存。") }
    }

    // A visibility change must not mark a day manually edited or block late imports.
    func setDisplay(_ choice: CaptureBrowseCatalog.DiaryDisplay, day: String, receipt: UUID? = nil) -> Bool {
        guard JournalInput.validDay(day), !unreadableDays.contains(day) else { return false }
        var page = days[day] ?? JournalDay()
        if let receipt {
            if page.acceptedMobileEntries?.contains(receipt) == true { return true }
            page.acceptedMobileEntries = (page.acceptedMobileEntries ?? []).union([receipt])
        }
        if choice.changed >= (page.displayChoices?[choice.target]?.changed ?? .distantPast),
           page.removedIDs?.contains(choice.target) != true {
            if page.displayChoices == nil { page.displayChoices = [:] }
            page.displayChoices?[choice.target] = choice
        }
        do { try write(page, day: day) }
        catch { return false }
        unsavedDays.remove(day)
        days[day] = page
        return true
    }

    func removeEntry(_ id: UUID, day: String, receipt: UUID? = nil) -> Bool {
        guard JournalInput.validDay(day), !unreadableDays.contains(day) else { return false }
        var page = days[day] ?? JournalDay()
        if let receipt {
            if page.acceptedMobileEntries?.contains(receipt) == true { return true }
            if page.acceptedMobileEntries == nil { page.acceptedMobileEntries = [] }
            page.acceptedMobileEntries?.insert(receipt)
        }
        page.removeEntry(id)
        do { try write(page, day: day) }
        catch { return false }
        unsavedDays.remove(day)
        days[day] = page
        return true
    }

    func acceptMobileEntry(_ id: UUID, day: String, section: String, minute: Int?, text: String, source: String? = nil, suggestedTask: Bool? = nil,
                           visit: CaptureBrowseCatalog.DiaryVisit? = nil) -> Bool {
        guard JournalInput.validDay(day), let category = JournalSection(rawValue: section),
              minute.map({ (0..<1440).contains($0) }) ?? true, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !unreadableDays.contains(day) else { return false }
        if days[day]?.acceptedMobileEntries?.contains(id) == true {
            if unsavedDays.contains(day) { save(day) }
            return !unsavedDays.contains(day)
        }
        update(day) { page in
            if page.acceptedMobileEntries == nil { page.acceptedMobileEntries = [] }
            page.acceptedMobileEntries?.insert(id)
            if page.removedIDs?.contains(id) != true && !page.items.contains(where: { $0.id == id }) {
                var item = JournalItem(id: id, section: category, text: text, minuteOfDay: minute)
                if let source, source == DiaryActivity.visit.rawValue || source == DiaryActivity.ambient.rawValue {
                    let ambient = source == DiaryActivity.ambient.rawValue
                    if !ambient { item.visit = visit }
                    item.suggestedTask = ambient && suggestedTask == true ? true : nil
                    item.evidence = [.init(source: .init(rawValue: source), title: ambient ? "Apple Watch" : "iPhone",
                                           text: text, links: [], context: ambient ? "手表录音片段 · 大致时间，未区分说话人" : "iPhone · 大致位置",
                                           eventMinute: minute, localOnly: true)]
                    if page.manuallyEdited && ambient {
                        page.pending.append(item)
                        return
                    }
                }
                page.items.append(item)
            }
        }
        return !unsavedDays.contains(day)
    }

    func edit(_ day: String, _ change: (inout JournalDay) -> Void) {
        update(day) {
            change(&$0)
            $0.manuallyEdited = true
        }
    }

    /// Stage a new manual entry outside the published timeline until the disk write succeeds.
    /// The latest page may include a background import that arrived while the user was typing.
    func insertManual(_ item: JournalItem, day: String) -> Bool {
        guard JournalInput.validDay(day), item.evidence.isEmpty,
              !item.text.allSatisfy(\.isWhitespace),
              item.minuteOfDay.map({ (0..<1440).contains($0) }) ?? true else { return false }
        var page = days[day] ?? JournalDay()
        if page.items.contains(where: { $0.id == item.id }) { return !unsavedDays.contains(day) }
        page.items.append(item)
        page.manuallyEdited = true
        do { try write(page, day: day) }
        catch { return false }
        days[day] = page
        unsavedDays.remove(day)
        return true
    }

    func update(_ day: String, _ change: (inout JournalDay) -> Void) {
        var page = days[day] ?? JournalDay()
        change(&page)
        // An offline removal can arrive before the corresponding import.
        if let removed = page.removedIDs {
            page.items.removeAll { removed.contains($0.id) }
            page.pending.removeAll { removed.contains($0.id) }
            page.otherRecords?.removeAll { removed.contains($0.id) }
        }
        guard page != days[day] else { return }
        days[day] = page
        save(day)
    }

    func save(_ day: String) {
        guard let page = days[day] else { return }
        do {
            try write(page, day: day)
            unsavedDays.remove(day)
        } catch {
            unsavedDays.insert(day)
        }
    }

    private func write(_ page: JournalDay, day: String) throws {
        guard !unreadableDays.contains(day) else { throw IdeaSortFailure("原日记文件无法读取。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(page).write(to: directory.appendingPathComponent(day + ".json"), options: .atomic)
    }
}

extension FeishuAccountChatClient {
    static func journalMarkdown(at document: URL) async throws -> String {
        guard WorkspaceConfiguration.current.localJournalSourcesEnabled else { throw IdeaSortFailure("当前日记仅使用本机记录。") }
        struct Response: Decodable {
            struct Payload: Decodable {
                struct Document: Decodable { let content: String }
                let document: Document
            }
            let ok: Bool
            let data: Payload?
        }
        guard JournalInput.validFeishuURL(document), document.pathComponents.count >= 3,
              ["docx", "wiki"].contains(document.pathComponents[1]) else {
            throw IdeaSortFailure("请输入飞书云文档链接。")
        }
        if let api = try await FeishuConnection.shared.authorizedAPI() {
            return try await FeishuNativeDocument(api: api).markdown(at: document)
        }
        guard let executable = findExecutable() else { throw FeishuFailure.accountToolMissing }
        let output: Data
        do {
            output = try await request(executable, arguments: [
                "docs", "+fetch", "--doc", document.absoluteString, "--doc-format", "markdown", "--as", "user", "--format", "json"
            ])
        } catch FeishuOAuth.Failure.authorization { throw FeishuOAuth.Failure.authorization }
        catch {
            throw IdeaSortFailure("无法读取飞书日记文档。请检查现有飞书登录、文档权限和网络后重试。")
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: output),
              response.ok, let document = response.data?.document else { throw FeishuFailure.invalidResponse }
        return document.content
    }
}

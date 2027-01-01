import Foundation
import CryptoKit
import UniformTypeIdentifiers

enum InboxSmartFilter: String, CaseIterable {
    case taskAll = "task.all", taskToday = "task.today", taskTomorrow = "task.tomorrow", taskNextSeven = "task.week"
    case taskOverdue = "task.overdue", taskUndated = "task.undated", taskCompleted = "task.completed"
    case taskUnsorted = "task.unsorted"
    case ideaAll = "idea.all", ideaToday = "idea.today", ideaYesterday = "idea.yesterday"
    case memoAll = "memo.all", memoWeek = "memo.week", memoMonth = "memo.month", ideaUnsorted = "idea.unsorted"
    case collectionAll = "collection.all", collectionToday = "collection.today", collectionYesterday = "collection.yesterday"
    case collectionWeek = "collection.week", collectionMonth = "collection.month", collectionUnsorted = "collection.unsorted"
    case collectionWeb = "collection.web", collectionImage = "collection.image"
    case collectionFile = "collection.file"

    var category: CaptureCategory {
        switch self {
        case .taskAll, .taskToday, .taskTomorrow, .taskOverdue, .taskNextSeven, .taskUndated, .taskCompleted, .taskUnsorted: .task
        case .ideaAll, .ideaToday, .ideaYesterday, .ideaUnsorted: .idea
        case .memoAll: .memo
        case .memoWeek, .memoMonth: .idea
        default: .collection
        }
    }

    var title: String {
        switch self {
        case .taskAll: "全部待办"
        case .taskToday, .ideaToday, .collectionToday: "今天"
        case .taskTomorrow: "明天"
        case .taskOverdue: "已逾期"
        case .ideaYesterday, .collectionYesterday: "昨天"
        case .taskNextSeven: "未来 7 天"
        case .taskUndated: "无日期"
        case .taskCompleted: "已完成"
        case .memoAll: "全部速记"
        case .memoWeek, .collectionWeek: "过去 7 天"
        case .memoMonth, .collectionMonth: "过去 30 天"
        case .ideaAll: "全部笔记"
        case .ideaUnsorted, .taskUnsorted, .collectionUnsorted: "待分类"
        case .collectionAll: "全部收藏"
        case .collectionWeb: "网页"
        case .collectionImage: "图片与视频"
        case .collectionFile: "文件"
        }
    }

    var symbol: String {
        switch self {
        case .taskAll: "checklist"
        case .taskToday, .ideaToday, .collectionToday: "calendar"
        case .taskTomorrow: "sunrise"
        case .taskOverdue: "exclamationmark.circle"
        case .ideaYesterday, .collectionYesterday: "clock.arrow.circlepath"
        case .taskNextSeven: "calendar.badge.clock"
        case .taskUndated: "calendar.badge.minus"
        case .taskCompleted: "checkmark.circle"
        case .memoAll: "square.and.pencil"
        case .memoWeek, .collectionWeek: "calendar.badge.clock"
        case .memoMonth, .collectionMonth: "calendar"
        case .ideaAll: "note.text"
        case .ideaUnsorted, .taskUnsorted, .collectionUnsorted: "tray"
        case .collectionAll: "books.vertical"
        case .collectionWeb: "globe"
        case .collectionImage: "photo.on.rectangle"
        case .collectionFile: "doc"
        }
    }

    var isUnsorted: Bool {
        self == .ideaUnsorted || self == .taskUnsorted || self == .collectionUnsorted
    }

    static func initial(for category: CaptureCategory) -> Self {
        switch category {
        case .task: .taskAll
        case .idea: .ideaAll
        case .memo: .memoAll
        case .collection: .collectionAll
        }
    }

    // One set of calendar boundaries per list pass. Use local calendar days
    // rather than seconds so that the ranges also cover 23- and 25-hour days.
    struct DateRanges {
        let today, tomorrow, afterTomorrow, nextSevenEnd: Date
        let yesterday, pastSevenStart, pastThirtyStart: Date

        init(now: Date, calendar: Calendar) {
            func start(_ offset: Int) -> Date {
                calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: now) ?? now)
            }
            today = calendar.startOfDay(for: now)
            tomorrow = start(1)
            afterTomorrow = start(2)
            nextSevenEnd = start(8)
            yesterday = start(-1)
            pastSevenStart = start(-6)
            pastThirtyStart = start(-29)
        }
    }

    func matches(_ record: Capture, hasTopic: Bool, dates: DateRanges) -> Bool {
        if category == .task && record.archivedTaskStatus != nil { return false }
        switch self {
        case .taskAll: return !record.completed
        case .taskCompleted: return record.completed
        case .taskUndated: return !record.completed && record.dueDate == nil
        case .taskToday: return !record.completed && record.dueDate.map { $0 < dates.tomorrow } == true
        case .taskOverdue:
            return record.kind == .task && !record.completed && record.dueDate.map { $0 < dates.today } == true
        case .taskTomorrow, .taskNextSeven:
            guard !record.completed, let due = record.dueDate else { return false }
            return due >= dates.tomorrow && due < (self == .taskTomorrow ? dates.afterTomorrow : dates.nextSevenEnd)
        case .ideaAll, .collectionAll, .memoAll: return true
        case .ideaToday, .collectionToday:
            return record.createdAt >= dates.today && record.createdAt < dates.tomorrow
        case .ideaYesterday, .collectionYesterday:
            return record.createdAt >= dates.yesterday && record.createdAt < dates.today
        case .memoWeek, .collectionWeek, .memoMonth, .collectionMonth:
            let start = self == .memoWeek || self == .collectionWeek ? dates.pastSevenStart : dates.pastThirtyStart
            return record.createdAt >= start && record.createdAt < dates.tomorrow
        case .ideaUnsorted, .taskUnsorted, .collectionUnsorted: return !hasTopic
        case .collectionWeb: return record.link != nil
        case .collectionImage, .collectionFile:
            let visual = self == .collectionImage
            if record.feishuMedia?.items.contains(where: {
                $0.transcribed != true && ($0.kind == .image || $0.kind == .video) == visual
            }) == true {
                return true
            }
            switch record.attachment {
            case .image: return visual
            case .files(let urls):
                return urls.contains {
                    let kind = AttachmentFileKind($0)
                    return (kind == .image || kind == .video) == visual
                }
            case nil: return false
            }
        }
    }
}

// Keep a dated default as well, so an older offline edit cannot revive a reset.
struct TopicAppearance: Codable, Sendable, Equatable {
    var icon = "folder"
    var color = "default"
    private var revision = Date()
    private var tie = UUID()

    init(icon: String = "folder", color: String = "default") {
        self.icon = icon
        self.color = color
    }

    var isDefault: Bool { icon == "folder" && color == "default" }

    func saved(after old: Self?) -> Self? {
        guard let old else { return isDefault ? nil : Self(icon: icon, color: color) }
        guard old.icon != icon || old.color != color else { return old }
        var next = Self(icon: icon, color: color)
        next.revision = max(next.revision, old.revision.addingTimeInterval(0.001))
        return next
    }

    func supersedes(_ old: Self?) -> Bool {
        guard let old else { return true }
        return revision == old.revision ? tie.uuidString > old.tie.uuidString : revision > old.revision
    }
}

struct InboxClassificationItem: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var smart: InboxSmartFilter? { InboxSmartFilter(rawValue: id) }
    var appearance: TopicAppearance? = nil
    var symbol: String { smart?.symbol ?? appearance?.icon ?? "folder" }
    // Dropping a record on the unfiled row clears its topic. The row itself stays pinned.
    var isFilingDestination: Bool { smart?.isUnsorted ?? true }
}

struct InboxClassificationSection: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var collapsed = false
    var items: [InboxClassificationItem]
    var isUngrouped: Bool { id.hasSuffix(".ungrouped") }

    static func ungrouped(in category: CaptureCategory, items: [InboxClassificationItem]) -> Self {
        .init(id: category.rawValue + ".ungrouped", name: "未分区", items: items)
    }
}

struct CaptureTopicAssignment: Codable, Hashable, Sendable {
    let category: CaptureCategory
    let topicID: String?
    let changedAt: Date

    // Breaking timestamp ties the same way on each device keeps offline moves convergent.
    func supersedes(_ other: Self?) -> Bool {
        guard let other else { return true }
        if changedAt != other.changedAt { return changedAt > other.changedAt }
        return (topicID ?? "") > (other.topicID ?? "")
    }
}

struct CaptureBrowseCatalog: Codable, Equatable, Sendable {
    // The optional map cell is deliberately less precise than a CLVisit.
    struct DiaryVisit: Codable, Equatable, Sendable {
        struct Cell: Codable, Equatable, Hashable, Sendable {
            let latitudeHundredths: Int
            let longitudeHundredths: Int
        }
        let place: String
        let minutes: Int
        var cell: Cell? = nil
    }
    // Visibility is a per-day preference, never a replacement for the source record.
    struct DiaryDisplay: Codable, Equatable, Sendable {
        enum Mode: String, Codable, Sendable { case show, hide, automatic }
        let target: UUID
        let mode: Mode
        var changed = Date()
    }

    struct DiaryLine: Codable, Equatable, Sendable, Identifiable {
        /// Stable UUIDv8 for the same source event, even on a clean rebuild.
        static func plannedID(_ eventID: String) -> UUID {
            let b = Array(SHA256.hash(data: Data(("neven:journal:" + eventID).utf8)))
            return UUID(uuid: (
                b[0], b[1], b[2], b[3], b[4], b[5], (b[6] & 0x0f) | 0x80, b[7],
                (b[8] & 0x3f) | 0x80, b[9], b[10], b[11], b[12], b[13], b[14], b[15]
            ))
        }


        // Match the Mac import, including all-day plans, so EventKit cannot
        // reintroduce the same day/slot/title after a removal on either device.
        static func calendarKey(day: String, minute: Int?, title: String) -> String {
            let parts = [day, String(minute ?? -1), title.lowercased()]
            return "calendar:" + SHA256.hash(data: Data(parts.joined(separator: "\n").utf8))
                .map { String(format: "%02x", $0) }.joined()
        }

        let id: UUID
        let time: String?
        let section: String
        let sentence: String
        let sources: [String]
        let supplemental: Bool
        var sourceMethods: [String: String]? = nil
        var suggestedTask: Bool? = nil
        var visit: DiaryVisit? = nil
        var display: DiaryDisplay? = nil
    }
    // A phone contributes manual additions or opted-in summaries, never a replacement day.
    struct DiaryAddition: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let day: String
        let section: String
        let minute: Int?
        let sentence: String
        var source: String? = nil
        var suggestedTask: Bool? = nil
        var visit: DiaryVisit? = nil
        // Removal has its own receipt. A previously acknowledged addition may
        // still be in an offline snapshot. Never include its text in a removal.
        var removedLine: UUID? = nil
        var display: DiaryDisplay? = nil
        static func presentation(day: String, id: UUID, mode: DiaryDisplay.Mode) -> Self {
            Self(id: UUID(), day: day, section: "", minute: nil, sentence: "",
                 display: .init(target: id, mode: mode))
        }

        static func removal(day: String, id: UUID) -> Self {
            Self(id: DiaryLine.plannedID("remove:\(day):\(id)"), day: day, section: "",
                 minute: nil, sentence: "", removedLine: id)
        }

        static func applying(_ changes: [Self], to days: [String: [DiaryLine]]) -> [String: [DiaryLine]] {
            guard !changes.isEmpty else { return days }
            var result = days
            for (day, batch) in Dictionary(grouping: changes, by: \.day) {
                let removed = Set(batch.compactMap(\.removedLine))
                var seen = removed
                let preferences = Dictionary(batch.compactMap(\.display).map { ($0.target, $0) },
                    uniquingKeysWith: { $0.changed > $1.changed ? $0 : $1 })
                let additions = batch.filter { $0.removedLine == nil && $0.display == nil }.map(\.line)
                result[day] = ((days[day] ?? []) + additions)
                    .filter { seen.insert($0.id).inserted }
                    .map { line in
                        guard let preference = preferences[line.id],
                              preference.changed >= (line.display?.changed ?? .distantPast) else { return line }
                        var updated = line
                        updated.display = preference
                        return updated
                    }
            }
            return result
        }

        var line: DiaryLine {
            let time = minute.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) }
            return DiaryLine(id: id, time: time, section: section, sentence: sentence, sources: source.map { [$0] } ?? [], supplemental: false, suggestedTask: suggestedTask, visit: visit)
        }
    }
    // Separate from diary lines: never count a source delay as a personal event.
    struct DiaryStatus: Codable, Equatable, Sendable {
        // Existing clients still see an outstanding channel. Newer clients can
        // explain the reason without putting provider diagnostics into iCloud.
        enum PendingStage: String, Codable, Sendable { case analysis, save }
        var waitingForWeChat: Bool
        var waitingForFeishu: Bool
        var latestWeChatDay: String?
        var wechatStage: PendingStage? = nil
        var feishuStage: PendingStage? = nil
        var waitingForLocal: Bool? = nil
        var waitingForFeishuCalendar: Bool? = nil
        var requiresFeishuLogin: Bool? = nil
        var incomplete: Bool { waitingForWeChat || waitingForFeishu || waitingForLocal == true || waitingForFeishuCalendar == true }

        var label: String {
            var parts = [String]()
            if waitingForLocal == true { parts.append("本机日记待生成") }
            func reason(_ stage: PendingStage?) -> String {
                switch stage {
                case .analysis: "待 AI 整理"
                case .save: "待保存"
                case nil: "待补全"
                }
            }
            if waitingForWeChat && waitingForFeishu && wechatStage == feishuStage && requiresFeishuLogin != true {
                parts.append("微信和飞书" + reason(wechatStage))
            } else {
                if waitingForWeChat { parts.append("微信" + reason(wechatStage)) }
                if waitingForFeishu && requiresFeishuLogin != true { parts.append("飞书" + reason(feishuStage)) }
            }
            if requiresFeishuLogin == true { parts.append("飞书需重新授权") }
            else if waitingForFeishuCalendar == true { parts.append("飞书日历待补全") }
            return parts.isEmpty ? "已核对，暂无可整理的记录" : parts.joined(separator: " · ")
        }

        var detail: String {
            guard waitingForWeChat, wechatStage == nil, let latestWeChatDay else { return label }
            return label + " · 微信记录截至 " + latestWeChatDay
        }

        func readingStatus(hasRecords: Bool) -> String {
            guard hasRecords && waitingForLocal == true else { return detail }
            var remaining = self
            remaining.waitingForLocal = false
            return remaining.incomplete || requiresFeishuLogin == true
                ? "部分来源待补全 · " + remaining.detail : "部分来源待补全"
        }
    }
    var calendarChoice: DiaryCalendarChoice?
    var calendarBooks: [DiaryCalendarChoice.Book]?
    var calendarIssue: String?
    var diaryStatus: [String: DiaryStatus]? = nil
    var diary: [String: [DiaryLine]]? = nil
    var diaryReceipts: Set<UUID>? = nil
    var diaryRemovals: [String: Set<UUID>]? = nil
    var sections: [String: [InboxClassificationSection]] = [:]
    var memberships: [String: [String: String]] = [:]
    var membershipDates: [String: [String: Date]]?
    var sidebarOrders: [String: SidebarOrder]?
    // Keep acknowledgements after a rename or deletion, even when a phone
    // still has an old creation request in its last published snapshot.
    var sidebarReceipts: Set<UUID>?

    // Reuse topic IDs and move stamps so delayed mobile edits still resolve.
    var unifiedNotes: Self {
        var result = mergedNotes
        for category in CaptureCategory.filingDestinations {
            let key = category.rawValue
            result.sections[key] = InboxClassificationSection.standard(result.sections[key] ?? [], category)
        }
        return result
    }

    private var mergedNotes: Self {
        var result = self
        let old = CaptureCategory.memo.rawValue, key = CaptureCategory.idea.rawValue
        var groups = result.sections[key] ?? []
        let legacy = result.sections.removeValue(forKey: old) ?? []
        guard !legacy.isEmpty || !groups.isEmpty else { return self }
        let existing = Set(groups.flatMap { $0.items.map(\.id) })
        for var group in legacy {
            group.items.removeAll { $0.smart != nil || existing.contains($0.id) }
            if group.items.isEmpty && ["memo.overview", "memo.topics"].contains(group.id) { continue }
            if let i = groups.firstIndex(where: { $0.id == group.id }) {
                groups[i].items += group.items
            } else { groups.append(group) }
        }
        result.sections[key] = groups
        let moves = result.memberships.removeValue(forKey: old) ?? [:]
        let dates = result.membershipDates?.removeValue(forKey: old) ?? [:]
        for id in Set(moves.keys).union(dates.keys) {
            let previous = result.membershipDates?[key]?[id]
            guard previous == nil || (dates[id] ?? .distantPast) >= (previous ?? .distantPast) else { continue }
            result.memberships[key, default: [:]][id] = moves[id]
            result.membershipDates?[key, default: [:]][id] = dates[id]
        }
        return result
    }

    func containsTopic(_ id: String, in category: CaptureCategory) -> Bool {
        sections[category.rawValue]?.contains { group in
            group.items.contains { $0.id == id && $0.smart == nil }
        } == true
    }

    /// A legacy membership can outlive its folder. Resolve against the same
    /// catalog as the board when opening 待分类 or validating a drop. Preserve
    /// raw sync IDs for merging, and avoid a per-row section scan in lists.
    func resolvedTopicID(for record: Capture) -> String? {
        guard let id = topicID(for: record) else { return nil }
        return containsTopic(id, in: record.category) ? id : nil
    }

    func topicID(for record: Capture) -> String? {
        let key = record.category.rawValue
        if let assignment = record.topicAssignment, assignment.category.unified == record.category,
           assignment.changedAt > (membershipDates?[key]?[record.id.uuidString] ?? .distantPast) {
            return assignment.topicID.flatMap { containsTopic($0, in: record.category) ? $0 : nil }
        }
        if let assigned = memberships[key]?[record.id.uuidString] {
            return assigned.isEmpty ? nil : assigned
        }
        guard record.category == .task, let inherited = record.inheritedTaskTopicID,
              sections[key]?.contains(where: { $0.items.contains { $0.id == inherited } }) == true
        else { return nil }
        return inherited
    }

    struct Revision: Codable, Equatable, Sendable {
        let catalog: CaptureBrowseCatalog
        let updatedAt: Date
    }
}

enum AttachmentFileKind {
    case image, audio, video, document

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff", "avif"]
    private static let audioExtensions: Set<String> = ["m4a", "m4b", "mp3", "wav", "aac", "aif", "aiff", "caf", "flac", "ogg", "opus", "amr"]
    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "avi", "webm", "mkv", "mpeg", "mpg", "3gp", "wmv"]

    static func supportsVisualPreview(_ url: URL) -> Bool {
        switch Self(url) {
        case .image, .video: true
        case .audio: false
        case .document: UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true
        }
    }

    init(_ url: URL) {
        let suffix = url.pathExtension.lowercased()
        if Self.imageExtensions.contains(suffix) { self = .image; return }
        if Self.audioExtensions.contains(suffix) { self = .audio; return }
        if Self.videoExtensions.contains(suffix) { self = .video; return }
        let type = UTType(filenameExtension: suffix)
        if type?.conforms(to: .image) == true {
            self = .image
        } else if type?.conforms(to: .audio) == true {
            self = .audio
        } else if type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true {
            self = .video
        } else {
            self = .document
        }
    }
}


// Presentation only. Keep the original attachment name in the editor, search and export.
extension Capture {
    private static let opaqueFilename = try! NSRegularExpression(
        pattern: #"(?i)^(?:[0-9a-f]{24,}|[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12})$"#)

    private var attachmentCaption: String? {
        guard case .files(let files) = attachment, let first = files.first else { return nil }
        if files.count > 1 { return "\(files.count) 个附件" }
        let stem = first.deletingPathExtension().lastPathComponent
        guard stem.utf8.count >= 24,
              Self.opaqueFilename.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)) != nil else { return nil }
        switch AttachmentFileKind(first) {
        case .image: return "图片"
        case .audio: return "音频"
        case .video: return "视频"
        case .document: return first.pathExtension.isEmpty ? "附件" : first.pathExtension.uppercased() + " 文件"
        }
    }

    func listHeading(_ raw: String) -> String {
        guard let attachment, raw == attachment.title else { return raw }
        return attachmentCaption ?? raw
    }

    func listSummary(title: String, audioDate: String? = nil, path: String? = nil) -> String? {
        let body = category == .task ? taskMarkdown ?? "" : quickMemoText ?? noteBody
        let file = attachment?.title
        if let preview = CaptureMarkdown.listPreview(in: body, excluding: title, link: link, attachmentName: file) {
            return preview
        }
        if let audioDate, audioDate != title { return audioDate }
        if let host = link?.host, host != title { return host }
        if let path, path != title { return path }
        guard let file, !file.isEmpty, file != title else { return nil }
        // The thumbnail already conveys a single unnamed image.
        if case .image = attachment { return nil }
        let caption = attachmentCaption
        if caption == "图片" || caption == title { return nil }
        return caption ?? file
    }

    func savedMessage(topic: String? = nil) -> String {
        let prefix = "已存入" + category.label
        if category == .task, let deadlineLabel { return prefix + " · " + deadlineLabel + deadlineSuffix }
        guard let topic, !topic.isEmpty else { return prefix }
        return prefix + " · " + topic
    }
}

enum QuickMemoPeriod: Hashable {
    case today, yesterday, week, recentMonth, month(Date), year(Int)

    static func containing(_ date: Date, now: Date, calendar: Calendar) -> Self {
        let start = calendar.startOfDay(for: now)
        let end = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: end, to: start).day ?? 0
        if days < 7 { return .week }
        if days < 30 { return .recentMonth }
        let year = calendar.component(.year, from: date)
        if year == calendar.component(.year, from: now), let month = calendar.dateInterval(of: .month, for: date)?.start {
            return .month(month)
        }
        return .year(year)
    }

    var title: String {
        switch self {
        case .today: "今天"
        case .yesterday: "昨天"
        case .week: "过去 7 天"
        case .recentMonth: "过去 30 天"
        case .month(let date): date.formatted(.dateTime.month(.wide).locale(Locale(identifier: "zh_CN")))
        case .year(let year): "\(year)年"
        }
    }

    struct Group: Identifiable {
        var id: QuickMemoPeriod { period }
        let period: QuickMemoPeriod
        var records: [Capture]
    }

    static func groups(_ records: [Capture], now: Date = Date(), calendar: Calendar = .current,
                       separatesToday: Bool = false, separatesYesterday: Bool = false) -> [Group] {
        let ordered = records.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt
        }
        guard !ordered.isEmpty else { return [] }
        let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
        var result: [Group] = []
        // Input is newest first. Once an older month/year is identified, all
        // records down to its lower boundary belong to that same group.
        var olderStart: Date?
        for record in ordered {
            let date = record.createdAt
            let period: Self
            if let olderStart, date >= olderStart {
                result[result.count - 1].records.append(record)
                continue
            } else if separatesToday && date >= dates.today && date < dates.tomorrow {
                period = .today
            } else if separatesYesterday && date >= dates.yesterday && date < dates.today {
                period = .yesterday
            } else if date >= dates.pastSevenStart {
                period = .week
            } else if date >= dates.pastThirtyStart {
                period = .recentMonth
            } else {
                period = containing(date, now: now, calendar: calendar)
                switch period {
                case .month(let start): olderStart = start
                case .year: olderStart = calendar.dateInterval(of: .year, for: date)?.start
                default: olderStart = nil
                }
            }
            if result.last?.period == period {
                result[result.count - 1].records.append(record)
            } else {
                result.append(Group(period: period, records: [record]))
            }
        }
        return result
    }
}

enum HistoryWindow: String, CaseIterable {
    case all = "全部日记", today = "今天", yesterday = "昨天", week = "过去 7 天", month = "过去 30 天"
    func contains(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        if self == .all { return true }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? -1
        switch self {
        case .all: return true
        case .today: return days == 0
        case .yesterday: return days == 1
        case .week: return (0..<7).contains(days)
        case .month: return (0..<30).contains(days)
        }
    }
    static func groups(_ keys: [String], window: Self, now: Date, calendar: Calendar) -> [DayGroup] {
        var output: [DayGroup] = []
        for key in keys.sorted(by: >) {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                  window.contains(date, now: now, calendar: calendar) else { continue }
            let period: QuickMemoPeriod = calendar.isDate(date, inSameDayAs: now) ? .today :
                (Self.yesterday.contains(date, now: now, calendar: calendar) ? .yesterday : .containing(date, now: now, calendar: calendar))
            if output.last?.id != period { output.append(DayGroup(id: period, days: [])) }
            output[output.count - 1].days.append(key)
        }
        return output
    }
    struct DayGroup: Identifiable {
        let id: QuickMemoPeriod
        var days: [String]
    }
}

extension InboxClassificationSection {
    static func standard(_ original: [Self], _ category: CaptureCategory) -> [Self] {
        var sections = original.filter { !$0.isUnfiledSection }
        let filters = InboxSmartFilter.allCases.filter { $0.category == category }
        let types: [InboxSmartFilter] = [.collectionWeb, .collectionImage, .collectionFile]
        for i in sections.indices { sections[i].items.removeAll { $0.smart?.category == category } }
        sections.removeAll { $0.isUngrouped && $0.items.isEmpty }
        func insert(_ suffix: String, _ title: String, _ filters: [InboxSmartFilter], at index: Int) {
            let id = category.rawValue + suffix
            var group = Self(id: id, name: title, items: [])
            let position = sections.firstIndex(where: { $0.id == id })
            if let i = position { group = sections.remove(at: i) }
            let old = original.first { $0.id == id }?.items.compactMap(\.smart).filter { filters.contains($0) } ?? []
            let ordered = Set(old).count == old.count ? old + filters.filter { !old.contains($0) } : filters
            group.items.insert(contentsOf: ordered.map { InboxClassificationItem(id: $0.rawValue, name: $0.title) }, at: 0)
            sections.insert(group, at: suffix == ".overview" ? 0 : max(1, position ?? index))
        }
        insert(".overview", "速览", filters.filter { !$0.isUnsorted && !types.contains($0) }, at: 0)
        if category == .collection { insert(".types", "类型", types, at: 1) }

        // Keep the filter ID for saved selections, but never inherit the old
        // parent, its collapsed state, or a stale position from another device.
        if let filter = filters.first(where: \.isUnsorted) {
            let row = InboxClassificationItem(id: filter.rawValue, name: filter.title)
            sections.insert(Self(id: category.rawValue + ".unfiled", name: filter.title, items: [row]), at: 1)
            if sections.allSatisfy({ $0.reserved || $0.id == "task.importedHistory" }) {
                let group = Self(id: category.rawValue + ".topics", name: category == .idea ? "我的主题" : "我的分类", items: [])
                sections.insert(group, at: sections.firstIndex { !$0.reserved } ?? sections.endIndex)
            }
        }
        return sections
    }
}

enum RecordTimeGroup: String, CaseIterable, Identifiable {
    case recent, overdue, today, tomorrow, upcoming, later, undated, completed, archived
    case completedToday, completedYesterday, completedWeek, completedEarlier

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: "最近记录"
        case .overdue: "已逾期"
        case .today: "今天"
        case .tomorrow: "明天"
        case .upcoming: "未来 7 天"
        case .later: "更远"
        case .undated: "无日期"
        case .completed: "已完成"
        case .archived: "迁移历史"
        case .completedToday: "今天"
        case .completedYesterday: "昨天"
        case .completedWeek: "过去 7 天"
        case .completedEarlier: "更早"
        }
    }

    // The completion overview can be used on its own or alongside a project.
    static func showsCompletionHistory(_ category: CaptureCategory?, selection: String?, time: InboxSmartFilter?) -> Bool {
        category == .task && (time?.rawValue ?? selection) == InboxSmartFilter.taskCompleted.rawValue
    }

    static func newestCompletionFirst(_ lhs: Capture, _ rhs: Capture) -> Bool {
        let left = lhs.taskCompletedAt ?? lhs.updatedAt
        let right = rhs.taskCompletedAt ?? rhs.updatedAt
        return left == right ? lhs.id.uuidString < rhs.id.uuidString : left > right
    }

    static func task(_ record: Capture, dates: InboxSmartFilter.DateRanges, completionHistory: Bool = false) -> Self {
        if record.archivedTaskStatus != nil { return .archived }
        if record.completed {
            guard completionHistory else { return .completed }
            let completed = record.taskCompletedAt ?? record.updatedAt
            if completed >= dates.today { return .completedToday }
            if completed >= dates.yesterday { return .completedYesterday }
            if completed >= dates.pastSevenStart { return .completedWeek }
            return .completedEarlier
        }
        guard let due = record.dueDate else { return .undated }
        if due < dates.today { return .overdue }
        if due < dates.tomorrow { return .today }
        if due < dates.afterTomorrow { return .tomorrow }
        return due < dates.nextSevenEnd ? .upcoming : .later
    }
}

extension HistoryWindow {
    var glyphFilter: InboxSmartFilter {
        switch self {
        case .all: .ideaAll
        case .today: .ideaToday
        case .yesterday: .ideaYesterday
        case .week: .memoWeek
        case .month: .memoMonth
        }
    }
}

extension InboxSmartFilter {
    static func timeOptions(for category: CaptureCategory, selection: String?) -> [Self] {
        if let smart = selection.flatMap(Self.init(rawValue:)) {
            switch smart {
            case .collectionFile, .collectionImage, .collectionWeb, .ideaUnsorted, .taskUnsorted, .collectionUnsorted: break
            default: return []
            }
        }
        switch category {
        case .task: return [.taskToday, .taskTomorrow, .taskNextSeven, .taskOverdue, .taskUndated, .taskCompleted]
        case .idea, .memo: return [.ideaToday, .ideaYesterday, .memoWeek, .memoMonth]
        case .collection: return [.collectionToday, .collectionYesterday, .collectionWeek, .collectionMonth]
        }
    }
}

/// The sidebar stores a standalone overview as the selection. A narrower scope
/// stores the folder (or bookmark type) as the selection and its time separately.
/// Both title pickers work on the same pair regardless of which row changed first.
struct BrowseFilterSelection: Equatable {
    let category: CaptureCategory
    private(set) var overview: InboxSmartFilter?
    private(set) var topicID: String?

    init(category: CaptureCategory, selection: String?, time: InboxSmartFilter?) {
        self.category = category
        let options = InboxSmartFilter.timeOptions(for: category, selection: nil)
        if let smart = selection.flatMap(InboxSmartFilter.init(rawValue:)), options.contains(smart) {
            overview = smart
            return
        }
        if let selection, selection != "module.all" {
            let smart = InboxSmartFilter(rawValue: selection)
            if smart == nil || (smart?.category == category && smart != .initial(for: category)) {
                topicID = selection
            }
        }
        if topicID != nil, let time, options.contains(time) { overview = time }
    }

    var selection: String { topicID ?? (overview ?? .initial(for: category)).rawValue }
    var time: InboxSmartFilter? { topicID == nil ? nil : overview }

    func choosingOverview(_ value: InboxSmartFilter?) -> Self {
        var next = self
        next.overview = value.flatMap { InboxSmartFilter.timeOptions(for: category, selection: nil).contains($0) ? $0 : nil }
        return next
    }

    func choosingTopic(_ id: String?) -> Self {
        Self(category: category, selection: id, time: nil).choosingOverview(overview)
    }

    func title(in sections: [InboxClassificationSection]) -> String {
        let topic = topicID.flatMap { id in sections.lazy.flatMap(\.items).first { $0.id == id }?.name }
        if let topic, let overview { return overview.title + " · " + topic }
        return topic ?? overview?.title ?? InboxSmartFilter.initial(for: category).title
    }
}

extension InboxClassificationSection {
    var isOverview: Bool { id.hasSuffix(".overview") }
    var isUnfiledSection: Bool { id.hasSuffix(".unfiled") }
    var isHeaderless: Bool { isUngrouped || isUnfiledSection }
    var isPinned: Bool { isOverview || isUnfiledSection }
    var reserved: Bool { isPinned || id == "collection.types" }
}

// A phone sends only the objects it created. Never replace a Mac section
// (which may have been renamed, rearranged or deleted) with a cached copy.
struct SidebarAddition: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let category: CaptureCategory
    let name: String
    let sectionID: String? // nil creates a section, otherwise creates a topic
    private var appearance: TopicAppearance?
    private var styleTarget: String?

    init(styling topic: String, in category: CaptureCategory, appearance: TopicAppearance) {
        id = UUID()
        self.category = category
        name = "" // Older peers skip this operation rather than inserting a new row.
        sectionID = nil
        styleTarget = topic
        self.appearance = appearance
    }

    enum Issue: LocalizedError {
        case empty, duplicateSection, duplicateTopic, missingSection, invalidCategory

        var errorDescription: String? {
            switch self {
            case .empty: "请输入名称。"
            case .duplicateSection: "已有同名分区，请换个名称。"
            case .duplicateTopic: "已有同名分类，请换个名称。"
            case .missingSection: "分区已变更，请重新选择。"
            case .invalidCategory: "当前页面不支持添加分类。"
            }
        }
    }

    init(_ title: String, in category: CaptureCategory, sectionID: String?,
         groups: [InboxClassificationSection], appearance: TopicAppearance? = nil) throws {
        guard CaptureCategory.filingDestinations.contains(category) else { throw Issue.invalidCategory }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Issue.empty }
        if let sectionID {
            guard groups.contains(where: { $0.id == sectionID && !$0.reserved }) ||
                  (groups.allSatisfy(\.reserved) && sectionID == category.rawValue + ".topics")
            else { throw Issue.missingSection }
            guard !groups.contains(where: { $0.items.contains { $0.name.caseInsensitiveCompare(title) == .orderedSame } })
            else { throw Issue.duplicateTopic }
        } else if groups.contains(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame }) {
            throw Issue.duplicateSection
        }
        self.id = UUID()
        self.category = category
        self.name = title
        self.sectionID = sectionID
        self.appearance = sectionID == nil ? nil : appearance
    }

    static func apply(_ entries: [Self], to sections: inout [String: [InboxClassificationSection]]) {
        // A parent and its children may arrive together in any order.
        for entry in entries where entry.styleTarget == nil && entry.sectionID == nil {
            entry.insert(into: &sections[entry.category.rawValue, default: []])
        }
        for entry in entries where entry.styleTarget == nil && entry.sectionID != nil {
            entry.insert(into: &sections[entry.category.rawValue, default: []])
        }
        // Style changes may precede creation in the transport. Never recreate a deleted topic.
        for entry in entries {
            guard let target = entry.styleTarget, let look = entry.appearance,
                  CaptureCategory.filingDestinations.contains(entry.category) else { continue }
            let key = entry.category.rawValue
            guard let i = sections[key]?.firstIndex(where: { $0.items.contains { $0.id == target } }),
                  let j = sections[key]?[i].items.firstIndex(where: { $0.id == target && $0.smart == nil }),
                  look.supersedes(sections[key]?[i].items[j].appearance) else { continue }
            sections[key]?[i].items[j].appearance = look
        }
    }

    private func insert(into groups: inout [InboxClassificationSection]) {
        let key = id.uuidString
        guard CaptureCategory.filingDestinations.contains(category),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !groups.contains(where: { $0.id == key || $0.items.contains { $0.id == key } }) else { return }
        guard let sectionID else {
            groups.append(.init(id: key, name: name, items: []))
            return
        }
        let item = InboxClassificationItem(id: key, name: name, appearance: appearance)
        if let index = groups.firstIndex(where: { $0.id == sectionID && !$0.reserved }) {
            groups[index].items.append(item)
            groups[index].collapsed = false
        } else if sectionID == category.rawValue + ".topics" && groups.allSatisfy(\.reserved) {
            groups.append(.init(id: sectionID, name: category == .idea ? "我的主题" : "我的分类", items: [item]))
        } else if let index = groups.firstIndex(where: \.isUngrouped) {
            groups[index].items.append(item)
        } else {
            // Preserve the new topic if the user removed its parent on Mac while offline.
            groups.append(.ungrouped(in: category, items: [item]))
        }
    }
}

// Ordering carries IDs only, so a drag cannot re-create a removed row.
struct SidebarOrder: Codable, Equatable, Sendable {
    let changed: Date
    let token: UUID
    let sections: [String]
    let items: [String: [String]]

    init(_ groups: [InboxClassificationSection], after previous: SidebarOrder? = nil) {
        changed = max(Date(), (previous?.changed ?? .distantPast).addingTimeInterval(0.001))
        token = UUID()
        sections = groups.map(\.id)
        items = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.items.map(\.id)) })
    }

    func newer(than prior: Self?) -> Bool {
        guard let prior else { return true }
        return changed == prior.changed ? token.uuidString > prior.token.uuidString : changed > prior.changed
    }

    func applying(to groups: [InboxClassificationSection]) -> [InboxClassificationSection] {
        let known = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a,_ in a })
        var remaining = Dictionary(groups.flatMap { group in group.items.map { ($0.id, (group.id, $0)) } },
                                   uniquingKeysWith: { a,_ in a })
        var used = Set<String>()
        var result = (groups.filter(\.isPinned).map(\.id) + sections + groups.map(\.id)).compactMap { id -> InboxClassificationSection? in
            guard var group = known[id], used.insert(id).inserted else { return nil }
            group.items = (items[id] ?? []).compactMap { key in
                guard let (origin, item) = remaining[key],
                      origin == id || (item.smart == nil && !group.reserved) else { return nil }
                remaining[key] = nil
                return item
            }
            return group
        }
        for i in result.indices {
            let id = result[i].id
            result[i].items += known[id]?.items.filter { remaining[$0.id] != nil } ?? []
        }
        return result.filter { !$0.isUngrouped || !$0.items.isEmpty }
    }

    static func move(_ id: String, section: String?, before target: String?,
                     in groups: inout [InboxClassificationSection]) -> Bool {
        guard id != target else { return false }
        var next = groups
        if let section {
            guard let from = next.firstIndex(where: { $0.items.contains { $0.id == id } }),
                  let row = next[from].items.firstIndex(where: { $0.id == id }),
                  let to = next.firstIndex(where: { $0.id == section }),
                  !next[from].isUnfiledSection,
                  from == to || (next[from].items[row].smart == nil && !next[to].reserved) else { return false }
            let item = next[from].items.remove(at: row)
            let index = next[to].items.firstIndex { $0.id == target }
            guard target == nil || index != nil else { return false }
            next[to].items.insert(item, at: index ?? next[to].items.count)
            next[to].collapsed = false
            if next[from].isUngrouped && next[from].items.isEmpty { next.remove(at: from) }
        } else {
            guard let from = next.firstIndex(where: { $0.id == id && !$0.isPinned && !$0.isUngrouped }) else { return false }
            let section = next.remove(at: from)
            let index = next.firstIndex { $0.id == target && !$0.isPinned }
            guard target == nil || index != nil else { return false }
            next.insert(section, at: index ?? next.count)
        }
        guard next != groups else { return false }
        groups = next
        return true
    }
}

extension CaptureBrowseCatalog {
    mutating func mergeOrders(_ incoming: [String: SidebarOrder]) {
        for (key, order) in incoming where order.newer(than: sidebarOrders?[key]) {
            guard let groups = sections[key] else { continue }
            sections[key] = order.applying(to: groups)
            if sidebarOrders == nil { sidebarOrders = [:] }
            sidebarOrders?[key] = order
        }
    }
}

/// Only the choice and list of readable calendars travel in the paired folder.
/// Apple calendar identifiers and both providers' credentials remain local.
struct DiaryCalendarChoice: Codable, Equatable, Sendable {
    enum Provider: String, Codable, CaseIterable, Sendable {
        case off = "关闭", feishu = "飞书日历", apple = "苹果日历"
    }
    struct Book: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        static let primary = Self(id: "primary", name: "我的主日历")
    }
    var provider: Provider
    var ids = ["primary"]
    var changed = Date()

    var valid: Bool {
        !ids.isEmpty && ids.count <= 128 && Set(ids).count == ids.count &&
        ids.allSatisfy { !$0.isEmpty && $0.count <= 256 && !$0.contains("..") &&
            $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || [45,46,64,95].contains($0) } }
    }
    func choosing(_ provider: Provider, ids: [String]? = nil) -> Self {
        .init(provider: provider, ids: ids ?? self.ids, changed: max(Date(), changed.addingTimeInterval(0.001)))
    }
    func toggling(_ id: String) -> Self {
        let next = ids.contains(id) ? ids.filter { $0 != id } : ids + [id]
        return next.isEmpty ? self : choosing(.feishu, ids: next.sorted())
    }
    func newer(than prior: Self?) -> Bool {
        valid && changed <= Date().addingTimeInterval(300) && (prior == nil || changed > prior!.changed)
    }
    static let key = "journal.calendar.selection.v1"
    static func saved(_ defaults: UserDefaults) -> Self? {
        guard let data = defaults.data(forKey: key), let c = try? JSONDecoder().decode(Self.self, from: data), c.valid else { return nil }
        return c
    }
}

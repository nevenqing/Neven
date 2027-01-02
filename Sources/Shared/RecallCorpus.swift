import Foundation

extension RecallSource.Kind {
    init(_ category: CaptureCategory) {
        switch category {
        case .idea, .memo: self = .note
        case .task: self = .task
        case .collection: self = .bookmark
        }
    }
}

struct RecallCorpus: Sendable {
    struct StoreVersion: Sendable {
        weak var store: CaptureStore?
        let revision: UInt64
    }

    let records: [Capture]
    let catalog: CaptureBrowseCatalog
    let pending: [CaptureBrowseCatalog.DiaryAddition]
    var focus: RecallFocus = .init()
    private(set) var version: StoreVersion?

    fileprivate func includesDiary(in scope: RecallScope) -> Bool {
        switch scope {
        case .all: true
        case .kind(let kind): kind == .diary
        case .page, .selection: focus.kind == .diary
        }
    }

    func sources(now: Date = Date(), calendar: Calendar = .current, scope: RecallScope = .all) -> [RecallSource] {
        prepare(now: now, calendar: calendar, scope: scope) { _, _, _ in nil }
    }

    fileprivate func prepare(now: Date, calendar: Calendar, scope: RecallScope,
                             reuse: (Capture, RecallSource.Kind, String) -> RecallSource?) -> [RecallSource] {
        let dates = InboxSmartFilter.DateRanges(now: now, calendar: calendar)
        // Formatting every timestamp separately is costly for a large first query.
        // Group by local calendar components, even on days with a time-zone transition.
        struct Day: Hashable {
            let year, month, day: Int
        }
        var labels = [Day: String]()
        func day(_ date: Date) -> String {
            let d = calendar.dateComponents([.year, .month, .day], from: date)
            let key = Day(year: d.year ?? 0, month: d.month ?? 0, day: d.day ?? 0)
            if let existing = labels[key] { return existing }
            let value = String(format: "%04d-%02d-%02d", key.year, key.month, key.day)
            if labels.count < 4096 { labels[key] = value }
            return value
        }
        let names = Dictionary(catalog.sections.values.flatMap { $0 }.flatMap { section in
            section.items.map { ($0.id, section.name + " / " + $0.name) }
        }, uniquingKeysWith: { a, _ in a })
        var result = [RecallSource]()
        if scope == .all {
            let lines = catalog.diary?.values.reduce(0) { $0 + $1.count } ?? 0
            result.reserveCapacity(records.count + lines + pending.count)
        }
        for record in records where record.archivedTaskStatus == nil {
            if Task.isCancelled { return [] }
            let kind = RecallSource.Kind(record.category)
            // Reject unrelated records before parsing Markdown or formatting dates.
            guard scope.includes(record.id, kind: kind, in: focus) else { continue }
            let topic = catalog.topicID(for: record).flatMap { names[$0] } ?? ""
            if let existing = reuse(record, kind, topic) {
                result.append(existing)
                continue
            }
            let text: String
            switch record.category {
            case .idea, .memo:
                text = record.unifiedNoteText
            case .collection:
                text = [record.noteTitle ?? record.text, record.collectionNote, record.noteMarkdown, record.link?.host]
                    .compactMap { $0 }.joined(separator: "\n")
            case .task:
                text = [record.taskDisplayTitle, record.taskMarkdown ?? ""].joined(separator: "\n")
            }
            let parts = text.split(maxSplits: 1, whereSeparator: \.isNewline)
            let first = parts.first.map(String.init) ?? "无标题"
            let boundary = first.index(first.startIndex, offsetBy: 100, limitedBy: first.endIndex) ?? first.endIndex
            let title = boundary == first.endIndex ? first : String(first[..<boundary])
            let body = String(first[boundary...]) + (parts.count > 1 ? "\n" + parts[1] : "")
            let isTask = kind == .task
            let due = isTask ? record.dueDate.map(day) : nil
            let completed = isTask && record.completed ? record.taskCompletedAt.map(day) : nil
            let created = day(record.createdAt)
            let time = due == nil ? "" : record.deadlineSuffix
            let status: String
            if kind != .task { status = "" }
            else if record.completed { status = "已完成" }
            else if let due { status = "未完成 · 截止 " + due + time }
            else { status = "未完成 · 无截止日期" }
            result.append(.init(id: record.id, kind: kind, day: completed ?? due ?? created,
                                title: title, detail: body,
                                topic: topic,
                                status: status, revision: record.updatedAt, done: record.completed,
                                dueDay: due, dueTime: time, createdDay: created, completedDay: completed,
                                overdue: isTask && InboxSmartFilter.taskOverdue.matches(record, hasTopic: false, dates: dates)))
        }
        guard includesDiary(in: scope) else { return result }
        let days = CaptureBrowseCatalog.DiaryAddition.applying(pending, to: catalog.diary ?? [:])
        for (day, lines) in days {
            for line in lines where !line.sentence.isEmpty {
                if Task.isCancelled { return [] }
                guard scope.includes(line.id, kind: .diary, in: focus) else { continue }
                let info = ([line.section, line.time ?? ""] + line.sources).filter { !$0.isEmpty }.joined(separator: " · ")
                result.append(.init(id: line.id, kind: .diary, day: day, title: String(line.sentence.prefix(100)),
                                    detail: String(line.sentence.dropFirst(100)), topic: info, status: "", revision: nil, done: false))
            }
        }
        return result
    }

    func stillIncludes(_ source: RecallSource, in scope: RecallScope) -> Bool {
        (source.kind != .diary || includesDiary(in: scope)) &&
            scope.includes(source.id, kind: source.kind, in: focus) && stillContains(source)
    }

    func stillContains(_ source: RecallSource) -> Bool {
        if source.kind == .diary {
            guard !pending.contains(where: { $0.day == source.day && $0.removedLine == source.id }) else { return false }
            let current = catalog.diary?[source.day]?.first { $0.id == source.id }
                ?? pending.first { $0.day == source.day && $0.id == source.id }?.line
            return current?.sentence == source.title + source.detail
        }
        return records.contains { $0.id == source.id && $0.updatedAt == source.revision &&
            $0.archivedTaskStatus == nil && RecallSource.Kind($0.category) == source.kind }
    }
}

extension RecallCorpus {
    @MainActor
    init(store: CaptureStore, catalog: CaptureBrowseCatalog, pending: [CaptureBrowseCatalog.DiaryAddition], focus: RecallFocus) {
        self.init(records: store.records, catalog: catalog, pending: pending, focus: focus,
                  version: .init(store: store, revision: store.recordsRevision))
    }
}

/// One evictable, immutable snapshot shared by overlapping searches.
final class RecallSourceCache: @unchecked Sendable {
    // Match the inputs to the expensive title, Markdown and deadline parsing.
    // An edit can leave updatedAt unchanged. Keep no attachment bytes or full
    // store array, which would force copy-on-write during the next edit.
    private struct Input: Equatable {
        enum Content: Equatable {
            case task(String, String?, Date?, Bool?, CaptureDeadlinePrecision?, Date?)
            case memo(String)
            case note(String, String?, String?, URL?)
            case bookmark(String, String?, String?, URL?)
        }
        let created: Date
        let content: Content

        init?(_ record: Capture) {
            created = record.createdAt
            switch record.category {
            case .task:
                guard record.attachment == nil else { return nil }
                content = .task(record.text, record.taskMarkdown, record.dueDate, record.dueDateIsManual,
                                record.manualPrecision, record.taskCompletedAt)
            case .idea, .memo:
                if let memo = record.quickMemoText {
                    content = .memo(memo)
                } else {
                    // Unusual legacy notes assemble text from attachments or
                    // other fields. Rebuild those on a revision change.
                    guard record.attachment == nil, record.feishuMedia == nil,
                          record.noteMarkdown != nil || (record.taskMarkdown == nil && record.collectionNote == nil)
                    else { return nil }
                    let legacy = record.noteTitle == nil || record.noteMarkdown == nil ? record.text : ""
                    content = .note(legacy, record.noteTitle, record.noteMarkdown, record.link)
                }
            case .collection:
                content = .bookmark(record.noteTitle ?? record.text, record.collectionNote, record.noteMarkdown, record.link)
            }
        }
    }

    private final class Entry {
        let version: RecallCorpus.StoreVersion?
        let records: [Capture]?
        let catalog: CaptureBrowseCatalog
        let pending: [CaptureBrowseCatalog.DiaryAddition]
        let calendar: Calendar
        let today: Date
        let scope: RecallScope
        let focus: RecallFocus
        let sources: [RecallSource]
        let inputs: [Input?]

        init(_ data: RecallCorpus, calendar: Calendar, today: Date, scope: RecallScope,
             sources: [RecallSource], inputs: [Input?]) {
            version = data.version
            // A live store invalidates on every replacement. Do not pin the
            // original records or attachments across turns. For standalone
            // snapshots compare full values, since filing can leave updatedAt unchanged.
            records = data.version == nil ? data.records : nil
            let diary = data.includesDiary(in: scope)
            catalog = CaptureBrowseCatalog(diary: diary ? data.catalog.diary : nil, sections: data.catalog.sections,
                                           memberships: data.catalog.memberships, membershipDates: data.catalog.membershipDates)
            pending = diary ? data.pending : []
            self.calendar = calendar
            self.today = today
            self.scope = scope
            focus = scope == .page || scope == .selection ? data.focus : .init()
            self.sources = sources
            self.inputs = inputs
        }

        func compatible(with data: RecallCorpus, calendar: Calendar, today: Date) -> Bool {
            guard self.calendar == calendar, self.today == today else { return false }
            if let version {
                guard let store = version.store else { return false }
                return store === data.version?.store
            }
            return data.version == nil
        }

        func covers(_ data: RecallCorpus, scope requested: RecallScope) -> Bool {
            if let version {
                guard version.revision == data.version?.revision else { return false }
            } else if records != data.records { return false }
            guard catalog.sections == data.catalog.sections, catalog.memberships == data.catalog.memberships,
                  catalog.membershipDates == data.catalog.membershipDates else { return false }
            if data.includesDiary(in: requested), catalog.diary != data.catalog.diary || pending != data.pending { return false }
            switch scope {
            case .all: return true
            case .kind(let kind):
                return requested == scope || ((requested == .page || requested == .selection) && data.focus.kind == kind)
            case .page, .selection:
                guard requested == scope || (scope == .page && requested == .selection) else { return false }
                return focus.kind == data.focus.kind && focus.ids == data.focus.ids &&
                    (scope != .selection || focus.selectedID == data.focus.selectedID)
            }
        }
    }

    private let last = NSCache<NSString, Entry>()
    private let byteLimit: Int

    init(byteLimit: Int = 64 * 1024 * 1024) {
        self.byteLimit = byteLimit
    }

    func clear() {
        last.removeAllObjects()
    }

    func sources(for data: RecallCorpus, now: Date = Date(), calendar: Calendar = .current,
                 scope: RecallScope = .all) -> [RecallSource] {
        guard !Task.isCancelled else { return [] }
        let today = calendar.startOfDay(for: now)
        let previous = last.object(forKey: "sources").flatMap {
            $0.compatible(with: data, calendar: calendar, today: today) ? $0 : nil
        }
        if let entry = previous, entry.covers(data, scope: scope) {
            if entry.scope == scope { return entry.sources }
            // A wider scope was explicitly requested earlier. Narrow it again
            // using the current page and selection before returning results.
            let diary = data.includesDiary(in: scope)
            var subset = [RecallSource]()
            for source in entry.sources {
                if Task.isCancelled { return [] }
                if scope == .selection && source.id != data.focus.selectedID { continue }
                if source.kind == .diary && !diary { continue }
                if scope.includes(source.id, kind: source.kind, in: data.focus) { subset.append(source) }
            }
            return subset
        }
        // Only build the lookup table on a miss. The ordered input array
        // corresponds to the records prefix, before any diary lines.
        var positions = [UUID: Int]()
        if let previous {
            positions.reserveCapacity(previous.inputs.count)
            for index in previous.inputs.indices where previous.inputs[index] != nil {
                if Task.isCancelled { return [] }
                positions[previous.sources[index].id] = index
            }
        }
        var inputs = [Input?]()
        if scope == .all { inputs.reserveCapacity(data.records.count) }
        let sources = data.prepare(now: now, calendar: calendar, scope: scope) { record, kind, topic in
            let input = Input(record)
            inputs.append(input)
            guard let input, let previous, let index = positions[record.id], previous.inputs[index] == input else { return nil }
            let old = previous.sources[index]
            guard old.kind == kind, old.revision == record.updatedAt, old.done == record.completed, old.topic == topic
            else { return nil }
            return old
        }
        guard !Task.isCancelled else { return [] }
        // Do not retain oversized libraries between turns. This budget covers
        // the derived rows and their text, excluding shared catalog storage.
        var cost = sources.capacity * MemoryLayout<RecallSource>.stride + inputs.capacity * MemoryLayout<Input?>.stride
        guard cost <= byteLimit else { clear(); return sources }
        for source in sources {
            cost += source.title.utf8.count + source.detail.utf8.count + source.topic.utf8.count + source.status.utf8.count
            if cost > byteLimit { clear(); return sources }
        }
        guard !Task.isCancelled else { return [] }
        let entry = Entry(data, calendar: calendar, today: today, scope: scope, sources: sources, inputs: inputs)
        last.setObject(entry, forKey: "sources", cost: cost)
        return sources
    }
}

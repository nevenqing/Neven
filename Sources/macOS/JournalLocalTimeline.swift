import Foundation

/// Only read a short title. Never open an attachment or use a deadline as proof of completion.
private enum LocalTimeline {
    struct Entry {
        let record: Capture
        let date: Date
        let item: JournalItem
        let key: String
    }

    static func entries(_ records: [Capture], day: Date, enabled: Set<DiaryActivity>) async throws -> [Entry] {
        guard let interval = DiaryBrowser.calendar.dateInterval(of: .day, for: day) else { throw CocoaError(.fileReadUnknown) }
        var entries: [Entry] = []
        for record in records {
            try Task.checkCancellation()
            guard record.archivedTaskStatus == nil, record.origin != .migration, record.origin != .flomo else { continue }
            guard interval.contains(record.createdAt) ||
                    (record.taskCompletedAt.map { interval.contains($0) } ?? false) else { continue }
            func add(_ kind: DiaryActivity, _ date: Date, _ action: String, _ subject: @autoclosure () -> String) {
                guard enabled.contains(kind), date >= interval.start, date < interval.end else { return }
                let head = String(subject().prefix(512)).trimmingCharacters(in: .whitespacesAndNewlines)
                var title = CaptureMarkdown.titleAndBody(head)?.title ?? head
                if title.hasPrefix("https://") || title.hasPrefix("http://") {
                    title = URL(string: title)?.host ?? "链接"
                }
                if title.isEmpty { title = record.attachment == nil ? "未命名记录" : "附件" }
                if title.count > 80 { title = String(title.prefix(79)) + "…" }
                let text = "\(action)「\(title)」"
                let minute = DiaryActivity.minute(date)
                let source = JournalEvidence(source: .init(rawValue: kind.rawValue), title: record.category.label,
                                             text: text, links: [], context: kind == .watch ? "Apple Watch" : nil,
                                             eventMinute: minute, localOnly: true)
                let section: JournalSection = record.origin?.source == "feishu" || title.hasPrefix("【工作】") ? .work : .life
                // A watch take can result in a task. Capture and completion are separate facts.
                let prefix: String
                if kind == .createdTask { prefix = "created-task:" }
                else { prefix = kind == .watch && record.category == .task ? "watch-task:" : "capture:" }
                let key = prefix + record.id.uuidString
                let item = JournalItem(id: JournalItem.plannedID(key), section: section, text: text, evidence: [source], minuteOfDay: minute)
                entries.append(Entry(record: record, date: date, item: item, key: key))
            }
            if record.origin == .watchVoice {
                add(.watch, record.createdAt, "用手表记录",
                    record.quickMemoText ?? record.originalTaskInput ?? record.originalTranscript ?? record.text)
            }
            switch record.category {
            case .task:
                // A watch task already has its original capture. Legacy completions
                // without timestamps cannot establish the original task lifecycle.
                if record.origin != .watchVoice && record.origin != .recurrence && (!record.completed || record.taskCompletedAt != nil) {
                    add(.createdTask, record.createdAt, "新建任务", record.taskDisplayTitle)
                }
                if record.completed, let date = record.taskCompletedAt {
                    add(.task, date, "完成任务", record.taskDisplayTitle)
                }
            case .idea, .memo:
                if record.origin != .watchVoice {
                    add(.note, record.createdAt, "记下笔记",
                        record.quickMemoText ?? record.noteTitle ?? record.capturedNoteTitle ?? record.noteBody)
                }
            case .collection:
                if record.origin != .watchVoice {
                    add(.bookmark, record.createdAt, "收藏", record.noteTitle ?? record.capturedNoteTitle ?? record.link?.host ?? "")
                }
            }
        }
        return entries.sorted { ($0.date, $0.key) < ($1.date, $1.key) }
    }
}

extension JournalDocumentStore {
    /// Uses the actual timeline rules, without opening chats, reading calendars or writing a page.
    func previewCaptures(on day: Date, enabled: Set<DiaryActivity>) async throws -> [JournalItem] {
        guard let records = localRecords?() else { throw IdeaSortFailure("本机记录尚未就绪，请稍后重试。") }
        let entries = try await LocalTimeline.entries(records, day: day, enabled: enabled)
        try Task.checkCancellation()
        let page = days[DiaryBrowser.key(day)]
        var seen = Set<String>()
        let existing = Dictionary((page?.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let items: [JournalItem] = entries.compactMap { entry in
            guard seen.insert(entry.key).inserted else { return nil }
            // A deleted/edited entry must not reappear with its original wording in the preview.
            if let page, page.seenEvidence.contains(entry.key) {
                return existing[entry.item.id]
            }
            var item = entry.item
            if let section = localSection?(entry.record) { item.section = section }
            return item
        }
        return JournalItem.chronological(items)
    }

    func importLocalTimeline(day: String, enabled: Set<DiaryActivity> = Set(DiaryActivity.allCases),
                             plans: [JournalCalendarPlan] = [], live: Bool = false, replaceCalendar: Bool = false, authorized: () -> Bool = { true }) async throws {
        guard let date = DiaryBrowser.date(day), let records = localRecords?() else {
            throw IdeaSortFailure("本机记录尚未就绪。")
        }
        let entries = try await LocalTimeline.entries(records, day: date, enabled: enabled)
        try Task.checkCancellation()
        guard authorized() else { throw CancellationError() }
        if entries.isEmpty && plans.isEmpty && days[day] == nil { return }
        update(day) { page in
            for entry in entries where page.seenEvidence.insert(entry.key).inserted {
                var item = entry.item
                if let section = localSection?(entry.record) { item.section = section }
                if page.manuallyEdited && !live { page.pending.append(item) }
                else { page.items.append(item) }
            }
            if enabled.contains(.calendar) { page.addCalendarPlans(plans, day: day, live: live, replacing: replaceCalendar) }
        }
        if unsavedDays.contains(day) { save(day) }
        guard !unsavedDays.contains(day) else { throw IdeaSortFailure("本机日记保存失败。") }
    }
}

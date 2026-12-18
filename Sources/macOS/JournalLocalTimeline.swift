import Foundation

/// A timeline of explicit local actions. It never opens a document, reads an
/// attachment, inspects the pasteboard or guesses a completion time from a due date.
private enum LocalTimeline {
    struct Entry {
        let record: Capture
        let date: Date
        let item: JournalItem
        var key: String { "capture:" + record.id.uuidString }
    }

    static func entries(_ records: [Capture], day: Date) async throws -> [Entry] {
        let calendar = DiaryBrowser.calendar
        guard let interval = calendar.dateInterval(of: .day, for: day) else { throw CocoaError(.fileReadUnknown) }
        var entries: [Entry] = []
        for record in records {
            try Task.checkCancellation()
            guard record.archivedTaskStatus == nil, record.origin != .migration, record.origin != .flomo else { continue }
            let isTask = record.category == .task
            guard let date = isTask ? (record.completed ? record.taskCompletedAt : nil) : record.createdAt,
                  date >= interval.start, date < interval.end else { continue }
            let subject: String
            let action: String
            switch record.category {
            case .task:
                action = "完成任务"
                subject = record.taskDisplayTitle
            case .idea, .memo:
                action = record.origin == .watchVoice ? "用手表记录" : "记下笔记"
                subject = record.quickMemoText ?? record.noteTitle ?? record.capturedNoteTitle ?? record.noteBody
            case .collection:
                action = "收藏"
                subject = record.noteTitle ?? record.capturedNoteTitle ?? record.link?.host ?? ""
            }
            let head = String(subject.prefix(512)).trimmingCharacters(in: .whitespacesAndNewlines)
            var title = CaptureMarkdown.titleAndBody(head)?.title ?? head
            if title.hasPrefix("https://") || title.hasPrefix("http://") {
                title = URL(string: title)?.host ?? "链接"
            }
            if title.isEmpty { title = record.attachment == nil ? "未命名记录" : "附件" }
            if title.count > 80 { title = String(title.prefix(79)) + "…" }
            let text = "\(action)「\(title)」"
            let source = JournalEvidence(source: .init(rawValue: "随手记"), title: record.category.label,
                                         text: text, links: [], context: record.origin == .watchVoice ? "Apple Watch" : nil)
            let time = calendar.dateComponents([.hour, .minute], from: date)
            let minute = (time.hour ?? 0) * 60 + (time.minute ?? 0)
            let section: JournalSection = record.origin?.source == "feishu" || title.hasPrefix("【工作】") ? .work : .life
            let item = JournalItem(section: section, text: text, evidence: [source], minuteOfDay: minute)
            // A renamed note keeps its identity. A second note with the same title is distinct.
            entries.append(Entry(record: record, date: date, item: item))
        }
        return entries.sorted { ($0.date, $0.key) < ($1.date, $1.key) }
    }
}

extension JournalDocumentStore {
    func importLocalTimeline(day: String) async throws {
        guard let date = DiaryBrowser.date(day), let records = localRecords?() else {
            throw IdeaSortFailure("本机记录尚未就绪。")
        }
        let entries = try await LocalTimeline.entries(records, day: date)
        try Task.checkCancellation()
        // Merge into the latest page after the off-main scan, including any manual edits.
        update(day) { page in
            for entry in entries where page.seenEvidence.insert(entry.key).inserted {
                var item = entry.item
                if let section = localSection?(entry.record) { item.section = section }
                if page.manuallyEdited { page.pending.append(item) }
                else { page.items.append(item) }
            }
        }
        if unsavedDays.contains(day) { save(day) }
        guard !unsavedDays.contains(day) else { throw IdeaSortFailure("本机日记保存失败。") }
    }
}

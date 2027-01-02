import Foundation

struct InsightEntry: Codable, Sendable, Identifiable {
    let id: Int
    let title, body, day, due, topic: String
}
struct InsightTopic: Codable, Sendable, Identifiable {
    let id: Int
    let name: String
    let examples: [String]
}
struct InsightInput: Sendable {
    let entries: [InsightEntry]
    let topics: [InsightTopic]
}
struct InsightOutput: Sendable {
    var choices: [InsightChoice]
}
struct InsightChoice: Sendable {
    let entry, topic: Int
    let confident: Bool
    let duplicate: Int
    let actionable: Bool
    var isSample = false
    var requiresReview = false

    func sample() -> Self {
        .init(entry: entry, topic: -1, confident: false,
              duplicate: duplicate, actionable: false, isSample: true)
    }
}

/// Only the classification preview uses this context. Never change the original
/// recording, its type, or a deadline during analysis.
enum FilingSamples {
    static func explicit(_ text: String) -> Bool {
        let line = text.prefix(180).filter { !$0.isWhitespace }
        let sample = #"^(?:(?:这是|这里是|这条是|这个是|现在是|做个|进行一次|我在).{0,12}?)?(?:(?:录音|语音|转写|麦克风|收音|试音)(?:同步|识别|转写|功能|效果)?|同步)?(?:测试(?:一下|语句|数据|内容)?|试音|试录|示例(?:文本|数据|语句)|样例)(?:[，。,:：、！!?？；;]|$)"#
        let micCheck = #"^(?:嗯|喂|我|好|现在|先|刚才|一下|说话|来|试试|[，,。]){0,14}(?:能不能听到|能听到吗|听得到吗|能听见吗|有没有声音|能录到吗|有没有波形)"#
        return line.range(of: sample, options: .regularExpression) != nil
            || line.range(of: micCheck, options: .regularExpression) != nil
            || line.range(of: #"我(?:现在)?说话是不是能(?:够)?听(?:得)?到"#, options: .regularExpression) != nil
    }

    static func indices(_ records: [Int: Capture], now: Date, calendar: Calendar = .current) -> Set<Int> {
        var result = Set<Int>()
        var trials = [CaptureOrigin: [Date]]()
        var legacyDays = Set<Date>()
        for (index, record) in records where record.category != .task {
            let text = record.category == .idea ? record.unifiedNoteText : record.text
            guard explicit(text) || record.originalTranscript.map(explicit) == true else { continue }
            result.insert(index)
            if let origin = record.origin, origin.method == "voice" {
                trials[origin, default: []].append(record.createdAt)
            } else if record.origin == nil && record.quickMemoText != nil {
                legacyDays.insert(calendar.startOfDay(for: record.createdAt))
            }
        }
        guard !trials.isEmpty || !legacyDays.isEmpty else { return result }
        let today = calendar.startOfDay(for: now)
        for (index, record) in records where !result.contains(index) && record.category == .idea {
            guard let text = record.quickMemoText, text.count <= 40, !text.contains("\n"),
                  text.range(of: #"提醒我|记得|别忘|务必|待办|必须|我要|帮我|需要|截止"#, options: .regularExpression) == nil else { continue }
            if let origin = record.origin, trials[origin]?.contains(where: { abs($0.timeIntervalSince(record.createdAt)) <= 60 }) == true {
                result.insert(index)
            } else if record.origin == nil, legacyDays.contains(calendar.startOfDay(for: record.createdAt)),
                      let date = CaptureClassifier.detectedDeadline(in: text, capturedAt: record.createdAt),
                      date.date < today, date.recurrence(in: text) == nil {
                result.insert(index)
            }
        }
        return result
    }
}

struct ContextInsightRequest: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let category: CaptureCategory
    let records: [Capture]

    /// Only a matching, uncategorized list can supply material for a preview.
    /// Recheck assignments against the latest catalog when taking excerpts.
    init(title: String, category: CaptureCategory, filter: InboxSmartFilter, records: [Capture]) {
        self.title = title
        self.category = category
        guard filter.isUnsorted, filter.category == category else {
            self.records = []
            return
        }
        self.records = records.filter { $0.category == category && $0.archivedTaskStatus == nil }
    }
}

struct InsightAnalysis: Sendable {
    let input: InsightInput
    let output: InsightOutput
    let targets: [String]
    let records: [Int: Capture]

    var suggestedTopics: Set<Int> {
        Set(output.choices.compactMap { choice in
            guard !choice.requiresReview, !choice.isSample, !choice.actionable, choice.duplicate < 0,
                  targets.indices.contains(choice.topic) else { return nil }
            return choice.entry
        })
    }

    static func excerpts(_ request: ContextInsightRequest, catalog: CaptureBrowseCatalog,
                         examples: [Capture] = []) -> (input: InsightInput, targets: [String], records: [Int: Capture]) {
        let items = catalog.sections[request.category.rawValue] ?? []
        let candidates = items.flatMap { group in
            group.items.filter { $0.smart == nil }.map { (item: $0, parent: group.name) }
        }
        let repeats = Dictionary(grouping: candidates, by: { $0.item.name })
        var samples = [String: [String]]()
        for record in examples where record.category == request.category {
            guard let key = catalog.topicID(for: record), samples[key, default: []].count < 5 else { continue }
            samples[key, default: []].append(String(record.text.prefix(70)))
        }
        let topics: [InsightTopic] = candidates.enumerated().map { i, pair in
            let name = (repeats[pair.item.name]?.count ?? 0) > 1 ? pair.parent + " / " + pair.item.name : pair.item.name
            return InsightTopic(id: i, name: name, examples: samples[pair.item.id] ?? [])
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        var entries: [InsightEntry] = []
        var records = [Int: Capture]()
        for record in request.records {
            guard catalog.topicID(for: record) == nil else { continue }
            let text: String
            switch record.category {
            case .task:
                text = [record.taskDisplayTitle, record.taskMarkdown ?? ""].joined(separator: "\n")
            case .collection:
                text = [record.noteTitle ?? record.text, record.collectionNote, record.noteMarkdown, record.link?.absoluteString]
                    .compactMap { $0 }.joined(separator: "\n")
            default: text = record.unifiedNoteText
            }
            let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(maxSplits: 1, whereSeparator: \.isNewline)
            let first = parts.first.map(String.init) ?? record.attachment?.title ?? "未命名"
            let body = String(first.dropFirst(100).prefix(800)) + (parts.count > 1 ? "\n" + parts[1].prefix(800) : "")
            var due = ""
            if let date = record.dueDate {
                due = Capture.relativeDeadlineLabel(for: date)
                due += record.deadlineSuffix
            }
            if record.completed { due = "已完成" }
            let date = record.category == .task ? record.taskCompletedAt ?? record.dueDate ?? record.createdAt : record.createdAt
            let index = entries.count
            records[index] = record
            entries.append(.init(id: index, title: String(first.prefix(100)), body: String(body.prefix(800)),
                                 day: day.string(from: date), due: due, topic: ""))
        }
        let input = InsightInput(entries: entries, topics: topics)
        return (input, candidates.map { $0.item.id }, records)
    }

    static func build(_ request: ContextInsightRequest, catalog: CaptureBrowseCatalog, examples: [Capture],
                      now: Date = Date()) -> Self {
        let (input, targets, records) = excerpts(request, catalog: catalog, examples: examples)
        var output = LocalInsights.analyze(input, classifyingTasks: request.category == .task)
        let samples = FilingSamples.indices(records, now: now)
        output.choices = output.choices.map { choice in
            samples.contains(choice.entry) ? choice.sample() : choice
        }
        return .init(input: input, output: output, targets: targets, records: records)
    }
}

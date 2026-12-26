import Foundation

struct VoiceTaskTopic: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

struct VoiceTaskInput: Sendable {
    let text: String
    let date: Date
    let fallbackDay: Date?
    let inferDate: Bool
    let topicID: String?
    let topics: [VoiceTaskTopic]
}

struct VoiceTaskItem: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var title: String
    var source: String
    var date: Date?
    var precision: CaptureDeadlinePrecision
    var recurrence: TaskRecurrence?
    var topicID: String?
    var priority = 0
    var tags: [String] = []
}

enum VoiceTaskPlanner {
    static func single(_ input: VoiceTaskInput) -> VoiceTaskItem {
        item(input.text, input: input, defaultDay: input.fallbackDay)
    }

    static func local(_ input: VoiceTaskInput, automatic: Bool = false) -> [VoiceTaskItem] {
        let text = input.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        // Bound local work for long dictation. Only the headline is shortened.
        guard text.utf8.count <= 12_000 else { return [single(input)] }
        var start = text.startIndex
        var day = input.fallbackDay
        var items: [VoiceTaskItem] = []
        var hasAction = false
        var pending: String.Index?
        for part in phrases(text, input: input) {
            let piece = clause(String(part), input: input, defaultDay: day)
            if piece.title.isEmpty {
                if piece.date != nil || piece.command { pending = pending ?? part.startIndex }
                continue
            }
            guard piece.isAction else {
                pending = nil
                continue
            }
            let boundary = pending ?? part.startIndex
            pending = nil
            if hasAction {
                // A pause often precedes the purpose of the same errand. Without a
                // review step require an actual cue before creating a second task.
                if automatic {
                    let lead = text[boundary...].prefix(24)
                    let prior = text[start..<boundary].suffix(20)
                    guard !QuickVoiceIntent.isCorrection(prior, lead),
                          piece.date != nil || piece.command || boundary < part.startIndex ||
                          prior.contains(#/[、。；;！!\n]\s*$/#) ||
                          lead.contains(#/^\s*(?:然后|另外|还有|接着|接下来|再|第[一二三四五六七八九十\d]+[个件项条])/#)
                    else { continue }
                }
                let previous = item(String(text[start..<boundary]), input: input, defaultDay: day)
                items.append(previous)
                guard items.count < 20 else { return [single(input)] }
                // Share the calendar day within a spoken list, never the previous clock.
                day = previous.date.map { Calendar.current.startOfDay(for: $0) } ?? input.fallbackDay
                start = boundary
            }
            hasAction = true
        }
        items.append(item(String(text[start...]), input: input, defaultDay: day))
        return items
    }

    static func item(_ source: String, input: VoiceTaskInput, defaultDay: Date?) -> VoiceTaskItem {
        let excerpt = String(source.prefix(2_000))
        var task = VoiceTaskItem(title: "", source: source, date: defaultDay,
                                 precision: .allDay, recurrence: nil, topicID: input.topicID)
        let text = metadata(in: excerpt, topics: input.topics, task: &task)
        var first: Clause?
        var schedule: Clause?
        for part in phrases(text, input: input, splitting: false) {
            let piece = clause(String(part), input: input, defaultDay: schedule?.date ?? defaultDay)
            if piece.title.isEmpty {
                if piece.date != nil { schedule = piece }
                continue
            }
            if first?.isAction == true { break }
            if first == nil || piece.isAction { first = piece }
            if piece.isAction, piece.date != nil || schedule != nil { break }
        }
        if let first, first.date != nil { schedule = first }
        if let schedule, let date = schedule.date {
            task.date = date
            task.precision = schedule.precision
            task.recurrence = schedule.recurrence
        }
        let title = first?.title ?? excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        task.title = title.count > 36 ? String(title.prefix(35)) + "…" : title
        return task
    }

    // Keep the separators with the source. A review can switch to one item or
    // back to individual tasks without losing a character from the transcription.
    private static func phrases(_ text: String, input: VoiceTaskInput, splitting: Bool = true) -> [Substring] {
        // An ideographic comma can separate actions or nouns. Keep noun lists in their title.
        let punctuation = splitting ? #/[\n，,。；;！!、]+/# : #/[\n，,。；;！!]+/#
        let onset = #/然后|另外|还有(?:一件事)?|再提醒我|接着|接下来|第[一二三四五六七八九十\d]+[个件项条](?:事|任务)?|大后天|今[天早晚]|明[天日早晚]|后天|每[天周月]|(?:下|这|本)?(?:周|星期|礼拜)[一二三四五六日天1-7]|凌晨|早上|上午|中午|下午|傍晚|晚上|[\d零〇一二两三四五六七八九十]{1,3}(?:[点时]|[:：]\d\d)/#
        var slices: [Substring] = []
        var start = text.startIndex
        for boundary in text.matches(of: punctuation).map(\.range.upperBound) + [text.endIndex] where start < boundary {
            let part = text[start..<boundary]
            for match in part.matches(of: onset).prefix(40) where match.range.lowerBound > start {
                let prefix = text[start..<match.range.lowerBound]
                // A time word alone is not a boundary ("准备明天的会议").
                // Only split an unpunctuated phrase between two separate actions.
                let before = clause(String(prefix), input: input, defaultDay: nil)
                guard before.isAction else { continue }
                let rest = text[match.range.lowerBound..<boundary]
                let next = clause(String(rest), input: input, defaultDay: nil)
                guard next.isAction else { continue }
                slices.append(prefix)
                start = match.range.lowerBound
            }
            slices.append(text[start..<boundary])
            if slices.count >= 128 { break }
            start = boundary
        }
        return slices
    }

    private struct Clause {
        var title: String
        var isAction = false
        var command = false
        var date: Date?
        var precision: CaptureDeadlinePrecision = .allDay
        var recurrence: TaskRecurrence?
    }

    private static let edges = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "，,。；;！!、:："))

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: edges)
            .replacing(#/^(?:(?:然后|另外|还有(?:一件事)?|接着|接下来|先(?!生|前|进|后|行)|再(?!次|见)|第[一二三四五六七八九十\d]+[个件项条](?:事|任务)?|请帮我|帮我|请(?!(?:假|教|客|示|款|求))|再提醒我|提醒我|记得|别忘了|我还?要|我还?需要|我得|添加一个任务|新建任务|待办事项)[\s:：，,]*)+/#, with: "")
    }

    private static func clause(_ raw: String, input: VoiceTaskInput, defaultDay: Date?) -> Clause {
        let text = clean(raw)
        var part = Clause(title: text)
        part.command = raw.contains("提醒我") || raw.contains("记得") || raw.contains("别忘了")
        let directive = #/^(?:放到|放进|归入|归到|加入|加到|添加到|保存到|存到|打上|加上|标签|优先级)/#
        let context = #/^(?:对方|因为|昨天|昨晚|前天|我觉得|如果|但是|不过|所以|他说|她说|这件事|备注|背景)|已(?:经|催|发|完成)|刚刚|刚才|了[吗呢]?$|[？?]$/#
        guard !text.isEmpty, !text.contains(directive), !text.contains(context) else { return part }

        var action = text
        if let match = CaptureClassifier.detectedDeadline(in: text, capturedAt: input.date, defaultDay: defaultDay) {
            let before = String(text[..<match.range.lowerBound]).trimmingCharacters(in: edges)
            let after = String(text[match.range.upperBound...]).trimmingCharacters(in: edges)
            let leading = ["", "我", "我在", "在", "于", "请在", "截止", "截止到"].contains(before)
            if leading || after.isEmpty {
                action = leading ? clean(after.replacing(#/^(?:之前|以前|前(?!往|去|后|面|方|进))/#, with: "")) : before
                if input.inferDate {
                    part.date = match.date
                    part.precision = match.precision
                    part.recurrence = match.recurrence(in: text)
                    part.title = action
                }
            }
        }
        if action.count >= 2, !action.hasPrefix("的") {
            part.isAction = part.command || action.contains(#/^(?:去|开.+会|见|参加|跑步|健身|运动|上课|复诊|还款|吃|喝|接|洗|浇|寄|签|拜访|归还|取件|录音|和.+(?:开会|见面|对齐|讨论))/#)
                || CaptureClassifier.classify(String(action.prefix(160)), capturedAt: input.date).kind == .task
        }
        return part
    }

    private static func metadata(in source: String, topics: [VoiceTaskTopic], task: inout VoiceTaskItem) -> String {
        let priority = #/(?:^|[\s，,。；;！!、]|设为|设置为|标为|标记为)(?:([高中低])优先级|优先级(?:设为|为|是)?([高中低]))(?=[\s，,。；;！!、]|$)/#
        var text = source.replacing(priority) { match in
            task.priority = ["高": 3, "中": 2, "低": 1][String(match.1 ?? match.2 ?? "")] ?? 0
            return ""
        }
        let labels = #/(?:(?:^|[\s，,。；;！!、])(?:#|＃)|(?:打上|加上|添加)标签[是为:：\s]*|标签[是为:：\s]+)([\p{L}\d_-]{1,16})(?![\p{L}\d_-])|(?:打上|加上|添加)([\p{L}\d_-]{1,16}?)标签/#
        text = text.replacing(labels) { match in
            let tag = String(match.1 ?? match.2 ?? "")
            guard task.tags.count < 5 else { return String(match.0) }
            if !task.tags.contains(tag) { task.tags.append(tag) }
            return ""
        }
        let destination = #/(?:放到|放进|归入|归到|加入|加到|添加到|保存到|存到|分类[是为:：])\s*[「“]?([^\s，,。；;！!、」”]{1,36}?)[」”]?(?:清单|分类|项目)?(?:里|中)?(?=[\s，,。；;！!、]|$)/#
        return text.replacing(destination) { match in
            let exact = topics.filter { $0.name == match.1 }
            // An emoji often prefixes a user's list name. Match the spoken
            // name only when there is a unique destination.
            let candidates = exact.isEmpty ? topics.filter {
                $0.name.drop(while: { !$0.isLetter && !$0.isNumber }) == match.1
            } : exact
            guard candidates.count == 1, task.topicID == nil || task.topicID == candidates[0].id else { return String(match.0) }
            task.topicID = candidates[0].id
            return ""
        }
    }
}

/// The same local decision powers the changing transcript and the final commit.
/// Ranges always refer to the original UTF-16 text, including discarded wording.
struct QuickVoiceIntent: Sendable {
    let items: [VoiceTaskItem]
    let timeRanges: [NSRange]

    static func resolve(_ input: VoiceTaskInput, category: CaptureCategory) -> Self {
        let none = Self(items: [], timeRanges: [])
        guard category != .collection, !input.text.isEmpty else { return none }
        let task = category == .task
        if !task && input.text.utf8.count > 2_000 { return none }
        // A selected note folder is not a valid task destination.
        let request = task ? input : VoiceTaskInput(text: input.text, date: input.date, fallbackDay: nil,
                                                     inferDate: true, topicID: nil, topics: input.topics)
        var items = VoiceTaskPlanner.local(request, automatic: true)
        guard request.inferDate else { return Self(items: items, timeRanges: []) }
        var ranges: [NSRange] = []
        var offset = 0
        for index in items.indices {
            let source = items[index].source
            let excerpt = String(source.prefix(2_000))
            if let revision = correctedTime(in: excerpt, at: input.date, day: items[index].date) {
                // Speech may put the comma after “不对” rather than before it.
                let title = items[index].title
                if let cue = title.firstMatch(of: correction) {
                    let action = title[..<cue.range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !action.isEmpty { items[index].title = action }
                }
                items[index].date = revision.date
                items[index].precision = revision.precision
                items[index].recurrence = revision.recurrence(in: excerpt)
                let range = NSRange(revision.range, in: excerpt)
                ranges.append(NSRange(location: offset + range.location, length: range.length))
            } else if let date = items[index].date {
                // An earlier clause can refer to completed work, e.g. "今天已回复，明天发合同".
                var start = excerpt.startIndex
                for _ in 0..<12 where start < excerpt.endIndex {
                    let part = String(excerpt[start...])
                    guard let match = CaptureClassifier.detectedDeadline(in: part, capturedAt: input.date, defaultDay: date) else { break }
                    let range = NSRange(match.range, in: part)
                    if match.date == date && match.precision == items[index].precision {
                        ranges.append(NSRange(location: offset + start.utf16Offset(in: excerpt) + range.location,
                                              length: range.length))
                        break
                    }
                    start = String.Index(utf16Offset: start.utf16Offset(in: excerpt) + NSMaxRange(range), in: excerpt)
                }
            }
            offset += source.utf16.count
        }
        if !task, let first = items.first, !hasIntent(input, first: first, time: ranges.first) { return none }
        return Self(items: items, timeRanges: ranges)
    }

    // Do not turn an observation into a task just because it mentions a date.
    private static func hasIntent(_ input: VoiceTaskInput, first: VoiceTaskItem, time: NSRange?) -> Bool {
        let words = first.source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard first.title.count >= 2, !words.contains(#/^(?:如果|刚才|昨天|昨晚|今天已经|我觉得)|的时候|[?？]/#) else { return false }
        var cue = words
        if let when = CaptureClassifier.detectedDeadline(in: words, capturedAt: input.date),
           when.range.lowerBound == words.startIndex {
            cue = String(words[when.range.upperBound...])
        }
        let command = #/^[\s，,]*(?:请)?(?:帮我|给我)?(?:提醒我|记得|别忘了|添加一个任务|新建任务|待办事项)[\s，,：:]*/#
        if let spoken = cue.prefixMatch(of: command),
           cue[spoken.range.upperBound...].contains(where: { $0.isLetter || $0.isNumber }) { return true }
        guard let date = first.date, let time, let token = Range(time, in: input.text),
              date >= (first.precision == .time ? input.date : Calendar.current.startOfDay(for: input.date)) else { return false }
        // Apply the conservative watch rules to just the first action. Reuse the
        // spoken time so pauses, list items or an amended date don't hide intent.
        let candidate = "\(input.text[token]) \(first.title)"
        if CaptureClassifier.watchTaskTitle(in: candidate, capturedAt: input.date) != nil { return true }
        return first.title.contains(#/^(?:开.{1,12}会|跑步|健身|运动|上课|浇水|拜访|签署|回访|讨论|面试|复查)/#) &&
            !first.title.contains(#/了|吗|呢|可能|如果|已经|应该|不[用必]|[?？]/#)
    }

    private static let correction = #/(?:不对|说错了|改成|改为|改到|我是说)[\s，,。…、:：]*(?:是|应该是)?[\s，,]*/#

    fileprivate static func isCorrection(_ preceding: Substring, _ next: Substring) -> Bool {
        preceding.matches(of: correction).last?.range.upperBound == preceding.endIndex ||
            next.drop(while: \.isWhitespace).prefixMatch(of: correction) != nil
    }

    // “明天下午三点开会，不对，后天下午四点” replaces the first schedule,
    // but the original dictation remains available in the task detail.
    private static func correctedTime(in text: String, at now: Date, day: Date?) -> CaptureClassifier.DeadlineMatch? {
        guard let cue = text.matches(of: correction).last else { return nil }
        let suffix = String(text[cue.range.upperBound...])
        guard let match = CaptureClassifier.detectedDeadline(in: suffix, capturedAt: now, defaultDay: day),
              match.range.lowerBound == suffix.startIndex else { return nil }
        let end = text.index(cue.range.upperBound, offsetBy: suffix.distance(from: suffix.startIndex, to: match.range.upperBound))
        return .init(date: match.date, range: cue.range.upperBound..<end, periodLabel: match.periodLabel, hasTime: match.hasTime)
    }
}

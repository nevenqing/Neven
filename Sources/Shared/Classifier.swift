import Foundation

enum CaptureKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case task, quote, thought, article, inbox

    var id: String { rawValue }

    var label: String {
        switch self {
        case .task: "任务"
        case .quote: "金句"
        case .thought: "思考"
        case .article: "文章"
        case .inbox: "待归类"
        }
    }

    var symbol: String {
        switch self {
        case .task: "checkmark.circle"
        case .quote: "quote.opening"
        case .thought: "lightbulb"
        case .article: "link"
        case .inbox: "tray"
        }
    }
}

enum CaptureCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case task, idea, collection, memo

    var unified: Self { self == .memo ? .idea : self }

    static let filingDestinations: [Self] = [.task, .idea, .collection]

    var id: String { rawValue }

    var label: String {
        switch self {
        case .task: "任务"
        case .memo: "笔记"
        case .idea: "笔记"
        case .collection: "收藏"
        }
    }

    var symbol: String {
        switch self {
        case .task: "checkmark.circle"
        case .memo: "square.and.pencil"
        case .idea: "note.text"
        case .collection: "books.vertical"
        }
    }

    init(kind: CaptureKind, hasAttachment: Bool = false) {
        switch kind {
        case .task: self = .task
        case .thought: self = .idea
        case .inbox: self = hasAttachment ? .collection : .idea
        case .quote, .article: self = .collection
        }
    }

    func kind(for text: String, link: URL? = nil, hasAttachment: Bool = false) -> CaptureKind {
        switch self {
        case .task: .task
        case .memo: .inbox
        case .idea: .thought
        case .collection: hasAttachment ? .article : CaptureClassifier.collectionKind(in: text, link: link)
        }
    }
}

enum CaptureClassifier {
    struct Classification: Sendable {
        let kind: CaptureKind
        let deadline: DeadlineMatch?
        let link: URL?
    }

    struct EntryKeyword {
        let kind: CaptureKind
        let content: String?
    }

    struct DeadlineMatch: Sendable {
        let date: Date
        let range: Range<String.Index>
        let periodLabel: String?
        let hasTime: Bool
    }

    // Only the fixed rules are shared. Swift initializes each expression once,
    // including when capture and UI tasks first encounter a rule concurrently.
    private static func expression(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static let linkPattern = #"https?://[^\s<>"“”「」『』【】（）《》，。！？；、]+"#
    private static let explicitQuote = expression(#"^(?:[>＞]\s*|[【\[（(]?(?:摘录|摘抄|引用|金句|quote|excerpt)[】\]）)]?\s*[:：\-—]|【(?:金句|摘录)】)\s*\S"#)
    private static let framedQuote = expression(#"^(?:“.+”|「.+」|『.+』|".+"|‘.+’)(?:\s*(?:[—–-].+|出自.+))?$"#)
    private static let explicitTask = expression(#"^(?:-?\s*\[\s*\]|(?:待办|提醒我|todo|to-do|task|remind me)\s*(?:[:：]|\s|(?=[\p{Han}])))"#)
    private static let thoughtLead = expression(#"^(?:(?:产品灵感|灵感|点子|想法|顿悟|思考|观察|假设|idea|note|insight)\s*[:：]|我(?:突然)?(?:发现|意识到|想到|觉得|在想)|(?:原来|或许|也许|是不是|能不能|要不要|有没有可能|看起来|为什么|如果|可以考虑|建议|值得|想法|顿悟))"#)
    private static let actionVerb = #"跟(?:进|客户|同事|供应商|团队)|对接|沟通|处理|复核|发(?!现|生|展|明|言|表)|回(?!答|顾|忆|归|想)|给|问(?!题|卷|答|号)|打(?:电话|印|包|款|开|个|扫|车|卡)|写(?!作|字楼)|买|订(?!阅量|单量)|做(?!法|人)|交(?:付|作业|表|稿|钱|税|材料)|改(?!变是|进是|革)|查|看(?!起来|法|到|见)|读(?!者|书是)|审(?:阅|核|批)|约(?!定是)|找|拿|带|送|取|缴|付|修|补|删|清(?:理|空)|换|加(?:入|上|个|人|一|到|款)|更新|检查|审核|准备|联系|整理|预约|确认|完成|提交|发送|回复|安排|开会|提醒|打印|下载|上传|汇总"#
    private static let taskLead = expression(#"^(?:(?:我)?(?:得(?!出)|要|需要|必须|记得|别忘了|记住|请记得)\s*|帮我\s*|(?:"# + actionVerb + #")(?=[\p{Han}\w\s])|(?:开会|(?:和|与)(?:客户|同事|供应商|团队).{0,15}(?:开会|沟通|对齐|确认|讨论))(?=$|[\p{Han}\w\s。.!！])|(?:send|ask|call|buy|book|check|review|read|write|submit|finish|reply|schedule|follow up|pay|email|pick up|prepare|fix)\b)"#)
    private static let thoughtSignal = expression(#"(?:因为|所以|意味着|背后|本质|关键|可能|有点|可以试试|与其|不妨|更适合|更容易|更重要|其实|感觉|我认为|我希望|应该|是不是|如何|怎么才能|seems|probably|i think|i realized|i noticed|what if)"#)

    private static let calendarDatePattern = expression(#"(?<!\d)(\d{4})[-年/.](\d{1,2})(?:[-月/.])(\d{1,2})(?:日|号)?(?!\d)"#)
    private static let monthDayPattern = expression(#"(?<![\d年])(\d{1,2})\s*月\s*(\d{1,2})(?:日|号)?(?!\d)"#)
    private static let repeatPattern = expression(#"每月[ \t]*([0-9一二两三四五六七八九十]{1,3})[号日]|每(?:周|星期)[ \t]*([一二三四五六日天1-7])(?![、至到一二三四五六日天1-7])|每天"#)
    private static let relativeDayPattern = expression(#"大后天|大前天|今天|今日|今早|今晨|今晚|明天|明日|明早|明晚|后天|昨天|昨日|昨晚|前天|\b(?:today|tomorrow|yesterday)\b"#)
    private static let weekDayPattern = expression(#"(?:(这|本|下|上)(?:个)?\s*)?(?:周|星期|礼拜)\s*([一二三四五六日天1-7])|\b(?:(next|this|last)\s+)?(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#)
    private static let clockPattern = expression(#"\s*(?:的\s*|[,，]\s*|at\s+)?(凌晨|早上|上午|中午|下午|傍晚|晚上)?\s*(?<![\d零〇一二两三四五六七八九十])(?<!\d:)([0-9零〇一二两三四五六七八九十]{1,3})\s*(?::\s*(\d{1,2})\s*(am|pm)?|[点时](?:钟)?\s*(?:(半|一刻|三刻)|([0-9零〇一二两三四五六七八九十]{1,3})\s*分)?|(am|pm)\b)(?!\d)"#)
    private static let dayPeriodPattern = expression(#"^\s*(?:的\s*)?(凌晨|早上|上午|中午|下午|傍晚|晚上)"#)

    private static let relativeClockPattern = expression(#"(?<![\d零〇一二两三四五六七八九十百.])(?:(半)(?:个)?|([0-9零〇一二两三四五六七八九十]{1,4})(?:个)?(半)?)\s*(小时|钟头|分钟|刻钟)(?:\s*([0-9零〇一二两三四五六七八九十]{1,3})\s*分(?:钟)?)?\s*(?:之|以)?后"#)
    private static let relativeDatePattern = expression(#"(?<![\d零〇一二两三四五六七八九十百.])([0-9零〇一二两三四五六七八九十]{1,3})\s*(天|周|星期)(?:之|以)?后"#)

    private static let linkExpression = expression(linkPattern)
    private static let sentenceEnd = expression(#"^[^\s].+[。.!！]$"#)
    private static let nonClockSuffix = expression(#"^(?:问题|建议|经验|要求|看法|原因|意见|区别|说明|注意|启发|细节|信息|想法)"#)
    private static let leadingPeriod = expression(#"^\s*(凌晨|早上|上午|中午|下午|傍晚|晚上)"#)
    private static let linkOrInlineCode = expression(linkPattern + #"|\x60+[^\x60\n]*\x60+"#)
    private static let taskSeparator = expression(#"^(?:\s|之前|以前|前|[,，:：\-])+"#)

    private static let watchCommand = expression(
        #"^(?:请\s*)?(?:(?:帮我|给我|我要)\s*)?(?:(?:新建|添加|创建|设置|加|记下?)(?:一?[个条项])?(?:待办(?:事项)?|任务|提醒)|(?:待办(?:事项)?|任务)(?=[:：，,\s]|$)|提醒我|记得|别忘(?:了|记)?|remind me\b|todo\b)"#)
    private static let watchCommitment = expression(#"^(?:我(?:答应|承诺|需要|必须|要|得(?!出))|需要|必须|务必|要(?!是|不要))"#)
    private static let watchAmbiguous = expression(
        #"[，,。！？!?；;\n]|([\p{Han}])不\1|已经|已完成|刚才|昨天|昨晚|前天|上周|了|很|如果|觉得|考虑|或许|能否|想法|也许|不必|不用|不需要|取消提醒|不打算|不想|吗|呢|的话|然后|另外|顺便|但是|还是"#)
    private static let watchAction = expression(
        #"^(?:去|参加|见|取|吃药|交费|缴费|复诊|还款|(?:和|跟|与).{1,12}(?:开会|见面|吃饭|对齐|沟通|讨论))"#)

    /// A watch recording has no selected destination. Require a single clear
    /// commitment or dated action. A date alone (including in a story) is not enough.
    /// Keep the date phrase in the stored title for taskDisplayTitle and precision.
    static func watchTaskTitle(in text: String, capturedAt: Date) -> String? {
        guard text.utf8.count <= 480 else { return nil }
        let separators = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "，,。.!！：:"))
        let date = detectedDeadline(in: text, capturedAt: capturedAt)
        var command = false
        func action(_ part: Substring) -> String {
            let trimmed = part.trimmingCharacters(in: separators)
            guard let cue = firstMatch(watchCommand, in: trimmed) else { return trimmed }
            command = true
            return substring(trimmed, after: cue.range).trimmingCharacters(in: separators)
        }
        var when = ""
        let title: String
        if let date {
            let before = action(text[..<date.range.lowerBound])
            let after = action(text[date.range.upperBound...])
            let commitment = firstMatch(watchCommitment, in: before)
            guard before.isEmpty || after.isEmpty || commitment?.range.length == before.utf16.count ||
                ["我", "在", "于", "请", "帮我", "帮我在", "请在"].contains(before) else { return nil }
            when = String(text[date.range])
            title = after.isEmpty ? before : after
            guard detectedDeadline(in: title, capturedAt: capturedAt) == nil else { return nil }
        } else {
            title = action(text[...])
        }
        guard title.count >= 2, !matches(watchAmbiguous, in: title), !matches(thoughtSignal, in: title),
              !matches(thoughtLead, in: title), !matches(framedQuote, in: title) else { return nil }
        if !command {
            if let date, date.date < (date.hasTime ? capturedAt : captureCalendar.startOfDay(for: capturedAt)) { return nil }
            let action = date.flatMap { _ in firstMatch(taskSeparator, in: title) }
                .map { substring(title, after: $0.range) } ?? title
            let commitment = firstMatch(watchCommitment, in: action)
            let verb = commitment.map { substring(action, after: $0.range).trimmingCharacters(in: .whitespaces) } ?? action
            guard date != nil || commitment != nil,
                  matches(taskLead, in: verb) || matches(watchAction, in: verb) else { return nil }
        }
        return when.isEmpty ? title : when + " " + title
    }

    static func classify(_ text: String, link: URL? = nil, capturedAt: Date = Date()) -> Classification {
        let source = validWebURL(link) ?? foundLink(in: text)
        let normalized = normalizedText(removingLinks(from: text))
        let deadline = detectedDeadline(in: text, capturedAt: capturedAt)
        var kind: CaptureKind = .inbox

        if let markedKind = explicitKind(in: text, link: source) {
            kind = markedKind
        } else if matches(explicitQuote, in: normalized) || matches(framedQuote, in: normalized) {
            kind = .quote
        } else if matches(explicitTask, in: normalized) {
            kind = .task
        } else if matches(thoughtLead, in: normalized) {
            kind = .thought
        } else if isAction(normalized, capturedAt: capturedAt) {
            kind = .task
        } else if source != nil {
            kind = .article
        } else if deadline != nil, !normalized.hasSuffix("?"), !normalized.hasSuffix("？") {
            kind = .task
        } else if matches(thoughtSignal, in: normalized) || matches(sentenceEnd, in: normalized) {
            kind = .thought
        }

        return Classification(
            kind: kind,
            deadline: kind == .task ? deadline : nil,
            link: source
        )
    }

    static func leadingEntryKeyword(in text: String) -> EntryKeyword? {
        let start = text.drop(while: \.isWhitespace)
        let rest = start.dropFirst(2)
        let punctuation = ":：,，"
        if let separator = rest.first, !separator.isWhitespace, !punctuation.contains(separator) { return nil }
        let kind: CaptureKind
        switch start.prefix(2) {
        case "任务", "任務": kind = .task
        case "笔记", "筆記": kind = .thought
        default: return nil
        }
        var body = rest.drop(while: \.isWhitespace)
        if let separator = body.first, punctuation.contains(separator) {
            body = body.dropFirst().drop(while: \.isWhitespace)
        }
        return .init(kind: kind, content: body.isEmpty ? nil : String(body))
    }

    static func explicitKind(in text: String, link: URL? = nil) -> CaptureKind? {
        if let keyword = leadingEntryKeyword(in: text) { return keyword.kind }
        let normalized = normalizedText(text)
        guard let separator = normalized.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        let prefix = normalized[..<separator].trimmingCharacters(in: .whitespaces)
        switch prefix {
        case "灵感", "思考": return .thought
        case "金句": return .quote
        case "链接", "文章": return .article
        case "收藏": return collectionKind(in: String(normalized[normalized.index(after: separator)...]), link: link)
        default: return nil
        }
    }

    static func collectionKind(in text: String, link: URL?) -> CaptureKind {
        let normalized = normalizedText(removingLinks(from: text))
        if matches(explicitQuote, in: normalized) || matches(framedQuote, in: normalized) { return .quote }
        return (validWebURL(link) ?? foundLink(in: text)) == nil ? .quote : .article
    }

    static func dueDate(in text: String, capturedAt: Date = Date(), defaultDay: Date? = nil) -> Date? {
        detectedDeadline(in: text, capturedAt: capturedAt, defaultDay: defaultDay)?.date
    }

    static func detectedDeadline(in text: String, capturedAt: Date = Date(), defaultDay: Date? = nil) -> DeadlineMatch? {
        let input = deadlineInput(text)
        let calendar = captureCalendar
        let dayMatch = dateMatch(in: input, capturedAt: capturedAt, calendar: calendar)
        if let delta = relativeClock(in: input, capturedAt: capturedAt, calendar: calendar),
           dayMatch.map({ delta.range.location < $0.range.location }) ?? true {
            return deadlineMatch(delta.date, in: text, range: delta.range, hasTime: true)
        }
        if let match = dayMatch {
            let remainder = substring(input, after: match.range)
            let day = value(input, in: match.range) ?? ""
            let impliedPeriod = day.hasSuffix("晚") ? "晚上" : (day.hasSuffix("早") || day.hasSuffix("晨") ? "早上" : nil)
            if let clock = firstMatch(clockPattern, in: remainder, options: .anchored),
               let time = clockDate(clock, in: remainder, on: match.date, defaultPeriod: impliedPeriod, calendar: calendar) {
                return deadlineMatch(time, in: text, range: NSRange(location: match.range.location,
                                                                     length: match.range.length + NSMaxRange(clock.range)), hasTime: true)
            }
            let part = firstMatch(dayPeriodPattern, in: remainder)
            let periodLength = part.map { NSMaxRange($0.range) } ?? 0
            let period = part.flatMap { value($0, 1, in: remainder) } ?? impliedPeriod
            return deadlineMatch(match.date, in: text, range: NSRange(location: match.range.location,
                                                                       length: match.range.length + periodLength), period: period)
        }

        for clock in allMatches(clockPattern, in: input) {
            let matchedTime = value(clock, 0, in: input)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let tail = substring(input, after: clock.range)
            if value(clock, 1, in: input) == nil, matchedTime.hasSuffix("点"),
               matches(nonClockSuffix, in: tail) {
                continue
            }
            guard let today = clockDate(clock, in: input, on: defaultDay ?? capturedAt, calendar: calendar) else { continue }
            let next = defaultDay == nil && today < capturedAt ? calendar.date(byAdding: .day, value: 1, to: today) ?? today : today
            return deadlineMatch(next, in: text, range: clock.range, hasTime: true)
        }
        // A standalone day part refers to today, or to the day selected in the calendar.
        if let part = firstMatch(leadingPeriod, in: input),
           let period = value(part, 1, in: input) {
            return deadlineMatch(calendar.startOfDay(for: defaultDay ?? capturedAt), in: text, range: part.range, period: period)
        }
        return nil
    }

    private static func relativeClock(in input: String, capturedAt: Date, calendar: Calendar) -> DateMatch? {
        for match in allMatches(relativeClockPattern, in: input) {
            guard let unit = value(match, 4, in: input) else { continue }
            let unitMinutes = ["小时": 60, "钟头": 60, "分钟": 1, "刻钟": 15][unit]!
            let whole = value(match, 2, in: input).flatMap(number) ?? 0
            let half = value(match, 1, in: input) != nil || value(match, 3, in: input) != nil
            let extra = value(match, 5, in: input).flatMap(number) ?? 0
            guard extra < 60, extra == 0 || unitMinutes == 60 else { continue }
            let seconds = (whole * unitMinutes + extra) * 60 + (half ? unitMinutes * 30 : 0)
            guard seconds > 0,
                  let date = calendar.date(byAdding: .second, value: seconds, to: capturedAt) else { continue }
            return DateMatch(range: match.range, date: date)
        }
        return nil
    }

    private static func deadlineMatch(_ date: Date, in text: String, range: NSRange, period: String? = nil, hasTime: Bool = false) -> DeadlineMatch? {
        guard let bounds = Range(range, in: text) else { return nil }
        var end = bounds.upperBound
        var start = bounds.lowerBound
        while start < end, text[start].isWhitespace { start = text.index(after: start) }
        while start < end, text[text.index(before: end)].isWhitespace { end = text.index(before: end) }
        return DeadlineMatch(date: date, range: start..<end, periodLabel: period, hasTime: hasTime)
    }

    private static func deadlineInput(_ text: String) -> String {
        // Fold only same-width substitutions so date offsets still point into the actual draft.
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (0xFF01...0xFF5E).contains(scalar.value), let ascii = Unicode.Scalar(scalar.value - 0xFEE0) {
                scalars.append(ascii)
            } else {
                switch scalar {
                case "　": scalars.append(" ")
                case "後": scalars.append("后")
                case "週": scalars.append("周")
                case "禮": scalars.append("礼")
                case "點": scalars.append("点")
                case "時": scalars.append("时")
                case "兩": scalars.append("两")
                case "鐘": scalars.append("钟")
                default: scalars.append(scalar)
                }
            }
        }
        let normalized = String(scalars)
        let input = NSMutableString(string: normalized)
        for link in allMatches(linkOrInlineCode, in: text) {
            input.replaceCharacters(in: link.range, with: String(repeating: "x", count: link.range.length))
        }
        return String(input)
    }

    private static func clockDate(
        _ clock: NSTextCheckingResult, in input: String, on day: Date, defaultPeriod: String? = nil, calendar: Calendar
    ) -> Date? {
        guard let hourText = value(clock, 2, in: input), var hour = number(hourText) else { return nil }

        let dayPeriod = value(clock, 1, in: input) ?? defaultPeriod
        let amPM = (value(clock, 4, in: input) ?? value(clock, 7, in: input))?.lowercased()
        let minute: Int
        if let fraction = value(clock, 5, in: input) {
            minute = ["半": 30, "一刻": 15, "三刻": 45][fraction] ?? 0
        } else if let minuteText = value(clock, 3, in: input) ?? value(clock, 6, in: input) {
            guard let parsedMinute = number(minuteText) else { return nil }
            minute = parsedMinute
        } else {
            minute = 0
        }

        if amPM != nil {
            guard (1...12).contains(hour) else { return nil }
            hour = (hour % 12) + (amPM == "pm" ? 12 : 0)
        } else if ["下午", "傍晚", "晚上", "中午"].contains(dayPeriod ?? ""), hour < 12 {
            hour += 12
        } else if dayPeriod == "凌晨", hour == 12 {
            hour = 0
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }

        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        parts.hour = hour
        parts.minute = minute
        guard let date = calendar.date(from: parts),
              calendar.component(.hour, from: date) == hour,
              calendar.component(.minute, from: date) == minute
        else { return nil }
        return date
    }

    private struct DateMatch {
        let range: NSRange
        let date: Date
    }

    private static func dateMatch(in text: String, capturedAt: Date, calendar: Calendar) -> DateMatch? {
        // Match in textual order, using the most specific pattern when two start together.
        let patterns = [calendarDatePattern, monthDayPattern, relativeDayPattern, weekDayPattern, relativeDatePattern, repeatPattern]
        var candidates: [DateMatch] = []
        let day = calendar.startOfDay(for: capturedAt)

        for (index, pattern) in patterns.enumerated() {
            for match in allMatches(pattern, in: text) {
                let date: Date?
                switch index {
                case 0:
                    date = validDate(
                        year: value(match, 1, in: text).flatMap(Int.init),
                        month: value(match, 2, in: text).flatMap(Int.init),
                        day: value(match, 3, in: text).flatMap(Int.init),
                        calendar: calendar
                    )
                case 1:
                    date = nextMonthDay(
                        month: value(match, 1, in: text).flatMap(Int.init),
                        day: value(match, 2, in: text).flatMap(Int.init),
                        startingAt: day,
                        calendar: calendar
                    )
                case 2:
                    let offsets = [
                        "大前天": -3, "前天": -2, "昨天": -1, "昨日": -1, "昨晚": -1, "yesterday": -1,
                        "今天": 0, "今日": 0, "今早": 0, "今晨": 0, "今晚": 0, "today": 0,
                        "明天": 1, "明日": 1, "明早": 1, "明晚": 1, "tomorrow": 1,
                        "后天": 2, "大后天": 3
                    ]
                    let word = value(match, 0, in: text)?.lowercased() ?? ""
                    date = offsets[word].flatMap { calendar.date(byAdding: .day, value: $0, to: day) }
                case 3:
                    date = weekdayDate(match, in: text, startingAt: day, calendar: calendar)
                case 5:
                    if let raw = value(match, 1, in: text), let target = number(raw), (1...31).contains(target) {
                        date = calendar.nextDate(after: day.addingTimeInterval(-1),
                                                 matching: DateComponents(day: target, hour: 0, minute: 0, second: 0),
                                                 matchingPolicy: .strict)
                    } else if let word = value(match, 2, in: text) {
                        let weekday = ["日", "天"].contains(word) ? 7 : number(word) ?? 0
                        date = calendar.date(byAdding: .day, value: (weekday - ((calendar.component(.weekday, from: day) + 5) % 7 + 1) + 7) % 7, to: day)
                    } else { date = value(match, 0, in: text) == "每天" ? day : nil }
                default:
                    let multiplier = value(match, 2, in: text) == "天" ? 1 : 7
                    date = value(match, 1, in: text).flatMap(number).flatMap { calendar.date(byAdding: .day, value: $0 * multiplier, to: day) }
                }
                if let date { candidates.append(DateMatch(range: match.range, date: date)) }
            }
        }
        return candidates.min { lhs, rhs in
            if lhs.range.location != rhs.range.location { return lhs.range.location < rhs.range.location }
            return lhs.range.length > rhs.range.length
        }
    }

    private static func weekdayDate(
        _ match: NSTextCheckingResult, in text: String, startingAt day: Date, calendar: Calendar
    ) -> Date? {
        let days = [
            "一": 0, "二": 1, "三": 2, "四": 3, "五": 4, "六": 5, "日": 6, "天": 6,
            "1": 0, "2": 1, "3": 2, "4": 3, "5": 4, "6": 5, "7": 6,
            "monday": 0, "tuesday": 1, "wednesday": 2, "thursday": 3, "friday": 4,
            "saturday": 5, "sunday": 6
        ]
        let prefix = (value(match, 1, in: text) ?? value(match, 3, in: text))?.lowercased()
        let word = (value(match, 2, in: text) ?? value(match, 4, in: text))?.lowercased() ?? ""
        guard let weekday = days[word] else { return nil }
        let weekdayToday = (calendar.component(.weekday, from: day) + 5) % 7
        var offset = weekday - weekdayToday

        switch prefix {
        case "下", "next": offset += 7
        case "上", "last": offset -= 7
        case "这", "本", "this": break
        default: if offset < 0 { offset += 7 }
        }
        return calendar.date(byAdding: .day, value: offset, to: day)
    }

    private static func validDate(year: Int?, month: Int?, day: Int?, calendar: Calendar) -> Date? {
        guard let year, let month, let day, year >= 1, (1...12).contains(month), (1...31).contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day))
        else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard parts.year == year, parts.month == month, parts.day == day else { return nil }
        return calendar.startOfDay(for: date)
    }

    private static func nextMonthDay(month: Int?, day: Int?, startingAt date: Date, calendar: Calendar) -> Date? {
        guard let month, let day else { return nil }
        let yearNow = calendar.component(.year, from: date)
        // Include a future leap day even when the current year has no February 29.
        for year in yearNow...(yearNow + 8) {
            if let candidate = validDate(year: year, month: month, day: day, calendar: calendar),
               candidate >= date { return candidate }
        }
        return nil
    }

    private static func number(_ text: String) -> Int? {
        if let number = Int(text) { return number }
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let parts = text.split(separator: "十", omittingEmptySubsequences: false)
        if parts.count == 2 {
            let tens = parts[0].isEmpty ? 1 : parts[0].first.flatMap { digits[$0] }
            let units = parts[1].isEmpty ? 0 : parts[1].first.flatMap { digits[$0] }
            guard parts[0].count <= 1, parts[1].count <= 1, let tens, let units else { return nil }
            return tens * 10 + units
        }
        let converted = text.compactMap { digits[$0].map(String.init) }
        return converted.count == text.count ? Int(converted.joined()) : nil
    }

    private static func isAction(_ text: String, capturedAt: Date) -> Bool {
        guard !text.hasSuffix("?"), !text.hasSuffix("？") else { return false }
        if matches(taskLead, in: text) { return true }

        let calendar = captureCalendar
        guard let match = dateMatch(in: text, capturedAt: capturedAt, calendar: calendar) else { return false }
        let prefix = (text as NSString).substring(to: match.range.location)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard prefix.isEmpty || ["在", "by", "on"].contains(prefix) else { return false }

        var remainder = substring(text, after: match.range)
        if let clock = firstMatch(clockPattern, in: remainder, options: .anchored) {
            remainder = substring(remainder, after: clock.range)
        }
        if let separator = firstMatch(taskSeparator, in: remainder) {
            remainder = substring(remainder, after: separator.range)
        }
        return matches(taskLead, in: remainder)
    }

    private static var captureCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private static func normalizedText(_ text: String) -> String {
        let narrow = text.folding(options: .widthInsensitive, locale: nil)
        let simplified = narrow.applyingTransform(StringTransform(rawValue: "Traditional-Simplified"), reverse: false) ?? narrow
        return simplified.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func foundLink(in text: String) -> URL? {
        let punctuation = CharacterSet(charactersIn: ".,!?;:。，！？；、")
        let pairedCharacters: [Character: Character] = [")": "(", "]": "[", "}": "{"]
        for match in allMatches(linkExpression, in: text) {
            guard let candidate = value(match, 0, in: text) else { continue }
            var cleaned = candidate.trimmingCharacters(in: punctuation)
            while let last = cleaned.last, let opening = pairedCharacters[last],
                  cleaned.filter({ $0 == last }).count > cleaned.filter({ $0 == opening }).count {
                cleaned.removeLast()
                cleaned = cleaned.trimmingCharacters(in: punctuation)
            }
            if let url = URL(string: cleaned), let webURL = validWebURL(url) { return webURL }
        }
        return nil
    }

    static func validWebURL(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    private static func removingLinks(from text: String) -> String {
        guard let expression = linkExpression else {
            return text
        }
        return expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: ""
        )
    }

    private static func allMatches(_ expression: NSRegularExpression?, in text: String) -> [NSTextCheckingResult] {
        return expression?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
    }

    private static func firstMatch(
        _ expression: NSRegularExpression?, in text: String, options: NSRegularExpression.MatchingOptions = []
    ) -> NSTextCheckingResult? {
        return expression?.firstMatch(in: text, options: options, range: NSRange(text.startIndex..., in: text))
    }

    private static func matches(_ expression: NSRegularExpression?, in text: String) -> Bool {
        firstMatch(expression, in: text) != nil
    }

    private static func value(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        value(text, in: match.range(at: index))
    }

    private static func value(_ text: String, in match: NSRange) -> String? {
        guard let range = Range(match, in: text) else { return nil }
        return String(text[range])
    }

    private static func substring(_ text: String, after range: NSRange) -> String {
        (text as NSString).substring(from: NSMaxRange(range))
    }
}

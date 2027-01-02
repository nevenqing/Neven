import Foundation

/// Reading projection only. Keep source identities for disclosure, editing and deletion.
struct DiaryStory {
    typealias Line = DiaryBrowser.Line

    struct Event: Identifiable {
        let anchor: Line
        var members: [Line]
        var related: [Line] = []
        // Temporal neighbours are a reading group, not evidence of a common topic.
        var byTime = false
        // Linked material has its own disclosure, never a second clock tick.
        var references: [Line] = []
        var referenceLabel: String {
            let kinds = references.compactMap { $0.sources.first.flatMap(DiaryActivity.init(rawValue:)) }
            let notes = kinds.filter { $0 == .watch || $0 == .note }.count
            let tasks = kinds.filter { $0 == .task || $0 == .createdTask }.count
            let saved = kinds.filter { $0 == .bookmark }.count
            let counts: [(Int, String)] = [(notes, "笔记"), (tasks, "任务"), (saved, "收藏")]
            let labels = counts.filter { $0.0 > 0 }.map { count, name in
                count == 1 ? name : "\(name) \(count)"
            }
            return "相关 · " + labels.joined(separator: "、")
        }
        var id: UUID { anchor.id }
        var clips: [Line] { members.filter { $0.sources.contains(DiaryActivity.ambient.rawValue) } }
        var recordingInterval: String? {
            let lines = clips
            guard lines.count > 1, let start = lines.first?.time, let end = lines.last?.time else { return nil }
            return start == end ? start : start + " – " + end
        }
        var originals: [Line] {
            (members + related).sorted { DiaryBrowser.timeRank($0.time) < DiaryBrowser.timeRank($1.time) }
        }
        var provenance: String {
            var counts = [String: Int]()
            let kinds = originals.map { line -> String in
                if DiaryLens.includesChat(line.sources) { return "聊天" }
                switch line.sources.first.flatMap(DiaryActivity.init(rawValue:)) {
                case .ambient: return "录音"
                case .calendar, .feishuCalendar: return "日程"
                case .task, .createdTask: return "任务"
                case .bookmark: return "收藏"
                default: return "笔记"
                }
            }
            var order = [String]()
            for kind in kinds {
                if counts[kind] == nil { order.append(kind) }
                counts[kind, default: 0] += 1
            }
            if order.count > 2 {
                let main = ["录音","聊天"].filter { counts[$0] != nil }
                let shown = Array((main + order.filter { !main.contains($0) }).prefix(2))
                let more = kinds.count - shown.reduce(0) { $0 + (counts[$1] ?? 0) }
                return (shown.map { "\(counts[$0] ?? 0) 条" + $0 } + ["另 \(more) 条"]).joined(separator: " · ")
            }
            return order.map { "\(counts[$0] ?? 0) 条" + $0 }.joined(separator: " · ")
        }

        // Keep the original wording, including negation, task status and uncertainty.
        var summary: String {
            let clips = self.clips
            if clips.count > 1 { return DiaryStory.excerpt(clips) }
            var excerpts = [String]()
            for line in (clips.isEmpty ? members : clips) {
                let text = line.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !excerpts.contains(text) else { continue }
                excerpts.append(text)
            }
            if excerpts.count > 3 || (excerpts.count > 2 && excerpts.joined().count > 108) { excerpts = [excerpts[0], excerpts[excerpts.count - 1]] }
            return excerpts.map { "。！？?!…".contains($0.last ?? " ") ? $0 : $0 + "。" }.joined()
        }
    }

    let groups: [UUID: [Event]]
    let ideas: [Line]
    private(set) var tucked: [Line] = []

    /// Select a complete, concrete utterance locally. Do not splice unrelated
    /// speech into a single sentence or remove an uncertain/negative qualifier.
    private static func excerpt(_ lines: [Line]) -> String {
        var best = "", highest = Int.min
        for line in lines {
            let text = line.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let size = text.count
            var score = min(size, 20) - max(0, size - 45) / 3
            for cue in ["确认了", "决定", "约好", "讨论了", "敲定", "谈妥", "负责", "达成一致", "完成了"] where text.contains(cue) {
                score += 8
            }
            for filler in ["然后", "那个", "就是", "的话", "这个", "嗯", "啊"] where text.contains(filler) {
                score -= 3
            }
            if score > highest { highest = score; best = text }
        }
        return best
    }

    // A stop is a unique visit ID, not a place name. Keep plans, deliberate
    // captures, linked evidence, ambiguous visits and untimed fragments apart.
    private static func batches(_ events: [Event]) -> [Event] {
        var output = [Event]()
        func ambientOnly(_ event: Event) -> Bool {
            event.related.isEmpty && event.members.allSatisfy {
                !$0.supplemental && $0.display?.mode != .show && $0.sources == [DiaryActivity.ambient.rawValue] && DiaryJourney.minute($0.time) != nil
            }
        }
        for item in events {
            guard let last = output.last, ambientOnly(item), ambientOnly(last),
                  last.members.count + item.members.count <= 8,
                  let first = DiaryJourney.minute(last.anchor.time),
                  let previous = DiaryJourney.minute(last.members.last?.time),
                  let next = DiaryJourney.minute(item.anchor.time),
                  let end = DiaryJourney.minute(item.members.last?.time),
                  (0...5).contains(next - previous), end - first <= 12 else {
                output.append(item)
                continue
            }
            output[output.count - 1].members += item.members
            output[output.count - 1].byTime = true
        }
        return output
    }

    static func canChooseDisplay(_ sources: [String]) -> Bool {
        sources.count == 1 && (DiaryLens.isCapture(sources) || sources.first == DiaryActivity.ambient.rawValue)
    }

    static func calendarOnly(_ sources: [String]) -> Bool {
        !sources.isEmpty && sources.allSatisfy {
            $0 == DiaryActivity.calendar.rawValue || $0 == DiaryActivity.feishuCalendar.rawValue
        }
    }

    static func calendarTitle(_ text: String) -> String {
        guard text.hasPrefix("日历安排「"), text.hasSuffix("」"), text.count > 6 else { return text }
        return String(text.dropFirst(5).dropLast())
    }

    static func body(_ line: Line) -> String {
        let text = line.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        if calendarOnly(line.sources) { return calendarTitle(text) }
        for prefix in ["记下笔记「","用手表记录「","收藏「","完成任务「","新建任务「"] where text.hasPrefix(prefix) && text.hasSuffix("」") {
            return String(text.dropFirst(prefix.count).dropLast())
        }
        return text
    }

    private static func thoughts(_ lines: [Line]) -> [Line] {
        var seen = Set<String>()
        return lines.filter { line in
            guard !line.supplemental, line.suggestedTask != true,
                  line.sources.isEmpty || line.sources.allSatisfy({ ["笔记","手表录音",DiaryBrowser.manual].contains($0) }) else { return false }
            let text = body(line)
            guard (8...180).contains(text.count),
                  !["提醒我","记得","待办","明天去","帮我"].contains(where: text.contains),
                  ["我想","觉得","如果","也许","是不是","能不能","应该","本质","真正","价值","关键","希望","为什么","不一定","意义","想法","不如"].contains(where: text.contains)
            else { return false }
            return seen.insert(text.lowercased().filter { $0.isLetter || $0.isNumber }).inserted
        }
    }

    // Topic matches require a distinctive phrase, never just clock or place.
    // Ignore stock capture prefixes, common verbs and connectors before comparing.
    private struct Topic {
        let minute: Int
        let grams: Set<String>
        let words: Set<String>
        init?(_ line: Line) {
            guard !line.supplemental, let minute = DiaryJourney.minute(line.time) else { return nil }
            self.minute = minute
            var text = String(DiaryStory.body(line).prefix(360)).lowercased()
            for word in ["讨论了","确认了","已经","今天","明天","下周","我们","决定","确定了","完成了","达成一致","产品","项目","客户","安排","会议","需要","一下","我负责","可以","方案","关于","记得","就是说","然后","这个","那个","的话","就是","什么","我觉得","对不对"] {
                text = text.replacingOccurrences(of: word, with: " ")
            }
            text = text.replacingOccurrences(of: #"(?:https?://|www\.)\S+"#, with: " ", options: .regularExpression)
            var pieces = Set<String>(), names = Set<String>()
            for part in text.split(whereSeparator: { !$0.isLetter }) {
                let chars = Array(part)
                if chars.allSatisfy(\.isASCII) {
                    if chars.count >= 4 { names.insert(String(part)) }
                } else if chars.count >= 3 {
                    for i in 2..<chars.count { pieces.insert(String(chars[(i - 2)...i])) }
                }
            }
            grams = pieces
            words = names
        }
        func relevance(_ other: Topic) -> Int {
            let distance = abs(minute - other.minute)
            let phrases = grams.intersection(other.grams).count
            let names = words.intersection(other.words).subtracting(["http","https","image","screenshot","test","meeting","notes","file"]).count
            let evidence = phrases + names * 2
            guard evidence >= 2, distance <= 90 || evidence >= 5 else { return 0 }
            return evidence * 10 + (distance <= 15 ? 2 : distance <= 90 ? 1 : 0)
        }
        func score(_ other: Topic) -> Int {
            guard abs(minute - other.minute) <= 90 else { return 0 }
            let n = grams.intersection(other.grams).count + 2 * words.intersection(other.words).count
            return n >= 2 ? n : 0
        }
    }

    init(_ journey: DiaryJourney, matchingLines: [UUID: Line] = [:], independent: Bool = false) {
        if independent {
            let review = Self.reading(journey, matching: matchingLines)
            groups = review.groups
            tucked = review.tucked
            ideas = review.ideas
            return
        }
        ideas = Self.thoughts(journey.highlights)
        var result = [UUID: [Event]]()
        var topics = [UUID: Topic]()
        var plans = [Line]()
        for block in journey.blocks {
            var events = [Event]()
            for line in block.lines {
                let single = Event(anchor: line, members: [line])
                guard journey.combine, let topic = Topic(matchingLines[line.id] ?? line) else { events.append(single); continue }
                if line.sources == [DiaryActivity.calendar.rawValue] || line.sources == [DiaryActivity.feishuCalendar.rawValue] {
                    plans.append(line)
                    events.append(single)
                    continue
                }
                // Match the first observation, never chain a whole day through weak links.
                var best: Int?, high = 0
                for i in events.indices.reversed() {
                    guard let candidate = topics[events[i].id] else { continue }
                    if topic.minute - candidate.minute > 90 { break }
                    if line.sources.contains(DiaryActivity.ambient.rawValue), !events[i].clips.isEmpty {
                        guard block.stop != nil, topic.minute - candidate.minute <= 25,
                              i == events.count - 1, events[i].members.count < 8 else { continue }
                    }
                    let score = candidate.score(topic)
                    if score > high { high = score; best = i }
                    else if score == high { best = nil }
                }
                if let best {
                    events[best].members.append(line)
                } else {
                    topics[line.id] = topic
                    events.append(single)
                }
            }
            result[block.id] = events
        }
        // Chat and calendar evidence may explain a scene, but never establish
        // physical presence. Keep unmatched plans in their own original position.
        var related = [UUID: [Line]](), linked = Set<UUID>()
        for line in journey.chats + plans {
            guard let topic = Topic(matchingLines[line.id] ?? line) else { continue }
            var winner: UUID?, high = 0
            for (id, candidate) in topics {
                let score = candidate.score(topic)
                if score > high { high = score; winner = id }
                else if score == high { winner = nil }
            }
            if let winner {
                related[winner, default: []].append(line)
                linked.insert(line.id)
            }
        }
        let visited = Set(journey.blocks.filter { $0.stop != nil }.map(\.id))
        for (key, events) in result {
            let visible = events.compactMap { item -> Event? in
                guard !linked.contains(item.id) else { return nil }
                var event = item
                event.related = related[event.id] ?? []
                return event
            }
            result[key] = journey.combine && visited.contains(key) ? Self.batches(visible) : visible
        }
        groups = result
    }
}

extension DiaryStory {
    struct Moment: Identifiable {
        let id: UUID
        let time: String?
        var stop: DiaryJourney.Stop?
        var recordings = 0
        var event: Event?
        var images = [DiaryPhoto]()
        var place: String?
        var isPlan: Bool { event.map { DiaryStory.calendarOnly($0.anchor.sources) } ?? false }
        var linkedPlan: Line?
    }

    func moments(in journey: DiaryJourney, photos: [DiaryPhoto]) -> [Moment] {
        var moments = [Moment]()
        var recordings = [UUID: Int]()
        for block in journey.blocks {
            if let stop = block.stop { recordings[stop.id, default: 0] += (groups[block.id] ?? []).reduce(0) { $0 + $1.clips.count } }
        }
        for stop in journey.stops {
            moments.append(.init(id: stop.id, time: stop.start < 0 ? "跨日" : stop.line.time,
                                 stop: stop, recordings: recordings[stop.id] ?? 0))
        }
        for block in journey.blocks {
            for event in groups[block.id] ?? [] {
                // Co-occurrence supplies context, never an assertion of attendance.
                var place: String?
                let sources = event.anchor.sources
                if (sources == [DiaryActivity.calendar.rawValue] || sources == [DiaryActivity.feishuCalendar.rawValue]),
                   let minute = DiaryJourney.minute(event.anchor.time) {
                    let stops = journey.stops.filter { $0.start <= minute && minute < $0.end }
                    if stops.count == 1, !stops[0].place.isEmpty { place = stops[0].place }
                }
                moments.append(.init(id: event.id, time: event.anchor.time, event: event, place: place))
            }
        }
        // Batch nearby photos only within one visit. Keep unmatched photos at
        // their true time, never infer an itinerary from an image.
        var lastStop: UUID?
        for photo in photos {
            let stop = photo.stopID(in: journey.stops)
            if let last = moments.last?.images.first, stop == lastStop,
               (0..<15).contains(photo.minute - last.minute) {
                moments[moments.count - 1].images.append(photo)
            } else {
                let place = journey.stops.first { $0.id == stop }?.place
                moments.append(.init(id: photo.removalID,
                                     time: photo.time, images: [photo], place: place))
            }
            lastStop = stop
        }
        func rank(_ moment: Moment) -> Int {
            if let stop = moment.stop { return stop.start * 2 }
            return DiaryBrowser.timeRank(moment.time)
        }
        return moments.sorted { rank($0) < rank($1) }
    }
}

/// The paper and the dial share the same evidence. A grouped recording may
/// span many minutes: the dial must still address the individual utterances.
/// A daypart is good enough for reading, never for moving the minute hand.
struct DiaryDayIndex {
    typealias Line = DiaryBrowser.Line
    struct Point: Identifiable {
        let id: UUID
        let minute: Int
        let line: Line?
        let photo: DiaryPhoto?
        let page: UUID
        var plan: Bool {
            line.map { DiaryStory.calendarOnly($0.sources) } ?? false
        }
        var source: String {
            if photo != nil { return photo?.screenshot == true ? "截屏" : "照片" }
            guard let line else { return "" }
            let label = DiaryBrowser.sources(line).map(DiaryBrowser.sourceLabel).joined(separator: " · ")
            return plan ? label + " · 日程安排" : label
        }
        var text: String {
            guard let line else { return "" }
            let body = DiaryStory.body(line)
            return body.isEmpty ? line.sentence : body
        }
        // Order a tie without dropping a second meeting, image or utterance.
        fileprivate var priority: Int {
            if plan { return 0 }
            if line?.visit != nil { return 1 }
            if let photo { return photo.screenshot ? 2 : 3 }
            return 4
        }
    }

    let pages: [DiaryStory.Moment]
    /// Lighting for reading follows the sorted passage, not the currently
    /// scrubbed playhead. An untimed entry inherits its surroundings only.
    let pageLights: [DiaryLight]
    private let pagePositions: [UUID: Int]
    let points: [Point]
    let marks: [Int]
    let stops: [DiaryJourney.Stop]
    let positions: [UUID: Int]

    init(_ journey: DiaryJourney, story: DiaryStory, photos: [DiaryPhoto]) {
        stops = journey.stops
        let pages = story.moments(in: journey, photos: photos)
        self.pages = pages
        var previous = DiaryLight.neutral
        var lastMinute = 0
        pageLights = pages.map { page in
            if let minute = DiaryJourney.minute(page.time) {
                lastMinute = minute
                previous = DiaryLight.at(minute)
            } else if let light = DiaryLight.reading(page.time, after: lastMinute) {
                previous = light
            }
            return previous
        }
        pagePositions = Dictionary(pages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        var points = [Point]()
        var seen = Set<UUID>()
        func insert(_ line: Line, page: UUID) {
            guard !line.supplemental, let minute = DiaryJourney.minute(line.time),
                  seen.insert(line.id).inserted else { return }
            points.append(.init(id: line.id, minute: minute, line: line, photo: nil, page: page))
        }
        for page in pages {
            if let event = page.event {
                for line in event.members + event.related { insert(line, page: page.id) }
            } else if let stop = page.stop, stop.start >= 0 {
                insert(stop.line, page: page.id)
            }
            for photo in page.images where (0..<1440).contains(photo.minute) {
                let id = photo.removalID
                if seen.insert(id).inserted {
                    points.append(.init(id: id, minute: photo.minute, line: nil, photo: photo, page: page.id))
                }
            }
        }
        // Mixed-source pages fold chat into a separate reading view. It still
        // belongs on the clock, including chat with no topic match.
        for line in journey.chats { insert(line, page: line.id) }
        points.sort { ($0.minute, $0.priority) < ($1.minute, $1.priority) }
        self.points = points
        positions = Dictionary(uniqueKeysWithValues: points.enumerated().map { ($1.id, $0) })
        marks = Set(points.map(\.minute)).sorted()
    }

    struct Timeline {
        let upcoming: [DiaryStory.Moment] // nearest first, including simultaneous plans
        let history: [DiaryStory.Moment]
    }

    func timeline(until minute: Int) -> Timeline {
        var timed = [DiaryStory.Moment](), upcoming = [DiaryStory.Moment](), other = [DiaryStory.Moment]()
        for page in pages {
            if let exact = DiaryJourney.minute(page.time), exact > minute, page.stop == nil {
                if page.isPlan { upcoming.append(page) }
                else { other.append(page) }
            } else if page.stop != nil || DiaryLight.reading(page.time) != nil {
                timed.append(page)
            } else {
                other.append(page)
            }
        }
        timed.reverse()
        // A daypart sorts at its far edge, but "上午" is not evidence
        // something happened after the last known minute of this morning.
        if let newest = timed.firstIndex(where: { DiaryJourney.minute($0.time) != nil }),
           newest > 0,
           DiaryBrowser.timeRank(timed[0].time) >= minute * 2,
           DiaryLandmark(timed[0])?.period == DiaryLandmark(timed[newest])?.period {
            timed.insert(timed.remove(at: newest), at: 0)
        }
        // A phone may contribute local calendar entries after the Mac digest.
        // Match only actual, uniquely identified observations. Proximity or
        // presence at a location cannot establish attendance.
        var matching = [Int: [Int]]()
        for p in timed.indices where timed[p].isPlan {
            guard let plan = timed[p].event, plan.references.isEmpty,
                  let at = DiaryJourney.minute(plan.anchor.time) else { continue }
            let title = DiaryStory.body(plan.anchor)
            guard title != plan.anchor.sentence, title.count >= 4 else { continue }
            let hits = timed.indices.filter { i in
                guard !timed[i].isPlan, let event = timed[i].event else { return false }
                return event.members.contains { row in
                    guard let time = DiaryJourney.minute(row.time), abs(time - at) <= 15, time <= minute,
                          row.suggestedTask != true,
                          row.sources == [DiaryActivity.ambient.rawValue] || DiaryLens.includesChat(row.sources),
                          !row.sources.contains(DiaryActivity.feishuCalendar.rawValue),
                          !row.sources.contains(DiaryActivity.calendar.rawValue) else { return false }
                    return row.sentence.localizedCaseInsensitiveContains(title)
                }
            }
            if hits.count == 1 { matching[hits[0], default: []].append(p) }
        }
        var folded = Set<UUID>()
        for (i, plans) in matching where plans.count == 1 {
            let plan = timed[plans[0]]
            timed[i].linkedPlan = plan.event?.anchor
            folded.insert(plan.id)
        }
        return Timeline(upcoming: upcoming, history: timed.filter { !folded.contains($0.id) } + other)
    }

    func page(for point: Point) -> DiaryStory.Moment? { pagePositions[point.page].map { pages[$0] } }

    func light(for page: DiaryStory.Moment) -> (sky: DiaryLight, boundary: Bool, seed: Int) {
        guard let i = pagePositions[page.id] else { return (.neutral, false, 0) }
        let light = pageLights[i]
        return (light, i > 0 && pageLights[i - 1].night != light.night, i)
    }

    func inChat(_ point: Point) -> Bool {
        pagePositions[point.page] == nil && DiaryLens.includesChat(point.line?.sources ?? [])
    }

    func place(at minute: Int) -> String? {
        let matches = stops.filter { $0.start <= minute && minute < $0.end }
        return matches.count == 1 ? matches[0].place : nil
    }

    /// No upcoming plan or later record can leak into "now". When there is
    /// no observation, show the calendar explicitly as a plan.
    func latest(until minute: Int) -> Point? {
        guard let last = position(at: minute) else { return nil }
        if !points[last].plan { return points[last] }
        return points[...last].last(where: { !$0.plan }) ?? points[last]
    }

    func position(at minute: Int) -> Int? {
        var start = 0, end = points.count
        while start < end {
            let mid = (start + end) / 2
            if points[mid].minute <= minute { start = mid + 1 } else { end = mid }
        }
        return start > 0 ? start - 1 : nil
    }

    func point(at minute: Int, preferred: UUID?) -> Point? {
        if let preferred, let index = positions[preferred], points[index].minute == minute { return points[index] }
        return position(at: minute).map { points[$0] }
    }

    func neighbor(from minute: Int, preferred: UUID?, direction: Int) -> Point? {
        let index = preferred.flatMap { positions[$0] }.flatMap { points[$0].minute == minute ? $0 : nil }
        let next: Int
        if let index { next = index + direction }
        else if direction < 0 { next = position(at: minute - 1) ?? -1 }
        else { next = (position(at: minute) ?? -1) + 1 }
        return points.indices.contains(next) ? points[next] : nil
    }

    /// The full day fits in one line. Lift the finger during a horizontal
    /// scrub to zoom around its current position, keeping the minute fixed.
    struct Scale: Equatable {
        let start: Int
        let span: Int
        static let day = Scale(start: 0, span: 1440)

        func minute(at fraction: Double) -> Int {
            min(1439, start + Int((min(1, max(0, fraction)) * Double(span)).rounded()))
        }

        func fraction(_ minute: Int) -> Double { Double(minute - start) / Double(span) }

        static func detail(at fraction: Double, width: Double) -> Scale {
            let span = min(420, max(60, Int(width)))
            let anchor = day.minute(at: fraction)
            let center = Int((min(1, max(0, fraction)) * Double(span)).rounded())
            return .init(start: min(1440 - span, max(0, anchor - center)), span: span)
        }
    }

    static func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}

// Classify only the reading copy. IDs, times, evidence and the editor's text
// stay intact. No remote call or attachment read in the scroll path.
private extension DiaryStory {
    enum Role { case event, memory, context, tucked }

    static func role(_ line: Line) -> Role {
        guard !line.supplemental, line.sources.count == 1,
              let source = DiaryActivity(rawValue: line.sources[0]),
              source != .calendar && source != .feishuCalendar && source != .visit else { return .event }
        switch line.display?.mode {
        case .hide: return .tucked
        case .show: return .event
        default: break
        }
        if line.suggestedTask == true { return .event }
        let body = body(line).trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = body.lowercased()
        let key = lower.filter { $0.isLetter || $0.isNumber }
        if key.isEmpty || !key.contains(where: \.isLetter) ||
            ["测试","测试一下","test","未命名","未命名记录","无标题","新建笔记","一张图片","暂无内容","待办","收到","好的","ok","链接"].contains(key) ||
            lower.range(of: #"^(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/\S*)?$"#, options: .regularExpression) != nil ||
            ["验证码","复制打开抖音","复制此链接","复制这条信息"].contains(where: lower.contains) ||
            lower.range(of: #"^(?:(?:截图|截屏|屏幕快照|screenshot|img|image|文件|图片|附件)[\d\s_./年月日·:：-]*(?:\.\w+)?|(?:https?://|www\.)\S+|[^\n]+\.(?:png|jpe?g|heic|gif|mov|mp4))$"#,
                        options: .regularExpression) != nil { return .tucked }
        switch source {
        case .ambient:
            // Continuous, repetitive speech fragments without punctuation
            // shouldn't displace a clear observation in the day or its replay.
            let repeats = body.filter { "我你他她嗯啊呃".contains($0) }.count
            if key.count >= 30 && repeats >= 5 && repeats * 10 >= key.count &&
                !body.contains(where: { "。！？、，：!?,".contains($0) }) { return .tucked }
            return key.count < 3 ? .tucked : .event
        case .bookmark, .createdTask:
            return .context
        case .task:
            let milestone = ["签约","发布","交付","上线","通过","签署","拿到","面试","验收","提交","搬家","毕业"].contains(where: body.contains)
            return milestone || key.count >= 10 ? .memory : .context
        case .watch, .note:
            if ["提醒我","记得","明天去","待办"].contains(where: body.hasPrefix) { return .context }
            let personal = ["第一次","想法","感动","真好","难过","开心","想你","喜欢","下雪","决定","终于","今天"].contains(where: body.contains)
            return personal || key.count >= 6 ? .memory : .context
        default: return .event
        }
    }

    struct Reading {
        var groups = [UUID: [Event]]()
        var tucked = [Line]()
        var ideas = [Line]()
    }

    static func reading(_ journey: DiaryJourney, matching: [UUID: Line]) -> Reading {
        var result = Reading()
        var roles = [UUID: Role]()
        var topics = [UUID: Topic]()
        var seen = [String: Int]()
        // Ignore punctuation differences between the watch and the imported
        // note. For equal timestamps use a stable ID, independent of sync order.
        let lines = journey.blocks.flatMap(\.lines).sorted {
            let a = DiaryBrowser.timeRank($0.time), b = DiaryBrowser.timeRank($1.time)
            return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
        }
        var memories = [Line](), references = [Line]()
        for row in lines {
            let line = matching[row.id] ?? row
            var role = row.display == nil ? Self.role(line) : Self.role(row)
            if (role == .memory || role == .context),
               let minute = DiaryJourney.minute(row.time) {
                let source = row.sources[0]
                let kind = source == DiaryActivity.watch.rawValue ? DiaryActivity.note.rawValue : source
                let key = kind + ":" + body(line).lowercased().filter { $0.isLetter || $0.isNumber }
                if let previous = seen[key], abs(minute - previous) <= 1 { role = .tucked }
                else { seen[key] = minute }
            }
            roles[row.id] = role
            if role == .memory { memories.append(row) }
            if role == .context { references.append(row) }
        }
        // Find one strong direct match. No link by clock/place alone, no
        // transitive grouping, and no guess between equally credible events.
        var links = [UUID: [Line]]()
        var linked = Set<UUID>()
        if !memories.isEmpty || !references.isEmpty {
            for row in lines where roles[row.id] != .tucked {
                topics[row.id] = Topic(matching[row.id] ?? row)
            }
            // Only score anchors that share a token. No all-pairs scan on long recording days.
            var candidates = [String: Set<UUID>]()
            func index(_ line: Line) {
                guard let topic = topics[line.id] else { return }
                for token in topic.grams.union(topic.words) { candidates[token, default: []].insert(line.id) }
            }
            func link(_ item: Line) {
                guard let source = topics[item.id] else { return }
                var best: UUID?, high = 0
                var matches = Set<UUID>()
                for token in source.grams.union(source.words) {
                    if let ids = candidates[token] { matches.formUnion(ids) }
                }
                for id in matches {
                    guard let target = topics[id] else { continue }
                    let rank = source.relevance(target)
                    if rank > high { high = rank; best = id }
                    else if rank == high { best = nil }
                }
                if let best {
                    links[best, default: []].append(item)
                    linked.insert(item.id)
                }
            }
            for line in lines where roles[line.id] == .event { index(line) }
            for item in memories { link(item) }
            for item in memories where !linked.contains(item.id) { index(item) }
            for item in references { link(item) }
        }
        result.tucked = lines.filter {
            roles[$0.id] == .tucked || (roles[$0.id] == .context && !linked.contains($0.id))
        }
        result.ideas = thoughts(lines.filter { roles[$0.id] != .tucked && roles[$0.id] != .context })
        for block in journey.blocks {
            let groups = batches(block.lines.map { Event(anchor: $0, members: [$0]) })
            result.groups[block.id] = groups.compactMap { batch in
                let kept = batch.members.filter { line in
                    (roles[line.id] == .event || roles[line.id] == .memory) && !linked.contains(line.id)
                }
                guard let first = kept.first else { return nil }
                var event = Event(anchor: first, members: kept, byTime: kept.count > 1)
                event.references = kept.flatMap { links[$0.id] ?? [] }.sorted {
                    DiaryBrowser.timeRank($0.time) < DiaryBrowser.timeRank($1.time)
                }
                return event
            }
        }
        return result
    }
}

import SwiftUI
import MapKit

enum DiaryLens: String, CaseIterable {
    case day = "这一天", chat = "聊天", records = "主动记录"

    static func isCapture(_ sources: [String]) -> Bool {
        sources.contains { source in
            switch DiaryActivity(rawValue: source) {
            case .note, .watch, .bookmark, .task, .createdTask: return true
            default: return false
            }
        }
    }

    static func includesChat(_ sources: [String]) -> Bool {
        sources.contains("微信") || sources.contains("飞书")
    }

    func accepts(_ sources: [String]) -> Bool {
        switch self {
        case .day: return true
        case .chat: return Self.includesChat(sources)
        case .records:
            return sources.isEmpty || Self.isCapture(sources) || sources.contains(DiaryBrowser.manual) || sources.contains("随手记")
        }
    }

    var empty: String {
        switch self {
        case .day: "这一天还没有日记"
        case .chat: "这一天没有微信或飞书记录"
        case .records: "这一天没有主动记录"
        }
    }
}

struct DiaryLensPicker: View {
    @Binding var selection: DiaryLens

    var body: some View {
        Picker("日记视图", selection: $selection) {
            ForEach(DiaryLens.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden().pickerStyle(.segmented)
        .accessibilityIdentifier("diaryLens")
    }
}

/// A presentation of one day. Nothing here writes back to the journal or
/// changes a source ID. A visit is evidence of the phone's location only.
struct DiaryJourney {
    typealias Line = DiaryBrowser.Line
    typealias Visit = CaptureBrowseCatalog.DiaryVisit

    struct Stop: Identifiable, Equatable {
        let line: Line
        let place: String
        let start: Int
        let end: Int
        var number = 0
        var id: UUID { line.id }
        var coordinate: CLLocationCoordinate2D? {
            guard let cell = line.visit?.cell else { return nil }
            let point = CLLocationCoordinate2D(latitude: Double(cell.latitudeHundredths) / 100,
                                               longitude: Double(cell.longitudeHundredths) / 100)
            return CLLocationCoordinate2DIsValid(point) ? point : nil
        }
        var interval: String {
            func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
            return (start < 0 ? "延续至 " : clock(start) + " – ") + clock(min(1440, end))
        }

        init?(_ line: Line, offset: Int = 0) {
            guard line.sources.contains(DiaryActivity.visit.rawValue),
                  let minute = DiaryJourney.minute(line.time),
                  let visit = line.visit ?? Self.legacy(line.sentence),
                  (10..<10080).contains(visit.minutes) else { return nil }
            self.line = line
            start = minute - offset
            end = start + visit.minutes
            place = visit.place.isEmpty ? "未命名地点" : visit.place
        }

        // Only recognize the exact former app-generated template. Free text
        // mentioning a place or a time must never create a location.
        static func legacy(_ text: String) -> Visit? {
            let halves = text.components(separatedBy: "停留了约 ")
            guard halves.count == 2, halves[0].hasPrefix("在"), halves[1].hasSuffix("。") else { return nil }
            let name: String
            if halves[0] == "在一处地点" { name = "" }
            else if halves[0].hasSuffix("附近") { name = String(halves[0].dropFirst().dropLast(2)) }
            else { return nil }
            let fields = halves[1].dropLast().split(separator: " ")
            guard [2,4].contains(fields.count), let first = Int(fields[0]), (0..<10080).contains(first) else { return nil }
            if fields.count == 2, fields[1] == "分钟" { return .init(place: name, minutes: first) }
            guard fields[1] == "小时" else { return nil }
            if fields.count == 2 { return .init(place: name, minutes: first * 60) }
            guard let rest = Int(fields[2]), (0..<60).contains(rest), fields[3] == "分钟" else { return nil }
            return .init(place: name, minutes: first * 60 + rest)
        }
    }

    struct Block: Identifiable {
        let id: UUID
        let stop: Stop?
        var lines: [Line]
        var recordingCount: Int { lines.filter { $0.sources.contains(DiaryActivity.ambient.rawValue) }.count }
    }

    let blocks: [Block]
    let stops: [Stop]
    let chats: [Line]
    let highlights: [Line]
    let summaryLines: [Line]
    let combine: Bool

    static func minute(_ label: String?) -> Int? {
        guard let label else { return nil }
        let parts = label.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let hour = Int(parts[0]), let min = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(min) else { return nil }
        return hour * 60 + min
    }

    // Resolve only on an explicit click, using the same stable IDs as
    // LocalTimeline. Never associate records by title, even in older diaries.
    static func original(_ id: UUID, day: String, records: [Capture]) -> UUID? {
        guard let date = DiaryBrowser.date(day),
              let span = DiaryBrowser.calendar.dateInterval(of: .day, for: date) else { return nil }
        for record in records {
            let created = record.createdAt >= span.start && record.createdAt < span.end
            let completed = record.taskCompletedAt.map { $0 >= span.start && $0 < span.end } ?? false
            guard created || completed else { continue }
            for prefix in ["capture:", "created-task:", "watch-task:"] {
                if Line.plannedID(prefix + record.id.uuidString) == id { return record.id }
            }
        }
        return nil
    }

    static func carryOver(day: String, previous: (String) -> [Line]) -> [Stop] {
        guard let date = DiaryBrowser.date(day) else { return [] }
        return (1...7).flatMap { distance -> [Stop] in
            guard let prior = DiaryBrowser.calendar.date(byAdding: .day, value: -distance, to: date) else { return [] }
            return previous(DiaryBrowser.key(prior)).compactMap {
                guard !$0.supplemental, $0.display?.mode != .hide,
                      let stop = Stop($0, offset: distance * 1440), stop.end > 0 else { return nil }
                return stop
            }
        }
    }

    init(lines: [Line], carry: [Stop] = [], foldChats: Bool = true) {
        combine = foldChats
        let sorted = lines.sorted { DiaryBrowser.timeRank($0.time) < DiaryBrowser.timeRank($1.time) }
        let canFold = foldChats && sorted.contains { !DiaryLens.includesChat($0.sources) }
        func folded(_ line: Line) -> Bool {
            canFold && DiaryLens.includesChat(line.sources) && !line.sources.contains(DiaryActivity.calendar.rawValue)
                && !line.sources.contains(DiaryActivity.feishuCalendar.rawValue)
        }
        chats = sorted.filter(folded)
        summaryLines = sorted
        let events = sorted.filter { !folded($0) }
        highlights = events.filter { !$0.sources.contains(DiaryActivity.visit.rawValue) }
        let continued = carry.sorted { $0.start < $1.start }
        var locations = continued + events.compactMap { Stop($0) }
        let visitIDs = Set(locations.map(\.id))
        var groups = [Block]()
        var number = 0
        var used = Set<UUID>()
        func addStop(_ index: Int) {
            guard used.insert(locations[index].id).inserted else { return }
            number += 1
            locations[index].number = number
            groups.append(.init(id: locations[index].id, stop: locations[index], lines: []))
        }
        // Only a unique half-open time interval is a match. Never attach a
        // neighbouring recording, a calendar plan or an approximate daypart.
        // A visit is already confirmed. Preserve its midnight-to-departure
        // segment even if the only new observations arrive from PhotoKit later.
        for i in continued.indices { addStop(i) }
        var assigned = [UUID: Int]()
        for line in events where !visitIDs.contains(line.id) {
            guard let time = Self.minute(line.time),
                  line.sources.contains(DiaryActivity.ambient.rawValue) || DiaryLens.records.accepts(line.sources) else { continue }
            let indices = locations.indices.filter { locations[$0].start <= time && time < locations[$0].end }
            if indices.count == 1 { assigned[line.id] = indices[0] }
        }
        for line in events {
            if visitIDs.contains(line.id), let index = locations.firstIndex(where: { $0.id == line.id }) {
                addStop(index)
            } else if let index = assigned[line.id] {
                addStop(index)
                if groups.last?.stop?.id == locations[index].id {
                    groups[groups.count - 1].lines.append(line)
                } else {
                    // A plan or unknown time interrupted the group. Resume
                    // under the same stop number without duplicating the visit.
                    groups.append(.init(id: line.id, stop: locations[index], lines: [line]))
                }
            } else if !groups.isEmpty && groups.last?.stop == nil {
                groups[groups.count - 1].lines.append(line)
            } else {
                groups.append(.init(id: line.id, stop: nil, lines: [line]))
            }
        }
        stops = locations.filter { used.contains($0.id) }.sorted { $0.number < $1.number }
        blocks = groups
    }
}

/// The vertical rail stops at the edge of each glyph, including in dark mode.
struct DiaryRail: View {
    let first: Bool
    let last: Bool
    let center: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(first ? Color.clear : Color.accentColor.opacity(0.20))
                .frame(height: max(0, center - 12))
            Color.clear.frame(height: 24)
            Rectangle().fill(last ? Color.clear : Color.accentColor.opacity(0.20))
        }
        .frame(width: 1)
        .accessibilityHidden(true)
    }
}

extension DiaryActivity {
    var sidebarIcon: SidebarIcon {
        switch self {
        case .feishuCalendar: .brand(.feishu)
        case .createdTask: .action(.boxEmpty)
        case .task: .action(.boxDone)
        default: .activity(symbol)
        }
    }
}

struct DiaryMarker: View {
    let symbol: String
    var sources: [String] = []

    init(symbol: String, sources: [String] = []) {
        self.symbol = symbol
        self.sources = sources
    }

    init(sources: [String]) {
        self.init(symbol: Self.symbol(for: sources), sources: sources)
    }

    static func symbol(for sources: [String]) -> String {
        // The primary observation owns the marker even if it also has a calendar reference.
        if DiaryLens.includesChat(sources) { return "bubble.left.and.bubble.right" }
        let activities = sources.compactMap(DiaryActivity.init(rawValue:))
        let primary = activities.first { $0 != .calendar && $0 != .feishuCalendar } ?? activities.first
        switch primary {
        case .createdTask: return "square"
        case .task: return "checkmark.square"
        case nil: return "square.and.pencil"
        default: return primary?.symbol ?? "note.text"
        }
    }

    var body: some View {
        let brands = Set(sources.compactMap(ChatSourceBrand.init(rawValue:)))
        Group {
            if brands.count == 2 {
                ZStack {
                    ChatSourceBrand.wechat.glyph(14).offset(x: -4, y: -3)
                    ChatSourceBrand.feishu.glyph(14).offset(x: 4, y: 3)
                }
            } else if let brand = brands.first {
                brand.glyph(18)
            } else if symbol == DiaryActivity.feishuCalendar.symbol && sources.contains(DiaryActivity.feishuCalendar.rawValue) {
                ChatSourceBrand.feishu.glyph(18)
            } else {
                SidebarIcon.activity(symbol).glyph(17, selected: false).foregroundStyle(.tint)
            }
        }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

extension DiaryStory.Moment {
    var markerSymbol: String {
        if stop != nil { return DiaryActivity.visit.symbol }
        if !images.isEmpty { return "photo" }
        return DiaryMarker.symbol(for: event?.anchor.sources ?? [])
    }
}

private struct JourneyNumber: View {
    let number: Int
    var body: some View {
        Text(String(number)).font(.caption.bold().monospacedDigit())
            .padding(.horizontal, 5).frame(minWidth: 24, minHeight: 24)
            .foregroundStyle(.white).background(Color.accentColor, in: Capsule())
    }
}

private struct JourneyMap: View {
    let stops: [DiaryJourney.Stop]
    let jump: (UUID) -> Void
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let mapped = stops.filter { $0.coordinate != nil }
        VStack(alignment: .leading, spacing: 8) {
            if !mapped.isEmpty {
                Map(interactionModes: expanded ? [.pan, .zoom] : []) {
                    ForEach(mapped) { stop in
                        if let point = stop.coordinate {
                            Annotation(stop.place, coordinate: point) {
                                Button { jump(stop.id) } label: {
                                    JourneyNumber(number: stop.number)
                                        .overlay { Capsule().strokeBorder(.white, lineWidth: 1.5) }
                                        .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
                                        .frame(width: 44, height: 44)
                                }.buttonStyle(.plain).accessibilityLabel("跳至" + stop.place)
                            }.annotationTitles(.hidden)
                        }
                    }
                }
                .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll, showsTraffic: false))
                .mapControls { }
                .frame(height: expanded ? 316 : (mapped.count == 1 ? 122 : 178))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        (expanded ? NevenActionIcon.collapse : .expand).image(17)
                            .frame(width: 32, height: 32).background(.regularMaterial, in: Circle()).padding(6)
                    }.buttonStyle(.plain).accessibilityLabel(expanded ? "收起地图" : "展开地图")
                }
                .id(mapped.map(\.id))
                .accessibilityLabel("大致停留位置，数字表示先后顺序")
            }
            if stops.count > 1 || !mapped.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(stops) { stop in
                            if stop.number > 1 {
                                NevenActionIcon.forward.image(12).foregroundStyle(.tertiary)
                            }
                            Button { jump(stop.id) } label: {
                                HStack(spacing: 6) {
                                    JourneyNumber(number: stop.number)
                                    Text(stop.place).lineLimit(1).font(.callout.weight(.medium))
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityHint(stop.interval)
                        }
                    }
                }.scrollIndicators(.hidden)
            }
        }
    }
}

// A change to the calendar selection invalidates the outer stream. Keep the
// expensive topic grouping scoped to its visible day and its actual inputs.
private final class DiaryProjection {
    private var lines: [DiaryBrowser.Line] = []
    private var stops: [DiaryJourney.Stop] = []
    private var matching: [UUID: DiaryBrowser.Line] = [:]
    private var combine = false
    private var independent = false
    private var story: DiaryStory?
    private var photos: [DiaryPhoto] = []
    private var clock: DiaryDayIndex?

    func prepare(_ journey: DiaryJourney, _ originals: [UUID: DiaryBrowser.Line], independent: Bool) -> DiaryStory {
        if let story, self.independent == independent, combine == journey.combine, lines == journey.summaryLines,
           stops == journey.stops, matching == originals { return story }
        lines = journey.summaryLines
        stops = journey.stops
        combine = journey.combine
        matching = originals
        self.independent = independent
        let next = DiaryStory(journey, matchingLines: originals, independent: independent)
        story = next
        clock = nil
        return next
    }

    func index(_ journey: DiaryJourney, story: DiaryStory, photos: [DiaryPhoto]) -> DiaryDayIndex {
        if let clock, self.photos == photos { return clock }
        self.photos = photos
        let next = DiaryDayIndex(journey, story: story, photos: photos)
        clock = next
        return next
    }
}

struct DiaryDisplayMenu: View {
    typealias Mode = CaptureBrowseCatalog.DiaryDisplay.Mode
    let current: Mode?
    let apply: (Mode) -> Void

    var body: some View {
        if current != .show { Button("在这一天单独展示") { apply(.show) } }
        if current != .hide { Button("从时间轴收起") { apply(.hide) } }
        if let current, current != .automatic { Button("恢复自动判断") { apply(.automatic) } }
    }
}

struct DiaryRemoval {
    let day: String
    let id: UUID
    let sentence: String
}

extension View {
    func diaryRemoval(_ target: Binding<DiaryRemoval?>, perform: @escaping (DiaryRemoval) -> Void) -> some View {
        alert("删除这条日记记录？", isPresented: Binding(
            get: { target.wrappedValue != nil }, set: { if !$0 { target.wrappedValue = nil } }
        ), presenting: target.wrappedValue) { item in
            Button("删除", role: .destructive) { perform(item) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("「\(item.sentence.prefix(60))\(item.sentence.count > 60 ? "…" : "")」\n只删除日记中的这一条，保留来源内容。")
        }
    }
}

struct DiaryJourneyView<Rows: View>: View {
    let journey: DiaryJourney
    let photoDay: String
    var examples: [DiaryPhoto] = []
    var emptyHint: String? = nil
    var matchingLines: [UUID: DiaryBrowser.Line] = [:]
    var context: DiaryDayContext? = nil
    var sourceMarker: ((UUID) -> AnyView?)? = nil
    let jump: (UUID) -> Void
    let showChat: () -> Void
    @ViewBuilder let rows: ([DiaryBrowser.Line], Bool) -> Rows
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var photoStart: UUID?
    @State private var showMap = false
    @State private var showPlans = false
    @State private var planToReveal: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = Set<UUID>()
    @State private var reveal: DiaryRevelation?
    @State private var projection = DiaryProjection()
    @Environment(\.diaryDimmed) private var dimmed
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        DiaryPhotoAccess(day: photoDay, examples: examples) { photos in
            let story = projection.prepare(journey, matchingLines, independent: context != nil)
            if let context {
                let index = projection.index(journey, story: story, photos: photos.filter { !$0.screenshot })
                let screens = photos.filter(\.screenshot)
                if context.current {
                    TimelineView(.everyMinute) { tick in
                        paper(context, story: story, index: index, screens: screens, minute: DiaryActivity.minute(tick.date))
                    }
                } else {
                    paper(context, story: story, index: index, screens: screens, minute: 1439)
                }
            } else {
                presentation(story, photos: photos)
            }
        }
    }

    private func paper(_ context: DiaryDayContext, story: DiaryStory, index: DiaryDayIndex,
                       screens: [DiaryPhoto], minute: Int) -> some View {
        let page = index.timeline(until: minute)
        let route: (UUID) -> Void = { id in
            if !showPlans && page.upcoming.dropFirst().contains(where: { $0.id == id }) {
                showPlans = true
                planToReveal = id
            } else {
                showOriginal(page.history.first(where: { $0.linkedPlan?.id == id })?.id ?? id)
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            DiaryClockStage(context: context, index: index, minuteNow: minute, jump: route, showChat: showChat)
            if page.history.isEmpty, page.upcoming.isEmpty, let emptyHint {
                Text(emptyHint).font(.callout).foregroundStyle(.secondary)
                    .padding(.vertical, 10).diaryPaper()
            }
            if !journey.stops.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    links.font(.footnote)
                    if showMap { JourneyMap(stops: journey.stops, jump: jump) }
                }.diaryPaper().padding(.bottom, 12)
            }
            if context.current {
                nowBoundary(page.upcoming, minute: minute)
                    .onChange(of: context.reset) { _, reset in
                        if reset != nil { showPlans = false; planToReveal = nil }
                    }
                    .task(id: planToReveal) {
                        guard let id = planToReveal else { return }
                        await Task.yield()
                        guard !Task.isCancelled, showPlans else { return }
                        showOriginal(id)
                        planToReveal = nil
                    }
            }
            timeline(page.history, index: index).diaryPaper()
                .modifier(DiaryFramePresentation(
                    showing: Binding(get: { photoStart != nil }, set: { if !$0 { photoStart = nil } }),
                    context: context, index: index, start: photoStart, still: true
                ) { point in
                    if index.inChat(point) { showChat() } else { route(point.page) }
                })
            if !story.ideas.isEmpty {
                ideas(story).diaryPaper().padding(.top, 6)
            }
            if !story.tucked.isEmpty || !screens.isEmpty {
                DiaryRecordFold(title: "已收起的记录 · \(story.tucked.count + screens.count)", identifier: "diaryTucked") {
                    DiaryPhotoStrip(photos: screens)
                    rows(story.tucked, false)
                }.diaryPaper().padding(.top, 6)
            }
        }.frame(maxWidth: .infinity)
    }

    private func nowBoundary(_ plans: [DiaryStory.Moment], minute: Int) -> some View {
        let light = DiaryLight.at(minute).tintPaper(dark: dimmed, contrast: contrast == .increased)
        let shown = showPlans ? Array(plans.reversed()) : Array(plans.prefix(1))
        return VStack(alignment: .leading, spacing: 0) {
            if !plans.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text("接下来").font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 6)
                        if plans.count > 1 {
                            Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { showPlans.toggle() }
                            } label: {
                                HStack(spacing: 5) {
                                    Text(showPlans ? "收起" : "另有 \(plans.count - 1) 项")
                                    NevenActionIcon.down.image(12).rotationEffect(.degrees(showPlans ? 180 : 0))
                                }
                                .font(.footnote.weight(.medium))
                                .frame(minWidth: 44, minHeight: NevenActionIcon.target)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(.tint)
                            .accessibilityIdentifier("diaryUpcoming")
                            .accessibilityValue(showPlans ? "已展开" : "已收起")
                            .accessibilityHint("今天还有 \(plans.count) 项日程")
                        }
                    }.frame(minHeight: 32)
                    timeline(shown, upcoming: true)
                }
                .padding(.horizontal, 12).padding(.top, 3)
                .background(light.accent.opacity(dimmed ? 0.10 : 0.055), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, -12)
            }
            DiaryNowRule(minute: minute, timed: !plans.isEmpty)
        }.diaryPaper().diaryLight(light)
    }

    private func showOriginal(_ id: UUID) {
        reveal = DiaryRevelation(page: id)
        if journey.stops.contains(where: { $0.id == id }) { expanded.insert(id) }
        jump(id)
    }

    private var links: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            if !journey.stops.isEmpty {
                Button { showMap.toggle() } label: {
                    HStack(spacing: 4) {
                        NevenActionIcon.map.label("\(journey.stops.count) 处停留")
                        (showMap ? NevenActionIcon.up : .down).image(13)
                    }.frame(minHeight: NevenActionIcon.target).contentShape(Rectangle())
                }
            }
            if context == nil && !typeSize.isAccessibilitySize { Spacer() }
            if !journey.chats.isEmpty {
                Button(action: showChat) {
                    HStack(spacing: 4) {
                        NevenActionIcon.messages.label("\(journey.chats.count) 条聊天")
                        NevenActionIcon.forward.image(12)
                    }.frame(minHeight: NevenActionIcon.target).contentShape(Rectangle())
                }
            }
        }.buttonStyle(.borderless).frame(minHeight: 36)
    }

    private func presentation(_ story: DiaryStory, photos: [DiaryPhoto]) -> some View {
        return VStack(alignment: .leading, spacing: 14) {
            if let emptyHint, photos.isEmpty && journey.stops.isEmpty {
                Text(emptyHint).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 4)
            }
            if journey.highlights.count > 1 && !journey.stops.isEmpty {
                DiarySummaryText(lines: journey.summaryLines)
                    .font(.headline).lineSpacing(3)
            }
            if !journey.stops.isEmpty || !journey.chats.isEmpty {
                links.font(.callout)
                if showMap { JourneyMap(stops: journey.stops, jump: jump) }
                if !showMap && journey.stops.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(journey.stops) { stop in
                                if stop.number > 1 {
                                    NevenActionIcon.forward.image(12).foregroundStyle(.tertiary)
                                }
                                Button(stop.place) { jump(stop.id) }
                                    .buttonStyle(.plain).frame(minHeight: 30)
                            }
                        }.font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    }.scrollIndicators(.hidden)
                }
            }
            timeline(story.moments(in: journey, photos: photos))
            ideas(story).padding(.horizontal, 12).padding(.vertical, 7)
                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func ideas(_ story: DiaryStory) -> some View {
        if !story.ideas.isEmpty {
            DisclosureGroup {
                ForEach(story.ideas) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(DiaryStory.body(item)).lineSpacing(3).textSelection(.enabled)
                        Text(([item.time].compactMap { $0 } + item.sources).joined(separator: " · "))
                            .font(.caption).foregroundStyle(RecordTimeColor.metadata)
                    }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                }
            } label: {
                HStack {
                    NevenActionIcon.idea.label(photoDay.isEmpty || photoDay == DiaryBrowser.key(.now) ? "今天的想法" : "当天的想法").font(.headline)
                    Text(String(story.ideas.count)).foregroundStyle(.secondary)
                }.frame(minHeight: NevenActionIcon.target)
            }.padding(.vertical, 5)
        }
    }

    private func timeline(_ moments: [DiaryStory.Moment], index: DiaryDayIndex? = nil, upcoming: Bool = false) -> some View {
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(moments) { moment in
                let scheduled = moment.isPlan && !upcoming && index != nil
                HStack(alignment: .top, spacing: 0) {
                    if !typeSize.isAccessibilitySize {
                        VStack(alignment: .trailing, spacing: 0) {
                            if moment.time != nil || !scheduled {
                                Text(moment.time ?? "").font(.footnote.monospacedDigit())
                                    .foregroundStyle(RecordTimeColor.metadata)
                                    .frame(height: 28)
                            }
                            if scheduled {
                                planCaption(moment).frame(minHeight: moment.time == nil ? 28 : 0)
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(width: 45, alignment: .trailing)
                    }
                    Group {
                        if let marker = sourceMarker?(moment.id) { marker }
                        else {
                            DiaryMarker(symbol: moment.markerSymbol, sources: moment.stop == nil && moment.images.isEmpty
                                ? moment.event?.anchor.sources ?? [] : [])
                        }
                    }.frame(width: 38, height: 28).opacity(upcoming ? 0.72 : 1)
                    VStack(alignment: .leading, spacing: 4) {
                        if typeSize.isAccessibilitySize, let time = moment.time {
                            Text(time).font(.footnote.monospacedDigit()).foregroundStyle(RecordTimeColor.metadata)
                        }
                        if let stop = moment.stop {
                            stopHeader(stop, count: moment.recordings)
                        } else if let event = moment.event {
                            if scheduled && typeSize.isAccessibilitySize { planCaption(moment) }
                            if let place = moment.place, !upcoming {
                                NevenActionIcon.location.label("同期停留 · " + place)
                                    .font(.caption).foregroundStyle(RecordTimeColor.metadata)
                            }
                            if event.members.count > 1 || !event.related.isEmpty {
                                DiaryEventView(event: event, reveal: reveal, expanded: { jump(moment.id) }) { rows($0, false) }
                            } else {
                                rows(event.members, true)
                                    .opacity(upcoming && contrast != .increased ? 0.85 : 1)
                            }
                            if let plan = moment.linkedPlan {
                                DiaryRecordFold(title: "相关日程 · " + (plan.time ?? "") + " " + DiaryStory.body(plan),
                                                identifier: "diaryRelatedPlan") {
                                    rows([plan], false)
                                }
                            }
                            if !event.references.isEmpty {
                                DiaryRecordFold(title: event.referenceLabel, identifier: "diaryRelated") {
                                    rows(event.references, false)
                                }
                            }
                        } else {
                            if let place = moment.place {
                                Text(place).font(.caption).foregroundStyle(RecordTimeColor.metadata)
                            } else {
                                Text("照片").font(.caption).foregroundStyle(RecordTimeColor.metadata)
                            }
                            if index != nil {
                                DiaryPhotoStrip(photos: moment.images) { photo in
                                    photoStart = photo.removalID
                                }
                            } else {
                                DiaryPhotoStrip(photos: moment.images)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, upcoming ? 9 : 18).padding(.leading, 4)
                }
                .background(alignment: .topLeading) {
                    Group {
                        if upcoming {
                            GeometryReader { box in
                                Path { line in
                                    line.move(to: CGPoint(x: 0.5, y: 27))
                                    line.addLine(to: CGPoint(x: 0.5, y: max(27, box.size.height)))
                                }.stroke(.tint.opacity(0.48), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 4]))
                            }
                            .frame(width: 1).accessibilityHidden(true)
                        } else {
                            DiaryRail(first: moment.id == moments.first?.id, last: moment.id == moments.last?.id, center: 14)
                        }
                    }.padding(.leading, typeSize.isAccessibilitySize ? 18.5 : 63.5)
                }
                .modifier(DiaryTimelineMark(item: moment, index: index, dark: dimmed, contrast: contrast == .increased))
                .id(moment.id)
            }
        }
    }

    private func planCaption(_ moment: DiaryStory.Moment) -> some View {
        Text(moment.time == nil ? "全天计划" : "原计划")
            .font(.caption.weight(.medium)).foregroundStyle(RecordTimeColor.metadata)
            .accessibilityIdentifier("diaryPlanLabel")
    }

    @ViewBuilder private func stopHeader(_ stop: DiaryJourney.Stop, count: Int) -> some View {
        let visible = expanded.contains(stop.id)
        let label = VStack(alignment: .leading, spacing: 2) {
            HStack {
                if showMap { JourneyNumber(number: stop.number) }
                Text(stop.place).font(.headline)
                Spacer()
                if stop.start >= 0 {
                    (visible ? NevenActionIcon.up : .down).image(13).foregroundStyle(.secondary)
                }
            }.frame(minHeight: 28)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { details(stop, count: count) }
                VStack(alignment: .leading, spacing: 3) { details(stop, count: count) }
            }.font(.caption).foregroundStyle(RecordTimeColor.metadata)
        }.contentShape(Rectangle())
        if stop.start >= 0 {
            Button {
                if visible { expanded.remove(stop.id) } else { expanded.insert(stop.id) }
            } label: { label }.buttonStyle(.plain)
            .accessibilityHint(visible ? "收起停留详情" : "展开停留详情")
            if visible || DiaryJourney.Stop.legacy(stop.line.sentence) == nil {
                rows([stop.line], true)
            }
        } else { label }
    }

    @ViewBuilder private func details(_ stop: DiaryJourney.Stop, count: Int) -> some View {
        Text(stop.start < 0 || typeSize.isAccessibilitySize ? stop.interval : "停留至 " + stop.interval.suffix(5)).monospacedDigit()
        if count > 0 { NevenActionIcon.waveform.label("\(count) 条录音摘录") }
    }
}

private struct DiaryNowRule: View {
    let minute: Int
    let timed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let clock = DiaryDayIndex.clock(minute)
        HStack(spacing: 10) {
            rule
            HStack(spacing: 6) {
                Circle().fill(.tint).frame(width: 6, height: 6)
                    .background(Circle().fill(.tint.opacity(0.13)).padding(-4))
                    .padding(.trailing, 3)
                if timed {
                    Text(clock).monospacedDigit()
                        .contentTransition(.numericText(countsDown: false))
                        .animation(reduced ? nil : .easeOut(duration: 0.2), value: minute)
                }
                Text("此刻")
            }
            .font(.footnote.weight(.semibold)).foregroundStyle(.tint).fixedSize(horizontal: true, vertical: false)
            rule.rotationEffect(.degrees(180))
        }
        .padding(.vertical, timed ? 15 : 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("此刻，" + clock)
        .accessibilityIdentifier("diaryNowRule")
    }

    private var rule: some View {
        LinearGradient(colors: [.clear, Color.accentColor.opacity(contrast == .increased ? 0.86 : 0.46)],
                       startPoint: .leading, endPoint: .trailing)
            .frame(height: 1)
    }
}

private struct DiaryTimelineMark: ViewModifier {
    let item: DiaryStory.Moment
    let index: DiaryDayIndex?
    let dark: Bool
    let contrast: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if let index {
            content.diaryLight(index.light(for: item).sky.tintPaper(dark: dark, contrast: contrast),
                               landmark: DiaryLandmark(item))
                .id(DiaryLandmark.Target(id: item.id))
        } else { content }
    }
}

private struct DiaryRevelation: Equatable {
    let page: UUID
    let request = UUID()
}

// Keep the button's hit area independent of any expanded text, menus or links.
// Hidden rows do not instantiate editors or photo thumbnails while scrolling.
private struct DiaryRecordFold<Content: View>: View {
    let title: String
    let identifier: String
    @ViewBuilder let content: () -> Content
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    NevenActionIcon.forward.image(12)
                        .rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
                    Text(title).font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(RecordTimeColor.metadata)
                .frame(maxWidth: .infinity, minHeight: NevenActionIcon.target, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityIdentifier(identifier)
                .accessibilityValue(open ? "已展开" : "已收起")
            if open { content().transition(.opacity) }
        }
    }
}

private struct DiaryEventView<Rows: View>: View {
    let event: DiaryStory.Event
    var reveal: DiaryRevelation? = nil
    var expanded: (() -> Void)? = nil
    let rows: ([DiaryBrowser.Line]) -> Rows
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let interval = event.recordingInterval
        VStack(alignment: .leading, spacing: 4) {
            if let interval {
                Text((event.byTime ? "时段摘录" : "录音摘录") + " · " + interval)
                    .font(.caption.monospacedDigit()).foregroundStyle(RecordTimeColor.metadata)
                    .frame(minHeight: 22)
            }
            // The disclosure stays under the finger when originals appear.
            Text(event.summary).font(.callout).lineSpacing(4).lineLimit(interval == nil ? 4 : 3)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { open.toggle() }
                if open { expanded?() }
            } label: {
                HStack(spacing: 6) {
                    if interval == nil { NevenActionIcon.stack.image(15) }
                    Text(event.provenance + (interval == nil ? "" : (open ? " · 收起原文" : " · 展开原文")))
                        .multilineTextAlignment(.leading)
                    NevenActionIcon.down.image(13)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }.font(.footnote).foregroundStyle(.tint)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint(open ? "收起来源" : "查看原文")
                .accessibilityIdentifier(interval == nil ? "journalEvidence" : "journalRecordings")
                .accessibilityValue(open ? "已展开" : "已收起")
            if open { rows(event.originals).transition(.opacity) }
        }.onChange(of: reveal, initial: true) { _, id in
            if id?.page == event.id { open = true }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 3)
    }
}

enum DiarySourceGroup: String, CaseIterable {
    case chat = "聊天", records = "主动记录", other = "其他来源"

    static func containing(_ source: String) -> Self {
        if DiaryLens.includesChat([source]) { return .chat }
        return DiaryLens.records.accepts([source]) ? .records : .other
    }

    var icon: SidebarIcon {
        switch self {
        case .chat: .action(.messages)
        case .records: .action(.compose)
        case .other: .action(.grid)
        }
    }
}

/// One selection drives the day list, timeline, search and AI context. A group
/// is never written to a record as evidence or passed off as an excerpt source.
struct DiarySourceFilter {
    let group: DiarySourceGroup?
    let specific: String?

    init(_ selection: String) {
        if selection.isEmpty {
            group = nil
            specific = nil
        } else if let aggregate = DiarySourceGroup(rawValue: selection) {
            group = aggregate
            specific = nil
        } else {
            group = .containing(selection)
            specific = selection
        }
    }

    var lens: DiaryLens {
        switch group {
        case .chat: .chat
        case .records: .records
        case .other, nil: .day
        }
    }

    func accepts(_ sources: [String]) -> Bool {
        guard let group else { return true }
        if let specific { return sources.isEmpty ? specific == DiaryBrowser.manual : sources.contains(specific) }
        if group == .other { return sources.contains { DiarySourceGroup.containing($0) == .other } }
        return lens.accepts(sources)
    }
}

/// Keep each platform's existing sidebar row style. Tapping the label selects
/// the whole group; the separate disclosure target reveals individual sources.
struct DiarySourcePicker<Row: View>: View {
    let selection: String
    let sources: [String]
    let row: (String, String, SidebarIcon) -> Row
    @State private var expanded = Set<DiarySourceGroup>()
    #if os(iOS)
    private let target: CGFloat = 44
    #else
    private let target: CGFloat = 32
    #endif

    var body: some View {
        row("全部来源", "", .action(.stack)).accessibilityIdentifier("diarySource-all")
        ForEach(DiarySourceGroup.allCases, id: \.self) { group in
            let members = sources.filter { DiarySourceGroup.containing($0) == group }
            if !members.isEmpty {
                let open = expanded.contains(group)
                HStack(spacing: 0) {
                    row(group.rawValue, group.rawValue, group.icon)
                        .accessibilityIdentifier("diarySource-" + group.rawValue)
                    Button {
                        if open { expanded.remove(group) } else { expanded.insert(group) }
                    } label: {
                        NevenActionIcon.down.image(13)
                            .rotationEffect(.degrees(open ? 0 : -90))
                            .frame(width: target, height: target).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel((open ? "收起" : "展开") + group.rawValue)
                    .accessibilityIdentifier("diaryExpand-" + group.rawValue)
                }
                if open {
                    ForEach(members, id: \.self) { id in
                        row(DiaryBrowser.sourceLabel(id), id, icon(for: id))
                            .padding(.leading, 16)
                            .accessibilityIdentifier("diarySource-" + id)
                    }
                }
            }
        }
        .onChange(of: selection, initial: true) { _, value in
            let filter = DiarySourceFilter(value)
            if filter.specific != nil, let group = filter.group { expanded.insert(group) }
        }
    }

    private func icon(for id: String) -> SidebarIcon {
        switch id {
        case "微信": .brand(.wechat)
        case "飞书": .brand(.feishu)
        default: DiaryActivity(rawValue: id)?.sidebarIcon ?? .action(.compose)
        }
    }
}

/// Dismissing a suggestion on this device never deletes its source or a task
/// already accepted on another device.
struct DiaryFollowUps: View {
    let day: String
    let lines: [DiaryBrowser.Line]
    let handled: (UUID) -> Bool
    let accept: (String, UUID) -> Void
    @AppStorage("diary.ignoredSuggestions.v1") private var ignored = Data()
    @State private var expanded = false

    var body: some View {
        let hidden = (try? JSONDecoder().decode([UUID].self, from: ignored)) ?? []
        let exclusions = Set(hidden)
        let pending = lines.filter { !exclusions.contains($0.id) && !handled(DayRecordingDigest.taskID($0.id)) }
        if !pending.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                ForEach(pending) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(line.sentence).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 20) {
                            Button("设为任务") { accept(line.sentence, DayRecordingDigest.taskID(line.id)) }
                                .foregroundStyle(.tint)
                            Button("忽略") {
                                if let data = try? JSONEncoder().encode(Array((hidden + [line.id]).suffix(2048))) {
                                    ignored = data
                                }
                            }.foregroundStyle(.secondary).accessibilityHint("仅在本机隐藏建议，保留日记原文")
                        }.buttonStyle(.plain).frame(minHeight: 36)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }
            } label: {
                Text("有 \(pending.count) 件可能需要跟进的事").font(.callout.weight(.medium))
                    .frame(minHeight: 34)
            }.accessibilityIdentifier("diarySuggestions." + day)
        }
    }
}

struct DiarySearchResults: View {
    let terms: [String]
    let revision: Int
    let find: @Sendable () -> [DiarySearchHit]
    let standalone: Bool
    @Binding var hasHits: Bool
    let open: (DiarySearchHit) -> Void
    private struct Query: Equatable {
        let terms: [String]
        let revision: Int
    }
    @State private var displayed: Query?
    @State private var hits: [DiarySearchHit] = []
    @State private var expanded = false

    var body: some View {
        let query = Query(terms: terms, revision: revision)
        VStack(alignment: .leading, spacing: 0) {
            if displayed == query, let first = hits.first {
                HStack {
                    NevenModule.diary.label("相关日记 · \(hits.count)", size: 16)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if hits.count > 1 && !standalone {
                        Button(expanded ? "收起" : "查看全部") { expanded.toggle() }
                            .buttonStyle(.plain).foregroundStyle(.tint)
                    }
                }.frame(minHeight: 32)
                if (expanded || standalone) && hits.count > 1 {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(hits) { row($0) }
                        }
                    }.frame(maxHeight: standalone ? 270 : 190)
                } else { row(first) }
            }
        }
        .task(id: query) {
            expanded = false
            guard !terms.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(165)) } catch { return }
            let work = Task.detached(priority: .userInitiated, operation: find)
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            hits = result
            displayed = query
            hasHits = !result.isEmpty
        }.onDisappear { hasHits = false }
    }

    private func row(_ hit: DiarySearchHit) -> some View {
        Button { open(hit) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(([hit.day, hit.line.time].compactMap { $0 } + DiaryBrowser.sources(hit.line).map(DiaryBrowser.sourceLabel)).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(hit.line.sentence).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("diaryHit." + hit.id)
    }
}

/// A hit may normally sit behind a collapsed event, supplement or idea group.
/// Surface the current original at the top of the day until the user dismisses it.
struct DiarySearchFocus: View {
    let text: String
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("搜索定位").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("收起", action: close).buttonStyle(.plain).foregroundStyle(.tint)
            }
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.padding(12).background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

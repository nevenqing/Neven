import SwiftUI
import MapKit

enum DiaryLens: String, CaseIterable {
    case day = "这一天", chat = "聊天", records = "记录"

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

    struct Stop: Identifiable {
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

    private static func minute(_ label: String?) -> Int? {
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
                guard !$0.supplemental, let stop = Stop($0, offset: distance * 1440), stop.end > 0 else { return nil }
                return stop
            }
        }
    }

    init(lines: [Line], carry: [Stop] = [], foldChats: Bool = true) {
        let sorted = lines.sorted { DiaryBrowser.timeRank($0.time) < DiaryBrowser.timeRank($1.time) }
        let canFold = foldChats && sorted.contains { !DiaryLens.includesChat($0.sources) }
        func folded(_ line: Line) -> Bool {
            canFold && DiaryLens.includesChat(line.sources) && !line.sources.contains(DiaryActivity.calendar.rawValue)
        }
        chats = sorted.filter(folded)
        let events = sorted.filter { !folded($0) }
        highlights = events.filter { !$0.sources.contains(DiaryActivity.visit.rawValue) }
        var locations = carry + events.compactMap { Stop($0) }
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
                        Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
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
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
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

struct DiaryJourneyView<Rows: View>: View {
    let journey: DiaryJourney
    let jump: (UUID) -> Void
    let showChat: () -> Void
    @ViewBuilder let rows: ([DiaryBrowser.Line]) -> Rows
    @State private var expanded = Set<UUID>()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if journey.highlights.count > 1 && !journey.stops.isEmpty {
                DiarySummaryText(lines: journey.highlights)
                    .font(.headline).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            if !journey.stops.isEmpty {
                JourneyMap(stops: journey.stops, jump: jump)
            }
            if !journey.chats.isEmpty {
                Button(action: showChat) {
                    HStack(spacing: 8) {
                        Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(Color.accentColor)
                        Text("聊天").fontWeight(.medium)
                        Spacer()
                        Text(DiaryBrowser.breakdown(journey.chats)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            ForEach(journey.blocks) { block in
                VStack(alignment: .leading, spacing: 6) {
                    if let stop = block.stop {
                        let original = stop.start >= 0 && block.id == stop.id
                        let visible = expanded.contains(stop.id)
                        let header = HStack(spacing: 10) {
                            JourneyNumber(number: stop.number)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(stop.place).font(.headline)
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 8) { details(stop, count: block.recordingCount) }
                                    VStack(alignment: .leading, spacing: 3) { details(stop, count: block.recordingCount) }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if original {
                                Image(systemName: visible ? "chevron.up" : "chevron.down")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                        if original {
                            Button {
                                if visible { expanded.remove(stop.id) } else { expanded.insert(stop.id) }
                            } label: { header }
                            .buttonStyle(.plain).id(stop.id)
                            .accessibilityHint(visible ? "收起停留详情" : "展开停留详情")
                            if visible || DiaryJourney.Stop.legacy(stop.line.sentence) == nil {
                                rows([stop.line])
                            }
                        } else if block.id == stop.id {
                            header.id(stop.id)
                        } else {
                            header
                        }
                    }
                    if !block.lines.isEmpty { rows(block.lines) }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func details(_ stop: DiaryJourney.Stop, count: Int) -> some View {
        Text(stop.interval).monospacedDigit()
        if count > 0 { Label("\(count) 条录音摘录", systemImage: "waveform") }
    }
}

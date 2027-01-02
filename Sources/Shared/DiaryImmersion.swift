import SwiftUI

/// Same day, three reading distances: the clock, the page and a single frame.
/// Clock positions are view state only; nothing is written into an entry.
struct DiaryDayContext {
    let day: String
    let today: String
    let positions: DiaryReading.Positions
    let reset: UUID?
    var live: AnyView? = nil

    init(day: String, now: Date, reading: DiaryReading, live: AnyView? = nil) {
        self.day = day
        today = DiaryBrowser.key(now)
        positions = reading.positions
        reset = reading.jump?.day == day && reading.jump?.focusClock == true ? reading.jump?.id : nil
        self.live = live
    }
    var current: Bool { day == today }
    var title: String {
        if current, let date = DiaryBrowser.date(day) {
            let weekday = DiaryBrowser.calendar.component(.weekday, from: date)
            return "今天   星期" + ["日","一","二","三","四","五","六"][weekday - 1]
        }
        let yesterday = DiaryBrowser.calendar.date(byAdding: .day, value: -1, to: DiaryBrowser.date(today) ?? .now)
        let name = yesterday.map(DiaryBrowser.key) == day ? "昨天" : ""
        return [name, DiaryBrowser.title(day)].filter { !$0.isEmpty }.joined(separator: "   ")
    }
}

extension View {
    func diaryPaper(_ enabled: Bool = true) -> some View {
        self.frame(maxWidth: enabled ? 680 : .infinity, alignment: .leading)
            .padding(.horizontal, enabled ? 24 : 0).frame(maxWidth: .infinity)
    }
}

private struct DiaryPreviousKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var diaryPrevious: (() -> Void)? {
        get { self[DiaryPreviousKey.self] }
        set { self[DiaryPreviousKey.self] = newValue }
    }
}

struct DiaryFramePresentation: ViewModifier {
    @Binding var showing: Bool
    let context: DiaryDayContext
    let index: DiaryDayIndex
    let start: UUID?
    var still = false
    let reveal: (DiaryDayIndex.Point) -> Void
    @State private var requested: UUID?
    @State private var earlier = false
    @Environment(\.diaryPrevious) private var previous

    func body(content: Content) -> some View {
        #if os(iOS)
        content.fullScreenCover(isPresented: $showing, onDismiss: finish) { viewer }
        #else
        content.sheet(isPresented: $showing, onDismiss: finish) {
            viewer.frame(minWidth: 490, idealWidth: 760, minHeight: 450, idealHeight: 580)
        }
        #endif
    }

    private var viewer: some View {
        let limit = context.current && !still ? DiaryActivity.minute(.now) : 1439
        let reel = DiaryReel(index, until: limit, start: start, still: still, day: context.day)
        return DiaryReplay(title: context.title, reel: reel, hasPrevious: previous != nil && !still,
                           earlier: { earlier = true; showing = false }) { point in
            requested = point?.id
            showing = false
        }
    }

    private func finish() {
        defer { requested = nil; earlier = false }
        if earlier { previous?(); return }
        if let requested, let position = index.positions[requested] {
            reveal(index.points[position])
        }
    }
}

struct DiaryClockStage: View {
    let context: DiaryDayContext
    let index: DiaryDayIndex
    let minuteNow: Int
    let jump: (UUID) -> Void
    let showChat: () -> Void

    @State private var held: DiaryReading.Cursor?
    @State private var touch = DiaryRuler.Touch.idle
    @State private var showing = false
    @State private var start: UUID?
    @State private var wide = false
    @State private var openClock: Bool?
    @Environment(\.diaryDimmed) private var dimmed
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize: CGFloat = 32
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 23

    var body: some View {
        Group {
            if context.current {
                stage(now: minuteNow)
            } else if !index.points.isEmpty && (openClock ?? context.positions.clocks.contains(context.day)) {
                stage(now: nil)
            } else {
                let point = index.points.last
                let start = index.pageLights.last ?? index.points.first.map { DiaryLight.at($0.minute) } ?? .neutral
                let first = start.tintPaper(dark: dimmed, contrast: contrast == .increased)
                dayTitle(point, compact: true)
                    .frame(maxWidth: 680).padding(.horizontal, 24).padding(.vertical, 21)
                    .frame(maxWidth: .infinity)
                    .diaryLight(first)
            }
        }
        .onAppear { held = context.positions.cursors[context.day] }
        .onChange(of: context.reset, initial: true) { _, _ in
            if context.positions.replayOnArrival == context.day {
                context.positions.replayOnArrival = nil
                start = nil
                showing = !index.points.isEmpty
            }
        }
        .onChange(of: context.reset) { _, id in
            if id != nil {
                openClock = true
                held = context.positions.cursors[context.day]
            }
        }
        .modifier(DiaryFramePresentation(showing: $showing, context: context, index: index, start: start) { point in
            choose(.init(minute: point.minute, point: point.id))
            reveal(point)
        })
    }

    private func choose(_ value: DiaryReading.Cursor?, touch: DiaryRuler.Touch = .idle) {
        self.touch = touch
        if held != value { held = value }
        context.positions.cursors[context.day] = value
    }

    private func reveal(_ point: DiaryDayIndex.Point) {
        if index.inChat(point) {
            showChat()
        } else {
            jump(point.page)
        }
    }

    private func stage(now: Int?) -> some View {
        let last: DiaryDayIndex.Point?
        if let now { last = index.latest(until: now) } else { last = index.points.last }
        let minute = held?.minute ?? now ?? last?.minute ?? 720
        let point = held == nil ? last : index.point(at: minute, preferred: held?.point)
        let place = index.place(at: minute)
        let light = DiaryLight.at(minute).tintPaper(dark: dimmed, contrast: contrast == .increased)
        let split = wide && !type.isAccessibilitySize && (held != nil || context.live != nil)
        let layout = split ? AnyLayout(HStackLayout(alignment: .top, spacing: 46))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 5))

        return layout {
            VStack(alignment: .leading, spacing: 5) {
                heading(minute: minute, point: point, place: place)
                DiaryRuler(day: context.day, index: index, minute: minute, ink: light.accent, now: now, move: { minute, touch in
                    choose(.init(minute: minute), touch: touch)
                }, step: { direction in step(point, minute: minute, direction: direction) })
            }
            .frame(maxWidth: split ? 360 : .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                if held == nil { context.live }
                if let point, held != nil {
                    focused(point, minute: minute)
                } else if point == nil, let first = index.points.first, held != nil || !first.plan {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("这个时间之前还没有记录").font(.body).foregroundStyle(.secondary)
                        Button {
                            choose(.init(minute: first.minute, point: first.id))
                        } label: {
                            HStack {
                                Text("下一条 · " + DiaryDayIndex.clock(first.minute))
                                NevenActionIcon.forward.image(13)
                            }.frame(minHeight: NevenActionIcon.target)
                        }.buttonStyle(.plain).foregroundStyle(.tint)
                    }
                } else if index.points.isEmpty && !index.pages.isEmpty {
                    Text("这一天的记录没有标明具体时间。").font(.callout).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: split && !index.points.isEmpty ? 160 : nil, alignment: .center)
        }
        .frame(maxWidth: split ? 920 : 680)
        .padding(.horizontal, split ? 38 : 24)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .diaryLight(light)
        .onGeometryChange(for: Bool.self) { proxy in proxy.size.width >= 780 } action: { wide = $0 }
    }

    private func dayTitle(_ point: DiaryDayIndex.Point?, compact: Bool) -> some View {
        let stacked = type.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 0) {
            titleRow(layout, point, compact)
            #if !BRACKET_PUBLIC_CN && !NEVEN_STANDALONE
            DiaryWeatherLine(route: .init(context.day, index.stops), cursor: compact ? nil : held?.minute)
            #endif
        }
    }

    private func titleRow(_ layout: AnyLayout, _ point: DiaryDayIndex.Point?, _ compact: Bool) -> some View {
        let stacked = type.isAccessibilitySize
        return layout {
            Group {
                if context.current {
                    Text(context.title).font(.subheadline.weight(.medium))
                } else if let date = DiaryBrowser.date(context.day) {
                    let calendar = DiaryBrowser.calendar
                    let day = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
                    let yesterday = calendar.date(byAdding: .day, value: 1, to: date).map(DiaryBrowser.key) == context.today
                    let short = "\(day.month ?? 1)月\(day.day ?? 1)日"
                    let weekday = "星期" + ["日","一","二","三","四","五","六"][(day.weekday ?? 1) - 1]
                    let year = context.today.prefix(4) == context.day.prefix(4) ? "" : "\(day.year ?? 0)年"
                    VStack(alignment: .leading, spacing: 3) {
                        Text(yesterday ? "昨天" : short)
                            .font(.title3.weight(.semibold))
                        Text((yesterday ? year + short + "  " : (year.isEmpty ? "" : year + " · ")) + weekday)
                            .font(.footnote).foregroundStyle(RecordTimeColor.metadata)
                    }
                }
            }
            .lineLimit(stacked ? nil : 2).minimumScaleFactor(0.84)
            .accessibilityElement(children: .ignore).accessibilityLabel(context.title)
            .accessibilityAddTraits(.isHeader).accessibilityIdentifier("diarySection-" + context.day)
            if !stacked { Spacer(minLength: 0) }
            if !index.points.isEmpty { dayActions(point, compact: compact) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dayActions(_ point: DiaryDayIndex.Point?, compact: Bool) -> some View {
        HStack(spacing: 8) {
            if !context.current {
                Button {
                    withAnimation(reduced ? nil : .easeInOut(duration: 0.2)) {
                        if compact { context.positions.clocks.insert(context.day) }
                        else { context.positions.clocks.remove(context.day) }
                        openClock = compact
                    }
                } label: {
                    NevenActionIcon.clock.image(18)
                        .frame(width: NevenActionIcon.target, height: NevenActionIcon.target)
                        .background(compact ? .clear : .primary.opacity(0.08), in: Circle())
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(compact ? "展开时间刻度" : "收起时间刻度")
                    .accessibilityIdentifier("diaryClockToggle-" + context.day)
            }
            if let first = index.points.first(where: { $0.photo?.screenshot != true }),
               !context.current || first.minute <= DiaryActivity.minute(.now) {
                Button {
                    start = held == nil ? nil : point?.id
                    showing = true
                } label: {
                    HStack(spacing: 6) {
                        NevenActionIcon.play.image(12)
                        Text("重温这一天").font(.subheadline.weight(.medium)).fixedSize()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.thinMaterial, in: Capsule())
                    .frame(minHeight: NevenActionIcon.target).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("重温这一天")
                    .accessibilityIdentifier("diaryReplay-" + context.day)
            }
        }
    }

    private func heading(minute: Int, point: DiaryDayIndex.Point?, place: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            dayTitle(point, compact: false)
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
            layout {
                Text(DiaryDayIndex.clock(minute))
                    .font(.system(size: min(76, clockSize), weight: .light).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.68).layoutPriority(1)
                    .contentTransition(.identity)
                    .accessibilityIdentifier("diaryTime-" + context.day)
                VStack(alignment: .leading, spacing: 3) {
                    if touch != .idle {
                        Text(touch == .fine ? "分钟微调" : "上移可微调")
                            .font(.subheadline.weight(.medium)).lineLimit(2)
                            .frame(minHeight: NevenActionIcon.target)
                    } else if held != nil {
                        Button {
                            withAnimation(reduced ? nil : .easeOut(duration: 0.18)) { choose(nil) }
                        } label: {
                            HStack(spacing: 5) {
                                NevenActionIcon.replay.image(14)
                                Text(context.current ? "回到此刻" : "回到最后一条")
                                    .font(.subheadline.weight(.medium)).lineLimit(2)
                            }.frame(minHeight: NevenActionIcon.target).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("diaryNow-" + context.day)
                    } else if !context.current && !index.points.isEmpty {
                        Text("最后一条").font(.subheadline.weight(.medium))
                    }
                    if let place, held == nil {
                        NevenActionIcon.location.label(place, size: 14)
                            .font(.footnote).lineLimit(1).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func step(_ point: DiaryDayIndex.Point?, minute: Int, direction: Int) {
        if let next = index.neighbor(from: point?.minute ?? minute, preferred: point?.id, direction: direction) {
            choose(.init(minute: next.minute, point: next.id))
        }
    }

    private func replay(_ point: DiaryDayIndex.Point) {
        start = point.id
        showing = true
    }

    private func focused(_ point: DiaryDayIndex.Point, minute: Int) -> some View {
        let recorded = DiaryDayIndex.clock(point.minute)
        let place = index.place(at: point.minute)
        let previous = held != nil && point.minute < minute
        let title = [previous ? "上一条" : nil, recorded, point.source, place].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if point.photo != nil { DiaryMarker(symbol: "photo") }
                else { DiaryMarker(sources: point.line?.sources ?? []) }
                Text(title).font(.footnote.weight(.medium)).monospacedDigit().lineLimit(2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if index.points.count > 1 {
                    ForEach([-1,1], id: \.self) { direction in
                        Button { step(point, minute: minute, direction: direction) } label: {
                            (direction < 0 ? NevenActionIcon.back : .forward).image(15)
                                .frame(width: 28, height: 28).background(.thinMaterial, in: Circle())
                                .frame(width: NevenActionIcon.target, height: NevenActionIcon.target).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .disabled(index.neighbor(from: point.minute, preferred: point.id, direction: direction) == nil)
                            .accessibilityLabel(direction < 0 ? "上一条" : "下一条")
                            .accessibilityIdentifier((direction < 0 ? "diaryPrevious-" : "diaryNext-") + context.day)
                    }
                }
            }
            if let photo = point.photo {
                Button { replay(point) } label: {
                    Color.clear.frame(height: 166)
                        .overlay { DiaryPhotoImage(item: photo, expanded: false, timestamp: false, cover: true) }
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }.buttonStyle(.plain).accessibilityLabel("查看 " + recorded + " 的" + point.source)
            } else {
                Text(point.text)
                    .font(.system(size: min(size, 34), weight: .medium, design: .serif))
                    .lineSpacing(6).lineLimit(type.isAccessibilitySize ? 5 : 4)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("diaryHighlight-" + context.day)
                    .privacySensitive()
                    .contentTransition(.opacity)
                    .animation(reduced || touch != .idle ? nil : .easeOut(duration: 0.14), value: point.id)
            }
            Button { reveal(point) } label: {
                HStack(spacing: 5) {
                    Text(sourceLink(point)).font(.footnote.weight(.medium))
                    NevenActionIcon.forward.image(12)
                }.frame(minHeight: NevenActionIcon.target).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.tint)
                .accessibilityIdentifier("diaryReveal-" + context.day)
        }
    }

    private func sourceLink(_ point: DiaryDayIndex.Point) -> String {
        if point.photo != nil { return "查看这组照片" }
        if let event = index.page(for: point)?.event {
            let count = event.members.count + event.related.count
            if count > 1 { return event.byTime ? "查看这段时间的 \(count) 条原文" : "查看相关的 \(count) 条原文" }
        }
        return index.inChat(point) ? "查看当天聊天" : "查看原文"
    }
}

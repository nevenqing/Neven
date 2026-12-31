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

private struct DiaryFramePresentation: ViewModifier {
    @Binding var showing: Bool
    let context: DiaryDayContext
    let index: DiaryDayIndex
    let start: UUID?
    let reveal: (DiaryDayIndex.Point) -> Void
    @State private var requested: UUID?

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
        DiaryReplay(context: context, index: index, start: start) { point in
            requested = point?.id
            showing = false
        }
    }

    private func finish() {
        defer { requested = nil }
        if let requested, let position = index.positions[requested] {
            reveal(index.points[position])
        }
    }
}

struct DiaryClockStage: View {
    let context: DiaryDayContext
    let index: DiaryDayIndex
    let compactEnd: Bool
    let jump: (UUID) -> Void
    let showChat: () -> Void
    let preview: (UUID?) -> Void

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
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize: CGFloat = 52
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 23

    var body: some View {
        Group {
            if context.current {
                TimelineView(.everyMinute) { tick in
                    stage(now: DiaryActivity.minute(tick.date))
                }
            } else if !index.points.isEmpty && (openClock ?? context.positions.clocks.contains(context.day)) {
                stage(now: nil)
            } else {
                let point = index.points.last
                let start = index.pageLights.first ?? index.points.first.map { DiaryLight.at($0.minute) } ?? .neutral
                let first = start.paper(dark: dimmed, contrast: contrast == .increased)
                dayTitle(point, compact: true)
                    .onAppear { preview(nil) }
                    .frame(maxWidth: 680).padding(.horizontal, 24).padding(.vertical, 21)
                    .frame(maxWidth: .infinity)
                    .background { DiaryAtmosphere(light: first) }
                    .diaryLight(first)
            }
        }
        .onAppear { held = context.positions.cursors[context.day] }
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
        let light = DiaryLight.at(minute).clock(dark: dimmed, contrast: contrast == .increased)
        let opening = DiaryLight.at(now ?? last?.minute ?? 720)
        let gap = index.pageLights.first?.night == opening.night ? CGFloat(46) : DiaryLightPath.transition
        let split = wide && !type.isAccessibilitySize
        let layout = split ? AnyLayout(HStackLayout(alignment: .top, spacing: 46))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))

        return layout {
            VStack(alignment: .leading, spacing: 12) {
                heading(minute: minute, point: point, place: place)
                DiaryRuler(day: context.day, index: index, minute: minute, ink: light.accent, now: now, move: { minute, touch in
                    choose(.init(minute: minute), touch: touch)
                }, step: { direction in step(point, minute: minute, direction: direction) })
            }
            .frame(maxWidth: split ? 360 : .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                if held == nil { context.live }
                if let point {
                    focused(point, minute: minute)
                } else if let first = index.points.first {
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
                } else if !index.pages.isEmpty {
                    Text("这一天的记录没有标明具体时间。").font(.callout).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: split && !index.points.isEmpty ? 160 : nil, alignment: .center)
        }
        .frame(maxWidth: split ? 920 : 680)
        .padding(.horizontal, split ? 38 : 24)
        .padding(.top, split ? 32 : 18)
        .padding(.bottom, split ? 38 : 12)
        .frame(maxWidth: .infinity)
        .background { DiaryAtmosphere(light: light) }
        .diaryLight(light)
        .padding(.bottom, compactEnd || index.pages.isEmpty ? 8 : gap)
        .onGeometryChange(for: Bool.self) { proxy in proxy.size.width >= 780 } action: { wide = $0 }
        .onChange(of: index.pages.count == 1 ? point?.line?.id : nil, initial: true) { _, id in preview(id) }
    }

    private func dayTitle(_ point: DiaryDayIndex.Point?, compact: Bool) -> some View {
        let stacked = type.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(context.title).font(compact ? .headline : .subheadline.weight(.medium))
                .lineLimit(stacked ? nil : 1).minimumScaleFactor(0.75)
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
            if let first = index.points.first {
                Button { replay(point ?? first) } label: {
                    HStack(spacing: 6) {
                        NevenActionIcon.play.image(12)
                        Text("回放").font(.subheadline.weight(.medium)).fixedSize()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.thinMaterial, in: Capsule())
                    .frame(minHeight: NevenActionIcon.target).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("片刻回放")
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
                    } else if context.current {
                        Text("此刻").font(.subheadline.weight(.medium))
                    } else if !index.points.isEmpty {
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
                DiaryMarker(symbol: point.photo != nil ? "photo" : DiaryMarker.symbol(for: point.line?.sources ?? []))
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

/// A frame can be revisited independently of the scroll position. Only an
/// explicit "查看原文" leaves the reader at a different point in the day.
private struct DiaryReplay: View {
    typealias Point = DiaryDayIndex.Point
    let context: DiaryDayContext
    let index: DiaryDayIndex
    let start: UUID?
    let close: (Point?) -> Void
    @State private var current: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 27

    private var position: Int { (current ?? start).flatMap { index.positions[$0] } ?? 0 }
    private var fade: Animation? { reduced ? nil : .easeOut(duration: 0.18) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if index.points.indices.contains(position) {
                let point = index.points[position]
                if phase == .active {
                    background(point)
                    VStack(spacing: 0) {
                        header(point)
                        GeometryReader { bounds in
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                caption(point)
                                    .frame(maxHeight: bounds.size.height * (type.isAccessibilitySize ? 0.9 : 0.63), alignment: .bottom)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .contentShape(Rectangle())
                            #if os(iOS)
                            .simultaneousGesture(DragGesture(minimumDistance: 22).onEnded { gesture in
                                let d = gesture.translation
                                if abs(d.width) > max(35, abs(d.height) * 1.25) {
                                    advance(d.width < 0 ? 1 : -1)
                                }
                            })
                            #endif
                        }
                        strip(point)
                    }
                }
            } else {
                Button("完成") { close(nil) }.keyboardShortcut(.cancelAction)
            }
        }.foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .privacySensitive()
            #if os(iOS)
            .statusBarHidden()
            #endif
    }

    private func advance(_ distance: Int) {
        let target = position + distance
        if index.points.indices.contains(target) { current = index.points[target].id }
    }

    private func background(_ point: Point) -> some View {
        ZStack {
            DiaryDaylight(minute: point.minute)
            if let photo = point.photo, !photo.screenshot {
                Color.clear.overlay {
                    DiaryPhotoImage(item: photo, expanded: true, timestamp: false, cover: true)
                }.clipped().id(photo.id).transition(.opacity)
            }
            LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0),
                                   .init(color: .clear, location: 0.26),
                                   .init(color: .black.opacity(0.35), location: 0.5),
                                   .init(color: .black.opacity(0.94), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            if let photo = point.photo, photo.screenshot {
                Color.clear.overlay {
                    DiaryPhotoImage(item: photo, expanded: true, timestamp: false)
                }.clipped().padding(.vertical, 182).padding(.horizontal, 20)
            }
        }.animation(fade, value: point.id).ignoresSafeArea()
    }

    private func header(_ point: Point) -> some View {
        HStack(spacing: 10) {
            Button { close(nil) } label: {
                NevenActionIcon.close.image(18).frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }.keyboardShortcut(.cancelAction).accessibilityLabel("关闭回放").accessibilityIdentifier("diaryReplayClose")
            Text(DiaryBrowser.title(context.day)).font(.subheadline).lineLimit(1)
                .minimumScaleFactor(0.74)
            Spacer(minLength: 0)
            Text("\(position + 1) / \(index.points.count)").font(.footnote.monospacedDigit())
                .accessibilityIdentifier("diaryReplayPosition")
        }.buttonStyle(.plain).padding(.horizontal, 18).padding(.top, 12)
    }

    private func caption(_ point: Point) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text([DiaryDayIndex.clock(point.minute), point.source, index.place(at: point.minute)]
                .compactMap { $0 }.joined(separator: "   ·   "))
                .font(.callout.weight(.medium)).monospacedDigit()
            if !point.text.isEmpty {
                ViewThatFits(in: .vertical) {
                    copy(point).fixedSize(horizontal: false, vertical: true)
                    ScrollView { copy(point) }.id(point.id)
                }
            }
            if point.line != nil {
                Button { close(point) } label: {
                    HStack {
                        Text("查看原文").font(.subheadline)
                        NevenActionIcon.forward.image(13)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("diaryReplaySource")
            }
        }.frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 26).padding(.bottom, 12)
            .animation(fade, value: point.id)
    }

    private func copy(_ point: Point) -> some View {
        Text(point.text).font(.system(size: min(size, 38), weight: .medium, design: .serif))
            .lineSpacing(7).textSelection(.enabled)
            .contentTransition(.opacity)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func strip(_ selected: Point) -> some View {
        HStack(spacing: 0) {
            button(-1)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(index.points) { point in
                            thumbnail(point, active: point.id == selected.id).id(point.id)
                        }
                    }.padding(.vertical, 5).padding(.horizontal, 4)
                }
                .scrollIndicators(.hidden)
                .onChange(of: selected.id, initial: true) { old, id in
                    withAnimation(old == id ? nil : fade) { reader.scrollTo(id, anchor: .center) }
                }
            }
            button(1)
        }.frame(height: type.isAccessibilitySize ? 110 : 90)
            .padding(.horizontal, 4).padding(.bottom, 14)
    }

    private func button(_ distance: Int) -> some View {
        Button { advance(distance) } label: {
            (distance == 1 ? NevenActionIcon.forward : .back).image(17)
                .frame(width: 44, height: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!index.points.indices.contains(position + distance))
        .keyboardShortcut(distance == 1 ? .rightArrow : .leftArrow, modifiers: [])
        .accessibilityLabel(distance == 1 ? "下一刻" : "上一刻")
        .accessibilityIdentifier(distance == 1 ? "diaryReplayNext" : "diaryReplayPrevious")
    }

    private func thumbnail(_ point: Point, active: Bool) -> some View {
        Button { current = point.id } label: {
            VStack(spacing: 6) {
                Color.clear.frame(width: 50, height: 50).overlay {
                    if let photo = point.photo {
                        DiaryPhotoImage(item: photo, expanded: false, timestamp: false)
                    } else {
                        ZStack {
                            DiaryDaylight(minute: point.minute)
                            Color.black.opacity(0.25)
                            SidebarIcon.activity(DiaryMarker.symbol(for: point.line?.sources ?? [])).glyph(20, selected: false)
                        }
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 11).inset(by: -2.5).stroke(.white.opacity(active ? 1 : 0), lineWidth: 1.8))
                Text(DiaryDayIndex.clock(point.minute)).font(.caption.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.6)
            }.opacity(active ? 1 : 0.7).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(DiaryDayIndex.clock(point.minute) + " " + point.source)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// A single photo can carry the light from one passage into the next.
/// Screenshots retain their original aspect ratio and stay out of the cover.
struct DiaryPhotoSpread: View {
    let photos: [DiaryPhoto]
    let context: DiaryDayContext
    let index: DiaryDayIndex
    let reveal: (DiaryDayIndex.Point) -> Void
    @State private var showing = false
    @State private var start: UUID?

    var body: some View {
        let pictures = photos.filter { !$0.screenshot }
        let documents = photos.filter(\.screenshot)
        VStack(alignment: .leading, spacing: 10) {
            if photos.count == 1, let picture = pictures.first, picture.illustration == nil {
                Color.clear.aspectRatio(1.38, contentMode: .fit)
                    .frame(maxWidth: 960)
                    .overlay { frame(picture) }
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: .black, location: 0.16),
                                               .init(color: .black, location: 0.76),
                                               .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .frame(maxWidth: .infinity)
            } else if let cover = pictures.first {
                HStack(spacing: 6) {
                    frame(cover)
                    if pictures.count > 1 {
                        VStack(spacing: 6) {
                            frame(pictures[1])
                            if pictures.count > 2 {
                                frame(pictures[2], more: pictures.count - 3)
                            }
                        }.containerRelativeFrame(.horizontal) { width, _ in min(215, width * 0.30) }
                    }
                }
                .frame(height: 212)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .diaryPaper()
            }
            if !documents.isEmpty { DiaryPhotoStrip(photos: documents).diaryPaper() }
        }.modifier(DiaryFramePresentation(showing: $showing, context: context, index: index, start: start, reveal: reveal))
    }

    private func frame(_ item: DiaryPhoto, more: Int = 0) -> some View {
        Button {
            start = index.points.first(where: { $0.photo?.id == item.id })?.id
            showing = true
        } label: {
            Color.clear.overlay {
                DiaryPhotoImage(item: item, expanded: false, timestamp: false, cover: true)
            }.clipped()
            .overlay {
                if more > 0 {
                    ZStack {
                        Color.black.opacity(0.38)
                        Text("+\(more)").font(.headline.monospacedDigit()).foregroundStyle(.white)
                    }
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(item.time + " 的照片")
    }
}

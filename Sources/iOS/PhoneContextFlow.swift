import SwiftUI

private let anchors: [CGPoint] = [
    .init(x: 0.50, y: 0.12), .init(x: 0.17, y: 0.36), .init(x: 0.83, y: 0.36),
    .init(x: 0.22, y: 0.77), .init(x: 0.78, y: 0.77)
]

private struct SourceGlyph: View {
    let source: FlowSource
    let selected: Bool

    var body: some View {
        switch source.glyph {
        case .device(let device):
            Canvas { context, size in
                context.scaleBy(x: size.width / 24, y: size.height / 24)
                let style = StrokeStyle(lineWidth: FlowDevice.stroke, lineCap: .round, lineJoin: .round)
                context.stroke(Path(device.outline), with: .color(selected ? PhonePalette.accent : PhonePalette.icon), style: style)
                context.stroke(Path(device.detail), with: .color(PhonePalette.accent), style: style)
            }
        case .wechat, .feishu:
            Image(source == .wechat ? "FlowWeChat" : "FlowLark").renderingMode(.original)
                .resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .opacity(selected ? 1 : 0.82)
        }
    }
}

struct PhoneContextFlow: View {
    // A native menu needs a single image. Use the same mark, including the dot, as the center of the flow.
    static let menuMark: UIImage = {
        let side: CGFloat = 22
        let dot = side * 0.117
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            UIImage(named: "NevenBase")?.draw(in: CGRect(origin: .zero, size: size))
            renderer.cgContext.setFillColor(UIColor(red: 0.322, green: 0.49, blue: 1, alpha: 1).cgColor)
            renderer.cgContext.fillEllipse(in: CGRect(x: side * 0.75875 - dot / 2, y: side * 0.679625 - dot / 2,
                                                      width: dot, height: dot))
        }.withRenderingMode(.alwaysOriginal)
    }()

    @ObservedObject var store: CaptureStore
    @ObservedObject var sync: CaptureFolderSync
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @AppStorage("flow.period") private var period = 0
    @State private var stats = FlowStatistics()
    @State private var selected: Int?
    @State private var paused = false
    @State private var elapsed = 0.0
    @State private var epoch = Date()
    @State private var revision = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 4) {
                Picker("统计周期", selection: $period) {
                    ForEach(flowPeriods.indices, id: \.self) { i in Text(flowPeriods[i]).tag(i) }
                }.pickerStyle(.segmented).padding(.horizontal, 18)
                GeometryReader { proxy in
                    let counts = flowFeeds.map { feed in
                        feed.methods.reduce(0) { $0 + stats.count($1.origin, period) }
                    }
                    ZStack {
                        TimelineView(.animation(minimumInterval: 1/30, paused: paused || reduced || phase != .active)) { clock in
                            let time = reduced ? 0 : elapsed + (paused ? 0 : clock.date.timeIntervalSince(epoch))
                            ZStack {
                                streams(time, counts)
                                ForEach(flowFeeds.indices, id: \.self) { i in
                                    let side = min(35, proxy.size.width * 0.095, proxy.size.height * 0.085)
                                    let lift = reduced ? 0 : 1.8 * sin(time * 1.1 + Double(i))
                                    SourceGlyph(source: flowFeeds[i], selected: selected == i)
                                        .frame(width: side, height: side)
                                        .scaleEffect(!reduced && selected == i ? 1.08 : 1)
                                        .position(x: anchors[i].x * proxy.size.width, y: anchors[i].y * proxy.size.height - lift)
                                }
                                mark(time: time, counts: counts, size: proxy.size)
                            }
                        }.allowsHitTesting(false).accessibilityHidden(true)
                        ForEach(flowFeeds.indices, id: \.self) { i in
                            Button { selected = i } label: {
                                VStack(spacing: 2) {
                                    Color.clear.frame(height: i == 0 ? 0 : min(55, proxy.size.height * 0.11))
                                    Text(flowFeeds[i].name).font(.subheadline.weight(.semibold))
                                    Text("\(counts[i]) 条").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }.frame(width: 104)
                                .padding(.trailing, i == 0 ? 100 : 0)
                                .frame(minHeight: 66)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .position(x: anchors[i].x * proxy.size.width - (i == 0 ? 39 : 0), y: anchors[i].y * proxy.size.height + (i == 0 ? 0 : min(27, proxy.size.height * 0.053)))
                        }
                    }
                }
                Text("\(stats.totals[period])").font(.system(size: 40, weight: .medium, design: .serif)).monospacedDigit()
                    .contentTransition(.numericText())
                Text(flowPeriods[period] + "收集 · " + String(flowFeeds.filter { feed in
                    feed.methods.contains { stats.count($0.origin, period) > 0 }
                }.count) + " 个来源").font(.subheadline).foregroundStyle(.secondary)
                Text("轻点设备或应用查看收集方式").font(.caption).foregroundStyle(.secondary).padding(.vertical, 16)
            }
            .background(RadialGradient(colors: [PhonePalette.action.opacity(0.075), PhonePalette.canvas],
                                       center: .center, startRadius: 0, endRadius: 420).ignoresSafeArea())
            .tint(PhonePalette.accent)
            .navigationTitle(flowTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { NevenActionIcon.back.label("返回", size: 22) }
                }
                if !reduced {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(paused ? "播放" : "暂停", systemImage: paused ? "play.fill" : "pause.fill") {
                            if paused { epoch = Date() } else { elapsed += Date().timeIntervalSince(epoch) }
                            paused.toggle()
                        }
                    }
                }
            }
        }
        .onAppear { if !flowPeriods.indices.contains(period) { period = 0 } }
        .onChange(of: phase) { _, state in if state == .active { revision += 1 } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in revision += 1 }
        .task(id: "\(store.recordsRevision)-\(sync.diaryRevision)-\(revision)") {
            let diary = sync.browseCatalog?.diary ?? [:]
            let records = store.records, deleted = store.collectionDeletions
            let snapshot = await Task.detached { FlowStatistics.synced(records, deleted, diary: diary) }.value
            if !Task.isCancelled { stats = snapshot }
        }
        .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let index = selected {
                let feed = flowFeeds[index]
                NavigationStack {
                    List {
                        Section {
                            ForEach(feed.methods.indices, id: \.self) { i in
                                let method = feed.methods[i]
                                LabeledContent {
                                    Text("\(stats.count(method.origin, period)) 条").monospacedDigit()
                                } label: { Label { Text(method.title) } icon: { NevenActionIcon.named(method.icon, size: 20) } }
                            }
                        } footer: {
                            Text("普通记录按首次收集日期统计，删除后保留次数。微信和飞书按已同步的日记日期统计，每条内容在同一来源只计一次，待确认的补充不计入。")
                        }
                    }.navigationTitle(feed.name + " · " + flowPeriods[period]).navigationBarTitleDisplayMode(.inline)
                }.presentationDetents([.height(440), .large]).presentationDragIndicator(.visible)
            }
        }
    }

    private func markSide(_ size: CGSize) -> CGFloat {
        min(86, size.width * 0.22, size.height * 0.17)
    }

    // Two pulses per route. The brand dot brightens only on an actual arrival.
    private func packetPhase(time: Double, index: Int, packet: Int) -> Double {
        (time / 3 + Double(packet) * 0.5 + Double(index) * 0.13).truncatingRemainder(dividingBy: 1)
    }

    private func mark(time: Double, counts: [Int], size: CGSize) -> some View {
        let side = markSide(size)
        var pulse = 0.0
        if !reduced {
            for index in counts.indices where counts[index] > 0 {
                for packet in 0..<2 {
                    let t = packetPhase(time: time, index: index, packet: packet)
                    pulse = max(pulse, max(0, 1 - 14 * min(t, 1 - t)))
                }
            }
        }
        let diameter = side * 0.117
        return ZStack {
            Image("NevenBase").resizable().scaledToFit()
                .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
            Circle().fill(Color(red: 0.322, green: 0.49, blue: 1))
                .frame(width: diameter, height: diameter)
                .shadow(color: PhonePalette.action.opacity(0.75 * pulse), radius: diameter * 0.8)
                .scaleEffect(1 + 0.25 * pulse)
                .offset(x: side * 0.25875, y: side * 0.179625)
        }
        .frame(width: side, height: side)
        .position(x: size.width * 0.5, y: size.height * 0.52)
        .allowsHitTesting(false)
    }

    private func streams(_ time: Double, _ counts: [Int]) -> some View {
        Canvas { context, size in
            let side = markSide(size)
            let hub = CGPoint(x: size.width * 0.5 + side * 0.25875, y: size.height * 0.52 + side * 0.179625)
            for i in counts.indices {
                let origin = CGPoint(x: size.width * anchors[i].x, y: size.height * anchors[i].y)
                // Keep the moving dots outside the hollow device outlines.
                let offset = min(25, size.width * 0.067, size.height * 0.065)
                let start = CGPoint(x: origin.x + (i == 0 ? 0 : origin.x < hub.x ? offset : -offset),
                                    y: origin.y + (i == 0 ? offset : 0))
                let control = CGPoint(x: i == 0 ? start.x : start.x * 0.25 + hub.x * 0.75, y: i == 0 ? (start.y + hub.y) / 2 : start.y)
                var path = Path()
                path.move(to: start)
                path.addQuadCurve(to: hub, control: control)
                let count = counts[i]
                let width = min(2.5, 1 + log2(1 + Double(count)) * 0.2)
                context.stroke(path, with: .color(.secondary.opacity(0.2)), lineWidth: 1)
                guard count > 0 else { continue }
                context.stroke(path, with: .color(PhonePalette.accent.opacity(0.32)), lineWidth: width)
                guard !reduced else { continue }
                for j in 0..<2 {
                    let t = packetPhase(time: time, index: i, packet: j)
                    let u = 1 - t
                    let x = u*u*start.x + 2*u*t*control.x + t*t*hub.x
                    let y = u*u*start.y + 2*u*t*control.y + t*t*hub.y
                    context.fill(Path(ellipseIn: CGRect(x: x-3, y: y-3, width: 6, height: 6)), with: .color(PhonePalette.action))
                    context.fill(Path(ellipseIn: CGRect(x: x-1.5, y: y-1.5, width: 3, height: 3)), with: .color(.white))
                }
            }
        }
    }
}

import SwiftUI
import WidgetKit

@main
struct WatchControls: WidgetBundle {
    var body: some Widget {
        DayWidget()
        QuickWidget()
        ReviewWidget()
        HomeWidget()
    }
}

private struct DayWidget: Widget { var body: some WidgetConfiguration { configuration(.day) } }
private struct QuickWidget: Widget { var body: some WidgetConfiguration { configuration(.quick) } }
private struct ReviewWidget: Widget { var body: some WidgetConfiguration { configuration(.review) } }
private struct HomeWidget: Widget { var body: some WidgetConfiguration { configuration(.home) } }

@MainActor private func configuration(_ action: WatchFaceAction) -> some WidgetConfiguration {
    StaticConfiguration(kind: action.kind, provider: FaceProvider(action: action)) { entry in
            VoiceWidgetLabel(entry: entry)
                .widgetURL(entry.link)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName(Text(action.title))
        .description(Text(action.hint))
        .supportedFamilies([.accessoryCircular, .accessoryInline, .accessoryRectangular, .accessoryCorner])
}

private struct FaceEntry: TimelineEntry {
    let date: Date
    let action: WatchFaceAction
    let status: WatchFaceStatus
    let link: URL?
}

private struct FaceProvider: TimelineProvider {
    let action: WatchFaceAction
    func placeholder(in context: Context) -> FaceEntry {
        .init(date: Date(), action: action, status: .init(count: 3), link: nil)
    }
    func getSnapshot(in context: Context, completion: @escaping (FaceEntry) -> Void) {
        let now = Date()
        completion(context.isPreview ? placeholder(in: context) :
            FaceEntry(date: now, action: action, status: WatchFaceBridge.readStatus().valid(at: now),
                      link: WatchFaceBridge.link(for: action)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<FaceEntry>) -> Void) {
        let now = Date()
        let state = WatchFaceBridge.readStatus()
        let link = WatchFaceBridge.link(for: action)
        var dates = [now]
        if action == .review, let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end {
            dates.append(midnight)
        } else if (action == .day && state.day != .idle) || (action == .quick && state.quick) {
            let expiry = state.date.addingTimeInterval(1801)
            if expiry > now { dates.append(expiry) }
        }
        let entries = dates.map { FaceEntry(date: $0, action: action, status: state.valid(at: $0), link: link) }
        completion(.init(entries: entries, policy: dates.count > 1 || (link == nil && action == .quick)
                         ? .after(max(dates.last!, now.addingTimeInterval(300))) : .never))
    }
}

private struct VoiceWidgetLabel: View {
    let entry: FaceEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering
    @Environment(\.redactionReasons) private var redaction
    private var action: WatchFaceAction { entry.action }
    private var status: WatchFaceStatus { entry.status }
    private var caption: String {
        switch action {
        case .day: status.day == .paused ? "全天已暂停" : status.day == .active ? "全天录音中" : "全天记录"
        case .quick: status.quick ? "速记中" : "记一条"
        case .review: status.count.map { "今天 \($0) 条" } ?? "今日回顾"
        case .home: "打开录音"
        }
    }

    @ViewBuilder private func glyph(_ size: Int) -> some View {
        if action == .home && rendering == .fullColor {
            Image("BracketSignature").renderingMode(.original).resizable().scaledToFit()
                .frame(width: CGFloat(size), height: CGFloat(size))
        } else {
            let live = (action == .day && status.day == .active) || (action == .quick && status.quick)
            let tint: Color = live ? .red : action == .day && status.day == .paused ? .orange :
                action == .quick ? Color(red: 0.43, green: 0.67, blue: 1) : .primary
            WatchFaceGlyph(action: action, size: size, paused: status.day == .paused, count: redaction.isEmpty ? status.count : nil)
                .foregroundStyle(rendering == .fullColor ? tint : .primary)
                .widgetAccentable()
        }
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Label { Text(caption) } icon: { glyph(16) }
            case .accessoryRectangular:
                HStack(spacing: 8) {
                    glyph(28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(caption).font(.headline)
                        Text(action == .review ? "手表速记" : "括号清单").font(.caption2).foregroundStyle(.secondary)
                    }.lineLimit(1).minimumScaleFactor(0.8)
                }.frame(maxWidth: .infinity, alignment: .leading)
            case .accessoryCorner:
                glyph(21).widgetLabel(caption)
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    GeometryReader { bounds in
                        glyph(Int(min(bounds.size.width, bounds.size.height) * 0.72))
                            .position(x: bounds.size.width / 2, y: bounds.size.height / 2)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("括号清单，\(caption)")
    }
}

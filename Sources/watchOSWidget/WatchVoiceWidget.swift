import SwiftUI
import WidgetKit

@main
struct WatchControls: WidgetBundle {
    var body: some Widget {
        DayWidget()
        QuickWidget()
        HomeWidget()
        LegacyLauncherWidget()
    }
}

private struct DayWidget: Widget { var body: some WidgetConfiguration { configuration(.day) } }
private struct QuickWidget: Widget { var body: some WidgetConfiguration { configuration(.quick) } }
private struct HomeWidget: Widget { var body: some WidgetConfiguration { configuration(.home) } }

// Keep pre-modular launchers working without exposing a fourth action in the guide.
private struct LegacyLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        configuration(.home, legacy: true)
    }
}

@MainActor private func configuration(_ action: WatchFaceAction, legacy: Bool = false) -> some WidgetConfiguration {
    StaticConfiguration(kind: legacy ? "suishou.watch.record" : action.kind, provider: FaceProvider(action: action)) { entry in
            VoiceWidgetLabel(entry: entry)
                .widgetURL(entry.link)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName(Text(legacy ? "括号清单 录音" : action.title))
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
        .init(date: Date(), action: action, status: .init(), link: nil)
    }
    func getSnapshot(in context: Context, completion: @escaping (FaceEntry) -> Void) {
        let now = Date()
        completion(context.isPreview || action == .home ? placeholder(in: context) :
            FaceEntry(date: now, action: action, status: WatchFaceBridge.readStatus().valid(at: now),
                      link: WatchFaceBridge.link(for: action)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<FaceEntry>) -> Void) {
        if action == .home {
            completion(.init(entries: [placeholder(in: context)], policy: .never))
            return
        }
        let now = Date()
        let state = WatchFaceBridge.readStatus()
        let link = WatchFaceBridge.link(for: action)
        var dates = [now]
        if (action == .day && state.day != .idle) || (action == .quick && state.hasQuick) {
            let expiry = state.expiresAt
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var dimmed
    private var action: WatchFaceAction { entry.action }
    private var status: WatchFaceStatus { entry.status }
    private var timer: ClosedRange<Date>? {
        switch action {
        case .day: status.dayTimer
        case .quick: status.quickTimer
        case .home: nil
        }
    }
    private var paused: Bool {
        (action == .day && status.day == .paused) || (action == .quick && status.quickPaused == true)
    }
    private var live: Bool {
        (action == .day && status.day == .active) || (action == .quick && status.quick)
    }
    private var tint: Color {
        guard rendering == .fullColor else { return .primary }
        if paused { return WatchFacePalette.paused }
        if family == .accessoryCircular { return .white }
        return live ? WatchFacePalette.glow : .primary
    }
    private var caption: String {
        switch action {
        case .day: status.day == .paused ? "全天已暂停" : status.day == .active ? "全天录音中" : "全天记录"
        case .quick: paused ? "速记已暂停" : status.quick ? "速记中" : "记一条"
        case .home: action.title
        }
    }

    @ViewBuilder private func glyph(_ size: Int) -> some View {
        if action == .home && rendering == .fullColor {
            Image("BracketSignature").renderingMode(.original).resizable().scaledToFit().unredacted()
                .frame(width: CGFloat(size), height: CGFloat(size))
        } else {
            WatchFaceGlyph(action: action, size: size, paused: paused)
                .foregroundStyle(tint)
                .widgetAccentable(live)
        }
    }

    private func elapsed(_ interval: ClosedRange<Date>) -> Text {
        Text(timerInterval: interval, countsDown: false).monospacedDigit()
    }

    @ViewBuilder private func circular(side: CGFloat) -> some View {
        if let timer {
            VStack(spacing: 0) {
                glyph(Int(side * 0.46))
                elapsed(timer)
                    .font(.system(size: side * 0.245, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .multilineTextAlignment(.center)
                    .frame(width: side * 0.78)
            }
            .transition(reduceMotion || dimmed ? .identity : .opacity)
        } else {
            glyph(Int(side * (action == .home ? 0.72 : 0.66)))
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
                        if let timer {
                            elapsed(timer).font(.caption.weight(.semibold))
                        } else {
                            Text(action == .home ? "打开应用" : "括号清单").font(.caption2).foregroundStyle(.secondary)
                        }
                    }.lineLimit(1).minimumScaleFactor(0.8)
                }.frame(maxWidth: .infinity, alignment: .leading)
            case .accessoryCorner:
                if let timer {
                    glyph(21).widgetLabel { elapsed(timer) }
                } else {
                    glyph(21).widgetLabel(caption)
                }
            default:
                ZStack {
                    if rendering == .fullColor && action != .home {
                        Circle().fill(live ? WatchFacePalette.active : WatchFacePalette.idle)
                    } else {
                        AccessoryWidgetBackground()
                    }
                    GeometryReader { bounds in
                        circular(side: min(bounds.size.width, bounds.size.height))
                            .position(x: bounds.size.width / 2, y: bounds.size.height / 2)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(action == .home ? "打开括号清单" : "括号清单，\(caption)")
    }
}

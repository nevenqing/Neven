import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

#if BRACKET_PUBLIC_CN
private let appScheme = PublicEdition.phoneScheme
private let controlPrefix = PublicEdition.phone + ".capture."
#else
private let appScheme = "dotlist"
private let controlPrefix = "com.neven.capture."
#endif

@main
struct SuishouWidgetBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        IslandNoticeWidget()
        SessionWidget()
        RecordingIslandWidget()
        if #available(iOS 18.0, *) {
            NoteControl()
            VoiceControl()
            ClipboardControl()
        }
    }
}

struct TodayWidget: Widget {
    private func todayURL(_ context: TodayContext) -> URL? {
        if context.attributes.countdown == true, let id = context.state.current?.id {
            return URL(string: appScheme + "://task/\(id.uuidString)")
        }
        return URL(string: appScheme + "://today")
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TodayAttributes.self) { context in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TodayHeading(countdown: context.attributes.countdown == true)
                    Spacer()
                    RemainingCount(context: context)
                }
                TodayTask(context: context)
            }
            .padding()
            .widgetURL(todayURL(context))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    TodayHeading(countdown: context.attributes.countdown == true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RemainingCount(context: context)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    TodayTask(context: context)
                        .padding(.top, 6)
                }
            } compactLeading: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 3) {
                        if !context.isStale && context.attributes.countdown != true {
                            TodayTaskGlyph(size: 16).foregroundStyle(islandBlue)
                        }
                        CompactCount(context: context)
                    }
                    .fixedSize()
                    CompactCount(context: context)
                }
            } compactTrailing: {
                Group {
                    if context.attributes.countdown == true, let end = context.state.current?.deadline {
                        CountdownLabel(end: end)
                    } else if context.isStale {
                        Text("打开刷新")
                    } else if context.state.showTitles, let item = context.state.current {
                        Text(verbatim: item.title).privacySensitive()
                    } else {
                        Text("今日待办")
                    }
                }
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: context.attributes.countdown == true ? 68 : 54, alignment: .trailing)
            } minimal: {
                CompactCount(context: context)
                    .foregroundStyle(islandBlue)
            }
            .widgetURL(todayURL(context))
            .keylineTint(islandBlue)
        }
    }
}

struct IslandNoticeWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: IslandNoticeAttributes.self) { context in
            // The Lock Screen and StandBy only need the general status.
            HStack {
                Text("括号清单").font(.headline).lineLimit(1).fixedSize()
                Spacer()
                Text(verbatim: context.summary).foregroundStyle(.secondary)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedNotice(context: context)
                }
            } compactLeading: {
                NoticeSymbol(context: context).accessibilityHidden(true)
            } compactTrailing: {
                Text(verbatim: context.summary)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            } minimal: {
                NoticeSymbol(context: context)
                    .accessibilityLabel(Text(verbatim: context.summary))
            }
            .keylineTint(context.noticeTint)
        }
    }
}

private typealias NoticeContext = ActivityViewContext<IslandNoticeAttributes>

private extension ActivityViewContext where Attributes == IslandNoticeAttributes {
    var needsRetry: Bool {
        state.symbol.hasPrefix("exclamationmark") || state.symbol == "applewatch"
    }

    // Compact presentations can also be mirrored to other devices.
    var summary: String {
        if isStale { return "已结束" }
        if needsRetry { return "待重试" }
        switch state.symbol {
        case "progress": return "处理中"
        case "sparkles": return "AI 整理"
        case "trash", "paperclip": return "已移除"
        case "calendar.badge.clock": return "已顺延"
        default: return "已完成"
        }
    }

    var noticeTint: Color {
        if isStale { return .gray }
        if state.symbol == "sparkles" { return Color(red: 0.74, green: 0.68, blue: 1) }
        if needsRetry { return .orange }
        return Color(red: 0.52, green: 0.90, blue: 0.73)
    }
}

private struct NoticeSymbol: View {
    let context: NoticeContext

    var body: some View {
        if !context.isStale && context.state.symbol == "progress" {
            ProgressView().controlSize(.small).tint(context.noticeTint)
        } else if !context.isStale && context.state.symbol == "sparkles" {
            // Keep the wire value compatible with activities already on screen.
            AIEyeGlyph(size: 18)
        } else {
            NevenActionIcon.named(context.isStale ? "clock" : context.state.symbol, size: 17)
                .foregroundStyle(context.noticeTint)
        }
    }
}

private struct ExpandedNotice: View {
    let context: NoticeContext
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.redactionReasons) private var redaction

    var body: some View {
        let showDetails = !context.isStale && !redaction.contains(.privacy)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            HStack(spacing: 8) {
                NoticeSymbol(context: context).accessibilityHidden(true)
                Text(verbatim: showDetails ? context.state.title : context.summary)
                    .font(.headline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .privacySensitive(showDetails)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showDetails && !context.state.actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(context.state.actions.indices.prefix(2), id: \.self) { i in
                        let action = context.state.actions[i]
                        Button(intent: IslandActionIntent(token: context.attributes.token, index: i)) {
                            Text(verbatim: action)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(minWidth: 44, minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(islandBlue)
                        .accessibilityLabel(Text(verbatim: action))
                    }
                }
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, 4)
    }
}

private let islandBlue = Color(red: 0.58, green: 0.68, blue: 1)
private typealias TodayContext = ActivityViewContext<TodayAttributes>

// This extension includes the module artwork without the app's capture model.
private struct TodayTaskGlyph: View {
    let size: CGFloat

    var body: some View {
        Image("NevenTaskSelected").renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct TodayHeading: View {
    let countdown: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Label {
            Text(countdown ? "任务倒计时" : "今日待办")
        } icon: {
            if countdown {
                NevenActionIcon.timer.image(17)
            } else {
                TodayTaskGlyph(size: 17)
            }
        }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(scheme == .dark ? islandBlue : Color(red: 0.22, green: 0.37, blue: 0.86))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

private struct CompactCount: View {
    let context: TodayContext

    var body: some View {
        if context.attributes.countdown == true {
            NevenActionIcon.timer.image(17).accessibilityLabel("任务倒计时")
        } else if context.isStale {
            NevenActionIcon.refresh.image(17)
                .accessibilityLabel("打开 括号清单 刷新")
        } else {
            let count = context.state.count
            Text(verbatim: count > 99 ? "99+" : String(count))
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .contentTransition(.numericText())
                .accessibilityLabel("今日还剩 \(count) 件待办")
        }
    }
}

private struct RemainingCount: View {
    let context: TodayContext

    var body: some View {
        if context.attributes.countdown == true, let end = context.state.current?.deadline {
            CountdownLabel(end: end)
        } else if !context.isStale {
            Text("还剩 \(context.state.count) 件")
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .contentTransition(.numericText())
        }
    }
}

private struct CountdownLabel: View {
    let end: Date
    var body: some View {
        let now = Date()
        if end > now {
            Text(timerInterval: now...end, countsDown: true)
                .monospacedDigit().lineLimit(1).frame(width: 68).minimumScaleFactor(0.8)
        } else {
            Text("已到时").font(.caption)
        }
    }
}

private struct TodayTask: View {
    let context: TodayContext
    @Environment(\.redactionReasons) private var redaction
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if context.isStale && context.attributes.countdown != true {
                Text("打开 括号清单 刷新")
            } else if context.state.count == 0 {
                Text("今日待办已完成")
            } else if let item = context.state.current {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: item.title).font(.headline).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    NevenActionIcon.clock.label(item.time, size: 16).font(.subheadline)
                        .foregroundStyle(item.time == TodayAttributes.Item.overdueLabel ? RecordTimeColor.overdue : RecordTimeColor.scheduled)
                        .monospacedDigit().lineLimit(1)
                }.privacySensitive()
                if !item.token.isEmpty && !redaction.contains(.privacy) {
                    HStack(spacing: 6) {
                        command(.complete, "完成", .check, item)
                        command(.later, "稍后 10 分", .history, item)
                        if context.state.items.count > 1 {
                            command(.next, "下一条", .forward, item)
                        }
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            } else {
                NevenActionIcon.lock.label("打开 括号清单 查看", size: 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func command(_ action: TodayCommand, _ title: String, _ symbol: NevenActionIcon, _ item: TodayAttributes.Item) -> some View {
        Button(intent: TodayTaskIntent(action, activity: context.activityID, token: item.token)) {
            HStack(spacing: 3) {
                symbol.image(14)
                Text(title)
            }
            .font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.78)
            .frame(maxWidth: .infinity, minHeight: 27)
        }
        .tint(action == .complete ? .green : islandBlue)
        .accessibilityLabel(title)
    }
}

@available(iOS 18.0, *)
private protocol NevenControl: ControlWidget {
    var target: NevenCaptureTarget { get }
}

@available(iOS 18.0, *)
private struct NoteControl: NevenControl { let target = NevenCaptureTarget.note }
@available(iOS 18.0, *)
private struct VoiceControl: NevenControl { let target = NevenCaptureTarget.voice }
@available(iOS 18.0, *)
private struct ClipboardControl: NevenControl { let target = NevenCaptureTarget.clipboard }

@available(iOS 18.0, *)
private extension NevenControl {
    private var caption: LocalizedStringResource {
        switch target {
        case .note: "快速笔记"
        case .voice: "开始录音"
        case .clipboard: "收集剪贴板"
        }
    }
    // Control Center renders symbols in the system template. Keep these in sync
    // with the corresponding App Shortcuts instead of supplying raster images.
    private var symbol: String {
        switch target {
        case .note: "square.and.pencil"
        case .voice: "mic.fill"
        case .clipboard: "doc.on.clipboard"
        }
    }
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: controlPrefix + target.rawValue) {
            ControlWidgetButton(action: OpenCaptureIntent(target)) {
                Label { Text(caption) } icon: { Image(systemName: symbol) }
            }
        }
        .displayName(caption)
    }
}

private typealias SessionContext = ActivityViewContext<SessionAttributes>
private extension ActivityViewContext where Attributes == SessionAttributes {
    var recording: Bool { state.phase == .recording || state.phase == .paused }
    var color: Color {
        switch state.phase {
        case .recording: .red
        case .paused, .failed: .orange
        case .saved: .green
        case .working: islandBlue
        }
    }
    var icon: NevenActionIcon {
        switch state.phase {
        case .recording: .waveform
        case .paused: .pause
        case .saved: .done
        case .failed: .warning
        case .working: .message
        }
    }
    var abbreviated: String {
        switch state.phase {
        case .saved: return attributes.kind == .insights ? "已就绪" : "已保存"
        case .failed: return "待重试"
        case .paused: return "已暂停"
        case .recording: return "录音中"
        case .working: return attributes.kind == .insights ? "分析中" : "转写中"
        }
    }
}

private struct SessionSymbol: View {
    let context: SessionContext
    var body: some View {
        if context.attributes.kind == .insights && context.state.phase == .working {
            AIEyeGlyph(size: 18)
        } else {
            context.icon.image(17).foregroundStyle(context.color)
        }
    }
}

private struct SessionClock: View {
    let context: SessionContext
    var body: some View {
        Group {
            if context.isStale {
                Text("请查看")
            } else if context.state.phase == .recording, let start = context.state.started {
                Text(start, style: .timer).frame(width: 64)
            } else if context.state.phase == .paused {
                let seconds = context.state.seconds
                Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
            } else {
                Text(context.abbreviated)
            }
        }
        .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
    }
}

private struct SessionPanel: View {
    let context: SessionContext
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                SessionSymbol(context: context)
                Text(context.isStale ? "打开 括号清单 查看进度" : context.state.label)
                    .font(.headline).lineLimit(2)
                Spacer(minLength: 0)
                if context.recording && !context.isStale { SessionClock(context: context) }
                if context.state.phase == .working && !context.isStale { ProgressView().controlSize(.small) }
            }
            if context.recording && !context.isStale {
                let paused = context.state.phase == .paused
                HStack {
                    Button(intent: RecordingControlIntent(token: context.attributes.token, stop: false, resume: paused)) {
                        (paused ? NevenActionIcon.play : .pause).label(paused ? "继续" : "暂停", size: 17)
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }.tint(islandBlue)
                    Button(intent: RecordingControlIntent(token: context.attributes.token, stop: true, resume: false)) {
                        NevenActionIcon.stop.label("停止并保存", size: 17)
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }.tint(.red)
                }.font(.subheadline).buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }
}

private struct SessionWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionAttributes.self) { context in
            SessionPanel(context: context).padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { SessionPanel(context: context) }
            } compactLeading: {
                SessionSymbol(context: context)
            } compactTrailing: {
                SessionClock(context: context)
            } minimal: {
                SessionSymbol(context: context).accessibilityLabel(context.abbreviated)
            }.keylineTint(context.color)
        }
    }
}

private typealias WatchContext = ActivityViewContext<WatchRecordingAttributes>

private extension ActivityViewContext where Attributes == WatchRecordingAttributes {
    var dayURL: URL? { URL(string: appScheme + "://day-recording/" + attributes.session.uuidString) }
    var dayInk: Color { isStale ? .secondary : state.phase == .paused ? .primary : .red }
    var dayTitle: String {
        if isStale { return "等待手表同步" }
        switch state.phase {
        case .recording: return "全天录音中"
        case .paused: return "已暂停"
        case .marked: return "正在记一条"
        }
    }
    var dayIcon: NevenActionIcon {
        if isStale { return .warning }
        return state.phase == .paused ? .pause : state.phase == .marked ? .microphone : .waveform
    }
    @ViewBuilder var dayClock: some View {
        let seconds = state.seconds
        if isStale || state.phase == .paused {
            Text(String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        } else {
            Text(timerInterval: state.updated.addingTimeInterval(-Double(seconds))...Date.distantFuture,
                 countsDown: false).monospacedDigit().multilineTextAlignment(.trailing)
        }
    }
}

private struct RecordingIslandPanel: View {
    let context: WatchContext
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                context.dayIcon.image(21).foregroundStyle(context.dayInk)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.dayTitle).font(.headline)
                    HStack(spacing: 4) {
                        Text("Apple Watch · 更新于")
                        Text(context.state.updated, style: .time)
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                context.dayClock.frame(width: 86, alignment: .trailing).font(.headline)
            }
            if !context.isStale && context.state.controlsAvailable {
                HStack(spacing: 12) {
                    let paused = context.state.phase == .paused
                    let marked = context.state.phase == .marked
                    if !marked {
                        control(paused ? "继续" : "暂停", paused ? .play : .pause, paused ? "resume" : "pause")
                    }
                    if !paused && (!marked || context.state.markID != nil) {
                        control(marked ? "保存这一条" : "记一条", marked ? .done : .microphone, marked ? "saveMark" : "beginMark")
                    }
                }
            }
        }
    }
    private func control(_ title: String, _ icon: NevenActionIcon, _ action: String) -> some View {
        Button(intent: DayControlIntent(session: context.attributes.session, action: action, mark: context.state.markID)) {
            HStack(spacing: 5) { icon.image(16); Text(title) }
                .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 30)
        }.buttonStyle(.bordered).buttonBorderShape(.capsule)
    }
}

private struct RecordingIslandWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WatchRecordingAttributes.self) { context in
            RecordingIslandPanel(context: context).padding().widgetURL(context.dayURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { RecordingIslandPanel(context: context) }
            } compactLeading: {
                context.dayIcon.image(18).foregroundStyle(context.dayInk)
            } compactTrailing: {
                context.dayClock.font(.caption2).foregroundStyle(context.dayInk)
                    .frame(width: context.state.seconds >= 3500 || context.isStale || context.state.phase == .paused ? 51 : 38)
            } minimal: {
                context.dayIcon.image(17).foregroundStyle(context.dayInk).accessibilityLabel(context.dayTitle)
            }.widgetURL(context.dayURL).keylineTint(context.dayInk)
        }
    }
}

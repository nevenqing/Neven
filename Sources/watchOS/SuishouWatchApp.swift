import SwiftUI
import AppIntents
import WatchKit
import WidgetKit

@main
struct SuishouWatchApp: App {
    @StateObject private var recorder = WatchVoiceRecorder.shared
    @Environment(\.scenePhase) private var scenePhase

    // A wrist raise or a permission sheet can cause inactive → active
    // without a new launch. Consume each foreground request only once.
    @State private var needsRecording = true

    init() {
        // The complication uses a static timeline. Refresh installed faces on a rename.
        let key = "watch.lastComplicationDisplayName"
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Dot清单"
        if UserDefaults.standard.string(forKey: key) != name {
            WidgetCenter.shared.reloadTimelines(ofKind: "suishou.watch.record")
            UserDefaults.standard.set(name, forKey: key)
        }
    }

    @MainActor private func startIfReady(_ phase: ScenePhase) {
        guard phase == .active, needsRecording else { return }
        needsRecording = false
        if recorder.dayStartedAt == nil { recorder.begin() }
    }

    var body: some Scene {
        WindowGroup {
            WatchVoiceView(recorder: recorder)
                .onOpenURL { url in
                    guard url.scheme == "suishou-watch", url.host == "record" else { return }
                    if recorder.dayStartedAt != nil {
                        if recorder.markedClip == nil { recorder.toggleMark() }
                    } else {
                        needsRecording = true
                        startIfReady(scenePhase)
                    }
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .background { needsRecording = true }
                    if phase == .active {
                        startIfReady(phase)
                        recorder.deliverPending()
                    }
                }
        }
        .backgroundTask(.appRefresh) { _ in
            await recorder.retryAfterReconnect()
        }
        .backgroundTask(.watchConnectivity) {
            await recorder.handleConnectivityWake()
        }
    }
}

private enum WatchPalette {
    static let ink = Color(red: 0.98, green: 0.976, blue: 0.96)
    static let action = Color(red: 0.25, green: 0.40, blue: 0.92)
    static let glow = Color(red: 0.58, green: 0.68, blue: 1)
    static let recording = Color(red: 1, green: 0.36, blue: 0.32)
}

private struct WatchVoiceView: View {
    @ObservedObject var recorder: WatchVoiceRecorder

    private var feedback: (title: String, icon: String, color: Color, hint: String) {
        if recorder.isStarting { return ("准备录音", "mic", .secondary, "正在启动麦克风") }
        switch recorder.status {
        case .ready: return ("Dot清单", "waveform", WatchPalette.glow, "轻点开始录音")
        case .awaitingRead: return ("录音暂不可读", "clock", .orange, "已保留，稍后自动重试")
        case .waiting: return ("已录好", "checkmark.circle", WatchPalette.glow, "等待 iPhone 接收")
        case .received: return ("iPhone 已接收", "iphone", WatchPalette.glow, "等待转写")
        case .transcribing: return ("转写中", "waveform", WatchPalette.glow, "iPhone 正在处理")
        case .awaitingResult: return ("iPhone 已接收", "clock", WatchPalette.glow, "等待结果，可在手机查看")
        case .needsAttention: return ("录音已保留", "exclamationmark.circle", .orange, "在手机「手表录音」重试")
        case .discarded: return ("录音已移除", "xmark.circle", .secondary, "轻点再录一条")
        case .saved: return ("已存入笔记", "note.text", .green, "待分类 · 轻点再录一条")
        case .savedTask: return ("已存入任务", "checkmark.circle.fill", .green, "待分类 · 轻点再录一条")
        case .microphoneDenied: return ("麦克风未开启", "mic.slash.fill", .orange, "请在设置中允许录音")
        case .failedToStart: return ("录音未启动", "exclamationmark.circle.fill", .orange, "轻点重试")
        case .noSpeech: return ("没听到人声", "mic.slash", .secondary, "轻点再录一次")
        case .cleanupPending: return ("录音待清理", "clock", .secondary, "稍后自动重试")
        }
    }

    var body: some View {
        if recorder.dayStartedAt != nil {
            DayPanel(recorder: recorder, hint: recorder.status == .ready ? "互点两下，记一条" : feedback.title)
        } else if let start = recorder.startedAt {
            RecordingPanel(recorder: recorder).id(start)
        } else {
            idle
        }
    }

    private var idle: some View {
        GeometryReader { bounds in
            let diameter = min(82, max(54, bounds.size.height * 0.37))
            VStack(spacing: 1) {
                HStack(spacing: 5) {
                    if recorder.status == .ready && !recorder.isStarting {
                        BrandMark(ink: WatchPalette.ink).frame(width: 23, height: 23)
                        Text(feedback.title).font(.headline)
                            .lineLimit(1).minimumScaleFactor(0.78)
                            .foregroundStyle(WatchPalette.ink)

                    } else {
                        Image(systemName: feedback.icon)
                            .foregroundStyle(feedback.color)
                            .accessibilityHidden(true)
                        Text(feedback.title)
                    }
                }
                .font(.headline)
                .frame(height: min(34, bounds.size.height * 0.22))
                Button {
                    recorder.begin()
                } label: {
                    ZStack {
                        if recorder.isStarting {
                            Circle().fill(WatchPalette.action.opacity(0.22))
                            ProgressView()
                        } else {
                            Circle().fill(WatchPalette.action)
                            Image(systemName: "mic.fill")
                                .font(.system(size: diameter * 0.44, weight: .medium))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: diameter, height: diameter)
                    .contentShape(Circle())
                }
                .buttonStyle(VoiceControlStyle())
                .disabled(recorder.isStarting)
                .accessibilityIdentifier("voiceToggle")
                .accessibilityLabel("开始录音")
                Text(recorder.dayMessage ?? feedback.hint)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.76))
                DayStartButton(recorder: recorder)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// Only offer the primary gesture while the stop control is on screen.
// Keeping it off the idle screen also avoids an accidental second take.
private struct RecordingStopGesture: ViewModifier {
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) {
            content.handGestureShortcut(.primaryAction, isEnabled: enabled)
        } else {
            content
        }
    }
}

private struct RecordingPanel: View {
    @ObservedObject var recorder: WatchVoiceRecorder
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .body) private var clockSize = 26
    @ScaledMetric(relativeTo: .footnote) private var statusSize = 13
    @State private var confirmDiscard = false
    @State private var resumeOnCancel = false
    @State private var failure: String?

    private var paused: Bool { recorder.isPaused }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let diameter = min(68, max(52, width * 0.34))
            let inset = max(26, width * 0.16)
            ZStack {
                Color.black
                if !dimmed {
                    RadialGradient(colors: [WatchPalette.action.opacity(paused ? 0.08 : 0.14), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.55), startRadius: 0, endRadius: width * 0.64)
                }

                let statusX = width * 0.275
                let statusY = width < 172 ? height * 0.084 : height * 0.102
                let landed = arrived || dimmed || reduceMotion || paused || phase != .active
                HStack(spacing: 5) {
                    Circle()
                        .fill(landed ? (paused ? WatchPalette.glow : WatchPalette.recording) : WatchPalette.action)
                        .frame(width: 6, height: 6)
                        .scaleEffect(landed ? 1 : 3.1)
                        .offset(x: landed ? 0 : width * 0.5 - (statusX - width * 0.18 + 3),
                                y: landed ? 0 : height * 0.5 - statusY)
                        .allowsHitTesting(false)
                    Text(paused ? "已暂停" : "录音中")
                        .font(.system(size: min(statusSize, width * 0.077), weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(width: width * 0.36, alignment: .leading)
                .position(x: statusX, y: statusY)
                .zIndex(1)
                .accessibilityElement(children: .combine)
                .onAppear {
                    // The recorder is already running. Never gate audio or controls on motion.
                    if landed { arrived = true }
                    else { withAnimation(.smooth(duration: 0.32)) { arrived = true } }
                }

                Group {
                    if paused {
                        duration
                    } else {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in duration }
                    }
                }
                .font(.system(size: min(clockSize, width * 0.16), weight: .medium, design: .default)
                    .monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: width * 0.85)
                .position(x: width / 2, y: height * 0.303)

                ZStack {
                    VoiceMeter(recorder: recorder, live: !paused && !dimmed && phase == .active,
                               diameter: diameter)
                        .frame(width: width * 0.91, height: diameter)
                    Button {
                        if paused { resume() } else { recorder.pause() }
                    } label: {
                        ZStack {
                            VoiceDisc(primary: true)
                            if paused {
                                Image(systemName: "play.fill")
                                    .font(.system(size: diameter * 0.37, weight: .medium))
                                    .offset(x: diameter * 0.02)
                            } else {
                                Image(systemName: "pause.fill")
                                    .font(.system(size: diameter * 0.37, weight: .medium))
                            }
                        }
                        .frame(width: diameter, height: diameter)
                        .contentShape(Circle())
                    }
                    .buttonStyle(VoiceControlStyle())
                    .accessibilityIdentifier("voicePause")
                    .accessibilityLabel(paused ? "继续录音" : "暂停录音")
                    .accessibilityHint(paused ? "继续本次录音" : "暂停后仍可继续或保存")
                }
                .position(x: width / 2, y: height * 0.555)

                HStack {
                    Button {
                        resumeOnCancel = !paused
                        recorder.pause()
                        confirmDiscard = true
                    } label: {
                        control("xmark", color: .white, width: width)
                    }
                    .accessibilityLabel("关闭录音")
                    .accessibilityHint("先暂停，确认后放弃本次录音")
                    .accessibilityIdentifier("voiceClose")
                    Spacer(minLength: 0)
                    DayStartButton(recorder: recorder)
                    Spacer(minLength: 0)
                    Button { recorder.stop() } label: {
                        control("stop.fill", color: WatchPalette.recording, width: width)
                    }
                    .modifier(RecordingStopGesture(enabled: !confirmDiscard && failure == nil && phase == .active))
                    .accessibilityLabel("结束并保存")
                    .accessibilityIdentifier("voiceToggle")
                }
                .buttonStyle(VoiceControlStyle())
                .padding(.horizontal, inset - 22)
                .position(x: width / 2, y: height * 0.84)
            }
            .foregroundStyle(.white)
        }
        .ignoresSafeArea(.container)
        .alert("放弃这段录音？", isPresented: $confirmDiscard) {
            Button("放弃录音", role: .destructive) {
                if !recorder.discard() { failure = "未能放弃，录音已保留" }
            }
            Button(resumeOnCancel ? "继续录音" : "保持暂停", role: .cancel) {
                if resumeOnCancel { resume() }
            }
        }
        .alert(failure ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        }
    }

    private func resume() {
        if !recorder.resume() { failure = "未能继续，请重试或结束保存" }
    }

    private var duration: some View {
        let total = Int(max(0, recorder.elapsed))
        let time = total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
        return Text(time).accessibilityLabel("录音时长").accessibilityValue(time)
    }

    private func control(_ symbol: String, color: Color, width: CGFloat) -> some View {
        let size = min(40, max(32, width * 0.195))
        return ZStack {
            VoiceDisc().frame(width: size, height: size)
            Image(systemName: symbol)
                .foregroundStyle(color)
                .font(.system(size: size * 0.43, weight: .bold))
        }
        .frame(width: 44, height: 44)
        .contentShape(Circle())
    }
}

private struct DayStartButton: View {
    @ObservedObject var recorder: WatchVoiceRecorder
    @State private var confirming = false
    @State private var resumeOnCancel = false

    var body: some View {
        Button("全天") {
            resumeOnCancel = recorder.startedAt != nil && !recorder.isPaused
            if resumeOnCancel { recorder.pause() }
            confirming = true
        }
            .font(.footnote.weight(.medium))
            .buttonStyle(.plain)
            .foregroundStyle(WatchPalette.glow)
            .frame(width: 52, height: 36)
            .disabled(recorder.isStarting)
            .accessibilityLabel("开启全天记录")
            .accessibilityIdentifier("dayStart")
            .alert("开启全天记录？", isPresented: $confirming) {
                Button("同意并开启") { recorder.beginDay() }
                Button("取消", role: .cancel) {
                    if resumeOnCancel { _ = recorder.resume() }
                }
            } message: {
                Text((recorder.startedAt == nil ? "" : "当前速记会先保存。") +
                     "请先征得在场人同意。持续录音会加快耗电。iPhone 本地转写并提取片段同步到日记，处理成功后删除录音。可随时暂停或结束。")
            }
    }
}

private struct DayPanel: View {
    @ObservedObject var recorder: WatchVoiceRecorder
    let hint: String
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var confirmStop = false

    private var marking: Bool { recorder.markedClip != nil }
    private var paused: Bool { recorder.dayPaused }

    var body: some View {
        GeometryReader { box in
            let side = min(60, max(42, box.size.height * 0.34))
            VStack(spacing: 1) {
                HStack(spacing: 5) {
                    Circle().fill(paused ? Color.orange : WatchPalette.recording).frame(width: 7, height: 7)
                    Text(paused ? "全天已暂停" : "全天记录中")
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let n = Int(recorder.dayElapsed)
                        Text(String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)).monospacedDigit()
                    }
                }.font(.footnote.weight(.medium))
                Spacer(minLength: 1)
                ZStack {
                    VoiceMeter(recorder: recorder, live: !paused && !dimmed && phase == .active, diameter: side)
                        .frame(height: side)
                    Button { recorder.toggleMark() } label: {
                        Image(systemName: marking ? "checkmark" : "mic.fill")
                            .font(.system(size: side * 0.43, weight: .semibold))
                            .frame(width: side, height: side)
                            .background(marking ? WatchPalette.recording : WatchPalette.action, in: Circle())
                    }
                    .buttonStyle(VoiceControlStyle())
                    .modifier(RecordingStopGesture(enabled: !paused && !confirmStop && phase == .active))
                    .disabled(paused)
                    .opacity(paused ? 0.4 : 1)
                    .accessibilityLabel(marking ? "完成临时速记" : "开始临时速记")
                    .accessibilityIdentifier("dayMark")
                }
                if let clip = recorder.markedClip {
                    HStack(spacing: 4) {
                        Text("速记中")
                        Text(clip.startedAt, style: .timer).monospacedDigit().fixedSize()
                        Text("· 再互点保存")
                    }.foregroundStyle(WatchPalette.recording)
                } else {
                    Text(paused ? "已暂停收音" : (recorder.dayMessage ?? hint))
                        .foregroundStyle(recorder.status == .saved || recorder.status == .savedTask ? Color.green : .secondary)
                }
                Spacer(minLength: 1)
                HStack(spacing: 10) {
                    Button { recorder.toggleDayPause() } label: {
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity)
                    }.accessibilityLabel(paused ? "恢复全天记录" : "暂停全天记录")
                    Button { confirmStop = true } label: {
                        Image(systemName: "stop.fill").foregroundStyle(WatchPalette.recording)
                            .frame(maxWidth: .infinity)
                    }.accessibilityLabel("结束全天记录")
                }
                .padding(.horizontal, 12)
                .disabled(marking)
                .opacity(marking ? 0.35 : 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.68)
        }
        .alert("结束全天记录？", isPresented: $confirmStop) {
            Button("结束并保存") { recorder.endDay() }
            Button("继续记录", role: .cancel) {}
        }
    }
}

private struct VoiceDisc: View {
    var primary = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        Circle()
            .fill(primary ? WatchPalette.action : (opaque ? Color(white: 0.18) : Color.white.opacity(0.12)))
            .overlay {
                Circle().strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.05), .white.opacity(0.2)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.8)
            }
    }
}

private struct VoiceMeter: View {
    let recorder: WatchVoiceRecorder
    let live: Bool
    let diameter: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var samples = Array(repeating: 0.0, count: 12)

    var body: some View {
        Canvas { context, size in
            let half = size.width / 2
            let gap = diameter / 2 + 4
            let count = max(1, min(samples.count, Int((half - gap) / 6)))
            let pitch = (half - gap) / CGFloat(count)
            let barWidth = min(4, pitch * 0.55)
            for index in 0..<count {
                let strength = live && !reduceMotion ? samples[index] : 0
                let fade = 1 - 0.36 * CGFloat(index) / CGFloat(count)
                let height = barWidth + CGFloat(strength) * (diameter * 0.85 - barWidth) * fade
                let offset = gap + pitch * (CGFloat(index) + 0.5)
                for x in [half - offset, half + offset] {
                    let rect = CGRect(x: x - barWidth / 2, y: (size.height - height) / 2,
                                      width: barWidth, height: height)
                    let bar = Path(roundedRect: rect, cornerRadius: barWidth / 2)
                    let color = live ? WatchPalette.glow : WatchPalette.ink
                    context.fill(bar, with: .color(color.opacity((live ? 0.55 : 0.32) + 0.44 * strength)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: live && !reduceMotion) {
            samples = Array(repeating: 0, count: samples.count)
            guard live && !reduceMotion else { return }
            while !Task.isCancelled {
                let level = max(recorder.level(), samples[0] * 0.62)
                if level != 0 || samples.contains(where: { $0 != 0 }) {
                    samples = [level > 0.015 ? level : 0] + samples.dropLast()
                }
                do { try await Task.sleep(for: .milliseconds(60)) } catch { break }
            }
        }
    }
}

private struct VoiceControlStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

@available(watchOS 26.0, *)
struct ToggleWatchRecording: AppIntent {
    static var title: LocalizedStringResource = "开始或结束录音"
    static var supportedModes: IntentModes { .foreground(.dynamic) }

    @MainActor
    func perform() async throws -> some IntentResult {
        let recorder = WatchVoiceRecorder.shared
        // Decide before foregrounding. Foregrounding itself can auto-start recording.
        if recorder.dayStartedAt != nil {
            if recorder.markedClip == nil && WKApplication.shared().applicationState != .active {
                try await continueInForeground(alwaysConfirm: false)
            }
            recorder.toggleMark()
        } else if recorder.startedAt != nil {
            recorder.stop()
        } else if !recorder.isStarting {
            if WKApplication.shared().applicationState != .active {
                try await continueInForeground(alwaysConfirm: false)
            }
            recorder.begin()
        }
        return .result()
    }
}

@available(watchOS 26.0, *)
struct WatchRecordingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleWatchRecording(),
                    phrases: ["切换\(.applicationName)录音"],
                    shortTitle: "速记开关", systemImageName: "waveform.circle")
    }
}

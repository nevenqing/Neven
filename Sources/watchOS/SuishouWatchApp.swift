import SwiftUI
import AppIntents
import WatchKit
import WidgetKit

@main
struct SuishouWatchApp: App {
    @StateObject private var recorder = WatchVoiceRecorder.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Keep the legacy launcher installed across gallery and artwork updates.
        let key = "watch.modePicker.complicationDisplayName"
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "括号清单"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let presentation = name + "." + build
        if UserDefaults.standard.string(forKey: key) != presentation {
            WidgetCenter.shared.reloadAllTimelines()
            UserDefaults.standard.set(presentation, forKey: key)
        }
    }

    var body: some Scene {
        WindowGroup {
            WatchVoiceView(recorder: recorder)
                // Opening the app or raising the wrist only
                // restores the current panel. Only an explicit action records.
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { recorder.deliverPending() }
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

    @Environment(\.scenePhase) private var phase
    @State private var showReview = false
    @State private var pendingFace: WatchFaceAction?
    @State private var requestedAt = Date.distantPast
    @State private var confirmDay = false
    @State private var minimizedDay: Date?

    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var notice: CaptureNotice?

    var body: some View {
        ZStack {
            if let day = recorder.dayStartedAt, minimizedDay != day || recorder.markedClip != nil {
                DayPanel(recorder: recorder, notice: notice) {
                    minimizedDay = day
                }
                .id(day)
                .onAppear { minimizedDay = nil }
            } else if let start = recorder.startedAt {
                RecordingPanel(recorder: recorder, start: start).id(start)
            } else {
                home(recordingDay: recorder.dayStartedAt != nil)
            }
        }
        .onOpenURL { url in
            guard let action = WatchFaceBridge.resolve(url) else { return }
            pendingFace = action
            requestedAt = Date()
            openFaceIfReady()
        }
        .onChange(of: phase) { _, _ in openFaceIfReady() }
        .sheet(isPresented: $showReview, onDismiss: openFaceIfReady) {
            TodayReview(recorder: recorder)
        }
        .onChange(of: recorder.startedAt) { _, start in
            if start != nil { showReview = false; confirmDay = false }
        }
        .onChange(of: recorder.markedClip?.id) { _, id in
            if id != nil { showReview = false }
        }
        // Keep one feedback lifetime across the expanded and minimized panels.
        .onChange(of: recorder.status) { _, status in
            switch status {
            case .saved, .savedTask:
                notice = status == .savedTask ? .task : .note
                if phase == .active && !dimmed { WKInterfaceDevice.current().play(.success) }
            case .noSpeech: notice = .silent
            case .discarded: notice = .discarded
            case .awaitingRead: notice = .finishing
            case .waiting: notice = .recorded
            case .ready: notice = nil
            default: break
            }
        }
        .onChange(of: recorder.dayMessage) { _, message in
            if message == "全天记录已结束" { notice = .ended }
            if message == nil { notice = nil }
        }
        .task(id: notice) {
            guard notice != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            notice = nil
        }
    }

    private func openFaceIfReady() {
        guard phase == .active, let action = pendingFace else { return }
        if Date().timeIntervalSince(requestedAt) > 5 { pendingFace = nil; return }
        if showReview && action != .review { showReview = false; return }
        pendingFace = nil
        minimizedDay = nil
        confirmDay = false
        switch action {
        case .day:
            if recorder.startedAt == nil && recorder.dayStartedAt == nil && !recorder.isStarting {
                confirmDay = true
            }
        case .quick: recorder.startFromFace()
        case .review: showReview = true
        case .home: break
        }
    }

    private func home(recordingDay: Bool) -> some View {
        GeometryReader { bounds in
            let gap = min(10, max(4, (bounds.size.height - 158) / 3))
            let height = min(52, max(39, (bounds.size.height - 32 - 3 * gap) / 3))
            VStack(spacing: gap) {
                VStack(spacing: gap) {
                    if recordingDay {
                        Button { minimizedDay = nil } label: {
                            VStack(spacing: 2) {
                                HStack(spacing: 5) {
                                    Circle().fill(WatchPalette.recording).frame(width: 6, height: 6)
                                    Text("全天录音中")
                                    NevenActionIcon.forward.image(13).foregroundStyle(.secondary).accessibilityHidden(true)
                                }.font(.footnote.weight(.medium))
                                DayClock(recorder: recorder, padded: true)
                                    .font(.system(size: min(26, height * 0.5), weight: .medium))
                            }
                            .frame(maxWidth: .infinity, minHeight: height)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("dayControls")
                        .accessibilityHint("查看时长、暂停或结束录音")
                    }
                    Button {
                        if recordingDay { recorder.toggleMark() } else { recorder.begin() }
                    } label: {
                        modeLabel("记一条", symbol: .microphone,
                                  fill: WatchPalette.action, height: height)
                    }
                    .modifier(RecordingGesture(enabled: phase == .active && !confirmDay && !recorder.isStarting))
                    .accessibilityIdentifier("voiceToggle")
                    if !recordingDay {
                        Button { confirmDay = true } label: {
                            modeLabel("全天记录", symbol: .dayWave, fill: Color(white: 0.16), height: height)
                        }
                        .accessibilityIdentifier("dayStart")
                        .accessibilityHint("确认后开始全天录音")
                        .alert("开启全天录音？", isPresented: $confirmDay) {
                            Button("同意并开启") { recorder.beginDay() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("请先征得在场人同意。持续录音会加快耗电，可随时暂停或结束。iPhone 本地转写并提取片段同步到日记，处理成功后删除录音。")
                        }
                    }
                    Button { showReview = true } label: {
                        HStack(spacing: 7) {
                            WatchFaceGlyph(action: .review, size: 22, count: recorder.currentCount)
                            Text("今日回顾").font(.body.weight(.medium))
                        }
                        .foregroundStyle(WatchPalette.glow)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .contentShape(Rectangle())
                    }.accessibilityIdentifier("watchReview")
                }
                CaptureHint(recorder: recorder, notice: notice)
            }
            .buttonStyle(VoiceControlStyle())
            .disabled(recorder.isStarting)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func modeLabel(_ title: String, symbol: NevenActionIcon, fill: Color, height: CGFloat) -> some View {
        HStack(spacing: 7) {
            symbol.image(20).accessibilityHidden(true)
            Text(title)
        }
        .font(.body.weight(.semibold))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: height)
        .background(fill, in: Capsule())
        .contentShape(Capsule())
    }
}

// The primary gesture always controls a quick capture, never the day session.
private struct RecordingGesture: ViewModifier {
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) {
            content.handGestureShortcut(.primaryAction, isEnabled: enabled)
        } else {
            content
        }
    }
}

private struct PromoteToDayButton: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                NevenActionIcon.dayWave.image(15).accessibilityHidden(true)
                Text("全天")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(WatchPalette.glow)
            .padding(.horizontal, 7).frame(height: 25)
            .background(WatchPalette.action.opacity(0.23), in: Capsule())
            .frame(minWidth: 52, minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(VoiceControlStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityIdentifier("switchToDay")
        .accessibilityLabel("将本次录音并入全天录音")
    }
}

private struct RecordingPanel: View {
    @ObservedObject var recorder: WatchVoiceRecorder
    let start: Date
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .body) private var clockSize = 34
    @ScaledMetric(relativeTo: .footnote) private var statusSize = 13
    @State private var confirmDay = false
    @State private var confirmDiscard = false
    @State private var resumeOnCancel = false
    @State private var failure: String?

    private var paused: Bool { recorder.isPaused }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let diameter = min(58, max(46, width * 0.30))
            let inset = max(27, width * 0.17)
            ZStack {
                Color.black
                if !dimmed {
                    RadialGradient(colors: [WatchPalette.action.opacity(paused ? 0.08 : 0.14), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.55), startRadius: 0, endRadius: width * 0.64)
                }

                let statusX = width * 0.29
                let statusY = height * 0.207
                let landed = arrived || dimmed || reduceMotion || paused || phase != .active
                HStack(spacing: 5) {
                    Circle()
                        .fill(landed ? (paused ? Color.orange : WatchPalette.recording) : WatchPalette.action)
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

                PromoteToDayButton(enabled: !paused && !confirmDiscard && failure == nil) {
                    confirmDay = true
                }
                .position(x: width * 0.73, y: statusY)

                Group {
                    if paused || dimmed || phase != .active {
                        duration
                    } else {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in duration }
                    }
                }
                .font(.system(size: min(clockSize, width * 0.19), weight: .medium).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: width * 0.9)
                .position(x: width / 2, y: height * 0.38)

                VoiceMeter(recorder: recorder, live: !paused && !dimmed && phase == .active, diameter: 0)
                    .frame(width: width * 0.86, height: height * 0.17)
                    .position(x: width / 2, y: height * 0.565)

                HStack(spacing: 0) {
                    Button {
                        resumeOnCancel = !paused
                        recorder.pause()
                        confirmDiscard = true
                    } label: {
                        control(.close, color: .white, width: width)
                    }
                    .accessibilityLabel("关闭录音")
                    .accessibilityHint("先暂停，确认后放弃本次录音")
                    .accessibilityIdentifier("voiceClose")
                    Spacer(minLength: 0)
                    Button {
                        if paused { resume() } else { recorder.pause() }
                    } label: {
                        VoiceDisc(primary: true)
                            .frame(width: diameter, height: diameter)
                            .overlay {
                                (paused ? NevenActionIcon.play : .pause).image(Int((diameter * 0.52).rounded()))
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Circle())
                    }
                    .accessibilityIdentifier("voicePause")
                    .accessibilityLabel(paused ? "继续录音" : "暂停录音")
                    .accessibilityHint(paused ? "继续本次录音" : "暂停后仍可继续或保存")
                    Spacer(minLength: 0)
                    Button { recorder.stop() } label: {
                        control(.stop, color: WatchPalette.recording, width: width)
                    }
                    .modifier(RecordingGesture(enabled: !confirmDay && !confirmDiscard && failure == nil && phase == .active))
                    .accessibilityLabel("结束并保存")
                    .accessibilityIdentifier("voiceToggle")
                }
                .buttonStyle(VoiceControlStyle())
                .padding(.horizontal, inset - 22)
                .position(x: width / 2, y: height * 0.81)
            }
            .foregroundStyle(.white)
        }
        .ignoresSafeArea(.container)
        .alert("转为全天录音？", isPresented: $confirmDay) {
            Button("确认") {
                do { try recorder.switchToDay(from: start) }
                catch { failure = "未能切换，单次录音仍在继续" }
            }
        } message: {
            Text("无法转回单次录音")
        }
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

    private func control(_ symbol: NevenActionIcon, color: Color, width: CGFloat) -> some View {
        let size = min(40, max(32, width * 0.195))
        return ZStack {
            VoiceDisc().frame(width: size, height: size)
            symbol.image(Int((size * 0.57).rounded()))
                .foregroundStyle(color).accessibilityHidden(true)
        }
        .frame(width: 44, height: 44)
        .contentShape(Circle())
    }
}

private enum CaptureNotice: String {
    case note = "已存入笔记"
    case task = "已存入任务"
    case ended = "全天录音已结束"
    case silent = "没听到人声"
    case discarded = "已放弃录音"
    case finishing = "正在保存"
    case recorded = "已录好"
}

private struct CaptureHint: View {
    @ObservedObject var recorder: WatchVoiceRecorder
    let notice: CaptureNotice?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var warning: String? {
        if let message = recorder.dayMessage, message != "全天记录已结束" { return message }
        switch recorder.status {
        case .needsAttention: return "请在手机「手表录音」重试"
        case .microphoneDenied: return "请在设置中允许录音"
        case .failedToStart: return "未能录音，请重试"
        case .cleanupPending: return "录音稍后自动清理"
        default: return nil
        }
    }

    var body: some View {
        Group {
            if recorder.isStarting {
                Text("正在启动麦克风")
            } else if let warning {
                Text(warning).foregroundStyle(.orange)
            } else if let notice {
                HStack(spacing: 4) {
                    if notice == .note || notice == .task {
                        NevenActionIcon.done.image(16).foregroundStyle(.green)
                            .accessibilityHidden(true)
                    }
                    Text(notice.rawValue).foregroundStyle(.white)
                }
                .id(notice)
                .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.94)))
            } else if recorder.status == .awaitingRead {
                Text("稍后自动重试")
            } else if recorder.dayStartedAt != nil {
                DayCaptureTips()
            } else {
                Text("互点两下直接速记")
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.white.opacity(0.72))
        .frame(height: 18)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: notice)
    }
}

private struct DayClock: View {
    @ObservedObject var recorder: WatchVoiceRecorder
    var padded = false
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: recorder.dayPaused || dimmed || phase != .active)) { _ in
            let n = Int(recorder.dayElapsed)
            Text(!padded && n < 3600 ? String(format: "%02d:%02d", n / 60, n % 60)
                 : String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60))
                .monospacedDigit()
        }
    }
}

private struct DayCaptureTips: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showGesture = false

    var body: some View {
        Text(showGesture ? "互点两下记一条" : "点麦克风按钮记一条")
            .contentTransition(.opacity)
            .accessibilityLabel("点麦克风按钮或互点两下，记一条")
            .task(id: phase == .active && !dimmed) {
                guard phase == .active, !dimmed else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        showGesture.toggle()
                    }
                }
            }
    }
}

private struct DayPanel: View {
    @ObservedObject var recorder: WatchVoiceRecorder
    let notice: CaptureNotice?
    let minimize: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var confirmStop = false
    @State private var lastTap = Date.now

    private var marking: Bool { recorder.markedClip != nil }
    private var paused: Bool { recorder.dayPaused }
    private var canMinimize: Bool { !paused && !marking && !confirmStop }

    var body: some View {
        GeometryReader { box in
            let side = min(60, max(42, box.size.height * 0.34))
            VStack(spacing: 1) {
                HStack(spacing: 5) {
                    WatchFaceGlyph(action: .day, size: 17, paused: paused)
                        .foregroundStyle(paused ? Color.orange : WatchPalette.recording)
                    Text(paused ? "全天已暂停" : "全天录音中")
                    DayClock(recorder: recorder)
                }
                .font(.footnote.weight(.medium))
                Spacer(minLength: 1)
                ZStack {
                    VoiceMeter(recorder: recorder, live: !paused && !dimmed && phase == .active,
                               diameter: side, ambient: !marking, marking: marking)
                        .frame(height: side)
                    Button { recorder.toggleMark() } label: {
                        (marking ? NevenActionIcon.check : .microphone)
                            .image(Int((side * 0.53).rounded()))
                            .foregroundStyle(.white)
                            .frame(width: side, height: side)
                            .background(marking ? WatchPalette.recording : WatchPalette.action, in: Circle())
                    }
                    .buttonStyle(VoiceControlStyle())
                    .modifier(RecordingGesture(enabled: !paused && !confirmStop && phase == .active))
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
                } else if paused {
                    Text("已暂停收音").foregroundStyle(.secondary)
                } else {
                    CaptureHint(recorder: recorder, notice: notice)
                }
                Spacer(minLength: 1)
                HStack(spacing: 10) {
                    Button { recorder.toggleDayPause() } label: {
                        (paused ? NevenActionIcon.play : .pause).image(18)
                            .frame(maxWidth: .infinity)
                    }.accessibilityLabel(paused ? "恢复全天记录" : "暂停全天记录")
                    Button { confirmStop = true } label: {
                        NevenActionIcon.stop.image(18).foregroundStyle(WatchPalette.recording)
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
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { lastTap = .now })
        // Only dismiss controls. The same recording session owns the microphone.
        .task(id: canMinimize ? lastTap : nil) {
            guard canMinimize else { return }
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard !Task.isCancelled, canMinimize, recorder.dayStartedAt != nil else { return }
            minimize()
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
    var ambient = false
    var marking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var samples = Array(repeating: 0.0, count: 12)

    private var sampleInterval: Duration? {
        guard live && !reduceMotion else { return nil }
        return .milliseconds(ambient ? 120 : 60)
    }

    var body: some View {
        Canvas { context, size in
            let half = size.width / 2
            let gap = diameter > 0 ? diameter / 2 + 4 : 0
            let count = max(1, min(samples.count, Int((half - gap) / 6)))
            let pitch = (half - gap) / CGFloat(count)
            let barWidth = min(4, pitch * 0.55)
            for index in 0..<count {
                let strength = live && !reduceMotion ? samples[index] : 0
                let fade = 1 - 0.36 * CGFloat(index) / CGFloat(count)
                let height = barWidth + CGFloat(strength) * (size.height * (ambient ? 0.38 : 0.9) - barWidth) * fade
                let offset = gap + pitch * (CGFloat(index) + 0.5)
                for x in [half - offset, half + offset] {
                    let rect = CGRect(x: x - barWidth / 2, y: (size.height - height) / 2,
                                      width: barWidth, height: height)
                    let bar = Path(roundedRect: rect, cornerRadius: barWidth / 2)
                    let color = live ? (marking ? WatchPalette.recording : WatchPalette.glow) : WatchPalette.ink
                    context.fill(bar, with: .color(color.opacity((live ? 0.55 : 0.32) + 0.44 * strength)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: sampleInterval) {
            guard let sampleInterval else {
                samples = Array(repeating: 0, count: samples.count)
                return
            }
            while !Task.isCancelled {
                let level = max(recorder.level(), samples[0] * 0.74)
                if level != 0 || samples.contains(where: { $0 != 0 }) {
                    samples = [level > 0.015 ? level : 0] + samples.dropLast()
                }
                do { try await Task.sleep(for: sampleInterval) } catch { break }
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
        try await WatchVoiceRecorder.shared.quickCaptureGesture {
            if WKApplication.shared().applicationState != .active {
                try await continueInForeground(alwaysConfirm: false)
            }
        }
        return .result()
    }
}

@available(watchOS 26.0, *)
struct WatchRecordingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleWatchRecording(),
                    phrases: ["切换\(.applicationName)录音"],
                    shortTitle: "速记开关", systemImageName: "mic.fill")
    }
}

private struct TodayReview: View {
    @ObservedObject var recorder: WatchVoiceRecorder
    @Environment(\.scenePhase) private var phase
    @State private var page: WatchReviewPage?
    @State private var loaded = false
    @State private var refresh = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    let count = page?.count ?? recorder.currentCount
                    HStack(spacing: 6) {
                        WatchFaceGlyph(action: .review, size: 30, count: count)
                            .foregroundStyle(WatchPalette.glow)
                        Text(count.map { "已记 \($0) 条" } ?? "手表速记").font(.headline)
                    }
                    TimelineView(.periodic(from: .now, by: 10)) { context in
                        let seconds = recorder.todaySeconds(at: context.date)
                        if seconds > 0 || recorder.dayStartedAt != nil {
                            let clock = Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))
                            Label { Text("全天 \(clock)").monospacedDigit() } icon: {
                                WatchFaceGlyph(action: .day, size: 16, paused: recorder.dayPaused)
                            }.font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let page, Calendar.current.isDateInToday(page.date) {
                        if page.rows.isEmpty {
                            Text("今天还没有已保存的手表速记").font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text("最近记录").font(.caption).foregroundStyle(.secondary)
                            ForEach(page.rows) { row in
                                NavigationLink {
                                    ReviewText(recorder: recorder, row: row)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(row.date, format: .dateTime.hour().minute()).monospacedDigit()
                                            Text(row.task ? "任务" : "笔记")
                                        }.font(.caption2).foregroundStyle(WatchPalette.glow)
                                        Text(row.text).font(.footnote).lineLimit(2).privacySensitive()
                                    }
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            if page.count > page.rows.count {
                                Text("最近 12 条，更多请在 iPhone 查看").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    } else if loaded {
                        Text("连接 iPhone 后查看文字").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    if loaded {
                        Button("刷新") { refresh += 1 }.font(.footnote)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("今日回顾")
        }
        .task(id: refresh) {
            loaded = false
            let value = await recorder.loadReview(.init())
            guard !Task.isCancelled else { return }
            page = value
            loaded = true
        }
        .onChange(of: phase) { _, state in
            if state == .active { refresh += 1 }
            if state == .background { page = nil }
        }
        .onChange(of: recorder.todayCount) { _, _ in if loaded { refresh += 1 } }
    }
}

private struct ReviewText: View {
    @ObservedObject var recorder: WatchVoiceRecorder
    let row: WatchReviewPage.Row
    @State private var text = ""
    @State private var failed = false
    @State private var retry = 0
    @State private var removed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(row.date, format: .dateTime.hour().minute()).font(.footnote).foregroundStyle(WatchPalette.glow)
                if removed {
                    Text("这条记录已移除").foregroundStyle(.secondary)
                } else {
                    Text(text.isEmpty ? row.text : text).privacySensitive()
                    if failed { Button("重新获取全文") { retry += 1 } }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(row.task ? "任务" : "笔记")
        .task(id: retry) {
            failed = false
            var offset = 0
            var body = ""
            while !Task.isCancelled {
                guard let page = await recorder.loadReview(.init(id: row.id, offset: offset)) else {
                    failed = true
                    return
                }
                guard let part = page.rows.first, part.id == row.id else { removed = true; return }
                body += part.text
                text = body
                guard let next = page.next, next > offset else { return }
                offset = next
            }
        }
    }
}

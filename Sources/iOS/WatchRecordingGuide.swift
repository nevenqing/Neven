import ClockKit
import SwiftUI
import UIKit

struct WatchRecordingEntries: View {
    @ObservedObject var inbox: PhoneWatchVoiceInbox
    var body: some View {
        Section {
            ForEach(RecordingMethod.allCases, id: \.self) { method in
                NavigationLink {
                    WatchRecordingGuide(inbox: inbox, method: method)
                } label: {
                    HStack(spacing: 13) {
                        method.icon.glyph(22, selected: false).foregroundStyle(PhonePalette.accent)
                            .frame(width: 34, height: 34)
                            .background(PhonePalette.selection, in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(method.title).font(.body)
                            Text(method.summary).font(.footnote).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                }
                .accessibilityIdentifier("watchMethod-" + method.rawValue)
            }
        } header: {
            HStack {
                Text("快捷录入")
                Spacer()
                NevenActionIcon.watch.label(inbox.watchLink.rawValue, size: 16)
                    .foregroundStyle(inbox.watchLink.ready ? Color.green : .secondary)
            }
        } footer: {
            switch inbox.watchLink {
            case .missing: Text("在 iPhone 的 Watch App 中找到 括号清单，轻点「安装」。")
            case .unpaired: Text("先在 Watch App 中配对 Apple Watch。")
            case .paired: Text("手表打开 括号清单 后可实时查看进度，离线录音会在重连后传回。")
            default: EmptyView()
            }
        }
    }
}

private enum RecordingMethod: String, CaseIterable {
    case face, fingers, siri
    var title: String {
        switch self {
        case .face: "专属表盘"
        case .fingers: "双指互点录音"
        case .siri: "Siri 录音"
        }
    }
    var icon: SidebarIcon {
        switch self {
        case .face: .action(.watch)
        case .fingers: .action(.tap)
        case .siri: .action(.waveform)
        }
    }
    var summary: String {
        switch self {
        case .face: "全天记录 · 记一条 · 打开应用"
        case .fingers: "互点两下开始，再互点两下结束"
        case .siri: "在手表上说「切换 括号清单 录音」"
        }
    }
}

private struct WatchRecordingGuide: View {
    @ObservedObject var inbox: PhoneWatchVoiceInbox
    let method: RecordingMethod
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var testing = false
    #if BRACKET_PUBLIC_CN
    @State private var speechSetup: PublicSpeechSetup?
    @State private var downloading = false
    #endif

    var body: some View {
        List {
            #if BRACKET_PUBLIC_CN
            Section("iPhone 本机转写") {
                if let speechSetup, !downloading {
                    Text(speechSetup.explanation).font(.callout)
                    if speechSetup.canDownload {
                        Button("准备中文转写") { downloading = true }
                    }
                } else {
                    ProgressView(downloading ? "正在准备中文语音…" : "正在检查…")
                }
            }
            .task(id: downloading) {
                let result = await PublicSpeechSetup.check(download: downloading)
                guard !Task.isCancelled else { return }
                speechSetup = result
                if downloading && result == .ready { inbox.retryPending() }
                downloading = false
            }
            #endif
            if method == .face {
                BracketFaceGuide(connection: inbox.watchLink)
            } else {
                Section {
                    VStack(spacing: 8) {
                        if reduceMotion || phase != .active {
                            demo(1)
                        } else {
                            TimelineView(.animation(minimumInterval: 1 / 24)) { time in
                                demo(time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 5))
                            }
                        }
                        Text(method.summary).font(.headline).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(.init(top: 4, leading: 8, bottom: 4, trailing: 8))
                }
            }
            switch method {
            case .face:
                Section {
                    step(1, "选择表盘", "可用当前表盘，或在 Watch App 的表盘图库添加「模块」。长按手表表盘，点「编辑」，滑到「复杂功能」。")
                    step(2, "放入按钮", "依次点底部三个位置，在「括号清单」中选「全天记录」「记一条」「括号清单」，按下表冠保存。")
                    step(3, "试试记一条", "点麦克风，首次使用请允许录音。看到计时后说话，点红色停止键保存。")
                } header: {
                    Text("手动添加")
                } footer: {
                    Text("也可以只放常用的按钮。点括号图标打开应用，不会自动录音。")
                }
            case .fingers:
                Section {
                    #if BRACKET_PUBLIC_CN
                    step(1, "在手表上找录音动作", "在手表打开一次括号清单，再到手表「快捷指令」查找「速记开关」或「开始或结束录音」。")
                    step(2, "试一下开关", "如果能看到这项动作，轻点一次。允许麦克风，看到计时后点停止。")
                    #else
                    step(1, "添加双指录音", "在分享菜单中选「快捷指令」并确认添加。请使用「括号清单」开头的新指令。")
                    GestureShortcut.watch.addButton
                    step(2, "在手表上试一下", "等指令同步到手表，在「快捷指令」中点「括号清单 双指录音」。允许麦克风，看到计时后点停止。")
                    #endif
                } footer: {
                    #if BRACKET_PUBLIC_CN
                    Text("需要 watchOS 26 或更高版本。系统未列出录音动作时，请先用表盘的「记一条」或 Siri。")
                    #else
                    Text("需要 watchOS 26 或更高版本。手表上找不到时，在 iPhone 的指令详情中打开「在 Apple Watch 上显示」。")
                    #endif
                }
                Section {
                    #if BRACKET_PUBLIC_CN
                    step(3, "绑定互点两下", "手表「设置 → 辅助功能 → 辅助触控」，打开辅助触控和手势。在「互点两下 → 快捷指令」选择刚试过的录音动作。列表没有这项时请改用表盘录音。")
                    #else
                    step(3, "绑定互点两下", "手表「设置 → 无障碍（辅助功能）→ 辅助触控」，打开辅助触控和手势。在「互点两下 → 快捷指令」中选择刚添加的「括号清单 双指录音」。")
                    #endif
                    step(4, "检查启用手势", "在「手势」里找到「启用手势」。如有「无」可选，可选它直接使用。若保留默认设置，抬腕后先握拳两次激活。")
                } header: {
                    Text("在 Apple Watch 上设置")
                } footer: {
                    Text("辅助触控与系统通用互点手势不能同时使用。若出现「关闭无障碍功能」提示，点取消，保留辅助触控。")
                }
            case .siri:
                Section {
                    step(1, "对着手表说", "抬腕唤醒 Siri，或按住数码表冠，说「切换 括号清单 录音」。")
                    step(2, "看到计时后说话", "首次使用允许麦克风。说完点右下角红色停止键，或再次运行「速记开关」。")
                } footer: {
                    Text("需要 watchOS 26 或更高版本。若 Siri 没找到指令，先在手表打开一次 括号清单。")
                }
            }
            Section {
                DisclosureGroup("操作没反应？") {
                    Text(method == .fingers
                         ? "先在手表直接点录音指令。能录音就检查手势绑定和启用手势，再到手势的「进一步了解」练习。找不到指令时，先检查 iPhone「快捷指令」的 Apple Watch 分组，等待同步。"
                         : "确认手表戴紧并已解锁，抬腕亮屏后再试。检查麦克风权限。系统互点不可用时，检查低电量模式、睡眠专注模式和辅助触控，或点红色停止键。")
                        .font(.callout).foregroundStyle(.secondary)
                    #if !BRACKET_PUBLIC_CN
                    if method == .fingers { ShortcutHelp() }
                    #endif
                    Link("查看 Apple 手势说明", destination: URL(string: method == .fingers
                        ? "https://support.apple.com/zh-cn/111111" : "https://support.apple.com/zh-cn/108413")!)
                }
            }
        }
        .navigationTitle(method.title)
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.canvas)
        .safeAreaInset(edge: .bottom) {
            Button {
                testing = true
            } label: {
                Text("试录一次").frame(maxWidth: .infinity, minHeight: 34)
            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .font(.headline).tint(PhonePalette.action)
                .padding(.horizontal, 20).padding(.vertical, 10).background(.bar)
                .accessibilityIdentifier("watchTry")
                #if BRACKET_PUBLIC_CN
                .disabled(speechSetup != .ready || downloading)
                #endif
        }
        .navigationDestination(isPresented: $testing) {
            RecordingTrial(inbox: inbox, method: method)
        }
    }

    private func step(_ index: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(index)").font(.subheadline.weight(.semibold)).foregroundStyle(PhonePalette.accent)
                .frame(width: 24, height: 24).background(PhonePalette.selection, in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.body.weight(.medium))
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 5)
    }

    private func demo(_ t: Double) -> some View {
        let recording = t >= 1.13 && t < 3.85
        let first = method == .siri ? 0.87 : 0.55
        let last = method == .siri ? 3.85 : 3.50
        let pulses = [first, 0.87, last, 3.85]
        let pulse = reduceMotion ? 0 : max(0, 1 - (pulses.map { abs(t - $0) }.min() ?? 1) / 0.17)
        return HStack(spacing: 24) {
            method.icon
                .glyph(34, selected: false)
                .scaleEffect(1 - pulse * 0.19)
                .frame(width: 56, height: 56).background(PhonePalette.selection, in: Circle())
                .overlay(Circle().stroke(PhonePalette.accent.opacity(pulse), lineWidth: 2).scaleEffect(1 + pulse * 0.17))
                .foregroundStyle(PhonePalette.accent)
            NevenActionIcon.forward.image(16).foregroundStyle(.tertiary)
            ZStack {
                RoundedRectangle(cornerRadius: 21).fill(Color(white: 0.10))
                if recording {
                    HStack(spacing: 3) {
                        ForEach(0..<9, id: \.self) { n in
                            Capsule().fill(Color.white).frame(width: 3, height: 6 + abs(sin(t * 9 + Double(n))) * 17)
                        }
                    }
                    Circle().fill(.red).frame(width: 6).offset(y: 21)
                } else {
                    (t >= 3.85 ? NevenActionIcon.check : .microphone).image(25)
                        .foregroundStyle(.white)
                }
            }.frame(width: 64, height: 74)
        }.frame(height: 86).accessibilityHidden(true)
    }
}

private struct BracketFaceGuide: View {
    let connection: PhoneWatchVoiceInbox.Connection
    @State private var installing = false
    @State private var feedback: String?
    private let slots: [WatchFaceAction] = WatchFaceAction.allCases

    var body: some View {
        Section {
            VStack(spacing: 12) {
                facePreview
                Text("模块表盘 · 布局示例").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .listRowInsets(.init(top: 4, leading: 8, bottom: 6, trailing: 8))
            .listRowBackground(Color.clear)
        }
        #if BRACKET_PUBLIC_CN
        if !connection.ready {
            Section {
                Text(connection == .missing ? "先在 Watch App 里安装括号清单。" : "确认 Apple Watch 已配对并且在附近。")
                    .foregroundStyle(.secondary)
            }
        }
        #else
        Section {
            if connection.ready {
                Button {
                    addFace()
                } label: {
                    HStack {
                        if installing { ProgressView() }
                        Text(installing ? "正在打开…" : "添加专属表盘")
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 32)
                }
                .tint(PhonePalette.action)
                .disabled(installing)
                .accessibilityIdentifier("watchFaceAdd")
                if let feedback {
                    Text(feedback).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text(connection == .missing ? "请先在 Watch App 里安装括号清单。" :
                     connection == .checking ? "正在检查手表连接…" : "请先在 Watch App 里配对 Apple Watch。")
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("在系统页面确认添加。开发版可能无法导入或缺少按钮，可按下方说明编辑已有表盘。")
        }
        #endif
        Section {
            ForEach(slots) { action in
                HStack(spacing: 14) {
                    WatchFaceGlyph(action: action, size: 27)
                        .foregroundStyle(action == .quick ? PhonePalette.action : Color.primary)
                        .frame(width: 42, height: 42)
                        .background(action == .quick ? PhonePalette.selection : Color.secondary.opacity(0.09), in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(action.title).font(.body.weight(.medium))
                            Text(position(action)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(action.hint).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
            }
        } header: { Text("三个位置，随你选择") }
    }

    private func addFace() {
        guard !installing, connection.ready else { return }
        guard let url = Bundle.main.url(forResource: "BracketModular", withExtension: "watchface") else {
            feedback = "请在 Watch App 的表盘图库中选择「模块」。"
            return
        }
        installing = true
        feedback = nil
        CLKWatchFaceLibrary().addWatchFace(at: url) { error in
            installing = false
            if let error {
                feedback = "系统未能打开表盘。可在 Watch App 的表盘图库里选择「模块」。"
                if (error as NSError).code == NSUserCancelledError { feedback = nil }
            } else {
                feedback = "请在 Watch App 确认添加。若按钮不全，可按下方位置补齐。"
            }
        }
    }

    private func position(_ action: WatchFaceAction) -> String {
        switch action {
        case .day: "左下"
        case .quick: "底部居中"
        case .home: "右下"
        }
    }

    private var facePreview: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text("23 周五").font(.system(size: 14, weight: .medium)).foregroundStyle(.red)
                .padding(.trailing, 6)
            Text("10:09").font(.system(size: 40, weight: .medium, design: .rounded))
            Spacer(minLength: 10)
            HStack(spacing: 11) {
                ForEach(slots) { action in
                    WatchFaceGlyph(action: action, size: 31)
                        .foregroundStyle(action == .quick ? Color(red: 0.43, green: 0.67, blue: 1) : .white)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.13), in: Circle())
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .frame(width: 154, height: 156)
        .padding(.horizontal, 14).padding(.vertical, 25)
        .background(.black, in: RoundedRectangle(cornerRadius: 43, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 43, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 2))
        .padding(4)
        .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 47, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct RecordingTrial: View {
    @ObservedObject var inbox: PhoneWatchVoiceInbox
    let method: RecordingMethod
    @Environment(\.dismiss) private var dismiss
    @State private var expired = false
    @State private var showHint = false
    private typealias Stage = PhoneWatchVoiceInbox.RecordingTest.Stage
    private var stage: Stage { inbox.recordingTest?.stage ?? .waiting }
    private var saved: Bool { stage == .savedNote || stage == .savedTask }
    private var ended: Bool { saved || [.empty, .failed, .denied, .cancelled, .retry].contains(stage) }
    private var title: String {
        if !ended && expired { return "暂未收到结果" }
        switch stage {
        case .waiting: return "等待手表开始录音"
        case .recording: return "正在录音"
        case .transferring: return "等待接收录音"
        case .transcribing: return "正在转写"
        case .savedNote: return "已存入笔记"
        case .savedTask: return "已存入任务"
        case .empty: return "没听到人声"
        case .denied: return "请允许麦克风"
        case .cancelled: return "录音已取消"
        case .retry: return "录音已保留"
        case .failed: return "手表未能录音"
        }
    }
    private var help: String {
        if !ended && expired { return "离线录音会在重连后继续同步。返回「手表录音」查看进度。" }
        switch stage {
        case .waiting:
            if showHint { return "还没收到开始信号。若手表已在计时，请继续说话并结束录音。否则返回检查指令和手势。" }
            switch method {
            case .face: return "请轻点表盘上的「记一条」，或在手表的括号清单里点「记一条」。"
            case .fingers: return "请抬腕亮屏，拇指和食指快速互点两下。"
            case .siri: return "请对手表说「切换 括号清单 录音」。"
            }
        case .recording: return method != .fingers ? "说完后点手表的红色停止键。" : "说完后，保持手表亮屏，拇指和食指互点两下。"
        case .transferring, .transcribing: return "若暂时离线，手表会在重连后继续传送。"
        case .savedTask, .savedNote: return "待分类"
        case .empty: return "看到计时后再说一句试试。"
        case .denied: return "请在 Apple Watch 的隐私与安全性设置中允许 括号清单 使用麦克风。"
        case .failed: return "请检查手表的麦克风和可用空间，再试一次。"
        case .cancelled: return "这次没有创建记录。"
        case .retry: return "在「手表录音」查看详情或重试，无需重新录音。"
        }
    }
    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    (saved ? NevenActionIcon.checked : ended || expired ? .info : .waveform).image(44)
                        .foregroundStyle(saved ? Color.green : PhonePalette.accent)
                        .accessibilityHidden(true)
                    Text(title).font(.title3.bold()).accessibilityIdentifier("watchTestResult")
                    Text(help).foregroundStyle(.secondary).font(.callout)
                }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .listRowBackground(Color.clear)
            }
            if saved {
                Section("本次转写") {
                    if let transcript = inbox.trialTranscript {
                        Text(verbatim: transcript)
                            .lineSpacing(5)
                            .padding(.vertical, 6)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("watchTrialTranscript")
                    } else {
                        Text("这条记录已不在列表中").foregroundStyle(.secondary)
                    }
                }
            } else if !ended || stage == .retry {
                Section {
                    row("手表开始录音", 1)
                    row("结束录音", 2)
                    row("文字转写完成", 3)
                    row("保存到笔记或任务", 4)
                } footer: {
                    if !ended {
                        Text("试录会像平时一样保存。可以说「今天的天气很好」。离开此页只结束检测，不会停止手表录音。")
                    }
                }
            }
            if ended || expired {
                Button("再试一次") { restart() }
            }
            Button(saved ? "完成" : "返回设置") { dismiss() }.accessibilityIdentifier("watchTrialBack")
        }
        .navigationTitle("试录一次")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { restart() }
        .onDisappear { inbox.endRecordingTest() }
        .task(id: inbox.recordingTest?.start) {
            guard let test = inbox.recordingTest else { return }
            do {
                try await Task.sleep(for: .seconds(12))
                showHint = true
                try await Task.sleep(for: .seconds(max(0, test.until.timeIntervalSinceNow)))
                expired = true
            } catch {}
        }
    }

    private func restart() {
        expired = false
        showHint = false
        inbox.beginRecordingTest()
    }

    private func row(_ label: String, _ n: Int) -> some View {
        let count: Int = switch stage {
        case .waiting, .denied, .failed: 0
        case .recording, .cancelled: 1
        case .transferring, .transcribing, .retry, .empty: 2
        case .savedNote, .savedTask: 4
        }
        return (n <= count ? NevenActionIcon.checked : .empty).label(label, size: 22)
            .foregroundStyle(n <= count ? .primary : .secondary)
            .accessibilityValue(n <= count ? "已完成" : "未完成")
    }
}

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
                        Image(systemName: method.symbol).font(.title3).foregroundStyle(PhonePalette.accent)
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
                Label(inbox.watchLink.rawValue, systemImage: "applewatch")
                    .foregroundStyle(inbox.watchLink.ready ? Color.green : .secondary)
            }
        } footer: {
            switch inbox.watchLink {
            case .missing: Text("在 iPhone 的 Watch App 中找到 NowDot，轻点「安装」。")
            case .unpaired: Text("先在 Watch App 中配对 Apple Watch。")
            case .paired: Text("手表打开 NowDot 后可实时查看进度，离线录音会在重连后传回。")
            default: EmptyView()
            }
        }
    }
}

private enum RecordingMethod: String, CaseIterable {
    case face, fingers, siri
    var title: String {
        switch self {
        case .face: "表盘一键录音"
        case .fingers: "双指互点录音"
        case .siri: "Siri 录音"
        }
    }
    var symbol: String {
        switch self {
        case .face: "applewatch"
        case .fingers: "hand.tap.fill"
        case .siri: "waveform"
        }
    }
    var summary: String {
        switch self {
        case .face: "点表盘开始，互点两下结束"
        case .fingers: "互点两下开始，再互点两下结束"
        case .siri: "在手表上说「切换 NowDot 录音」"
        }
    }
}

private struct WatchRecordingGuide: View {
    @ObservedObject var inbox: PhoneWatchVoiceInbox
    let method: RecordingMethod
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var testing = false

    var body: some View {
        List {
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
            switch method {
            case .face:
                Section {
                    step(1, "把录音放到表盘", "长按表盘，点「编辑」，滑到「复杂功能」。选一个位置，添加「NowDot 录音」。")
                    step(2, "点一下开始", "轻点表盘上的录音图标。首次使用请允许麦克风，看到计时后再说话。")
                    step(3, "互点两下结束", "保持录音页亮屏，拇指和食指快速互点两次。也可以点右下角的红色停止键。")
                } footer: {
                    Text("互点结束需要支持此手势的手表，且已在手表「设置 → 手势」打开互点两下。使用辅助触控时，请改用「双指互点录音」方案。")
                }
            case .fingers:
                Section {
                    step(1, "准备「双指录音」", "已有指令可以直接检查。新用户打开下方模板，选择「快捷指令」并确认添加。若没有这个选项，存储到「文件」后点开模板。")
                    ShortcutTemplateButton()
                    Link("打开「快捷指令」", destination: URL(string: "shortcuts://")!)
                    step(2, "先在手表上点一次", "在 iPhone 编辑这条指令，打开「详细信息 → 在 Apple Watch 上显示」。等手表同步后，在手表的「快捷指令」里点它，确认能开始录音，再点停止。")
                } footer: {
                    Text("模板仅调用手表的「开始或结束录音」，需要 watchOS 26 或更高版本。首次运行请在手表允许麦克风。")
                }
                Section {
                    step(3, "绑定互点两下", "手表「设置 → 无障碍（辅助功能）→ 辅助触控」，打开辅助触控和手势。选择「互点两下 → 快捷指令 → 双指录音」。")
                    step(4, "检查启用手势", "在「手势」里找到「启用手势」。如有「无」可选，可选它直接使用。若保留默认设置，抬腕后先握拳两次激活。")
                } header: {
                    Text("在 Apple Watch 上设置")
                } footer: {
                    Text("辅助触控与系统通用互点手势不能同时使用。若出现「关闭无障碍功能」提示，点取消，保留辅助触控。")
                }
            case .siri:
                Section {
                    step(1, "对着手表说", "抬腕唤醒 Siri，或按住数码表冠，说「切换 NowDot 录音」。")
                    step(2, "看到计时后说话", "首次使用允许麦克风。说完点右下角红色停止键，或再次运行「速记开关」。")
                } footer: {
                    Text("需要 watchOS 26 或更高版本。若 Siri 没找到指令，先在手表打开一次 NowDot。")
                }
            }
            Section {
                DisclosureGroup("操作没反应？") {
                    Text(method == .fingers
                         ? "先在手表直接点「双指录音」。能录音就检查手势绑定和启用手势，再到手势的「进一步了解」练习。找不到指令时，先检查 iPhone「快捷指令」的 Apple Watch 分组，等待同步。"
                         : "确认手表戴紧并已解锁，抬腕亮屏后再试。检查麦克风权限。系统互点不可用时，检查低电量模式、睡眠专注模式和辅助触控，或点红色停止键。")
                        .font(.callout).foregroundStyle(.secondary)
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
        let first = method == .fingers ? 0.55 : 0.87
        let last = method == .siri ? 3.85 : 3.50
        let pulses = [first, 0.87, last, 3.85]
        let pulse = reduceMotion ? 0 : max(0, 1 - (pulses.map { abs(t - $0) }.min() ?? 1) / 0.17)
        return HStack(spacing: 24) {
            Image(systemName: t > 3.1 && method == .face ? "hand.tap.fill" : method.symbol)
                .font(.system(size: 30, weight: .medium))
                .scaleEffect(1 - pulse * 0.19)
                .frame(width: 56, height: 56).background(PhonePalette.selection, in: Circle())
                .overlay(Circle().stroke(PhonePalette.accent.opacity(pulse), lineWidth: 2).scaleEffect(1 + pulse * 0.17))
                .foregroundStyle(PhonePalette.accent)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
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
                    Image(systemName: t >= 3.85 ? "checkmark" : "mic.fill")
                        .foregroundStyle(.white).font(.title2)
                }
            }.frame(width: 64, height: 74)
        }.frame(height: 86).accessibilityHidden(true)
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
            case .face: return "请轻点表盘上的 NowDot 录音图标。"
            case .fingers: return "请抬腕亮屏，拇指和食指快速互点两下。"
            case .siri: return "请对手表说「切换 NowDot 录音」。"
            }
        case .recording: return method == .siri ? "说完后点手表的红色停止键。" : "说完后，保持手表亮屏，拇指和食指互点两下。"
        case .transferring, .transcribing: return "若暂时离线，手表会在重连后继续传送。"
        case .savedTask, .savedNote: return "待分类"
        case .empty: return "看到计时后再说一句试试。"
        case .denied: return "请在 Apple Watch 的隐私与安全性设置中允许 NowDot 使用麦克风。"
        case .failed: return "请检查手表的麦克风和可用空间，再试一次。"
        case .cancelled: return "这次没有创建记录。"
        case .retry: return "在「手表录音」查看详情或重试，无需重新录音。"
        }
    }
    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: saved ? "checkmark.circle.fill" : ended || expired ? "info.circle" : "waveform")
                        .font(.system(size: 38)).foregroundStyle(saved ? Color.green : PhonePalette.accent)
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
        return Label(label, systemImage: n <= count ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(n <= count ? .primary : .secondary)
            .accessibilityValue(n <= count ? "已完成" : "未完成")
    }
}

// The Apple-signed, shareable template contains only the one watch App Intent.
// The system owns import confirmation and the user’s existing shortcut.
private struct ShortcutTemplateButton: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIButton {
        var style = UIButton.Configuration.tinted()
        style.title = "添加双指录音"
        style.image = UIImage(systemName: "plus.circle")
        style.imagePadding = 7
        style.cornerStyle = .capsule
        let button = UIButton(configuration: style)
        button.accessibilityIdentifier = "watchInstallShortcut"
        button.addTarget(context.coordinator, action: #selector(Coordinator.show(_:)), for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {}

    @MainActor final class Coordinator: NSObject {
        private var preview: UIDocumentInteractionController?
        private struct Template: Decodable { let name: String; let signedShortcut: Data }
        @objc func show(_ sender: UIButton) {
            guard let path = Bundle.main.url(forResource: "WatchGesture", withExtension: "plist"),
                  let template = try? PropertyListDecoder().decode(Template.self, from: Data(contentsOf: path)),
                  template.name == "双指录音" else { return }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(template.name + ".shortcut")
            do {
                try template.signedShortcut.write(to: file, options: .atomic)
                let sheet = UIDocumentInteractionController(url: file)
                preview = sheet
                if !sheet.presentOpenInMenu(from: sender.bounds, in: sender, animated: true) {
                    sheet.presentOptionsMenu(from: sender.bounds, in: sender, animated: true)
                }
            } catch { return }
        }
    }
}

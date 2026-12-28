import SwiftUI
import UIKit

enum GestureShortcut: String {
    case watch, double, triple

    var name: String {
        switch self {
        case .watch: "NowDot 双指录音"
        case .double: "NowDot 轻点两下"
        case .triple: "NowDot 轻点三下"
        }
    }

    private var linkID: String {
        switch self {
        case .watch: "e4d2537ca58047e6ab1daa3e076a51c8"
        case .double: "c259a0ebe40045138662fb1e62259afe"
        case .triple: "473deff50d6747498526b5fee5117710"
        }
    }

    @MainActor var addButton: some View { addButton(title: name) }

    @MainActor func addButton(title: String) -> some View {
        Link(destination: URL(string: "https://www.icloud.com/shortcuts/" + linkID)!) {
            NevenActionIcon.add.label(title, size: 22).font(.body.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .accessibilityLabel("添加" + name)
        .accessibilityIdentifier(rawValue + "InstallShortcut")
    }

    func offlineURL() throws -> URL {
        struct Template: Decodable { let name: String; let signedShortcut: Data }
        guard let url = Bundle.main.url(forResource: "GestureShortcuts", withExtension: "plist"),
              let template = try PropertyListDecoder().decode([String: Template].self, from: Data(contentsOf: url))[rawValue],
              template.name == name, template.signedShortcut.starts(with: "AEA1".utf8)
        else { throw CocoaError(.fileReadCorruptFile) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".shortcut")
        try template.signedShortcut.write(to: file, options: .atomic)
        return file
    }
}

struct ShortcutHelp: View {
    let templates: [GestureShortcut]
    @State private var file: URL?
    @State private var failed = false
    var body: some View {
        Link("打开「快捷指令」", destination: URL(string: "shortcuts://")!)
        Link("重新下载「快捷指令」", destination: URL(string: "https://apps.apple.com/app/id915249334")!)
        Text("链接打不开？可用内置文件，在分享菜单选择「快捷指令」，或存到「文件」后点开。")
            .font(.footnote).foregroundStyle(.secondary)
        ForEach(templates, id: \.self) { template in
            Button("使用内置文件 · " + template.name) {
                do { file = try template.offlineURL() }
                catch { failed = true }
            }
        }
        .sheet(isPresented: Binding(get: { file != nil }, set: { if !$0 { file = nil } })) {
            if let file { ShortcutShare(file: file) }
        }
        .alert("暂时无法打开模板", isPresented: $failed) {
            Button("好", role: .cancel) {}
        } message: { Text("请检查可用存储空间，或使用上方的添加链接。") }
    }
}

private struct ShortcutShare: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct BackTapGuide: View {
    @AppStorage(BackTapGesture.swapKey) private var swapped = false
    @AppStorage(BackTapGesture.trialKey) private var tested = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var testing = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var adding = true
    @State private var binding = false
    @State private var playback = Playback(.double, autoAdvance: true)

    // The first visit demonstrates both gestures once. Replays and changes of
    // destination stay on the chosen gesture; the illustration never captures.
    private struct Playback: Identifiable {
        let id = UUID()
        let gesture: BackTapGesture
        let autoAdvance: Bool
        init(_ gesture: BackTapGesture, autoAdvance: Bool = false) {
            self.gesture = gesture
            self.autoAdvance = autoAdvance
        }
    }

    private func destinationBinding(_ gesture: BackTapGesture) -> Binding<Bool> {
        Binding(get: { swapped }, set: { value in
            swapped = value
            playback = Playback(gesture)
        })
    }

    private var demonstration: some View {
        let current = playback.gesture
        let next: BackTapGesture = current == .double ? .triple : .double
        return Button { playback = Playback(next) } label: {
            BackTapPreview(gesture: current, swapped: swapped, entering: playback.autoAdvance)
                .id(playback.id)
                .transition(reduceMotion ? .identity : .opacity)
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: playback.id)
        .accessibilityIdentifier("phoneBackTap")
        .accessibilityLabel("演示，" + current.title + "存入" + current.label(swapped: swapped))
        .accessibilityHint("轻点观看" + next.title + "的演示")
        .task(id: playback.id) {
            guard playback.autoAdvance, !reduceMotion else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard !Task.isCancelled, !testing, phase == .active else { return }
            playback = Playback(next)
        }
    }

    var body: some View {
        List {
            Section {
                demonstration
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section {
                ForEach(BackTapGesture.allCases, id: \.self) { tap in
                    let destination = tap.destination(swapped: swapped)
                    Picker(selection: destinationBinding(tap)) {
                        Text("收藏").tag(tap == .triple)
                        Text("任务").tag(tap == .double)
                    } label: {
                        (destination == .collection ? NevenModule.bookmark : .task).label(tap.title, size: 22)
                    }
                    .accessibilityIdentifier("backTap-" + tap.rawValue)
                }
            } header: {
                HStack {
                    Text("轻点背面")
                    Spacer()
                    if tested { Text("上次测试通过").foregroundStyle(.secondary) }
                }
            } footer: {
                Text("收集最近的截图或复制内容。更改一项，两项自动互换。")
            }.listRowBackground(PhonePalette.surface)

            Section {
                DisclosureGroup(isExpanded: $adding) {
                    VStack(alignment: .leading, spacing: 4) {
                        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 10))
                        layout {
                            GestureShortcut.double.addButton(title: BackTapGesture.double.title)
                            GestureShortcut.triple.addButton(title: BackTapGesture.triple.title)
                        }
                        .buttonStyle(.borderless)
                        Text("分别添加两条指令，已有同名指令可跳过。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } label: {
                    Text("1   添加快捷指令").fontWeight(.medium)
                }
                DisclosureGroup(isExpanded: $binding) {
                    Text("在 iPhone「设置 → 辅助功能 → 触控 → 轻点背面」中，分别选择同名指令。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    ForEach(BackTapGesture.allCases, id: \.self) { tap in
                        LabeledContent(tap.title, value: tap == .double ? GestureShortcut.double.name : GestureShortcut.triple.name)
                            .font(.subheadline)
                    }
                    Text("绑定一次即可。以后互换用途，无需重新绑定。")
                        .font(.footnote).foregroundStyle(.secondary)
                } label: {
                    Text("2   绑定轻点背面").fontWeight(.medium)
                }
                DisclosureGroup("添加遇到问题？") {
                    ShortcutHelp(templates: [.double, .triple])
                }.font(.subheadline).foregroundStyle(.secondary)
            }.listRowBackground(PhonePalette.surface)
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 12, for: .scrollContent)
        .listSectionSpacing(14)
        .navigationTitle("快速收集").navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(PhonePalette.canvas)
        .safeAreaInset(edge: .bottom) {
            Button { testing = true } label: {
                Text(tested ? "重新测试" : "试一试").frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .font(.headline).tint(PhonePalette.action)
            .padding(.horizontal, 20).padding(.vertical, 10).background(.bar)
            .accessibilityIdentifier("backTapTry")
        }
        .onAppear {
            if tested { adding = false; binding = false }
        }
        .navigationDestination(isPresented: $testing) { BackTapTest(swapped: swapped) }
    }
}

private struct BackTapTest: View {
    let swapped: Bool
    @AppStorage(BackTapGesture.trialKey) private var tested = false
    @ObservedObject private var trial = BackTapTrial.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    private var done: Bool { trial.received.count == BackTapGesture.allCases.count && !trial.legacy }

    private var instructions: String {
        if trial.legacy { return "这条指令用途固定，请返回查看绑定步骤。" }
        if let tap = trial.last {
            let result = tap.title + " → " + tap.label(swapped: swapped)
            if done { return "最后收到：" + result + "。请核对敲击次数是否一致。" }
            return result + "。再试试" + (tap == .double ? "轻点三下。" : "轻点两下。")
        }
        return "停留在这里，先轻点两下，再轻点三下。"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    SidebarIcon.action(done ? .checked : .tap).glyph(44, selected: false)
                        .foregroundStyle(done ? Color.green : PhonePalette.accent)
                    Text(done ? "两条指令都已收到" : trial.legacy ? "请改绑同名指令" :
                            trial.last.map { "已收到「" + $0.title + "」" } ?? "轻点 iPhone 背面")
                        .font(.title3.bold()).accessibilityIdentifier("backTapResult")
                    Text(instructions)
                        .font(.callout).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 14)
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(BackTapGesture.allCases, id: \.self) { tap in
                    let received = trial.received.contains(tap)
                    HStack {
                        (received ? NevenActionIcon.checked : .empty).image()
                            .foregroundStyle(received ? Color.green : .secondary)
                        Text(tap.title)
                        Spacer()
                        Text(tap.label(swapped: swapped)).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(received ? "已收到" : "等待中")
                }
            } footer: {
                Text("测试时不读取截图或剪贴板，也不保存记录。返回后恢复正常收集。")
            }
            if trial.last != nil || trial.legacy {
                Button("重新测试") { trial.begin() }
            }
            if !done {
                DisclosureGroup("没有反应？") {
                    Text("检查系统「轻点背面」中的两项是否都选了 NowDot 同名指令。如果只有一行亮起，请检查两个手势是否绑到了同一条。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Button(done ? "完成" : "返回设置") {
                if done { tested = true }
                dismiss()
            }.accessibilityIdentifier("backTapBack")
        }
        .navigationTitle("测试轻点背面").navigationBarTitleDisplayMode(.inline)
        .onAppear { trial.begin() }
        .onDisappear { trial.end() }
        .onChange(of: phase) { _, value in
            if value == .background { trial.end(); dismiss() }
        }
        .sensoryFeedback(.success, trigger: trial.received.count) { old, new in new > old }
    }
}

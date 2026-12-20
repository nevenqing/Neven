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

    @MainActor var addButton: some View {
        Link(destination: URL(string: "https://www.icloud.com/shortcuts/" + linkID)!) {
            Label(name, systemImage: "plus.circle.fill").font(.body.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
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
    @State private var testing = false

    var body: some View {
        List {
            Section {
                ForEach(BackTapGesture.allCases, id: \.self) { tap in
                    let collection = tap.destination(swapped: swapped) == .collection
                    Picker(selection: $swapped) {
                        Text("收藏").tag(tap == .triple)
                        Text("任务").tag(tap == .double)
                    } label: {
                        Label(tap.title, systemImage: collection ? "bookmark" : "checkmark.circle")
                    }
                    .accessibilityIdentifier("backTap-" + tap.rawValue)
                }
            } header: {
                Text("选择用途")
            } footer: {
                Text("更改一项，两项自动互换。绑定后会把最近的截图或复制内容存到对应位置。")
            }

            Section {
                GestureShortcut.double.addButton
                GestureShortcut.triple.addButton
            } header: {
                Text("1   添加快捷指令")
            } footer: {
                Text("分别点开，在系统页面确认添加。已有同名指令可以跳过。")
            }

            Section {
                Text("打开 iPhone「设置 → 辅助功能（无障碍）→ 触控 → 轻点背面」。")
                ForEach(BackTapGesture.allCases, id: \.self) { tap in
                    LabeledContent(tap.title, value: tap == .double ? GestureShortcut.double.name : GestureShortcut.triple.name)
                }
            } header: {
                Text("2   绑定同名手势")
            } footer: {
                Text("原来绑定了「快速收藏」或「快速添加任务」？换成上面的同名指令，之后只需在这里互换用途。")
            }

            Section {
                DisclosureGroup("添加遇到问题？") {
                    ShortcutHelp(templates: [.double, .triple])
                }
            }
        }
        .navigationTitle("轻点背面").navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(PhonePalette.canvas)
        .safeAreaInset(edge: .bottom) {
            Button { testing = true } label: {
                Text("试一试").frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .font(.headline).tint(PhonePalette.action)
            .padding(.horizontal, 20).padding(.vertical, 10).background(.bar)
            .accessibilityIdentifier("backTapTry")
        }
        .navigationDestination(isPresented: $testing) { BackTapTest(swapped: swapped) }
    }
}

private struct BackTapTest: View {
    let swapped: Bool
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
                    Image(systemName: done ? "checkmark.circle.fill" : "hand.tap")
                        .font(.system(size: 38)).foregroundStyle(done ? Color.green : PhonePalette.accent)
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
                        Image(systemName: received ? "checkmark.circle.fill" : "circle")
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
            Button(done ? "完成" : "返回设置") { dismiss() }.accessibilityIdentifier("backTapBack")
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

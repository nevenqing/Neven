import SwiftUI

@MainActor
struct WorkspaceSettings: View {
    @ObservedObject var sync: CaptureFolderSync
    @ObservedObject var feishu: FeishuInbox
    let quick: QuickCaptureController
    let clipboard: ClipboardShelfController
    let selection: SelectionCapture
    @Binding var followsSystemAppearance: Bool

    @AppStorage(WorkspaceSetup.selectionKey) private var page = WorkspaceSetup.Page.general
    @AppStorage(WorkspaceConfiguration.setupHintKey) private var showHint = false
    @State private var detected = AIInstallations()
    @State private var login = CodexCLI.Login.notInstalled

    var body: some View {
        HStack(spacing: 0) {
            WorkspaceSettingsSidebar(page: $page, clipboard: clipboard.clipboardStore, sync: sync,
                                     followsSystemAppearance: followsSystemAppearance, detected: detected)
            Divider()
            VStack(spacing: 0) {
                Text(page.title)
                    .font(.system(size: 19, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 21).padding(.top, 18)
                    .accessibilityAddTraits(.isHeader)
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 728, height: 528)
        .onAppear {
            if page != .general { showHint = false }
            detectApplications()
        }
        .onChange(of: page) { _, newPage in
            if newPage != .general { showHint = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            detectApplications()
        }
    }

    private func detectApplications() {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { return }
        let tools = AIInstallations.scan()
        if tools.codex != detected.codex || login == .notConfirmed {
            login = tools.codex == nil ? .notInstalled : .installed
        }
        detected = tools
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general:
            Form {
                if showHint {
                    Section {
                        HStack(spacing: 12) {
                            BrandMark().frame(width: 38, height: 38)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("已经可以开始记录了").font(.headline)
                                Text("笔记、任务和收藏默认保存在本机。无需登录，也不用先配置 AI。")
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }.padding(.vertical, 4)
                        HStack {
                            Text("想每天自动回顾？可以先看预览。")
                            Spacer()
                            Button("稍后") { showHint = false }
                            Button("设置自动日记") { page = .schedule }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("firstDiarySetup")
                        }
                    } footer: {
                        Text("想在手机上查看记录，可在「同步与设备」连接 iPhone。")
                    }
                }
                Section("外观") {
                    Toggle("跟随系统外观", isOn: $followsSystemAppearance)
                    if !followsSystemAppearance { Text("使用浅色外观").foregroundStyle(.secondary) }
                }
                Section("关于") {
                    LabeledContent("括号清单", value: "Mac 版")
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        LabeledContent("版本", value: version).textSelection(.enabled)
                    }
                }
            }.formStyle(.grouped)
        case .capture:
            CapturePreferences(quick: quick, clipboard: clipboard, selection: selection, feishu: feishu)
        case .sync:
            CaptureSyncSettings(sync: sync)
        case .ai:
            CaptureModelSettingsView()
        case .tasks:
            WorkspaceConnectionSettings(detected: $detected, login: $login)
        case .schedule:
            JournalAutomationSettings()
        }
    }
}

private struct CapturePreferences: View {
    @ObservedObject var quick: QuickCaptureController
    @ObservedObject var clipboard: ClipboardShelfController
    @ObservedObject var selection: SelectionCapture
    @ObservedObject var feishu: FeishuInbox
    private enum Panel: String, Identifiable {
        case shortcuts, feishu
        var id: Self { self }
    }
    @State private var panel: Panel?

    var body: some View {
        Form {
            Section {
                let shortcuts = [quick.shortcutAvailable, clipboard.shortcutAvailable, selection.shortcutAvailable]
                let active = shortcuts.filter { $0 }.count
                detail("全局快捷键", status: active == shortcuts.count ? "已启用 \(active) 项" : "\(shortcuts.count - active) 项未注册",
                       icon: .shortcuts, panel: .shortcuts)
            }
            ClipboardHistorySettings(store: clipboard.clipboardStore)
            if WorkspaceConfiguration.current.allowsPersonalConnections {
                Section {
                    detail("飞书收藏", status: feishu.configuration == nil ? "未连接" : "已指定会话",
                           icon: .messages, panel: .feishu)
                } footer: {
                    Text("将指定会话的文字、链接和附件存入收藏。")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $panel) { selected in
            VStack(spacing: 0) {
                Group {
                    switch selected {
                    case .shortcuts:
                        NativeShortcutSettingsView(quick: quick, clipboard: clipboard, selection: selection)
                    case .feishu:
                        FeishuSettingsView(inbox: feishu)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                HStack {
                    Spacer()
                    Button("完成") { panel = nil }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 18).padding(.vertical, 12)
            }.frame(width: 520, height: selected == .shortcuts ? 330 : 460)
        }
    }

    private func detail(_ name: String, status: String, icon: NevenActionIcon, panel selected: Panel) -> some View {
        Button { panel = selected } label: {
            HStack(spacing: 9) {
                icon.image(16)
                Text(name)
                Spacer()
                Text(status).foregroundStyle(.secondary)
                NevenActionIcon.forward.image(13).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 24).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

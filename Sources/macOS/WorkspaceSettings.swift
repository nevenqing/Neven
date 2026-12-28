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
    @State private var panel: CapturePreferences.Panel?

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
                            Button("稍后") { showHint = false }
                            Spacer()
                            Button(WorkspaceSetup.Page.explore.title) { page = .explore }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("firstExploreSetup")
                        }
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
        case .explore:
            WorkspaceExplore(page: $page, quick: quick, clipboard: clipboard, history: clipboard.clipboardStore,
                             sync: sync, detected: detected, shortcuts: { panel = .shortcuts })
        case .capture:
            CapturePreferences(quick: quick, clipboard: clipboard, selection: selection, feishu: feishu, panel: $panel)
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

private struct WorkspaceExplore: View {
    @Binding var page: WorkspaceSetup.Page
    @ObservedObject var quick: QuickCaptureController
    @ObservedObject var clipboard: ClipboardShelfController
    @ObservedObject var history: ClipboardStore
    @ObservedObject var sync: CaptureFolderSync
    let detected: AIInstallations
    let shortcuts: () -> Void
    private var status = WorkspaceSettingsStatus()

    private var clipboardStatus: String {
        guard history.isRecording else { return "已关闭" }
        return clipboard.shortcutAvailable ? "已开启 " + clipboard.shortcutLabel : "已开启"
    }

    var body: some View {
        Form {
            Section("快速收集") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("写下一条笔记，点「保存」").fontWeight(.medium)
                        Text("无需登录，笔记、任务和收藏默认保存在本机。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("试试快速记录") { quick.show() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("exploreQuickCapture")
                }.padding(.vertical, 3)
                row("全局快捷键", "在其他应用里也能快速记录、划词存笔记或截图。",
                    quick.shortcutAvailable ? "快速记录 " + quick.shortcutLabel : "快速记录未注册",
                    icon: NevenActionIcon.shortcuts.image(), action: shortcuts)
                row("剪贴板历史", "开启后，右键点历史中的内容，选「存入 括号清单」。", clipboardStatus,
                    icon: NevenActionIcon.clipboard.image()) { page = .capture }
            }
            Section {
                row("AI 服务", "本机智能无需密钥。启用外部模型后，问答和整理会按需发送相关内容。",
                    status.ai, icon: WorkspaceSettingIcon(page: .ai)) { page = .ai }
            } header: {
                Text("智能整理")
            } footer: {
                Text("打开「待分类」，点右下角 AI，选「智能分类」，确认后才会移动记录。也可以选好范围，向记录提问，比如「今天记了几条笔记？」")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("连接与复用") {
                row("自动日记", "先预览本机记录，再决定是否每天自动生成日记。",
                    status.diary, icon: WorkspaceSettingIcon(page: .schedule)) { page = .schedule }
                row("同步与设备", "两端选同一个私人 iCloud 云盘文件夹。在 iPhone 上轻点加号新建，按住录音。",
                    sync.connectionSummary, icon: WorkspaceSettingIcon(page: .sync)) { page = .sync }
                if WorkspaceConfiguration.current.allowsPersonalConnections {
                    row("桌面智能体", "连接后右键点记录，选「交给智能体」，确认后再发送。",
                        status.tasks(detected), icon: NevenActionIcon.terminal.image()) { page = .tasks }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ title: String, _ detail: String, _ state: String, icon: some View,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon.foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text(state).font(.callout).foregroundStyle(.secondary).fixedSize()
                NevenActionIcon.forward.image(13).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.vertical, 3).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct CapturePreferences: View {
    @ObservedObject var quick: QuickCaptureController
    @ObservedObject var clipboard: ClipboardShelfController
    @ObservedObject var selection: SelectionCapture
    @ObservedObject var feishu: FeishuInbox
    enum Panel: String, Identifiable {
        case shortcuts, feishu
        var id: Self { self }
    }
    @Binding var panel: Panel?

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

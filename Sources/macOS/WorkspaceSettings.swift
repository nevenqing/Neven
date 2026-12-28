import SwiftUI

@MainActor
struct WorkspaceSettings: View {
    @ObservedObject var sync: CaptureFolderSync
    @ObservedObject var feishu: FeishuInbox
    let quick: QuickCaptureController
    let clipboard: ClipboardShelfController
    let selection: SelectionCapture
    @Binding var followsSystemAppearance: Bool

    @AppStorage(WorkspaceSetup.selectionKey) private var selectedPage = WorkspaceSetup.Page.capture.rawValue
    private var page: WorkspaceSetup.Page { WorkspaceSetup.selection(selectedPage) }
    @AppStorage(WorkspaceConfiguration.setupHintKey) private var showHint = false
    @State private var detected = AIInstallations()
    @State private var login = CodexCLI.Login.notInstalled
    @State private var panel: CapturePreferences.Panel?

    var body: some View {
        HStack(spacing: 0) {
            WorkspaceSettingsSidebar(page: Binding(get: { page }, set: { selectedPage = $0.rawValue }),
                                     quick: quick, clipboard: clipboard, selection: selection, sync: sync,
                                     followsSystemAppearance: followsSystemAppearance, detected: detected)
            Divider()
            VStack(spacing: 0) {
                Text(page.title)
                    .font(.system(size: 19, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 21).padding(.top, 18)
                    .accessibilityAddTraits(.isHeader)
                if !page.purpose.isEmpty {
                    Text(page.purpose)
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 21).padding(.top, 5)
                }
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 762, height: 574)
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
            if showHint { showHint = false }
            detectApplications()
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
                Section {
                    Picker("外观", selection: $followsSystemAppearance) {
                        Text("跟随系统").tag(true)
                        Text("浅色").tag(false)
                    }.accessibilityIdentifier("settingsAppearance")
                }
                Section("关于") {
                    LabeledContent("括号清单", value: "Mac 版")
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        LabeledContent("版本", value: version).textSelection(.enabled)
                    }
                }
            }.formStyle(.grouped)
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
                HStack(spacing: 12) {
                    NevenActionIcon.compose.image(18).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("快速记录").fontWeight(.medium)
                        Text(quick.shortcutAvailable ? "按 " + quick.shortcutLabel + " 唤起输入框，选择要保存的类型。" : "选择笔记、任务或收藏，保存到本机。")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button("试一试") { quick.show() }
                        .accessibilityIdentifier("tryQuickCapture")
                }.padding(.vertical, 3)
                detail("全局快捷键", status: WorkspaceSettingsStatus.shortcuts(quick, clipboard, selection),
                       icon: .shortcuts, panel: .shortcuts)
            } footer: {
                Text("划词后可在快速记录里编辑，确认后才保存。截屏后也能选择保存位置。")
            }
            ClipboardHistorySettings(store: clipboard.clipboardStore)
            if WorkspaceConfiguration.current.allowsPersonalConnections {
                Section {
                    detail("飞书收藏", status: feishu.configuration == nil ? .init("未连接") : .init("已指定会话", tone: .choice),
                           icon: .messages, panel: .feishu)
                } footer: {
                    Text("把指定会话的文字、链接和附件存入收藏。用于生成日记的飞书来源在「自动日记」中设置。")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func detail(_ name: String, status: SettingStatus, icon: NevenActionIcon, panel selected: Panel) -> some View {
        Button { panel = selected } label: {
            HStack(spacing: 9) {
                icon.image(16)
                Text(name)
                Spacer()
                SettingStateLabel(status)
                NevenActionIcon.forward.image(13).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 24).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityIdentifier("settingsCapture-" + selected.rawValue)
    }
}

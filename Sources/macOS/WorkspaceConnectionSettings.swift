import SwiftUI

/// Only explicit task handoff is routed here. A detected application is not proof of login.
struct WorkspaceConnectionSettings: View {
    @AppStorage(WorkspaceConfiguration.taskConnectionKey) private var delivery = true
    @AppStorage(AITaskTarget.key) private var task = AITaskTarget.codex.rawValue
    @Binding var detected: AIInstallations
    @Binding var login: CodexCLI.Login
    @State private var checking = false
    @State private var showingBuddy = false
    @State private var verifiedTask: AIInstallations.Command?

    private var target: AITaskTarget? { delivery ? AITaskTarget(rawValue: task) : nil }

    private var buddyStatus: String {
        if target == .workBuddyApp { return detected.workBuddy == nil ? "未检测到" : "复制并打开" }
        if let verifiedTask, detected.buddyCommand == verifiedTask { return "附件验证通过" }
        if detected.buddyCommand != nil || detected.workBuddy != nil { return "已安装 · 待验证" }
        return "连接…"
    }

    private var codexStatus: String {
        guard detected.codex != nil else { return "未检测到" }
        if checking { return "正在检查登录…" }
        switch login {
        case .signedIn: return "已登录"
        case .notConfirmed: return "未确认登录"
        case .installed, .notInstalled: return "已安装 · 待验证"
        }
    }

    @State private var showMore = false

    private var showCodex: Bool { detected.codex != nil || target == .codex }
    private var showBuddy: Bool {
        detected.buddyCommand != nil || detected.workBuddy != nil || target == .workBuddy || target == .workBuddyApp
    }
    private var showDoubao: Bool { detected.doubao != nil || target == .doubaoWork }

    var body: some View {
        Form {
            if WorkspaceConfiguration.current.allowsPersonalConnections {
                Section {
                    option("仅手动处理", subtitle: "右键点记录，可复制纯文本。", selected: !delivery) {
                        select(nil)
                    }.accessibilityIdentifier("settingsManualDelivery")
                    if showCodex { codexRow }
                    if showBuddy { buddyRow }
                    if showDoubao { doubaoRow }
                    if !showCodex || !showBuddy || !showDoubao {
                        DisclosureGroup("更多应用", isExpanded: $showMore) {
                            if !showCodex { codexRow }
                            if !showBuddy { buddyRow }
                            if !showDoubao { doubaoRow }
                            Text("安装应用后点「重新检测」，再选择接收内容的工具。")
                                .font(.callout).foregroundStyle(.secondary)
                        }.accessibilityIdentifier("settingsMoreApps")
                    }
                } header: {
                    HStack {
                        Text("默认接收应用")
                        Spacer()
                        Button("重新检测") {
                            let tools = AIInstallations.scan()
                            if tools.buddyCommand != detected.buddyCommand { verifiedTask = nil }
                            if tools.codex != detected.codex || login != .signedIn {
                                login = tools.codex == nil ? .notInstalled : .installed
                            }
                            detected = tools
                        }.accessibilityIdentifier("scanDesktopAgents")
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 5) {
                        if let target, !detected.supportsTask(target) {
                            SettingStateLabel("找不到 \(target.name)，请重新检测或选择其他应用。", tone: .attention)
                        } else if login == .notConfirmed {
                            SettingStateLabel("请先在 Codex 登录，回来后再点一次 Codex。", tone: .attention)
                        } else if target == nil {
                            Text("无需连接外部应用，也能记录、整理和生成日记。")
                        } else if target?.opensDraft == true {
                            Text("打开应用时会将内容和附件路径复制到剪贴板。请手动粘贴，编辑后再发送。")
                        } else {
                            Text("拖到右下角 AI，再放到目标对话。正文和附件会放入草稿，由你决定何时发送。")
                        }
                        if (detected.codex == nil && (showMore || target == .codex)) || login == .notConfirmed {
                            Link("安装或登录 Codex ↗", destination: URL(string: "https://developers.openai.com/codex/cli/")!)
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                }
                .disabled(checking)
                .accessibilityIdentifier("aiTaskTarget")
                NowDotConnections(detected: detected)
            } else {
                Section {
                    NevenActionIcon.copy.label("右键点记录，选择「交给智能体」→「复制纯文本」")
                } footer: {
                    Text("可复制笔记、待办任务或收藏的文字，不附带文件，不自动发送或跟踪进度。")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingBuddy) {
            WorkBuddyConnectView { tools, choice in
                detected = tools
                verifiedTask = choice == .workBuddy ? tools.buddyCommand : nil
                select(choice)
            }
        }
        .task(id: checking) {
            guard checking else { return }
            let tool = detected.codex
            let status = await CodexCLI.checkLogin()
            guard !Task.isCancelled else { return }
            checking = false
            guard tool == detected.codex else { return }
            login = status
            if status == .signedIn { select(.codex) }
        }
    }

    private var codexRow: some View {
        option("Codex", subtitle: "选择时检查登录状态，成功后启用。", status: codexStatus,
               selected: target == .codex, enabled: detected.codex != nil) {
            checking = true
        }.accessibilityIdentifier("checkCodexLogin")
    }

    private var buddyRow: some View {
        option("WorkBuddy", subtitle: target == .workBuddyApp ? "复制内容并打开应用，手动粘贴。" : "检查登录与附件，或选择手动粘贴。",
               status: showBuddy ? buddyStatus : "未检测到", selected: target == .workBuddy || target == .workBuddyApp) {
            showingBuddy = true
        }.accessibilityIdentifier("connectWorkBuddy")
    }

    private var doubaoRow: some View {
        option("豆包工作", subtitle: "复制内容并打开应用，手动粘贴。",
               status: detected.doubao == nil ? "未检测到" : "已安装",
               selected: target == .doubaoWork, enabled: detected.doubao != nil) {
            select(.doubaoWork)
        }
    }

    private func select(_ choice: AITaskTarget?) {
        if let choice { task = choice.rawValue }
        delivery = choice != nil
    }

    private func option(_ title: String, subtitle: String, status: String = "", selected: Bool, enabled: Bool = true,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                (selected ? NevenActionIcon.checked : .empty).image(19)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if !status.isEmpty {
                    Text(status).font(.system(size: 12))
                        .foregroundStyle(enabled ? Color.secondary : .secondary.opacity(0.75))
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(subtitle)
        .accessibilityHint(subtitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!enabled)
    }
}

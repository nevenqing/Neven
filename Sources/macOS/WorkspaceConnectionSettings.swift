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

    var body: some View {
        Form {
            if WorkspaceConfiguration.current.allowsPersonalConnections {
                Section {
                    option("仅手动处理", subtitle: "仍可右键复制任务文字", selected: !delivery) {
                        select(nil)
                    }
                    option("Codex", subtitle: "拖到已有对话，发送任务和附件并跟踪进度", status: codexStatus,
                           selected: target == .codex, enabled: detected.codex != nil) {
                        checking = true
                    }.accessibilityIdentifier("checkCodexLogin")
                    option("WorkBuddy", subtitle: target == .workBuddyApp ? "打开应用后手动粘贴任务和附件路径" : "拖到最近对话或新建对话，在 WorkBuddy 中发送任务和附件路径",
                           status: buddyStatus, selected: target == .workBuddy || target == .workBuddyApp) {
                        showingBuddy = true
                    }.accessibilityIdentifier("connectWorkBuddy")
                    option("豆包工作", subtitle: "打开应用后手动粘贴任务和附件路径",
                           status: detected.doubao == nil ? "未检测到" : "复制并打开",
                           selected: target == .doubaoWork, enabled: detected.doubao != nil) {
                        select(.doubaoWork)
                    }
                } header: {
                    Text("默认任务执行方式")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if delivery, let target, !detected.supportsTask(target) {
                            Text("当前执行方式不可用。请连接所选工具或更改选择。").foregroundStyle(.orange)
                        }
                        if login == .notConfirmed {
                            Text("请先在 Codex 中登录 ChatGPT，返回后再选择 Codex。")
                        }
                        if detected.codex == nil || login == .notConfirmed {
                            Link("安装或登录 Codex ↗", destination: URL(string: "https://developers.openai.com/codex/cli/")!)
                        }
                        if target?.opensDraft == true {
                            Text("复制任务和附件路径后打开应用，手动粘贴发送。此操作会替换剪贴板。")
                        } else if target != nil {
                            Text("拖动任务到右下角的 AI 按钮，选择对话发送任务和附件。")
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                }
                .disabled(checking)
                .accessibilityIdentifier("aiTaskTarget")
                NowDotConnections(detected:detected)
            } else {
                Section {
                    NevenActionIcon.copy.label("右键点击待办任务，选择「复制给 AI」")
                } footer: {
                    Text("此版本仅复制任务文字，不附带文件，不自动发送或跟踪进度。")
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

    private func select(_ choice: AITaskTarget?) {
        if let choice { task = choice.rawValue }
        delivery = choice != nil
    }

    private func option(_ title: String, subtitle: String, status: String = "", selected: Bool, enabled: Bool = true,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17)).foregroundStyle(selected ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: .medium))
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

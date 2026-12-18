import SwiftUI

struct WorkspaceConnectionSettings: View {
    @AppStorage(WorkspaceConfiguration.analysisKey) private var analysis = true
    @AppStorage(WorkspaceConfiguration.taskConnectionKey) private var delivery = true
    @Binding var login: CodexCLI.Login
    @State private var checking = false

    private var loginLabel: String {
        switch login {
        case .notInstalled: "未检测到 Codex"
        case .installed: "已安装，登录待检查"
        case .signedIn: "已登录 ChatGPT"
        case .notConfirmed: "未确认 ChatGPT 登录"
        }
    }

    var body: some View {
        Form {
            Section {
                NevenActionIcon.copy.label("右键点击待办任务，选择「复制给 AI」")
            } header: {
                Text("通用方式 · 无需连接")
            } footer: {
                Text("粘贴到 Claude Code、WorkBuddy 或其他助手即可。只复制任务文字，不附带文件，不自动发送或跟踪进度。")
            }
            if WorkspaceConfiguration.current.allowsPersonalConnections {
                Section {
                    HStack {
                        Text(loginLabel)
                        Spacer()
                        if checking { ProgressView().controlSize(.small) }
                        Button("检查登录") { checking = true }
                            .disabled(checking)
                            .accessibilityIdentifier("checkCodexLogin")
                    }
                    Toggle("工作区 AI 对话与分类整理", isOn: $analysis)
                        .disabled(!analysis && login == .notInstalled)
                    Toggle("将任务交给 Codex", isOn: $delivery)
                        .disabled(!delivery && login == .notInstalled)
                } header: {
                    Text("Codex")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if login == .signedIn {
                            Text("已确认本机登录。未发送任务，未测试模型权限。")
                        } else {
                            Text("安装 Codex，使用 ChatGPT 账号登录后点「检查登录」。检查不会发送你的记录。")
                            Link(destination: URL(string: "https://developers.openai.com/codex/cli/")!) {
                                HStack(spacing: 3) {
                                    Text("查看 Codex 安装与登录说明")
                                    NevenActionIcon.external.image(13).accessibilityHidden(true)
                                }
                            }
                        }
                        Text("对话与整理会提交所选范围的匹配文本。拖到已有对话会发送任务及全部附件。关闭交接会停止查询进度，已发出的任务仍会继续。")
                        Text("微信和飞书日记也需要 Codex，授权随「自动日记」单独管理。")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: checking) {
            guard checking else { return }
            let result = await CodexCLI.checkLogin()
            if !Task.isCancelled {
                login = result
                checking = false
            }
        }
    }
}

import SwiftUI

/// No settings are written until this sheet returns a verified command.
struct WorkBuddyConnectView: View {
    enum Intent: String, Identifiable {
        case verify, content, task, journal
        var id: Self { self }
        var goal: String {
            switch self {
            case .verify: "验证后保留现有 AI 选择。"
            case .content: "验证成功后，仅将内容处理切换至 WorkBuddy。"
            case .task: "验证成功后，仅将任务执行切换至 WorkBuddy。"
            case .journal: "验证后还需单独确认日记授权。"
            }
        }
    }

    enum Step: Equatable {
        case intro, checking, checkingTask, installing, login, starting, waiting, failed(String)
        var busy: Bool { self == .checking || self == .checkingTask || self == .installing || self == .starting || self == .waiting }
    }

    let intent: Intent
    let finish: (AIInstallations) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.intro
    @State private var site = BuddyAuthorization.Site.china
    @State private var job: Task<Void, Never>?
    @State private var installed = AIInstallations.scan()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                if let url = installed.workBuddy {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 32, height: 32)
                }
                Text("连接 WorkBuddy").font(.title2.bold())
                Spacer()
                if step.busy { ProgressView().controlSize(.small) }
            }
            Group {
                switch step {
                case .intro:
                    Text(installed.buddyCommand == nil ? "此刻会为当前用户安装腾讯官方连接工具。" :
                         "先检查已有授权。如果能直接使用，就不需要重新登录。")
                    if installed.interactiveBuddy == nil {
                        Text("需要时下载约 100 MB 的腾讯 CodeBuddy 工具，校验签名后仅供此刻使用，无需手动配置。")
                            .foregroundStyle(.secondary)
                    }
                    Text("使用示例验证，可能消耗少量额度。不会读取你的记录或附件。\(intent.goal)")
                        .foregroundStyle(.secondary)
                    if intent == .task || intent == .verify {
                        Text("会让 WorkBuddy 读取一份临时测试附件，核对后自动清理。").foregroundStyle(.secondary)
                    }
                case .checkingTask:
                    Text("正在验证 WorkBuddy 能否读到测试附件…")
                case .checking:
                    Text("正在用固定示例验证 WorkBuddy…")
                case .installing:
                    Text("正在下载并验证腾讯签名…")
                    Text("首次连接需要一些时间。可随时取消，现有设置不变。").foregroundStyle(.secondary)
                case .login:
                    Text("腾讯需要单独授权。请使用与 WorkBuddy 相同的账号。")
                    Picker("登录站点", selection: $site) {
                        Text("中国站").tag(BuddyAuthorization.Site.china)
                        Text("国际站").tag(BuddyAuthorization.Site.international)
                    }.pickerStyle(.segmented)
                    Text("仅允许腾讯工具在临时空文件夹中启动登录。授权由腾讯保存，此刻不读取密码。")
                        .foregroundStyle(.secondary)
                case .starting:
                    Text("正在启动腾讯登录…")
                case .waiting:
                    Text("请在浏览器完成授权，回来后将自动验证。")
                    Text("浏览器没打开？腾讯工具会复制登录链接，可在浏览器粘贴。请勿分享链接。")
                        .foregroundStyle(.secondary)
                case .failed(let message):
                    Text(message)
                    Text("现有设置已保留。").foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("取消") { job?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                switch step {
                case .intro:
                    Button(installed.interactiveBuddy == nil ? "连接并按需下载" : "验证连接") { connect() }
                        .buttonStyle(.borderedProminent)
                case .login:
                    Button("在浏览器授权") { connect(login: true) }.buttonStyle(.borderedProminent)
                case .waiting:
                    Button("已完成，重新验证") { connect() }
                case .failed:
                    Button("重试") { connect() }.buttonStyle(.borderedProminent)
                default: EmptyView()
                }
            }
        }
        .padding(24).frame(width: 420)
        .onDisappear { job?.cancel() }
    }

    private func connect(login: Bool = false) {
        job?.cancel()
        job = Task {
            do {
                try Task.checkCancellation()
                installed = AIInstallations.scan()
                if login {
                    guard let command = installed.interactiveBuddy else { throw BuddyInstaller.Issue.unavailable }
                    step = .starting
                    try await BuddyAuthorization.start(command: command, site: site) { event in
                        try Task.checkCancellation()
                        if event == .browser { await MainActor.run { step = .waiting } }
                    }
                }
                if let candidate = installed.buddyCommand {
                    step = .checking
                    do {
                        try await verify(candidate)
                        return
                    } catch WorkBuddyClient.Failure.login where installed.interactiveBuddy != nil {
                        try Task.checkCancellation()
                        step = login ? .failed("腾讯尚未确认授权，请重新验证。") : .login
                        return
                    } catch {
                        try Task.checkCancellation()
                        // A desktop-only build cannot handle /login. Install the
                        // official full client only for a missing or incompatible runtime.
                        guard installed.interactiveBuddy == nil, let failure = error as? WorkBuddyClient.Failure,
                              [.missing, .incompatible, .login].contains(failure) else { throw error }
                    }
                }
                step = .installing
                let command = try await BuddyInstaller.install()
                try Task.checkCancellation()
                installed = AIInstallations.scan()
                step = .checking
                do { try await verify(command) }
                catch WorkBuddyClient.Failure.login {
                    try Task.checkCancellation()
                    step = .login
                }
            } catch {
                if !Task.isCancelled {
                    step = .failed((error as? LocalizedError)?.errorDescription ?? "未能完成连接，请检查网络与可用空间。")
                }
            }
        }
    }

    private func verify(_ command: AIInstallations.Command) async throws {
        let client = WorkBuddyClient(command: { command })
        if intent != .task { try await client.verifyConnection() }
        try Task.checkCancellation()
        if intent == .task || intent == .verify {
            step = .checkingTask
            try await client.verifyTask()
            try Task.checkCancellation()
        }
        let current = AIInstallations.scan()
        guard current.buddyCommand == command else { throw BuddyInstaller.Issue.unavailable }
        finish(current)
        dismiss()
    }
}

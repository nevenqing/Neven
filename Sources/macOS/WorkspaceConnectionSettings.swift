import SwiftUI

struct WorkspaceConnectionSettings: View {
    @AppStorage(CaptureModelPreferences.providerKey) private var model = ""
    @State private var showingModel = false
    @AppStorage(WorkspaceConfiguration.analysisKey) private var analysis = true
    @AppStorage(WorkspaceConfiguration.taskConnectionKey) private var delivery = true
    @AppStorage(AIContentService.key) private var content = AIContentService.codex.rawValue
    @AppStorage(AIContentService.journalKey) private var journal = AIContentService.codex.rawValue
    @AppStorage(AITaskTarget.key) private var task = AITaskTarget.codex.rawValue
    @Binding var detected: AIInstallations
    @Binding var login: CodexCLI.Login
    @State private var checking = false
    @State private var testing: AIContentService?
    @State private var report: String?
    @State private var buddyIntent: WorkBuddyConnectView.Intent?
    @State private var verifiedBuddy: AIInstallations.Command?
    @State private var verifiedTask: AIInstallations.Command?
    private var verified: Bool { verifiedBuddy != nil && detected.buddyCommand == verifiedBuddy }
    private var taskReady: Bool { verifiedTask != nil && detected.buddyCommand == verifiedTask }
    private var buddyState: String {
        if verified && taskReady { return "两项验证通过" }
        if verified { return "内容处理已验证" }
        if taskReady { return "任务执行已验证" }
        return detected.buddyCommand != nil ? "待验证" : detected.workBuddy != nil ? "仅桌面应用" : "未连接"
    }
    @State private var requestedJournal: AIContentService?

    private var contentChoice: Binding<String> {
        Binding(get: { analysis ? content : "" }, set: { value in
            if value == AIContentService.workBuddy.rawValue && !verified { buddyIntent = .content; return }
            if !value.isEmpty { content = value }
            analysis = !value.isEmpty
            testing = nil
            report = nil
        })
    }

    private var taskChoice: Binding<String> {
        Binding(get: { delivery ? task : "" }, set: { value in
            if value == AITaskTarget.workBuddy.rawValue && !taskReady { buddyIntent = .task; return }
            if !value.isEmpty { task = value }
            delivery = !value.isEmpty
        })
    }

    private var targetHint: String {
        guard delivery, let target = AITaskTarget(rawValue: task) else { return "右键「复制给 AI」始终可用，只复制文字。" }
        guard detected.supportsTask(target) else { return "未检测到已选的任务工具，已保留选择。不会转交其他服务。" }
        switch target {
        case .codex: return "拖到已有对话即可发送任务与全部附件，并跟踪进度。"
        case .workBuddy: return "拖入后确认工作目录与附件，再交给 WorkBuddy 执行。结果在此刻查看。"
        case .doubaoWork, .workBuddyApp: return "复制任务和附件路径，打开\(target.name)后按 ⌘V 确认发送。此刻不会自动发送或跟踪进度。"
        }
    }

    var body: some View {
        Form {
            Section {
                Button { showingModel = true } label: {
                    HStack {
                        Text("智能整理")
                        Spacer()
                        Text(CaptureModelSettingsView.serviceName(model)).foregroundStyle(.secondary)
                        NevenActionIcon.forward.image(13).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("captureModelSettings")
            } footer: {
                Text("连接 DeepSeek 或自定义模型，推荐分类、提取任务、生成标题和优化转写。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if WorkspaceConfiguration.current.allowsPersonalConnections {
                Section {
                    Picker("工作区对话", selection: contentChoice) {
                        Text("关闭").tag("")
                        ForEach(AIContentService.allCases) { item in
                            Text(item.rawValue).tag(item.rawValue).disabled(item != .workBuddy && !detected.supports(item))
                        }
                    }
                    .accessibilityIdentifier("aiContentService")
                    Picker("任务执行", selection: taskChoice) {
                        Text("关闭").tag("")
                        ForEach(AITaskTarget.allCases) { item in
                            Text(item.label).tag(item.rawValue).disabled(item != .workBuddy && !detected.supportsTask(item))
                        }
                    }
                    .accessibilityIdentifier("aiTaskTarget")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if analysis {
                            Text(AIContentService(rawValue: content).map(detected.supports) == true
                                 ? "工作区对话和分区清理使用 \(content)。"
                                 : "未找到已选内容服务，请检查安装或重新选择。")
                        }
                        Text(targetHint)
                    }.fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    HStack {
                        Text("日记整理")
                        Spacer()
                        Text(journal).foregroundStyle(.secondary)
                        if analysis, content != journal, let service = AIContentService(rawValue: content), detected.supports(service) {
                            Button("改用 \(content)…") {
                                if service == .workBuddy && !verified { buddyIntent = .journal }
                                else { requestedJournal = service }
                            }
                        }
                    }
                } footer: {
                    Text("自动日记单独授权。更换上方服务不影响原有定时计划和本机摘录。")
                }
                Section {
                    HStack {
                        Text("Codex")
                        Spacer()
                        Text(loginLabel).foregroundStyle(.secondary)
                        if detected.codex != nil {
                            Button("检查登录") { checking = true }
                                .disabled(checking).accessibilityIdentifier("checkCodexLogin")
                        }
                    }
                    HStack {
                        Text("WorkBuddy")
                        Spacer()
                        Text(buddyState)
                            .foregroundStyle(.secondary)
                        Button(verified || taskReady ? "重新验证" : "连接…") {
                            verifiedBuddy = nil
                            verifiedTask = nil
                            buddyIntent = .verify
                        }.accessibilityIdentifier("connectWorkBuddy")
                    }
                    LabeledContent("豆包工作", value: detected.doubao == nil ? "未检测到" : "桌面应用 · 复制并打开")
                } header: {
                    HStack {
                        Text("本机检测")
                        Spacer()
                        Button("重新检测") {
                            verifiedBuddy = nil
                            verifiedTask = nil
                            detected = AIInstallations.scan()
                            login = detected.codex == nil ? .notInstalled : .installed
                            report = nil
                        }.buttonStyle(.link)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("只检测安装位置。账号与模型权限以实际调用为准。")
                        if detected.codex == nil || login == .notConfirmed {
                            Link("安装或登录 Codex ↗", destination: URL(string: "https://developers.openai.com/codex/cli/")!)
                        }
                    }
                }
                if analysis, let service = AIContentService(rawValue: content), detected.supports(service) {
                    Section {
                        HStack {
                            Button("测试 \(content) 内容处理") { testing = service }
                                .disabled(testing != nil)
                            if testing != nil { ProgressView().controlSize(.small) }
                        }
                        if let report { Text(report).fixedSize(horizontal: false, vertical: true) }
                    } footer: {
                        Text("仅提交一条固定测试，不读取笔记或任务。可能消耗少量额度。")
                    }
                }
            } else {
                Section {
                    NevenActionIcon.copy.label("右键点击待办任务，选择「复制给 AI」")
                } footer: {
                    Text("只复制任务文字，不附带文件，不自动发送或跟踪进度。")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingModel) { CaptureModelSettingsView() }
        .sheet(item: $buddyIntent) { intent in
            WorkBuddyConnectView(intent: intent) { tools in
                detected = tools
                if intent != .task { verifiedBuddy = tools.buddyCommand }
                if intent == .task || intent == .verify { verifiedTask = tools.buddyCommand }
                switch intent {
                case .verify: break
                case .content:
                    content = AIContentService.workBuddy.rawValue
                    analysis = true
                    testing = nil
                    report = nil
                case .task:
                    task = AITaskTarget.workBuddy.rawValue
                    delivery = true
                case .journal: requestedJournal = .workBuddy
                }
            }
        }
        .confirmationDialog("更改日记整理服务？", isPresented: Binding(
            get: { requestedJournal != nil }, set: { if !$0 { requestedJournal = nil } }
        ), presenting: requestedJournal) { service in
            Button("改用 \(service.rawValue)") { journal = service.rawValue }
            Button("取消", role: .cancel) {}
        } message: { service in
            Text("此后自动生成和补跑日记时，已授权 AI 整理的消息、日程和文档片段会发给 \(service.rawValue)。仅本机摘录的内容保持不变。")
        }
        .task(id: checking) {
            guard checking else { return }
            let result = await CodexCLI.checkLogin()
            if !Task.isCancelled { login = result; checking = false }
        }
        .task(id: testing) {
            guard let service = testing else { return }
            defer { if testing == service { testing = nil } }
            do {
                let result = try await WorkspaceIntelligence.$pinned.withValue(service) {
                    try await WorkspaceIntelligence.run("只返回 JSON 对象，ok 字段为 true。",
                    schema: #"{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}"#,
                        as: [String: Bool].self, purpose: .workspaceAnswer)
                }
                guard result["ok"] == true else { throw WorkspaceIntelligenceError.invalidResponse }
                if service == .workBuddy { verifiedBuddy = detected.buddyCommand }
                if content == service.rawValue { report = "\(content) 已通过内容处理测试。" }
            } catch {
                if !Task.isCancelled && content == service.rawValue {
                    if service == .workBuddy { verifiedBuddy = nil }
                    report = error.localizedDescription
                }
            }
        }
    }

    private var loginLabel: String {
        switch login {
        case .notInstalled: "未检测到"
        case .installed: "已找到运行工具"
        case .signedIn: "已登录 ChatGPT"
        case .notConfirmed: "未确认 ChatGPT 登录"
        }
    }
}

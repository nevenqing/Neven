import SwiftUI

@MainActor
struct WorkspaceSettings: View {
    typealias Page = WorkspaceSetup.Page
    @ObservedObject var sync: CaptureFolderSync
    @ObservedObject var feishu: FeishuInbox
    let quick: QuickCaptureController
    let clipboard: ClipboardShelfController
    let selection: SelectionCapture
    @Binding var followsSystemAppearance: Bool

    @ObservedObject private var diaryAccount = FeishuConnection.shared
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @AppStorage(WorkspaceConfiguration.setupHintKey) private var showHint = false
    @State private var setup = WorkspaceSetup(personal: WorkspaceConfiguration.current.allowsPersonalConnections)
    @State private var login: CodexCLI.Login = .notInstalled
    @State private var wechatCheck: Bool?
    @State private var feishuCheck: Bool?
    @State private var scheduleOpen = false

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding<Page?>(get: { setup.page }, set: { if let target = $0 { setup.visit(target) } })) {
                item(.home)
                Section("设备") { item(.sync); item(.devices) }
                Section("服务") {
                    item(.ai)
                    if setup.personal { item(.sources) }
                    item(.schedule)
                    if setup.personal { item(.feishu) }
                }
                Section("本机") { item(.general); item(.shortcuts) }
            }
            .listStyle(.sidebar)
            .frame(width: 175)
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(setup.page == .home ? "连接与设置" : setup.page.rawValue)
                        .font(.system(size: 19, weight: .semibold))
                    Spacer()
                    if let step = setup.step {
                        Text("第 \(step) 步，共 \(setup.steps.count) 步").monospacedDigit()
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 21).padding(.top, 18).padding(.bottom, 4)
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if setup.guiding || setup.page == .home {
                    Divider()
                    guideActions.padding(.horizontal, 20).frame(height: 54)
                }
            }
        }
        .frame(width: 710, height: 512)
        .onAppear {
            showHint = false
            detectInstallation()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            wechatCheck = nil
            feishuCheck = nil
        }
        .onDisappear {
            setup.visit(.home)
            wechatCheck = nil
            feishuCheck = nil
            login = .notInstalled
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            detectInstallation()
        }
    }

    private func detectInstallation() {
        guard setup.personal else { return }
        if (try? CodexCLI.executable()) == nil { login = .notInstalled }
        else if login == .notInstalled { login = .installed }
    }

    private func item(_ page: Page) -> some View {
        Label { Text(page.rawValue) } icon: {
            if page == .ai { AIEyeGlyph(size: 17, reversed: setup.page == .ai) }
            else { Image(systemName: page.symbol) }
        }
            .padding(.vertical, 3)
            .tag(page)
            .accessibilityIdentifier("setup-\(page.symbol)")
    }

    @ViewBuilder private var content: some View {
        switch setup.page {
        case .home: home
        case .sync: CaptureSyncSettings(sync: sync)
        case .devices: devices
        case .ai: WorkspaceConnectionSettings(login: $login)
        case .sources:
            JournalConnectionSettings { source, result in
                if source.usesWeChat { wechatCheck = result }
                if source.usesFeishu { feishuCheck = result }
            }
        case .schedule: journal
        case .feishu: FeishuSettingsView(inbox: feishu)
        case .general:
            Form {
                Toggle("跟随系统外观", isOn: $followsSystemAppearance)
                ClipboardHistorySettings(store: clipboard.clipboardStore)
            }.formStyle(.grouped)
        case .shortcuts:
            NativeShortcutSettingsView(quick: quick, clipboard: clipboard, selection: selection)
        }
    }

    private var guideActions: some View {
        HStack(spacing: 10) {
            if setup.guiding {
                Button("退出引导") { setup.visit(.home) }.buttonStyle(.link)
                Spacer()
                Button("上一步") { setup.back() }
                Button(setup.step == setup.steps.count ? "完成" : "下一步") { setup.advance() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("setupContinue")
            } else {
                Text("沿用已有连接。设置会实际生效，可跳过任意一步。")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("从头体验设置") { setup.advance() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("startSetupGuide")
            }
        }
        .controlSize(.large)
    }

    private var home: some View {
        Form {
            Section {
                Label("笔记、任务、收藏和搜索可以直接使用。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.primary, .green)
            } header: {
                Text("本机记录")
            }
            Section {
                route(.sync, detail: syncDetail)
                route(.ai, detail: aiDetail)
                if setup.personal {
                    route(.sources, detail: sourcesDetail)
                }
                route(.schedule, detail: scheduleDetail)
                if setup.personal {
                    route(.feishu, detail: feishu.configuration == nil ? "未连接" : "已配置指定会话")
                }
            } header: {
                Text("按需连接")
            } footer: {
                Text("仅在本机使用时可以直接关闭此窗口。需要时从左上角头像返回。")
            }
        }
        .formStyle(.grouped)
    }

    private func route(_ page: Page, detail: String) -> some View {
        Button { setup.visit(page) } label: {
            HStack(spacing: 9) {
                if page == .ai { AIEyeGlyph(size: 18).frame(width: 20) }
                else { Image(systemName: page.symbol).foregroundStyle(.tint).frame(width: 20) }
                Text(page.rawValue).fixedSize()
                Spacer()
                Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("configure-\(page.symbol)")
    }

    private var syncDetail: String {
        switch sync.state {
        case .failed: return "需要处理"
        case .syncing: return "正在同步"
        default: return sync.folderName.map { "文件夹 · " + $0 } ?? "仅本机"
        }
    }

    private var aiDetail: String {
        guard setup.personal else { return "通用复制" }
        switch login {
        case .notInstalled: return "通用复制 · 未找到 Codex"
        case .installed: return "已检测到 Codex"
        case .signedIn: return "Codex 已登录"
        case .notConfirmed: return "请检查 Codex 登录"
        }
    }

    private var sourcesDetail: String {
        func result(_ value: Bool?) -> String {
            guard let value else { return "待检查" }
            return value ? "可读" : "需处理"
        }
        let state: String
        if diaryAccount.requiresLogin { state = "需授权" }
        else if feishuCheck != nil { state = result(feishuCheck) }
        else if diaryAccount.mode == .native { state = "已连接" }
        else if diaryAccount.mode == .disconnected { state = "未连接" }
        else { state = "待检查" }
        var wechat = result(wechatCheck)
        if wechatCheck == nil && WeChatSubscription.hasBinding(in: .standard) { wechat = "已连接" }
        if WeChatSubscription.disconnected(in: .standard) { wechat = "未连接" }
        return "微信\(wechat) · 飞书\(state)"
    }

    private var scheduleDetail: String {
        guard schedule.enabled else { return "未开启" }
        let channel: String
        switch schedule.sources {
        case .wechat: channel = "微信"
        case .feishu: channel = "飞书"
        case .both: channel = "微信与飞书"
        case .local: channel = "本机记录"
        }
        return String(format: "每天 %02d:%02d · ", schedule.minuteOfDay / 60, schedule.minuteOfDay % 60) + channel
    }

    private var journal: some View {
        Form {
            Section {
                HStack {
                    Text(scheduleDetail)
                    Spacer()
                    Button("设置…") { scheduleOpen = true }
                        .accessibilityLabel("设置自动日记")
                        .popover(isPresented: $scheduleOpen) {
                            JournalScheduleSettings(schedule: schedule)
                        }
                }
                if !schedule.wakeError.isEmpty {
                    Text(schedule.wakeError).foregroundStyle(.orange)
                } else if !schedule.supportsBackgroundLaunch {
                    Text("请保持此刻运行，错过时会在下次打开后补齐。").foregroundStyle(.secondary)
                }
            } header: {
                Text("生成昨天的日记")
            } footer: {
                if setup.personal {
                    Text(WeChatSubscription.usesLocalText
                         ? "按 Mac 时间运行。微信在本机摘录，已连接的飞书仍由 Codex 整理。"
                         : "按 Mac 时间运行。开启后，所选来源的相关内容会交给 Codex 整理。工作区 AI 开关不影响日记。")
                } else {
                    Text("在本机整理完成的任务、笔记和收藏，无需外部账号。")
                }
            }
            if setup.personal {
                Section {
                    route(.ai, detail: aiDetail)
                    route(.sources, detail: sourcesDetail)
                } header: {
                    Text("开启前检查")
                } footer: {
                    Text("微信可使用本机摘录，无需登录 Codex。检查昨天的资料只能确认当日可读，来源仍需每天更新。")
                }
            }
        }.formStyle(.grouped)
    }

    private var devices: some View {
        Form {
            Section {
                route(.sync, detail: syncDetail)
                Text("打开 iPhone 侧栏，轻点头像 → 同步。两端选好同一个文件夹后，在手机新建一条笔记，再到 Mac 确认。")
            } header: { Text("iPhone") }
            Section {
                Label("在配对的手表安装此刻，首次录音时允许麦克风访问。", systemImage: "mic")
                Label("在 iPhone 开启后台 App 刷新。转写需要 iOS 26 或更高版本和中文语音资源。", systemImage: "waveform")
                Label("可在表盘添加录音入口。打开应用会直接开始录音，点停止后交给手机。", systemImage: "applewatch")
            } header: {
                Text("Apple Watch 录音")
            } footer: {
                Text("离线录音先保留在手表上。重连后由 iPhone 转写并保存文字，再通过同步文件夹到 Mac。手机头像 → 手表录音，可查看待处理记录。")
            }
        }.formStyle(.grouped)
    }
}

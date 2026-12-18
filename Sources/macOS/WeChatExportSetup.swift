import SwiftUI

/// This sheet only checks published files. No collection, account setup,
/// model invocation or scheduling takes place during the preview.
@MainActor
struct WeChatExportSetup: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @State private var selected: URL?
    @State private var published: Bool
    @State private var localOnly: Bool
    @State private var ready: WeChatSubscription?
    @State private var failure: String?
    @State private var login: CodexCLI.Login?
    @State private var clock: Date
    @State private var attempt = UUID()
    @State private var picker = false
    @State private var checkedDay: Date?
    private let prior: WeChatSubscription?
    let connected: () -> Void

    init(proposedRoot: URL? = nil, connected: @escaping () -> Void) {
        self.connected = connected
        let prior = try? WeChatSubscription.load(from: .standard)
        self.prior = prior
        let root = proposedRoot ?? WeChatSubscription.initialRoot(in: .standard)
        _clock = State(initialValue: WeChatJournalSchedule.shared.suggestedWeChatTime)
        _selected = State(initialValue: root)
        _published = State(initialValue: prior?.published ?? (root.map(WeChatSubscription.hasPublication) == true))
        _localOnly = State(initialValue: prior?.localOnly ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            NevenActionIcon.messages.label("连接微信来源", size: 20)
                .font(.title2.bold())
            source
            if let failure {
                NevenActionIcon.warning.label(failure)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let ready {
                preferences(ready)
            } else if selected != nil {
                HStack { ProgressView().controlSize(.small); Text("正在本机核对昨天的聊天记录…") }
            } else {
                Text(hint).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                if failure != nil || selected == nil {
                    Button("重新检查") {
                        if selected == nil { select(WeChatSubscription.suggestedRoot()) }
                        else { retry() }
                    }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认并开启") { enable() }.buttonStyle(.borderedProminent)
                    .disabled(ready == nil || (!localOnly && !serviceAvailable) || failure != nil)
                    .accessibilityIdentifier("approveWeChatExport")
            }
        }
        .padding(24).frame(width: 432)
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder]) { result in
            do { select(try result.get()) }
            catch CocoaError.userCancelled { return }
            catch { ready = nil; failure = "无法打开所选文件夹，请重新选择。" }
        }
        .task(id: attempt) { await preview() }
        .task(id: localOnly) {
            guard !localOnly else { login = nil; return }
            let status = await checkService()
            if !Task.isCancelled { login = status }
        }
    }

    private var usesCodex: Bool { AIContentService.selected(journal: true) == .codex }
    private var serviceAvailable: Bool {
        usesCodex ? login == .signedIn : login == .installed
    }
    private func checkService() async -> CodexCLI.Login {
        if usesCodex { return await CodexCLI.checkLogin() }
        guard let service = AIContentService.selected(journal: true),
              AIInstallations.scan().supports(service) else { return .notInstalled }
        return .installed
    }

    private var source: some View {
        HStack(spacing: 10) {
            (published ? NevenActionIcon.messages : .folder).image(21)
                .font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(selected == nil ? "尚未连接" : published ? "vchat · 已发布的快照" : "按日导出")
                    .fontWeight(.medium)
                if let selected {
                    Text((selected.path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            Menu(selected == nil ? "选择来源" : "更换") {
                if let url = WeChatSubscription.publishedRoot() {
                    Button("vchat 快照") { select(url) }
                }
                if let url = WeChatSubscription.dailyRoot() {
                    Button("按日导出") { select(url) }
                }
                Button("选择其他文件夹…") { picker = true }
            }
            .fixedSize()
        }
        .padding(12).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func preferences(_ binding: WeChatSubscription) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label { Text("昨天可读 \(binding.count) 条文本") } icon: { NevenActionIcon.done.image().foregroundStyle(.green) }
            if let stamp = binding.publishedAt {
                Text("快照更新于 \(stamp.formatted(.dateTime.month().day().hour().minute())) · 来源 \(binding.fingerprint.prefix(8))")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("来源 \(binding.fingerprint.prefix(8))").font(.caption).foregroundStyle(.secondary)
            }
            if let prior, prior.fingerprint != binding.fingerprint {
                Text("与之前的来源不同。请确认这是你的账号，已有日记会保留。")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if binding.unresolvedGroups == true {
                Text("部分群聊无法确认本人发言，暂时跳过。其他记录仍可整理。")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        HStack {
            Text("每天生成昨天的日记")
            Spacer()
            if schedule.enabled {
                Text(String(format: "%02d:%02d", schedule.minuteOfDay / 60, schedule.minuteOfDay % 60))
                    .monospacedDigit()
            } else {
                DatePicker("生成时间", selection: $clock, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.stepperField).labelsHidden().environment(\.locale, Locale(identifier: "zh_CN"))
            }
        }
        HStack {
            Text("微信整理方式")
            Spacer()
            Picker("微信整理方式", selection: $localOnly) {
                Text("本机摘录").tag(true)
                Text("\(AIContentService.journalName) 整理").tag(false)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
        }
        if !localOnly && !serviceAvailable {
            HStack {
                Text(login == nil ? "正在检查整理服务…" : "请检查 \(AIContentService.journalName) 的安装与登录，或改用本机摘录。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if login != nil {
                    Button("重试") {
                        login = nil
                        Task { login = await checkService() }
                    }
                }
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            Text(localOnly ? "在本机摘录微信文字，不交给 AI。日记仍按原设置同步。" :
                    "生成日记时会将相关微信消息交给 \(AIContentService.journalName) 整理。")
            Text("只读取已发布的数据。来源未更新时会等待补读，不会把旧快照当成新的一天。")
            if schedule.enabled && schedule.sources.usesFeishu {
                Text("原有飞书来源和生成时间保持不变。")
            }
            if !schedule.supportsBackgroundLaunch || !schedule.wakeError.isEmpty {
                Text("请保持此刻运行，错过的日期会在下次启动时补跑。")
            }
        }
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var hint: String {
        if WeChatSubscription.hasBinding(in: .standard) { return "原来的文件夹已不可用，请重新选择。" }
        if WeChatSubscription.disconnected(in: .standard) { return "已断开。点「重新检查」查找本机来源。" }
        return WeChatSubscription.missingSourceHint()
    }

    private static var yesterday: Date? {
        let calendar = DiaryBrowser.calendar
        return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date()))
    }

    private func select(_ url: URL?) {
        selected = url
        published = url.map(WeChatSubscription.hasPublication) == true
        localOnly = true
        retry()
    }

    private func retry() {
        ready = nil
        failure = nil
        attempt = UUID()
    }

    private func preview() async {
        guard let root = selected, let day = Self.yesterday else { return }
        let snapshot = published
        let task = Task.detached(priority: .userInitiated) {
            try snapshot ? WeChatSubscription.inspectPublished(root: root, day: day, localOnly: true)
                         : WeChatSubscription.inspect(root: root, day: day)
        }
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            checkedDay = day
            ready = result
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func enable() {
        guard let ready, localOnly || serviceAvailable, checkedDay == Self.yesterday else { retry(); return }
        do {
            try schedule.connectWeChat(ready.processing(onDevice: localOnly), time: clock)
            connected()
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

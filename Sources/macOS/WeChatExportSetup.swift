import SwiftUI

/// Preview is read-only. A separate, explicit one-off refresh can bootstrap
/// yesterday for a new profile with an already configured local publisher.
@MainActor
struct WeChatExportSetup: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @State private var selected: URL?
    @State private var published: Bool
    @State private var ready: WeChatSubscription?
    @State private var failure: String?
    @State private var attempt = UUID()
    @State private var picker = false
    @State private var checkedDay: Date?
    @State private var candidate: JournalMaterialUpdater.Publisher?
    @State private var setupIssue: JournalMaterialUpdater.Publisher.SetupIssue?
    @State private var sameSource = false
    @State private var supportsUpdates = false
    @State private var confirming = false
    @State private var accessNeeded = false
    @State private var refreshing = false
    private let prior: WeChatSubscription?
    let connected: (WeChatSubscription, Bool) -> Void

    init(proposedRoot: URL? = nil, connected: @escaping (WeChatSubscription, Bool) -> Void) {
        self.connected = connected
        let prior = try? WeChatSubscription.load(from: .standard)
        self.prior = prior
        let root = proposedRoot ?? WeChatSubscription.initialRoot(in: .standard)
        _selected = State(initialValue: root)
        _published = State(initialValue: prior?.published ?? (root.map(WeChatSubscription.hasPublication) == true))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            NevenActionIcon.messages.label(prior == nil ? "连接微信来源" : "管理微信来源", size: 20)
                .font(.title2.bold())
            source.disabled(refreshing)
            if refreshing {
                HStack { ProgressView().controlSize(.small); Text("正在本机更新昨天的微信素材…") }
            } else if let failure {
                NevenActionIcon.warning.label(failure)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let ready {
                preferences(ready)
            } else if selected != nil {
                HStack { ProgressView().controlSize(.small); Text("正在本机核对昨天的聊天记录…") }
            } else {
                Text(hint).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !refreshing, ready == nil, failure != nil || selected == nil, prior == nil {
                if let setupIssue {
                    Text(setupIssue.hint)
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if candidate == nil {
                    Text("已有按日导出？请选择包含各日期的上级文件夹。暂时没有资料，可关闭此窗口，先用本机记录。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !refreshing, let candidate, selected == nil || failure != nil {
                if accessNeeded {
                    Button("允许读取微信文件夹…") {
                        do {
                            if try JournalMaterialUpdater.requestFolderAccess() { confirming = true }
                        } catch { failure = error.localizedDescription }
                    }
                }
                Button("在本机更新昨天的素材…") { confirming = true }
                    .disabled(schedule.preparing)
                    .confirmationDialog("运行本机的微信日记工具？", isPresented: $confirming) {
                        Button("仅更新昨天") {
                            refreshing = true
                            attempt = UUID()
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("将使用已配置的本机账号。只更新这一次，不发送给 AI，也不开启定时任务。\n" +
                             (candidate.script.path as NSString).abbreviatingWithTildeInPath)
                    }
            }
            Divider()
            HStack {
                if !refreshing && (failure != nil || selected == nil) {
                    Button("重新检查") {
                        if selected == nil { select(WeChatSubscription.suggestedRoot()) }
                        else { retry() }
                    }
                }
                Spacer()
                Button(ready == nil && !refreshing ? "关闭" : "取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认连接") { enable() }.buttonStyle(.borderedProminent)
                    .disabled(refreshing || ready == nil || failure != nil)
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
            if prior != nil && !sameSource {
                Text("即将更换来源。请核对账号。已有日记保留，本机更新和使用 AI 整理微信需重新授权。")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if binding.unresolvedGroups == true {
                Text("部分群聊无法确认本人发言，暂时跳过。其他记录仍可整理。")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        Text(sameSource ? "仍是原来的来源。确认后保留现有的更新和整理设置。"
             : "确认后先在本机摘录。使用 AI 整理需单独授权。")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !sameSource || !schedule.updatesWeChatLocally {
            Text(supportsUpdates ? "已匹配本机更新工具。确认后可开启「在本机自动更新微信素材」。"
                 : "仅能读取已发布的资料。请让外部工具每天更新，括号清单会等待新资料。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hint: String {
        if WeChatSubscription.hasBinding(in: .standard) { return "原来的文件夹已不可用，请重新选择。" }
        if WeChatSubscription.disconnected(in: .standard) { return "已断开。点「重新检查」查找本机来源。" }
        if candidate != nil { return "已找到微信日记更新工具。可先更新一次，在本机检查昨天的记录。" }
        if setupIssue == .missingAccount { return "尚未接入微信账号。" }
        return WeChatSubscription.missingSourceHint()
    }

    private static var yesterday: Date? {
        let calendar = DiaryBrowser.calendar
        return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date()))
    }

    private func select(_ url: URL?) {
        selected = url
        published = url.map(WeChatSubscription.hasPublication) == true
        retry()
    }

    private func retry() {
        ready = nil
        failure = nil
        candidate = nil
        setupIssue = nil
        accessNeeded = false
        attempt = UUID()
    }

    private func preview() async {
        guard let day = Self.yesterday else { return }
        if refreshing, let expected = candidate {
            defer { refreshing = false }
            do {
                let work = Task.detached(priority: .utility) {
                    let tool = try JournalMaterialUpdater.Publisher.discover()
                    guard tool.approval == expected.approval else { throw JournalMaterialUpdater.Failure.changed }
                    return try await tool.run(day)
                }
                let count = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                try Task.checkCancellation()
                guard Self.yesterday == day else { throw JournalMaterialUpdater.Failure.incomplete }
                selected = expected.output
                published = false
                failure = nil
                schedule.rememberInitialUpdate(day: day, pin: expected.approval, count: count)
            } catch {
                guard !Task.isCancelled else { return }
                let reason = error as? JournalMaterialUpdater.Failure
                accessNeeded = reason == .folder || reason == .failed
                failure = reason?.errorDescription ?? "未能更新，请检查来源工具的授权。"
                return
            }
        } else {
            if prior == nil && WorkspaceConfiguration.current.localJournalSourcesEnabled {
                // An existing Feishu or local schedule does not publish WeChat
                // material. A first, explicit one-off check is still useful.
                switch JournalMaterialUpdater.Publisher.inspectInstallation() {
                case .success(let tool):
                    if selected == nil || selected?.path == tool.output.path || selected?.path == tool.snapshots.path {
                        candidate = tool
                    }
                case .failure(let issue): setupIssue = issue
                }
            }
        }
        guard let root = selected else { return }
        let snapshot = published
        let task = Task.detached(priority: .userInitiated) {
            try snapshot ? WeChatSubscription.inspectPublished(root: root, day: day, localOnly: true)
                         : WeChatSubscription.inspect(root: root, day: day)
        }
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            checkedDay = day
            sameSource = prior?.refersToSameSource(as: result) == true
            if let tool = candidate ?? (try? JournalMaterialUpdater.Publisher.discover()) {
                supportsUpdates = result.matchesPublisher(account: tool.account, daily: tool.output, snapshots: tool.snapshots)
            } else {
                supportsUpdates = false
            }
            ready = result
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func enable() {
        guard let ready, checkedDay == Self.yesterday else { retry(); return }
        do {
            try schedule.connectWeChat(ready.processing(onDevice: true), time: schedule.runTime, startIfDisabled: false)
            connected(ready, sameSource)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

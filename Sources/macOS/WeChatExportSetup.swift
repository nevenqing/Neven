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
    @State private var confirming = false
    @State private var accessNeeded = false
    @State private var refreshing = false
    private let prior: WeChatSubscription?
    let connected: (WeChatSubscription) -> Void

    init(proposedRoot: URL? = nil, connected: @escaping (WeChatSubscription) -> Void) {
        self.connected = connected
        let prior = try? WeChatSubscription.load(from: .standard)
        self.prior = prior
        let root = proposedRoot ?? WeChatSubscription.initialRoot(in: .standard)
        _selected = State(initialValue: root)
        _published = State(initialValue: prior?.published ?? (root.map(WeChatSubscription.hasPublication) == true))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            NevenActionIcon.messages.label("连接微信来源", size: 20)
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
                Text("完成首次同步后点「重新检查」。AI 服务无法直接读取微信。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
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
            if let prior, prior.fingerprint != binding.fingerprint {
                Text("与之前的来源不同。请确认这是你的账号，已有日记会保留。")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if binding.unresolvedGroups == true {
                Text("部分群聊无法确认本人发言，暂时跳过。其他记录仍可整理。")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        Text("确认后默认在这台 Mac 摘录。要用 AI 整理，请再单独授权。能否自动更新，取决于本机来源工具。")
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
        retry()
    }

    private func retry() {
        ready = nil
        failure = nil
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
            candidate = nil
            if !schedule.enabled, prior == nil, WorkspaceConfiguration.current.localJournalSourcesEnabled,
               let tool = try? JournalMaterialUpdater.Publisher.discover(),
               selected == nil || selected?.path == tool.output.path || selected?.path == tool.snapshots.path {
                candidate = tool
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
            ready = result
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func enable() {
        guard let ready, checkedDay == Self.yesterday else { retry(); return }
        do {
            try schedule.connectWeChat(ready.processing(onDevice: true), time: schedule.runTime, startIfDisabled: false)
            connected(ready)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

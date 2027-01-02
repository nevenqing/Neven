import SwiftUI

/// Both connectors are visible before a daily plan is enabled. A successful
/// probe only verifies a source. The user still chooses what to include.
@MainActor
struct JournalConnectionSettings: View {
    let pending: WeChatJournalSchedule.Sources
    @Binding var wechat: JournalSourceProbe?
    @Binding var feishu: JournalSourceProbe?
    let changed: () -> Void
    @AppStorage(DiaryCalendarChoice.key) private var calendarChoice: Data?
    @State private var updateError: String?
    @State private var legacySource = false
    @State private var availableLocalUpdate = false
    @State private var needsPublisherConfirmation = false
    @State private var publisherHint: String?
    @State private var feishuRevision = 0
    @ObservedObject private var database = WeChatJournalDatabaseSettings.shared
    @AppStorage(WeChatJournalSchedule.documentKey) private var feishuDocument = ""
    @ObservedObject private var flight = FeishuConnection.shared
    @State private var showingExportSetup = false
    @State private var proposedRoot: URL?
    @State private var confirmingStop = false
    @State private var subscribed = false
    @State private var hasFolder = false
    @State private var sourceLabel = ""
    @State private var sourceRevision = 0
    @State private var showFeishu = false
    @State private var showWeChat = false
    @ObservedObject private var schedule = WeChatJournalSchedule.shared

    var body: some View {
        feishuSection
        wechatSection
    }

    private var feishuSummary: SettingStatus {
        if flight.mode == .disconnected { return SettingStatus("未连接") }
        if flight.requiresLogin || flight.health == .needsLogin { return SettingStatus("需要重新授权", tone: .attention) }
        if flight.mode == .native && !flight.documentAccess && !feishuDocument.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return SettingStatus("文档需授权", tone: .attention)
        }
        switch flight.health {
        case .missingTool: return SettingStatus("连接工具不可用", tone: .attention)
        case .unavailable: return SettingStatus("验证未完成", tone: .attention)
        case .differentAccount: return SettingStatus("请切回原账号", tone: .attention)
        default: break
        }
        if let feishu { return feishu.ready ? SettingStatus("已核对昨天", tone: .ok) : SettingStatus("待检查", tone: .attention) }
        return flight.health == .verified ? SettingStatus("已连接", tone: .ok) : SettingStatus("待验证")
    }

    private var wechatSummary: SettingStatus {
        if !hasConnection { return SettingStatus("未连接") }
        if needsPublisherConfirmation { return SettingStatus("更新待确认", tone: .attention) }
        if updateError != nil || schedule.localUpdateProblem != nil { return SettingStatus("更新异常", tone: .attention) }
        if let wechat { return wechat.ready ? SettingStatus("已核对昨天", tone: .ok) : SettingStatus("待检查", tone: .attention) }
        if schedule.preparing { return SettingStatus("正在更新…") }
        return SettingStatus(schedule.updatesWeChatLocally ? "已设自动更新" : "已选来源", tone: .choice)
    }

    private var feishuSection: some View {
        DisclosureGroup(isExpanded: $showFeishu) {
            feishuControls
            Text("读取我发送和提及我的消息。填写文档后优先使用文档，日程按所选日历另行核对。")
                .font(.caption).foregroundStyle(.secondary)
        } label: {
            HStack {
                ChatSourceBrand.feishu.label(size: 19)
                Spacer()
                SettingStateLabel(feishuSummary)
            }
        }
        .accessibilityIdentifier("journalFeishuDetails")
        .onAppear { showFeishu = pending.usesFeishu }
        .onChange(of: calendarChoice) { _, _ in invalidateFeishu() }
        .onChange(of: canCheckFeishu) { _, usable in
            if !usable { invalidateFeishu() }
        }
    }

    private var feishuControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            FeishuConnectRow(document: $feishuDocument) {
                if schedule.sources.usesFeishu { schedule.revokeJournalAccess() }
                invalidateFeishu()
            }
            if canCheckFeishu {
                YesterdayCheck(source: "飞书", result: $feishu, read: { date in
                    await flight.maintainJournalConnection()
                    try Task.checkCancellation()
                    guard canCheckFeishu else { throw FeishuOAuth.Failure.authorization }
                    return try await JournalSourceProbe.feishu(date, document: feishuDocument)
                })
                .id(feishuRevision)
                .disabled(flight.busy || flight.checking)
            }
        }
    }

    private var wechatSection: some View {
        DisclosureGroup(isExpanded: $showWeChat) {
            wechatControls
            Text(updateDetail)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            HStack {
                ChatSourceBrand.wechat.label(size: 19)
                Spacer()
                SettingStateLabel(wechatSummary)
            }
        }
        .accessibilityIdentifier("journalWeChatDetails")
        .onAppear {
            refresh()
            showWeChat = pending.usesWeChat
        }
        .onChange(of: schedule.sources) { _, _ in refresh() }
        .onChange(of: schedule.localUpdateProblem) { _, _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private var wechatControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(sourceLabel)
                    .lineLimit(2).truncationMode(.middle)
                    .accessibilityIdentifier("activeWeChatJournalSource")
                Spacer()
                Button(subscribed ? "管理连接…" : "连接微信…") {
                    proposedRoot = nil
                    showingExportSetup = true
                }
                .accessibilityIdentifier("connectDailyWeChatExport")
                if subscribed {
                    Button("断开…") { confirmingStop = true }
                }
            }
            .sheet(isPresented: $showingExportSetup) {
                WeChatExportSetup(proposedRoot: proposedRoot) { binding, sameSource in
                    // The schedule owns the identity comparison. Rechecking an
                    // unchanged binding must not disable the publisher or API.
                    updateError = nil
                    sourceRevision += 1
                    if !sameSource { changed() }
                    refresh()
                    wechat = .preview(count: binding.count, partial: binding.unresolvedGroups == true)
                }
            }
            .confirmationDialog("停止读取微信来源？", isPresented: $confirmingStop, titleVisibility: .visible) {
                Button("断开微信日记", role: .destructive) {
                    schedule.disconnectWeChat()
                    sourceChanged()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("停止自动读取微信，保留已生成的日记、原文件和飞书计划。")
            }
            if !subscribed {
                DisclosureGroup("其他来源") {
                    HStack {
                        Button(hasFolder ? "更换导出文件夹…" : "选择其他格式…") {
                            let changed = WeChatJournalSource.chooseFolder { root in
                                proposedRoot = root
                                showingExportSetup = true
                            }
                            if changed { folderChanged() }
                        }
                        .accessibilityIdentifier("chooseWeChatJournalExport")
                        if hasFolder {
                            Button("移除") {
                                WeChatJournalSource.clearFolder()
                                folderChanged()
                            }.help("仅取消使用此导出文件夹，保留原文件")
                        }
                    }
                    DisclosureGroup("其他数据库") {
                        if let name = database.sourceName {
                            Text(name).lineLimit(2).truncationMode(.middle)
                        }
                        HStack {
                            Button(database.sourceName == nil ? "选择数据库…" : "更换数据库…") {
                                if database.chooseSource() { sourceChanged() }
                            }
                            .accessibilityIdentifier("chooseWeChatJournalDatabase")
                            if database.sourceName != nil {
                                Button("移除数据库") {
                                    if database.forgetSource() { sourceChanged() }
                                }
                            }
                        }
                        if !database.status.isEmpty {
                            Text(database.status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if hasConnection {
                YesterdayCheck(source: "微信", result: $wechat, read: JournalSourceProbe.wechat)
                    .id(sourceRevision)
                updateControls
                if let updateError {
                    Text(updateError).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var canCheckFeishu: Bool {
        guard flight.mode != .disconnected, !flight.requiresLogin else { return false }
        if flight.mode == .native, !flight.documentAccess,
           !feishuDocument.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        switch flight.health {
        case .needsLogin, .differentAccount, .missingTool: return false
        default: return true
        }
    }

    private var hasConnection: Bool {
        subscribed || hasFolder || database.sourceName != nil || legacySource
    }

    private var updateDetail: String {
        guard hasConnection else {
            return "需要已授权的 vchat 快照或按日导出。暂时没有来源，可先用本机记录生成日记。"
        }
        if let publisherHint { return publisherHint }
        if needsPublisherConfirmation { return "来源或工具有变化。确认无误后，重新允许本机更新。" }
        if schedule.updatesWeChatLocally {
            return schedule.enabled && schedule.sources.usesWeChat
                ? "每天生成前更新。资料未到齐时会自动重试。"
                : "启用微信来源后，才会在每天生成前更新。"
        }
        return "目前只读取已有资料。打开后，这台 Mac 会在每天生成前调用已配置的微信日记工具。"
    }

    @ViewBuilder private var updateControls: some View {
        if availableLocalUpdate || schedule.updatesWeChatLocally {
            Toggle("在本机自动更新微信素材", isOn: Binding(
                get: { schedule.updatesWeChatLocally }, set: { configureLocalUpdate($0) }
            ))
            .toggleStyle(.switch)
            .disabled(schedule.preparing)
            .accessibilityIdentifier("updateWeChatMaterialsOnMac")
        }
        if needsPublisherConfirmation {
            HStack {
                NevenActionIcon.warning.label("本机更新待确认").foregroundStyle(.orange)
                Spacer()
                if availableLocalUpdate {
                    Button("重新允许更新") { configureLocalUpdate(true) }.disabled(schedule.preparing)
                } else {
                    Button("重新检查") { refresh() }
                }
            }
        } else if !schedule.updatesWeChatLocally && !availableLocalUpdate {
            LabeledContent("每日更新", value: "需外部工具提供新资料")
        } else if schedule.updatesWeChatLocally, schedule.enabled, schedule.sources.usesWeChat {
            if !schedule.materialStatus.isEmpty {
                Text(schedule.materialStatus)
                    .foregroundStyle(schedule.localUpdateProblem == nil ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = schedule.localUpdateProblem, !schedule.preparing {
                HStack {
                    if problem == .folder || problem == .failed {
                        Button("允许读取微信文件夹…") {
                            do {
                                guard try JournalMaterialUpdater.requestFolderAccess() else { return }
                                updateError = nil
                                Task { await schedule.retryLocalUpdate() }
                            } catch { updateError = error.localizedDescription }
                        }
                    }
                    Button("立即重试") { Task { await schedule.retryLocalUpdate() } }
                }
            }
        }
    }

    private func configureLocalUpdate(_ enabled: Bool) {
        do {
            try schedule.setLocalUpdate(enabled)
            updateError = nil
        } catch { updateError = error.localizedDescription }
        refresh()
    }

    private func invalidateFeishu() {
        feishu = nil
        feishuRevision += 1
        changed()
    }

    private func refresh() {
        subscribed = WeChatSubscription.hasBinding(in: .standard)
        hasFolder = WeChatJournalSource.hasExportFolder
        sourceLabel = WeChatJournalSource.currentSourceLabel
        legacySource = !UserDefaults.standard.bool(forKey: WorkspaceConfiguration.confirmJournalSourceKey)
            && !WeChatSubscription.disconnected(in: .standard)
            && WeChatSubscription.suggestedRoot() != nil
        // Keep disk checks off view redraws. setLocalUpdate revalidates before saving.
        availableLocalUpdate = hasConnection && schedule.canConfigureLocalUpdate
        needsPublisherConfirmation = schedule.needsPublisherConfirmation
        publisherHint = nil
        if hasConnection && !availableLocalUpdate {
            switch JournalMaterialUpdater.Publisher.inspectInstallation() {
            case .failure(let issue): publisherHint = issue.hint
            case .success: publisherHint = "更新工具与当前账号或文件夹不匹配。请核对来源，或继续由外部工具更新。"
            }
        }
    }

    private func sourceChanged() {
        updateError = nil
        if schedule.updatesWeChatLocally {
            do { try schedule.setLocalUpdate(false) }
            catch { updateError = error.localizedDescription }
        }
        if schedule.sources.usesWeChat { schedule.revokeJournalAccess() }
        wechat = nil
        sourceRevision += 1
        changed()
        refresh()
    }

    private func folderChanged() {
        schedule.exportFolderDidChange()
        sourceChanged()
    }
}

/// Read a single channel on demand, without running the scheduler, a writer
/// or a model. A changed source replaces this view and cancels the old check.
@MainActor
private struct YesterdayCheck: View {
    let source: String
    @Binding var result: JournalSourceProbe?
    let read: @MainActor (Date) async throws -> JournalSourceProbe
    @State private var checking = false

    var body: some View {
        HStack(spacing: 8) {
            if checking {
                ProgressView().controlSize(.small)
                Text("正在检查昨天的\(source)来源…").foregroundStyle(.secondary)
            } else if let result {
                (result.ready ? NevenActionIcon.done : .warning).label(result.detail)
                    .foregroundStyle(result.ready ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("仅检查昨天的资料，不会发送给 AI。").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("检查昨天") { result = nil; checking = true }
                .fixedSize()
                .disabled(checking)
                .accessibilityLabel("检查昨天的\(source)来源")
        }
        .task(id: checking) {
            guard checking, let date = DiaryBrowser.calendar.date(byAdding: .day, value: -1, to: .now) else { return }
            let outcome: JournalSourceProbe
            do {
                outcome = try await read(date)
            } catch {
                outcome = JournalSourceProbe(false, error.localizedDescription)
            }
            guard !Task.isCancelled else { return }
            checking = false
            result = DiaryBrowser.calendar.isDateInYesterday(date) ? outcome : nil
        }
        .onDisappear { checking = false }
    }
}

struct JournalSourceProbe {
    let ready: Bool
    let detail: String
    let usable: Bool
    let needsUpdate: Bool

    init(_ ready: Bool, _ detail: String, partial: Bool = false, needsUpdate: Bool = false) {
        self.ready = ready
        self.detail = detail
        self.usable = ready || partial
        self.needsUpdate = needsUpdate
    }

    static func wechat(_ date: Date) async throws -> Self {
        interpret(try await WeChatJournalSource.load(day: date))
    }

    static func preview(count: Int, partial: Bool) -> Self {
        let status = count == 0 ? "已覆盖昨天，无可读文本。" : "昨天可读 \(count) 条文本。"
        if partial { return Self(false, status + "部分群聊无法确认本人发言，已跳过。", partial: true) }
        return Self(true, status)
    }

    static func interpret(_ day: WeChatJournalSourceDay) -> Self {
        if day.needsSourceRefresh {
            let prefix = day.messages.isEmpty ? "" : "已读 \(day.messages.count) 条，"
            return Self(false, prefix + "昨天的资料尚未更新完整。", needsUpdate: true)
        }
        return preview(count: day.messages.count, partial: day.unresolvedGroups)
    }

    static func feishu(_ date: Date, document: String) async throws -> Self {
        let choice = DiaryCalendarChoice.saved(.standard)
        let chat = try await checkFeishuMessages(date, document: document, includesCalendar: choice == nil)
        guard chat.ready, let choice, choice.provider == .feishu else { return chat }
        do {
            let reader = try await FeishuCalendarReader(api: FeishuConnection.shared.authorizedAPI())
            let plans = try await reader.plans(date, choice: choice)
            return Self(true, chat.detail + "飞书日历可读 \(plans.count) 项日程。")
        } catch is CancellationError { throw CancellationError() }
        catch {
            return Self(false, chat.detail + "飞书日历待补读。" + error.localizedDescription, partial: true)
        }
    }

    private static func checkFeishuMessages(_ date: Date, document: String, includesCalendar: Bool) async throws -> Self {
        let day = await WeChatJournalStore.dayKey(for: date)
        let value = document.trimmingCharacters(in: .whitespacesAndNewlines)
        var fallback = ""
        if !value.isEmpty {
            guard let url = URL(string: value), JournalInput.validFeishuURL(url),
                  url.path.range(of: #"^/(docx|wiki)/[a-zA-Z0-9_-]+/?$"#, options: .regularExpression) != nil else {
                return Self(false, "请填写有效的飞书 docx 或 wiki 链接，或清空后检查消息和日程。")
            }
            do {
                let markdown = try await FeishuAccountChatClient.journalMarkdown(at: url)
                try Task.checkCancellation()
                let entries = try? JournalInput.feishu(markdown, day: day, document: url).items
                if let entries, !entries.isEmpty { return Self(true, "昨天的文档可读，共 \(entries.count) 条。") }
                fallback = "文档无昨日条目。"
            } catch {
                try Task.checkCancellation()
                fallback = "文档读取失败。"
            }
        }
        let source = try await FeishuDailySource.read(day: day)
        let schedules = source.rows.filter(\.isSchedule).count
        let suffix = includesCalendar ? "、\(schedules) 项日程。" : "。"
        return Self(true, fallback + "昨天可读 \(source.rows.count - schedules) 条消息" + suffix)
    }
}

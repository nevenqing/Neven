import SwiftUI

private extension WeChatJournalSchedule.Sources {
    var summary: String {
        switch self {
        case .local: "仅本机"
        case .wechat: "本机与微信"
        case .feishu: "本机与飞书"
        case .both: "本机、微信与飞书"
        }
    }
}

@MainActor
struct JournalAutomationSettings: View {
    let showSources: Bool
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @ObservedObject private var documents = JournalDocumentStore.shared
    @State private var wechat: JournalSourceProbe?
    @State private var feishu: JournalSourceProbe?
    @State private var draftGrant: JournalModelAccess.Grant?
    @State private var proposed: WeChatJournalSchedule.Sources?
    @State private var starting = false
    @State private var startIssue: String?
    @State private var firstDay: String?
    @State private var previewing = false
    @State private var previewDay: String?
    @State private var expanded = false
    @State private var details = false
    @AppStorage(DiarySettings.key(.note)) private var notes = true
    @AppStorage(DiarySettings.key(.task)) private var tasks = true
    @AppStorage(DiarySettings.key(.bookmark)) private var bookmarks = true
    @AppStorage(DiarySettings.key(.watch)) private var recordings = true

    private var localSummary: String {
        let labels = [notes ? "笔记" : nil, tasks ? "任务" : nil, bookmarks ? "收藏" : nil, recordings ? "手表录音" : nil]
            .compactMap { $0 }
        return labels.isEmpty ? "未选记录" : labels.joined(separator: "、")
    }

    private var choice: WeChatJournalSchedule.Sources { proposed ?? schedule.sources }
    private var revising: Bool { schedule.enabled && choice != schedule.sources }
    private var pending: WeChatJournalSchedule.Sources {
        let wechatReady = wechat?.usable == true ||
            (wechat?.needsUpdate == true && schedule.updatesWeChatLocally && !schedule.needsPublisherConfirmation)
        let checkWeChat = choice.usesWeChat && !wechatReady && !(schedule.enabled && schedule.sources.usesWeChat)
        let checkFeishu = choice.usesFeishu && feishu?.usable != true && !(schedule.enabled && schedule.sources.usesFeishu)
        if checkWeChat { return checkFeishu ? .both : .wechat }
        return checkFeishu ? .feishu : .local
    }
    private var checked: Bool { pending == .local }

    private var checkTitle: String {
        switch pending {
        case .wechat: "检查微信"
        case .feishu: "检查飞书"
        case .both: "检查微信和飞书"
        case .local: "管理连接器"
        }
    }

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                if showSources {
                    connectors
                    RemoteCollectionGuide.phoneSources
                } else {
                    currentSchedule.id("activeSchedule")
                    sources
                    if choice != .local && checked {
                        JournalProcessingSettings(selection: choice, draft: $draftGrant)
                    }
                    if revising {
                        commitSection
                    } else if schedule.enabled {
                        lastRun
                    }
                    runningDetails
                }
            }
            .formStyle(.grouped)
            .id(showSources)
            .disabled(starting)
            .onChange(of: schedule.enabled) { _, enabled in
                if !enabled { resetChecks() }
                else if !showSources { scroll.scrollTo("activeSchedule", anchor: .top) }
            }
            .onChange(of: schedule.sources) { _, _ in
                if !starting, proposed != nil { resetChecks() }
                if !showSources && schedule.enabled { scroll.scrollTo("activeSchedule", anchor: .top) }
            }
        }
        .sheet(isPresented: $previewing) { JournalFirstLook(savedDay: previewDay) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in resetChecks() }
    }

    private func choose(_ value: WeChatJournalSchedule.Sources) {
        guard value != choice else { return }
        // A source verified on the connectors page remains valid for this
        // settings session. Only the user's model consent is scope-specific.
        resetConsent()
        proposed = value == schedule.sources ? nil : value
    }

    private var connectors: some View {
        Section {
            if schedule.allowsChatSources {
                JournalConnectionSettings(pending: pending, wechat: $wechat, feishu: $feishu) {
                    resetConsent()
                }
            }
            JournalCalendarSettings()
            HStack {
                if !checked {
                    SettingStateLabel(checkTitle + "昨天的资料", tone: .attention)
                } else if proposed != nil {
                    SettingStateLabel("待确认日记来源", tone: .choice)
                } else {
                    Text("选择日记来源和生成时间").foregroundStyle(.secondary)
                }
                Spacer()
                Button("设置自动日记") { WorkspaceSetup.openJournal() }
                    .accessibilityIdentifier("openDailyPlan")
            }
        } header: {
            Text("这台 Mac")
        } footer: {
            if schedule.allowsChatSources {
                Text("日历显示日程安排。连接微信或飞书后，在「自动日记」中选择要加入的聊天来源。")
            } else {
                Text("只读取所选日历。日程代表计划。")
            }
        }
    }

    private var sources: some View {
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                if schedule.enabled {
                    DiaryActivitySettings()
                } else {
                    DiaryActivitySettings.captureSwitches.toggleStyle(.switch)
                }
            } label: {
                HStack {
                    Text("本机记录")
                    Spacer()
                    Text(localSummary).font(.callout).foregroundStyle(.secondary)
                }
            }
            if schedule.allowsChatSources {
                Picker("聊天来源", selection: Binding(get: { choice }, set: { choose($0) })) {
                    Text("不添加").tag(WeChatJournalSchedule.Sources.local)
                    ChatSourceBrand.wechat.label(size: 16).tag(WeChatJournalSchedule.Sources.wechat)
                    ChatSourceBrand.feishu.label(size: 16).tag(WeChatJournalSchedule.Sources.feishu)
                    Text("微信和飞书").tag(WeChatJournalSchedule.Sources.both)
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("journalDailySources")
            }
            HStack {
                Text(schedule.allowsChatSources ? "日历与聊天授权" : "日历")
                Spacer()
                Button(checkTitle) { WorkspaceSetup.open(.sources) }
                    .accessibilityIdentifier("openJournalConnectors")
            }
            if choice == .local {
                LabeledContent("整理方式", value: "本机摘录")
            }
        } header: {
            Text("写入日记的内容")
        } footer: {
            if revising {
                Text("确认更改前，仍按原计划使用\(schedule.sources.summary)。")
            } else if !checked {
                Text("先在「连接器」检查昨天的资料。检查不会发送给 AI。")
            } else if !schedule.enabled && choice == .local {
                Text("无需连接其他账号，按时间整理所选记录。")
            }
        }
    }

    private var currentSchedule: some View {
        Section {
            Toggle("每天自动生成", isOn: .init(
                get: { schedule.enabled }, set: { enabled in
                    if enabled { begin() }
                    else { schedule.setEnabled(false) }
                }
            ))
            .toggleStyle(.switch)
            .disabled(!schedule.enabled && !checked)
            .accessibilityIdentifier("enableAutomaticWeChatJournal")
            time
            if !schedule.enabled {
                LabeledContent("先看效果") { previewButton("预览本机记录", day: nil) }
                if let startIssue { Text(startIssue).foregroundStyle(.orange) }
            }
            if schedule.enabled && !schedule.wakeError.isEmpty {
                HStack {
                    SettingStateLabel("后台启动异常", tone: .failure)
                    Spacer()
                    Button("重试后台设置") { schedule.refreshBackgroundLaunch() }
                }
            }
        } footer: {
            if !schedule.enabled {
                Text(checked ? "开启时会立即生成昨天的日记。之后按设定时间运行。" : "检查所选来源后即可开启。")
            } else if !schedule.supportsBackgroundLaunch {
                Text("请保持应用运行，具体要求见「运行详情」。")
            }
        }
    }

    private var runningDetails: some View {
        Section {
            DisclosureGroup("运行详情", isExpanded: $details) {
                if schedule.enabled && schedule.supportsBackgroundLaunch {
                    if !schedule.wakeError.isEmpty {
                        Text(schedule.wakeError).foregroundStyle(.orange)
                    } else {
                        LabeledContent("后台启动") {
                            if schedule.backgroundRegistered {
                                SettingStateLabel("已启用", tone: .ok)
                            } else { Text("正在设置…").foregroundStyle(.secondary) }
                        }
                    }
                }
                backgroundHint
                if schedule.enabled && schedule.hasMorningReview && schedule.notificationsAllowed == false {
                    Text("未开启系统通知，缺失的资料仍会自动补跑。").foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("journalRunDetails")
        }
    }

    @ViewBuilder private var backgroundHint: some View {
        if schedule.supportsBackgroundLaunch {
            Text("按 Mac 本机时间运行。休眠可能延迟生成，唤醒后自动补跑。")
            if schedule.enabled && schedule.hasMorningReview {
                Text("北京时间 06:45、07:30 复核，跳过开始时间前的检查。08:00 仍未完成时尝试通知。")
            }
        } else if schedule.allowsChatSources {
            Text("当前无法在退出后自动启动。请保持应用运行，或移到「应用程序」文件夹后重新打开。").foregroundStyle(.orange)
        } else {
            Text("请保持括号清单运行，错过的日期会在下次打开时补齐。")
        }
    }

    private var time: some View {
        DatePicker("生成时间", selection: .init(
            get: { schedule.runTime }, set: { schedule.setRunTime($0) }
        ), displayedComponents: .hourAndMinute)
        .datePickerStyle(.stepperField)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .accessibilityIdentifier("journalDailyStartTime")
    }

    private var commitSection: some View {
        Section {
            if let startIssue { Text(startIssue).foregroundStyle(.orange) }
            HStack {
                Button("保持原计划") { choose(schedule.sources) }
                Spacer()
                Button("确认更改来源") { begin() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!checked)
                    .accessibilityIdentifier("applyDiarySources")
            }
        } footer: {
            if !checked { Text("连接并检查新增的来源后，即可确认更改。") }
            if schedule.sources.usesWeChat && !choice.usesWeChat && schedule.updatesWeChatLocally {
                Text("微信自动更新将暂停，重新选用微信时会沿用原开关。")
            }
            Text(draftGrant == nil ? "确认后在本机整理，保留原日记。使用云端模型需重新授权。" :
                 "确认后按新授权整理，保留原日记。")
        }
    }

    private func previewButton(_ title: String, day: String?) -> some View {
        Button(title) {
            previewDay = day
            previewing = true
        }
        .fixedSize().accessibilityIdentifier(day == nil ? "previewDiary" : "readFirstDiary")
    }

    @ViewBuilder private var lastRun: some View {
        if starting {
            Section {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在生成昨天的日记…").foregroundStyle(.secondary)
                }
            }
        } else if let startIssue, !revising {
            Section { NevenActionIcon.warning.label(startIssue).foregroundStyle(.orange) }
        } else if let day = firstDay ?? documents.days.lazy.compactMap({ $0.value.generation == nil ? nil : $0.key }).max(),
                  let page = documents.days[day], let status = page.generation {
            Section {
                HStack {
                    Text(day).monospacedDigit()
                    Spacer()
                    if documents.unsavedDays.contains(day) {
                        SettingStateLabel("尚未保存", tone: .attention)
                    } else {
                        if status.incomplete || status.requiresFeishuLogin == true {
                            SettingStateLabel("待补全", tone: .attention)
                        } else if !page.items.isEmpty {
                            SettingStateLabel("已生成 \(page.timelineItems.count) 条", tone: .ok)
                        } else {
                            SettingStateLabel("已核对，暂无正文", tone: .quiet)
                        }
                        if !page.items.isEmpty { previewButton("查看日记", day: day) }
                    }
                }
                if documents.unsavedDays.contains(day) {
                    NevenActionIcon.warning.label("日记尚未保存，请到日记页重试。").foregroundStyle(.orange)
                } else if status.incomplete || status.requiresFeishuLogin == true {
                    NevenActionIcon.clock.label(status.detail).foregroundStyle(.secondary)
                    if status.requiresFeishuLogin == true, schedule.sources.usesFeishu {
                        Button("在连接器中重新授权飞书") { WorkspaceSetup.open(.sources) }.buttonStyle(.link)
                    }
                    if let retry = schedule.retryDate(for: day) {
                        Text(retry > .now ? "预计重试时间 " + retry.formatted(.dateTime.month().day().hour().minute()) : "等待自动重试")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if !page.pending.isEmpty || !(page.otherRecords ?? []).isEmpty {
                    Text("其他记录 \(page.otherRecords?.count ?? 0) 条 · 待确认 \(page.pending.count) 条")
                        .foregroundStyle(.secondary)
                } else if page.items.isEmpty {
                    Text("今天新记下的内容会出现在下一篇日记里。").foregroundStyle(.secondary)
                }
            } header: { Text("最近生成的日记") }
        } else {
            Section { SettingStateLabel("暂无生成记录", tone: .quiet) }
        }
    }

    private func resetConsent() {
        draftGrant = nil
        startIssue = nil
        firstDay = nil
    }

    private func resetChecks() {
        proposed = nil
        wechat = nil
        feishu = nil
        resetConsent()
    }

    private func begin() {
        guard !starting, checked, !schedule.enabled || revising else { return }
        let selection = choice
        let available = DiarySettings.enabled(.standard)
        if selection == .local, available.intersection(DiarySettings.captures).isEmpty,
           !(available.contains(.calendar) && DiaryCalendarChoice.saved(.standard)?.provider != .feishu) {
            startIssue = revising ? "所有本机记录已关闭。请点「保持原计划」，在「本机记录」中开启至少一项后再切换。" :
                "请选择一种本机记录，或在「连接器」开启日历。"
            expanded = !revising
            return
        }
        let grant = draftGrant
        if let grant, !grant.matches(CaptureModelPreferences.workspaceConfig, selection: selection.rawValue) {
            draftGrant = nil
            startIssue = "智能服务已变更，请重新选择整理方式。"
            return
        }
        startIssue = nil
        if revising {
            schedule.setSources(selection)
            resetChecks()
            if let grant {
                do { try schedule.authorizeJournal(grant) }
                catch { startIssue = "来源已更新，AI 授权未生效。\(error.localizedDescription)" }
            }
            return
        }
        starting = true
        schedule.setSources(selection)
        proposed = nil
        firstDay = DiaryBrowser.calendar.date(byAdding: .day, value: -1, to: .now).map(DiaryBrowser.key)
        Task {
            defer { starting = false; draftGrant = nil }
            do {
                let done = try await schedule.enableAndRunYesterday(grant: grant)
                if !done, let firstDay, documents.days[firstDay]?.generation == nil {
                    startIssue = "昨天的日记尚未生成，请查看来源和后台设置。"
                }
            } catch {
                startIssue = error.localizedDescription
                firstDay = nil
            }
        }
    }
}


/// A schedule controls whether to read data. The following switch separately
/// determines if new journal text may leave this Mac for language processing.
@MainActor
private struct JournalProcessingSettings: View {
    let selection: WeChatJournalSchedule.Sources
    @Binding var draft: JournalModelAccess.Grant?
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @AppStorage(CaptureModelPreferences.providerKey) private var provider = ""
    @AppStorage(CaptureModelPreferences.approvalIDKey) private var approvalID = ""
    @AppStorage(JournalModelAccess.key) private var grantData: Data?
    @State private var requested: JournalModelAccess.Grant?
    @State private var issue = ""

    private var service: CaptureModelConfig? {
        guard !approvalID.isEmpty else { return nil }
        return CaptureModelPreferences.workspaceConfig
    }
    private var live: Bool { schedule.enabled && schedule.sources == selection }
    private var authorized: Bool {
        if !live {
            return draft?.matches(service, selection: selection.rawValue) == true
        }
        return grantData != nil && JournalModelAccess.active() != nil
    }
    private var scope: String {
        switch selection {
        case .wechat: "微信消息"
        case .feishu: "飞书消息和日程"
        case .both: "微信消息、飞书消息和日程"
        case .local: "本机记录"
        }
    }

    var body: some View {
        Section {
            if let service {
                Toggle(isOn: Binding(get: { authorized }, set: { value in
                    issue = ""
                    if value {
                        let request = schedule.journalRequest(for: service)
                        requested = .init(config: request.config, sources: selection.rawValue, firstDay: request.firstDay)
                    } else {
                        draft = nil
                        if live { schedule.revokeJournalAccess() }
                    }
                })) {
                    HStack(spacing: 6) {
                        service.provider.icon(16).frame(width: 16, height: 16).accessibilityHidden(true)
                        Text("使用 \(service.provider.name) 整理日记")
                    }
                    Text(authorized ? service.model : "本机摘录")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("allowJournalAPI")
                .confirmationDialog("允许使用 \(service.provider.name) 整理日记？",
                                    isPresented: Binding(get: { requested != nil }, set: { if !$0 { requested = nil } }),
                                    titleVisibility: .visible, presenting: requested) { request in
                    Button(live ? "允许并开启" : "允许用于日记") {
                        if live {
                            do { try schedule.authorizeJournal(request) }
                            catch { issue = error.localizedDescription }
                        } else {
                            // Keep consent in memory until the user starts the first run.
                            draft = request
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: { request in
                    Text("从 \(request.firstDay) 的日记起，相关\(scope)片段和事件摘要会发往 \(request.config.baseURL)，使用 \(request.config.model) 整理。可能产生 API 费用。")
                }
            } else {
                LabeledContent("整理方式", value: "本机摘录")
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
        } header: {
            if service != nil { Text("整理方式") }
        } footer: {
            if authorized {
                Text(live ? "仅发送所选来源的相关文字。更换服务、凭据或来源后需要重新授权。"
                     : "确认计划后才会发送相关文字。已在本机摘录的内容不会重新发送。")
            } else if !live && service != nil {
                Text("默认只在本机整理。使用云端模型需单独确认，不影响其他功能。")
            } else if service == nil {
                Text(provider.isEmpty
                     ? "无需 API 即可在本机整理。也可在「智能服务」连接模型，再单独授权整理日记。"
                     : "请先在「智能服务」验证并保存当前模型，再单独授权整理日记。")
            } else {
                Text(grantData == nil
                     ? "开启后才会发送日记资料，不影响智能分类的授权。"
                     : "智能服务已变更，日记已切回本机摘录。请重新授权后再使用 API。")
            }
        }
        .onChange(of: approvalID) { _, _ in draft = nil }
    }
}

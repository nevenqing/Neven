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

    private var choice: WeChatJournalSchedule.Sources { proposed ?? schedule.sources }
    private var revising: Bool { schedule.enabled && choice != schedule.sources }
    private var checked: Bool {
        let wechatReady = wechat?.usable == true ||
            (wechat?.needsUpdate == true && schedule.updatesWeChatLocally && !schedule.needsPublisherConfirmation)
        return (!choice.usesWeChat || wechatReady || (schedule.enabled && schedule.sources.usesWeChat)) &&
               (!choice.usesFeishu || feishu?.usable == true || (schedule.enabled && schedule.sources.usesFeishu))
    }

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                if schedule.enabled {
                    currentSchedule.id("activeSchedule")
                    lastRun
                }
                if !schedule.enabled || schedule.allowsChatSources { sources }
                if choice != .local {
                    JournalConnectionSettings(selection: choice, wechat: $wechat, feishu: $feishu) {
                        resetConsent()
                    }
                    if checked {
                        JournalProcessingSettings(selection: choice, draft: $draftGrant)
                    }
                }
                if !schedule.enabled || revising {
                    if checked || revising { commitSection }
                } else {
                    DiaryActivitySettings()
                }
            }
            .formStyle(.grouped)
            .disabled(starting)
            .onChange(of: schedule.enabled) { _, enabled in
                if enabled { scroll.scrollTo("activeSchedule", anchor: .top) }
                else { resetChecks() }
            }
            .onChange(of: schedule.sources) { _, _ in
                if !starting, proposed != nil { resetChecks() }
                if schedule.enabled { scroll.scrollTo("activeSchedule", anchor: .top) }
            }
        }
        .sheet(isPresented: $previewing) { JournalFirstLook(savedDay: previewDay) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in resetChecks() }
    }

    private func choose(_ value: WeChatJournalSchedule.Sources) {
        guard value != choice else { return }
        resetChecks()
        proposed = value == schedule.sources ? nil : value
    }

    private var sources: some View {
        Section {
            if schedule.allowsChatSources {
                Picker("聊天来源", selection: Binding(get: { choice }, set: { choose($0) })) {
                    Text("仅本机").tag(WeChatJournalSchedule.Sources.local)
                    Text("加微信").tag(WeChatJournalSchedule.Sources.wechat)
                    Text("加飞书").tag(WeChatJournalSchedule.Sources.feishu)
                    Text("加两者").tag(WeChatJournalSchedule.Sources.both)
                }
                .labelsHidden().pickerStyle(.segmented)
                .accessibilityIdentifier("journalDailySources")
            }
            if !schedule.enabled {
                HStack {
                    DisclosureGroup("笔记、任务、收藏和手表录音", isExpanded: $expanded) {
                        DiaryActivitySettings.captureSwitches.toggleStyle(.switch)
                    }
                    Spacer()
                    if !expanded { previewButton("预览日记", day: nil) }
                }
                if expanded { previewButton("预览日记", day: nil) }
            }
        } header: {
            Text(schedule.enabled ? "日记来源" : (choice == .local ? "选择日记来源" : "1  连接来源，核对昨天"))
        } footer: {
            if revising {
                Text("正在使用\(schedule.sources.summary)。确认更改前，仍按原计划生成。")
            } else if !schedule.enabled && choice == .local {
                Text("直接用已有记录整理时间线，无需聊天账号或 API。以后可以随时添加来源。")
            } else if !checked {
                Text("请先检查昨天的资料。检查不会发送给 AI，也不会开启定时任务。")
            }
        }
    }

    private var currentSchedule: some View {
        Section {
            Toggle("每天自动生成昨天的日记", isOn: .init(
                get: { schedule.enabled }, set: { schedule.setEnabled($0) }
            ))
            .toggleStyle(.switch)
            .accessibilityIdentifier("enableAutomaticWeChatJournal")
            time
            if !schedule.wakeError.isEmpty {
                Text(schedule.wakeError).foregroundStyle(.orange)
                Button("重试后台设置") { schedule.refreshBackgroundLaunch() }
            } else if schedule.supportsBackgroundLaunch {
                LabeledContent("后台启动") {
                    if schedule.backgroundRegistered {
                        NevenActionIcon.done.label("已启用", size: 15).foregroundStyle(.secondary)
                    } else { Text("正在设置…").foregroundStyle(.secondary) }
                }
            }
        } footer: {
            backgroundHint
            if schedule.hasMorningReview && schedule.notificationsAllowed == false {
                Text("未开启系统通知，缺失的资料仍会自动补跑。").foregroundStyle(.orange)
            }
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
        DatePicker("每天开始时间", selection: .init(
            get: { schedule.runTime }, set: { schedule.setRunTime($0) }
        ), displayedComponents: .hourAndMinute)
        .datePickerStyle(.stepperField)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .accessibilityIdentifier("journalDailyStartTime")
    }

    private var commitSection: some View {
        Section {
            if !schedule.enabled { time }
            if let startIssue { Text(startIssue).foregroundStyle(.orange) }
            HStack {
                if revising {
                    Button("保持原计划") { choose(schedule.sources) }
                } else {
                    Text(draftGrant?.config.provider.name ?? "本机整理").foregroundStyle(.secondary)
                }
                Spacer()
                Button(starting ? "正在生成…" : revising ? "确认更改来源" : "开启并生成昨天的日记") { begin() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!checked)
                    .accessibilityIdentifier(revising ? "applyDiarySources" : "enableAutomaticWeChatJournal")
            }
        } header: {
            Text(revising ? "确认日记来源" : choice == .local ? "每天自动生成" : "3  开启自动日记")
        } footer: {
            if revising {
                if !checked { Text("连接并检查新增的来源后，即可确认更改。") }
                if schedule.sources.usesWeChat && !choice.usesWeChat && schedule.updatesWeChatLocally {
                    Text("微信自动更新将暂停，重新选用微信时会沿用原开关。")
                }
                Text(draftGrant == nil ? "确认后在本机整理，保留原日记。使用云端模型需重新授权。" :
                     "确认后按新授权整理，保留原日记。")
            } else {
                backgroundHint
            }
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
                        Text("待保存").foregroundStyle(.orange)
                    } else if !page.items.isEmpty {
                        Text("正文 \(page.timelineItems.count) 条").foregroundStyle(.secondary)
                        previewButton("查看日记", day: day)
                    } else if !status.incomplete {
                        Text("已核对，暂无正文").foregroundStyle(.secondary)
                    }
                }
                if documents.unsavedDays.contains(day) {
                    NevenActionIcon.warning.label("日记尚未保存，请到日记页重试。").foregroundStyle(.orange)
                } else if status.incomplete {
                    NevenActionIcon.clock.label(status.detail).foregroundStyle(.secondary)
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
            } header: { Text("最近日记") }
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
            startIssue = revising ? "所有本机记录已关闭。请点「保持原计划」，在「记录与行程」中开启至少一种记录后再切换。" :
                "请至少选择一种本机记录，或添加聊天来源。"
            expanded = !revising
            return
        }
        let grant = draftGrant
        if let grant, !grant.matches(CaptureModelPreferences.workspaceConfig, selection: selection.rawValue) {
            draftGrant = nil
            startIssue = "AI 服务已变更，请重新选择整理方式。"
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
    @State private var settingUpService = false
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
                    Text("使用 \(service.provider.name) 整理日记")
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
                LabeledContent("本机摘录") {
                    Button("设置 AI 服务…") { settingUpService = true }
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
        } header: {
            Text(live ? "整理方式" : "2  选择整理方式")
        } footer: {
            if authorized {
                Text(live ? "仅发送所选来源的相关文字。更换服务、凭据或来源后需要重新授权。"
                     : "确认计划后才会发送相关文字。已在本机摘录的内容不会重新发送。")
            } else if !live && service != nil {
                Text("默认只在本机整理。使用云端模型需单独确认，不影响其他功能。")
            } else if service == nil {
                Text(provider.isEmpty
                     ? "无需 API 即可在本机整理。也可以设置 AI 服务后，单独授权整理日记。"
                     : "请先在「AI 服务」验证并保存当前模型，再单独授权整理日记。")
            } else {
                Text(grantData == nil
                     ? "开启后才会发送日记资料，工作区问答和智能整理的授权不受影响。"
                     : "AI 服务已变更，日记已切回本机摘录。请重新授权后再使用 API。")
            }
        }
        .onChange(of: approvalID) { _, _ in draft = nil }
        .sheet(isPresented: $settingUpService) {
            VStack(spacing: 0) {
                HStack {
                    Text("AI 服务").font(.headline)
                    Spacer()
                    Button("返回自动日记") { settingUpService = false }
                }.padding(.horizontal, 20).padding(.top, 16)
                CaptureModelSettingsView()
            }
            .frame(width: 540, height: 496)
        }
    }
}

import SwiftUI

@MainActor
struct JournalAutomationSettings: View {
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @ObservedObject private var documents = JournalDocumentStore.shared

    @State private var wechat: JournalSourceProbe?
    @State private var feishu: JournalSourceProbe?
    @State private var draftGrant: JournalModelAccess.Grant?
    @State private var starting = false
    @State private var startIssue: String?
    @State private var firstDay: String?

    private var configuring: Bool { !schedule.enabled && schedule.sources != .local }

    private var checked: Bool {
        let wechatReady = wechat?.usable == true ||
            (wechat?.needsUpdate == true && schedule.updatesWeChatLocally)
        return (!schedule.sources.usesWeChat || wechatReady) &&
               (!schedule.sources.usesFeishu || feishu?.usable == true)
    }

    var body: some View {
        Form {
            if !configuring {
                currentSchedule
                lastRun
            }
            if schedule.sources != .local {
                Section {
                    Picker("聊天来源", selection: .init(
                        get: { schedule.sources }, set: { schedule.setSources($0) }
                    )) {
                        Text("微信").tag(WeChatJournalSchedule.Sources.wechat)
                        Text("飞书").tag(WeChatJournalSchedule.Sources.feishu)
                        Text("两者").tag(WeChatJournalSchedule.Sources.both)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("journalDailySources")
                } header: {
                    if configuring { Text("1  连接来源，核对昨天") }
                } footer: {
                    if configuring && !checked {
                        Text("先检查昨天的资料。检查不会发送给 AI，也不会开启定时任务。")
                    }
                }
                JournalConnectionSettings(wechat: $wechat, feishu: $feishu) {
                    resetConsent()
                }
                if schedule.enabled || checked {
                    JournalProcessingSettings(draft: $draftGrant)
                }
                if configuring && checked { firstRun }
            }
            if schedule.enabled { DiaryActivitySettings() }
        }
        .formStyle(.grouped)
        .disabled(starting)
        .onChange(of: schedule.sources) { _, _ in resetChecks() }
        .onChange(of: schedule.enabled) { _, enabled in
            if !enabled { resetChecks() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in resetChecks() }
    }

    private var currentSchedule: some View {
        Section {
            Toggle("每天自动生成昨天的日记", isOn: .init(
                get: { schedule.enabled }, set: { schedule.setEnabled($0) }
            ))
            .toggleStyle(.switch)
            .accessibilityIdentifier("enableAutomaticWeChatJournal")
            if schedule.enabled { time }
            if !schedule.wakeError.isEmpty {
                Text(schedule.wakeError).foregroundStyle(.orange)
                Button("重试后台设置") { schedule.refreshBackgroundLaunch() }
            }
        } footer: {
            if schedule.enabled {
                if schedule.supportsBackgroundLaunch {
                    Text("按 Mac 本机时间运行。资料未到齐时会自动重试。")
                    if schedule.hasMorningReview {
                        Text("北京时间 06:45、07:30 复核，跳过开始时间前的检查。08:00 仍未完成才通知。")
                        if schedule.notificationsAllowed == false {
                            Text("系统通知未开启。日记会继续自动补跑。").foregroundStyle(.orange)
                        }
                    }
                } else {
                    Text("请保持括号清单运行，错过的日期会在下次打开时补齐。")
                }
            }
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

    private var firstRun: some View {
        Section {
            time
            if let startIssue { Text(startIssue).foregroundStyle(.orange) }
            HStack {
                Text(draftGrant?.config.provider.name ?? "本机摘录").foregroundStyle(.secondary)
                Spacer()
                Button(starting ? "正在生成…" : "开启并生成昨天的日记") { begin() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("enableAutomaticWeChatJournal")
            }
        } header: {
            Text("3  开启自动日记")
        } footer: {
            Text("立即生成昨天的日记，以后每天按 Mac 本机时间运行。资料未到齐时会自动重试。")
        }
    }

    @ViewBuilder private var lastRun: some View {
        if starting {
            Section {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在生成昨天的日记…").foregroundStyle(.secondary)
                }
            }
        } else if let startIssue, firstDay.flatMap({ documents.days[$0]?.generation }) == nil {
            Section { NevenActionIcon.warning.label(startIssue).foregroundStyle(.orange) }
        } else if let day = firstDay ?? documents.days.lazy.compactMap({ $0.value.generation == nil ? nil : $0.key }).max(),
                  let page = documents.days[day], let status = page.generation {
            Section {
                LabeledContent("最近日记", value: day)
                if documents.unsavedDays.contains(day) {
                    NevenActionIcon.warning.label("日记尚未保存，请到日记页重试。").foregroundStyle(.orange)
                } else if status.incomplete {
                    NevenActionIcon.clock.label(status.detail).foregroundStyle(.secondary)
                    if schedule.enabled, let retry = schedule.retryDate(for: day) {
                        Text(retry > .now ? "预计重试时间 " + retry.formatted(.dateTime.month().day().hour().minute()) : "等待自动重试")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    NevenActionIcon.done.label(page.items.isEmpty ? "已核对，暂无可整理的记录" : "已生成 \(page.timelineItems.count) 条记录")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func resetConsent() {
        draftGrant = nil
        startIssue = nil
        firstDay = nil
    }

    private func resetChecks() {
        wechat = nil
        feishu = nil
        resetConsent()
    }

    private func begin() {
        guard !starting, configuring, checked else { return }
        if let grant = draftGrant, !grant.matches(CaptureModelPreferences.workspaceConfig, selection: schedule.sources.rawValue) {
            draftGrant = nil
            startIssue = "AI 服务已变更，请重新选择整理方式。"
            return
        }
        let grant = draftGrant
        startIssue = nil
        starting = true
        firstDay = DiaryBrowser.calendar.date(byAdding: .day, value: -1, to: .now).map(DiaryBrowser.key)
        Task {
            defer { starting = false }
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
    private var authorized: Bool {
        if !schedule.enabled {
            return draft?.matches(service, selection: schedule.sources.rawValue) == true
        }
        return grantData != nil && JournalModelAccess.active() != nil
    }
    private var scope: String {
        switch schedule.sources {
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
                        requested = schedule.journalRequest(for: service)
                    } else {
                        draft = nil
                        if schedule.enabled { schedule.revokeJournalAccess() }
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
                    Button(schedule.enabled ? "允许并开启" : "允许用于日记") {
                        if schedule.enabled {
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
            Text(schedule.enabled ? "整理方式" : "2  选择整理方式")
        } footer: {
            if authorized {
                Text(schedule.enabled ? "仅发送所选来源的相关文字。更换服务、凭据或来源后需要重新授权。"
                     : "开启计划后才会发送相关文字。已在本机摘录的内容不会重新发送。")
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

import SwiftUI

@MainActor
struct JournalAutomationSettings: View {
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @ObservedObject private var documents = JournalDocumentStore.shared

    var body: some View {
        Form {
            Section {
                Toggle("每天自动生成昨天的日记", isOn: .init(
                    get: { schedule.enabled }, set: { schedule.setEnabled($0) }
                ))
                .toggleStyle(.switch)
                .accessibilityIdentifier("enableAutomaticWeChatJournal")
                if schedule.enabled {
                    DatePicker("开始时间", selection: .init(
                        get: { schedule.runTime }, set: { schedule.setRunTime($0) }
                    ), displayedComponents: .hourAndMinute)
                    .datePickerStyle(.stepperField)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    .accessibilityIdentifier("journalDailyStartTime")
                    if schedule.sources != .local {
                        Picker("聊天来源", selection: .init(
                            get: { schedule.sources }, set: { schedule.setSources($0) }
                        )) {
                            Text("微信").tag(WeChatJournalSchedule.Sources.wechat)
                            Text("飞书").tag(WeChatJournalSchedule.Sources.feishu)
                            Text("两者").tag(WeChatJournalSchedule.Sources.both)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("journalDailySources")
                    }
                }
                if !schedule.wakeError.isEmpty {
                    Text(schedule.wakeError).foregroundStyle(.orange)
                    Button("重试后台设置") { schedule.refreshBackgroundLaunch() }
                }
            } footer: {
                if schedule.enabled {
                    if schedule.supportsBackgroundLaunch {
                        Text("按 Mac 本机时间运行。资料未到齐时会自动重试。")
                        if schedule.hasMorningReview {
                            Text("每天北京时间 06:45、07:30 在本机复核，跳过开始时间前的检查。08:00 仍未完成时才通知。")
                            if schedule.notificationsAllowed == false {
                                Text("系统通知未开启。日记会继续自动补跑。").foregroundStyle(.orange)
                            }
                        }
                    } else {
                        Text("请保持括号清单运行，错过的日期会在下次打开时补齐。")
                    }
                }
            }
            if let day = documents.days.lazy.compactMap({ $0.value.generation == nil ? nil : $0.key }).max(),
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
            if schedule.enabled { DiaryActivitySettings() }
            if schedule.enabled, schedule.sources != .local {
                JournalProcessingSettings()
                JournalConnectionSettings()
            }
        }
        .formStyle(.grouped)
    }
}

/// A schedule controls whether to read data. The following switch separately
/// determines if new journal text may leave this Mac for language processing.
@MainActor
private struct JournalProcessingSettings: View {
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
        grantData != nil && JournalModelAccess.active() != nil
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
                        schedule.revokeJournalAccess()
                    }
                })) {
                    Text("使用 \(service.provider.name) 整理日记")
                    Text(authorized ? service.model : "当前使用本机摘录")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("allowJournalAPI")
                .confirmationDialog("允许使用 \(service.provider.name) 整理日记？",
                                    isPresented: Binding(get: { requested != nil }, set: { if !$0 { requested = nil } }),
                                    titleVisibility: .visible, presenting: requested) { request in
                    Button("允许并开启") {
                        do { try schedule.authorizeJournal(request) }
                        catch { issue = error.localizedDescription }
                    }
                    Button("取消", role: .cancel) {}
                } message: { request in
                    Text("从 \(request.firstDay) 的日记起，相关\(scope)片段和事件摘要会发往 \(request.config.baseURL)，使用 \(request.config.model) 整理。可能产生 API 费用。")
                }
            } else {
                LabeledContent("整理方式", value: "本机摘录")
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
        } footer: {
            if authorized {
                Text("仅发送所选来源的相关文字。更换服务、凭据或来源后需要重新授权。")
            } else if service == nil {
                Text(provider.isEmpty
                     ? "在「AI 服务」配置 API 后，可在这里单独授权整理日记。"
                     : "请先在「AI 服务」验证并保存当前模型，再单独授权整理日记。")
            } else {
                Text(grantData == nil
                     ? "开启后才会发送日记资料，工作区问答和智能整理的授权不受影响。"
                     : "AI 服务已变更，日记已切回本机摘录。请重新授权后再使用 API。")
            }
        }
    }
}

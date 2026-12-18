import SwiftUI

@MainActor
struct JournalScheduleSettings: View {
    @ObservedObject var schedule: WeChatJournalSchedule
    @State private var enabled: Bool
    @State private var time: Date
    @State private var sources: WeChatJournalSchedule.Sources

    init(schedule: WeChatJournalSchedule) {
        self.schedule = schedule
        _enabled = State(initialValue: schedule.enabled)
        _time = State(initialValue: schedule.runTime)
        _sources = State(initialValue: schedule.sources)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $enabled) {
                Text("每天自动生成昨天的日记")
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .accessibilityIdentifier("enableAutomaticWeChatJournal")
            .onChange(of: enabled) { _, value in
                if !value { schedule.setEnabled(false) }
            }

            if enabled {
                Divider()
                HStack {
                    Text("开始时间")
                    Spacer()
                    DatePicker("开始时间", selection: $time, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .datePickerStyle(.stepperField)
                        .environment(\.locale, Locale(identifier: "zh_CN"))
                        .accessibilityIdentifier("journalDailyStartTime")
                        .help("按 Mac 本机时间运行")
                }
                if sources == .local {
                    LabeledContent("日记来源", value: "本机记录")
                    Text("应用运行时自动生成，错过的日记会在下次打开时补齐。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack {
                        Text("日记来源")
                        Spacer()
                        Picker("日记来源", selection: $sources) {
                            Text("微信").tag(WeChatJournalSchedule.Sources.wechat)
                            Text("飞书").tag(WeChatJournalSchedule.Sources.feishu)
                            Text("两者").tag(WeChatJournalSchedule.Sources.both)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .accessibilityIdentifier("journalDailySources")
                    }
                    if !schedule.enabled || sources != schedule.sources {
                        let provider = WorkspaceIntelligence.provider?.name ?? "AI"
                        Text(sources.usesWeChat && WeChatSubscription.usesLocalText
                             ? (sources.usesFeishu ? "微信在本机摘录，飞书资料交给 \(provider) 整理。" : "微信在本机摘录，按原有设置同步日记。")
                             : "生成时会将所选来源的相关消息、日程或文档片段交给 \(provider) 整理。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !schedule.wakeError.isEmpty {
                Text(schedule.wakeError)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重试后台设置") { schedule.refreshBackgroundLaunch() }
                    .controlSize(.small)
            }
        }
        .buttonStyle(.automatic)
        .padding(16)
        .frame(width: 304)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear {
            // The selected time may already have passed. Never start a catch-up
            // using the old channels while the user is still choosing.
            schedule.setRunTime(time)
            schedule.setSources(sources)
            schedule.setEnabled(enabled)
        }
    }
}

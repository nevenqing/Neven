import SwiftUI

/// Only consumes exports the user approves. No skill scripts, device secrets,
/// login details or collector processes are installed by this view.
@MainActor
struct WeChatExportSetup: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @State private var selected: URL?
    @State private var ready: WeChatSubscription?
    @State private var failure: String?
    @State private var login: CodexCLI.Login?
    @State private var clock: Date
    @State private var attempt = UUID()
    @State private var picker = false
    let connected: () -> Void

    init(connected: @escaping () -> Void) {
        self.connected = connected
        _clock = State(initialValue: WeChatJournalSchedule.shared.runTime)
        _selected = State(initialValue: WeChatSubscription.initialRoot(in: .standard))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Label("连接微信按日导出", systemImage: "calendar.badge.clock")
                .font(.title2.bold())
            Text("请选择你有权使用、每天更新的导出文件夹。先在本机核对昨天的文件，确认后再开启定时生成。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Image(systemName: "folder.fill").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(selected?.lastPathComponent ?? "选择存放各日期的上级文件夹").fontWeight(.medium)
                    Text(selected?.abbreviatedPath ?? "例如「微信日记 / 年-月-日 / messages.json」")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if selected != nil {
                    Button("更换…") { picker = true }.fixedSize()
                }
            }
            .padding(12).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            if let failure {
                HStack {
                    Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if selected != nil {
                        Button("重新检查") { retry() }.fixedSize()
                    }
                }
            } else if let ready {
                Label("昨天 \(ready.count) 条可读文本 · 来源 \(ready.fingerprint.prefix(8))", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.primary, .green)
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
                if !schedule.supportsBackgroundLaunch || !schedule.wakeError.isEmpty {
                    Text("请保持 Neven 运行，错过的日期会在下次启动时补跑。").foregroundStyle(.secondary)
                }
                if login != .signedIn {
                    HStack {
                        Text(login == .notInstalled ? "未检测到 Codex。安装并登录后才能整理日记。" : "尚未确认 Codex 登录。请登录后重试。")
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("重新检查") { retry() }.fixedSize()
                    }
                }
                Text("请确认这是你的导出。仅接受同一来源，相关消息会交给 Codex 整理。已开启的飞书日记会保留。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if selected != nil {
                HStack { ProgressView().controlSize(.small); Text("正在本机检查导出和 Codex 登录状态…") }
            } else {
                Text(WeChatSubscription.hasBinding(in: .standard) ? "原来的文件夹已不可用，请重新选择。"
                     : WeChatSubscription.disconnected(in: .standard) ? "已断开。重新选择文件夹后，可再次启用微信日记。"
                     : WeChatSubscription.missingSourceHint())
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if selected == nil {
                    Button("选择文件夹…") { picker = true }.buttonStyle(.borderedProminent)
                } else {
                    Button("授权并开启") { enable() }.buttonStyle(.borderedProminent)
                        .disabled(ready == nil || login != .signedIn || failure != nil)
                        .accessibilityIdentifier("approveWeChatExport")
                }
            }
        }
        .padding(24).frame(width: 432)
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder]) { result in
            do { selected = try result.get(); retry() }
            catch CocoaError.userCancelled { return }
            catch { ready = nil; failure = "无法打开所选文件夹，请重新选择。" }
        }
        .task(id: attempt) {
            guard let root = selected, let day = Self.yesterday else { return }
            let task = Task.detached(priority: .userInitiated) { try WeChatSubscription.inspect(root: root, day: day) }
            do {
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                let status = await CodexCLI.checkLogin()
                try Task.checkCancellation()
                login = status
                checkedDay = day
                ready = result
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    @State private var checkedDay: Date?
    private static var yesterday: Date? {
        let calendar = DiaryBrowser.calendar
        return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date()))
    }

    private func retry() {
        ready = nil
        failure = nil
        attempt = UUID()
    }

    private func enable() {
        guard let ready, login == .signedIn, checkedDay == Self.yesterday else { retry(); return }
        do {
            try ready.commit(to: .standard)
            if !schedule.enabled { schedule.setRunTime(clock) }
            schedule.includeWeChat()
            if let day = checkedDay { schedule.sourceDidChange(days: [WeChatJournalStore.dayKey(for: day)]) }
            connected()
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

private extension URL {
    var abbreviatedPath: String { (path as NSString).abbreviatingWithTildeInPath }
}

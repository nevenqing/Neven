import SwiftUI

struct WorkspaceSettingsSidebar: View {
    @Binding var page: WorkspaceSetup.Page
    @ObservedObject var clipboard: ClipboardStore
    @ObservedObject var sync: CaptureFolderSync
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    let followsSystemAppearance: Bool
    let detected: AIInstallations
    @AppStorage(CaptureModelPreferences.providerKey) private var provider = ""
    @AppStorage(CaptureModelPreferences.approvalIDKey) private var approval = ""
    @AppStorage(CaptureModelPreferences.lastIssueKey) private var modelIssue = ""
    @AppStorage(WorkspaceConfiguration.taskConnectionKey) private var delivery = true
    @AppStorage(AITaskTarget.key) private var target = AITaskTarget.codex.rawValue

    var body: some View {
        List(selection: Binding<WorkspaceSetup.Page?>(get: { page }, set: { if let value = $0 { page = value } })) {
            ForEach(WorkspaceSetup.Page.allCases) { item in
                let selected = item == page
                let status = summary(for: item)
                HStack(spacing: 10) {
                    WorkspaceSettingIcon(page: item)
                        .foregroundStyle(.white)
                        .frame(width: 25, height: 25)
                        .background(selected ? Color.white.opacity(0.22) : item.tint, in: RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.system(size: 13, weight: .medium))
                        Text(status).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                            .truncationMode(.middle).help(status)
                    }.lineLimit(1)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("setup-" + item.rawValue)
                .tag(item)
            }
        }
        .listStyle(.sidebar)
        .frame(width: 185)
    }

    private func summary(for item: WorkspaceSetup.Page) -> String {
        switch item {
        case .general:
            return followsSystemAppearance ? "跟随系统" : "浅色"
        case .capture:
            return clipboard.isRecording ? "剪贴板已开启" : "剪贴板已关闭"
        case .sync:
            switch sync.state {
            case .failed: return "同步失败"
            case .syncing: return "正在同步"
            case .ready: return sync.folderName == nil ? "仅本机" : "等待检查"
            case .finished(let date):
                if sync.hasPeerSnapshot == false { return "等待其他设备" }
                return "已检查 " + date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .numeric, time: .shortened)
            }
        case .ai:
            return CaptureModelSettingsView.serviceSummary(provider, approval: approval, issue: modelIssue)
        case .tasks:
            guard WorkspaceConfiguration.current.allowsPersonalConnections, delivery,
                  let selected = AITaskTarget(rawValue: target) else { return "仅手动处理" }
            if !detected.supportsTask(selected) { return selected.name + " · 未检测到" }
            return selected.opensDraft ? selected.name + " · 复制" : selected.name
        case .schedule:
            if !schedule.enabled { return "已关闭" }
            if !schedule.wakeError.isEmpty { return "后台启动异常" }
            return String(format: "每天 %02d:%02d", schedule.minuteOfDay / 60, schedule.minuteOfDay % 60)
        }
    }
}

private extension WorkspaceSetup.Page {
    var tint: Color {
        switch self {
        case .general: .gray
        case .capture: .orange
        case .sync: .cyan
        case .ai: .indigo
        case .tasks: .blue
        case .schedule: .green
        }
    }
}

/// Keep the product's existing symbols in a common optical frame.
struct WorkspaceSettingIcon: View {
    let page: WorkspaceSetup.Page

    var body: some View {
        Group {
            if page == .schedule {
                NevenModule.diary.image().interpolation(.high).resizable().scaledToFit()
            } else if page == .ai {
                Canvas { context, size in
                    let side = size.width * 22 / 24
                    context.translateBy(x: size.width / 24, y: size.height / 24)
                    context.fill(Path(AIEyeArt.brackets(side)), with: .foreground)
                    context.fill(Path(AIEyeArt.eyes(side)), with: .foreground)
                }
            } else {
                NevenActionIcon.named(page.symbol, size: 18)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

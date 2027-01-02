import SwiftUI

struct WorkspaceSettingsSidebar: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var page: WorkspaceSetup.Page
    @ObservedObject var quick: QuickCaptureController
    @ObservedObject var clipboard: ClipboardShelfController
    @ObservedObject var selection: SelectionCapture
    @ObservedObject private var snip = SnipController.shared
    @ObservedObject var sync: CaptureFolderSync
    let followsSystemAppearance: Bool
    private var status = WorkspaceSettingsStatus()
    @AppStorage(LinkPreviewPolicy.key) private var automaticPreview = false

    var body: some View {
        List(selection: Binding<WorkspaceSetup.Page?>(get: { page }, set: { if let value = $0 { page = value } })) {
            ForEach(WorkspaceSetup.Group.allCases) { group in
                Section {
                    ForEach(group.pages) { item in
                        let selected = item == page
                        let detail = summary(for: item)
                        HStack(spacing: 10) {
                            WorkspaceSettingIcon(page: item)
                                .foregroundStyle(selected ? Color.white : SuishouTheme.muted)
                                .frame(width: 22, height: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.system(size: 13, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? Color.white : SuishouTheme.ink)
                                if selected {
                                    Text(detail.title).foregroundStyle(Color.white.opacity(0.94))
                                } else {
                                    SettingStateLabel(detail)
                                }
                            }
                            .font(.system(size: 11))
                            .lineLimit(1).monospacedDigit().truncationMode(.tail)
                        }
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Keep AppKit's selected row and keyboard navigation, including in inactive windows.
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(scheme == .dark ? SuishouTheme.accent.opacity(0.35) : SuishouTheme.accent)
                                    .padding(.horizontal, -8).padding(.vertical, -3)
                            }
                        }
                        .contentShape(Rectangle())
                        .help(detail.title)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("setup-" + item.rawValue)
                        .tag(item)
                    }
                } header: { Text(group.rawValue) }
            }
        }
        .listStyle(.sidebar)
        .frame(width: 197)
    }

    private func summary(for item: WorkspaceSetup.Page) -> SettingStatus {
        switch item {
        case .general: return .init(followsSystemAppearance ? "跟随系统" : "浅色")
        case .capture:
            return WorkspaceSettingsStatus.shortcuts(quick, clipboard, selection, snip)
        case .sync: return sync.settingsStatus
        case .ai: return status.model.summary
        case .phone: return .init("轻点背面 · 语音")
        case .watch: return .init("表盘 · 双指录音")
        case .sources: return status.sources
        case .permissions: return status.permissions
        case .privacy: return .init(automaticPreview ? "自动预览网页" : "按需预览网页")
        case .schedule: return status.diary
        }
    }
}

@MainActor
struct WorkspaceSettingsStatus: DynamicProperty {
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    var model = CaptureModelSettingStatus()
    @ObservedObject private var bridge = NowDotBridge.shared

    static func shortcuts(_ quick: QuickCaptureController, _ clipboard: ClipboardShelfController,
                          _ selection: SelectionCapture, _ snip: SnipController) -> SettingStatus {
        let available = [quick.shortcutAvailable, clipboard.shortcutAvailable, selection.shortcutAvailable, snip.available]
        let active = available.filter { $0 }.count
        guard active == available.count else { return .init("\(available.count - active) 项快捷键不可用", tone: .attention) }
        return .init("\(active) 项快捷键已启用", tone: .ok)
    }

    var permissions: SettingStatus {
        let count = bridge.access.count
        return count == 0 ? .init("未授权") : .init("已授权 \(count) 个应用", tone: .choice)
    }

    var sources: SettingStatus {
        if schedule.sources.usesWeChat && schedule.enabled && schedule.localUpdateProblem != nil {
            return .init("微信更新待检查", tone: .attention)
        }
        return .init(schedule.allowsChatSources ? "飞书 · 微信 · 日历" : "照片 · 位置 · 日历")
    }

    var diary: SettingStatus {
        if !schedule.enabled { return .init("已关闭") }
        if !schedule.wakeError.isEmpty { return .init("后台启动异常", tone: .failure) }
        if !schedule.supportsBackgroundLaunch { return .init("需保持运行", tone: .attention) }
        if schedule.sources.usesWeChat && schedule.localUpdateProblem != nil { return .init("微信更新待检查", tone: .attention) }
        return .init(String(format: "每天 %02d:%02d · 已开启", schedule.minuteOfDay / 60, schedule.minuteOfDay % 60), tone: .ok)
    }
}

/// Keep the product's existing symbols in a common optical frame.
struct WorkspaceSettingIcon: View {
    let page: WorkspaceSetup.Page

    var body: some View {
        Group {
            switch page {
            case .general: NevenActionIcon.settings.image()
            case .capture: NevenActionIcon.desktop.image()
            case .sync: NevenActionIcon.cloud.image()
            case .ai: NevenActionIcon.adjust.image()
            case .phone: NevenActionIcon.phone.image()
            case .watch: NevenActionIcon.watch.image()
            case .sources: NevenActionIcon.sources.image()
            case .permissions: NevenActionIcon.link.image()
            case .privacy: NevenActionIcon.lock.image()
            case .schedule: NevenModule.diary.glyph(18)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

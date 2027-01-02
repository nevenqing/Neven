import SwiftUI

/// Authorize access to local context independently of the model used to organize it.
@MainActor
struct WorkspaceConnectionSettings: View {
    @State private var detected = AIInstallations()

    var body: some View {
        Form {
            if WorkspaceConfiguration.current.allowsPersonalConnections {
                NowDotConnections(detected: detected)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { return }
        detected = AIInstallations.scan()
    }
}

/// These settings and permissions belong to the paired devices. Describe the
/// recommended setup without inferring remote state from an iCloud receipt.
@MainActor
enum RemoteCollectionGuide {
    static var phone: some View {
        Form {
            Section {
                method(.tap, "轻点背面", "截屏或复制后，轻点两下存入收藏，轻点三下添加任务。也可以对调。")
                method(.shortcuts, "绑定快捷指令", "在「轻点背面」按指引添加两条指令。到系统设置 → 辅助功能 → 触控 → 轻点背面，分别选同名指令。")
                method(.done, "试一试", "回到括号清单测试两种手势，核对保存位置。测试时不会保存记录。")
            } header: {
                Text("建议先设置")
            }
            Section("直接使用") {
                method(.microphone, "按住加号说话", "松手保存，上滑继续编辑。")
                method(.share, "截屏与系统分享", "分享图片、网页或文字时，选择「括号清单」。")
            }
        }
        .formStyle(.grouped)
    }

    static var watch: some View {
        Form {
            Section("推荐用法") {
                #if BRACKET_PUBLIC_CN
                method(.watch, "设置表盘", "在「模块」表盘底部依次放入「全天记录」「记一条」和「括号清单」。也可只放「记一条」。")
                #else
                method(.watch, "添加专属表盘", "一次添加「全天记录」「记一条」和「括号清单」。也可以在现有表盘的复杂功能里只放「记一条」。")
                #endif
                method(.tap, "双指录音", "按指引绑定「互点两下」。抬腕互点两下开始「记一条」，再互点两下保存。")
                method(.done, "试录一次", "在 iPhone 打开试录，用手表记一句话，回到手机查看转写和保存位置。")
            }
            Section {
                method(.waveform, "语音转写", "「记一条」由 iPhone 转写，结果存为笔记或任务。离线录音会在手表重新连接后传到 iPhone。")
                #if BRACKET_PUBLIC_CN
                method(.dayWave, "全天记录", "经在场人同意后，在手表上轻点开启。在 iPhone 准备中文转写资源。")
                #else
                method(.dayWave, "全天记录", "经在场人同意后，在手表上轻点开启。默认在 iPhone 转写，可在手机的「智能服务 → 模型与用途」中另选转写方式。")
                #endif
            } header: {
                Text("录音与转写")
            } footer: {
                Text("本机转写需要 iOS 26 或更高版本及中文语音资源。")
            }
        }
        .formStyle(.grouped)
    }

    static var phoneSources: some View {
        Section {
            method(.photo, "照片", "照片和截图仅在 iPhone 的「这一天」显示。")
            #if BRACKET_PUBLIC_CN || NEVEN_STANDALONE
            method(.location, "位置记录", "允许后台定位后记录停留地点，可选择是否开启足迹地图。")
            #else
            method(.location, "位置记录", "开启足迹地图后，查看日记时用已记录的大致位置和日期向 Apple 天气查询天气与日出日落。")
            #endif
            #if BRACKET_PUBLIC_CN
            method(.calendar, "日历", "在 iPhone 上选择要显示的日历。日程代表计划。")
            #else
            method(.calendar, "日历", "选择苹果日历或飞书日历。飞书日程由 Mac 读取后同步。")
            #endif
        } header: {
            Text("iPhone")
        } footer: {
            Text("在 iPhone 点侧栏头像 → 设置 → 连接器，逐项选择和授权。")
        }
    }

    private static func method(_ icon: NevenActionIcon, _ name: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            icon.image().foregroundStyle(SuishouTheme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

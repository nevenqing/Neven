import SwiftUI

struct WorkspaceConnectionSettings: View {
    @AppStorage(WorkspaceConfiguration.analysisKey) private var analysis = true
    @AppStorage(WorkspaceConfiguration.taskConnectionKey) private var delivery = true

    private var providerName: String { WorkspaceIntelligence.provider?.name ?? "AI" }

    var body: some View {
        Form {
            Section {
                Toggle("工作区 AI 对话与分类整理", isOn: $analysis)
            } footer: {
                Text("提问或整理时，选定范围内的匹配文本会交给 \(providerName)，修改前可预览。本机列表建议不受此开关影响。")
            }
            Section {
                Toggle("将任务交给 Codex", isOn: $delivery)
            } footer: {
                Text("拖到指定对话松手时发送任务和全部附件。关闭后停止查询进度，已发送的任务会继续执行。")
            }
            Section {
                Text("自动日记单独使用 \(providerName)。可在「日记」页面的定时设置中管理来源或停止生成。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

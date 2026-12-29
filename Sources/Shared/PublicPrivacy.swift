#if BRACKET_PUBLIC_CN
import SwiftUI

/// Readable offline, including before a first connection or a permission request.
struct PublicPrivacy: View {
    @AppStorage(PublicEdition.linkPreviewsKey) private var linkPreviews = false

    private func value(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else { return nil }
        return value
    }

    private func link(_ key: String) -> URL? {
        guard let value = value(key), let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    var body: some View {
        Form {
            Section {
                Text("不注册也能记录、编辑和搜索。笔记、任务、收藏、附件和日记默认保存在这台设备上。")
                Text("开启 iCloud 同步后，记录会存入当前 Apple 账户的私有库。可在「设置 → iCloud 同步」关闭。关闭仅暂停此设备的同步，已有副本会保留。")
            } header: { Text("记录存在哪里") }
            Section {
                if PublicEdition.externalAI {
                    Text("默认在本机整理。只有在「智能助手」中确认连接后，才会按选择把提问和相关记录片段发给所选模型服务商。密钥保存在本机钥匙串。")
                    Text("自动处理新笔记、日记和音频需另行开启。可随时切回本机智能，或在服务详情中移除密钥。已发送内容按服务商的规则处理。")
                } else {
                    Text("分类建议、查找和统计在本机完成。此版本不会把记录或录音发给第三方 AI 服务。")
                }
                #if os(iOS)
                Text("手表离线录音先保存在表上，重连后交给配对的 iPhone 转写。单次录音成功存入文字后清理临时音频，转写失败可在「手表录音」查看和处理。")
                Text("全天记录需手动开启，可能在后台持续录音。录到他人前请先取得同意。不需要时请在手表上停止。")
                #else
                Text("剪贴板历史默认关闭，开启后在本机保存。可在「快速收集」中关闭，也可以在历史面板删除已收集的内容。")
                #endif
            } header: { Text("智能整理与收集") }
            Section {
                Toggle("自动获取链接预览", isOn: $linkPreviews)
                    .accessibilityIdentifier("publicLinkPreviews")
            } header: { Text("网页访问") } footer: {
                Text("默认关闭。打开后，会联网获取标题、摘要和封面，在详情中载入网页及其资源。关闭时仍可点「预览网页」单独访问，已缓存的内容会保留。")
            }
            Section {
                #if os(iOS)
                Text("按需使用麦克风、相机、照片、日历和位置。启用地点停留会处理大致地点与时间。轻点背面会根据设置读取最近截图或剪贴板。可在系统设置中撤回权限。")
                #else
                Text("照片和日历用于日记回顾。划词、截屏和录屏按需使用系统权限，可在「系统设置 → 隐私与安全性」中撤回。")
                #endif
                Text("可在应用内删除不再需要的记录。需要同步删除时，请保持 iCloud 同步开启，等待其他设备收到变更。清空回收站前请确认内容无需找回。")
            } header: { Text("权限与删除") }
            if let policy = link("BracketPrivacyURL"), let support = link("BracketSupportURL") {
                Section {
                    Link("隐私政策", destination: policy)
                    Link("联系开发者", destination: support)
                    if let name = value("BracketOperator") { LabeledContent("开发者", value: name) }
                    if let number = value("BracketFiling"), let registry = URL(string: "https://beian.miit.gov.cn/") {
                        LabeledContent("APP 备案号") { Link(number, destination: registry) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        #if os(iOS)
        .navigationTitle("隐私与数据")
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
#endif

import SwiftUI

/// Readable offline, including before a first connection or a permission request.
struct PublicPrivacy: View {
    @AppStorage(LinkPreviewPolicy.key) private var linkPreviews = false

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
                Toggle("自动获取链接预览", isOn: $linkPreviews)
                    .accessibilityIdentifier("publicLinkPreviews")
            } header: { Text("网页访问") } footer: {
                Text("默认关闭。开启后会访问链接所在网站，获取标题、摘要和封面，在详情中载入网页。关闭后仍可点「预览网页」单次访问，已缓存的内容会保留。")
            }
            Section {
                #if BRACKET_PUBLIC_CN
                if PublicEdition.externalAI {
                    Text("默认在本机处理。「智能服务」可使用你自己的 API Key 直连指定服务商。测试连接只发送固定指令，不发送个人记录。调用费用由服务商收取。")
                    Text("同意启用后，主动整理时，会按需发送记录片段，可能包含分类名、链接及附件名。不会向模型服务商发送录音或附件文件，也不会在后台自动提交新笔记或生成日记。")
                    Text("密钥只保存在本机钥匙串。切回本机智能会停止调用并保留密钥，删除连接会同时移除密钥。已发送的内容按服务商的规则处理。")
                } else {
                    Text("分类建议、查找和统计在本机完成。此版本不会把记录或录音发给第三方 AI 服务。")
                }
                #else
                Text("默认使用本机智能。连接 API 后，智能分类和提取任务会按设置发送记录片段及相关分类名。开启自动生成标题或优化转写后，新笔记或转写文字也会按需发送给服务商。")
                Text("密钥保存在本机钥匙串。在「智能服务」中可切回本机智能或删除连接。已发送的内容由服务商按其规则处理。")
                #if os(iOS)
                Text("全天记录默认在本机转写。单独同意实时校正或高精度转写后，才会发送语音片段给 DeepSeek。高精度模式在后台也会上传，可在「Apple Watch」或「智能服务」切回本机。")
                #elseif !NEVEN_STANDALONE
                Text("在「连接器」中管理飞书、微信和日历来源。只有另外同意使用外部模型整理日记后，才会将所选来源的相关文字发给模型服务商。可在「应用访问」中查看和撤销外部应用的访问权限。")
                #endif
                #endif
                #if os(iOS)
                Text("手表离线录音先保存在表上，重连后交给配对的 iPhone 转写。单次录音成功存入文字后清理临时音频，转写失败可在「设置 → Apple Watch」查看和处理。")
                Text("全天记录需手动开启，可能在后台持续录音。录到他人前请先取得同意。不需要时请在手表上停止。")
                #else
                Text("开启剪贴板历史后，复制内容保存在本机。可在「设置 → Mac」中关闭，也可以在历史面板删除已收集的内容。")
                #endif
            } header: { Text("智能整理与收集") }
            Section {
                #if os(iOS)
                Text("按需使用麦克风、相机、照片、位置和日历。启用地点停留会处理大致地点与时间。轻点背面会根据设置读取最近截图或剪贴板。可在系统设置中撤回权限。")
                #else
                Text("照片和日历用于日记回顾。划词、截屏和录屏按需使用系统权限，可在「系统设置 → 隐私与安全性」中撤回。")
                #endif
                Text("可在应用内删除不再需要的记录。需要同步删除时，请保持 iCloud 同步开启，等待其他设备收到变更。清空回收站前请确认内容无需找回。")
            } header: { Text("权限与删除") }
            if let email = value("BracketSupportEmail"), let url = URL(string: "mailto:" + email) {
                Section {
                    Link(email, destination: url)
                    if let name = value("BracketOperator") { LabeledContent("开发者", value: name) }
                } header: { Text("联系与反馈") } footer: {
                    Text("反馈时请勿附上私人记录、密码或 API Key。")
                }
            }
            if let policy = link("BracketPrivacyURL"), let support = link("BracketSupportURL") {
                Section {
                    Link("隐私政策", destination: policy)
                    Link("联系开发者", destination: support)
                    if value("BracketSupportEmail") == nil, let name = value("BracketOperator") {
                        LabeledContent("开发者", value: name)
                    }
                    if let number = value("BracketFiling"), let registry = URL(string: "https://beian.miit.gov.cn/") {
                        LabeledContent("APP 备案号") { Link(number, destination: registry) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        #if os(iOS)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.canvas)
        .tint(PhonePalette.accent)
        .navigationTitle("隐私与数据")
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

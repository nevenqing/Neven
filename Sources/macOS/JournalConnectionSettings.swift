import SwiftUI

/// Connection details are independent of the sources selected for daily runs.
@MainActor
struct JournalConnectionSettings: View {
    @ObservedObject private var database = WeChatJournalDatabaseSettings.shared
    @AppStorage(WeChatJournalSchedule.documentKey) private var feishuDocument = ""
    @State private var folder: URL?
    @State private var sourceLabel = ""

    var body: some View {
        Form {
            Section("微信来源") {
                LabeledContent("当前来源", value: sourceLabel)
                    .accessibilityIdentifier("activeWeChatJournalSource")
                HStack {
                    Button(folder == nil ? "选择导出文件夹…" : "更换导出文件夹…") {
                        if WeChatJournalSource.chooseFolder() { folderChanged() }
                    }
                    .accessibilityIdentifier("chooseWeChatJournalExport")
                    if folder != nil {
                        Button("移除") {
                            WeChatJournalSource.clearFolder()
                            folderChanged()
                        }.help("仅取消使用此导出文件夹，保留原文件")
                    }
                }
                DisclosureGroup("其他数据库") {
                    if let name = database.sourceName {
                        Text(name).lineLimit(2).truncationMode(.middle)
                    }
                    HStack {
                        Button(database.sourceName == nil ? "选择数据库…" : "更换数据库…") {
                            if database.chooseSource() { refresh() }
                        }
                        .accessibilityIdentifier("chooseWeChatJournalDatabase")
                        if database.sourceName != nil {
                            Button("移除数据库") {
                                if database.forgetSource() { refresh() }
                            }
                        }
                    }
                    if !database.status.isEmpty {
                        Text(database.status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                TextField("日记文档", text: $feishuDocument, prompt: Text("飞书文档链接（可选）"))
                    .accessibilityIdentifier("journalFeishuDocument")
            } header: {
                Text("飞书来源")
            } footer: {
                Text("选用飞书时，优先读取日记文档。未填写或文档缺少当天内容时，通过已登录的飞书账号读取本人发送、提及我的消息和日程。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        folder = WeChatJournalSource.customFolderURL
        sourceLabel = WeChatJournalSource.currentSourceLabel
    }

    private func folderChanged() {
        refresh()
        WeChatJournalSchedule.shared.exportFolderDidChange()
    }
}

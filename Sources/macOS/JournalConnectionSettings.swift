import SwiftUI

/// Connection details are independent of the sources selected for daily runs.
@MainActor
struct JournalConnectionSettings: View {
    @ObservedObject private var database = WeChatJournalDatabaseSettings.shared
    @AppStorage(WeChatJournalSchedule.documentKey) private var feishuDocument = ""
    @State private var hasFolder = false
    @State private var sourceLabel = ""
    @State private var sourceRevision = 0
    private let onCheck: (WeChatJournalSchedule.Sources, Bool?) -> Void

    init(onCheck: @escaping (WeChatJournalSchedule.Sources, Bool?) -> Void = { _, _ in }) {
        self.onCheck = onCheck
    }

    var body: some View {
        if WorkspaceConfiguration.current.localJournalSourcesEnabled {
            connections
        } else {
            Text("此版本仅使用本机随手记内容生成日记。").foregroundStyle(.secondary)
        }
    }

    private var connections: some View {
        Form {
            Section {
                LabeledContent("当前来源", value: sourceLabel)
                    .accessibilityIdentifier("activeWeChatJournalSource")
                HStack {
                    Button(hasFolder ? "更换导出文件夹…" : "选择导出文件夹…") {
                        if WeChatJournalSource.chooseFolder() { folderChanged() }
                    }
                    .accessibilityIdentifier("chooseWeChatJournalExport")
                    if hasFolder {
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
                            if database.chooseSource() { sourceChanged() }
                        }
                        .accessibilityIdentifier("chooseWeChatJournalDatabase")
                        if database.sourceName != nil {
                            Button("移除数据库") {
                                if database.forgetSource() { sourceChanged() }
                            }
                        }
                    }
                    if !database.status.isEmpty {
                        Text(database.status).font(.caption).foregroundStyle(.secondary)
                    }
                }
                YesterdayCheck(source: "微信", read: JournalSourceProbe.wechat) { onCheck(.wechat, $0) }
                    .id(sourceRevision)
            } header: {
                Text("微信来源")
            } footer: {
                Text("Neven 不接管微信或自动导出聊天。请持续更新本机快照或按日期存放的导出文件，也可选择已获授权的数据库。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                TextField("日记文档", text: $feishuDocument, prompt: Text("飞书文档链接（可选）"))
                    .accessibilityIdentifier("journalFeishuDocument")
                    .onChange(of: feishuDocument) { _, _ in onCheck(.feishu, nil) }
                YesterdayCheck(source: "飞书", read: { date in
                    try await JournalSourceProbe.feishu(date, document: feishuDocument)
                }) { onCheck(.feishu, $0) }
                .id(feishuDocument)
            } header: {
                Text("飞书来源")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("安装 lark-cli 并授权飞书账号。优先读取文档，未填写或未读到当天内容时，检查本人发送、提及我的消息和日程。")
                    Link("查看飞书安装与授权说明 ↗", destination: URL(string: "https://github.com/larksuite/cli/blob/main/README.zh.md")!)
                }
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        hasFolder = WeChatJournalSource.hasExportFolder
        sourceLabel = WeChatJournalSource.currentSourceLabel
        sourceRevision += 1
    }

    private func sourceChanged() {
        onCheck(.wechat, nil)
        refresh()
    }

    private func folderChanged() {
        sourceChanged()
        WeChatJournalSchedule.shared.exportFolderDidChange()
    }
}

/// Read a single channel on demand, without running the scheduler, a writer
/// or a model. A changed source replaces this view and cancels the old check.
@MainActor
private struct YesterdayCheck: View {
    let source: String
    let read: (Date) async throws -> JournalSourceProbe
    let completed: (Bool) -> Void
    @State private var checking = false
    @State private var result: JournalSourceProbe?

    var body: some View {
        HStack(spacing: 8) {
            if checking {
                ProgressView().controlSize(.small)
                Text("正在检查昨天的\(source)来源…").foregroundStyle(.secondary)
            } else if let result {
                Label(result.detail, systemImage: result.ready ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(result.ready ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("仅读取，不提交给 AI 或写入日记。").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("检查昨天") { checking = true }
                .fixedSize()
                .disabled(checking)
                .accessibilityLabel("检查昨天的\(source)来源")
        }
        .task(id: checking) {
            guard checking, let date = DiaryBrowser.calendar.date(byAdding: .day, value: -1, to: .now) else { return }
            let outcome: JournalSourceProbe
            do {
                outcome = try await read(date)
            } catch {
                outcome = JournalSourceProbe(false, error.localizedDescription)
            }
            guard !Task.isCancelled else { return }
            checking = false
            result = outcome
            completed(outcome.ready)
        }
        .onDisappear { checking = false }
    }
}

struct JournalSourceProbe {
    let ready: Bool
    let detail: String

    init(_ ready: Bool, _ detail: String) {
        self.ready = ready
        self.detail = detail
    }

    static func wechat(_ date: Date) async throws -> Self {
        interpret(try await WeChatJournalSource.load(day: date))
    }

    static func interpret(_ day: WeChatJournalSourceDay) -> Self {
        let count = day.messages.count
        if !day.needsSourceRefresh {
            return Self(true, count == 0 ? "已覆盖昨天，无可读文本。" : "昨天可读 \(count) 条文本。")
        }
        if count > 0 { return Self(false, "已读 \(count) 条，昨天的资料尚不完整。请更新导出。") }
        return Self(false, "未找到覆盖昨天的资料，请检查来源或更新导出。")
    }

    static func feishu(_ date: Date, document: String) async throws -> Self {
        let day = await WeChatJournalStore.dayKey(for: date)
        let value = document.trimmingCharacters(in: .whitespacesAndNewlines)
        var fallback = ""
        if !value.isEmpty {
            guard let url = URL(string: value), JournalInput.validFeishuURL(url),
                  url.path.range(of: #"^/(docx|wiki)/[a-zA-Z0-9_-]+/?$"#, options: .regularExpression) != nil else {
                return Self(false, "请填写有效的飞书 docx 或 wiki 链接，或清空后检查消息和日程。")
            }
            do {
                let markdown = try await FeishuAccountChatClient.journalMarkdown(at: url)
                try Task.checkCancellation()
                let entries = try? JournalInput.feishu(markdown, day: day, document: url).items
                if let entries, !entries.isEmpty { return Self(true, "昨天的文档可读，共 \(entries.count) 条。") }
                fallback = "文档无昨日条目。"
            } catch {
                try Task.checkCancellation()
                fallback = "文档读取失败。"
            }
        }
        guard FeishuAccountChatClient.findExecutable() != nil else { throw FeishuFailure.accountToolMissing }
        let source = try await FeishuDailySource.read(day: day)
        let schedules = source.rows.filter(\.isSchedule).count
        return Self(true, fallback + "昨天可读 \(source.rows.count - schedules) 条消息、\(schedules) 项日程。")
    }
}

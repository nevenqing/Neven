import SwiftUI

/// Connection details are independent of the sources selected for daily runs.
@MainActor
struct JournalConnectionSettings: View {
    @ObservedObject private var database = WeChatJournalDatabaseSettings.shared
    @AppStorage(WeChatJournalSchedule.documentKey) private var feishuDocument = ""
    @ObservedObject private var flight = FeishuConnection.shared
    @State private var showingExportSetup = false
    @State private var proposedRoot: URL?
    @State private var confirmingStop = false
    @State private var subscribed = false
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
            Text("此版本仅使用本机记录生成日记。").foregroundStyle(.secondary)
        }
    }

    private var connections: some View {
        Form {
            Section {
                FeishuConnectRow(document: $feishuDocument) { onCheck(.feishu, nil) }
                if flight.mode == .native || (flight.mode == .legacy && FeishuAccountChatClient.findExecutable() != nil) {
                    YesterdayCheck(source: "飞书", read: { date in
                        try await JournalSourceProbe.feishu(date, document: feishuDocument)
                    }) { onCheck(.feishu, $0) }
                    .id(feishuDocument + flight.mode.rawValue)
                }
            } header: {
                Text("飞书来源")
            } footer: {
                Text("读取我发送的消息、提及我的消息和日程。填写文档后会优先读取日记文档。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("当前来源", value: sourceLabel)
                    .accessibilityIdentifier("activeWeChatJournalSource")
                HStack {
                    Button(subscribed ? "管理连接…" : "连接微信来源…") {
                        proposedRoot = nil
                        showingExportSetup = true
                    }
                        .accessibilityIdentifier("connectDailyWeChatExport")
                    if subscribed {
                        Button("断开…") { confirmingStop = true }
                    }
                }
                .sheet(isPresented: $showingExportSetup) {
                    WeChatExportSetup(proposedRoot: proposedRoot) {
                        refresh()
                        onCheck(.wechat, (try? WeChatSubscription.load(from: .standard))?.unresolvedGroups != true)
                    }
                }
                .confirmationDialog("停止读取微信来源？", isPresented: $confirmingStop, titleVisibility: .visible) {
                    Button("断开微信日记", role: .destructive) {
                        WeChatJournalSchedule.shared.disconnectWeChat()
                        sourceChanged()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("停止自动读取微信，保留已生成的日记、原文件和飞书计划。")
                }
                if !subscribed {
                    DisclosureGroup("其他来源") {
                        HStack {
                            Button(hasFolder ? "更换导出文件夹…" : "选择其他格式…") {
                                let changed = WeChatJournalSource.chooseFolder { root in
                                    proposedRoot = root
                                    showingExportSetup = true
                                }
                                if changed { folderChanged() }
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
                    }
                }
                YesterdayCheck(source: "微信", read: JournalSourceProbe.wechat) { onCheck(.wechat, $0) }
                    .id(sourceRevision)
            } header: {
                Text("微信来源")
            } footer: {
                Text("自动识别 vchat 已发布的快照或按日导出。确认后每天读取新数据，来源尚未更新时会自动重试。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        subscribed = WeChatSubscription.hasBinding(in: .standard)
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
        if day.unresolvedGroups { return Self(false, "部分群聊无法确认本人发言，已跳过。其他记录仍可整理。") }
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
        let source = try await FeishuDailySource.read(day: day)
        let schedules = source.rows.filter(\.isSchedule).count
        return Self(true, fallback + "昨天可读 \(source.rows.count - schedules) 条消息、\(schedules) 项日程。")
    }
}

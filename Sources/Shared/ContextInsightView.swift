import SwiftUI

struct ContextInsightView: View {
    let request: ContextInsightRequest
    let sync: CaptureFolderSync
    @ObservedObject var store: CaptureStore
    var onReturnToList: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var analysis: InsightAnalysis?
    @State private var summary: String?
    @State private var summaryService: String?
    @State private var summaryFailed = false
    @State private var synthesizing = false
    @State private var eyeCompletion: String?
    @State private var plan = FilingBoardPlan()
    @State private var confirming = false
    @State private var expandedTrash = false
    @State private var message: String?
    @State private var finished = false
    @State private var error: String?
    @State private var sources: InsightSourceList?
    @State private var organizationJob: Task<ModelOrganization.Preview, Error>?
    @State private var organizationStatus: String?
    @State private var taskSuggestions = [Int: [FilingTask]]()
    @State private var dateSuggestions = [Int: FilingDate]()
    private var showingBoard: Bool {
        request.mode == .organize && !finished && organizationJob == nil && analysis?.input.entries.isEmpty == false
    }

    private var receipt: FilingReceipt? {
        guard request.mode == .organize, let category = request.category else { return nil }
        return store.filingReceipts[category]
    }
    private var canvas: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        request.mode == .organize ? SuishouTheme.sidebar : Color(nsColor: .windowBackgroundColor)
        #endif
    }
    private var surface: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AIEyes(size: 22, thinking: analysis == nil || synthesizing || organizationJob != nil, completion: eyeCompletion)
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.mode.rawValue).font(.headline)
                    if showingBoard {
                        #if os(macOS)
                        Text("拖动记录调整分类，点按查看原文").font(.subheadline).foregroundStyle(.secondary)
                        #else
                        Text("长按记录拖动，轻点查看原文").font(.footnote).foregroundStyle(.secondary)
                        #endif
                    } else {
                        Text(request.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                if showingBoard {
                    if let receipt {
                        Button { undo(receipt) } label: { NevenActionIcon.undo.label("撤销上次") }
                            .buttonStyle(.borderless).controlSize(.large)
                    }
                } else {
                    Button { dismiss() } label: {
                        NevenActionIcon.close.image().foregroundStyle(.secondary)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭")
                }
            }.padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            if showingBoard, let analysis, let category = request.category {
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.top, 8)
                }
                FilingBoardView(preview: request.id, entries: analysis.input.entries.filter {
                    !plan.isMarkedForDeletion($0.id)
                }, plan: $plan, draft: {
                    try sync.draftFilingTopic($0, in: category, pending: plan.additions)
                }, open: { entry in
                    var entries = [entry]
                    if let choice = analysis.output.choices.first(where: { $0.entry == entry.id }),
                       analysis.input.entries.indices.contains(choice.duplicate) {
                        entries.append(analysis.input.entries[choice.duplicate])
                    }
                    sources = InsightSourceList(title: entries.count == 1 ? "查看原文" : "查看原文 · 下方为对照记录", entries: entries)
                })
            } else if let analysis {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if let receipt {
                            HStack {
                                Text("已处理 \(receipt.count) 条").font(.subheadline)
                                Spacer()
                                Button { undo(receipt) } label: { NevenActionIcon.undo.label("一键撤销") }
                                    .buttonStyle(.borderless).controlSize(.large)
                            }.padding(14).background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
                        }
                        if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
                        if finished {
                            Button("返回列表") { dismiss(); onReturnToList?() }.buttonStyle(.borderedProminent)
                        } else if analysis.input.entries.isEmpty {
                            VStack(spacing: 12) {
                                (request.mode == .organize ? NevenActionIcon.tray : .documentSearch).image(34)
                                Text(request.mode == .organize ? "这里还没有内容" : "当前范围内没有可分析的记录")
                            }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 60)
                        } else if let organizationJob {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text(organizationStatus ?? "正在整理…").font(.subheadline)
                                Spacer()
                                Button("先用本机结果") { organizationJob.cancel() }.buttonStyle(.borderless)
                            }.padding(.vertical, 14)
                        } else {
                            report(analysis)
                        }
                    }.padding(18)
                }
            } else {
                ProgressView("正在分析当前列表…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal, 18).padding(.vertical, 8)
            }
            if showingBoard, let analysis {
                Divider()
                if plan.trashCount > 0 {
                    pendingTrash(analysis.input.entries.filter { plan.isMarkedForDeletion($0.id) })
                }
                HStack {
                    Button("取消") { dismiss() }
                        .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                        .foregroundStyle(.secondary).frame(minHeight: NevenActionIcon.target)
                    Spacer()
                    if plan.trashCount > 0, plan.changeCount > plan.trashCount {
                        Text(otherChanges).font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    Button(plan.filingOnly ? "确认分类（\(plan.changeCount)）" : "确认处理（\(plan.changeCount)）") {
                        if plan.filingOnly { apply(analysis) } else { confirming = true }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(plan.changeCount == 0)
                    .accessibilityIdentifier("filingConfirm")
                }.padding(.horizontal, 20).padding(.vertical, 12)
                .alert("确认整理这批记录？", isPresented: $confirming) {
                    Button("执行 \(plan.changeCount) 项", role: plan.trashCount > 0 ? .destructive : nil) { apply(analysis) }
                    Button("取消", role: .cancel) {}
                } message: { Text(confirmationText) }
            }
        }
        .background(canvas)
        #if os(macOS)
        .frame(width: request.mode == .organize ? 780 : 500, height: request.mode == .organize ? 570 : 550)
        .tint(SuishouTheme.accent)
        #else
        .presentationDetents([.large])
        #if NEVEN_PHONE || PHONE_INBOX_SNAPSHOTS
        .tint(PhonePalette.accent)
        #endif
        #endif
        .sheet(item: $sources) { list in
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(list.title).font(.headline).lineLimit(2)
                    Spacer()
                    Button("完成") { sources = nil }.keyboardShortcut(.cancelAction)
                }.padding(18)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(list.entries) { entry in
                            sourceMetadata(entry).font(.caption)
                            if let record = analysis?.records[entry.id] {
                                let text = sourceText(record)
                                if record.category == .task || !text.hasPrefix(entry.title) {
                                    Text(record.category == .task ? record.taskDisplayTitle : entry.title)
                                        .font(.headline).textSelection(.enabled)
                                }
                                if !text.isEmpty { Text(text).textSelection(.enabled) }
                                if let attachment = record.attachment {
                                    NevenActionIcon.attachment.label(attachment.title).font(.subheadline).foregroundStyle(.secondary)
                                }
                                if let link = record.link, ["http","https"].contains(link.scheme?.lowercased() ?? "") {
                                    Link("打开原网页", destination: link)
                                }
                            } else {
                                Text(entry.title + entry.body).textSelection(.enabled)
                            }
                            Divider()
                        }
                        if showingBoard, let entry = list.entries.first {
                            filingOptions(entry.id)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showingBoard, let entry = list.entries.first {
                    VStack(spacing: 0) {
                        Divider()
                        deletionControl(entry, comparison: list.entries.count > 1)
                    }
                }
            }
            #if os(macOS)
            .frame(width: 450, height: 430)
            #endif
        }
        .task(id: request.id) { await load() }
    }

    private func sourceText(_ record: Capture) -> String {
        if record.category == .task { return record.taskMarkdown ?? "" }
        if record.category == .idea { return record.unifiedNoteText }
        var seen = Set<String>()
        return [record.text, record.collectionNote, record.noteMarkdown].compactMap { $0 }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n")
    }

    private func load() async {
        guard analysis == nil else { return }
        // A journal recap may span days outside the automation grant.
        // Never use the workspace authorization for journal material.
        let connection = request.category == nil ? nil : CaptureModelPreferences.config
        let service = request.category == nil || connection?.approvalID == nil ? nil : connection
        let catalog = sync.insightCatalog
        let examples = request.mode == .organize ? store.records : []
        let input = request
        #if NEVEN_PHONE
        let progress = PhoneLiveSession(.insights)
        let count = request.records.count
        let label = request.mode == .organize ? "正在整理 \(count) 条内容" :
                    request.category == nil ? "正在回顾日记" : "正在分析 \(count) 条内容"
        progress.beginWork(label)
        defer { progress.cancel() }
        #endif
        let (local, voiceTasks, dates) = await Task.detached(priority: .userInitiated) {
            let result = InsightAnalysis.build(input, catalog: catalog, examples: examples)
            var phrases = [Int: [FilingTask]]()
            var dates = [Int: FilingDate]()
            if input.mode == .organize {
                for choice in result.output.choices where choice.duplicate < 0 && !choice.isSample {
                    guard let record = result.records[choice.entry] else { continue }
                    if let proposed = FilingDate(record) { dates[choice.entry] = proposed }
                    let tasks = ModelOrganization.voiceTasks(record)
                    if !tasks.isEmpty { phrases[choice.entry] = tasks }
                }
            }
            return (result, phrases, dates)
        }.value
        guard !Task.isCancelled else { return }
        let result = await organize(local, using: connection)
        guard !Task.isCancelled, !finished else { return }
        dateSuggestions = dates
        for (index, tasks) in voiceTasks where taskSuggestions[index] == nil && !result.output.choices[index].isSample {
            let fresh = tasks.filter { !store.hasProcessed($0.nextID(deleted: store.wasDeleted)) }
            if !fresh.isEmpty { taskSuggestions[index] = fresh }
        }
        if request.mode == .organize, let category = request.category {
            let items = catalog.sections[category.rawValue]?.flatMap(\.items) ?? []
            plan = FilingBoardPlan(result, items: items)
        }
        analysis = result
        if let prompt = InsightSynthesis.prompt(result) {
            synthesizing = true
            if let service, service == CaptureModelPreferences.workspaceConfig {
                do {
                    let text = try await CaptureModelService.complete(service, system: InsightSynthesis.instructions, prompt: prompt)
                    guard !Task.isCancelled else { return }
                    if service == CaptureModelPreferences.workspaceConfig {
                        summary = text
                        summaryService = service.recipientName
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    summaryFailed = true
                }
            }
            if summary == nil { summary = await InsightSynthesis.localSummary(prompt) }
            guard !Task.isCancelled else { return }
            synthesizing = false
        }
        if !Task.isCancelled && !result.input.entries.isEmpty { eyeCompletion = request.id.uuidString }
        #if NEVEN_PHONE
        if !Task.isCancelled {
            let count = plan.decisions.count
            progress.finish(request.mode == .organize ? "有 \(count) 条建议待查看" : "分析已就绪")
        }
        #endif
    }

    private func organize(_ local: InsightAnalysis, using connection: CaptureModelConfig?) async -> InsightAnalysis {
        guard local.input.mode == .organize, !local.input.entries.isEmpty,
              let config = connection, config == CaptureModelPreferences.config else { return local }
        let classify = CaptureModelPreferences.classify
        let extract = CaptureModelPreferences.extract
        guard (classify && !local.input.topics.isEmpty) || (extract && request.category != .task) else { return local }
        let name = config.recipientName
        organizationStatus = "\(name) 正在整理…"
        let job = Task {
            try await ModelOrganization.preview(local, classify: classify, extract: extract) { system, prompt in
                guard config == CaptureModelPreferences.config, classify == CaptureModelPreferences.classify,
                      extract == CaptureModelPreferences.extract else { throw CaptureModelService.Failure.changed }
                return try await CaptureModelService.complete(config, system: system, prompt: prompt, jsonObject: true)
            }
        }
        organizationJob = job
        analysis = local
        defer { organizationJob = nil }
        do {
            let result = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            guard !Task.isCancelled, !job.isCancelled, result.count > 0, !finished,
                  config == CaptureModelPreferences.config, classify == CaptureModelPreferences.classify,
                  extract == CaptureModelPreferences.extract else { organizationStatus = nil; return local }
            for (id, tasks) in result.tasks {
                let fresh = tasks.filter { !store.hasProcessed($0.nextID(deleted: store.wasDeleted)) }
                if !fresh.isEmpty { taskSuggestions[id] = fresh }
            }
            organizationStatus = "\(name) 已分析 \(result.count) 条"
            return result.analysis
        } catch {
            organizationStatus = nil
            if !job.isCancelled && !Task.isCancelled {
                let detail = (error as? CaptureModelService.Failure)?.errorDescription ?? "未能验证整理结果。"
                message = "\(name) · " + detail + "已使用本机建议。"
            }
            return local
        }
    }

    @ViewBuilder private func report(_ result: InsightAnalysis) -> some View {
        Text("已分析 \(result.input.entries.count) 条 · " + (request.mode == .priority ? "仅建议，不修改任务" : "按当前范围提取要点"))
            .font(.footnote).foregroundStyle(.secondary)
        if let summary, !summary.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text((summaryService ?? "本机智能") + " · 摘要").font(.caption).foregroundStyle(Color.accentColor)
                AIResponseMarkdown(summary).equatable()
            }.frame(maxWidth: .infinity, alignment: .leading).padding(15)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
        } else if synthesizing {
            ProgressView("正在生成摘要…").controlSize(.small)
        }
        ForEach(Array(result.output.sections.enumerated()), id: \.offset) { index, section in
            let references = section.references.compactMap { id in
                result.input.entries.indices.contains(id) ? result.input.entries[id] : nil
            }
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    if request.mode == .priority {
                        Text(String(index + 1)).font(.headline.monospacedDigit()).foregroundStyle(Color.accentColor)
                    }
                    Text(section.heading).font(.headline).textSelection(.enabled)
                }
                Text(section.detail).font(.body).lineSpacing(4).textSelection(.enabled)
                if !references.isEmpty {
                    Button {
                        sources = InsightSourceList(title: section.heading, entries: references)
                    } label: {
                        NevenActionIcon.documentSearch.label("查看 \(references.count) 条依据").font(.footnote)
                    }.buttonStyle(.borderless)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(15).background(surface, in: RoundedRectangle(cornerRadius: 14))
        }
        if !synthesizing {
            if let summaryService {
                Text("仅向 \(summaryService) 发送了本机提取的摘要片段。").font(.caption).foregroundStyle(.secondary)
            } else {
                NevenActionIcon.lock.label(summaryFailed ? "API 摘要未完成，已显示本机分析。" : "本机分析 · 根据原文和日期提取")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // Optional operations are only available after opening the original.
    // Never infer a conversion, deletion or date from a drop on a folder.
    @ViewBuilder private func filingOptions(_ index: Int) -> some View {
        let picked = plan.decisions[index]
        HStack {
            Text("移至").foregroundStyle(.secondary)
            Spacer()
            Menu {
                Button("待分类") { plan.move(index, to: nil); sources = nil }
                ForEach(plan.folders) { folder in
                    Button(folder.name) { plan.move(index, to: .topic(folder.id)); sources = nil }
                }
            } label: { Text(destination(picked)) }
                .fixedSize(horizontal: false, vertical: true)
        }.frame(minHeight: NevenActionIcon.target)
        if let proposal = dateSuggestions[index] {
            Button { plan.toggleDate(index) } label: {
                (plan.selectedDates.contains(index) ? NevenActionIcon.boxChecked : .boxEmpty)
                    .label("设置日期 · " + Capture.exactDeadlineLabel(for: proposal.date) + proposal.precision.suffix(for: proposal.date))
                    .font(.subheadline).foregroundStyle(RecordTimeColor.deadline(proposal.date))
                    .frame(minHeight: 34)
            }.buttonStyle(.borderless)
                .accessibilityAddTraits(plan.selectedDates.contains(index) ? .isSelected : [])
        }
        if let tasks = taskSuggestions[index], picked != .task {
            Text("提取待办 · 保留原文").font(.caption).foregroundStyle(.secondary)
            ForEach(tasks) { task in extractionRow(task) }
        }
        if request.category != .task {
            Button(picked == .task ? "取消转为任务" : "转为任务") {
                plan.move(index, to: picked == .task ? nil : .task)
                sources = nil
            }.buttonStyle(.borderless).frame(minHeight: NevenActionIcon.target)
        }
    }

    @ViewBuilder private func deletionControl(_ entry: InsightEntry, comparison: Bool) -> some View {
        if plan.isKeptForDuplicate(entry.id) {
            Text("另一条相同记录已标记删除。请先撤回，保留其中一条。")
                .font(.footnote).foregroundStyle(.secondary).padding(16)
        } else {
            HStack(spacing: 10) {
                Button(role: .destructive) {
                    plan.toggleTrash(entry.id)
                    sources = nil
                } label: {
                    NevenActionIcon.trash.label(comparison ? "删除上方记录" : "删除此条")
                        .foregroundStyle(.red)
                        .frame(minHeight: NevenActionIcon.target).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("filingMarkTrash")
                Spacer(minLength: 0)
                Text("确认后移至最近删除").font(.footnote).foregroundStyle(.secondary)
            }.padding(.horizontal, 18).padding(.vertical, 8)
        }
    }

    // Keep the pending deletion and its undo within reach even on a long board.
    private func pendingTrash(_ rows: [InsightEntry]) -> some View {
        VStack(spacing: 0) {
            if rows.count == 1, let entry = rows.first {
                restoreRow(entry, showLabel: true)
            } else {
                DisclosureGroup(isExpanded: $expandedTrash) {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(rows) { entry in restoreRow(entry, showLabel: false) }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: CGFloat(min(3, rows.count)) * NevenActionIcon.target)
                } label: {
                    NevenActionIcon.trash.label("待删除 \(rows.count) 条")
                        .foregroundStyle(.red).frame(minHeight: NevenActionIcon.target)
                }
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 18).padding(.vertical, 4)
        .background(Color.red.opacity(0.05))
    }

    private func restoreRow(_ entry: InsightEntry, showLabel: Bool) -> some View {
        HStack(spacing: 10) {
            if showLabel {
                NevenActionIcon.trash.label("待删除").foregroundStyle(.red).fixedSize()
            }
            Text(entry.title).lineLimit(1).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { plan.toggleTrash(entry.id) } label: {
                Text("撤回").fixedSize()
                    .frame(minWidth: NevenActionIcon.target, minHeight: NevenActionIcon.target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("撤回删除 " + entry.title)
            .accessibilityIdentifier("filingRestore-\(entry.id)")
        }
    }

    private var otherChanges: String {
        let count = plan.changeCount - plan.trashCount
        let label = plan.selectedTasks.isEmpty && plan.selectedDates.isEmpty && plan.conversionCount == 0
            ? "归类 \(count) 条" : "其他 \(count) 项"
        return label + " · 删除 \(plan.trashCount) 条"
    }

    private func sourceMetadata(_ entry: InsightEntry) -> Text {
        let info = [entry.day, entry.topic].filter { !$0.isEmpty }.joined(separator: " · ")
        let color = analysis?.records[entry.id]?.deadlineColor() ?? RecordTimeColor.metadata
        let separator = info.isEmpty || entry.due.isEmpty ? "" : " · "
        return Text("\(Text(info + separator).foregroundStyle(RecordTimeColor.metadata))\(Text(entry.due).foregroundStyle(color))")
    }

    private func extractionRow(_ task: FilingTask) -> some View {
        let selected = plan.selectedTasks.contains(task)
        return Button {
            plan.toggle(task)
        } label: {
            HStack(spacing: 8) {
                (selected ? NevenActionIcon.boxChecked : .boxEmpty).image(NevenActionIcon.menuSide)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    if let date = task.due {
                        Text(Capture.deadlineLabel(for: date) + (task.precision?.suffix(for: date) ?? ""))
                            .font(.caption).foregroundStyle(RecordTimeColor.deadline(date))
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityValue(selected ? "已选择" : "未选择")
            .accessibilityHint("另建任务，保留原文")
    }

    private func destination(_ action: FilingDecision?) -> String {
        switch action {
        case .topic(let key): return plan.folders.first(where: { $0.id == key })?.name ?? "选择分类"
        case .task: return "转为任务"
        case .trash: return "移至最近删除"
        case nil: return "待分类"
        }
    }

    private var confirmationText: String {
        let converted = plan.conversionCount
        let counts = [(plan.decisions.count - converted - plan.trashCount, "归类"), (converted, "转为任务"),
                      (plan.selectedDates.count, "设置日期"), (plan.selectedTasks.count, "保留原文并新建任务"),
                      (plan.trashCount, "移至最近删除")]
        return counts.filter { $0.0 > 0 }.map { "\($0.1) \($0.0) 条" }.joined(separator: "，") + "。可在本设备撤销最近一批。"
    }

    private func apply(_ result: InsightAnalysis) {
        guard let category = request.category, !finished else { return }
        let snapshot = Dictionary(uniqueKeysWithValues: result.records.values.map { ($0.id, $0) })
        var actions = [UUID: FilingDecision]()
        for (id, action) in plan.decisions {
            guard let record = result.records[id] else { return }
            actions[record.id] = action
        }
        let catalog = sync.insightCatalog
        for action in actions.values {
            if case .topic(let key) = action, let i = result.targets.firstIndex(of: key) {
                let current = catalog.sections[category.rawValue]?.flatMap(\.items).first { $0.id == key }
                guard let current, result.input.topics[i].name == current.name || result.input.topics[i].name.hasSuffix(" / " + current.name) else {
                    error = "分类已变更，请关闭后重新预览。"
                    return
                }
            }
        }
        var dates = [UUID: FilingDate]()
        for index in plan.selectedDates {
            guard let record = result.records[index], let proposed = dateSuggestions[index] else { return }
            dates[record.id] = proposed
        }
        do {
            try sync.fileBoard(actions, category: category, preview: snapshot, additions: plan.additions,
                               tasks: Array(plan.selectedTasks), dates: dates)
        } catch {
            self.error = error.localizedDescription
            return
        }
        finished = true
        error = sync.publishFiling() ? nil : "已在本机保存，分类索引将在同步时重试。"
        if error == nil { eyeCompletion = UUID().uuidString }
        message = "退出应用前，可在「待分类」的「智能分类」中撤销最近一批。"
    }

    private func undo(_ receipt: FilingReceipt) {
        organizationJob?.cancel()
        guard store.undoFiling(receipt, catalog: sync.insightCatalog) else {
            error = store.errorMessage ?? "这批记录已变更，无法撤销。"
            store.clearError()
            return
        }
        error = sync.publishFiling() ? nil : "已在本机撤销，分类索引将在同步时重试。"
        message = "已撤销，原记录已恢复。"
        finished = true
    }
}

private struct InsightSourceList: Identifiable {
    let id = UUID()
    let title: String
    let entries: [InsightEntry]
}

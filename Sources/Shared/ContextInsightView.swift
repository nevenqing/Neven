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
    @State private var suggestions = [Int: FilingDecision]()
    @State private var checked = Set<Int>()
    @State private var confirming = false
    @State private var message: String?
    @State private var finished = false
    @State private var error: String?
    @State private var sources: InsightSourceList?
    @State private var recommended = [Int: FilingDecision]()
    @State private var organizationJob: Task<ModelOrganization.Preview, Error>?
    @State private var organizationStatus: String?
    @State private var taskSuggestions = [Int: [FilingTask]]()
    @State private var selectedTasks = Set<FilingTask>()
    @State private var dateSuggestions = [Int: FilingDate]()
    @State private var selectedDates = Set<Int>()
    private var changeCount: Int { checked.union(selectedDates).count + selectedTasks.count }

    private var receipt: FilingReceipt? {
        guard request.mode == .organize, let category = request.category else { return nil }
        return store.filingReceipts[category]
    }
    private var canvas: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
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
                    Text(request.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button { dismiss() } label: {
                    NevenActionIcon.close.image().foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭")
            }.padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            if let analysis {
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
                        } else if request.mode == .organize {
                            preview(analysis)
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
            if request.mode == .organize, let analysis, !finished, !analysis.input.entries.isEmpty, organizationJob == nil {
                Divider()
                HStack {
                    if changeCount > 0 {
                        Button("清空选择") { checked.removeAll(); selectedTasks.removeAll(); selectedDates.removeAll() }.buttonStyle(.borderless)
                    } else if !defaults(analysis).isEmpty {
                        Button("选中推荐") {
                            checked = defaults(analysis)
                            for id in checked { suggestions[id] = recommended[id] }
                        }.buttonStyle(.borderless)
                    } else {
                        Text("逐条选择处理方式").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("确认应用 \(changeCount) 条") {
                        if trashCount > 0 || checked.contains(where: { suggestions[$0] == .task }) {
                            confirming = true
                        } else {
                            apply(analysis)
                        }
                    }
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(changeCount == 0)
                }.padding(16)
                .alert("确认整理这批记录？", isPresented: $confirming) {
                    Button("执行 \(changeCount) 项", role: trashCount > 0 ? .destructive : nil) { apply(analysis) }
                    Button("取消", role: .cancel) {}
                } message: { Text(confirmationText) }
            }
        }
        .background(canvas)
        #if os(macOS)
        .frame(width: 500, height: 550)
        #else
        .presentationDetents([.large])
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
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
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
        let connection = CaptureModelPreferences.config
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
        for choice in result.output.choices where choice.duplicate < 0 && !choice.isSample {
            if choice.actionable, request.category != .task, taskSuggestions[choice.entry] == nil {
                suggestions[choice.entry] = .task
            } else if result.targets.indices.contains(choice.topic) {
                suggestions[choice.entry] = .topic(result.targets[choice.topic])
            }
        }
        recommended = suggestions
        checked = defaults(result)
        analysis = result
        if let prompt = InsightSynthesis.prompt(result) {
            synthesizing = true
            if let service, service == CaptureModelPreferences.workspaceConfig {
                do {
                    let text = try await CaptureModelService.complete(service, system: InsightSynthesis.instructions, prompt: prompt)
                    guard !Task.isCancelled else { return }
                    if service == CaptureModelPreferences.workspaceConfig {
                        summary = String(text.prefix(360))
                        summaryService = service.provider.name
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
            let count = suggestions.count + dates.count + taskSuggestions.values.reduce(0) { $0 + $1.count }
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
        let name = config.provider.name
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

    private func defaults(_ result: InsightAnalysis) -> Set<Int> {
        result.preselectedTopics
    }

    @ViewBuilder private func report(_ result: InsightAnalysis) -> some View {
        Text("已分析 \(result.input.entries.count) 条 · " + (request.mode == .priority ? "仅建议，不修改任务" : "按当前范围提取要点"))
            .font(.footnote).foregroundStyle(.secondary)
        if let summary, !summary.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text((summaryService ?? "本机智能") + " · 摘要").font(.caption).foregroundStyle(Color.accentColor)
                Text(summary).lineSpacing(4).textSelection(.enabled)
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

    private func groupKey(_ choice: InsightChoice) -> Int {
        if choice.isSample { return -4 }
        if choice.duplicate >= 0 { return -3 }
        if (choice.actionable && taskSuggestions[choice.entry] == nil) || (choice.topic < 0 && taskSuggestions[choice.entry] != nil) { return -2 }
        return choice.topic
    }

    @ViewBuilder private func preview(_ result: InsightAnalysis) -> some View {
        let groups = Dictionary(grouping: result.output.choices, by: groupKey)
        let keys = result.input.topics.map(\.id) + [-2, -3, -4, -1]
        Text(organizationStatus ?? "本机分析了 \(result.input.entries.count) 条")
            .font(.subheadline).foregroundStyle(.secondary)
        Text(taskSuggestions.isEmpty ? "仅预选高置信度分类，确认后才会移动。" : "仅预选高置信度分类。另建任务需单独勾选，保留原文。")
            .font(.footnote).foregroundStyle(.secondary)
        if result.targets.isEmpty {
            Text("尚无可用分类，可在侧栏添加。").font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(keys, id: \.self) { key in
            if let choices = groups[key] {
                let label = key == -4 ? "疑似测试" : key == -3 ? "可能重复" : key == -2 ? "可能是任务" : key == -1 ? "暂无匹配" : result.input.topics[key].name
                HStack {
                    Text(label).font(.headline)
                    Spacer()
                    Text(String(choices.count)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }.padding(.top, 5)
                ForEach(choices, id: \.entry) { choice in
                    choiceRow(choice, result)
                }
            }
        }
    }

    private func choiceRow(_ choice: InsightChoice, _ result: InsightAnalysis) -> some View {
        let index = choice.entry
        let entry = result.input.entries[index]
        let duplicate = result.records[choice.duplicate]
        let exact = duplicate.map { other in result.records[index]?.sameFilingContent(as: other) == true } ?? false
        let picked = suggestions[index]
        return HStack(alignment: .top, spacing: 8) {
            Button {
                if !checked.insert(index).inserted { checked.remove(index) }
            } label: {
                (checked.contains(index) ? NevenActionIcon.checked : .empty)
                    .control(target: 44)
                    .foregroundStyle(checked.contains(index) ? Color.accentColor : Color.secondary)
            }.buttonStyle(.plain).disabled(picked == nil)
                .accessibilityLabel((checked.contains(index) ? "取消选择，" : "选择，") + entry.title)
                .accessibilityValue(destination(picked, result))
                .accessibilityAddTraits(checked.contains(index) ? .isSelected : [])
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    var entries = [entry]
                    if duplicate != nil { entries.append(result.input.entries[choice.duplicate]) }
                    sources = InsightSourceList(title: duplicate == nil ? "查看原文" : "对照记录 · 下方为保留项", entries: entries)
                } label: {
                    Text(entry.title).font(.body.weight(.medium)).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityHint(duplicate == nil ? "查看原文" : "对照两条记录")
                Text(detail(for: choice, exact: exact))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                Menu {
                    Button("暂不处理") {
                        suggestions[index] = nil
                        checked.remove(index)
                        selectedDates.remove(index)
                        selectedTasks.subtract(taskSuggestions[index] ?? [])
                    }
                    ForEach(result.input.topics) { topic in
                        Button(topic.name) { suggestions[index] = .topic(result.targets[topic.id]); checked.insert(index) }
                    }
                    if request.category != .task {
                        Divider()
                        Button("转为任务") {
                            selectedTasks.subtract(taskSuggestions[index] ?? [])
                            suggestions[index] = .task
                            checked.insert(index)
                        }
                    }
                    if request.category != .task, exact, let duplicate {
                        Button("将此条移至最近删除", role: .destructive) {
                            suggestions[index] = .trash(keeping: duplicate.id)
                            checked.insert(index)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(destination(picked, result)).lineLimit(1)
                        NevenActionIcon.down.image(14)
                    }.font(.subheadline).frame(minHeight: 30)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
                if let proposal = dateSuggestions[index] {
                    Button {
                        if !selectedDates.insert(index).inserted { selectedDates.remove(index) }
                    } label: {
                        (selectedDates.contains(index) ? NevenActionIcon.boxChecked : .boxEmpty)
                            .label("设置日期 · " + Capture.exactDeadlineLabel(for: proposal.date) + proposal.precision.suffix(for: proposal.date))
                            .font(.subheadline).foregroundStyle(RecordTimeColor.deadline(proposal.date))
                            .frame(minHeight: 34)
                    }.buttonStyle(.borderless)
                        .accessibilityAddTraits(selectedDates.contains(index) ? .isSelected : [])
                }
                if let tasks = taskSuggestions[index], picked != .task, !choice.isSample {
                    Divider()
                    Text("提取待办 · 保留原文").font(.caption).foregroundStyle(.secondary)
                    ForEach(tasks) { task in
                        extractionRow(task)
                    }
                }
            }.padding(.vertical, 6)
        }.padding(9).background(surface, in: RoundedRectangle(cornerRadius: 13))
    }

    private func detail(for choice: InsightChoice, exact: Bool) -> String {
        if choice.isSample { return choice.reason }
        if choice.duplicate >= 0 {
            return exact ? "文字相同，点标题对照保留项" : "摘要相似，全文或附件不同，仅供对照"
        }
        if choice.actionable && taskSuggestions[choice.entry] == nil { return "包含行动提示，转任务需勾选" }
        if choice.topic < 0 { return choice.reason }
        return (choice.confident ? "高置信度 · " : "待确认 · ") + choice.reason
    }

    private func sourceMetadata(_ entry: InsightEntry) -> Text {
        let info = [entry.day, entry.topic].filter { !$0.isEmpty }.joined(separator: " · ")
        let color = analysis?.records[entry.id]?.deadlineColor() ?? RecordTimeColor.metadata
        let separator = info.isEmpty || entry.due.isEmpty ? "" : " · "
        return Text("\(Text(info + separator).foregroundStyle(RecordTimeColor.metadata))\(Text(entry.due).foregroundStyle(color))")
    }

    private func extractionRow(_ task: FilingTask) -> some View {
        let selected = selectedTasks.contains(task)
        return Button {
            if !selectedTasks.insert(task).inserted { selectedTasks.remove(task) }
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

    private func destination(_ action: FilingDecision?, _ result: InsightAnalysis) -> String {
        switch action {
        case .topic(let key):
            return result.targets.firstIndex(of: key).map { result.input.topics[$0].name } ?? "选择分类"
        case .task: return "转为任务"
        case .trash: return "移至最近删除"
        case nil: return "选择处理方式"
        }
    }

    private var trashCount: Int { checked.filter { if case .trash = suggestions[$0] { return true }; return false }.count }
    private var confirmationText: String {
        let converted = checked.filter { suggestions[$0] == .task }.count
        let counts = [(checked.count - converted - trashCount, "归类"), (converted, "转为任务"),
                      (selectedTasks.count, "保留原文并新建任务"), (trashCount, "移至最近删除")]
        return counts.filter { $0.0 > 0 }.map { "\($0.1) \($0.0) 条" }.joined(separator: "，") + "。可在本设备撤销最近一批。"
    }

    private func apply(_ result: InsightAnalysis) {
        guard let category = request.category, !finished else { return }
        let snapshot = Dictionary(uniqueKeysWithValues: result.records.values.map { ($0.id, $0) })
        var actions = [UUID: FilingDecision]()
        for id in checked {
            guard let record = result.records[id], let action = suggestions[id] else { return }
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
        for index in selectedDates {
            guard let record = result.records[index], let proposed = dateSuggestions[index] else { return }
            dates[record.id] = proposed
        }
        guard store.filePreview(actions, category: category, preview: snapshot, catalog: catalog,
                                tasks: Array(selectedTasks), dates: dates) else {
            error = store.errorMessage ?? "保存失败，未执行本次整理。"
            store.clearError()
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

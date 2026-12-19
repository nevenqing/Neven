import SwiftUI

struct ChatEyes: View {
    @ObservedObject var chat: WorkspaceAIChat
    let size: CGFloat
    var receipt: CodexTaskReceipt? = nil
    var idleOffset: CGSize = .zero

    var body: some View {
        let review = receipt?.phase == .review ? receipt?.clientID : nil
        let events = [chat.successID, review].compactMap { $0 }
        AIEyes(size: size, thinking: chat.progress != nil || receipt?.phase == .working,
               completion: events.isEmpty ? nil : events.joined(separator: "/"), idleOffset: idleOffset)
            .id(receipt?.clientID)
            .id(ObjectIdentifier(chat))
    }
}

struct WorkspaceAIPanel: View {
    @ObservedObject var chat: WorkspaceAIChat
    let scope: WorkspaceAIScope
    let scopeTitle: String?
    let module: WorkspaceAIScope
    let sections: [InboxClassificationSection]
    let currentRecord: WorkspaceAIScope?
    let currentList: WorkspaceAIScope
    let noteSelection: WorkspaceAIScope?
    let selectScope: (WorkspaceAIScope) -> Void
    @Binding var expanded: Bool
    let availableHeight: CGFloat
    let preview: ContextInsightRequest?
    let launchPreview: () -> Void
    let close: () -> Void
    let send: (String?) -> Void
    let apply: () -> Void
    let previewCleanup: () -> Void
    let applyCleanup: () -> Void
    let undoCleanup: () -> Void
    let openReference: (WorkspaceAIItem) -> Void
    @FocusState private var composerFocused: Bool

    private var showSuggestions: Bool {
        chat.messages.isEmpty && chat.pendingQuestion == nil && chat.cleanupPlan == nil && chat.appliedMessage == nil
    }

    private var selectedCount: Int { chat.proposals.filter(\.selected).count }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if showSuggestions {
                            suggestions
                        }
                        ForEach(chat.messages) { message in
                            VStack(alignment: .leading, spacing: 8) {
                                question(message.question)
                                Text(verbatim: message.answer).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(message.coverage).font(.caption).foregroundStyle(SuishouTheme.muted)
                                if !message.references.isEmpty { references(message.references) }
                            }
                        }
                        if let pending = chat.pendingQuestion { question(pending) }
                        if let progress = chat.progress {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(progress).foregroundStyle(SuishouTheme.muted)
                            }
                        }
                        if !chat.proposals.isEmpty { review }
                        if let plan = Binding($chat.cleanupPlan) {
                            TaskPartitionCleanupReview(plan: plan)
                                .disabled(chat.progress != nil)
                                .id("workspaceAICleanupPreview")
                        }
                        if let result = chat.appliedMessage {
                            NevenActionIcon.done.label(result).foregroundStyle(SuishouTheme.accent)
                        }
                        if chat.cleanupReceipt != nil {
                            Button("撤销本次整理", action: undoCleanup)
                                .buttonStyle(.link)
                                .disabled(chat.progress != nil)
                                .accessibilityIdentifier("workspaceAIUndoCleanup")
                        }
                        if let error = chat.error {
                            Text(error).textSelection(.enabled).foregroundStyle(SuishouTheme.overdue)
                        }
                        Color.clear.frame(height: 1).id("workspaceAIEnd")
                    }
                    .padding(14)
                }
                .onChange(of: chat.messages.count) { _, _ in scroll.scrollTo("workspaceAIEnd", anchor: .bottom) }
                .onChange(of: chat.pendingQuestion) { _, _ in scroll.scrollTo("workspaceAIEnd", anchor: .bottom) }
                .onChange(of: chat.cleanupPlan != nil) { _, showing in
                    scroll.scrollTo(showing ? "workspaceAICleanupPreview" : "workspaceAIEnd", anchor: showing ? .top : .bottom)
                }
            }
            Divider()
            if let plan = chat.cleanupPlan {
                cleanupFooter(plan)
            } else if !chat.proposals.isEmpty {
                reviewFooter
            }
            composer
        }
        .frame(height: min(availableHeight, expanded ? 800 : (showSuggestions ? 370 : 535)))
        .font(.system(size: 13))
        .foregroundStyle(SuishouTheme.ink)
        .background(SuishouTheme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(SuishouTheme.line).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.17), radius: 15, y: 4)
        .onAppear { composerFocused = true }
        .accessibilityIdentifier("workspaceAIPanel")
    }

    private var header: some View {
        HStack(spacing: 8) {
            ChatEyes(chat: chat, size: 18)
            Text("NowDot AI").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if chat.canPreviewCleanup {
                Button("整理当前分区", action: previewCleanup)
                    .buttonStyle(.borderless)
                    .disabled(chat.progress != nil || scopeTitle == nil)
                    .accessibilityIdentifier("workspaceAIPreviewCleanup")
            }
            if let preview, !chat.messages.isEmpty, !chat.canPreviewCleanup {
                Button(preview.previewLabel, action: launchPreview)
                    .buttonStyle(.borderless).disabled(chat.progress != nil)
            }
            Button { expanded.toggle() } label: {
                (expanded ? NevenActionIcon.collapse : .expand).control(target: 26)
            }
            .buttonStyle(WorkspaceControlStyle())
            .accessibilityLabel(expanded ? "恢复对话框大小" : "放大对话框")
            Button(action: close) {
                NevenActionIcon.close.control(target: 26)
            }
            .buttonStyle(WorkspaceControlStyle())
            .keyboardShortcut(.cancelAction)
            .help("关闭 AI 助手")
            .accessibilityLabel("关闭 AI 助手")
        }
        .padding(.horizontal, 14)
        .frame(height: 43)
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 10) {
            scopeMenu.controlSize(.large)
            if let preview {
                Button(action: launchPreview) {
                    HStack(spacing: 10) {
                        NevenActionIcon.stack.image(16)
                        Text(preview.previewLabel).fontWeight(.medium)
                        Spacer()
                        if preview.mode == .organize { Text("先预览").font(.caption) }
                        NevenActionIcon.forward.image(12)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 11)
                    .foregroundStyle(SuishouTheme.workspaceUpcoming)
                    .background(SuishouTheme.accentWash, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceControlStyle())
                .accessibilityIdentifier("workspaceAIPreview")
            }
            ForEach(examples, id: \.self) { example in
                Button { send(example) } label: {
                    HStack {
                        Text(example).multilineTextAlignment(.leading)
                        Spacer()
                        NevenActionIcon.message.image(16).foregroundStyle(SuishouTheme.workspaceUpcoming)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(SuishouTheme.workspaceEntry, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceControlStyle())
            }
        }
    }

    private var local: Bool { WorkspaceIntelligence.provider?.usesLocalWorkspace == true }

    private var examples: [String] {
        if let preview { return preview.suggestedQuestions(local: local) }
        if local {
            switch scope.category {
            case .task: return ["找出本周未完成的任务", "有多少逾期任务"]
            case .idea, .memo: return ["今天有几条笔记", "回顾最近的笔记"]
            case .collection: return ["本周有几条收藏", "回顾最近的收藏"]
            case nil: return ["今天有几条记录", "回顾最近的记录"]
            }
        }
        return switch scope.category {
        case .task: ["找出本周未完成的任务", "汇总需要跟进的任务"]
        case .memo: ["汇总最近的速记"]
        case .idea: ["找出主题相近的笔记", "为这些笔记建议分类"]
        case .collection: ["找出可能重复的收藏", "按主题整理这些收藏"]
        case nil:
            switch scope {
            case .clipboard: ["找出可能重复的剪贴板记录"]
            case .trash: ["帮我查看最近删除的记录"]
            default: ["找出本周未完成的任务", "为待分类的笔记建议主题", "找出可能重复的收藏"]
            }
        }
    }

    private func question(_ value: String) -> some View {
        Text(verbatim: value)
            .textSelection(.enabled)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(SuishouTheme.accentWash, in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func references(_ items: [WorkspaceAIItem]) -> some View {
        DisclosureGroup("相关记录（\(items.count)）") {
            ForEach(items, id: \.id) { item in
                Button { openReference(item) } label: {
                    NevenActionIcon.external.label(item.title)
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.link)
                .help(item.title)
            }
        }
        .font(.caption)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("待确认变更").fontWeight(.semibold)
                Spacer()
                Button(selectedCount == chat.proposals.count ? "取消全选" : "全选") {
                    let select = selectedCount < chat.proposals.count
                    for index in chat.proposals.indices { chat.proposals[index].selected = select }
                }
                .buttonStyle(.link)
                .disabled(chat.applying)
            }
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach($chat.proposals) { $proposal in
                    Toggle(isOn: $proposal.selected) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(proposal.change.action.title + " · " + proposal.title)
                                .fontWeight(.medium)
                            if !proposal.detail.isEmpty {
                                Text(verbatim: proposal.detail)
                                    .foregroundStyle(SuishouTheme.muted)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 6))
                    .disabled(chat.applying)
                }
            }
        }
    }

    private var reviewFooter: some View {
        HStack {
            let deleting = chat.proposals.filter { $0.selected && $0.change.action == .delete }.count
            if deleting > 0 {
                Text("含 \(deleting) 项可恢复删除").font(.caption).foregroundStyle(SuishouTheme.muted)
            }
            Spacer()
            Button("执行 \(selectedCount) 项", action: apply)
                .buttonStyle(.borderedProminent)
                .disabled(selectedCount == 0 || chat.progress != nil)
                .accessibilityIdentifier("workspaceAIApply")
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
    }

    private func cleanupFooter(_ plan: TaskPartitionCleanup) -> some View {
        let merges = plan.mergeMoves.count
        let deletes = plan.taskDeletes.count
        return HStack {
            Button("关闭预览") { chat.cleanupPlan = nil }.buttonStyle(.link).disabled(chat.progress != nil)
            Spacer()
            Text("合并 \(merges)  ·  删除 \(deletes)").font(.caption).foregroundStyle(SuishouTheme.muted)
            Button("确认执行", action: applyCleanup)
                .buttonStyle(.borderedProminent)
                .disabled(chat.progress != nil || (merges == 0 && deletes == 0))
                .accessibilityIdentifier("workspaceAIApplyCleanup")
        }
        .padding(.horizontal, 12).padding(.top, 9)
    }

    private var composer: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                if !showSuggestions { scopeMenu }
                Text(local ? "本机问答 · 仅查阅当前范围" : "提问时发送至 \(WorkspaceIntelligence.provider?.name ?? "AI")").font(.caption2).foregroundStyle(SuishouTheme.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(local ? "按时间或关键词查找、统计、回顾…" : "询问、归类或清理记录…", text: $chat.input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .padding(8)
                    .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
                    .focused($composerFocused)
                    .disabled(chat.progress != nil)
                    .accessibilityIdentifier("workspaceAIInput")
                if chat.progress != nil && !chat.applying {
                    Button("停止", action: chat.cancel).buttonStyle(.bordered)
                } else {
                    Button { send(nil) } label: {
                        NevenActionIcon.send.image(15)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(scopeTitle == nil || chat.progress != nil || chat.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(composerFocused ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .accessibilityLabel("发送给 NowDot AI")
                    .accessibilityIdentifier("workspaceAISend")
                }
            }
        }
        .padding(12)
    }

    private var scopeMenu: some View {
        Menu {
            if module != .trash {
                scopeOption("当前列表", currentList)
                if let noteSelection { scopeOption("已选笔记", noteSelection) }
                Divider()
            }
            if let category = module.category {
                scopeOption("全部" + category.label, module)
                ForEach(sections) { section in
                    if section.isUnfiledSection, let item = section.items.first {
                        scopeOption(item.name, .classification(category, item.id))
                    } else {
                        Menu(section.name) {
                            scopeOption("整个分区", .section(category, section.id))
                            if !section.items.isEmpty { Divider() }
                            ForEach(section.items) { item in
                                scopeOption(item.name, .classification(category, item.id))
                            }
                        }
                    }
                }
            } else if module == .trash {
                scopeOption("最近删除", .trash)
            } else {
                scopeOption("全部记录", .all)
                scopeOption("剪贴板历史", .clipboard)
                scopeOption("最近删除", .trash)
            }
            if let currentRecord {
                Divider()
                scopeOption("选中记录", currentRecord)
            }
        } label: {
            NevenActionIcon.folder.label(scopeTitle ?? "请选择读取范围")
                .lineLimit(1).truncationMode(.middle)
        }
        .accessibilityLabel("读取范围")
        .accessibilityValue(scopeTitle ?? "未选择")
        .accessibilityIdentifier("workspaceAIScope")
        .help(scopeTitle ?? "请选择分区或分类")
        .disabled(chat.progress != nil)
    }

    private func scopeOption(_ title: String, _ option: WorkspaceAIScope) -> some View {
        Button {
            selectScope(option)
        } label: {
            if scope == option { NevenActionIcon.check.label(title) }
            else { Text(title) }
        }
    }
}

private struct TaskPartitionCleanupReview: View {
    @Binding var plan: TaskPartitionCleanup

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("整理预览 · " + plan.section.name).font(.system(size: 15, weight: .semibold))
            Text("已扫描分区内 \(plan.taskCount) 条任务").font(.caption).foregroundStyle(SuishouTheme.muted)
            Text("合并分类").fontWeight(.semibold)
            if plan.merges.isEmpty { muted("未发现可合并的分类。") }
            if plan.classificationAnalysisUnavailable { muted("同类分类分析未完成，仍可核对本地结果。") }
            ForEach($plan.merges) { $merge in
                Toggle(isOn: $merge.selected) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(merge.source + " → " + merge.target)
                        muted("\(merge.taskCount) 条在用任务 · \(merge.reason)")
                    }
                }
                .toggleStyle(.checkbox)
            }
            Divider()
            Text("任务去重").fontWeight(.semibold)
            if plan.duplicates.isEmpty { muted("未发现完全重复的任务。") }
            ForEach($plan.duplicates) { $group in
                duplicateGroup($group)
            }
            if !plan.review.isEmpty {
                Divider()
                Text("待核对任务").fontWeight(.semibold)
                muted("请核对差异并选出要保留的记录。")
                ForEach($plan.review) { $group in
                    duplicateGroup($group)
                }
            }
        }
    }

    private func duplicateGroup(_ group: Binding<TaskPartitionCleanup.Duplicates>) -> some View {
        let value = group.wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    if value.canSelect {
                        Picker("保留哪条", selection: group.keep) {
                            ForEach(Array(value.entries.enumerated()), id: \.element.id) { index, entry in
                                Text("\(index + 1). " + entry.details).tag(entry.id)
                            }
                        }
                    }
                    ForEach(Array(value.entries.enumerated()), id: \.element.id) { index, entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(index + 1). " + entry.title).fontWeight(.medium)
                            muted(entry.details + (value.canSelect && value.selected ? (entry.id == value.keep ? " · 保留" : " · 待删除") : ""))
                            if !entry.body.isEmpty { Text(verbatim: entry.body).lineLimit(5).textSelection(.enabled) }
                        }
                    }
                }
                .padding(.top, 6)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(value.entries.first?.title ?? "重复任务").lineLimit(2)
                    muted("\(value.entries.count) 条 · \(value.reason)")
                }
            }
            if value.canSelect {
                Toggle("保留选中任务，其余移入最近删除", isOn: group.selected)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SuishouTheme.field, in: RoundedRectangle(cornerRadius: 7))
    }

    private func muted(_ text: String) -> some View {
        Text(verbatim: text).font(.caption).foregroundStyle(SuishouTheme.muted)
    }
}

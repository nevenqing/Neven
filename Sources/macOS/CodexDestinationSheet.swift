import AppKit
import SwiftUI

struct CodexDestinationSheet: View {
    let request: CodexTaskRequest
    let client: CodexTaskExecutor
    let forget: () -> Void
    let confirm: (CodexDestination, Set<Int>, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var direct: Bool
    @State private var selected: CodexDestination?
    @State private var project: CodexDestination
    @State private var recent: [CodexDestination] = []
    @State private var remember: Bool
    @State private var search = ""
    @State private var files = Set<Int>()
    @State private var loading = true
    @State private var failed = false
    @State private var reload = 0

    init(request: CodexTaskRequest, client: CodexTaskExecutor, forget: @escaping () -> Void,
         confirm: @escaping (CodexDestination, Set<Int>, Bool) -> Void) {
        self.request = request
        self.client = client
        self.forget = forget
        self.confirm = confirm
        let initial = request.suggestedDestination
        _direct = State(initialValue: initial == nil || initial?.threadID != nil)
        _selected = State(initialValue: initial?.threadID == nil ? nil : initial)
        _project = State(initialValue: Self.folder(initial?.directory ?? ""))
        _remember = State(initialValue: request.topic != nil && (!request.isDrop || request.prior == nil))
    }

    private static func folder(_ path: String) -> CodexDestination {
        .init(threadID: nil, title: path.isEmpty ? "在 Codex 里选择" : URL(fileURLWithPath: path).lastPathComponent,
              directory: path)
    }

    private var choices: [CodexDestination] {
        // Keep the original destination in view without moving rows on selection.
        guard search.isEmpty, !failed, let pinned = request.suggestedDestination,
              let id = pinned.threadID else { return recent }
        let first = recent.first { $0.threadID == id } ?? pinned
        return [first] + recent.filter { $0.threadID != id }
    }

    private var action: String {
        if request.isDrop { return "加入草稿" }
        if !direct { return "打开草稿" }
        if failedBeforeDelivery { return "重新发送" }
        return request.existing == nil ? "发送到队列" : "再次发送"
    }

    private var failedBeforeDelivery: Bool {
        guard let receipt = request.existing else { return false }
        return receipt.phase == .failed && receipt.submissionID == nil && receipt.turnID == nil
    }

    private var queueHint: String {
        if request.isDrop { return "先加入草稿，编辑后再发送。" }
        if request.existing?.phase == .uncertain { return "尚未收到回执，请先到 Codex 核对，避免重复提交。" }
        if request.existing != nil && !failedBeforeDelivery { return "已有提交记录，再次发送会新增一条消息。" }
        return "任务内容将按所选对话的权限排队执行。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                AIEyeGlyph(size: 21)
                VStack(alignment: .leading, spacing: 2) {
                    Text("交给 Codex").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text(request.record.taskDisplayTitle).lineLimit(1).foregroundStyle(.secondary)
                        .help(request.record.taskDisplayTitle)
                }
                Spacer(minLength: 0)
                Button { dismiss() } label: { NevenActionIcon.close.control(15, target: 24) }
                    .buttonStyle(WorkspaceControlStyle()).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction).accessibilityLabel("取消").help("取消")
            }
            if request.needsReconfirmation {
                Text("任务有更新，请核对内容和去向。")
                    .font(.callout).foregroundStyle(SuishouTheme.completionUndo)
            }
            Picker("方式", selection: $direct) {
                Text("已有对话").tag(true)
                Text("新对话草稿").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden()
            if direct { threadPicker } else { folderPicker }
            if !request.attachmentNames.isEmpty {
                if request.isDrop { attachedFiles }
                else { attachmentPicker }
            }
            Divider()
            HStack(spacing: 8) {
                if !request.isDrop, request.topic != nil {
                    let category = "「\(request.categoryName)」"
                    let destination = direct ? selected : project
                    if let prior = request.prior, destination.map(prior.matches) ?? true {
                        Text(category + "已绑定").foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(category + " · " + prior.title)
                        Button("解除绑定", action: forget).buttonStyle(.link).fixedSize()
                    } else {
                        Toggle("记住" + category + "的选择", isOn: $remember)
                            .help("下次直接使用这个选择。不勾选时，保留原设置。")
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                Button(action) {
                    if let destination = direct ? selected : project {
                        confirm(destination, files, remember)
                    }
                }
                .buttonStyle(.borderedProminent).fixedSize()
                .keyboardShortcut(.defaultAction)
                .disabled(direct && (loading || failed || selected == nil || !choices.contains(where: { $0 == selected })))
                .accessibilityIdentifier("codexTaskConfirm")
            }
        }
        .font(.system(size: 13))
        .padding(16).frame(width: 370)
        .task(id: "\(reload)-\(search)") { await load() }
    }

    private var threadPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                NevenActionIcon.search.image(16).foregroundStyle(.secondary)
                TextField("搜索对话或粘贴对话链接", text: $search)
                    .textFieldStyle(.plain)
                    .onChange(of: search) { _, _ in
                        selected = nil
                        recent = []
                        loading = true
                    }
                if !search.isEmpty {
                    Button { search = "" } label: { NevenActionIcon.clear.image(15) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除")
                }
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(SuishouTheme.workspaceEntry, in: RoundedRectangle(cornerRadius: 8))
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(choices, id: \.threadID) { choice in
                        let active = choice.threadID == selected?.threadID
                        Button {
                            selected = choice
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(choice.title).fontWeight(.medium).lineLimit(1)
                                    Text((choice.directory as NSString).abbreviatingWithTildeInPath)
                                        .font(.system(size: 11)).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                                if active {
                                    NevenActionIcon.check.image(14)
                                        .foregroundStyle(SuishouTheme.accent).accessibilityHidden(true)
                                }
                            }
                            .padding(.horizontal, 9).frame(height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceControlStyle())
                        .background(active ? SuishouTheme.accent.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .help(choice.title + "\n" + choice.directory + "\n" + (choice.threadID ?? ""))
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
            // Reserve two full rows beside the attachment options, three otherwise.
            .frame(height: request.isDrop || request.attachmentNames.isEmpty ? 136 : 90)
            .scrollBounceBehavior(.basedOnSize)
            .overlay {
                if choices.isEmpty || failed {
                    if loading { ProgressView().controlSize(.small) }
                    else if failed {
                        VStack(spacing: 6) {
                            Text("暂时无法读取本机对话").foregroundStyle(.secondary)
                            Button("重新加载") { reload += 1 }.buttonStyle(.link)
                        }
                    } else {
                        VStack(spacing: 6) {
                            Text("没有找到对话").foregroundStyle(.secondary)
                            Button("改用新对话草稿") { direct = false }.buttonStyle(.link)
                        }
                    }
                }
            }
            Text(queueHint)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var folderPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                NevenActionIcon.folder.label("项目")
                Spacer()
                Menu {
                    Button("在 Codex 里选择") { project = Self.folder("") }
                    Divider()
                    if !recent.isEmpty {
                        ForEach(Array(Set(recent.map(\.directory))).sorted(), id: \.self) { path in
                            Button((path as NSString).abbreviatingWithTildeInPath) { project = Self.folder(path) }
                        }
                        Divider()
                    }
                    Button("选择文件夹…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.allowsMultipleSelection = false
                        panel.prompt = "选择项目"
                        if panel.runModal() == .OK, let url = panel.url { project = Self.folder(url.path) }
                    }
                } label: {
                    Text(project.title).lineLimit(1)
                }
                .frame(maxWidth: 254)
                .help(project.directory)
            }
            Text("仅填入任务内容，在 Codex 中确认后再发送。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var attachedFiles: some View {
        let names = request.attachmentNames
        return HStack(spacing: 5) {
            NevenActionIcon.attachment.image(14)
            Text("附带 \(names.count) 个附件").fixedSize()
            Spacer(minLength: 6)
            Text(names.joined(separator: "、")).lineLimit(1).truncationMode(.middle)
        }
        .font(.callout).foregroundStyle(.secondary)
        .help("将附带以下文件的本机路径\n" + names.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
    }

    private var attachmentPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                NevenActionIcon.attachment.image(14)
                Text("附带所选文件的本机路径")
                Spacer()
                Text("\(files.count) / \(request.attachmentNames.count)").monospacedDigit()
            }
            .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(request.attachmentNames.enumerated()), id: \.offset) { index, name in
                        Toggle(name, isOn: Binding(get: { files.contains(index) }, set: { checked in
                            if checked { files.insert(index) } else { files.remove(index) }
                        })).lineLimit(1).truncationMode(.middle).frame(height: 22).help(name)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: CGFloat(min(3, request.attachmentNames.count)) * 22)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func load() async {
        loading = true
        failed = false
        let query = search
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(280)) }
            let results = try await Task.detached(priority: .userInitiated) { [client] in
                try client.choices(search: query)
            }.value
            guard !Task.isCancelled else { return }
            recent = results
            if let current = selected, let match = results.first(where: { $0.threadID == current.threadID }) {
                if match.directory != current.directory || match.projectID != current.projectID { selected = nil }
                else { selected = match }
            }
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
            selected = nil
            recent = []
        }
        loading = false
    }
}

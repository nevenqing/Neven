import AppKit
import SwiftUI

struct CodexDestinationSheet: View {
    let request: CodexTaskRequest
    let client: CodexTaskClient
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

    init(request: CodexTaskRequest, client: CodexTaskClient, forget: @escaping () -> Void,
         confirm: @escaping (CodexDestination, Set<Int>, Bool) -> Void) {
        self.request = request
        self.client = client
        self.forget = forget
        self.confirm = confirm
        let initial = request.prior ?? request.existing?.destination
        _direct = State(initialValue: initial == nil || initial?.threadID != nil)
        _selected = State(initialValue: initial?.threadID == nil ? nil : initial)
        _project = State(initialValue: Self.folder(initial?.directory ?? ""))
        _remember = State(initialValue: request.topic != nil)
    }

    private static func folder(_ path: String) -> CodexDestination {
        .init(threadID: nil, title: path.isEmpty ? "在 Codex 里选择" : URL(fileURLWithPath: path).lastPathComponent,
              directory: path)
    }

    private var choices: [CodexDestination] {
        var result = recent
        if search.isEmpty, let selected, !recent.contains(where: { $0.threadID == selected.threadID }) {
            result.insert(selected, at: 0)
        }
        return result
    }

    private var action: String {
        if !direct { return "打开 Codex" }
        return request.existing == nil ? "交给 Codex" : "再次发送"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "terminal").font(.system(size: 21)).foregroundStyle(SuishouTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("交给 Codex").font(.headline)
                    Text(request.record.taskDisplayTitle).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            Picker("方式", selection: $direct) {
                Text("发送到已有对话").tag(true)
                Text("打开新对话").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden()
            if direct { threadPicker } else { folderPicker }
            if !request.attachmentNames.isEmpty { attachmentPicker }
            if request.topic != nil {
                Toggle("记住「\(request.categoryName)」的选择", isOn: $remember)
                    .help("按任务实际所属分类记住，不受今天、全部待办等筛选影响。")
                    .lineLimit(1).truncationMode(.middle)
            }
            HStack {
                if request.prior != nil {
                    Button("解除绑定", action: forget).buttonStyle(.link).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action) {
                    if let destination = direct ? selected : project {
                        confirm(destination, files, remember)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(direct && (loading || failed || selected == nil || !choices.contains(where: { $0.threadID == selected?.threadID })))
                .accessibilityIdentifier("codexTaskConfirm")
            }
        }
        .padding(22).frame(width: 446)
        .task(id: "\(reload)-\(search)") { await load() }
    }

    private var threadPicker: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索对话，或粘贴 Codex 对话链接", text: $search)
                    .textFieldStyle(.plain)
                    .onChange(of: search) { _, _ in
                        selected = nil
                        recent = []
                        loading = true
                    }
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除")
                }
            }
            .padding(8).background(SuishouTheme.workspaceEntry, in: RoundedRectangle(cornerRadius: 8))
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(choices, id: \.threadID) { choice in
                        let active = choice.threadID == selected?.threadID
                        Button {
                            selected = choice
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(active ? SuishouTheme.accent : SuishouTheme.muted)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(choice.title).lineLimit(1)
                                    Text((choice.directory as NSString).abbreviatingWithTildeInPath)
                                        .font(.system(size: 11)).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 9).frame(height: 45).contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceControlStyle())
                        .background(active ? SuishouTheme.workspaceRecordSelection : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .help(choice.title + "\n" + choice.directory + "\n" + (choice.threadID ?? ""))
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
            .frame(height: 178)
            .overlay {
                if choices.isEmpty || failed {
                    if loading { ProgressView().controlSize(.small) }
                    else if failed {
                        VStack(spacing: 6) {
                            Text("暂时无法读取本机对话").foregroundStyle(.secondary)
                            Button("重新加载") { reload += 1 }.buttonStyle(.link)
                        }
                    } else { Text("没有找到对话，可以打开新对话。").foregroundStyle(.secondary) }
                }
            }
            Text(request.existing == nil
                 ? "发送标题和备注，Codex 会按该对话的权限处理任务。"
                 : "这条任务已有提交记录。再次发送会新增一条消息。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var folderPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("项目", systemImage: "folder")
                Spacer()
                Menu {
                    Button("在 Codex 里选择") { project = Self.folder("") }
                    Divider()
                    ForEach(Array(Set(recent.map(\.directory))).sorted(), id: \.self) { path in
                        Button((path as NSString).abbreviatingWithTildeInPath) { project = Self.folder(path) }
                    }
                    Divider()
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
            Text("自动填入标题和备注，在 Codex 中按回车发送。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var attachmentPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("附带本机文件路径").font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(request.attachmentNames.enumerated()), id: \.offset) { index, name in
                        Toggle(name, isOn: Binding(get: { files.contains(index) }, set: { checked in
                            if checked { files.insert(index) } else { files.remove(index) }
                        })).lineLimit(1).truncationMode(.middle)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: min(80, CGFloat(request.attachmentNames.count) * 24))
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

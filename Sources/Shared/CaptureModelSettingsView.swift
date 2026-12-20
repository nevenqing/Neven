import SwiftUI

/// One service per device. Only the connection editor can expand a legacy
/// organizer's scope to workspace questions and on-demand summaries.
struct CaptureModelSettingsView: View {
    @AppStorage(CaptureModelPreferences.providerKey) private var selection = ""
    @AppStorage(CaptureModelPreferences.approvalIDKey) private var approval = ""
    @AppStorage(CaptureModelPreferences.classifyKey) private var classify = true
    @AppStorage(CaptureModelPreferences.extractKey) private var extract = true
    @AppStorage(CaptureModelPreferences.titleKey) private var title = false
    @AppStorage(CaptureModelPreferences.speechKey) private var speech = false
    @AppStorage(CaptureModelPreferences.lastIssueKey) private var lastIssue = ""
    @State private var editing: CaptureModelProvider?

    static func serviceName(_ value: String) -> String {
        CaptureModelProvider(rawValue: value)?.name ?? "本机智能"
    }

    static func serviceSummary(_ value: String, approval: String, issue: String) -> String {
        let name = serviceName(value)
        guard !value.isEmpty else { return name }
        guard let config = CaptureModelPreferences.config, config.provider.rawValue == value,
              (config.approvalID?.uuidString ?? "") == approval else { return "本机智能 · 需验证" }
        if !issue.isEmpty { return name + " · 需检查" }
        return approval.isEmpty ? name + " · 仅整理" : name
    }

    var body: some View {
        #if os(macOS)
        if let editing { editor(editing) } else { settings }
        #else
        phoneSettings
            .navigationTitle("AI 服务")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing, onDismiss: { saved = Self.savedConnections() }) { service in
                NavigationStack { editor(service) }
            }
        #endif
    }

    private func editor(_ service: CaptureModelProvider) -> some View {
        CaptureModelEditor(provider: service) { editing = nil }
    }

    #if os(iOS)
    @State private var confirmingLocal = false

    @State private var saved = CaptureModelSettingsView.savedConnections()
    @State private var switching: CaptureModelProvider?
    @State private var switchIssue: String?

    private static func savedConnections() -> [CaptureModelConfig] {
        CaptureModelProvider.allCases.compactMap { CaptureModelService.config(for: $0) }
    }

    private func resume(_ config: CaptureModelConfig) {
        guard switching == nil, config != CaptureModelPreferences.config else { return }
        guard config.approvalID != nil else { editing = config.provider; return }
        switching = config.provider
        Task { @MainActor in
            defer { switching = nil; saved = Self.savedConnections() }
            do {
                let renewed = try await CaptureModelService.resumeSaved(config)
                CaptureModelPreferences.select(renewed)
            } catch CaptureModelService.Failure.key {
                switchIssue = "未找到可用的密钥。点服务右侧的 ⓘ 重新填写 API Key。"
            } catch {
                switchIssue = error.localizedDescription
            }
        }
    }

    private func connectionRow(_ config: CaptureModelConfig, current: Bool) -> some View {
        let provider = config.provider
        let host = provider == .compatible ? URL(string: config.baseURL)?.host : nil
        let model = [host, config.model].compactMap { $0 }.joined(separator: " · ")
        let hint = config.approvalID == nil ? "需更新授权" : "已保存 · 点按切换"
        return HStack(spacing: 8) {
            Button { resume(config) } label: {
                option(provider.name, symbol: "cloud", selected: current,
                       detail: current ? model : hint + " · " + model)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("model-use-" + provider.rawValue)
            .accessibilityAddTraits(current ? .isSelected : [])
            if switching == provider {
                ProgressView().frame(width: 44, height: 44)
            } else {
                Button { editing = provider } label: {
                    Image(systemName: "info.circle").font(.title3)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("管理" + provider.name + "连接")
                .accessibilityIdentifier("model-manage-" + provider.rawValue)
            }
        }
    }

    private var phoneSettings: some View {
        let current = CaptureModelPreferences.config
        let available = CaptureModelProvider.allCases.filter { provider in !saved.contains { $0.provider == provider } }
        let legacy = current != nil && approval.isEmpty
        return List {
            Section {
                Button {
                    if current != nil { confirmingLocal = true }
                } label: {
                    option("本机智能", symbol: "iphone", selected: current == nil,
                           detail: "在这台 iPhone 上分析，无需密钥")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("model-local")
                .accessibilityAddTraits(current == nil ? .isSelected : [])
                .confirmationDialog("切回本机智能？", isPresented: $confirmingLocal, titleVisibility: .visible) {
                    Button("切回本机智能") { CaptureModelPreferences.select(nil) }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("停止调用外部模型，保留已存的密钥。再次启用时，自动生成标题和优化转写需要重新开启。")
                }
                ForEach(saved, id: \.provider) { config in
                    connectionRow(config, current: current == config)
                }
                if let first = available.first {
                    Button { editing = first } label: {
                        if saved.isEmpty {
                            option("连接 API", symbol: "cloud", selected: false,
                                   detail: "DeepSeek、通义千问、智谱 GLM 等", opensEditor: true)
                        } else {
                            Label("添加其他服务", systemImage: "plus").foregroundStyle(PhonePalette.accent)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("captureModelSettings")
                }
            } header: {
                Text("这台 iPhone 使用的服务")
            } footer: {
                if legacy {
                    Text("当前授权仅用于整理。点右侧 ⓘ 重新验证后，可启用问答和摘要。")
                } else if current == nil && !selection.isEmpty {
                    Text("上次的连接需要重新验证，当前使用本机智能。")
                } else if current != nil && !lastIssue.isEmpty {
                    Label(lastIssue, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
            }

            if let current {
                Section {
                    if !legacy {
                        feature("对话与回顾", "bubble.left.and.bubble.right", "点列表上方的星光，提问、梳理笔记或安排任务优先级。")
                    }
                    Toggle("推荐分类", isOn: $classify).accessibilityIdentifier("modelClassify")
                    Toggle("提取任务", isOn: $extract).accessibilityIdentifier("modelExtract")
                } header: {
                    Text("\(current.provider.name) · 按需使用")
                } footer: {
                    Text(classify || extract
                         ? "整理时每条最多发送 800 字。\(classify ? "推荐分类还会发送分类名。" : "")建议经你确认才会应用。"
                         : "分类与任务建议仅在本机处理。")
                }
                Section {
                    Toggle("生成笔记标题", isOn: $title).accessibilityIdentifier("modelTitle")
                    Toggle("优化转写文字", isOn: $speech).accessibilityIdentifier("modelSpeech")
                } header: {
                    Text("自动处理新笔记")
                } footer: {
                    Text("开启后，生成标题会发送笔记前 3000 字。优化转写只发送 3000 字以内的转写文字。")
                }
            } else {
                Section("本机智能能做什么") {
                    feature("查找与问答", "magnifyingglass", "点列表上方的星光，查找相关记录、统计任务数量。")
                    feature("整理待分类内容", "folder", "根据已有分类推荐去向，确认后再移动。")
                    feature("梳理与回顾", "text.alignleft", "梳理笔记、查看任务优先级和阶段回顾。")
                }
                Section("连接 API 后") {
                    feature("深入问答与整理", "sparkles", "让模型结合相关记录回答问题、推荐分类、提取任务。")
                    feature("自动处理新笔记", "wand.and.stars", "可分别开启标题生成和转写文字优化。")
                }
            }
            Section {
                LabeledContent("语音转文字", value: "Apple 语音识别")
            } footer: {
                Text("录音不会发送给外部文本模型。这里的选择不影响 Mac 上的 AI 服务和自动日记。")
            }
        }
        .disabled(switching != nil)
        .alert("未切换服务", isPresented: Binding(get: { switchIssue != nil }, set: { if !$0 { switchIssue = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(switchIssue ?? "") }
        .listStyle(.insetGrouped)
        .listSectionSpacing(18)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.canvas)
        .tint(PhonePalette.accent)
    }

    private func option(_ name: String, symbol: String, selected: Bool, detail: String,
                        opensEditor: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3)
                .frame(width: 36, height: 36)
                .foregroundStyle(selected ? PhonePalette.accent : PhonePalette.icon)
                .background(selected ? PhonePalette.selection : PhonePalette.canvas, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name).font(.body.weight(.medium))
                    if selected {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                            Text("使用中")
                        }
                        .font(.caption.weight(.medium)).foregroundStyle(PhonePalette.accent)
                        .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                    }
                }
                Text(detail).font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if opensEditor {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 5).contentShape(Rectangle())
        .alignmentGuide(.listRowSeparatorLeading) { _ in 48 }
    }

    private func feature(_ name: String, _ symbol: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(PhonePalette.icon).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }
    #else
    private func description(_ service: CaptureModelConfig) -> String {
        let host = service.provider == .compatible ? URL(string: service.baseURL)?.host : nil
        return [host, service.model, approval.isEmpty ? "仅智能整理" : "已启用"]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var settings: some View {
        let current = CaptureModelPreferences.config
        let legacy = current != nil && approval.isEmpty
        return Form {
            Section {
                Button {
                    editing = CaptureModelProvider(rawValue: selection)
                        ?? CaptureModelProvider.allCases.first { CaptureModelService.config(for: $0) != nil }
                        ?? .deepSeek
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: current == nil ? "cpu" : "sparkles")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(current == nil ? Color.gray : .accentColor, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(current?.provider.name ?? "本机智能").fontWeight(.medium)
                            Text(current.map(description) ?? "在这台设备上处理")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                        }
                        Spacer(minLength: 4)
                        Text(current == nil ? "连接 API" : (legacy ? "更新授权" : "管理连接"))
                            .foregroundStyle(.tint).fixedSize()
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("captureModelSettings")
            } footer: {
                if legacy {
                    Text("已保留原来的整理权限。验证并启用后，问答和摘要才会使用该服务。")
                } else if !selection.isEmpty && current == nil {
                    Text("连接信息不完整，已使用本机智能。请重新验证连接。")
                }
            }
            if let current {
                Section {
                    LabeledContent("工作区问答", value: legacy ? "本机检索" : "提问时使用")
                    LabeledContent("知识梳理、优先级与回顾", value: legacy ? "本机分析" : "点击时使用")
                    Toggle("推荐分类", isOn: $classify).accessibilityIdentifier("modelClassify")
                    Toggle("提取任务", isOn: $extract).accessibilityIdentifier("modelExtract")
                } header: {
                    Text("主动使用")
                } footer: {
                    Text(classify || extract
                         ? "整理时每条记录最多发送 800 字给 \(current.provider.name)。\(classify ? "推荐分类还会发送分类名。" : "")确认后再应用建议。"
                         : "待分类的记录只在本机分析。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Toggle("生成笔记标题", isOn: $title).accessibilityIdentifier("modelTitle")
                    Toggle("优化转写文字", isOn: $speech).accessibilityIdentifier("modelSpeech")
                    if !lastIssue.isEmpty {
                        Label(lastIssue, systemImage: "exclamationmark.circle")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("自动处理新笔记")
                } footer: {
                    Text("生成标题会发送笔记前 3000 字。转写优化只发送 3000 字以内的转写文字，原始录音不会发给模型。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Button("切回本机智能") { CaptureModelPreferences.select(nil) }
                        .accessibilityIdentifier("model-local")
                } footer: {
                    Text("保留本机密钥，停止调用外部模型。")
                }
            } else {
                Section {
                    LabeledContent("分类建议", value: "本机分析")
                    LabeledContent("工作区问答", value: "本机检索")
                    LabeledContent("语音转文字", value: "Apple 语音识别")
                } header: {
                    Text("可用功能")
                } footer: {
                    Text("连接 API 后可提取任务、整理记录，还可按需开启标题生成和转写优化。Mac 和 iPhone 分别设置。")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
    }
    #endif
}

private struct CaptureModelEditor: View {
    let close: () -> Void
    @State private var original: CaptureModelConfig?
    @State private var draft: CaptureModelConfig
    @State private var key = ""
    @State private var advanced = false
    @State private var showGuide = false
    @State private var failure: String?
    @State private var verified: CaptureModelService.Verification?
    @State private var committing = false
    @State private var confirmRemoval = false
    @State private var job: Task<Void, Never>?
    @FocusState private var focused: Bool

    init(provider: CaptureModelProvider, close: @escaping () -> Void) {
        let saved = CaptureModelService.config(for: provider)
        _original = State(initialValue: saved)
        _draft = State(initialValue: saved ?? CaptureModelConfig(provider: provider))
        self.close = close
    }

    private var reuse: Bool { draft.baseURL == original?.baseURL }
    private var working: Bool { job != nil }
    private var ready: Bool {
        !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (reuse || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            HStack {
                Button { close() } label: { Label("返回", systemImage: "chevron.left") }
                    .buttonStyle(.borderless).disabled(committing)
                Spacer()
            }
            .padding(.horizontal, 20).padding(.top, 8)
            #endif
            #if os(iOS)
            ScrollViewReader { proxy in
                Form {
                    phoneProvider
                    phoneKey
                    phoneVerification
                    removal
                }
                .formStyle(.grouped)
                .listSectionSpacing(20)
                .scrollContentBackground(.hidden)
                .background(PhonePalette.canvas)
                .textInputAutocapitalization(.never)
                .scrollDismissesKeyboard(.interactively)
                .autocorrectionDisabled()
                .disabled(working)
                .task(id: verified != nil || failure != nil) {
                    guard verified != nil || failure != nil else { return }
                    // The keyboard and result rows can change height in the same update.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo("result", anchor: .center)
                }
            }
            phoneActions
            #else
            Form {
                providerChoices
                credentials
                removal
            }
            .disabled(working)
            .formStyle(.grouped)
            .autocorrectionDisabled()
            Divider()
            actions
            #endif
        }
        #if os(iOS)
        .tint(PhonePalette.accent)
        .navigationTitle(original == nil ? "连接 API" : "管理 API")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消", action: close).disabled(committing) }
        }
        .interactiveDismissDisabled(committing)
        #endif
        .onChange(of: draft) { _, _ in resetVerification() }
        .onChange(of: key) { _, _ in resetVerification() }
        .onDisappear { job?.cancel(); key = ""; verified = nil }
    }

    @ViewBuilder private var removal: some View {
        if let original {
            Section {
                Button("删除\(original.provider.name)连接", role: .destructive) { confirmRemoval = true }
                    .confirmationDialog("删除此设备上保存的连接和密钥？", isPresented: $confirmRemoval, titleVisibility: .visible) {
                        Button("删除连接和密钥", role: .destructive) { perform(removing: true) }
                        Button("取消", role: .cancel) {}
                    }
            }
        }
    }

    #if os(iOS)
    private var unchanged: Bool {
        key.isEmpty && draft.approvalID != nil && draft == CaptureModelPreferences.workspaceConfig
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 9) {
            Text("\(number)").font(.footnote.weight(.semibold))
                .foregroundStyle(PhonePalette.accent)
                .frame(width: 22, height: 22).background(PhonePalette.selection, in: Circle())
            Text(text).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
        }.textCase(nil)
    }

    private var phoneProvider: some View {
        Section {
            Picker("服务商", selection: Binding(get: { draft.provider }, set: chooseProvider)) {
                ForEach(CaptureModelProvider.allCases) { provider in
                    Text(provider.name).tag(provider)
                }
            }
            .accessibilityIdentifier("modelProvider")
            if draft.provider == .compatible {
                TextField("接口地址", text: $draft.baseURL, prompt: Text(verbatim: "https://example.com/v1"))
                    .keyboardType(.URL)
                    .accessibilityIdentifier("modelEndpoint")
                    .onChange(of: draft.baseURL) { _, _ in key = "" }
                modelField
            } else {
                DisclosureGroup(isExpanded: $advanced) {
                    modelField
                    if draft.model != draft.provider.defaultModel {
                        Button("恢复默认模型") { draft.model = draft.provider.defaultModel }
                    }
                } label: {
                    LabeledContent("模型", value: draft.model.isEmpty ? "请填写模型名称" : draft.model)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        } header: {
            step(1, "选择服务商")
        } footer: {
            switch draft.provider {
            case .compatible:
                Text("使用可信的 HTTPS 接口，需兼容 OpenAI Chat Completions 和 JSON 输出。更改地址后请重新填写密钥。")
            case .qwen:
                Text("适用于阿里云百炼北京地域。其他地域请选择自定义兼容接口。")
            default:
                Text("已预选常用模型，点模型名称可以修改。")
            }
        }
    }

    private var phoneKey: some View {
        Section {
            SecureField("API Key", text: $key, prompt: Text(reuse ? "已保存，留空沿用原密钥" : "粘贴你的 API Key"))
                .privacySensitive().focused($focused).accessibilityIdentifier("modelAPIKey")
            DisclosureGroup("如何获取 API Key？", isExpanded: $showGuide) {
                Text("登录服务商控制台，开通 API 并确认额度。在密钥管理中新建密钥，复制后粘贴到上方。")
                    .font(.callout).foregroundStyle(.secondary)
                if let url = draft.provider.keyManagementURL {
                    Link("打开\(draft.provider.name)控制台 ↗", destination: url)
                }
            }.font(.callout)
        } header: {
            step(2, reuse ? "已保存 API Key，留空即可" : "填写 API Key")
        } footer: {
            Text("密钥仅保存在这台 iPhone 的钥匙串中。费用由服务商收取。")
        }
    }

    private var phoneVerification: some View {
        Section {
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red).accessibilityIdentifier("modelTestFailure").id("result")
            } else if let verified {
                Label("连接成功", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).accessibilityIdentifier("modelTestSuccess")
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: [URL(string: verified.config.baseURL)?.host, verified.config.model]
                        .compactMap { $0 }.joined(separator: " · "))
                    Text(unchanged ? "当前服务可正常响应，无需重新授权。" : activationNotice)
                        .foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true).id("result")
            } else {
                Label("只发送一条测试指令，不发送个人记录。", systemImage: "checkmark.shield")
                    .foregroundStyle(.secondary)
            }
        } header: {
            step(3, unchanged ? "检查连接" : "测试并启用")
        } footer: {
            if !unchanged {
                Text("启用前继续使用\(CaptureModelPreferences.config?.provider.name ?? "本机智能")。")
            }
        }
        .font(.callout)
    }

    private var phoneActions: some View {
        Button {
            if verified != nil && unchanged { close() } else { perform() }
        } label: {
            HStack {
                if working { ProgressView().tint(.white) }
                if working {
                    Text(committing ? "正在保存…" : "正在测试…")
                } else if verified != nil {
                    Text(unchanged ? "完成" : "保存并启用 " + draft.provider.name)
                } else {
                    Text(failure == nil ? "测试连接" : "重新测试")
                }
            }.frame(maxWidth: .infinity, minHeight: 34)
        }
        .disabled(!ready || working)
        .accessibilityIdentifier(verified == nil ? "verifyCaptureModel" : (unchanged ? "finishCaptureModel" : "enableCaptureModel"))
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        .font(.headline).tint(PhonePalette.action)
        .padding(.horizontal, 20).padding(.vertical, 10).background(.bar)
    }
    #endif

    private func chooseProvider(_ provider: CaptureModelProvider) {
        guard provider != draft.provider else { return }
        focused = false
        key = ""
        showGuide = false
        advanced = false
        resetVerification()
        original = CaptureModelService.config(for: provider)
        draft = original ?? CaptureModelConfig(provider: provider)
    }

    #if os(macOS)
    private var providerChoices: some View {
        Section("服务商") {
            ForEach(CaptureModelProvider.allCases) { provider in
                let selected = draft.provider == provider
                Button {
                    chooseProvider(provider)
                } label: {
                    HStack {
                        Text(provider.name)
                        Spacer()
                        if CaptureModelService.config(for: provider) != nil {
                            Text("已保存").font(.caption).foregroundStyle(.secondary)
                        }
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .font(.body)
                    }.frame(minHeight: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("model-\(provider.rawValue)")
            }
        }
    }

    private var credentials: some View {
        Section {
            if draft.provider == .compatible {
                TextField("接口地址", text: $draft.baseURL, prompt: Text(verbatim: "https://example.com/v1"))
                    .accessibilityIdentifier("modelEndpoint")
                    .onChange(of: draft.baseURL) { _, _ in key = "" }
                modelField
            }
            SecureField("API Key", text: $key, prompt: Text(reuse ? "留空沿用已保存的密钥" : "粘贴你的 API Key"))
                .labelsHidden()
                .privacySensitive()
                .focused($focused)
                .accessibilityIdentifier("modelAPIKey")
            if draft.provider != .compatible {
                DisclosureGroup(isExpanded: $advanced) {
                    modelField
                    if draft.model != draft.provider.defaultModel {
                        Button("恢复默认模型") { draft.model = draft.provider.defaultModel }
                            .buttonStyle(.borderless)
                    }
                } label: {
                        LabeledContent("高级设置 · 模型", value: draft.model.isEmpty ? "请填写模型名称" : draft.model)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            if showGuide {
                Text("在服务商控制台开通模型并确认额度，创建 API Key，复制到这里。请勿分享密钥。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if let url = draft.provider.keyManagementURL {
                    Link("打开\(draft.provider.name)控制台 ↗", destination: url)
                }
            }
        } header: {
            HStack {
                Text("API Key")
                Spacer()
                Button(showGuide ? "收起说明" : "如何获取？") { showGuide.toggle() }.buttonStyle(.borderless)
            }
        } footer: {
            switch draft.provider {
            case .compatible:
                Text("请使用可信的 HTTPS 地址，接口需兼容 OpenAI Chat Completions 并提供 JSON 输出。更换地址需重填密钥。")
            case .qwen:
                Text("使用阿里云百炼北京地域的按量付费密钥。其他地域请选择自定义接口。")
            case .deepSeek, .glm:
                EmptyView()
            }
        }
    }

    #endif

    private var modelField: some View {
        TextField("模型名称", text: $draft.model, prompt: Text("模型 ID"))
            .accessibilityIdentifier("modelID")
    }

    #if os(macOS)
    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let verified {
                Label("连接成功 · \(URL(string: verified.config.baseURL)?.host ?? verified.config.provider.name)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.callout).lineLimit(2).truncationMode(.middle)
                Text(activationNotice)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("测试只发送固定指令，不发送个人记录。服务商可能收费。启用后，密钥仅保存在本机钥匙串。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button { perform() } label: {
                HStack {
                    if working { ProgressView().controlSize(.small) }
                    Text(working ? (committing ? "正在保存…" : "正在测试…") : (verified == nil ? "测试连接" : "保存并启用 \(draft.provider.name)"))
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(!ready || working)
            .accessibilityIdentifier(verified == nil ? "verifyCaptureModel" : "enableCaptureModel")
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    #endif

    private var activationNotice: String {
        #if os(macOS)
        return "工作区问答和整理会发送相关记录、分类与对话文字。知识梳理、今日优先级与阶段回顾会发送摘要片段。日记需在 Mac 单独授权。"
        #else
        return "启用后，问答、整理和回顾会按需发送问题、对话片段、相关记录及分类名。"
        #endif
    }

    private func resetVerification() {
        verified = nil
        failure = nil
    }

    private func perform(removing: Bool = false) {
        guard !working else { return }
        focused = false
        committing = removing || verified != nil
        failure = nil
        job = Task {
            defer { committing = false; job = nil }
            do {
                if removing {
                    try await CaptureModelService.remove(draft.provider)
                    if UserDefaults.standard.string(forKey: CaptureModelPreferences.providerKey) == draft.provider.rawValue {
                        CaptureModelPreferences.select(nil)
                    }
                    close()
                } else if let verified {
                    let keepAutomatic = key.isEmpty && CaptureModelPreferences.config == draft
                    let saved = try await CaptureModelService.activate(verified)
                    CaptureModelPreferences.select(saved, resetAutomatic: !keepAutomatic)
                    close()
                } else {
                    let result = try await CaptureModelService.verify(draft, apiKey: key)
                    try Task.checkCancellation()
                    verified = result
                }
            } catch is CancellationError {
            } catch {
                resetVerification()
                failure = error.localizedDescription
            }
        }
    }
}

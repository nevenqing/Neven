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
        settings
            .navigationTitle("AI 服务")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { service in
                NavigationStack { editor(service) }
            }
        #endif
    }

    private func editor(_ service: CaptureModelProvider) -> some View {
        CaptureModelEditor(provider: service) { editing = nil }
    }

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
                    #if os(macOS)
                    LabeledContent("工作区问答", value: legacy ? "本机检索" : "提问时使用")
                    #endif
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
                    #if os(macOS)
                    LabeledContent("工作区问答", value: "本机检索")
                    #else
                    LabeledContent("知识梳理、优先级与回顾", value: "本机分析")
                    #endif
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
            Form {
                providerChoices
                credentials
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
            .disabled(working)
            .formStyle(.grouped)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .scrollDismissesKeyboard(.interactively)
            #endif
            Divider()
            actions
        }
        #if os(iOS)
        .navigationTitle("连接 API")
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

    private var providerChoices: some View {
        Section("服务商") {
            ForEach(CaptureModelProvider.allCases) { provider in
                let selected = draft.provider == provider
                Button {
                    guard !selected else { return }
                    focused = false
                    key = ""
                    showGuide = false
                    advanced = false
                    resetVerification()
                    original = CaptureModelService.config(for: provider)
                    draft = original ?? CaptureModelConfig(provider: provider)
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
                    #if os(iOS)
                    .keyboardType(.URL)
                    #endif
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

    private var modelField: some View {
        TextField("模型名称", text: $draft.model, prompt: Text("模型 ID"))
            .accessibilityIdentifier("modelID")
    }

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

    private var activationNotice: String {
        #if os(macOS)
        let scope = "工作区问答和整理会发送相关记录、分类与对话文字。"
        #else
        let scope = "整理时会发送相关记录和分类名称。"
        #endif
        return scope + "知识梳理、今日优先级与阶段回顾会发送摘要片段。日记需在 Mac 单独授权。"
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

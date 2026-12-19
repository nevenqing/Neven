import SwiftUI

/// These preferences are per-device. Changing the capture model never changes the
/// separate Mac choices for workspace chat, task handoff, or automatic journals.
struct CaptureModelSettingsView: View {
    @AppStorage(CaptureModelPreferences.providerKey) private var selection = ""
    @AppStorage(CaptureModelPreferences.classifyKey) private var classify = true
    @AppStorage(CaptureModelPreferences.extractKey) private var extract = true
    @AppStorage(CaptureModelPreferences.titleKey) private var title = false
    @AppStorage(CaptureModelPreferences.speechKey) private var speech = false
    @AppStorage(CaptureModelPreferences.lastIssueKey) private var lastIssue = ""
    @State private var editing: CaptureModelProvider?
    @Environment(\.dismiss) private var dismiss

    static func serviceName(_ value: String) -> String {
        CaptureModelProvider(rawValue: value)?.name ?? "本机智能"
    }

    private func select(_ provider: CaptureModelProvider?, changedEndpoint: Bool = false) {
        let value = provider?.rawValue ?? ""
        guard value != selection || changedEndpoint else { return }
        // Consent to send new notes in the background is specific to the recipient.
        title = false
        speech = false
        lastIssue = ""
        selection = value
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            if let editing {
                editor(editing)
            } else {
                HStack {
                    Text("智能整理").font(.title3.bold())
                    Spacer()
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                }.padding(.horizontal, 20).padding(.vertical, 14)
                Divider()
                settings
            }
        }
        .frame(width: 486, height: 560)
        #else
        settings
            .navigationTitle("智能整理")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { service in
                NavigationStack { editor(service) }
            }
        #endif
    }

    private func editor(_ service: CaptureModelProvider) -> some View {
        CaptureModelEditor(provider: service, close: { editing = nil }) { result, changed in
            if let result {
                lastIssue = ""
                select(result.provider, changedEndpoint: changed)
            } else if selection == service.rawValue {
                select(nil)
            }
            editing = nil
        }
    }

    private var settings: some View {
        Form {
            Section {
                modelRow(nil)
                ForEach(CaptureModelProvider.allCases) { modelRow($0) }
            } footer: {
                Text("密钥仅存于本机钥匙串，请在 Mac 和 iPhone 上分别配置。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let active = CaptureModelProvider(rawValue: selection) {
                Section {
                    Toggle("推荐分类", isOn: $classify).accessibilityIdentifier("modelClassify")
                    Toggle("提取任务", isOn: $extract).accessibilityIdentifier("modelExtract")
                } header: {
                    Text("手动整理")
                } footer: {
                    Text(classify || extract
                         ? "整理「待整理」中的记录时，每条最多发送 800 字给 \(active.name)。\(classify ? "推荐分类还会发送分类名。" : "")确认后再应用建议。"
                         : "使用本机建议。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Toggle("生成笔记标题", isOn: $title).accessibilityIdentifier("modelTitle")
                    Toggle("优化语音文字", isOn: $speech).accessibilityIdentifier("modelSpeech")
                    if !lastIssue.isEmpty {
                        Label(lastIssue, systemImage: "exclamationmark.circle")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("自动处理新笔记")
                } footer: {
                    Text("生成标题会发送笔记前 3000 字，含手机或手表转写。语音优化只发送 3000 字以内的转写文字，可从笔记的「更多」复制原文。切换服务会关闭自动处理。")
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Section {
                    Label("使用本机分类建议和语音识别", systemImage: "lock")
                } footer: {
                    Text("选择外部模型可增强分类、提取任务，按需开启标题生成和语音文字优化。这里的设置与工作区对话、日记和任务执行相互独立。")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func modelRow(_ provider: CaptureModelProvider?) -> some View {
        let current = (provider?.rawValue ?? "") == selection
        let saved = provider.flatMap { CaptureModelService.config(for: $0) }
        let label = provider?.name ?? "本机智能"
        return HStack(spacing: 12) {
            Button {
                if let provider, saved == nil { editing = provider }
                else { select(provider) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(label)
                        if let saved {
                            let host = URL(string: saved.baseURL)?.host
                            Text([host, saved.model].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    if current {
                        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                    } else if provider != nil && saved == nil {
                        Text("连接").foregroundStyle(.tint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("model-\(provider?.rawValue ?? "local")")
            if let provider, saved != nil {
                Button { editing = provider } label: {
                    Image(systemName: "info.circle").padding(.vertical, 2)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("管理\(label)")
            }
        }
    }
}

private struct CaptureModelEditor: View {
    let original: CaptureModelConfig?
    let close: () -> Void
    let finish: (CaptureModelConfig?, Bool) -> Void
    @State private var draft: CaptureModelConfig
    @State private var key = ""
    @State private var failure: String?
    @State private var working = false
    @State private var confirmRemoval = false
    @State private var job: Task<Void, Never>?

    init(provider: CaptureModelProvider, close: @escaping () -> Void,
         finish: @escaping (CaptureModelConfig?, Bool) -> Void) {
        original = CaptureModelService.config(for: provider)
        _draft = State(initialValue: original ?? CaptureModelConfig(provider: provider))
        self.close = close
        self.finish = finish
    }

    private var reuse: Bool { draft.baseURL == original?.baseURL }
    private var ready: Bool {
        !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (reuse || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            HStack {
                Text(draft.provider.name).font(.title3.bold())
                Spacer()
            }.padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            #endif
            Form {
                Section {
                    if draft.provider == .compatible {
                        TextField("接口地址", text: $draft.baseURL, prompt: Text(verbatim: "https://example.com/v1"))
                            .accessibilityIdentifier("modelEndpoint")
                            .onChange(of: draft.baseURL) { _, _ in key = ""; failure = nil }
                            #if os(iOS)
                            .keyboardType(.URL)
                            #endif
                        TextField("模型名称", text: $draft.model, prompt: Text("模型 ID"))
                            .accessibilityIdentifier("modelID")
                    } else {
                        Picker("模型", selection: $draft.model) {
                            Text("Flash（推荐）").tag(CaptureModelProvider.deepSeek.defaultModel)
                            Text("V4 Pro").tag("deepseek-v4-pro")
                        }
                    }
                    SecureField("API Key", text: $key, prompt: Text(reuse ? "留空沿用已保存的密钥" : "粘贴 API Key"))
                        .privacySensitive()
                        .accessibilityIdentifier("modelAPIKey")
                } header: {
                    Text(draft.provider == .compatible ? "兼容 OpenAI Chat Completions" : "DeepSeek API")
                } footer: {
                    Text(draft.provider == .compatible
                        ? "请仅填写你信任的 HTTPS 地址。更换接口后需重新填写密钥。"
                        : "直接连接 api.deepseek.com，密钥保存在本机钥匙串中。")
                    .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    if let failure {
                        Text(failure).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button { perform(removing: false) } label: {
                        HStack {
                            if working { ProgressView().controlSize(.small) }
                            Text(working ? "正在处理…" : "验证并使用")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(!ready || working)
                    .accessibilityIdentifier("verifyCaptureModel")
                    #if os(macOS)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    #endif
                } footer: {
                    Text("验证仅发送固定示例，可能消耗少量额度。通过后，在「待整理」点击整理时会按开关发送文字片段和分类名，不发送附件。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if original != nil {
                    Section {
                        Button("删除连接", role: .destructive) { confirmRemoval = true }
                            .confirmationDialog("删除此设备上的连接和密钥？", isPresented: $confirmRemoval, titleVisibility: .visible) {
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
            #if os(macOS)
            Divider()
            HStack {
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction).disabled(working)
            }.padding(.horizontal, 20).padding(.vertical, 12)
            #endif
        }
        #if os(iOS)
        .navigationTitle(draft.provider.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消", action: close).disabled(working) }
        }
        .interactiveDismissDisabled(working)
        #endif
        .onDisappear { job?.cancel(); key = "" }
    }

    private func perform(removing: Bool) {
        guard !working else { return }
        working = true
        failure = nil
        job = Task {
            defer { working = false; job = nil }
            do {
                if removing {
                    try await CaptureModelService.remove(draft.provider)
                    finish(nil, false)
                } else {
                    let saved = try await CaptureModelService.verifyAndSave(draft, apiKey: key)
                    finish(saved, original?.baseURL != saved.baseURL)
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

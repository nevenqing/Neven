import SwiftUI

extension CaptureModelProvider {
    // Use the configured endpoint identity, never infer a brand from a user-entered model ID.
    private var markName: String? {
        switch self {
        case .deepSeek: "ProviderDeepSeek"
        case .qwen: "ProviderQwen"
        case .glm: "ProviderGLM"
        case .compatible: nil
        }
    }

    // Native menu items need an intrinsic point size. A SwiftUI frame alone can be ignored.
    @MainActor private static let marks: [Self: Image] = {
        var result: [Self: Image] = [:]
        let side = CGFloat(NevenActionIcon.menuSide)
        for provider in available {
            guard let name = provider.markName else { continue }
            #if os(macOS)
            guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Brand"),
                  let icon = NSImage(contentsOf: url) else { continue }
            icon.size = NSSize(width: side, height: side)
            result[provider] = Image(nsImage: icon).renderingMode(.original)
            #else
            guard let source = UIImage(named: name)?.cgImage else { continue }
            let icon = UIImage(cgImage: source, scale: CGFloat(source.width) / side, orientation: .up)
            result[provider] = Image(uiImage: icon.withRenderingMode(.alwaysOriginal)).renderingMode(.original)
            #endif
        }
        return result
    }()

    @MainActor func icon(_ size: Int = NevenActionIcon.side) -> Image {
        if let mark = Self.marks[self] { return mark.resizable() }
        return NevenActionIcon.cloud.image(size)
    }

    @MainActor func menuLabel(_ title: String) -> some View {
        Label { Text(title) } icon: { Self.marks[self] ?? NevenActionIcon.cloud.image(NevenActionIcon.menuSide) }
    }
}

@MainActor
struct CaptureModelSettingStatus: DynamicProperty {
    @AppStorage(CaptureModelPreferences.providerKey) private var provider = ""
    @AppStorage(CaptureModelPreferences.approvalIDKey) private var approval = ""
    @AppStorage(CaptureModelPreferences.lastIssueKey) private var issue = ""

    var activeProvider: CaptureModelProvider? {
        guard !provider.isEmpty, let config = CaptureModelPreferences.config, config.provider.rawValue == provider,
              (config.approvalID?.uuidString ?? "") == approval else { return nil }
        return config.provider
    }

    var summary: SettingStatus {
        guard !provider.isEmpty else { return .init("本机智能", tone: .choice) }
        guard let name = activeProvider?.name else {
            return .init("本机智能 · 需验证", tone: .attention)
        }
        if !issue.isEmpty { return .init(name + " · 需检查", tone: .attention) }
        if approval.isEmpty { return .init(name + " · 仅整理", tone: .attention) }
        return .init(name, tone: .choice)
    }
}

/// One model per device. Recording and diary access require separate consent.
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

    var body: some View {
        #if os(macOS)
        if let editing { editor(editing) } else { settings }
        #else
        phoneSettings
            .navigationTitle("智能服务")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing, onDismiss: { saved = Self.savedConnections() }) { service in
                NavigationStack { editor(service) }
            }
        #endif
    }

    private func editor(_ service: CaptureModelProvider) -> some View {
        CaptureModelEditor(provider: service) {
            saved = Self.savedConnections()
            editing = nil
        }
    }

    @State private var confirmingLocal = false

    @State private var saved = CaptureModelSettingsView.savedConnections()
    @State private var switching: CaptureModelProvider?
    @State private var switchIssue: String?

    private static func savedConnections() -> [CaptureModelConfig] {
        CaptureModelProvider.available.compactMap { CaptureModelService.config(for: $0) }
    }

    private func resume(_ config: CaptureModelConfig) {
        guard switching == nil else { return }
        guard config != CaptureModelPreferences.config, config.approvalID != nil else {
            editing = config.provider
            return
        }
        switching = config.provider
        Task { @MainActor in
            defer { switching = nil; saved = Self.savedConnections() }
            do {
                let renewed = try await CaptureModelService.resumeSaved(config)
                CaptureModelPreferences.select(renewed)
            } catch CaptureModelService.Failure.key {
                switchIssue = "未找到可用的密钥。点服务右侧的详情按钮，重新填写 API Key。"
            } catch {
                switchIssue = error.localizedDescription
            }
        }
    }

    private func connectionRow(_ config: CaptureModelConfig, current: Bool) -> some View {
        let provider = config.provider
        let host = provider == .compatible ? URL(string: config.baseURL)?.host : nil
        let model = [host, config.model].compactMap { $0 }.joined(separator: " · ")
        let hint = config.approvalID == nil ? "点按重新验证" : "已保存，点按切换"
        return HStack(spacing: 8) {
            Button { resume(config) } label: {
                option(provider.name, symbol: .cloud, selected: current,
                       detail: current ? model + " · 检查连接" : hint + " · " + model, provider: provider)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("model-use-" + provider.rawValue)
            .accessibilityAddTraits(current ? .isSelected : [])
            if switching == provider {
                ProgressView().frame(width: 44, height: 44)
            } else {
                Button { editing = provider } label: {
                    NevenActionIcon.info.control(target: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("管理" + provider.name + "连接")
                .accessibilityIdentifier("model-manage-" + provider.rawValue)
            }
        }
    }

    #if os(macOS)
    private let deviceName = "Mac"
    private let deviceSymbol = NevenActionIcon.desktop
    #else
    private let deviceName = "iPhone"
    private let deviceSymbol = NevenActionIcon.phone
    #endif

    private var serviceChoices: some View {
        let current = CaptureModelPreferences.config
        let providers = CaptureModelProvider.available
        let available = providers.filter { provider in !saved.contains { $0.provider == provider } }
        let legacy = current != nil && approval.isEmpty
        return Section {
            Button {
                if current != nil { confirmingLocal = true }
            } label: {
                option("本机智能", symbol: deviceSymbol, selected: current == nil,
                       detail: "在这台 \(deviceName) 上处理，无需密钥")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("model-local")
            .accessibilityAddTraits(current == nil ? .isSelected : [])
            .confirmationDialog("切回本机智能？", isPresented: $confirmingLocal, titleVisibility: .visible) {
                Button("切回本机智能") { CaptureModelPreferences.select(nil) }
                Button("取消", role: .cancel) {}
            } message: {
                #if BRACKET_PUBLIC_CN
                Text("停止向外部服务发送请求。密钥保留在本机，之后可直接切回。")
                #elseif os(macOS)
                Text("保留密钥，停止调用外部模型。切回后，自动处理新笔记需重新开启，自动日记使用外部模型需重新授权。")
                #else
                Text("停止调用外部模型，保留已存的密钥。再次启用时，自动生成标题和优化转写需要重新开启。")
                #endif
            }
            ForEach(saved, id: \.provider) { config in
                connectionRow(config, current: current == config)
            }
            if let first = available.first {
                Button { editing = first } label: {
                    if saved.isEmpty {
                        #if BRACKET_PUBLIC_CN
                        option("连接自己的 API", symbol: .cloud, selected: false,
                               detail: "可选，使用自己的密钥直连模型服务", opensEditor: true)
                        #else
                        option("连接其他 AI 服务", symbol: .cloud, selected: false,
                               detail: "可选，用 API Key 连接 DeepSeek 等服务", opensEditor: true)
                        #endif
                    } else {
                        NevenActionIcon.add.label("添加其他服务").foregroundStyle(Color.accentColor)
                            .frame(maxWidth: .infinity, minHeight: NevenActionIcon.target, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("captureModelSettings")
            }
        } header: {
            Text("这台 \(deviceName) 使用的模型").textCase(nil)
        } footer: {
            #if os(macOS) && !BRACKET_PUBLIC_CN
            if current != nil && saved.count > 1 {
                Text("切换服务后，自动日记需重新授权。")
            }
            #endif
            if legacy {
                SettingStateLabel("仅授权整理。使用其他用途前，请点右侧详情重新验证。", tone: .attention)
            } else if current == nil && !selection.isEmpty {
                SettingStateLabel("上次的连接需要重新验证，当前使用本机智能。", tone: .attention)
            } else if current != nil && !lastIssue.isEmpty {
                NevenActionIcon.warning.label(lastIssue).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var serviceSections: some View {
        let current = CaptureModelPreferences.config
        serviceChoices
        Section {
            if current != nil {
                Toggle("推荐分类", isOn: $classify).accessibilityIdentifier("modelClassify")
                Toggle("提取任务", isOn: $extract).accessibilityIdentifier("modelExtract")
            } else {
                LabeledContent("分类建议", value: "本机匹配已有分类")
                LabeledContent("任务识别", value: "本机识别时间和行动")
            }
        } header: {
            Text("智能分类")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("在「待分类」预览建议，确认后才会移动记录。")
                if let current {
                    Text(classify || extract
                         ? "整理时每条最多发送 800 字给 \(current.provider.name)。\(classify ? "推荐分类会附带分类名。" : "")"
                         : "分类和任务建议仅在本机处理。")
                }
            }.fixedSize(horizontal: false, vertical: true)
        }

        #if !BRACKET_PUBLIC_CN
        if let current {
            Section {
                Toggle("生成笔记标题", isOn: $title).accessibilityIdentifier("modelTitle")
                Toggle("优化转写文字", isOn: $speech).accessibilityIdentifier("modelSpeech")
            } header: {
                Text("自动处理新笔记")
            } footer: {
                Text("开启后，\(current.provider.name) 会收到笔记前 3000 字用于生成标题，或 3000 字以内的转写文字用于优化。只发送已开启项目所需的文字。")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #endif

        #if os(iOS)
        PhoneTranscriptionSettings(fromWatch: false)
        #else
        Section("语音转写") {
            LabeledContent("Mac 录音", value: "Apple 语音识别")
            Button("查看 Apple Watch 转写设置") { WorkspaceSetup.open(.watch) }
                .buttonStyle(.link)
        }
        #if !BRACKET_PUBLIC_CN
        Section {
            Button("设置自动日记") { WorkspaceSetup.open(.schedule) }.buttonStyle(.link)
        } footer: {
            Text("自动日记单独授权。Mac 与 iPhone 分别选择模型。")
        }
        #endif
        #endif
    }

    #if os(iOS)
    private var phoneSettings: some View {
        List { serviceSections }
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

    private func option(_ name: String, symbol: NevenActionIcon, selected: Bool, detail: String,
                        opensEditor: Bool = false, provider: CaptureModelProvider? = nil) -> some View {
        HStack(spacing: 12) {
            (provider?.icon() ?? symbol.image())
                .frame(width: CGFloat(NevenActionIcon.side), height: CGFloat(NevenActionIcon.side))
                .frame(width: 36, height: 36)
                .foregroundStyle(selected ? PhonePalette.accent : PhonePalette.icon)
                .background(selected ? PhonePalette.selection : PhonePalette.canvas, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name).font(.body.weight(.medium))
                    if selected {
                        HStack(spacing: 3) {
                            NevenActionIcon.checked.image(15).accessibilityHidden(true)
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
                NevenActionIcon.forward.image(16).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 5).contentShape(Rectangle())
        .alignmentGuide(.listRowSeparatorLeading) { _ in 48 }
    }

    #else
    private func option(_ name: String, symbol: NevenActionIcon, selected: Bool, detail: String,
                        opensEditor: Bool = false, provider: CaptureModelProvider? = nil) -> some View {
        HStack(spacing: 10) {
            (provider?.icon() ?? symbol.image())
                .frame(width: CGFloat(NevenActionIcon.side), height: CGFloat(NevenActionIcon.side))
                .foregroundStyle(selected ? Color.accentColor : .secondary)
                .frame(width: 30, height: 30)
                .background((selected ? Color.accentColor : .secondary).opacity(0.11),
                            in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if selected {
                NevenActionIcon.checked.label("使用中", size: 14)
                    .labelStyle(.titleAndIcon).foregroundStyle(.tint).font(.callout).fixedSize()
            } else if opensEditor {
                NevenActionIcon.forward.image(13).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }.padding(.vertical, 3).contentShape(Rectangle())
    }

    private var settings: some View {
        Form { serviceSections }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .disabled(switching != nil)
        .alert("未切换服务", isPresented: Binding(get: { switchIssue != nil }, set: { if !$0 { switchIssue = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(switchIssue ?? "") }
    }
    #endif
}

#if os(iOS)
/// Both paths use the same DaySpeechMenu and its per-connection audio grants.
struct PhoneTranscriptionSettings: View {
    let fromWatch: Bool
    @AppStorage(CaptureModelPreferences.providerKey) private var provider = ""
    @AppStorage(CaptureModelPreferences.approvalIDKey) private var approval = ""

    private var canUseCloud: Bool {
        provider == CaptureModelProvider.deepSeek.rawValue && !approval.isEmpty &&
            CaptureModelPreferences.workspaceConfig?.provider == .deepSeek
    }

    var body: some View {
        Section {
            LabeledContent("单次录音与记一条", value: "Apple 语音识别")
                .accessibilityIdentifier("singleSpeechService")
            DaySpeechMenu(inSettings: true).buttonStyle(.plain)
            #if !BRACKET_PUBLIC_CN
            if fromWatch && !canUseCloud {
                NavigationLink("选择转写服务", destination: CaptureModelSettingsView())
                    .accessibilityIdentifier("watchSpeechModel")
            }
            #endif
        } header: {
            Text("语音转写")
        } footer: {
            #if BRACKET_PUBLIC_CN
            Text("本机转写需要 iOS 26 或更高版本和中文语音资源。")
            #else
            if canUseCloud {
                Text("实时校正仅在查看全文时向 DeepSeek 发送语音片段。高精度转写还会在后台发送完整的新录音分段，按时长计费。")
            } else {
                Text("默认由 iPhone 转写，无需密钥。选择 DeepSeek 后，可单独开启全天记录的实时校正或高精度转写。")
            }
            #endif
        }
    }
}
#endif

struct CaptureModelEditor: View {
    let dismissEditor: () -> Void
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
    private enum Field: Hashable { case endpoint, model, key }
    @FocusState private var focused: Field?

    init(provider: CaptureModelProvider, close: @escaping () -> Void) {
        let saved = CaptureModelService.config(for: provider)
        _original = State(initialValue: saved)
        _draft = State(initialValue: saved ?? CaptureModelConfig(provider: provider))
        self.dismissEditor = close
    }

    private func close() {
        #if os(iOS)
        // Clear the secure field while it is still visible. Waiting until
        // onDisappear lets iOS offer to store even a cancelled key in Passwords.
        if !key.isEmpty {
            job?.cancel()
            key = ""
            focused = nil
            DispatchQueue.main.async { dismissEditor() }
            return
        }
        #endif
        dismissEditor()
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
                Button { close() } label: { NevenActionIcon.back.label("返回") }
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
                .layoutPriority(1)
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

    private var unchanged: Bool {
        key.isEmpty && draft.approvalID != nil && draft == CaptureModelPreferences.workspaceConfig
    }

    @ViewBuilder private var endpointFields: some View {
        TextField("接口地址", text: $draft.baseURL, prompt: Text(verbatim: "https://example.com/v1"))
            #if os(iOS)
            .keyboardType(.URL)
            .textContentType(.URL)
            .focused($focused, equals: .endpoint)
            .submitLabel(.next)
            .onSubmit { focused = .model }
            #endif
            .accessibilityIdentifier("modelEndpoint")
            .onChange(of: draft.baseURL) { _, _ in key = "" }
        modelField
    }

    #if BRACKET_PUBLIC_CN
    private var testNotice: String {
        let address = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), url.scheme == "https", let host = url.host,
              !host.isEmpty, url.user == nil, url.password == nil else {
            return "只用密钥验证连接，发送固定测试指令，不发送个人记录。服务商可能收费。"
        }
        return "使用你的密钥直连 \(host)，仅发送测试指令，不发送个人记录。服务商可能收费。"
    }
    #else
    @ViewBuilder private var providerPicker: some View {
        let choices = Picker("服务商", selection: Binding(get: { draft.provider }, set: chooseProvider)) {
            ForEach(CaptureModelProvider.available) { provider in
                provider.menuLabel(provider.name).tag(provider)
            }
        }
        #if os(iOS)
        Menu {
            choices.pickerStyle(.inline)
        } label: {
            HStack(spacing: 8) {
                Text("服务商").foregroundStyle(.primary)
                Spacer(minLength: 8)
                draft.provider.icon(20).frame(width: 20, height: 20).accessibilityHidden(true)
                Text(draft.provider.name)
                NevenActionIcon.selector.image(14).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }
        .accessibilityIdentifier("modelProvider")
        #else
        choices.labelStyle(.titleAndIcon).accessibilityIdentifier("modelProvider")
        #endif
    }
    #endif

    private var activationTitle: String {
        #if BRACKET_PUBLIC_CN
        "同意并启用"
        #else
        "保存并启用 " + draft.provider.name
        #endif
    }

    #if os(iOS)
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
            #if !BRACKET_PUBLIC_CN
            providerPicker
            #endif
            if draft.provider == .compatible {
                endpointFields
            }
        } header: {
            #if BRACKET_PUBLIC_CN
            step(1, "填写接口地址和模型名称")
            #else
            step(1, "选择服务商")
            #endif
        } footer: {
            switch draft.provider {
            case .compatible:
                Text("使用可信的 HTTPS 接口，需兼容 OpenAI Chat Completions 和 JSON 输出。更改地址后请重新填写密钥。")
            case .qwen:
                Text("适用于阿里云百炼北京地域。其他地域请选择自定义兼容接口。")
            default:
                EmptyView()
            }
        }
    }

    private var phoneKey: some View {
        Section {
            SecureField("API Key", text: $key, prompt: Text(reuse ? "已保存，留空沿用原密钥" : "粘贴你的 API Key"))
                .privacySensitive().focused($focused, equals: .key)
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .onSubmit { focused = nil }
                .accessibilityIdentifier("modelAPIKey")
            advancedModel
            DisclosureGroup("如何获取 API Key？", isExpanded: $showGuide) {
                Text("登录服务商控制台，开通 API 并确认额度。在密钥管理中新建密钥，复制后粘贴到上方。")
                    .font(.callout).foregroundStyle(.secondary)
                if let url = draft.provider.keyManagementURL {
                    providerLink(url)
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
                NevenActionIcon.warning.label(failure)
                    .foregroundStyle(.red).accessibilityIdentifier("modelTestFailure").id("result")
            } else if let verified {
                NevenActionIcon.done.label("连接成功")
                    .foregroundStyle(.green).accessibilityIdentifier("modelTestSuccess")
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: [URL(string: verified.config.baseURL)?.host, verified.config.model]
                        .compactMap { $0 }.joined(separator: " · "))
                    Text(unchanged ? "当前服务可正常响应，无需重新授权。" : activationNotice)
                        .foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true).id("result")
            } else {
                #if BRACKET_PUBLIC_CN
                NevenActionIcon.lock.label(testNotice)
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                #else
                NevenActionIcon.lock.label("只发送测试指令，不发送个人记录。服务商可能收取少量费用。")
                    .foregroundStyle(.secondary)
                #endif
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
                    Text(unchanged ? "完成" : activationTitle)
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
        focused = nil
        key = ""
        showGuide = false
        advanced = false
        resetVerification()
        original = CaptureModelService.config(for: provider)
        draft = original ?? CaptureModelConfig(provider: provider)
    }

    #if os(macOS)
    private var providerChoices: some View {
        #if BRACKET_PUBLIC_CN
        Section("1   填写接口地址和模型名称") {
            endpointFields
        }
        #else
        Section("1   选择服务商") {
            providerPicker
        }
        #endif
    }

    private var credentials: some View {
        Section {
            #if !BRACKET_PUBLIC_CN
            if draft.provider == .compatible {
                endpointFields
            }
            #endif
            SecureField("API Key", text: $key, prompt: Text(reuse ? "留空沿用已保存的密钥" : "粘贴你的 API Key"))
                .labelsHidden()
                .privacySensitive()
                .focused($focused, equals: .key)
                .accessibilityIdentifier("modelAPIKey")
            advancedModel
            if showGuide {
                Text("在服务商控制台开通模型并确认额度，创建 API Key，复制到这里。请勿分享密钥。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if let url = draft.provider.keyManagementURL {
                    providerLink(url)
                }
            }
        } header: {
            HStack {
                Text(reuse ? "2   已保存 API Key，留空即可" : "2   填写 API Key")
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

    @ViewBuilder private var advancedModel: some View {
        if draft.provider != .compatible {
            DisclosureGroup(isExpanded: $advanced) {
                Text("API Key 用于验证身份。默认使用 \(draft.provider.defaultModel)，仅在需要其他模型时填写该服务商支持的模型 ID。")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                modelField
                if draft.model != draft.provider.defaultModel {
                    Button("恢复默认模型") { draft.model = draft.provider.defaultModel }
                        .buttonStyle(.borderless)
                }
            } label: {
                if draft.model == draft.provider.defaultModel {
                    Text("高级设置")
                } else {
                    LabeledContent("高级设置", value: draft.model.isEmpty ? "请填写模型 ID" : draft.model)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    private func providerLink(_ url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 4) {
                Text("打开\(draft.provider.name)控制台")
                NevenActionIcon.external.image(14).accessibilityHidden(true)
            }
        }
    }

    private var modelField: some View {
        TextField("模型名称", text: $draft.model, prompt: Text("模型 ID"))
            #if os(iOS)
            .keyboardType(.asciiCapable)
            .focused($focused, equals: .model)
            .submitLabel(.next)
            .onSubmit { focused = .key }
            #endif
            .accessibilityIdentifier("modelID")
    }

    #if os(macOS)
    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure {
                NevenActionIcon.warning.label(failure)
                    .foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let verified {
                NevenActionIcon.done.label("连接成功 · \(URL(string: verified.config.baseURL)?.host ?? verified.config.provider.name)")
                    .foregroundStyle(.green).font(.callout).lineLimit(2).truncationMode(.middle)
                Text(unchanged ? "当前服务可正常响应，无需重新授权。" : activationNotice)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                #if BRACKET_PUBLIC_CN
                Text(testNotice + " 启用后，密钥仅保存在本机钥匙串。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                #else
                Text("测试只发送固定指令，不发送个人记录。服务商可能收费。启用后，密钥仅保存在本机钥匙串。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                #endif
            }
            Button { if verified != nil && unchanged { close() } else { perform() } } label: {
                HStack {
                    if working { ProgressView().controlSize(.small) }
                    Text(working ? (committing ? "正在保存…" : "正在测试…") : (verified == nil ? "测试连接" : (unchanged ? "完成" : activationTitle)))
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(!ready || working)
            .accessibilityIdentifier(verified == nil ? "verifyCaptureModel" : (unchanged ? "finishCaptureModel" : "enableCaptureModel"))
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    #endif

    private var activationNotice: String {
        #if BRACKET_PUBLIC_CN
        return "主动整理时会发送记录片段，可能包含分类名、链接及附件名。不发送录音或附件文件。可随时切回本机智能。"
        #elseif os(macOS)
        return "智能分类会按需发送记录片段及分类名。自动处理新笔记和自动日记需单独开启。"
        #else
        return "智能分类会按需发送记录片段及分类名。自动处理新笔记和上传语音需单独开启。"
        #endif
    }

    private func resetVerification() {
        verified = nil
        failure = nil
    }

    private func perform(removing: Bool = false) {
        guard !working else { return }
        focused = nil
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
                    if unchanged {
                        UserDefaults.standard.removeObject(forKey: CaptureModelPreferences.lastIssueKey)
                    }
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

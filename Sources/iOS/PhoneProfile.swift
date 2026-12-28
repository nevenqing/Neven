import ImageIO
import PhotosUI
import SwiftUI

// Display identity belongs to this installation, outside the shared capture library.
@MainActor
private final class PhoneLocalProfile: ObservableObject {
    static let shared = PhoneLocalProfile()
    private static let key = "phone.profile.v1"

    struct Details: Codable, Equatable {
        static let defaultName = "我的清单"
        var nickname = Self.defaultName
        var portrait: Data?
    }

    @Published private(set) var details: Details
    private(set) var image: UIImage?

    private init() {
        let saved = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? PropertyListDecoder().decode(Details.self, from: $0) } ?? Details()
        details = saved
        image = saved.portrait.flatMap { UIImage(data: $0) }
    }

    func save(_ value: Details) throws {
        let data = try PropertyListEncoder().encode(value)
        UserDefaults.standard.set(data, forKey: Self.key)
        image = value.portrait.flatMap { UIImage(data: $0) }
        details = value
    }

    // Only retain a small, oriented square. Never persist the original photo or its metadata.
    nonisolated static func thumbnail(_ bytes: Data) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 768
        ]
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let edge = 288
        guard let context = CGContext(data: nil, width: edge, height: edge, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let size = CGFloat(edge)
        let scale = size / CGFloat(min(image.width, image.height))
        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (size - width) / 2, y: (size - height) / 2, width: width, height: height))
        guard let bitmap = context.makeImage(), let jpeg = UIImage(cgImage: bitmap).jpegData(compressionQuality: 0.86) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return jpeg
    }
}

private struct ProfilePortrait: View {
    let name: String
    let image: UIImage?
    let size: CGFloat

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if name == PhoneLocalProfile.Details.defaultName {
                Circle().fill(PhonePalette.surface)
                BrandMark().frame(width: size * 0.72, height: size * 0.72)
            } else {
                Circle().fill(PhonePalette.action.gradient)
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5).padding(4)
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .overlay(Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

struct PhoneProfileHeader<Trailing: View>: View {
    let profile: () -> Void
    @ViewBuilder let trailing: () -> Trailing
    @ObservedObject private var identity = PhoneLocalProfile.shared
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button(action: profile) {
                HStack(spacing: 11) {
                    ProfilePortrait(name: identity.details.nickname, image: identity.image, size: 36)
                    Text(identity.details.nickname).font(.headline).lineLimit(1)
                    NevenActionIcon.forward.image(16)
                        .foregroundStyle(PhonePalette.tertiaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .foregroundStyle(PhonePalette.ink)
            .accessibilityIdentifier("phoneProfile")
            .accessibilityLabel(identity.details.nickname + "，个人中心")
            .accessibilityFocused($focused)

            trailing()
        }
        .buttonStyle(.plain)
        .padding(.leading, 21).padding(.trailing, 13).padding(.top, 8).padding(.bottom, 6)
        .onAppear { focused = true }
    }
}

private struct PhoneModelStatus: DynamicProperty {
    @AppStorage(CaptureModelPreferences.providerKey) private var model = ""
    @AppStorage(CaptureModelPreferences.approvalIDKey) private var approval = ""
    @AppStorage(CaptureModelPreferences.lastIssueKey) private var modelIssue = ""

    @MainActor var summary: String {
        CaptureModelSettingsView.serviceSummary(model, approval: approval, issue: modelIssue)
    }
}

struct PhoneProfileSheet: View {
    private var model = PhoneModelStatus()
    @ObservedObject var store: CaptureStore
    @ObservedObject var sync: CaptureFolderSync
    @ObservedObject var watch: PhoneWatchVoiceInbox
    @ObservedObject var today: PhoneTodayActivity
    @ObservedObject private var identity = PhoneLocalProfile.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showingFlow = false
    @State private var editing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { editing = true } label: {
                        VStack(spacing: 12) {
                            ProfilePortrait(name: identity.details.nickname, image: identity.image, size: 80)
                                .padding(3)
                                .background(PhonePalette.surface, in: Circle())
                            Text(identity.details.nickname)
                                .font(.title2.weight(.semibold)).foregroundStyle(PhonePalette.ink)
                                .lineLimit(2).multilineTextAlignment(.center)
                                .overlay(alignment: .trailing) {
                                    NevenActionIcon.forward.image(16)
                                        .foregroundStyle(PhonePalette.tertiaryText).offset(x: 19)
                                }
                        }
                        .padding(.horizontal, 32).padding(.bottom, 8)
                        .frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑个人资料，" + identity.details.nickname)
                    .accessibilityIdentifier("phoneProfileEdit")
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                Section {
                    NavigationLink {
                        PhoneExploreView(sync: sync, watch: watch)
                    } label: {
                        row("探索括号清单", value: "") { NevenActionIcon.idea.image() }
                    }.accessibilityIdentifier("phoneExplore")
                    NavigationLink {
                        CaptureModelSettingsView()
                    } label: {
                        row("AI 服务", value: model.summary) { AIEyeGlyph(size: 22) }
                    }.accessibilityIdentifier("phoneCaptureModelSettings")
                    NavigationLink {
                        PhoneDiarySources(sync: sync)
                    } label: {
                        row("日记来源", value: "照片、日历、定位服务") { NevenModule.diary.glyph(22) }
                    }.accessibilityIdentifier("phoneDiarySources")
                    NavigationLink {
                        PhoneTodaySettings(activity: today, records: store.records)
                    } label: {
                        row("今日灵动岛", value: today.mode.rawValue) { NevenActionIcon.island.image() }
                    }.accessibilityIdentifier("phoneIslandSettings")
                    NavigationLink {
                        PhoneTrashView(store: store)
                    } label: {
                        row("最近删除", value: store.recentlyDeleted.isEmpty ? "" : "\(store.recentlyDeleted.count)") {
                            NevenActionIcon.trash.image()
                        }
                    }.accessibilityIdentifier("phoneTrash")
                }.listRowBackground(PhonePalette.surface)
                Section("同步与设备") {
                    NavigationLink {
                        CaptureSyncSettings(sync: sync).phonePage
                    } label: {
                        row("同步", value: sync.connectionSummary, emphasis: syncFailed ? PhonePalette.overdue : nil) {
                            NevenActionIcon.cloud.image()
                        }
                    }.accessibilityIdentifier("phoneSync")
                    NavigationLink {
                        PhoneWatchVoiceList(inbox: watch)
                    } label: {
                        row("手表录音", value: watchSummary,
                            emphasis: !watch.isProcessing && watch.pendingCount > 0 ? PhonePalette.accent : nil) {
                            NevenActionIcon.watch.image()
                        }
                    }.accessibilityIdentifier("phoneWatchVoice")
                    NavigationLink {
                        BackTapGuide()
                    } label: {
                        row("轻点背面", value: "") { NevenActionIcon.tap.image() }
                    }.accessibilityIdentifier("phoneBackTap")
                }.listRowBackground(PhonePalette.surface)
                Section {
                    Button { showingFlow = true } label: {
                        HStack {
                            row(flowTitle, value: "") { BrandMark().frame(width: 22, height: 22) }
                            Spacer(minLength: 0)
                            NevenActionIcon.forward.image(16).foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("phoneHome")
                }.listRowBackground(PhonePalette.surface)
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 0, for: .scrollContent)
            .listSectionSpacing(16)
            .navigationDestination(isPresented: $editing) {
                PhoneProfileEditor(details: identity.details)
            }
            .scrollContentBackground(.hidden)
            .background(PhonePalette.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { NevenActionIcon.close.label("关闭", size: 22) }
                        .tint(PhonePalette.ink)
                        .accessibilityIdentifier("phoneProfileClose")
                }
            }
        }
        .tint(PhonePalette.accent)
        .fullScreenCover(isPresented: $showingFlow) { PhoneContextFlow(store: store, sync: sync) }
    }

    private var syncFailed: Bool {
        switch sync.state {
        case .failed: return true
        case .finished: return sync.transfer.phase == .uploadError || sync.transfer.phase == .downloadError
        case .ready, .syncing: return false
        }
    }

    private var watchSummary: String {
        if watch.isProcessing { return "转写中" }
        return watch.pendingCount > 0 ? "\(watch.pendingCount) 条待处理" : watch.watchLink.rawValue
    }

    private func row(_ title: String, value: String, emphasis: Color? = nil, @ViewBuilder icon: () -> some View) -> some View {
        LabeledContent {
            if !value.isEmpty {
                Text(value).font(.subheadline).fontWeight(emphasis == nil ? .regular : .semibold)
                    .foregroundStyle(emphasis ?? PhonePalette.secondaryText)
            }
        } label: {
            Label {
                Text(title).foregroundStyle(PhonePalette.ink)
            } icon: {
                icon().frame(width: 24, height: 24).foregroundStyle(PhonePalette.icon)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 32)
    }
}

struct PhoneExploreView: View {
    @ObservedObject var sync: CaptureFolderSync
    @ObservedObject var watch: PhoneWatchVoiceInbox
    private var model = PhoneModelStatus()

    var body: some View {
        List {
            Section("快速收集") {
                tip("在本机记一条", "无需登录。点「笔记」右下角的加号写字，或按住录音，看到计时再说话，松开保存。") {
                    NevenActionIcon.add.image()
                }
                tip("截图与系统分享", "分享截图或网页时，选「括号清单」再点「保存」。也可以先加一句备注。") {
                    NevenActionIcon.share.image()
                }
                NavigationLink {
                    BackTapGuide()
                } label: {
                    tip("轻点背面", "绑定快捷指令，轻点两下或三下，把截图或复制的内容存为收藏或任务。") {
                        NevenActionIcon.tap.image()
                    }
                }.accessibilityIdentifier("phoneExploreBackTap")
                NavigationLink {
                    PhoneWatchVoiceList(inbox: watch)
                } label: {
                    tip("手表录音", "在表盘上添加「记一条」，轻点录音，结束后在 iPhone 查看转写。", status: watch.watchLink.rawValue) {
                        NevenActionIcon.watch.image()
                    }
                }.accessibilityIdentifier("phoneExploreWatch")
            }
            .listRowBackground(PhonePalette.surface)
            Section("智能整理") {
                tip("智能分类", "打开「待分类」，点上方的 AI 按钮，选「智能分类」。确认后才会移动记录。") {
                    NevenActionIcon.folder.image()
                }
                tip("向记录提问", "点列表上方的 AI 按钮，问问当前内容。比如在「任务」里问「还有几项任务未完成？」") {
                    NevenActionIcon.messages.image()
                }
                NavigationLink {
                    CaptureModelSettingsView()
                } label: {
                    tip("AI 服务", "本机智能无需密钥。启用外部模型后，问答和整理会按需发送相关内容。", status: model.summary) {
                        AIEyeGlyph(size: 22)
                    }
                }.accessibilityIdentifier("phoneExploreAI")
            }
            .listRowBackground(PhonePalette.surface)
            Section("连接与复用") {
                NavigationLink {
                    CaptureSyncSettings(sync: sync).phonePage
                } label: {
                    tip("跨端同步", "在 iPhone 和 Mac 上选择同一个私人 iCloud 云盘文件夹，验证双向同步。", status: sync.connectionSummary) {
                        NevenActionIcon.cloud.image()
                    }
                }.accessibilityIdentifier("phoneExploreSync")
                NavigationLink {
                    PhoneDiarySources(sync: sync)
                } label: {
                    tip("自动日记", "在 Mac 的「连接与设置」开启自动日记。同步后在 iPhone 回顾，点这里选择日记来源。") {
                        NevenModule.diary.glyph(22)
                    }
                }.accessibilityIdentifier("phoneExploreDiary")
            }
            .listRowBackground(PhonePalette.surface)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.canvas)
        .navigationTitle("探索括号清单")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tip(_ title: String, _ detail: String, status: String? = nil,
                     @ViewBuilder icon: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            icon().frame(width: 24, height: 24).foregroundStyle(PhonePalette.icon).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent {
                    if let status {
                        Text(status).font(.footnote).foregroundStyle(PhonePalette.secondaryText)
                    }
                } label: {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(PhonePalette.ink)
                }
                Text(detail).font(.subheadline).foregroundStyle(PhonePalette.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct PhoneProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var details: PhoneLocalProfile.Details
    @State private var selection: PhotosPickerItem?
    @State private var loading = false
    @State private var error: String?
    private var name: String { details.nickname.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !loading && !name.isEmpty && name.count <= 32 }

    var body: some View {
        Form {
            Section {
                let disclosure = NevenActionIcon.forward.image(16)
                PhotosPicker(selection: $selection, matching: .images) {
                    HStack {
                        Text("头像").foregroundStyle(PhonePalette.ink)
                        Spacer()
                        if loading { ProgressView() }
                        ProfilePortrait(name: name, image: details.portrait.flatMap { UIImage(data: $0) }, size: 44)
                        disclosure.foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("从照片中选择头像")
                .accessibilityIdentifier("phonePickPortrait")
                if details.portrait != nil {
                    Button("移除头像", role: .destructive) { details.portrait = nil }
                        .disabled(loading)
                }
                LabeledContent("昵称") {
                    TextField("输入昵称", text: $details.nickname)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("phoneNickname")
                }
            } footer: {
                if name.isEmpty || name.count > 32 {
                    Text("昵称请填写 1 至 32 个字。").foregroundStyle(PhonePalette.overdue)
                } else {
                    Text("头像和昵称仅保存在这台 iPhone 上。")
                }
            }
            .listRowBackground(PhonePalette.surface)
        }
        .scrollContentBackground(.hidden).background(PhonePalette.canvas)
        .navigationTitle("个人资料").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                NevenActionIcon.check.button("完成", action: save)
                    .disabled(!valid).accessibilityIdentifier("phoneProfileSave")
            }
        }
        .interactiveDismissDisabled(loading || details != PhoneLocalProfile.shared.details)
        .task(id: selection) {
            guard let selection else { return }
            loading = true
            defer {
                if !Task.isCancelled { loading = false; self.selection = nil }
            }
            do {
                guard let data = try await selection.loadTransferable(type: Data.self) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try Task.checkCancellation()
                let jpeg = try await Task.detached { try PhoneLocalProfile.thumbnail(data) }.value
                try Task.checkCancellation()
                details.portrait = jpeg
            } catch {
                if !Task.isCancelled { self.error = "无法读取这张照片，请重新选择。" }
            }
        }
        .alert("个人资料", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func save() {
        guard valid else { return }
        details.nickname = name
        do {
            try PhoneLocalProfile.shared.save(details)
            dismiss()
        } catch { self.error = "未能保存个人资料，请重试。" }
    }
}

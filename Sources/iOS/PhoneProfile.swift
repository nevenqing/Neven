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

struct PhoneProfileSheet: View {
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
                    Button { showingFlow = true } label: {
                        HStack {
                            row(flowTitle, value: "") { BrandMark().frame(width: 22, height: 22) }
                            Spacer(minLength: 0)
                            NevenActionIcon.forward.image(16).foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("phoneHome")
                    NavigationLink {
                        PhoneTrashView(store: store)
                    } label: {
                        row("最近删除", value: store.recentlyDeleted.isEmpty ? "" : String(store.recentlyDeleted.count)) {
                            NevenActionIcon.trash.image()
                        }
                    }.accessibilityIdentifier("phoneTrash")
                }.listRowBackground(PhonePalette.surface)

                Section {
                    NavigationLink {
                        PhoneSettingsView(store: store, sync: sync, watch: watch, today: today)
                    } label: {
                        row("设置", value: "") { NevenActionIcon.settings.image() }
                    }.accessibilityIdentifier("phoneSettings")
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

    private func row(_ title: String, value: String, @ViewBuilder icon: () -> some View) -> some View {
        LabeledContent {
            if !value.isEmpty {
                Text(value).font(.subheadline).foregroundStyle(PhonePalette.secondaryText)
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

/// First launch and the avatar use the same destinations and live status.
struct PhoneSettingsView: View {
    @ObservedObject var store: CaptureStore
    @ObservedObject var sync: CaptureFolderSync
    @ObservedObject var watch: PhoneWatchVoiceInbox
    @ObservedObject var today: PhoneTodayActivity
    private var model = CaptureModelSettingStatus()

    var body: some View {
        List {
            Section("收集与整理") {
                NavigationLink {
                    PhoneCaptureSettings()
                } label: {
                    item("快速收集", "按住录音、系统分享和轻点背面") {
                        NevenActionIcon.sources.image(22)
                    } status: { EmptyView() }
                }.accessibilityIdentifier("phoneCaptureSettings")
                NavigationLink {
                    CaptureModelSettingsView()
                } label: {
                    item("智能助手", "向记录提问、推荐分类和提取任务") {
                        AIEyeGlyph(size: 22)
                    } status: {
                        SettingStateLabel(model.summary)
                    }
                }.accessibilityIdentifier("phoneCaptureModelSettings")
                NavigationLink {
                    PhoneDiarySources(sync: sync)
                } label: {
                    item("自动日记", "由 Mac 定时生成，在这里选择手机来源") {
                        NevenModule.diary.glyph(22)
                    } status: {
                        // A sync folder alone cannot tell us whether the Mac schedule is on.
                        if sync.folderName == nil {
                            SettingStateLabel("未连接 Mac", tone: .quiet)
                        } else if sync.browseCatalog?.diary?.values.contains(where: { !$0.isEmpty }) == true {
                            SettingStateLabel("已收到日记", tone: .ok)
                        } else {
                            SettingStateLabel("未收到日记", tone: .quiet)
                        }
                    }
                }.accessibilityIdentifier("phoneDiarySources")
            }.listRowBackground(PhonePalette.surface)

            Section("设备与连接") {
                NavigationLink {
                    CaptureSyncSettings(sync: sync).phonePage
                } label: {
                    item("iCloud 同步", "在 iPhone 和 Mac 之间同步记录") {
                        NevenActionIcon.cloud.image(22)
                    } status: { SettingStateLabel(sync.settingsStatus) }
                }.accessibilityIdentifier("phoneSync")
                NavigationLink {
                    PhoneWatchVoiceList(inbox: watch)
                } label: {
                    item("手表录音", "设置录音手势，查看转写结果") {
                        NevenActionIcon.watch.image(22)
                    } status: {
                        if watch.isProcessing {
                            SettingStateLabel("转写中", tone: .choice)
                        } else if watch.pendingCount > 0 {
                            SettingStateLabel(String(watch.pendingCount) + " 条待处理", tone: .attention)
                        } else {
                            SettingStateLabel(watch.watchLink.rawValue, tone: watch.watchLink.ready ? .ok : .quiet)
                        }
                    }
                }.accessibilityIdentifier("phoneWatchVoice")
            }.listRowBackground(PhonePalette.surface)

            Section {
                NavigationLink {
                    PhoneTodaySettings(activity: today, records: store.records)
                } label: {
                    item("今日灵动岛", "在灵动岛和锁屏上查看今天的待办") {
                        NevenActionIcon.island.image(22)
                    } status: {
                        if today.mode == .off { SettingStateLabel("已关闭", tone: .quiet) }
                        else if today.issue != nil { SettingStateLabel("需检查", tone: .attention) }
                        else if today.stopped { SettingStateLabel("今日已停止", tone: .quiet) }
                        else { SettingStateLabel(today.mode.rawValue, tone: .choice) }
                    }
                }.accessibilityIdentifier("phoneIslandSettings")
            } header: {
                Text("偏好")
            } footer: {
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("括号清单 · iPhone 版 " + version).textSelection(.enabled)
                }
            }.listRowBackground(PhonePalette.surface)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.canvas)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .tint(PhonePalette.accent)
    }

    private func item(_ title: String, _ detail: String,
                      @ViewBuilder icon: () -> some View, @ViewBuilder status: () -> some View) -> some View {
        HStack(spacing: 12) {
            icon().frame(width: 24, height: 24).foregroundStyle(PhonePalette.icon).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(title).fixedSize()
                        Spacer(minLength: 6)
                        status().font(.subheadline).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                        status().font(.subheadline)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.body.weight(.medium)).foregroundStyle(PhonePalette.ink)
                Text(detail).font(.footnote).foregroundStyle(PhonePalette.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

private struct PhoneCaptureSettings: View {
    @AppStorage(BackTapGesture.swapKey) private var swapped = false

    var body: some View {
        List {
            Section {
                tip("写字或说话", "在笔记、任务或收藏里，轻点加号输入文字。按住加号，看到计时后说话，松开就能保存。", .add)
                tip("截图与系统分享", "分享截图或网页时，选择「括号清单」，再选择存为笔记、任务或收藏。", .share)
            } header: {
                Text("直接使用")
            }
            .listRowBackground(PhonePalette.surface)
            Section {
                NavigationLink {
                    BackTapGuide()
                } label: {
                    let two = BackTapGesture.double.label(swapped: swapped)
                    let three = BackTapGesture.triple.label(swapped: swapped)
                    tip("轻点背面", "绑定后，轻点两下存为" + two + "，三下存为" + three + "。", .tap)
                }.accessibilityIdentifier("phoneBackTap")
            } header: {
                Text("快捷指令")
            } footer: {
                Text("可在这里互换用途、添加指令并测试。")
            }
            .listRowBackground(PhonePalette.surface)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(PhonePalette.canvas)
        .navigationTitle("快速收集")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tip(_ title: String, _ detail: String, _ icon: NevenActionIcon) -> some View {
        HStack(alignment: .top, spacing: 12) {
            icon.image(22).frame(width: 24, height: 24)
                .foregroundStyle(PhonePalette.icon).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(PhonePalette.ink)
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

import SwiftUI
import UniformTypeIdentifiers

extension CaptureFolderSync {
    var settingsStatus: SettingStatus {
        #if os(iOS)
        Self.describe(state, transfer: transfer, configured: folderName != nil, peer: "Mac")
        #else
        Self.describe(state, transfer: transfer, configured: folderName != nil, peer: "iPhone")
        #endif
    }

    /// An update read from the other device is not evidence that it has read ours.
    static func describe(_ state: State, transfer: CaptureTransfer, configured: Bool, peer: String) -> SettingStatus {
        switch state {
        case .failed: return .init("同步失败", tone: .failure)
        case .ready: return .init(configured ? "等待检查" : "仅本机")
        case .syncing: return .init("正在同步", tone: .choice)
        case .finished:
            switch transfer.phase {
            case .uploadError: return .init("上传失败", tone: .failure)
            case .downloadError: return .init("下载失败", tone: .failure)
            case .uploading: return .init("等待上传")
            case .downloading: return .init("正在下载", tone: .choice)
            case .idle: break
            }
            if transfer.receivedReply { return .init("双向同步已验证", tone: .ok) }
            if !transfer.readCounterpart { return .init("等待 \(peer) 连接") }
            if transfer.verificationStarted != nil { return .init("等待 \(peer) 回复") }
            return .init("已接收 · 待验证")
        }
    }
}

struct CaptureSyncSettings: View {
    @ObservedObject var sync: CaptureFolderSync
    @State private var choosingFolder = false
    @State private var pendingFolder: URL?
    @State private var confirmDisconnect = false
    @State private var folderError: String?
    #if DOT_CLOUD
    @State private var switchingToCloud = false
    @State private var reverting = false
    #endif

    private var isSyncing: Bool { sync.state == .syncing }
    private var showVerification: Bool {
        if case .failed = sync.state { return false }
        return sync.hasPeerSnapshot != nil
    }
    #if os(iOS)
    private let peer = "Mac"
    private let counterpartPath = "在 Mac 点头像 → 设置 → iCloud 同步"
    #else
    private let peer = "iPhone"
    private let counterpartPath = "在 iPhone 点侧栏头像 → 设置 → iCloud 同步"
    #endif

    var body: some View {
        Form {
            #if DOT_CLOUD
            cloudSettings
            #else
            if let name = sync.folderName { connection(name) } else { setup }
            #endif
            #if os(macOS)
            Section("Apple Watch") {
                DisclosureGroup("手表录音如何同步？") {
                    Text("在配对的手表上打开括号清单并允许使用麦克风，也可以从表盘开始录音。离线录音会在重新连接后传给 iPhone。")
                    Text("转写需要 iOS 26 或更高版本和中文语音资源。要在后台接收录音，请允许括号清单在后台刷新。")
                    Text("在 iPhone 点侧栏头像 → 设置 → 手表录音，查看转写进度。转写结果会作为笔记或任务同步到 Mac。")
                }
            }
            #endif
        }
        .formStyle(.grouped)
        #if DOT_CLOUD
        .confirmationDialog("切换到 iCloud 同步？", isPresented: $switchingToCloud, titleVisibility: .visible) {
            Button("切换并合并") { sync.setCloudKitEnabled(true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机将停止更新旧文件夹，保留其中的文件。请确认旧版内容已同步，再在另一台设备上开启 iCloud 同步。")
        }
        .confirmationDialog("恢复旧版文件夹同步？", isPresented: $reverting, titleVisibility: .visible) {
            Button("恢复并合并") { sync.resumeLegacyFolder() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机将停止更新 iCloud 私有库，把当前内容与原文件夹合并。请确保该文件夹仅限本人访问。")
        }
        #endif
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                if let issue = CaptureFolderExchange.selectionIssue(url) { folderError = issue }
                else { pendingFolder = url }
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure: folderError = "请在 iCloud 云盘里选择一个文件夹后重试。"
            }
        }
        .alert("连接所选同步文件夹？", isPresented: Binding(
            get: { pendingFolder != nil },
            set: { if !$0 { pendingFolder = nil } }
        ), presenting: pendingFolder) { folder in
            Button("连接并合并") { sync.connect(to: folder) }
            Button("取消", role: .cancel) {}
        } message: { folder in
            Text("将任务、笔记、收藏、附件、分类和日记（含本机补记、全天录音摘录和待采纳的补充）与「\(folder.lastPathComponent)」中的记录合并，并验证双向同步。能访问此文件夹的人也能查看这些内容。")
        }
        .confirmationDialog("断开本机同步？", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("断开同步", role: .destructive, action: sync.disconnect)
            Button("取消", role: .cancel) {}
        } message: {
            #if os(iOS)
            Text("保留本机的任务、笔记、收藏和云盘中的同步文件。此设备将不再显示同步日记。\(sync.pendingDiary.isEmpty ? "" : "还有日记补记等待 Mac 接收，建议先完成同步。")")
            #else
            Text("本机记录和云盘中的同步文件会保留。其他已连接设备仍可访问这些文件。")
            #endif
        }
        .alert("请重新选择文件夹", isPresented: Binding(
            get: { folderError != nil }, set: { if !$0 { folderError = nil } }
        ), presenting: folderError) { _ in
            Button("重新选择") { choosingFolder = true }
            Button("取消", role: .cancel) {}
        } message: { issue in Text(issue) }
    }

    #if DOT_CLOUD
    private var supportsCloud: Bool {
        #if BRACKET_PUBLIC_CN
        PublicEdition.supportsCloud
        #else
        true
        #endif
    }

    @ViewBuilder private var cloudSettings: some View {
        let legacyActive = !sync.usingCloudKit && sync.folderName != nil
        Section {
            Toggle("iCloud 同步", isOn: Binding(get: { sync.usingCloudKit }, set: { enabled in
                if enabled && legacyActive { switchingToCloud = true }
                else { sync.setCloudKitEnabled(enabled) }
            }))
            .accessibilityIdentifier("cloudKitEnabled")
            .disabled(isSyncing || !supportsCloud)
            if sync.usingCloudKit {
                LabeledContent("同步状态") { SettingStateLabel(sync.settingsStatus) }
                    .accessibilityIdentifier("syncConnectionState")
                if case .finished(let date) = sync.state {
                    LabeledContent("上次同步", value: date.formatted(date: .abbreviated, time: .shortened))
                }
                if case .failed(let message) = sync.state {
                    NevenActionIcon.warning.label(message).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(sync.settingsStatus.tone == .failure ? "重试同步" : "立即同步", action: sync.syncNow)
                        .disabled(isSyncing)
                        .accessibilityIdentifier("syncNow")
                    if isSyncing { ProgressView().controlSize(.small) }
                }
            }
        } footer: {
            if !supportsCloud {
                Text("此版本仅在本机保存记录。")
            } else if legacyActive {
                Text("正在使用旧版文件夹同步。开启后会切换到当前 Apple 账户的私有库。")
            } else if sync.usingCloudKit {
                if !sync.transfer.readCounterpart {
                    Text("在 \(peer) 上登录同一 Apple 账户，并在「设置 → iCloud 同步」中开启。无需选择文件夹。")
                } else {
                    Text("资料保存在你的 iCloud 私有库。关闭后，本机和云端的内容都会保留。")
                }
            } else {
                Text("开启后，本机的笔记、任务、收藏、附件、分类和日记会与当前 Apple 账户的私有库合并。")
            }
        }
        if sync.usingCloudKit && showVerification {
            Section {
                if let date = sync.transfer.verificationStarted {
                    LabeledContent(sync.transfer.receivedReply ? "已收到 \(peer) 的回复" : "等待 \(peer) 回复",
                                   value: date.formatted(date: .abbreviated, time: .shortened))
                }
                Button(sync.transfer.verificationStarted == nil ? "验证双向同步" : "重新验证", action: sync.verifyConnection)
                    .disabled(isSyncing)
                    .accessibilityIdentifier("verifySyncConnection")
            } header: {
                Text("双向验证")
            } footer: {
                Text("同时打开两端应用即可验证连接。验证不会添加笔记，也不代表所有内容已同步。")
            }
        }
        #if !BRACKET_PUBLIC_CN
        if legacyActive, let name = sync.folderName {
            connection(name)
        } else if let name = sync.legacyFolderName {
            Section {
                DisclosureGroup("旧版同步") {
                    LabeledContent("原文件夹", value: name)
                    Button("恢复文件夹同步…") { reverting = true }.disabled(isSyncing)
                }
            }
        } else if !sync.usingCloudKit {
            Section {
                DisclosureGroup("从旧版迁移") {
                    Text("如有旧版未合并的内容，先连接原来的私人文件夹，完成同步后再开启 iCloud 同步。")
                    Button("选择原文件夹…") { choosingFolder = true }
                        .accessibilityIdentifier("chooseSyncFolder")
                    if case .failed(let issue) = sync.state {
                        NevenActionIcon.warning.label(issue).foregroundStyle(.orange)
                    }
                }
            }
        }
        #endif
    }
    #endif

    private var setup: some View {
        Section {
            Text("仅保存在本机也可以正常使用。需要跨设备查看时，再连接 iCloud 云盘。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            step(1, "选择私人文件夹", "在 iCloud 云盘新建「括号清单」。如果另一台设备已连接，直接选择它用的文件夹。")
            Button("选择 iCloud 云盘文件夹…") { choosingFolder = true }
                .accessibilityIdentifier("chooseSyncFolder")
            if case .failed(let issue) = sync.state {
                NevenActionIcon.warning.label(issue).foregroundStyle(.orange)
            }
            step(2, "在 \(peer) 上选同一个文件夹", counterpartPath + "。请选原文件夹，跳过里面自动生成的「随手记同步数据」。")
            step(3, "验证双向同步", "让两端都打开括号清单。收到对方回复后，这里会显示结果，无需创建测试笔记。")
        } header: {
            Text("通过 iCloud 云盘同步")
        } footer: {
            Text("首次连接会合并已有内容。请勿选择与他人共享的文件夹。")
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(String(number))
                .font(.caption.weight(.semibold)).foregroundStyle(.tint)
                .frame(width: 21, height: 21).background(.tint.opacity(0.1), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func connection(_ name: String) -> some View {
        Section {
            LabeledContent("文件夹同步") { SettingStateLabel(sync.settingsStatus) }
                .accessibilityIdentifier("syncConnectionState")
            LabeledContent("同步文件夹", value: name)
            switch sync.state {
            case .ready, .syncing: EmptyView()
            case .finished(let date):
                LabeledContent("本机上次写入", value: date.formatted(date: .omitted, time: .shortened))
            case .failed(let message):
                NevenActionIcon.warning.label(message).foregroundStyle(.red)
            }
            HStack {
                Button(sync.settingsStatus.tone == .failure ? "重试同步" : "立即同步", action: sync.syncNow)
                    .disabled(isSyncing)
                    .accessibilityIdentifier("syncNow")
                if isSyncing { ProgressView().controlSize(.small) }
            }
        } footer: {
            if case .failed = sync.state {
                Text("若需换文件夹或重新授权，请先断开本机同步，再重新选择。")
            }
        }
        if showVerification {
            Section {
                verification(name)
                Button(sync.transfer.verificationStarted == nil ? "验证双向同步" : "重新验证", action: sync.verifyConnection)
                    .disabled(isSyncing)
                    .accessibilityIdentifier("verifySyncConnection")
            } header: {
                Text("双向验证")
            } footer: {
                Text("验证只确认两端能交换文件。最新记录可能仍在传输。")
            }
        }
        Section {
            Button("断开本机同步", role: .destructive) { confirmDisconnect = true }
                .disabled(isSyncing)
        } footer: {
            Text("两端同时编辑时会尝试合并，无法合并的正文或附件改动可能生成副本。")
        }
    }

    @ViewBuilder private func verification(_ name: String) -> some View {
        let status = sync.transfer
        if status.receivedReply, let date = status.verificationStarted {
            NevenActionIcon.done.label("已收到 \(peer) 的验证回复").foregroundStyle(.green)
            LabeledContent("上次发起验证", value: date.formatted(date: .abbreviated, time: .shortened))
        } else if status.readCounterpart {
            NevenActionIcon.done.label("已读取 \(peer) 的同步文件")
            if let requested = status.verificationStarted {
                NevenActionIcon.clock.label("等待 \(peer) 回复").foregroundStyle(.secondary)
                if Date().timeIntervalSince(requested) > 120 {
                    Text("若一直未收到回复，请确认两端已更新，并检查 iCloud 云盘是否暂停同步。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Text("请打开两端最新版的括号清单，保持联网。").font(.callout).foregroundStyle(.secondary)
        } else {
            NevenActionIcon.clock.label("还没读到 \(peer) 的同步文件")
            Text("\(counterpartPath)，选择 iCloud 云盘里的「\(name)」，保持两端都打开。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#if os(iOS)
extension CaptureSyncSettings {
    var phonePage: some View {
        self.navigationTitle("iCloud 同步").navigationBarTitleDisplayMode(.inline)
    }

    func phoneSheet(isPresented: Binding<Bool>) -> some View {
        NavigationStack {
            phonePage.toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { isPresented.wrappedValue = false }
                }
            }
        }
    }
}
#endif

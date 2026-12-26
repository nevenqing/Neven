import SwiftUI
import UniformTypeIdentifiers

struct CaptureSyncSettings: View {
    @ObservedObject var sync: CaptureFolderSync
    @State private var choosingFolder = false
    @State private var pendingFolder: URL?
    @State private var confirmDisconnect = false
    @State private var folderError = false

    private var isSyncing: Bool { sync.state == .syncing }
    #if os(iOS)
    private let otherDevice = "在 Mac 点头像 → 连接与设置 → 同步与设备，选择同一个文件夹。"
    #else
    private let otherDevice = "在 iPhone 打开 括号清单，点侧栏头像 → 同步，选择同一个文件夹。"
    #endif

    private var folderHint: String {
        if sync.folderName == nil {
            return "首次连接会合并已有内容。能访问该文件夹的人也能查看其中的记录和附件。"
        }
        if case .failed = sync.state {
            return "可点「立即同步」重试。若需更换文件夹或重新授权，请先断开本机同步，再选择文件夹。"
        }
        if sync.hasPeerSnapshot == true {
            return "打开 括号清单 时自动检查更新。其他设备何时收到最新内容取决于云盘传输和应用运行状态。"
        }
        return otherDevice + "请勿选自动生成的「随手记同步数据」子文件夹。"
    }

    @ViewBuilder private var transferStatus: some View {
        switch sync.transfer.phase {
        case .uploadError:
            Text("本机已保存，iCloud 暂时无法上传").foregroundStyle(.orange)
        case .downloadError:
            Text("iCloud 暂时无法下载其他设备的更新").foregroundStyle(.orange)
        case .uploading:
            NevenActionIcon.clock.label("本机已保存，等待 iCloud 上传").foregroundStyle(.secondary)
        case .downloading:
            NevenActionIcon.clock.label("正在下载其他设备的更新").foregroundStyle(.secondary)
        case .idle:
            if let date = sync.transfer.peerModified {
                LabeledContent("其他设备的同步文件", value: date.formatted(date: .abbreviated, time: .shortened))
            } else if let seen = sync.hasPeerSnapshot {
                (seen ? NevenActionIcon.done : .clock).label(seen ? "已读取其他设备的同步文件" : "尚未发现其他设备的同步文件")
                    .foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        Form {
            Section {
                if let name = sync.folderName {
                    LabeledContent("同步文件夹", value: name)
                } else {
                    NevenActionIcon.cloud.label("通过 iCloud 云盘同步")
                        .font(.headline)
                    Text("在 iCloud 云盘中选择或新建一个私人文件夹，例如「括号清单」。")
                    Text(otherDevice)
                        .foregroundStyle(.secondary)
                }
                switch sync.state {
                case .ready: EmptyView()
                case .syncing:
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在检查同步文件…")
                    }
                case .finished(let date):
                    LabeledContent("本机最近检查", value: date.formatted(date: .omitted, time: .shortened))
                    transferStatus
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                }
                if sync.folderName == nil {
                    Button("选择 iCloud 云盘文件夹…") { choosingFolder = true }
                        .disabled(isSyncing)
                }
            } footer: {
                Text(folderHint)
            }
            if sync.folderName != nil {
                Section {
                    Button("立即同步", action: sync.syncNow)
                    Button("断开本机同步", role: .destructive) { confirmDisconnect = true }
                } footer: {
                    Text("两端同时编辑时会尝试合并，无法合并的正文或附件改动可能生成副本。")
                }
                .disabled(isSyncing)
            }
            #if os(macOS)
            Section("Apple Watch") {
                DisclosureGroup("手表录音如何同步？") {
                    Text("在配对的手表上打开 括号清单 并允许使用麦克风，也可以从表盘开始录音。离线录音会在重新连接后传给 iPhone。")
                    Text("转写需要 iOS 26 或更高版本和中文语音资源。要在后台接收录音，请允许 括号清单 在后台刷新。")
                    Text("在 iPhone 点侧栏头像 → 手表录音，查看转写进度。转写结果会作为笔记或任务同步到 Mac。")
                }
            }
            #endif
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): pendingFolder = url
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure: folderError = true
            }
        }
        .alert("连接所选同步文件夹？", isPresented: Binding(
            get: { pendingFolder != nil },
            set: { if !$0 { pendingFolder = nil } }
        ), presenting: pendingFolder) { folder in
            Button("连接并合并") { sync.connect(to: folder) }
            Button("取消", role: .cancel) {}
        } message: { folder in
            Text("括号清单 会将任务、笔记、收藏、附件、分类和日记（含待采纳的补充）与「\(folder.lastPathComponent)」中的记录合并。请确认这是私人文件夹，能访问它的人也能查看这些内容。")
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
        .alert("无法选择同步文件夹", isPresented: $folderError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请在 iCloud 云盘里选择一个文件夹后重试。")
        }
    }
}

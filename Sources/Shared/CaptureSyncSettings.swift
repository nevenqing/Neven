import SwiftUI
import UniformTypeIdentifiers

struct CaptureSyncSettings: View {
    @ObservedObject var sync: CaptureFolderSync
    @State private var choosingFolder = false
    @State private var pendingFolder: URL?
    @State private var confirmDisconnect = false
    @State private var folderError = false

    private var isSyncing: Bool { sync.state == .syncing }

    var body: some View {
        Form {
            Section {
                if let name = sync.folderName {
                    LabeledContent("同步文件夹", value: name)
                }
                switch sync.state {
                case .ready:
                    if sync.folderName == nil {
                        Button("选择 iCloud 云盘文件夹…") { choosingFolder = true }
                    }
                case .syncing:
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在同步")
                    }
                case .finished(let date):
                    LabeledContent("最近同步", value: date.formatted(date: .omitted, time: .shortened))
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                    if sync.folderName == nil {
                        Button("重新选择文件夹…") { choosingFolder = true }
                    }
                }
                if sync.folderName != nil {
                    Button("立即同步", action: sync.syncNow).disabled(isSyncing)
                    Button("断开本机同步", role: .destructive) { confirmDisconnect = true }.disabled(isSyncing)
                }
            } footer: {
                Text("请在 Mac 和 iPhone 上选择同一个私人 iCloud 云盘文件夹。同步内容包括任务、笔记、收藏、附件、分类和日记（含待采纳的补充）。")
            }
            if sync.folderName != nil {
                Section {
                    Text("打开应用时自动检查更新。两端同时编辑时会尝试合并，无法合并的正文或附件改动可能生成副本。")
                        .foregroundStyle(.secondary)
                }
            }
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
            Text("Neven 会将任务、笔记、收藏、附件、分类和日记写入「\(folder.lastPathComponent)」，并合并其中已有的同步数据。能访问此文件夹的人也可能看到这些内容。请确认这是你的私人文件夹。")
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

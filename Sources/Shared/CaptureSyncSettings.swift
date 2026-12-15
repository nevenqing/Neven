import SwiftUI
import UniformTypeIdentifiers

struct CaptureSyncSettings: View {
    @ObservedObject var sync: CaptureFolderSync
    @State private var choosingFolder = false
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
                Text("在 Mac 和 iPhone 上选择同一个私人 iCloud 云盘文件夹。Neven 会合并任务、笔记和收藏及其附件。")
            }
            if sync.folderName != nil {
                Section {
                    Text("打开应用时自动检查更新。同一条记录在两端都改动过时，以最后保存的版本为准。")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): sync.connect(to: url)
            case .failure: folderError = true
            }
        }
        .confirmationDialog("断开本机同步？", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("断开同步", role: .destructive, action: sync.disconnect)
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机和 iCloud 云盘中的记录会保留。")
        }
        .alert("无法选择同步文件夹", isPresented: $folderError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请在 iCloud 云盘里选择一个文件夹后重试。")
        }
    }
}

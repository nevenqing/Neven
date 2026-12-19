import SwiftUI
import UniformTypeIdentifiers

struct ExternalTaskPreview: View {
    let request: CodexTaskRequest
    let confirm: (URL?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL?
    @State private var choosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.target.action).font(.headline)
            Text(request.record.taskDisplayTitle).lineLimit(3)
            if let text = request.record.taskMarkdown, !text.isEmpty {
                Text(text).lineLimit(4).foregroundStyle(.secondary)
            }
            if let link = request.record.link {
                Text(link.absoluteString).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            if !request.attachmentNames.isEmpty {
                Label(request.attachmentNames.joined(separator: "、"), systemImage: "paperclip")
                    .lineLimit(3).font(.callout)
                Text("包含全部附件的本机路径。").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            if request.needsReconfirmation {
                Text("拖动期间任务已更新，请核对最新内容。").foregroundStyle(.orange)
            }
            if request.target.opensDraft {
                Text("会替换剪贴板。打开\(request.target.name)后按 ⌘V 粘贴，再确认发送。")
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("工作目录")
                    Spacer()
                    Button(folder?.lastPathComponent ?? "此任务专用文件夹") { choosing = true }
                        .lineLimit(1).help(folder?.path ?? "选择文件夹")
                    if folder != nil {
                        Button { folder = nil } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.plain).accessibilityLabel("恢复默认目录")
                    }
                }
                Text("使用 WorkBuddy 默认权限执行，可能修改工作目录中的文件。点任务下方的状态查看本次结果，退出 NowDot 后不保留回复。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.target.opensDraft ? "复制并打开" : "开始执行") { confirm(folder) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(18).frame(width: 350)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) {
            if case .success(let url) = $0 { folder = url }
        }
    }
}

struct BuddyTaskStatus: View {
    let run: CodexTaskHandoff.BuddyRun
    let stop: () -> Void
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label("WorkBuddy · " + (run.result == nil ? "执行中" : run.failed ? "需核对" : "查看结果"),
                  systemImage: run.result == nil ? "clock" : run.failed ? "exclamationmark.circle" : "text.bubble")
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 7).frame(height: 20)
                .background(.tint.opacity(0.09), in: Capsule())
        }
        .buttonStyle(.plain).foregroundStyle(run.failed ? Color.orange : Color.accentColor)
        .padding(.bottom, 6)
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("WorkBuddy").font(.headline)
                if let result = run.result {
                    ScrollView { Text(verbatim: result).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 280)
                } else {
                    HStack { ProgressView().controlSize(.small); Text("正在执行…"); Spacer(); Button("停止") { stop() } }
                }
                Button("打开工作目录") { NSWorkspace.shared.open(run.folder) }.buttonStyle(.link)
            }.padding(18).frame(width: 360)
        }
    }
}

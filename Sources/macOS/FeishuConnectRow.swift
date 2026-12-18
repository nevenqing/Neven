import SwiftUI
import CoreImage.CIFilterBuiltins

@MainActor
struct FeishuConnectRow: View {
    @Binding var document: String
    let changed: () -> Void
    @ObservedObject private var account = FeishuConnection.shared
    @ObservedObject private var schedule = WeChatJournalSchedule.shared
    @State private var disconnecting = false
    @State private var error: String?
    @State private var editDocument = false

    private var hasDocument: Bool { !document.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var existing: Bool { account.mode == .native }
    private var usingPrevious: Bool {
        account.mode == .legacy && FeishuAccountChatClient.findExecutable() != nil
    }
    private var ready: Bool { existing && !account.requiresLogin && (!hasDocument || account.documentAccess) }
    private var time: String { String(format: "%02d:%02d", schedule.minuteOfDay / 60, schedule.minuteOfDay % 60) }
    private var usingFeishu: Bool { schedule.enabled && schedule.sources.usesFeishu }
    private var status: String {
        if account.requiresLogin { return "需要重新授权" }
        if existing && hasDocument && !account.documentAccess { return "文档需要额外授权" }
        if existing { return "飞书已连接" }
        if account.hasClient { return "待确认账号权限" }
        if usingPrevious { return "正在使用原连接" }
        return "尚未连接"
    }
    private var action: String {
        if existing { return "重新授权" }
        if account.hasClient { return "继续授权" }
        return "连接飞书"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: ready ? "checkmark.circle.fill" : "bubble.left.and.bubble.right")
                .font(.title3).foregroundStyle(ready ? Color.green : Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(status).fontWeight(.medium)
                if usingFeishu { Text("每天 \(time) 生成昨天的日记").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if ready {
                if !usingFeishu { Button("开启自动日记…") { showSchedule = true } }
                Menu {
                    Button("重新授权") { start() }
                    Button("断开此 Mac 的飞书日记…", role: .destructive) { disconnecting = true }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("管理飞书日记")
            } else {
                Button(action) { start() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("connectFeishuDiary")
                if account.hasClient {
                    Button("断开…") { disconnecting = true }.controlSize(.small)
                }
            }
        }
        .popover(isPresented: $showSchedule) { JournalScheduleSettings(schedule: schedule) }
        .sheet(isPresented: Binding(get: { account.busy }, set: { if !$0 { account.cancel() } })) {
            FeishuPermissionSheet(account: account)
        }
        .confirmationDialog("断开这台 Mac 的飞书日记？", isPresented: $disconnecting, titleVisibility: .visible) {
            Button("断开连接", role: .destructive) {
                do {
                    try account.disconnect()
                    schedule.excludeFeishu()
                    error = nil
                    changed()
                } catch { self.error = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("移除本机连接凭证，停止自动读取飞书。已生成的日记、微信来源和飞书收藏会保留。若要撤销飞书端的授权，请在飞书中管理应用。")
        }
        if !ready {
            VStack(alignment: .leading, spacing: 4) {
                if !account.hasClient {
                    Text("初次连接需在飞书中确认创建专用应用，再授权读取。")
                }
                if usingPrevious { Text("连接成功前会沿用现有设置。") }
                if !usingFeishu && !existing {
                    Text("连接后每天 \(time) 自动整理昨天的飞书内容，相关文字将交给 Codex 生成日记。")
                } else {
                    Text("授权可自动续期。开启自动日记时，相关文字会交给 Codex 整理。")
                }
            }.foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if let message = error ?? account.warning {
            Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        DisclosureGroup("优先读取日记文档（可选）", isExpanded: $editDocument) {
            TextField("日记文档", text: $document, prompt: Text("飞书 docx 或 wiki 链接"))
                .accessibilityIdentifier("journalFeishuDocument")
                .onChange(of: document) { _, _ in changed() }
            Text("有文档时会额外申请文档、知识库和会议引用的读取权限。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @State private var showSchedule = false

    private func start() {
        error = nil
        let initial = (schedule.enabled, schedule.sources)
        let firstConnection = !existing
        account.connect(document: hasDocument) {
            changed()
            // Never reset the clock or drop WeChat. Do not override changes
            // made separately while the user was on the authorization page.
            if firstConnection && initial == (schedule.enabled, schedule.sources) {
                schedule.includeFeishu()
            }
        }
    }
}

@MainActor
private struct FeishuPermissionSheet: View {
    @ObservedObject var account: FeishuConnection
    @State private var qr: NSImage?

    var body: some View {
        VStack(spacing: 14) {
            if let step = account.challenge {
                Text(step.registering ? "在飞书确认应用" : "允许读取日记来源")
                    .font(.title2.bold())
                Text(step.registering ? "请用自己的飞书账号确认专用应用和权限范围。确认后，这里会自动切换到账号授权。"
                     : "请使用同一个飞书账号确认授权。以后每天自动读取，无需每天扫码。")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let qr {
                    Image(nsImage: qr).interpolation(.none).resizable()
                        .frame(width: 174, height: 174).padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel("用飞书扫描连接二维码")
                }
                if let code = step.code { Text(code).font(.title3.monospaced()) }
                Link("在浏览器中打开飞书", destination: step.url)
                HStack {
                    ProgressView().controlSize(.small)
                    Text("等待飞书确认…").foregroundStyle(.secondary)
                }
            } else {
                ProgressView().controlSize(.small)
                Text("正在连接飞书…")
            }
            Button("取消") { account.cancel() }.keyboardShortcut(.cancelAction)
        }
        .padding(26).frame(width: 380).frame(minHeight: 390)
        .onChange(of: account.challenge?.url, initial: true) { _, url in
            qr = nil
            guard let url else { return }
            let generator = CIFilter.qrCodeGenerator()
            generator.message = Data(url.absoluteString.utf8)
            generator.correctionLevel = "M"
            if let image = generator.outputImage?.transformed(by: .init(scaleX: 5, y: 5)),
               let cg = CIContext().createCGImage(image, from: image.extent) {
                qr = NSImage(cgImage: cg, size: .zero)
            }
        }
    }
}

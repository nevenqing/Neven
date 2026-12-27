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
    private var usingPrevious: Bool { account.mode == .legacy }
    private var needsAuthorization: Bool {
        account.mode == .disconnected || account.requiresLogin || account.health == .needsLogin ||
            account.health == .missingTool || (existing && hasDocument && !account.documentAccess)
    }
    private var ready: Bool {
        account.health == .verified && !account.requiresLogin && (!existing || !hasDocument || account.documentAccess)
    }
    private var status: String {
        if account.health == .differentAccount { return "请切回原飞书账号" }
        if account.requiresLogin || account.health == .needsLogin { return "需要重新授权" }
        if existing && hasDocument && !account.documentAccess { return "文档需要额外授权" }
        if account.checking { return "正在检查飞书连接…" }
        switch account.health {
        case .verified: return existing ? "飞书已连接" : "原连接已验证"
        case .unavailable: return "暂时无法验证飞书连接"
        case .missingTool: return "原连接工具不可用"
        default: break
        }
        if account.hasClient && !existing { return "待确认账号权限" }
        return account.mode == .disconnected ? "尚未连接" : "飞书连接待验证"
    }
    private var action: String {
        if usingPrevious { return "改用应用内授权…" }
        if existing { return "重新授权" }
        if account.hasClient { return "继续授权" }
        return "连接飞书"
    }

    var body: some View {
        HStack(spacing: 10) {
            (ready ? NevenActionIcon.done : .messages).image(19)
                .font(.title3).foregroundStyle(ready ? Color.green : Color.accentColor)
            Text(status).fontWeight(.medium)
            Spacer()
            if account.checking {
                ProgressView().controlSize(.small)
            } else if !needsAuthorization {
                if !ready {
                    Button("检查连接") { check() }
                }
                Menu {
                    if ready { Button("检查连接") { check() } }
                    Button(existing ? "重新授权" : "改用应用内授权…") { start() }
                    if existing || account.hasClient {
                        Button("断开此 Mac 的飞书日记…", role: .destructive) { disconnecting = true }
                    }
                } label: { NevenActionIcon.more.control() }
                .workspaceIconMenu()
                .accessibilityLabel("管理飞书日记")
            } else {
                Button(action) { start() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("connectFeishuDiary")
                if usingPrevious {
                    Button("重新检查") { check() }.controlSize(.small)
                } else if account.hasClient {
                    Button("断开…") { disconnecting = true }.controlSize(.small)
                }
            }
        }
        .task {
            if schedule.enabled && schedule.sources.usesFeishu {
                await account.maintainJournalConnection()
            }
        }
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
        if !account.checking {
            Group {
                if ready && !usingPrevious {
                    Text("启用飞书来源后会自动续期。授权被撤销或失效时，需重新确认。")
                } else if ready {
                    Text("继续使用原有工具的登录状态。可在右侧菜单改用应用内授权。")
                } else if account.health == .unavailable {
                    Text(schedule.enabled && schedule.sources.usesFeishu ? "已保留连接，将自动重试。" : "已保留连接，请稍后重试。")
                } else if usingPrevious && (account.health == .needsLogin || account.health == .differentAccount) {
                    Text("请在原连接中登录同一飞书账号，再检查连接。")
                } else if usingPrevious && account.health == .missingTool {
                    Text("未找到原来的飞书工具。可直接在这里授权，或恢复原工具后重新检查。")
                } else if usingPrevious && account.health == .unchecked {
                    Text("检查连接只核对账号，不读取消息和日程。")
                } else if account.mode == .disconnected && account.hasClient {
                    Text("已创建应用。用刚才的飞书账号继续授权即可。")
                } else if account.mode == .disconnected {
                    Text("无需安装命令行工具。用同一飞书账号先确认创建应用，再允许读取。部分组织需要管理员审批。")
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

    private func check() {
        Task { await account.maintainJournalConnection(force: true) }
    }

    private func start() {
        error = nil
        account.connect(document: hasDocument) { changed() }
    }
}

@MainActor
private struct FeishuPermissionSheet: View {
    @ObservedObject var account: FeishuConnection
    @State private var qr: NSImage?

    var body: some View {
        VStack(spacing: 14) {
            if let step = account.challenge {
                Text(step.registering ? "确认日记应用" : "授权读取飞书")
                    .font(.title2.bold())
                Text(step.registering ? "用飞书扫码，确认「括号清单日记」及权限范围。完成后会自动进入账号授权。如需审批，请联系组织管理员。"
                     : "用同一个飞书账号扫码并允许读取。完成后回到这里，点「检查昨天」核对结果。")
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

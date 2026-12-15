import SwiftUI

struct FeishuSettingsView: View {
    @ObservedObject var inbox: FeishuInbox
    @State private var identity: FeishuIdentity = .account
    @State private var appID = ""
    @State private var chatID = ""
    @State private var secret = ""
    @State private var setupError: String?

    var body: some View {
        VStack(spacing: 0) {
            connectionForm
            Divider()
            connectionActions
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(.bar)
        }
        .tint(SuishouTheme.accent)
        .onAppear {
            identity = inbox.configuration?.resolvedIdentity ?? .account
            appID = inbox.configuration?.appID ?? ""
            chatID = inbox.configuration?.chatID ?? ""
        }
    }

    private var connectionForm: some View {
        Form {
            Section {
                Picker("连接方式", selection: $identity) {
                    ForEach(FeishuIdentity.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                if identity == .bot {
                    TextField("应用 ID", text: $appID, prompt: Text("cli_…"))
                    SecureField("应用密钥", text: $secret, prompt: Text(inbox.configuration == nil ? "App Secret" : "留空沿用已保存的密钥"))
                }
                TextField("会话 ID", text: $chatID, prompt: Text("oc_…"))
            } header: {
                Text("飞书连接").font(.system(size: 17, weight: .semibold))
            } footer: {
                Text(identity == .account
                     ? "同步指定会话里成员和机器人发来的文字、链接和附件。通过 iPhone 快捷指令发到群里的链接也会存入收藏。"
                     : "使用自建应用读取它有权访问的会话，收集成员和机器人发来的文字、链接和附件。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                HStack(spacing: 14) {
                    activityTime("最近检查", date: inbox.lastCheckedAt, empty: "尚未检查")
                    Divider()
                    activityTime("最近存入", date: inbox.lastCapturedAt, empty: "尚无记录")
                }
            } header: {
                Text("同步状态").font(.system(size: 17, weight: .semibold))
            }
        }
        .font(.system(size: 13))
        .formStyle(.grouped)
    }

    private var connectionActions: some View {
        HStack(spacing: 8) {
            Text(setupError ?? inbox.status)
                .foregroundStyle(setupError == nil ? Color.secondary : .red)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if inbox.configuration != nil {
                Button("断开") {
                    inbox.disconnect()
                    secret = ""
                    setupError = nil
                }
            }
            Button(inbox.configuration == nil ? "开启同步" : "更新连接") {
                do {
                    try inbox.configure(appID: appID, secret: secret, chatID: chatID, identity: identity)
                    secret = ""
                    setupError = nil
                } catch {
                    setupError = error.localizedDescription
                }
            }
            .buttonStyle(.borderedProminent)
            .fixedSize()
            .disabled(chatID.isEmpty || (identity == .bot && appID.isEmpty))
        }
        .font(.system(size: 13))
    }

    private func activityTime(_ title: String, date: Date?, empty: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(date?.formatted(date: .abbreviated, time: .standard) ?? empty)
                .font(.system(size: 13))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct FeishuAttachmentStatus: View {
    let receipt: FeishuMediaReceipt?
    var body: some View {
        if let receipt {
            ForEach(receipt.items.filter(\.needsDownload)) { item in
                HStack(spacing: 6) {
                    Image(systemName: item.lastError == nil ? "arrow.down.circle" : "exclamationmark.circle")
                        .font(.system(size: 14))
                        .accessibilityHidden(true)
                    Text(item.lastError.map { "\(item.title) · \($0)" } ?? "\(item.title) · 等待下载")
                        .lineLimit(2)
                    if item.lastError != nil {
                        Button("重试") {
                            NotificationCenter.default.post(name: FeishuInbox.retryNotification, object: nil,
                                                            userInfo: ["messageID": receipt.messageID, "key": item.key])
                        }.buttonStyle(.link)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
    }
}

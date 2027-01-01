import SwiftUI

@MainActor
struct NowDotConnections: View {
    let detected: AIInstallations
    @ObservedObject private var bridge = NowDotBridge.shared
    @State private var showing: NowDotClient?
    @State private var history = false
    @State private var showingMemory = false
    @State private var expanded = false

    var body: some View {
        if let memory = bridge.memory {
            Section {
                Button("AI 个人记忆…") { showingMemory = true }
                    .accessibilityIdentifier("nowdot-memory")
                    .accessibilityHint("管理可提供给 AI 的偏好、背景和目标")
            } footer: {
                Text("把希望不同模型都能了解的事写一次。保存于本机，在下方访问权限中按应用授权。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .sheet(isPresented: $showingMemory) { NowDotMemoryPanel(memory: memory) }
        }
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                Text("Jarvis 只读。其他应用初次连接可新增记录、读取自己新增的内容并回传结果。已有资料和个人记忆均需单独授权。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(NowDotClient.allCases) { client in
                    HStack(spacing: 10) {
                        let configured = bridge.configured.contains(client)
                        let connected = configured && bridge.seen.contains(client)
                        let available = client == .jarvis || (client == .codex ? detected.codex != nil : detected.workBuddy != nil)
                        let status =
                            !available
                            ? "未检测到应用"
                            : bridge.access[client] == nil ? "未连接" : !configured ? "配置已变更" : connected ? "已连接" : "已配置 · 等待客户端"
                        Text(client.rawValue).fontWeight(.medium)
                        SettingStateLabel(status, tone: !available || bridge.access[client] == nil ? .quiet :
                                          connected ? .ok : configured ? .choice : .attention)
                            .font(.caption).lineLimit(2)
                        Spacer(minLength: 0)
                        if bridge.access[client] != nil {
                            Button("管理…") { showing = client }.accessibilityLabel("管理 " + client.rawValue)
                        } else {
                            Button("连接") {
                                do {
                                    try bridge.connect(client)
                                    showing = client
                                } catch { bridge.issue = error.localizedDescription }
                            }
                            .disabled(!available)
                            .accessibilityLabel("连接 " + client.rawValue)
                            .accessibilityIdentifier("nowdot-connect-" + client.rawValue)
                        }
                    }.frame(minHeight: 29)
                }
                if let issue = bridge.issue {
                    HStack {
                        Text(issue).foregroundStyle(.orange).font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("知道了") { bridge.issue = nil }
                    }
                }
                Button("最近访问") { history = true }.buttonStyle(.link)
            } label: {
                HStack {
                    Text("访问权限")
                    Spacer()
                    let count = bridge.access.count
                    Text(count == 0 ? "未授权" : "已授权 \(count) 个应用")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("externalPermissions")
        } footer: {
            Text("拖入草稿无需授权。仅当你希望其他应用主动访问括号清单时，再开启权限。")
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { bridge.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in bridge.refresh()
        }
        .sheet(item: $showing) { client in NowDotPermissions(client: client) }
        .sheet(isPresented: $history) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("最近访问").font(.title3.bold())
                    Spacer()
                    Button("清空记录") { bridge.clearLog() }.disabled(bridge.events.isEmpty)
                    Button("完成") { history = false }.keyboardShortcut(.defaultAction)
                }
                if bridge.events.isEmpty {
                    ContentUnavailableView {
                        NevenActionIcon.history.label("还没有访问记录", size: 36)
                    }
                } else {
                    List(bridge.events) { event in
                        HStack {
                            (event.success ? NevenActionIcon.done : .warning).image(16)
                                .foregroundStyle(event.success ? Color.green : Color.orange)
                                .accessibilityLabel(event.success ? "成功" : "未完成")
                            Text(event.client.rawValue).frame(width: 96, alignment: .leading)
                            Text(event.operation)
                            Spacer()
                            Text(event.date, format: .dateTime.month().day().hour().minute().second()).font(
                                .caption.monospacedDigit())
                        }
                    }.listStyle(.inset)
                }
                Text("仅保留最近 40 次访问的时间、操作和状态，不记录正文。").font(.caption).foregroundStyle(.secondary)
            }.padding(20).frame(width: 460, height: 380)
        }
    }
}

@MainActor
private struct NowDotPermissions: View {
    let client: NowDotClient
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var bridge = NowDotBridge.shared
    @State private var error: String?
    private func setting(_ path: WritableKeyPath<NowDotAccess, Bool>) -> Binding<Bool> {
        Binding(
            get: { bridge.access[client]?[keyPath: path] ?? false },
            set: { value in
                guard var settings = bridge.access[client] else { return }
                settings[keyPath: path] = value
                bridge.set(settings, for: client)
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(client.rawValue).font(.title2.bold())
                    Spacer()
                    if !bridge.configured.contains(client) {
                        Button("修复连接") {
                            do {
                                try bridge.connect(client)
                                error = nil
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                    Button("断开连接", role: .destructive) {
                        bridge.disconnect(client)
                        dismiss()
                    }
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                }
                if let error {
                    Text(error).foregroundStyle(.orange)
                } else if bridge.seen.contains(client) && bridge.configured.contains(client) {
                    NevenActionIcon.done.label("已在本机建立连接").foregroundStyle(.green)
                } else if client == .jarvis {
                    Text("请在 Jarvis 的「连接与记忆」中检查连接。可以随时撤销权限。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(client == .codex ? "请在 Codex 新建对话。若未显示 NowDot，请重启客户端。" : "请在 WorkBuddy 新建任务，点输入框的「+」启用 nowdot 连接器。")
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 20).padding(.top, 18)
            Form {
                Section {
                    ForEach(["memory", "note", "task", "bookmark", "diary"], id: \.self) { key in
                        let label = ["memory": "AI 个人记忆（只读）", "note": "笔记", "task": "任务", "bookmark": "收藏", "diary": "日记摘要（只读）"][key]!
                        Toggle(
                            label,
                            isOn: Binding(
                                get: { bridge.access[client]?.modules.contains(key) == true },
                                set: { enabled in
                                    guard var settings = bridge.access[client] else { return }
                                    if enabled { settings.modules.insert(key) } else { settings.modules.remove(key) }
                                    bridge.set(settings, for: client)
                                }))
                    }
                } header: {
                    Text("允许读取已有内容")
                } footer: {
                    Text(client == .jarvis
                        ? "Jarvis 仅可读取所选资料。授权后可在本机对话中使用。日记只提供已开放的摘要。"
                        : "读取的内容可能发送给 \(client.rawValue) 的模型服务。个人记忆与笔记分开授权。日记不包含原始聊天记录。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if client != .jarvis {
                    Section {
                        Toggle("新增记录并读取自己新增的内容", isOn: setting(\.create))
                        Toggle("将结果追加到交给它的任务", isOn: setting(\.results))
                        Toggle("追加文字、移动分类和完成任务", isOn: setting(\.edit))
                        Toggle("读取记录中的图片和文本附件", isOn: setting(\.attachments))
                    } header: {
                        Text("允许操作")
                    } footer: {
                        Text("修改限已开放的模块。回传会在原任务下追加摘要，保留原文和完成状态。")
                    }
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
        }.frame(width: 492, height: client == .jarvis ? 414 : 552)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

import SwiftUI

struct CodexDropLabel: Equatable {
    let title: String
    let release: String
    let detail: String

    init(_ request: CodexTaskRequest) {
        if request.target == .workBuddy {
            title = "交给 WorkBuddy"
            release = "选择对话"
            detail = "拖到对话或新建对话"
        } else if request.target != .codex {
            title = request.target.action
            release = "松手编辑"
            detail = request.target.opensDraft ? "编辑后复制并打开" : "确认后开始执行"
        } else {
            title = "交给 Codex"
            release = "选择对话"
            let count = request.record.attachment?.count ?? 0
            detail = count == 0 ? "拖近选择对话" : "拖近选择 · \(count) 个附件"
        }
    }
}

struct MacInsightLauncher: View {
    let hint: String
    let action: () -> Void
    var drop: CodexDropLabel? = nil
    var targeted = false
    var chat: WorkspaceAIChat? = nil
    var receipt: CodexTaskReceipt? = nil
    var followsPointer = true
    @State private var gaze: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let side: CGFloat = 42
    static let landingSize = CGSize(width: 194, height: 54)

    // Only the original button is measured. Neither the animated expansion
    // nor the hover highlight can move the target out from under the cursor.
    static func landingFrame(at anchor: CGRect) -> CGRect {
        guard !anchor.isEmpty else { return .zero }
        return CGRect(x: anchor.maxX - landingSize.width, y: anchor.maxY - landingSize.height,
                      width: landingSize.width, height: landingSize.height)
    }

    static func accepts(_ point: CGPoint, at anchor: CGRect) -> Bool {
        let frame = landingFrame(at: anchor)
        return frame.contains(point) && Capsule(style: .circular).path(in: frame).contains(point)
    }

    var body: some View {
        let expanded = drop != nil
        let size = expanded ? Self.landingSize : CGSize(width: Self.side, height: Self.side)
        let blue = SuishouTheme.workspaceUpcoming
        let active = targeted && expanded
        let shape = Capsule(style: .circular)
        Button(action: action) {
            ZStack(alignment: .trailing) {
                shape.fill(expanded ? blue.opacity(0.4) : SuishouTheme.line)
                shape.fill(SuishouTheme.panel).padding(1)
                shape.fill(LinearGradient(colors: [Color(red: 0.21, green: 0.36, blue: 0.86),
                                                        Color(red: 0.32, green: 0.28, blue: 0.82)],
                                                startPoint: .leading, endPoint: .trailing))
                    .opacity(active ? 1 : 0)
                if let drop {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(active ? drop.release : drop.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(active ? .white : SuishouTheme.ink)
                        Text(drop.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(active ? .white.opacity(0.9) : SuishouTheme.workspaceSecondaryText)
                    }
                    .lineLimit(1)
                    .frame(width: Self.landingSize.width - 68, alignment: .leading)
                    .padding(.trailing, 48)
                    .transition(.opacity)
                }
                Group {
                    if expanded {
                        AIEyeGlyph(size: 23, reversed: active)
                    } else if let chat {
                        ChatEyes(chat: chat, size: 23, receipt: receipt, idleOffset: gaze)
                    } else {
                        AIEyes(size: 23, thinking: receipt?.phase == .working,
                               completion: receipt?.phase == .review ? receipt?.clientID : nil, idleOffset: gaze)
                            .id(receipt?.clientID)
                    }
                }
                    .scaleEffect(active && !reduceMotion ? 1.13 : 1)
                    .frame(width: expanded ? 52 : Self.side)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .shadow(color: expanded ? blue.opacity(active ? 0.33 : 0.17) : .black.opacity(0.14),
                    radius: active ? 13 : 8, y: active ? 5 : 3)
            .scaleEffect(active && !reduceMotion ? 1.035 : 1, anchor: .bottomTrailing)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .frame(width: Self.side, height: Self.side, alignment: .bottomTrailing)
        .background {
            if followsPointer && !expanded && !reduceMotion {
                LauncherPointer { gaze = $0 }
                    .frame(width: LauncherPointer.diameter, height: LauncherPointer.diameter)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onDisappear { gaze = .zero }
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.15), value: expanded)
        .animation(reduceMotion ? nil : .spring(duration: 0.21, bounce: 0.12), value: active)
        .sensoryFeedback(.alignment, trigger: active) { _, entered in entered && !reduceMotion }
        .accessibilityIdentifier("workspaceAILauncher")
        .accessibilityLabel("Dot清单 AI")
        .accessibilityHint(hint)
        .help(hint)
    }
}

/// Only the preview and sidebar edge tracking observe every mouse event. The workspace updates
/// when a different row, folder or the AI target becomes active.
final class RecordDragPointer: ObservableObject {
    @Published var point: CGPoint = .zero
}

struct RecordDragPreview: View {
    @ObservedObject var pointer: RecordDragPointer
    let category: CaptureCategory
    let title: String
    let workspace: CGRect
    let folder: CGRect?
    let landing: CGRect
    let targeted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = min(220, workspace.width - 16)
        // Keep the highlighted folder, including its name and count, unobscured.
        let x = min(max(8, (folder?.maxX ?? pointer.point.x) - workspace.minX + 12), workspace.width - width - 8)
        let top = folder.map { $0.midY - 14 } ?? (pointer.point.y + 10)
        let y = min(max(8, top - workspace.minY), workspace.height - 36)
        let overlaps = !landing.isEmpty && CGRect(x: workspace.minX + x, y: workspace.minY + y,
                                                  width: width, height: 28).intersects(landing.insetBy(dx: -6, dy: -6))
        let above = landing.minY - workspace.minY - 38
        category.moduleGlyph.label(title, size: 15)
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(width: width, height: 28, alignment: .leading)
            .background(SuishouTheme.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(SuishouTheme.line) }
            .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
            .scaleEffect(targeted && !reduceMotion ? 0.88 : 1, anchor: .bottomTrailing)
            .offset(x: targeted ? landing.maxX - workspace.minX - width : x,
                    y: targeted || overlaps ? above : y)
            .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.1), value: targeted)
            .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.1), value: targeted || overlaps)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// Only rank conversations returned for the current account, never an old
// receipt's cached title or a destination that is no longer writable.
enum CodexDropHistory {
    static let limit = 4
    static func ranked(_ choices: [CodexDestination], prior: CodexDestination?,
                       receipts: [UUID: CodexTaskReceipt], now: Date = Date()) -> [CodexDestination] {
        var counts: [String: Int] = [:]
        let cutoff = now.addingTimeInterval(-30 * 86400)
        for receipt in receipts.values where receipt.created >= cutoff {
            guard let id = receipt.destination.threadID,
                  [.queued, .working, .review].contains(receipt.phase) else { continue }
            counts[id, default: 0] += 1
        }
        var seen = Set<String>()
        let current = choices.filter { choice in
            guard let id = choice.threadID, choice.threadURL != nil else { return false }
            return seen.insert(id).inserted
        }
        // Reserve a slot for the topic binding and one for a frequent
        // conversation. Fill the rest in Codex's most-recently-updated order.
        var list: [CodexDestination] = []
        if let prior, let pinned = current.first(where: prior.matches) { list.append(pinned) }
        let remaining = current.filter { !list.contains($0) }
        if let frequent = remaining.max(by: { counts[$0.threadID ?? "", default: 0] < counts[$1.threadID ?? "", default: 0] }),
           counts[frequent.threadID ?? "", default: 0] >= 2 {
            list.append(frequent)
        }
        return Array((list + remaining.filter { !list.contains($0) }).prefix(limit))
    }
}

struct CodexDropRows: PreferenceKey {
    static let defaultValue: [CodexDestination: CGRect] = [:]
    static func reduce(value: inout [CodexDestination: CGRect], nextValue: () -> [CodexDestination: CGRect]) {
        value.merge(nextValue()) { _, frame in frame }
    }
}

/// A non-interactive overlay: the original AppKit row owns mouse capture
/// through release, including the gap between the launcher and a thread.
struct CodexThreadPanel: View {
    let request: CodexTaskRequest
    let lookup: Task<[CodexDestination]?, Never>
    let selected: CodexDestination?
    let overMore: Bool
    @State private var choices: [CodexDestination] = []
    @State private var loading = true
    @State private var unavailable = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque

    static let width: CGFloat = 316
    // Keep the entire activation area in the footer. The final thread
    // must never open under the pointer that revealed the panel.
    static let footer = MacInsightLauncher.landingSize.height
    static let rowHeight: CGFloat = 50
    static let header: CGFloat = 62
    static func frame(at anchor: CGRect, count: Int) -> CGRect {
        let height = header + footer + CGFloat(max(count, 1)) * rowHeight
        return CGRect(x: anchor.maxX - width, y: anchor.maxY - height, width: width, height: height)
    }

    private var blue: Color { SuishouTheme.workspaceUpcoming }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    AIEyeGlyph(size: 17)
                    Text("交给 " + request.target.name).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 0)
                    let count = request.record.attachment?.count ?? 0
                    if count > 0 {
                        HStack(spacing: 3) {
                            NevenActionIcon.attachment.image(13)
                            Text("\(count) 个附件")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    }
                }
                Text(request.record.taskDisplayTitle)
                    .font(.system(size: 12))
                    .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .frame(height: Self.header)
            if choices.isEmpty {
                HStack(spacing: 8) {
                    if loading { ProgressView().controlSize(.small) }
                    Text(loading ? "正在读取最近对话…" : unavailable ? "暂时无法读取对话" : "暂无可用对话")
                        .font(.system(size: 12))
                }
                .foregroundStyle(SuishouTheme.workspaceSecondaryText)
                .frame(height: Self.rowHeight)
            } else {
                ForEach(choices, id: \.threadID) { item in
                    row(item)
                }
            }
            HStack(spacing: 7) {
                if request.target == .workBuddy {
                    Image(systemName: "plus.circle")
                    Text(selected == BuddyDesktop.newChat ? "松手写入新对话" : "新建对话")
                } else {
                    Label(selected?.threadID == nil && selected != nil ? "加入新草稿" : "新建对话", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity).foregroundStyle(selected != nil && selected?.threadID == nil ? blue : SuishouTheme.workspaceSecondaryText)
                    Divider().frame(height: 14)
                    Label("更多对话", systemImage: "magnifyingglass").frame(maxWidth: .infinity)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle((overMore || selected == BuddyDesktop.newChat) ? blue : SuishouTheme.workspaceSecondaryText)
            .padding(.horizontal, 16)
            .frame(height: Self.footer)
            .overlay(alignment: .top) { Divider().padding(.horizontal, 12) }
        }
        .frame(width: Self.width)
        .foregroundStyle(SuishouTheme.ink)
        .background {
            if opaque { shape.fill(SuishouTheme.panel) }
            else { shape.fill(.regularMaterial).overlay(shape.fill(SuishouTheme.panel.opacity(0.6))) }
        }
        .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.14), radius: 18, y: 7)
        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            let result = await lookup.value
            guard !Task.isCancelled else { return }
            choices = result ?? []
            unavailable = result == nil
            loading = false
        }
    }

    private func row(_ item: CodexDestination) -> some View {
        let active = selected == item
        let bound = item.directory == "推荐" || request.prior?.matches(item) == true
        let folder = request.target == .workBuddy ? item.directory : URL(fileURLWithPath: item.directory).lastPathComponent
        let duplicate = choices.contains { $0 != item && $0.title == item.title &&
            URL(fileURLWithPath: $0.directory).lastPathComponent == folder }
        let subtitle = duplicate ? folder + " · " + (item.threadID ?? "").suffix(6) : folder
        return HStack(spacing: 10) {
            (active ? NevenActionIcon.send : .message).image(16)
                .foregroundStyle(active ? Color.white : SuishouTheme.workspaceSecondaryText)
                .frame(width: 28, height: 28)
                .background(active ? blue : SuishouTheme.workspaceHover, in: Circle())
                .contentTransition(reduceMotion ? .identity : .opacity)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 13, weight: .medium)).truncationMode(.middle)
                Text(subtitle).font(.system(size: 11))
                    .foregroundStyle(SuishouTheme.workspaceSecondaryText)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if active {
                Text("加入草稿").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(blue).fixedSize()
            } else if bound {
                NevenActionIcon.pin.image(14).foregroundStyle(blue)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight - 2)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(blue.opacity(active ? 0.13 : 0))
        }
        .padding(.horizontal, 6)
        .frame(height: Self.rowHeight)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: CodexDropRows.self, value: [item: geometry.frame(in: .global)])
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: active)
        .sensoryFeedback(.alignment, trigger: active) { _, entered in entered && !reduceMotion }
    }
}

/// Non-modal so that another record can be dragged in without losing edits.
struct AgentDraftPanel: View {
    @ObservedObject var handoff: CodexTaskHandoff
    @FocusState private var focused: Bool
    @State private var discard = false

    var body: some View {
        if let item = handoff.draft {
            if handoff.minimized {
                Button { handoff.minimized = false } label: {
                    Label("草稿 · " + item.title, systemImage: "square.and.pencil")
                        .lineLimit(1).frame(maxWidth: 220).padding(10)
                        .background(.regularMaterial, in: Capsule())
                }.buttonStyle(.plain).shadow(color: .black.opacity(0.12), radius: 8, y: 4)
            } else {
                composer(item).id(item.id)
            }
        }
    }

    private func composer(_ item: CodexTaskHandoff.Draft) -> some View {
        let codex = item.action.target == .codex
        let send = codex && item.destination?.threadID != nil
        let action = send ? "发送" : codex ? "在 Codex 中继续" : "复制并打开"
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AIEyeGlyph(size: 18)
                Text(item.action.target.name).fontWeight(.semibold)
                Text(item.title).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    .help(item.title)
                Spacer(minLength: 4)
                Menu {
                    ForEach(handoff.otherDrafts) { other in
                        Button(other.title) { handoff.restoreDraft(other) }
                    }
                    Button("丢弃草稿", role: .destructive) { discard = true }
                } label: { Image(systemName: "ellipsis") }
                .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                .confirmationDialog("丢弃这份草稿？原记录不受影响。", isPresented: $discard) {
                    Button("丢弃草稿", role: .destructive) { handoff.discardDraft() }
                    Button("取消", role: .cancel) {}
                }
                Button { handoff.minimized = true } label: {
                    Image(systemName: "chevron.down").frame(width: 20, height: 20)
                }.buttonStyle(.plain).help("收起草稿")
            }
            Divider()
            TextEditor(text: Binding(get: { handoff.draft?.text ?? "" }, set: { value in
                guard handoff.draft?.id == item.id else { return }
                handoff.draft?.text = value
            }))
            .scrollContentBackground(.hidden).font(.system(size: 14))
            .frame(height: 136).focused($focused)
            .accessibilityLabel("编辑引用内容和要求")
            .onAppear { focused = true }
            if !item.files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(item.files, id: \.self) { path in
                            HStack(spacing: 5) {
                                Image(systemName: "paperclip")
                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 156)
                                Button { handoff.draft?.files.removeAll { $0 == path } } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }.buttonStyle(.plain).help("从草稿移除")
                            }.font(.caption).padding(.horizontal, 9).padding(.vertical, 6)
                                .background(.quaternary, in: Capsule()).help("本机路径 · " + path)
                        }
                    }
                }
            }
            HStack {
                if handoff.inserting {
                    ProgressView().controlSize(.small)
                    Text("正在定位输入框…")
                } else {
                    Text(codex ? "已引用 \(item.ids.count) 条 · 可直接拖到这里" : "到目标输入框按 ⌘V，确认后发送")
                }
                Spacer()
                Button(action) { handoff.finishDraft() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(item.prompt.isEmpty)
                    .accessibilityIdentifier("agentDraftConfirm")
            }.font(.callout).foregroundStyle(.secondary)
        }
        .padding(14).frame(width: 384)
        .background(.regularMaterial, in: shape)
        .overlay(shape.stroke(.primary.opacity(0.1), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.14), radius: 17, y: 6)
        .disabled(handoff.inserting)
    }
}

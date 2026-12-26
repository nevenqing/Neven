import AppKit
import SwiftUI

private enum ShelfColor {
    static let selection = rgb(0x608dff)
    static let action = rgb(0xafc8ff)
    static let text = rgb(0xf2f2f4)
    static let secondary = rgb(0xc4c4c9)
    static let surface = rgb(0x232325)
    static let body = rgb(0x1e1e20)
    static let field = Color.black.opacity(0.23)
    static let activeControl = Color.white.opacity(0.16)
    static let line = Color.white.opacity(0.13)
    static let notice = rgb(0x303949)
    static let checkerLight = rgb(0x29292b)
    static let checkerDark = rgb(0x202022)
    static func swatch(_ color: Color) -> NSImage {
        let image = NSImage(size: NSSize(width: 14, height: 14))
        image.lockFocus()
        NSColor(color).setFill()
        NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 10, height: 10)).fill()
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    static func label(_ color: ClipboardCollection.LabelColor) -> (name: String, dot: Color) {
        switch color {
        case .neutral: ("默认", text)
        case .pink: ("粉红", rgb(0xff5071))
        case .green: ("绿色", rgb(0x54ce66))
        case .orange: ("橙色", rgb(0xff951b))
        case .blue: ("蓝色", rgb(0x54a3ff))
        case .purple: ("紫色", rgb(0xba83ed))
        }
    }

    static var backdrop: some View {
        LinearGradient(colors: [rgb(0x32343a), surface], startPoint: .top, endPoint: .bottom)
    }

    static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255,
              green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }
}

private enum ShelfType {
    static let body = Font.system(size: 13)
    static let label = Font.system(size: 13, weight: .medium)
    static let metadata = Font.system(size: 11)
    static let status = Font.system(size: 12)
    static let controlIcon = Font.system(size: 14, weight: .regular)
}

private struct ClipboardSavedMark: View {
    var body: some View {
        BrandMark().frame(width: 18, height: 18)
    }
}

@MainActor
struct ClipboardHistorySettings: View {
    @ObservedObject var store: ClipboardStore
    @State private var confirmErase = false
    static let disclosure = "开启后，括号清单 会在本机保存新复制的文字、链接、图片和文件路径。关闭后保留已有历史。"

    var body: some View {
        Section {
            Toggle("记录剪贴板历史", isOn: Binding(get: { store.isRecording }, set: { store.setRecording($0) }))
            if store.hasWeChatFolder {
                Button("忘记微信临时图片文件夹授权") { store.forgetWeChatFolder() }
            }
            if store.hasUngroupedHistory {
                Button("清空未分组历史…", role: .destructive) { confirmErase = true }
                    .confirmationDialog("永久清空未分组的剪贴板历史？", isPresented: $confirmErase, titleVisibility: .visible) {
                        Button("永久清空", role: .destructive) { Task { await store.eraseLocalHistory() } }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("包括最近删除的未分组记录。保留分组中的记录、原文件和已另存到 括号清单 的内容。此操作无法撤销。")
                    }
            }
            if let message = store.errorMessage {
                Text(message).font(.caption).foregroundStyle(.red)
            }
        } footer: {
            Text(Self.disclosure)
        }
    }
}

@MainActor
struct ClipboardShelfView: View {
    @ObservedObject var store: ClipboardStore
    let openToken: UUID
    let onUse: (UUID) -> Void
    let onCopy: (UUID) -> Void
    let onClose: () -> Void
    let onBlankClick: () -> Void
    let onAddToInbox: (UUID, CaptureCategory?) async -> Bool
    let onRevealInInbox: (UUID) -> Void
    let onRequestPasteAccess: () -> Void
    let onChooseOriginal: (UUID, Bool) -> Void
    let onPreview: (UUID, String) -> Void
    var pasteFailure: ClipboardShelfController.PasteFailure?
    var notice: String? = nil
    var scale: CGFloat = 1

    private enum Scope: Hashable {
        case history
        case collection(UUID)
    }

    private enum ScrollTarget: Hashable {
        case beginning
    }

    private enum Focus: Hashable {
        case search
        case cards
        case entryName
        case collectionName
    }

    @StateObject private var inboxDrop = ClipboardInboxDrop()
    @FocusState private var focus: Focus?
    @State private var scope: Scope = .history
    @State private var kind: ClipboardKind?
    @State private var query = ""
    @State private var selectedID: UUID?
    @AppStorage("clipboard.historyTitle") private var historyTitle = "全部"
    @State private var namingHistory = false
    @State private var editingEntry: UUID?
    @State private var entryName = ""
    @State private var isNamingCollection = false
    @State private var renamingID: UUID?
    @State private var collectionName = ""
    @State private var recentGroupID: UUID?
    @State private var showGroupTargets = false
    @State private var groupFeedback: String?
    @State private var confirmClear = false
    @State private var confirmRecording = false
    @State private var savedEntryID: UUID?

    private func size(_ amount: CGFloat) -> CGFloat { amount * scale }

    private var matches: [ClipboardEntry] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.entries.filter { entry in
            if let kind, entry.kind != kind { return false }
            switch scope {
            case .history:
                break
            case .collection(let id):
                guard entry.collectionIDs.contains(id) else { return false }
            }

            return search.isEmpty
                || entry.displayAlias?.localizedStandardContains(search) == true
                || entry.text?.localizedStandardContains(search) == true
                || entry.linkURL?.absoluteString.localizedStandardContains(search) == true
                || entry.displaySourceName?.localizedStandardContains(search) == true
                || entry.fileURLs.contains { $0.path.localizedStandardContains(search) }
        }
    }

    var body: some View {
        let records = matches
        let selection = records.first(where: { $0.id == selectedID }) ?? records.first

        VStack(spacing: 0) {
            toolbar(selection: selection)
            if let failure = pasteFailure {
                statusMessage(failure.reason, failure: failure)
            } else if let message = store.errorMessage ?? notice {
                statusMessage(message)
            } else if store.undoEntryCount > 0 {
                HStack(spacing: size(8)) {
                    Text("已删除 \(store.undoEntryCount) 条剪贴板记录")
                        .foregroundStyle(ShelfColor.secondary)
                    Button("撤销") { store.undoLastDeletion() }
                        .buttonStyle(.borderless)
                        .help("撤销删除（⌘Z）")
                    Spacer(minLength: 0)
                }
                .font(ShelfType.status)
                .padding(.horizontal, size(17))
            }
            cardArea(records, selected: selection?.id)
                .overlay(alignment: .top) {
                    if showGroupTargets, inboxDrop.entryID != nil {
                        groupTargets
                    } else if let groupFeedback, inboxDrop.entryID == nil {
                        NevenActionIcon.done.label(groupFeedback, size: Int(size(16).rounded()))
                            .font(ShelfType.status)
                            .foregroundStyle(ShelfColor.action)
                            .lineLimit(1)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(ShelfColor.notice, in: Capsule())
                            .allowsHitTesting(false)
                            .task(id: groupFeedback) {
                                do { try await Task.sleep(for: .milliseconds(1300)) } catch { return }
                                self.groupFeedback = nil
                            }
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(ShelfColor.text)
        .tint(ShelfColor.action)
        .background { ShelfColor.backdrop }
        .background(InboxDeletionShortcut(undo: store.undoLastDeletion).frame(width: 0, height: 0))
        .overlay {
            Rectangle().strokeBorder(ShelfColor.line, lineWidth: size(0.8)).allowsHitTesting(false)
        }
        .clipped()
        .onExitCommand(perform: escape)
        .onDisappear { inboxDrop.end() }
        .onChange(of: inboxDrop.entryID) { _, id in
            showGroupTargets = false
            if id != nil { groupFeedback = nil }
        }
        .onChange(of: scope) { recentGroupID = nil; editingEntry = nil }
        .task(id: openToken) {
            scope = .history
            kind = nil
            query = ""
            savedEntryID = nil
            inboxDrop.end()
            recentGroupID = nil
            groupFeedback = nil
            editingEntry = nil
            namingHistory = false
            isNamingCollection = false
            renamingID = nil
            confirmClear = false
            confirmRecording = false
            selectedID = store.entries.first?.id
            await Task.yield()
            if !Task.isCancelled { focus = .cards }
        }
        .onChange(of: records.map(\.id)) { _, ids in
            if let editingEntry, !ids.contains(editingEntry) { self.editingEntry = nil }
            if selectedID.map(ids.contains) != true { selectedID = ids.first }
        }
        .confirmationDialog("清除未分组的历史记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除历史记录", role: .destructive, action: store.clearHistory)
            Button("取消", role: .cancel) {}
        } message: {
            Text("已加入分组的记录会保留。")
        }
        .confirmationDialog("开启剪贴板历史？", isPresented: $confirmRecording, titleVisibility: .visible) {
            Button("开启记录") { store.setRecording(true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(ClipboardHistorySettings.disclosure)
        }
    }

    private func toolbar(selection: ClipboardEntry?) -> some View {
        GeometryReader { proxy in
            let inset = size(17)
            let gap = size(8)
            let available = max(0, proxy.size.width - 2 * inset)
            let centerWidth = min(560, (available * 0.36).rounded())
            let sideWidth = max(0, (available - centerWidth) / 2 - gap)
            HStack(spacing: gap) {
                groupNavigation(width: sideWidth)
                    .frame(width: sideWidth, alignment: .leading)
                Group {
                    if isNamingCollection {
                        nameEditor(width: centerWidth)
                    } else {
                        ClipboardInboxDropAnchor(drop: inboxDrop, selectedID: selection?.id, save: saveToInbox)
                    }
                }
                .frame(width: centerWidth, height: max(30, size(26)))
                HStack(spacing: gap) {
                    let compact = sideWidth < 225
                    let canReveal = selection?.isInInbox == true && selection?.inboxCaptureID != nil
                    if canReveal, let selection {
                        Button { onRevealInInbox(selection.id) } label: {
                            let symbol = savedEntryID == selection.id ? "checkmark" : "arrow.up.right"
                            if compact {
                                NevenActionIcon.named(symbol, size: 16).frame(width: 27, height: 27)
                            } else {
                                Label { Text("查看记录") } icon: { NevenActionIcon.named(symbol, size: 16) }
                            }
                        }
                        .buttonStyle(.borderless)
                        .fixedSize()
                        .font(ShelfType.status)
                        .foregroundStyle(ShelfColor.action)
                        .accessibilityLabel("查看记录")
                        .accessibilityIdentifier("clipboardRevealRecord")
                        .help("在 括号清单 中查看")
                    }
                    let actionWidth = canReveal ? (compact ? 27 : 80) + gap : 0
                    searchField
                        .frame(width: max(0, min(max(150, size(150)), sideWidth - actionWidth)))
                }
                .frame(width: sideWidth, alignment: .trailing)
            }
            .padding(.horizontal, inset)
            .frame(height: proxy.size.height)
            .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: onBlankClick) }
        }
        .frame(height: max(36, size(35)))
    }

    private func groupNavigation(width: CGFloat) -> some View {
        let gap = size(6)
        let historyWidth = max(66, size(min(112, 38 + CGFloat(historyTitle.count) * 14)))
        let menuWidth = max(28, size(24))
        let groups = store.collections
        let budget = width - historyWidth - menuWidth - gap
        var remaining = budget
        var visibleIndices: [Int] = []
        for index in groups.indices {
            let cost = groupWidth(groups[index]) + gap
            let overflow = index + 1 < groups.count ? menuWidth + gap : 0
            guard remaining >= cost + overflow else { break }
            remaining -= cost
            visibleIndices.append(index)
        }
        // Keep a newly created destination in reach without switching to its empty list.
        let preferred = recentGroupID.map(Scope.collection) ?? scope
        let maximumTabWidth = max(0, budget - gap - (groups.count > 1 ? menuWidth + gap : 0))
        if case .collection(let id) = preferred, maximumTabWidth >= 48,
           let index = groups.firstIndex(where: { $0.id == id }), !visibleIndices.contains(index) {
            let required = min(groupWidth(groups[index]), maximumTabWidth) + menuWidth + 2 * gap
            while remaining < required, let last = visibleIndices.popLast() {
                remaining += groupWidth(groups[last]) + gap
            }
            visibleIndices.append(index)
        } else if visibleIndices.isEmpty, !groups.isEmpty, maximumTabWidth >= 48 {
            visibleIndices.append(0)
        }
        let tabLimit = visibleIndices.count == groups.count ? max(0, budget - gap) : maximumTabWidth
        return HStack(spacing: gap) {
            scopeButton(.history, title: historyTitle, icon: "clock.arrow.circlepath")
                .frame(width: historyWidth)
                .simultaneousGesture(TapGesture(count: 2).onEnded { renameHistory() })
                .help("双击重命名")
                .contextMenu {
                    Button("重命名") { renameHistory() }
                    historyOptions
                }

            ForEach(visibleIndices, id: \.self) { index in
                let group = groups[index]
                scopeButton(.collection(group.id), title: group.displayName,
                            dot: ShelfColor.label(group.labelColor ?? .initial(index)).dot)
                    .frame(width: min(groupWidth(group), tabLimit))
                    .simultaneousGesture(TapGesture(count: 2).onEnded { beginRename(group) })
                    .help(group.displayName + " · 拖入添加，双击重命名，右键更改颜色")
                    .contextMenu {
                        groupActions(group)
                        Divider()
                        Button("删除分组", role: .destructive) { deleteGroup(group) }
                    }
                    .overlay {
                        if inboxDrop.entryID != nil { groupTarget(group) }
                    }
            }
            if visibleIndices.count < groups.count {
                let hidden = groups.indices.filter { !visibleIndices.contains($0) }.map { groups[$0] }
                let selection = hidden.first { scope == .collection($0.id) }
                Menu {
                    ForEach(hidden) { group in
                        Button {
                            scope = .collection(group.id)
                            focus = .cards
                        } label: {
                            if selection?.id == group.id {
                                NevenActionIcon.check.label(group.displayName)
                            } else {
                                Text(group.displayName)
                            }
                        }
                    }
                    if let selection {
                        Divider()
                        groupActions(selection)
                        Button("删除「\(selection.displayName)」分组", role: .destructive) { deleteGroup(selection) }
                    }
                } label: {
                    NevenActionIcon.more.image(Int(size(17).rounded()))
                        .frame(width: menuWidth, height: max(28, size(24)))
                        .background(selection == nil ? .clear : ShelfColor.activeControl,
                                    in: RoundedRectangle(cornerRadius: size(5)))
                }
                .workspaceIconMenu()
                .frame(width: menuWidth)
                .accessibilityLabel("更多分组")
                .accessibilityIdentifier("clipboardGroupOverflow")
                .help(selection.map { "当前分组：" + $0.displayName } ?? "更多分组")
                .overlay {
                    if inboxDrop.entryID != nil {
                        ClipboardGroupDropTarget(drop: inboxDrop, reveal: { showGroupTargets = true })
                    }
                }
            }
            Button(action: beginNamingCollection) {
                NevenActionIcon.add.image(Int(size(17).rounded()))
                    .foregroundStyle(ShelfColor.secondary)
                    .frame(width: menuWidth, height: max(28, size(24)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("新建分组")
            .help("新建分组")
            .disabled(isNamingCollection)
        }
    }

    private func nameEditor(width: CGFloat) -> some View {
        let gap = size(6)
        let menuWidth = max(28, size(24))
        return HStack(spacing: gap) {
            TextField("名称", text: $collectionName, prompt: Text(namingHistory ? "历史名称" : "分组名称").foregroundColor(ShelfColor.secondary))
                .textFieldStyle(.plain)
                .font(ShelfType.body)
                .padding(.horizontal, size(7))
                .frame(width: max(0, min(size(150), width - menuWidth - gap)), height: max(28, size(24)))
                .background(ShelfColor.field, in: RoundedRectangle(cornerRadius: size(5)))
                .focused($focus, equals: .collectionName)
                .onAppear { focus = .collectionName }
                .onSubmit(createCollection)
            Button(action: createCollection) {
                NevenActionIcon.check.image(Int(size(16).rounded()))
                    .foregroundStyle(ShelfColor.action)
                    .frame(width: menuWidth, height: max(28, size(24)))
                    .background(ShelfColor.selection.opacity(0.16), in: RoundedRectangle(cornerRadius: size(5)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(collectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(namingHistory ? "保存名称" : "保存分组")
            .accessibilityIdentifier("clipboardSaveGroup")
            .help("保存名称（回车）")
        }
    }

    @ViewBuilder
    private func groupActions(_ group: ClipboardCollection) -> some View {
        Button("重命名") { beginRename(group) }
        Menu("标签颜色") {
            Picker("标签颜色", selection: Binding(
                get: { group.labelColor ?? .pink },
                set: { store.setCollectionColor(group.id, to: $0) }
            )) {
                ForEach(ClipboardCollection.LabelColor.allCases, id: \.self) { color in
                    let label = ShelfColor.label(color)
                    Label { Text(label.name) } icon: {
                        Image(nsImage: ShelfColor.swatch(label.dot)).renderingMode(.original)
                    }.tag(color)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }

    private func groupWidth(_ group: ClipboardCollection) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let labelWidth = (group.displayName as NSString).size(withAttributes: [.font: font]).width
        return min(120, ceil(labelWidth)) + size(9 + 5) + 2 * max(6, size(5))
    }

    private func deleteGroup(_ group: ClipboardCollection) {
        if scope == .collection(group.id) { scope = .history }
        store.deleteCollection(group.id)
    }

    private func scopeButton(_ value: Scope, title: String, icon: String? = nil, dot: Color? = nil) -> some View {
        let active = scope == value
        return Button {
            scope = value
            focus = .cards
        } label: {
            HStack(spacing: size(5)) {
                if let icon {
                    NevenActionIcon.named(icon, size: 16)
                        .font(ShelfType.controlIcon)
                        .foregroundStyle(ShelfColor.secondary)
                }
                if let dot {
                    Circle().fill(dot).frame(width: size(9), height: size(9))
                }
                Text(title)
                    .foregroundStyle(dot ?? ShelfColor.text)
                    .font(ShelfType.label)
                    .lineLimit(1)
            }
            .padding(.horizontal, max(6, size(5)))
            .frame(height: max(28, size(24)))
            .background(active ? ShelfColor.activeControl : .clear, in: RoundedRectangle(cornerRadius: size(5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var searchField: some View {
        HStack(spacing: size(4)) {
            Button { focus = .search } label: {
                NevenActionIcon.search.image(Int(size(17).rounded()))
                    .foregroundStyle(ShelfColor.secondary)
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel("搜索剪贴板历史")
            .help("搜索（⌘F）")
            TextField("搜索剪贴板", text: $query, prompt: Text("搜索剪贴板").foregroundColor(ShelfColor.secondary))
                .textFieldStyle(.plain)
                .font(ShelfType.body)
                .focused($focus, equals: .search)
                .onSubmit(useSelectedEntry)
                .onKeyPress(.downArrow) {
                    focus = .cards
                    return .handled
                }
            if !query.isEmpty {
                Button { query = "" } label: {
                    NevenActionIcon.clear.image(15)
                        .font(ShelfType.controlIcon)
                        .foregroundStyle(ShelfColor.secondary)
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, size(4))
        .frame(height: max(28, size(24)))
        .background(ShelfColor.field, in: RoundedRectangle(cornerRadius: size(5)))
        .overlay {
            RoundedRectangle(cornerRadius: size(5))
                .strokeBorder(ShelfColor.line, lineWidth: size(0.65))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var historyOptions: some View {
        Menu("内容类型") {
            Picker("内容类型", selection: $kind) {
                Text("所有类型").tag(nil as ClipboardKind?)
                ForEach(ClipboardKind.allCases) { item in
                    Label { Text(item.label) } icon: { NevenActionIcon.named(item.symbol, size: 16) }.tag(Optional(item))
                }
            }
            .pickerStyle(.inline)
        }
        if store.isRecording {
            Button("暂停记录") { store.setRecording(false) }
        } else if store.entries.isEmpty && !WorkspaceConfiguration.current.clipboardCaptureByDefault {
            Button("开启剪贴板历史…") { confirmRecording = true }
        } else {
            Button("继续记录") { store.setRecording(true) }
        }
        Divider()
        Button("清除历史记录…", role: .destructive) { confirmClear = true }
            .disabled(!store.entries.contains { $0.collectionIDs.isEmpty })
        Button("关闭", action: onClose)
    }

    private func cardArea(_ records: [ClipboardEntry], selected: UUID?) -> some View {
        ZStack {
            GeometryReader { viewport in
                let topInset = size(6)
                let bottomInset = size(5)
                let cardHeight = min(size(147), max(0, viewport.size.height - topInset - bottomInset))
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: size(17)) {
                            ForEach(records) { entry in
                                entryCard(entry, selected: entry.id == selected, height: cardHeight).id(entry.id)
                            }
                        }
                        .padding(.horizontal, size(17))
                        .padding(.top, topInset)
                        .padding(.bottom, bottomInset)
                        .frame(minWidth: viewport.size.width, minHeight: viewport.size.height, alignment: .topLeading)
                        .background {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture(perform: onBlankClick)
                        }
                        .id(ScrollTarget.beginning)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: selected) { _, id in
                        guard let id else { return }
                        proxy.scrollTo(id)
                    }
                    .onChange(of: openToken) {
                        proxy.scrollTo(ScrollTarget.beginning, anchor: .leading)
                    }
                }
            }

            if store.entries.isEmpty && !store.isRecording && scope == .history && query.isEmpty && kind == nil {
                VStack(spacing: size(8)) {
                    Text(ClipboardHistorySettings.disclosure)
                        .font(ShelfType.status)
                        .foregroundStyle(ShelfColor.secondary)
                        .multilineTextAlignment(.center)
                    Button("开启剪贴板历史") { store.setRecording(true) }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, size(17))
            } else if records.isEmpty {
                VStack(spacing: size(6)) {
                    NevenActionIcon.named(query.isEmpty ? "clipboard" : "magnifyingglass", size: 30)
                        .font(.system(size: 20, weight: .regular))
                    Text(query.isEmpty
                         ? "暂无剪贴板记录"
                         : "找不到匹配的记录")
                        .font(ShelfType.label)
                    if scope == .history && query.isEmpty && kind == nil {
                        Text(store.isRecording ? "复制内容后会显示在这里" : "剪贴板记录已暂停")
                            .font(ShelfType.metadata)
                    }
                }
                .foregroundStyle(ShelfColor.secondary)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .cards)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .return, .space]) { press in
            guard focus == .cards else { return .ignored }
            switch press.key {
            case .leftArrow: moveSelection(by: -1)
            case .rightArrow: moveSelection(by: 1)
            case .return: useSelectedEntry()
            case .space:
                guard let entry = records.first(where: { $0.id == selected }) else { return .ignored }
                onPreview(entry.id, query)
            default: return .ignored
            }
            return .handled
        }
    }

    private func entryCard(_ entry: ClipboardEntry, selected: Bool, height: CGFloat) -> some View {
        ShelfCard(entry: entry, selected: selected, height: height, scale: scale, openToken: openToken, loadImage: store.imageThumbnail(for:maxPixels:))
            .overlay {
                ClipboardCardDragSurface(entry: entry, drop: inboxDrop, headerHeight: max(36, size(32)),
                                         rename: { startEntryRename(entry) }) {
                    selectedID = entry.id
                    onUse(entry.id)
                }
                .accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                if editingEntry == entry.id {
                    HStack(spacing: 4) {
                        TextField(entry.kind.label, text: $entryName)
                            .textFieldStyle(.plain)
                            .focused($focus, equals: .entryName)
                            .onAppear { focus = .entryName }
                            .onSubmit { finishEntryRename(entry.id) }
                        Button { finishEntryRename(entry.id) } label: {
                            NevenActionIcon.check.image(Int(size(16).rounded()))
                                .frame(width: max(24, size(22)), height: max(24, size(22)))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("保存名称")
                    }
                    .padding(.horizontal, 8)
                    .frame(height: max(36, size(32)))
                    .background(ShelfColor.surface, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .help("双击卡片顶部重命名，点击正文粘贴，按空格预览")
            .accessibilityElement(children: editingEntry == entry.id ? .contain : .ignore)
            .accessibilityLabel([entry.displayAlias, entry.kind.label, entry.title == entry.kind.label ? nil : String(entry.title.prefix(90)), entry.displaySourceName]
                .compactMap { $0 }.joined(separator: "，"))
            .accessibilityValue([entry.isInInbox ? "已存入 括号清单" : nil, entry.kind == .image || entry.kind == .file ? entry.detail : nil]
                .compactMap { $0 }.joined(separator: "，"))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction {
                selectedID = entry.id
                onUse(entry.id)
            }
            .accessibilityAction(named: Text("只复制")) { onCopy(entry.id) }
            .accessibilityAction(named: Text("存入 括号清单")) { saveToInbox(entry.id) }
            .accessibilityActions {
                Button("重命名") { startEntryRename(entry) }
                Button("预览") { onPreview(entry.id, query) }
            }
            .recordContextMenu(id: entry.id, entryMenuActions(entry), deleteTitle: "从历史删除",
                               onOpen: { selectedID = $0 }, onDelete: store.delete)
    }

    private func startEntryRename(_ entry: ClipboardEntry) {
        cancelCollection()
        selectedID = entry.id
        entryName = entry.displayAlias ?? ""
        editingEntry = entry.id
        focus = .entryName
    }

    private func finishEntryRename(_ id: UUID) {
        guard editingEntry == id, store.renameEntry(id, to: entryName) else { return }
        editingEntry = nil
        focus = .cards
    }

    private func entryMenuActions(_ entry: ClipboardEntry) -> [RecordMenuAction] {
        let entryID = entry.id
        var actions = [RecordMenuAction("粘贴到原应用", symbol: "clipboard") { onUse(entryID) }]
        actions.append(RecordMenuAction("预览", symbol: "arrow.up.left.and.arrow.down.right") { onPreview(entryID, query) })

        actions.append(RecordMenuAction("重命名", symbol: NevenActionIcon.compose.rawValue) { startEntryRename(entry) })
        let customGroups = store.collections.map { collection in
            let symbol = entry.collectionIDs.contains(collection.id) ? "checkmark" : "folder"
            return RecordMenuAction(collection.displayName, symbol: symbol) {
                store.toggleCollection(collection.id, for: entryID)
            }
        }

        actions.append(RecordMenuAction("只复制", symbol: "doc.on.doc") { onCopy(entryID) })
        if !customGroups.isEmpty { actions.append(RecordMenuAction("分组", icon: .stack, children: customGroups)) }
        actions.append(RecordMenuAction("存入 括号清单", image: SuishouBrand.mark) { saveToInbox(entryID) })
        return actions
    }

    private func saveToInbox(_ entryID: UUID, destination: CaptureCategory? = nil) {
        Task {
            if await onAddToInbox(entryID, destination) { savedEntryID = entryID }
        }
    }

    private func statusMessage(_ message: String, failure: ClipboardShelfController.PasteFailure? = nil) -> some View {
        HStack(spacing: size(8)) {
            NevenActionIcon.warning.image(16)
                .font(ShelfType.controlIcon)
                .foregroundStyle(ShelfColor.action)
                .accessibilityHidden(true)
            Text(message)
                .lineLimit(2)
                .help(message)
            if let failure {
                Group {
                    Button("重试粘贴") { onUse(failure.entryID) }
                    if failure.needsImage {
                        if store.isRecording {
                            Button("授权微信图片文件夹…") { onChooseOriginal(failure.entryID, true) }
                        }
                        Button("仅选原图…") { onChooseOriginal(failure.entryID, false) }
                    } else {
                        Button("只复制") { onCopy(failure.entryID) }
                    }
                    if failure.needsPermission { Button("申请权限", action: onRequestPasteAccess) }
                }
                .foregroundStyle(ShelfColor.action)
                .fixedSize()
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.link)
        .font(ShelfType.status)
        .padding(.horizontal, size(8))
        .padding(.vertical, size(4))
        .foregroundStyle(ShelfColor.text)
        .background(ShelfColor.notice, in: RoundedRectangle(cornerRadius: size(5)))
        .padding(.horizontal, size(17))
        .layoutPriority(1)
    }

    private func moveSelection(by offset: Int) {
        let records = matches
        guard !records.isEmpty else { return }
        let index = records.firstIndex { $0.id == selectedID } ?? 0
        selectedID = records[min(max(index + offset, 0), records.count - 1)].id
    }

    private func useSelectedEntry() {
        let records = matches
        if let entry = records.first(where: { $0.id == selectedID }) ?? records.first { onUse(entry.id) }
    }

    private func groupTarget(_ group: ClipboardCollection) -> some View {
        ClipboardGroupDropTarget(drop: inboxDrop, add: { id in
            let present = store.entries.first { $0.id == id }?.collectionIDs.contains(group.id) == true
            guard store.addToCollection(group.id, for: id) else { return false }
            groupFeedback = (present ? "已在「" : "已加入「") + group.displayName + "」"
            return true
        })
        .overlay {
            RoundedRectangle(cornerRadius: 6).stroke(ShelfColor.action.opacity(0.35))
                .allowsHitTesting(false)
        }
    }

    // A menu cannot accept a drop while AppKit tracks the card. Hovering over
    // “more” exposes the same groups inside the shelf, without moving the tabs.
    private var groupTargets: some View {
        GeometryReader { proxy in
            let columns = max(1, max(Int(proxy.size.width / 145), (store.collections.count + 3) / 4))
            let rows = max(1, (store.collections.count + columns - 1) / columns)
            let height = max(16, min(30, (proxy.size.height - 12) / CGFloat(rows) - 4))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 5), count: columns), spacing: 4) {
                ForEach(store.collections) { group in
                    HStack(spacing: 5) {
                        Circle().fill(ShelfColor.label(group.labelColor ?? .pink).dot).frame(width: 8, height: 8)
                        Text(group.displayName).foregroundStyle(ShelfColor.label(group.labelColor ?? .pink).dot).font(ShelfType.label).lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: height)
                    .overlay { groupTarget(group) }
                }
            }
            .padding(6)
            .background(ShelfColor.surface, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal, size(12))
    }

    private func renameHistory() {
        beginNamingCollection()
        namingHistory = true
        collectionName = historyTitle
    }

    private func beginNamingCollection() {
        editingEntry = nil
        namingHistory = false
        renamingID = nil
        collectionName = ""
        isNamingCollection = true
        focus = .collectionName
    }

    private func beginRename(_ group: ClipboardCollection) {
        editingEntry = nil
        namingHistory = false
        focus = .collectionName
        renamingID = group.id
        collectionName = group.name
        isNamingCollection = true
    }

    private func cancelCollection() {
        namingHistory = false
        renamingID = nil
        isNamingCollection = false
        collectionName = ""
        focus = .cards
    }

    private func createCollection() {
        if namingHistory {
            let name = collectionName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            historyTitle = String(name.prefix(40))
            cancelCollection()
            return
        }
        if let id = renamingID {
            if store.renameCollection(id, to: collectionName) { cancelCollection() }
            else { focus = .collectionName }
            return
        }
        guard !collectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let collection = store.createCollection(collectionName) else {
            focus = .collectionName
            return
        }
        recentGroupID = collection.id
        cancelCollection()
    }

    private func escape() {
        if editingEntry != nil { editingEntry = nil; focus = .cards; return }
        if isNamingCollection {
            cancelCollection()
        } else if focus == .search && !query.isEmpty {
            query = ""
            focus = .cards
        } else {
            onClose()
        }
    }
}

@MainActor
private struct ShelfCard: View {
    let entry: ClipboardEntry
    let selected: Bool
    let height: CGFloat
    let scale: CGFloat
    let openToken: UUID
    let loadImage: @MainActor (ClipboardEntry, Int) async -> NSImage?
    @Environment(\.displayScale) private var displayScale
    @State private var thumbnailResult: Thumbnail?
    @State private var appIcon: NSImage?

    private struct ThumbnailRequest: Hashable {
        let entryID: UUID
        let openToken: UUID
        let createdAt: Date
        let imageDigest: Data?
        let maxPixels: Int
    }

    private struct Thumbnail {
        let request: ThumbnailRequest
        let image: NSImage
        let file: URL?
    }

    private var thumbnailRequest: ThumbnailRequest {
        ThumbnailRequest(entryID: entry.id, openToken: openToken, createdAt: entry.createdAt, imageDigest: entry.imageDigest,
                         maxPixels: max(1, Int(164 * scale * displayScale)))
    }

    private var thumbnail: Thumbnail? {
        guard let thumbnailResult, thumbnailResult.request == thumbnailRequest else { return nil }
        return thumbnailResult
    }

    private static let ageFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private func size(_ amount: CGFloat) -> CGFloat { amount * scale }

    private var headerColor: Color {
        switch entry.kind {
        case .image: return ShelfColor.rgb(0x37353e)
        case .link: return ShelfColor.rgb(0x2d4148)
        case .text: return ShelfColor.rgb(0x313b50)
        case .file: return ShelfColor.rgb(0x36373b)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            preview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
        .frame(width: size(164), height: height)
        .background(ShelfColor.body)
        .clipShape(RoundedRectangle(cornerRadius: size(8)))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: size(9))
                    .inset(by: -size(1))
                    .strokeBorder(ShelfColor.selection, lineWidth: size(2))
                    .allowsHitTesting(false)
            } else {
                RoundedRectangle(cornerRadius: size(8))
                    .strokeBorder(ShelfColor.line, lineWidth: size(0.8))
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .help(Text(entry.displaySourceName ?? entry.kind.label))
        .task(id: entry.id) { appIcon = sourceIcon() }
        .task(id: thumbnailRequest) { [request = thumbnailRequest] in await loadThumbnail(request) }
        .onChange(of: entry.sourceBundleID) { appIcon = sourceIcon() }
        .onChange(of: entry.sourceName) { appIcon = sourceIcon() }
    }

    private var header: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: size(2)) {
                Text(entry.displayAlias ?? entry.kind.label)
                    .lineLimit(1)
                    .font(ShelfType.label)
                TimelineView(.periodic(from: .now, by: 30)) { clock in
                    Text(abs(clock.date.timeIntervalSince(entry.createdAt)) < 60
                         ? "刚刚" : Self.ageFormatter.localizedString(for: entry.createdAt, relativeTo: clock.date))
                        .font(ShelfType.metadata)
                        .monospacedDigit()
                        .foregroundStyle(ShelfColor.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.leading, size(8))
            Spacer(minLength: size(2))
            if entry.isInInbox {
                ClipboardSavedMark()
                    .padding(.trailing, size(5))
                    .help("已存入 括号清单")
            }
            headerIcon
                .frame(width: 28, height: 28)
                .padding(.trailing, size(8))
                .accessibilityHidden(true)
        }
        .foregroundStyle(ShelfColor.text)
        .frame(height: max(36, size(32)))
        .background(headerColor)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ShelfColor.line).frame(height: size(0.65))
        }
    }

    @ViewBuilder
    private var headerIcon: some View {
        if let appIcon {
            Image(nsImage: appIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            RoundedRectangle(cornerRadius: size(6))
                .fill(ShelfColor.activeControl)
                .overlay {
                    NevenActionIcon.named(entry.kind.symbol)
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(ShelfColor.secondary)
                }
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch entry.kind {
        case .image: imagePreview
        case .link: linkPreview
        case .text:
            VStack(spacing: 3) {
                Text(String((entry.text ?? entry.title).prefix(800)))
                    .font(ShelfType.body)
                    .lineLimit(6)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, size(8))
                    .padding(.horizontal, size(8))
                    .clipped()
                detailLabel
            }
        case .file:
            if let thumbnail, let file = thumbnail.file {
                VStack(spacing: size(4)) {
                    Image(nsImage: thumbnail.image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text(file.lastPathComponent)
                        .font(ShelfType.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if entry.fileURLs.count > 1 {
                        Text(entry.detail)
                            .font(ShelfType.metadata)
                            .foregroundStyle(ShelfColor.secondary)
                    }
                }
                .padding(size(6))
            } else {
                fileList
            }
        }
    }

    private var fileList: some View {
        VStack(spacing: 3) {
            GeometryReader { available in
                let rowHeight: CGFloat = 17
                let spacing: CGFloat = 3
                let count = min(4, max(0, Int((available.size.height + spacing) / (rowHeight + spacing))))
                VStack(alignment: .leading, spacing: spacing) {
                    ForEach(Array(entry.fileURLs.prefix(count).enumerated()), id: \.offset) { _, url in
                        NevenActionIcon.document.label(url.lastPathComponent)
                            .font(ShelfType.body)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(height: rowHeight)
                    }
                }
            }
            .padding(.horizontal, size(8))
            .padding(.top, size(6))
            detailLabel
        }
    }

    private var detailLabel: some View {
        Text(entry.detail)
            .font(ShelfType.metadata)
            .foregroundStyle(ShelfColor.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, size(5))
            .padding(.bottom, size(7))
    }

    private var imagePreview: some View {
        ZStack(alignment: .bottom) {
            Canvas { context, canvas in
                let square = size(5.6)
                for row in 0..<Int(ceil(canvas.height / square)) {
                    for column in 0..<Int(ceil(canvas.width / square)) {
                        let rect = CGRect(x: CGFloat(column) * square, y: CGFloat(row) * square, width: square, height: square)
                        let color = (row + column).isMultiple(of: 2) ? ShelfColor.checkerLight : ShelfColor.checkerDark
                        context.fill(Path(rect), with: .color(color))
                    }
                }
            }
            if let thumbnail {
                Image(nsImage: thumbnail.image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(entry.detail)
                .font(ShelfType.metadata)
                .foregroundStyle(ShelfColor.secondary)
                .padding(.horizontal, size(4))
                .padding(.vertical, size(2))
                .background(ShelfColor.body.opacity(0.94), in: RoundedRectangle(cornerRadius: size(4)))
                .padding(.bottom, size(7))
        }
    }

    private var linkPreview: some View {
        VStack(spacing: 0) {
            Group {
                if let appIcon {
                    Image(nsImage: appIcon).resizable().aspectRatio(contentMode: .fit)
                } else {
                    NevenActionIcon.link.image(18).foregroundStyle(ShelfColor.action)
                }
            }
            .frame(maxWidth: size(28), maxHeight: size(28))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: size(2)) {
                Text(linkTitle).font(ShelfType.label)
                Text(entry.detail)
                    .font(ShelfType.metadata)
                    .foregroundStyle(ShelfColor.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, size(8))
            .padding(.bottom, size(7))
        }
    }

    private var linkTitle: String {
        if let text = entry.text, URL(string: text)?.host == nil { return text }
        return entry.title
    }

    private func sourceIcon() -> NSImage? {
        if let id = entry.sourceBundleID {
            if id == Bundle.main.bundleIdentifier { return SuishouBrand.mark }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
        }
        guard let name = entry.sourceName,
              let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name })
        else { return nil }
        return app.processIdentifier == ProcessInfo.processInfo.processIdentifier ? SuishouBrand.mark : app.icon
    }

    private func loadThumbnail(_ request: ThumbnailRequest) async {
        switch entry.kind {
        case .image:
            guard let image = await loadImage(entry, request.maxPixels),
                  !Task.isCancelled else { return }
            thumbnailResult = Thumbnail(request: request, image: image, file: nil)
        case .file:
            guard let file = await ClipboardPreview.fileThumbnail(entry.fileURLs, maxPixels: request.maxPixels),
                  !Task.isCancelled else { return }
            thumbnailResult = Thumbnail(request: request, image: file.image, file: file.url)
        case .link, .text:
            break
        }
    }
}

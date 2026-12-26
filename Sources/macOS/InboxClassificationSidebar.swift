import SwiftUI

private struct ClassificationFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct ClassificationRow: Equatable {
    let id: String
    let section: String
    let isPinned: Bool
    var isHeader: Bool { id == section }
}

private struct ClassificationDrop: Equatable {
    let row: ClassificationRow
    let after: Bool
}

// Track the mouse in a small overlay, without re-rendering the entire list
// for every drag event. Row frames and the scroll viewport are sidebar-local.
private struct SidebarFilingHover: View {
    @ObservedObject var pointer: RecordDragPointer
    let viewport: CGRect
    let folders: [String: CGRect]
    @Binding var direction: Int
    @Binding var revealed: Set<String>

    var body: some View {
        GeometryReader { geometry in
            let origin = geometry.frame(in: .global).origin
            let point = CGPoint(x: pointer.point.x - origin.x, y: pointer.point.y - origin.y)
            let inside = viewport.contains(point)
            let edge = !inside ? 0 : point.y < viewport.minY + 16 ? -1 : point.y > viewport.maxY - 16 ? 1 : 0
            let folder = inside ? folders.first(where: { $0.value.contains(point) })?.key : nil
            Color.clear
                .onChange(of: edge, initial: true) { _, value in direction = value }
                .task(id: folder) {
                    guard let folder else { return }
                    do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                    revealed.insert(folder)
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keep every label on one axis, including imported names with a leading emoji.
struct SidebarItemLabel: View {
    let item: InboxClassificationItem
    let active: Bool
    var module: NevenModule? = nil

    private var leadingEmoji: Character? {
        guard item.smart == nil, item.name.count > 1, let first = item.name.first,
              first.unicodeScalars.contains(where: {
                  $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x20E3
              }) else { return nil }
        return first
    }

    var body: some View {
        let emoji = leadingEmoji
        HStack(spacing: 9) {
            Group {
                if item.smart == nil && module == nil && item.symbol != "folder" {
                    Image(systemName: item.symbol).font(.system(size: 15, weight: .medium))
                } else if let emoji {
                    Text(String(emoji)).font(.system(size: 14))
                } else {
                    let icon = module.map(SidebarIcon.module) ?? item.smart?.sidebarIcon ?? .folder
                    icon.glyph(17, selected: active)
                }
            }
            .frame(width: 18, height: 18)
            .foregroundStyle(item.appearance?.tint ?? (active ? SuishouTheme.workspaceUpcoming : SuishouTheme.ink.opacity(0.78)))
            .accessibilityHidden(true)
            Text(emoji == nil ? item.name : String(item.name.dropFirst()).trimmingCharacters(in: .whitespaces))
                .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

private enum ClassificationEdit: Identifiable {
    case addSection, addTopic(String), renameSection(String, String), renameItem(String, String)

    var id: String {
        switch self {
        case .addSection: "add-section"
        case .addTopic(let id): "add-" + id
        case .renameSection(let id, _), .renameItem(let id, _): "rename-" + id
        }
    }
    var title: String {
        switch self {
        case .addSection: "新建分区"
        case .addTopic: "新建分类"
        case .renameSection: "重命名分区"
        case .renameItem: "重命名分类"
        }
    }
    var name: String {
        switch self {
        case .renameSection(_, let name), .renameItem(_, let name): name
        default: ""
        }
    }
}

private struct SidebarSelection: View {
    @ObservedObject var feedback: InboxDetailSession.Feedback
    let module: String
    let itemID: String
    let active: Bool
    let hovered: Bool
    let targeted: Bool

    var body: some View {
        let target = feedback.target
        let provisional = target?.module == module ? target?.selection : nil
        let selected = provisional.map { $0 == itemID } ?? active
        WorkspaceRowHighlight(selected: selected || targeted, hovered: hovered,
                              selectionColor: targeted ? SuishouTheme.accentWash : SuishouTheme.workspaceCategorySelection)
            .transaction { if provisional != nil { $0.disablesAnimations = true } }
    }
}

struct InboxClassificationSidebar: View {
    // SwiftUI's destructive role alone can render as ordinary text in a Mac context menu.
    @MainActor
    static func styleDeletion(in menu: NSMenu) {
        guard let item = menu.items.last,
              ["删除分类…", "删除分区…"].contains(item.title),
              menu.item(withTitle: item.title.replacingOccurrences(of: "删除", with: "重命名")) != nil else { return }
        item.attributedTitle = NSAttributedString(string: item.title, attributes: [.foregroundColor: NSColor.systemRed])
    }

    @ObservedObject var model: InboxClassificationStore
    let feedback: InboxDetailSession.Feedback
    let category: CaptureCategory
    let records: [Capture]
    let counts: [String: Int]
    @Binding var selection: String?
    let deleteItem: (InboxClassificationItem, Set<UUID>?) -> Void
    let recordDropTarget: String?
    let recordPointer: RecordDragPointer?

    @State private var revealedSections: Set<String> = []
    @State private var edit: ClassificationEdit?
    @State private var editingLook: InboxClassificationItem?
    @Namespace private var dragSpace
    @State private var frames: [String: CGRect] = [:]
    @State private var hoveredItemID: String?
    @FocusState private var focusedAdd: String?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragging: ClassificationRow?
    @State private var dragPoint: CGPoint?
    @State private var target: ClassificationDrop?
    @State private var edgeDirection = 0
    private let viewportID = "classification-viewport"
    private let rowHeight: CGFloat = 36
    private var sidebarTitle: some View {
        Text(category.label)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(SuishouTheme.ink)
    }

    var body: some View {
        let sections = model.sections(in: category)
        // InboxClassificationStore already publishes changes at local midnight.
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if model.hasItem(InboxSmartFilter.initial(for: category).rawValue, in: category) {
                    sidebarTitle.accessibilityAddTraits(.isHeader)
                } else {
                    Button { selection = InboxClassificationStore.allRecordsID } label: {
                        sidebarTitle
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看全部" + category.label)
                    .help("查看全部" + category.label)
                }
                Spacer()
                Menu {
                    NevenActionIcon.sectionAdd.button("新建分区…") { edit = .addSection }
                    if sections.contains(where: { !$0.reserved }) {
                        Menu {
                            ForEach(sections.filter { !$0.reserved }) { section in
                                NevenActionIcon.folder.button(section.name) { edit = .addTopic(section.id) }
                            }
                        } label: { NevenActionIcon.folderAdd.label("新建分类") }
                    }
                } label: {
                    NevenActionIcon.add.control(20)
                }
                .workspaceIconMenu()
                .accessibilityIdentifier("sidebarAddCategory")
                .accessibilityLabel("添加分区或分类")
                .help("添加分区或分类")
            }
            .padding(.leading, 14).padding(.trailing, 12)
            .frame(height: 44)
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
                if let menu = note.object as? NSMenu { Self.styleDeletion(in: menu) }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if sections.isEmpty {
                            NevenActionIcon.sectionAdd.button("新建分区…") { edit = .addSection }
                                .buttonStyle(.link)
                                .padding(.leading, 6)
                        }
                        ForEach(sections) { original in
                            let section = displayedSection(original)
                            let expanded = section.isHeaderless || !section.collapsed
                            VStack(alignment: .leading, spacing: 2) {
                                if !section.isHeaderless {
                                    sectionHeader(section, sections: sections.filter { !$0.isHeaderless })
                                        .id(section.id)
                                }
                                if expanded {
                                    ForEach(section.items) { item in
                                        itemRow(item, section: section, sections: sections, count: counts[item.id] ?? 0)
                                            .id(item.id)
                                    }
                                }
                                if expanded && !section.items.isEmpty && section.id != sections.last?.id {
                                    Rectangle().fill(SuishouTheme.workspaceSeparator)
                                        .frame(height: 1)
                                        .padding(.horizontal, 8)
                                        .padding(.top, 9)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(measure(viewportID))
                .task(id: edgeDirection) {
                    guard edgeDirection != 0 else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
                        guard let viewport = frames[viewportID] else { return }
                        let rows = visibleRows()
                        let index = edgeDirection < 0
                            ? rows.lastIndex { (frames[$0.id]?.minY ?? 0) < viewport.minY }
                            : rows.firstIndex { (frames[$0.id]?.maxY ?? 0) > viewport.maxY }
                        guard let index else { return }
                        proxy.scrollTo(rows[index].id, anchor: edgeDirection < 0 ? .top : .bottom)
                    }
                }
            }
        }
        .overlay {
            if let recordPointer, let viewport = frames[viewportID] {
                SidebarFilingHover(pointer: recordPointer, viewport: viewport,
                                   folders: closedFolders(sections), direction: $edgeDirection, revealed: $revealedSections)
            }
        }
        .onChange(of: recordPointer == nil) { _, ended in
            if ended {
                edgeDirection = 0
                revealedSections.removeAll()
            }
        }
        .coordinateSpace(name: dragSpace)
        .onPreferenceChange(ClassificationFrames.self) { latest in
            frames = latest
            if let dragPoint { target = destination(at: dragPoint, in: visibleRows()) }
        }
        .simultaneousGesture(reorderGesture)
        .onChange(of: category) {
            hoveredItemID = nil
            resetDrag()
        }
        .foregroundStyle(SuishouTheme.ink)
        .background(SuishouTheme.sidebar)
        .sheet(item: $editingLook) { item in
            EditTopicAppearance(item: item) { model.styleTopic(item, in: category, look: $0) }
        }
        .sheet(item: $edit) { request in
            ClassificationNameEditor(request: request) { name, look in
                switch request {
                case .addSection: return model.addSection(name, in: category)
                case .addTopic(let section):
                    guard let id = model.addTopic(name, to: section, in: category, appearance: look) else { return false }
                    selection = id
                    return true
                case .renameSection(let id, _), .renameItem(let id, _):
                    return model.rename(id, to: name, in: category)
                }
            }
        }
    }

    private func sectionHeader(_ section: InboxClassificationSection, sections: [InboxClassificationSection]) -> some View {
        HStack(spacing: 3) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    model.toggleSection(section.id, in: category)
                }
            } label: {
                HStack(spacing: 7) {
                    Group {
                        if section.id == category.rawValue + ".overview" {
                            NevenActionIcon.forward.image(13)
                                .rotationEffect(.degrees(section.collapsed ? 0 : 90))
                        } else {
                            folderGlyph(open: !section.collapsed)
                        }
                    }
                    .frame(width: 18)
                    .accessibilityHidden(true)
                    Text(section.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(section.collapsed ? "已折叠" : "已展开")
            .help((section.collapsed ? "展开" : "收起") + section.name)
            if !section.reserved {
                let visible = hoveredItemID == section.id || focusedAdd == section.id || voiceOver
                Button { edit = .addTopic(section.id) } label: {
                    NevenActionIcon.add.image(17)
                        .opacity(visible ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: visible)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceControlStyle())
                .focused($focusedAdd, equals: section.id)
                .accessibilityLabel("在" + section.name + "新建分类")
                .help("新建分类")
            }
        }
        .foregroundStyle(SuishouTheme.muted)
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .frame(height: 30)
        .contentShape(Rectangle())
        .background { WorkspaceRowHighlight(selected: false, hovered: hoveredItemID == section.id) }
        .onHover { hovering in
            if hovering { hoveredItemID = section.id }
            else if hoveredItemID == section.id { hoveredItemID = nil }
        }
        .contextMenu {
            if !section.reserved {
            NevenActionIcon.folderAdd.button("新建分类…") { edit = .addTopic(section.id) }
            NevenActionIcon.compose.button("重命名分区…") { edit = .renameSection(section.id, section.name) }
            }
            if !section.isOverview, let index = sections.firstIndex(where: { $0.id == section.id }) {
                Divider()
                NevenActionIcon.up.button("上移分区") { model.moveSection(section.id, before: sections[index - 1].id, in: category) }
                    .disabled(index <= 1)
                NevenActionIcon.down.button("下移分区") { model.moveSection(section.id, before: sections.dropFirst(index + 2).first?.id, in: category) }
                    .disabled(index + 1 == sections.count)
            }
            if !section.reserved {
                Divider()
                NevenActionIcon.trash.button("删除分区…", role: .destructive) { confirmSectionDeletion(section) }
            }
        }
        .background(measure(section.id))
        .overlay { marker(for: section.id) }
    }

    private func itemRow(_ item: InboxClassificationItem, section: InboxClassificationSection,
                         sections: [InboxClassificationSection], count: Int) -> some View {
        let active = model.effectiveSelection(in: category, selection: selection) == item.id
        let targeted = recordDropTarget == item.id
        let row = HStack(spacing: 0) {
            Button {
                selection = item.id
            } label: {
                HStack(spacing: 4) {
                    SidebarItemLabel(item: item, active: active)
                    Spacer(minLength: 2)
                    if count > 0, item.smart?.isUnsorted != true {
                        Text(count, format: .number)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .fixedSize()
                            .foregroundStyle(SuishouTheme.muted)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: rowHeight)
                .background {
                    SidebarSelection(feedback: feedback, module: category.rawValue, itemID: item.id,
                                     active: active, hovered: hoveredItemID == item.id, targeted: targeted)
                }
                .overlay {
                    if targeted { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(SuishouTheme.accent).allowsHitTesting(false) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering { hoveredItemID = item.id }
                else if hoveredItemID == item.id { hoveredItemID = nil }
            }
            .accessibilityLabel(item.name)
            .accessibilityValue(item.smart?.isUnsorted == true ? "" : "\(count) 条记录")
            .accessibilityAddTraits(active ? .isSelected : [])
            .help(item.name)
            .contextMenu {
                if item.smart == nil {
                    NevenActionIcon.compose.button("重命名分类…") { edit = .renameItem(item.id, item.name) }
                    Button("图标与颜色…", systemImage: "paintpalette") { editingLook = item }
                }
                if !section.isUnfiledSection, let i = section.items.firstIndex(where: { $0.id == item.id }) {
                    NevenActionIcon.up.button("上移分类") { model.moveItem(item.id, to: section.id, before: section.items[i - 1].id, in: category) }
                        .disabled(i == 0)
                    NevenActionIcon.down.button("下移分类") { model.moveItem(item.id, to: section.id, before: section.items.dropFirst(i + 2).first?.id, in: category) }
                        .disabled(i + 1 == section.items.count)
                }
                if item.smart == nil && sections.contains(where: { !$0.reserved && $0.id != section.id }) {
                    Menu("移至分区") {
                        ForEach(sections.filter { !$0.reserved && $0.id != section.id }) { target in
                            Button(target.name) { model.moveItem(item.id, to: target.id, before: nil, in: category) }
                        }
                    }
                }
                if item.smart == nil {
                    Divider()
                    NevenActionIcon.trash.button("删除分类…", role: .destructive) { confirmItemDeletion(item) }
                }
            }
        }
        return Group {
            if item.isFilingDestination {
                row.background {
                    GeometryReader { geometry in
                        let frame = geometry.frame(in: .global)
                        let viewport = geometry.bounds(of: .scrollView(axis: .vertical))
                            .map { $0.offsetBy(dx: frame.minX, dy: frame.minY) } ?? frame
                        Color.clear.preference(key: InboxRecordDropAreas.self, value: [
                            item.id: .init(category: category, frame: viewport.intersection(frame))
                        ])
                    }
                }
            } else {
                row
            }
        }
        .background(measure(item.id))
        .overlay { marker(for: item.id) }
    }

    private func folderGlyph(open: Bool) -> some View {
        SidebarIcon.folder.glyph(16, selected: open)
    }

    private func confirmItemDeletion(_ item: InboxClassificationItem) {
        guard item.smart == nil else { return }
        let message = "这个分类中的记录将回到「待分类」，所有记录都会保留。"
        let members = model.recordIDs(in: item.id, category: category, records: records)
        if members.isEmpty {
            if confirmDeletion(of: item.name, kind: "分类", message: message) { deleteItem(item, nil) }
            return
        }
        let alert = deletionAlert(of: item.name, kind: "分类", message: message +
                                  "\n\n也可以将分类和其中的 \(members.count) 条记录一并移入「最近删除」。")
        alert.addButton(withTitle: "仅删除分类").hasDestructiveAction = true
        alert.addButton(withTitle: "删除分类和内容").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertSecondButtonReturn: deleteItem(item, nil)
        case .alertThirdButtonReturn: deleteItem(item, members)
        default: break
        }
    }

    private func confirmSectionDeletion(_ section: InboxClassificationSection) {
        let message: String
        if section.items.isEmpty {
            message = "将从「" + category.label + "」中删除这个空分区。"
        } else {
            let destination = model.destinationForDeletingSection(section.id, in: category)
            let count = String(section.items.count)
            if let destination, !destination.isUngrouped {
                message = "其中的 " + count + " 个分类将移至「" + destination.name + "」分区，记录和分类归属都会保留。"
            } else {
                message = "其中的 " + count + " 个分类将保留为未分区，记录和分类归属都会保留。"
            }
        }
        guard confirmDeletion(of: section.name, kind: "分区", message: message) else { return }
        let active = model.effectiveSelection(in: category, selection: selection)
        model.deleteSection(section.id, in: category, revealing: active)
    }

    private func confirmDeletion(of name: String, kind: String, message: String) -> Bool {
        let alert = deletionAlert(of: name, kind: kind, message: message)
        alert.addButton(withTitle: "删除" + kind).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func deletionAlert(of name: String, kind: String, message: String) -> NSAlert {
        // A standalone alert remains available when a transient sidebar popover resigns key.
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除" + kind + "「" + name + "」？"
        alert.informativeText = message
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        return alert
    }

    private func measure(_ id: String) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: ClassificationFrames.self, value: [id: proxy.frame(in: .named(dragSpace))])
        }
    }

    private func closedFolders(_ sections: [InboxClassificationSection]) -> [String: CGRect] {
        var folders: [String: CGRect] = [:]
        for section in sections where section.collapsed && !section.reserved && !section.items.isEmpty &&
            !revealedSections.contains(section.id) {
            folders[section.id] = frames[section.id]
        }
        return folders
    }

    // Peeking into a folder while filing must not change its stored collapse setting.
    private func displayedSection(_ section: InboxClassificationSection) -> InboxClassificationSection {
        var copy = section
        if revealedSections.contains(section.id) { copy.collapsed = false }
        return copy
    }

    private func visibleRows() -> [ClassificationRow] {
        model.sections(in: category).map(displayedSection).flatMap { section in
            let header = section.isHeaderless ? [] : [ClassificationRow(id: section.id, section: section.id, isPinned: section.isPinned)]
            let items = section.isHeaderless || !section.collapsed ? section.items : []
            return header + items.map { ClassificationRow(id: $0.id, section: section.id, isPinned: section.isUnfiledSection) }
        }
    }

    @ViewBuilder private func marker(for id: String) -> some View {
        if let target, let dragging, target.row.id == id, dragging.id != id {
            if target.row.isHeader && !dragging.isHeader {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(SuishouTheme.accent.opacity(0.8), lineWidth: 1)
                    .allowsHitTesting(false)
            } else {
                VStack(spacing: 0) {
                    if target.after { Spacer(minLength: 0) }
                    Rectangle().fill(SuishouTheme.accent).frame(height: 2)
                    if !target.after { Spacer(minLength: 0) }
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func destination(at point: CGPoint, in rows: [ClassificationRow]) -> ClassificationDrop? {
        guard let viewport = frames[viewportID], viewport.contains(point) else { return nil }
        // Keep the gaps between sections and the empty space below the last row valid destinations.
        if let next = rows.first(where: { (frames[$0.id]?.maxY ?? -.infinity) >= point.y }), let frame = frames[next.id] {
            guard !next.isPinned else { return nil }
            return ClassificationDrop(row: next, after: point.y >= frame.midY)
        }
        guard let last = rows.last, !last.isPinned else { return nil }
        return ClassificationDrop(row: last, after: true)
    }

    private var reorderGesture: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(dragSpace))
            .onChanged { value in
                guard let viewport = frames[viewportID], viewport.contains(value.startLocation) else { return }
                let rows = visibleRows()
                if dragging == nil {
                    dragging = rows.first { !$0.isPinned && frames[$0.id]?.contains(value.startLocation) == true }
                }
                guard dragging != nil else { return }
                dragPoint = value.location
                target = destination(at: value.location, in: rows)
                if viewport.contains(value.location) {
                    edgeDirection = value.location.y < viewport.minY + 16 ? -1 : (value.location.y > viewport.maxY - 16 ? 1 : 0)
                } else { edgeDirection = 0 }
            }
            .onEnded { value in
                defer { resetDrag() }
                let rows = visibleRows()
                guard frames[viewportID]?.contains(value.startLocation) == true,
                      let source = dragging ?? rows.first(where: { !$0.isPinned && frames[$0.id]?.contains(value.startLocation) == true }),
                      let dest = destination(at: value.location, in: rows), source.id != dest.row.id else { return }
                let sections = model.sections(in: category)
                guard let sectionIndex = sections.firstIndex(where: { $0.id == dest.row.section }) else { return }
                if source.isHeader {
                    let before = dest.after ? sections.dropFirst(sectionIndex + 1).first?.id : dest.row.section
                    model.moveSection(source.id, before: before, in: category)
                } else {
                    let items = sections[sectionIndex].items
                    let before: String?
                    if dest.row.isHeader { before = nil }
                    else if dest.after, let index = items.firstIndex(where: { $0.id == dest.row.id }) {
                        before = items.dropFirst(index + 1).first?.id
                    } else { before = dest.row.id }
                    model.moveItem(source.id, to: dest.row.section, before: before, in: category)
                }
            }
    }

    private func resetDrag() {
        dragging = nil
        dragPoint = nil
        target = nil
        edgeDirection = 0
    }

}

private struct ClassificationNameEditor: View {
    let request: ClassificationEdit
    let save: (String, TopicAppearance?) -> Bool
    @State private var look = TopicAppearance()
    @State private var name: String
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(request: ClassificationEdit, save: @escaping (String, TopicAppearance?) -> Bool) {
        self.request = request
        self.save = save
        _name = State(initialValue: request.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.title).font(.system(size: 17, weight: .semibold))
            TextField("名称", text: $name)
                .focused($focused)
                .onSubmit(submit)
            if case .addTopic = request { TopicAppearancePicker(look: $look) }
            if failed { Text("未能保存，请重试。").font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if save(name, look.saved(after: nil)) { dismiss() } else { failed = true }
    }
}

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
    var isHeader: Bool { id == section }
}

private struct ClassificationDrop: Equatable {
    let row: ClassificationRow
    let after: Bool
}

private struct SidebarFolderGlyph: Shape {
    let open: Bool

    func path(in rect: CGRect) -> Path {
        let outline = Path { path in
            path.move(to: CGPoint(x: 1.5, y: 11.9))
            path.addLine(to: CGPoint(x: 1.5, y: 4.9))
            path.addQuadCurve(to: CGPoint(x: 3, y: 3.4), control: CGPoint(x: 1.5, y: 3.4))
            path.addLine(to: CGPoint(x: 5.8, y: 3.4))
            path.addLine(to: CGPoint(x: 7.6, y: 5))
            path.addLine(to: CGPoint(x: 12.6, y: 5))
            path.addQuadCurve(to: CGPoint(x: 14, y: 6.4), control: CGPoint(x: 14, y: 5))
            if open {
                path.addLine(to: CGPoint(x: 14, y: 7.6))
                path.move(to: CGPoint(x: 1.5, y: 11.9))
                path.addLine(to: CGPoint(x: 3.7, y: 7.8))
                path.addQuadCurve(to: CGPoint(x: 4.7, y: 7.2), control: CGPoint(x: 4.1, y: 7.2))
                path.addLine(to: CGPoint(x: 14.9, y: 7.2))
                path.addQuadCurve(to: CGPoint(x: 15.3, y: 8.1), control: CGPoint(x: 15.7, y: 7.2))
                path.addLine(to: CGPoint(x: 13.1, y: 12.4))
                path.addQuadCurve(to: CGPoint(x: 11.9, y: 13.1), control: CGPoint(x: 12.7, y: 13.1))
            } else {
                path.addLine(to: CGPoint(x: 14, y: 11.9))
                path.addQuadCurve(to: CGPoint(x: 12.8, y: 13.1), control: CGPoint(x: 14, y: 13.1))
            }
            path.addLine(to: CGPoint(x: 2.7, y: 13.1))
            path.addQuadCurve(to: CGPoint(x: 1.5, y: 11.9), control: CGPoint(x: 1.5, y: 13.1))
            if !open {
                path.move(to: CGPoint(x: 1.5, y: 7.2))
                path.addLine(to: CGPoint(x: 14, y: 7.2))
            }
        }
        return outline.applying(CGAffineTransform(scaleX: rect.width / 16, y: rect.height / 16))
    }
}

/// Keep every label on one axis, including imported names with a leading emoji.
struct SidebarItemLabel: View {
    let item: InboxClassificationItem
    let active: Bool
    let today: Int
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
                if let emoji {
                    Text(String(emoji)).font(.system(size: 14))
                } else if item.smart == .taskToday || item.smart == .ideaToday || item.smart == .collectionToday || item.smart == .taskNextSeven || item.smart == .taskUndated {
                    TimelineView(.everyMinute) { tick in
                        SidebarDateGlyph(filter: item.smart, today: Calendar.current.component(.day, from: tick.date))
                    }
                } else if let glyph = module ?? item.smart?.moduleGlyph {
                    glyph.glyph(17, selected: active)
                } else if item.smart != nil {
                    Image(systemName: item.symbol)
                        .font(.system(size: 14, weight: .regular))
                } else {
                    SidebarFolderGlyph(open: active)
                        .stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                        .frame(width: 17, height: 17)
                }
            }
            .frame(width: 18, height: 18)
            .foregroundStyle(active ? SuishouTheme.workspaceUpcoming : SuishouTheme.ink.opacity(0.78))
            .accessibilityHidden(true)
            Text(emoji == nil ? item.name : String(item.name.dropFirst()).trimmingCharacters(in: .whitespaces))
                .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

private struct SidebarDateGlyph: View {
    let filter: InboxSmartFilter?
    let today: Int

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().frame(height: 1.25).padding(.top, 3)
            Group {
                if filter == .taskToday || filter == .ideaToday || filter == .collectionToday {
                    Text(String(today))
                } else if filter == .taskNextSeven {
                    HStack(spacing: 0) {
                        Text("7")
                        Image(systemName: "arrow.right").font(.system(size: 6, weight: .bold))
                    }
                } else {
                    Image(systemName: "minus").font(.system(size: 8, weight: .bold))
                }
            }
            .font(.system(size: 8, weight: .bold, design: .rounded))
            .frame(maxHeight: .infinity)
        }
        .frame(width: 15, height: 15)
        .overlay { RoundedRectangle(cornerRadius: 3.5).strokeBorder(lineWidth: 1.25) }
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
    @ObservedObject var model: InboxClassificationStore
    let feedback: InboxDetailSession.Feedback
    let category: CaptureCategory
    let records: [Capture]
    let counts: [String: Int]
    @Binding var selection: String?
    let deleteItem: (InboxClassificationItem, Set<UUID>?) -> Void
    let recordDropTarget: String?

    @State private var edit: ClassificationEdit?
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
        let today = Calendar.current.component(.day, from: Date())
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
                    Button("新建分区…") { edit = .addSection }
                    if sections.contains(where: { !$0.reserved }) {
                        Menu("新建分类") {
                            ForEach(sections.filter { !$0.reserved }) { section in
                                Button(section.name) { edit = .addTopic(section.id) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 14, weight: .regular))
                        .foregroundStyle(SuishouTheme.muted)
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("添加分区或分类")
                .help("添加分区或分类")
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if sections.isEmpty {
                            Button("新建分区…") { edit = .addSection }
                                .buttonStyle(.link)
                                .padding(.leading, 6)
                        }
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 2) {
                                if !section.isUngrouped {
                                    sectionHeader(section, sections: sections.filter { !$0.isUngrouped })
                                        .id(section.id)
                                }
                                if section.isUngrouped || !section.collapsed {
                                    ForEach(section.items) { item in
                                        itemRow(item, section: section, sections: sections, count: counts[item.id] ?? 0, today: today)
                                            .id(item.id)
                                    }
                                }
                                if !section.collapsed && !section.items.isEmpty && section.id != sections.last?.id {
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
        .sheet(item: $edit) { request in
            ClassificationNameEditor(request: request) { name in
                switch request {
                case .addSection: return model.addSection(name, in: category)
                case .addTopic(let section):
                    guard let id = model.addTopic(name, to: section, in: category) else { return false }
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
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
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
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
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
            Button("新建分类…") { edit = .addTopic(section.id) }
            Button("重命名分区…") { edit = .renameSection(section.id, section.name) }
            }
            if !section.isOverview, let index = sections.firstIndex(where: { $0.id == section.id }) {
                Divider()
                Button("上移分区") { model.moveSection(section.id, before: sections[index - 1].id, in: category) }
                    .disabled(index <= 1)
                Button("下移分区") { model.moveSection(section.id, before: sections.dropFirst(index + 2).first?.id, in: category) }
                    .disabled(index + 1 == sections.count)
            }
            if !section.reserved {
                Divider()
                Button("删除分区…", role: .destructive) { confirmSectionDeletion(section) }
            }
        }
        .background(measure(section.id))
        .overlay { marker(for: section.id) }
    }

    private func itemRow(_ item: InboxClassificationItem, section: InboxClassificationSection,
                         sections: [InboxClassificationSection], count: Int, today: Int) -> some View {
        let active = model.effectiveSelection(in: category, selection: selection) == item.id
        let targeted = recordDropTarget == item.id
        let row = HStack(spacing: 0) {
            Button {
                selection = item.id
            } label: {
                HStack(spacing: 4) {
                    SidebarItemLabel(item: item, active: active, today: today)
                    Spacer(minLength: 2)
                    if count > 0 {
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
            .accessibilityValue("\(count) 条记录")
            .accessibilityAddTraits(active ? .isSelected : [])
            .help(item.name)
            .contextMenu {
                if item.smart == nil { Button("重命名分类…") { edit = .renameItem(item.id, item.name) } }
                if let i = section.items.firstIndex(where: { $0.id == item.id }) {
                    Button("上移分类") { model.moveItem(item.id, to: section.id, before: section.items[i - 1].id, in: category) }
                        .disabled(i == 0)
                    Button("下移分类") { model.moveItem(item.id, to: section.id, before: section.items.dropFirst(i + 2).first?.id, in: category) }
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
                    Button("删除分类…", role: .destructive) { confirmItemDeletion(item) }
                }
            }
        }
        return Group {
            if item.smart == nil {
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
        SidebarFolderGlyph(open: open)
            .stroke(style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round))
            .frame(width: 16, height: 16)
    }

    private func confirmItemDeletion(_ item: InboxClassificationItem) {
        let message: String
        if item.smart != nil {
            message = "将删除这个筛选分类。「" + category.label + "」中的所有记录都会保留。"
        } else if category == .idea, model.hasItem(InboxSmartFilter.ideaUnsorted.rawValue, in: .idea) {
            let unsorted = model.title(in: .idea, selection: InboxSmartFilter.ideaUnsorted.rawValue)
            message = "这个分类中的笔记将回到「" + unsorted + "」，所有笔记都会保留。"
        } else {
            message = "这个分类中的记录将解除分类归属，仍保存在「" + category.label + "」中。"
        }
        let members = item.smart == nil ? model.recordIDs(in: item.id, category: category, records: records) : []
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

    private func visibleRows() -> [ClassificationRow] {
        model.sections(in: category).flatMap { section in
            let header = section.isUngrouped ? [] : [ClassificationRow(id: section.id, section: section.id)]
            let items = section.isUngrouped || !section.collapsed ? section.items : []
            return header + items.map { ClassificationRow(id: $0.id, section: section.id) }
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
            return ClassificationDrop(row: next, after: point.y >= frame.midY)
        }
        return rows.last.map { ClassificationDrop(row: $0, after: true) }
    }

    private var reorderGesture: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(dragSpace))
            .onChanged { value in
                guard let viewport = frames[viewportID], viewport.contains(value.startLocation) else { return }
                let rows = visibleRows()
                if dragging == nil {
                    dragging = rows.first { frames[$0.id]?.contains(value.startLocation) == true }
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
                      let source = dragging ?? rows.first(where: { frames[$0.id]?.contains(value.startLocation) == true }),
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
    let save: (String) -> Bool
    @State private var name: String
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(request: ClassificationEdit, save: @escaping (String) -> Bool) {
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
        .frame(width: 300)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if save(name) { dismiss() } else { failed = true }
    }
}

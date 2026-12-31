import SwiftUI
import UniformTypeIdentifiers

// Both boards use the same in-process gesture. A preview index can never
// trigger a write on the live board, even if the source view has disappeared.
struct FilingDrag: Codable, Transferable {
    enum Item: Codable {
        case previewEntry(Int)
        case record(UUID, from: String?)
    }

    let preview: UUID
    let item: Item

    #if BRACKET_PUBLIC_CN
    static let type = UTType(exportedAs: PublicEdition.base + ".filing-row")
    #else
    static let type = UTType(exportedAs: "com.neven.suishouinbox.filing-row")
    #endif
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: type).visibility(.ownProcess)
    }
}

struct FilingBoardView: View {
    let preview: UUID
    let entries: [InsightEntry]
    @Binding var plan: FilingBoardPlan
    let draft: (String) throws -> SidebarAddition
    let open: (InsightEntry) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var landed: Int?
    @State private var naming = false
    @State private var name = ""
    @State private var namingError: String?
    @State private var choosing = false
    @State private var dropIndex: Int?

    #if os(macOS)
    private let gap: CGFloat = 12
    private let inset: CGFloat = 18
    private let rowHeight: CGFloat = 32
    private let headerHeight: CGFloat = 44
    private let minWidth: CGFloat = 222
    private let surface = SuishouTheme.panel
    #else
    private let gap: CGFloat = 10
    private let inset: CGFloat = 13
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .headline) private var headerHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .subheadline) private var minWidth: CGFloat = 154
    private let surface = Color(uiColor: .secondarySystemGroupedBackground)
    #endif

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.26) }

    var body: some View {
        let visible = Set(plan.visible)
        let other = plan.folders.filter { !visible.contains($0.id) }
        let groups = Dictionary(grouping: entries) { entry -> String? in
            if case let .topic(key) = plan.decisions[entry.id] { return key }
            return nil
        }
        GeometryReader { viewport in
            let width = max(1, viewport.size.width - 2 * inset)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: gap) {
                        if !plan.visible.isEmpty { cards(groups, width: width, height: viewport.size.height) }
                        tray(groups[nil] ?? [], width: width, other: other, scroll: scroll)
                    }
                    .frame(width: width)
                    .padding(inset)
                }
                .scrollBounceBehavior(.basedOnSize)
                .alert("新建分类", isPresented: $naming) {
                    TextField("分类名称", text: $name)
                    Button("取消", role: .cancel) { dropIndex = nil }
                    Button("添加") {
                        do {
                            let addition = try draft(name)
                            plan.add(addition)
                            reveal(addition.id.uuidString, scroll: scroll)
                        } catch { namingError = error.localizedDescription }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .alert("未能添加分类", isPresented: Binding(get: { namingError != nil }, set: { if !$0 { namingError = nil } })) {
                    Button("重新输入") { naming = true }
                    Button("取消", role: .cancel) { dropIndex = nil }
                } message: { Text(namingError ?? "") }
            }
        }
        .task(id: landed) {
            guard landed != nil else { return }
            try? await Task.sleep(for: .milliseconds(650))
            if !Task.isCancelled { withAnimation(motion) { landed = nil } }
        }
    }

    private func reveal(_ key: String, scroll: ScrollViewProxy) {
        withAnimation(motion) {
            plan.show(key)
            if let dropIndex { move(dropIndex, to: key) }
            dropIndex = nil
        }
        DispatchQueue.main.async { withAnimation(motion) { scroll.scrollTo(key) } }
    }

    private func move(_ index: Int, to key: String?) {
        withAnimation(motion) {
            plan.move(index, to: key.map(FilingDecision.topic))
            landed = index
        }
    }

    /// Prefer longer titles on a four-folder Mac board when two columns
    /// still leave the tray visible. Denser batches can use all three columns.
    private func columnWidth(_ counts: [Int], trayCount: Int, width: CGFloat, height: CGFloat) -> CGFloat {
        #if os(macOS)
        if counts.count == 4, width >= 3 * minWidth + 2 * gap {
            let wide = (width - gap) / 2
            let frames = FilingBoardLayout.frames(rowCounts: counts, width: width, gap: gap, minimumColumnWidth: wide,
                                                  headerHeight: headerHeight, rowHeight: rowHeight)
            let trayRows = CGFloat((trayCount + 2) / 3)
            let total = (frames.map(\.maxY).max() ?? 0) + gap + headerHeight + trayRows * rowHeight + 6 + 2 * inset
            if total <= height { return wide }
        }
        #endif
        return minWidth
    }

    private func cards(_ groups: [String?: [InsightEntry]], width: CGFloat, height: CGFloat) -> some View {
        let folders = Dictionary(uniqueKeysWithValues: plan.folders.map { ($0.id, $0) })
        let counts = plan.visible.map { groups[$0]?.count ?? 0 }
        let minimum = columnWidth(counts, trayCount: groups[nil]?.count ?? 0, width: width, height: height)
        let frames = FilingBoardLayout.frames(rowCounts: counts, width: width, gap: gap, minimumColumnWidth: minimum,
                                              headerHeight: headerHeight, rowHeight: rowHeight)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(plan.visible.enumerated()), id: \.element) { offset, key in
                if let folder = folders[key] {
                    let frame = frames[offset]
                    let span = FilingBoardLayout.span(for: frame, width: width, gap: gap, minimumColumnWidth: minimum)
                    let rows = groups[key] ?? []
                    VStack(spacing: 0) {
                        HStack(spacing: 6) {
                            FilingTopicHeading(name: folder.name, appearance: folder.appearance)
                            Spacer(minLength: 0)
                            if !rows.isEmpty {
                                Text("\(rows.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 13)
                        .frame(height: headerHeight - FilingBoardLayout.bottomInset)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("filingFolder-" + key)
                        .help(folder.name)
                        grid(rows, columns: span)
                    }
                    .frame(width: frame.width, height: frame.height, alignment: .top)
                    .background(surface, in: RoundedRectangle(cornerRadius: FilingBoardLayout.cardRadius, style: .continuous))
                    .modifier(FilingDropArea(preview: preview) { move($0, to: key) })
                    .offset(x: frame.minX, y: frame.minY)
                    .id(key)
                }
            }
        }
        .frame(width: width, height: frames.map(\.maxY).max() ?? 0, alignment: .topLeading)
    }

    private func tray(_ rows: [InsightEntry], width: CGFloat, other: [FilingBoardPlan.Folder],
                      scroll: ScrollViewProxy) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                                  : AnyLayout(HStackLayout(spacing: 2))
        return VStack(spacing: 0) {
            layout {
                HStack(spacing: 6) {
                    SidebarIcon.tray.glyph(CGFloat(NevenActionIcon.menuSide), selected: false)
                    Text("待分类").fontWeight(.medium)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: headerHeight, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("filingTray")
                .modifier(FilingDropArea(preview: preview) { move($0, to: nil) })
                if !other.isEmpty {
                    Button("其他分类") { choose(nil, new: false) }
                        .padding(.horizontal, 8).frame(minHeight: headerHeight)
                        .modifier(FilingDropArea(preview: preview) { choose($0, new: false) })
                        .confirmationDialog("其他分类", isPresented: $choosing) {
                            ForEach(other) { folder in
                                Button(folder.name) { reveal(folder.id, scroll: scroll) }
                            }
                        }
                }
                Button { choose(nil, new: true) } label: {
                    NevenActionIcon.add.label("新建分类")
                        .padding(.horizontal, 9).frame(minHeight: headerHeight).contentShape(Rectangle())
                }
                .modifier(FilingDropArea(preview: preview) { choose($0, new: true) })
            }
            .font(.subheadline).buttonStyle(.borderless).foregroundStyle(.secondary)
            if !rows.isEmpty {
                let span = FilingBoardLayout.span(for: CGRect(x: 0, y: 0, width: width, height: 0),
                                                  width: width, gap: gap, minimumColumnWidth: minWidth)
                grid(rows, columns: span)
                    .padding(.bottom, 6)
                    .modifier(FilingDropArea(preview: preview) { move($0, to: nil) })
            }
        }
        .padding(.horizontal, 3)
        .background(surface.opacity(0.56), in: RoundedRectangle(cornerRadius: FilingBoardLayout.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FilingBoardLayout.cardRadius, style: .continuous)
                .strokeBorder(.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .allowsHitTesting(false)
        }
    }

    private func choose(_ index: Int?, new: Bool) {
        dropIndex = index
        name = ""
        if new { naming = true } else { choosing = true }
    }

    private func grid(_ rows: [InsightEntry], columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: columns), spacing: 0) {
            ForEach(rows) { entry in
                FilingBoardRow(title: entry.title, drag: .init(preview: preview, item: .previewEntry(entry.id)),
                               height: rowHeight, landed: landed == entry.id, badge: badge(entry.id)) { open(entry) }
            }
        }
        .padding(.horizontal, 6)
    }

    private func badge(_ index: Int) -> String? {
        switch plan.decisions[index] {
        case .task: return "转任务"
        case .trash: return "移除"
        default: return plan.extraActionLabel(index)
        }
    }
}

struct FilingTopicHeading: View {
    let name: String
    let appearance: TopicAppearance?
    var unsorted = false

    var body: some View {
        let icon = appearance?.icon ?? "folder"
        let emoji = name.topicEmoji
        let label = emoji == nil ? name : String(name.dropFirst()).trimmingCharacters(in: .whitespaces)
        if let emoji, icon == "folder" {
            Text(String(emoji)).font(.headline)
        } else {
            (unsorted ? SidebarIcon.tray : .topic(icon))
                .glyph(CGFloat(NevenActionIcon.menuSide), selected: false)
                .foregroundStyle(appearance?.tint ?? .secondary)
        }
        if !label.isEmpty {
            Text(label).font(.headline).lineLimit(1).truncationMode(.middle)
        }
    }
}

struct FilingBoardRow: View {
    let title: String
    let drag: FilingDrag
    let height: CGFloat
    let landed: Bool
    var badge: String?
    var selected = false
    var completed = false
    let open: () -> Void
    @State private var lifted = false
    @State private var hovering = false

    private var identifier: String {
        switch drag.item {
        case .previewEntry(let index): "filingEntry-\(index)"
        case .record(let id, _): "categoryEntry-" + id.uuidString
        }
    }

    private var hint: String {
        switch drag.item {
        case .previewEntry: "查看原文或修改分类"
        case .record: "打开详情，或拖到其他分类"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let row = Button(action: open) {
            HStack(spacing: 4) {
                Text(title)
                    #if os(macOS)
                    .font(.body).lineLimit(1)
                    #else
                    .font(.subheadline).lineLimit(2)
                    #endif
                    .multilineTextAlignment(.leading)
                    .strikethrough(completed)
                    .foregroundStyle(completed ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let badge { Text(badge).font(.caption2).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 7)
            .frame(height: height)
            .opacity(lifted ? 0.28 : 1)
            .background(shape.fill(landed || selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(hovering ? 0.05 : 0)))
            .overlay { if lifted { shape.strokeBorder(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(hint)
        .help(title)
        .draggable(drag) {
            Text(title).font(.body).lineLimit(2)
                .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: 230, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
        }
        if #available(macOS 26, iOS 27, *) {
            #if os(macOS)
            let operations = DragConfiguration.OperationsWithinApp(allowCopy: false, allowMove: true)
            #else
            let operations = DragConfiguration.OperationsWithinApp(allowMove: true)
            #endif
            row.dragConfiguration(.init(operationsWithinApp: operations, operationsOutsideApp: .init(allowCopy: false)))
                .onDragSessionUpdated { session in lifted = session.phase == .active }
        } else {
            row
        }
    }
}

struct FilingDropArea: ViewModifier {
    let preview: UUID
    private let accept: (FilingDrag.Item) -> Void
    @State private var targeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(preview: UUID, accept: @escaping (Int) -> Void) {
        self.preview = preview
        self.accept = { if case .previewEntry(let index) = $0 { accept(index) } }
    }

    init(board: UUID, move: @escaping (UUID, String?) -> Void) {
        self.preview = board
        self.accept = { if case .record(let id, let source) = $0 { move(id, source) } }
    }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay {
                let shape = RoundedRectangle(cornerRadius: FilingBoardLayout.cardRadius, style: .continuous)
                shape.fill(Color.accentColor.opacity(targeted ? 0.09 : 0))
                    .overlay(shape.strokeBorder(Color.accentColor.opacity(targeted ? 1 : 0), lineWidth: 2))
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: targeted)
            .onDrop(of: [FilingDrag.type], delegate: FilingDrop(preview: preview, targeted: $targeted, accept: accept))
    }
}

private struct FilingDrop: DropDelegate {
    let preview: UUID
    @Binding var targeted: Bool
    let accept: (FilingDrag.Item) -> Void

    func dropEntered(info: DropInfo) {
        #if os(iOS)
        if !targeted { UISelectionFeedbackGenerator().selectionChanged() }
        #endif
        targeted = true
    }

    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        let providers = info.itemProviders(for: [FilingDrag.type])
        guard providers.count == 1, let provider = providers.first else { return false }
        _ = provider.loadTransferable(type: FilingDrag.self) { result in
            guard case .success(let drag) = result, drag.preview == preview else { return }
            DispatchQueue.main.async { accept(drag.item) }
        }
        return true
    }
}

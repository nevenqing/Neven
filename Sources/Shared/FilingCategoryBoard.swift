import SwiftUI

/// A projection of the host's filtered, ordered records. It never invokes the
/// suggestion engine or stores its own copy of the sidebar's memberships.
struct CategoryBoardGroup: Identifiable {
    let topic: InboxClassificationItem?
    var records = [Capture]()
    var id: String { topic?.id ?? "unsorted" }
    var name: String { topic?.name ?? "待分类" }

    static func groups(category: CaptureCategory, records: [Capture], topics: [InboxClassificationItem],
                       topicID: (Capture) -> String?, order: [String: Int]) -> [Self] {
        var groups = [Self(topic: nil)]
        var offsets = [String: Int]()
        for topic in topics where topic.smart == nil && offsets[topic.id] == nil {
            offsets[topic.id] = groups.count
            groups.append(Self(topic: topic))
        }
        for record in records where record.category == category && record.archivedTaskStatus == nil {
            let index = topicID(record).flatMap { offsets[$0] } ?? 0
            groups[index].records.append(record)
        }
        // Place active folders first on entry. Keep the same order while
        // filing so another drop doesn't require hunting for the target.
        return groups.sorted { a, b in
            if !order.isEmpty { return (order[a.id] ?? Int.max) < (order[b.id] ?? Int.max) }
            return a.records.count > b.records.count
        }
    }
}

struct CategoryBoard: View {
    let category: CaptureCategory
    let records: [Capture]
    let topics: [InboxClassificationItem]
    let topicID: (Capture) -> String?
    let selectedID: UUID?
    var revealID: UUID? = nil
    let title: (Capture) -> String
    let open: (Capture) -> Void
    let openTopic: (String?) -> Void
    // Always pass the expected source, including on undo. The host reloads
    // the current record so a concurrent text edit is never written back.
    let move: (Capture, String?, String?) -> Bool
    var onUndoChange: ((Date?, (() -> Void)?) -> Void)? = nil

    @State private var boardID = UUID()
    @State private var order = [String: Int]()
    @State private var expanded = Set<String>()
    @State private var feedback: Feedback?
    @State private var landed: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private struct Transfer {
        let record: Capture
        let from: String?
        let to: String?
    }

    private struct Feedback: Identifiable {
        let id = UUID()
        let message: String
        var transfer: Transfer?
    }

    #if os(macOS)
    private let gap: CGFloat = 12
    private let inset: CGFloat = 16
    private let rowHeight: CGFloat = 32
    private let headerHeight: CGFloat = 44
    private let minWidth: CGFloat = 222
    private let surface = SuishouTheme.panel
    private let background = SuishouTheme.sidebar
    private let limit = 7
    #else
    private let gap: CGFloat = 10
    private let inset: CGFloat = 14
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .headline) private var headerHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .subheadline) private var minWidth: CGFloat = 154
    private let surface = Color(uiColor: .secondarySystemGroupedBackground)
    private let background = Color.clear
    private let limit = 5
    #endif

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.26) }

    var body: some View {
        let groups = CategoryBoardGroup.groups(category: category, records: records, topics: topics, topicID: topicID, order: order)
        GeometryReader { viewport in
            let width = max(1, viewport.size.width - 2 * inset)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: gap) {
                        cards(groups, width: width)
                        if records.isEmpty {
                            Text("暂无记录").font(.subheadline).foregroundStyle(.secondary).padding(.top, 16)
                        }
                    }
                    .padding(inset)
                }
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityIdentifier("categoryBoard")
                .safeAreaInset(edge: .bottom, spacing: 0) { notice }
                .onChange(of: revealID, initial: true) { _, id in
                    guard let id, let target = groups.first(where: { $0.records.contains { $0.id == id } }) else { return }
                    if !target.records.prefix(limit).contains(where: { $0.id == id }) { expanded.insert(target.id) }
                    DispatchQueue.main.async { withAnimation(motion) { scroll.scrollTo(id, anchor: .center) } }
                }
            }
        }
        .background(background)
        .onChange(of: groups.map(\.id), initial: true) { _, keys in
            order = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($0.element, $0.offset) })
        }
        .task(id: feedback?.id) {
            guard let current = feedback else { return }
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            withAnimation(motion) { landed = nil }
            try? await Task.sleep(for: .seconds(voiceOver ? 12 : current.transfer == nil ? 2 : 6))
            guard !Task.isCancelled, feedback?.id == current.id else { return }
            withAnimation(motion) { feedback = nil }
            onUndoChange?(nil, nil)
        }
        .onDisappear { onUndoChange?(nil, nil) }
    }

    private func cards(_ groups: [CategoryBoardGroup], width: CGFloat) -> some View {
        let counts = groups.map { expanded.contains($0.id) ? $0.records.count : min($0.records.count, limit) }
        let frames = FilingBoardLayout.frames(rowCounts: counts, width: width, gap: gap, minimumColumnWidth: minWidth,
                                              headerHeight: headerHeight, rowHeight: rowHeight,
                                              footerHeights: groups.map { $0.records.count > limit ? rowHeight : 0 })
        return ZStack(alignment: .topLeading) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { offset, group in
                let frame = frames[offset]
                let span = FilingBoardLayout.span(for: frame, width: width, gap: gap, minimumColumnWidth: minWidth)
                card(group, count: counts[offset], span: span)
                    .frame(width: frame.width, height: frame.height, alignment: .top)
                    .background(surface, in: RoundedRectangle(cornerRadius: FilingBoardLayout.cardRadius, style: .continuous))
                    .overlay {
                        if group.topic == nil {
                            RoundedRectangle(cornerRadius: FilingBoardLayout.cardRadius, style: .continuous)
                                .strokeBorder(.secondary.opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .modifier(FilingDropArea(board: boardID) { id, from in
                        guard let record = records.first(where: { $0.id == id }) else { return }
                        transfer(record, from: from, to: group.topic)
                    })
                    #if os(iOS)
                    // Refresh only the affected drop targets when membership
                    // changes. UIKit can otherwise retain a full-card activation
                    // frame on the header after a successful drop.
                    .id(group.records.count)
                    #endif
                    .offset(x: frame.minX, y: frame.minY)
                    .id(group.id)
            }
        }
        .frame(width: width, height: frames.map(\.maxY).max() ?? 0, alignment: .topLeading)
    }

    private func header(_ group: CategoryBoardGroup) -> some View {
        let heading = HStack(spacing: 6) {
            FilingTopicHeading(name: group.name, appearance: group.topic?.appearance, unsorted: group.topic == nil)
            Spacer(minLength: 0)
            if group.topic != nil, !group.records.isEmpty {
                Text("\(group.records.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 13)
        .frame(height: group.records.isEmpty ? headerHeight : headerHeight - FilingBoardLayout.bottomInset)
        .contentShape(Rectangle())

        let show = { openTopic(group.topic?.id) }
        #if os(macOS)
        let control = heading.onTapGesture(count: 2, perform: show)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, show)
            .help("双击查看「\(group.name)」")
        #else
        let control = Button(action: show) { heading }.buttonStyle(.plain)
        #endif
        return control
            .accessibilityLabel(group.name)
            .accessibilityValue(String(group.records.count))
            .accessibilityIdentifier("categoryCard-" + group.id)
            .accessibilityHint("查看分类列表")
    }

    private func card(_ group: CategoryBoardGroup, count: Int, span: Int) -> some View {
        VStack(spacing: 0) {
            header(group)
            if count > 0 {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: span), spacing: 0) {
                    ForEach(group.records.prefix(count)) { record in
                        let source = group.topic?.id
                        FilingBoardRow(title: title(record),
                                       drag: .init(preview: boardID, item: .record(record.id, from: source)),
                                       height: rowHeight, landed: record.id == landed,
                                       selected: record.id == selectedID, completed: record.completed) { open(record) }
                            .id(record.id)
                            #if os(macOS)
                            .contextMenu {
                                if !topics.isEmpty || source != nil {
                                    Menu("移动到") { destinations(record, from: source) }
                                }
                            }
                            #else
                            // A context menu would consume the long press before
                            // a short drag into an adjacent card can begin.
                            .accessibilityActions { destinations(record, from: source) }
                            #endif
                    }
                }
                .padding(.horizontal, 6)
            }
            if group.records.count > limit {
                let active = expanded.contains(group.id)
                Button {
                    withAnimation(motion) {
                        if active { expanded.remove(group.id) } else { expanded.insert(group.id) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(active ? "收起" : "还有 \(group.records.count - limit) 条").font(.subheadline)
                        (active ? NevenActionIcon.up : .down).image(12)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("categoryMore-" + group.id)
            }
        }
    }

    @ViewBuilder private func destinations(_ record: Capture, from source: String?) -> some View {
        if source != nil { Button("待分类") { transfer(record, from: source, to: nil) } }
        ForEach(topics) { topic in
            if topic.smart == nil, topic.id != source {
                Button(topic.name) { transfer(record, from: source, to: topic) }
            }
        }
    }

    @ViewBuilder private var notice: some View {
        if let feedback {
            HStack(spacing: 12) {
                Text(feedback.message).lineLimit(1).truncationMode(.middle)
                if feedback.transfer != nil {
                    Button("撤销") { undo(feedback) }
                        .fontWeight(.semibold)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("categoryMoveUndo")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 18)
            .frame(minHeight: headerHeight)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
            .padding(.horizontal, inset)
            .padding(.bottom, gap)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func transfer(_ record: Capture, from: String?, to target: InboxClassificationItem?) {
        guard from != target?.id else { return }
        guard move(record, from, target?.id) else { showFailure(); return }
        let change = Transfer(record: record, from: from, to: target?.id)
        let result = Feedback(message: target.map { "已移至「\($0.name)」" } ?? "已移回待分类", transfer: change)
        withAnimation(motion) {
            feedback = result
            landed = record.id
        }
        onUndoChange?(Date(), { undo(result) })
    }

    private func undo(_ notice: Feedback) {
        guard notice.id == feedback?.id, let change = notice.transfer else { return }
        guard move(change.record, change.to, change.from) else { showFailure(); return }
        withAnimation(motion) {
            feedback = Feedback(message: "已撤销")
            landed = change.record.id
        }
        onUndoChange?(nil, nil)
    }

    private func showFailure() {
        feedback = Feedback(message: "分类未更改，请检查记录和分类")
        onUndoChange?(nil, nil)
    }
}

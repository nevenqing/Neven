import SwiftUI

/// A live picker. The host owns the current list and the popover lifetime, so
/// changing either row updates the list without dismissing the other row.
struct BrowseFilterPanel: View {
    let category: CaptureCategory
    let sections: [InboxClassificationSection]
    let filter: BrowseFilterSelection
    let accent: Color
    let select: (BrowseFilterSelection) -> Void

    private enum Row: String { case time, topic }
    @State private var expanded: Row?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(macOS)
    private let prefix = "mac"
    private let height: CGFloat = 30
    private let chipInset: CGFloat = 2
    private let labelFont = Font.system(size: 12, weight: .medium)
    private let chipFont = Font.system(size: 13, weight: .medium)
    #else
    private let prefix = "phone"
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 44
    private let chipInset: CGFloat = 8
    private let labelFont = Font.footnote.weight(.medium)
    private let chipFont = Font.subheadline.weight(.medium)
    #endif

    private var overview: [InboxClassificationItem] {
        let options = InboxSmartFilter.timeOptions(for: category, selection: nil)
        let saved = sections.first(where: \.isOverview)?.items.compactMap(\.smart) ?? []
        return (saved.filter(options.contains) + options.filter { !saved.contains($0) })
            .map { .init(id: $0.rawValue, name: $0.title) }
    }

    // Keep user order even in collapsed sections. Bookmark types remain
    // accessible without pushing the user's folders off the first screen.
    private var folders: [InboxClassificationSection] {
        let available = sections.filter { !$0.isOverview && !$0.items.isEmpty }
        return available.filter { $0.id != "collection.types" } + available.filter { $0.id == "collection.types" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row(.time, label: "速览", items: overview, selected: filter.overview?.rawValue)
            Divider()
            row(.topic, label: category == .task ? "项目" : "分类", items: folders.flatMap(\.items), selected: filter.topicID)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .buttonStyle(.plain)
        #if os(macOS)
        .frame(width: 488)
        #else
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        #endif
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ row: Row, label: String, items: [InboxClassificationItem], selected: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).font(labelFont).foregroundStyle(.secondary).fixedSize()
                .frame(height: height).accessibilityAddTraits(.isHeader)
            if expanded == row {
                expandedChoices(row, items: items, selected: selected)
                disclosure(row, label: label)
            } else {
                ViewThatFits(in: .horizontal) {
                    strip(row, items: items, selected: selected).fixedSize()
                    HStack(spacing: 2) {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal) {
                                strip(row, items: items, selected: selected)
                                    .scrollTargetLayout()
                                    .padding(.horizontal, 3)
                            }
                            .scrollIndicators(.hidden)
                            .scrollTargetBehavior(.viewAligned)
                            .frame(height: height)
                            .mask {
                                HStack(spacing: 0) {
                                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 8)
                                    Rectangle()
                                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 10)
                                }
                            }
                            .onChange(of: selected, initial: true) { _, id in
                                // Leave the strip still when the chosen item is already visible.
                                proxy.scrollTo(id ?? "all")
                            }
                        }
                        disclosure(row, label: label)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func strip(_ row: Row, items: [InboxClassificationItem], selected: String?) -> some View {
        HStack(spacing: 5) {
            chip(nil, row, selected).id("all")
            ForEach(items) { item in chip(item, row, selected).id(item.id) }
        }
    }

    private func disclosure(_ row: Row, label: String) -> some View {
        let open = expanded == row
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                expanded = open ? nil : row
            }
        } label: {
            NevenActionIcon.down.image(13)
                .rotationEffect(.degrees(open ? 180 : 0))
                .foregroundStyle(.secondary)
                .frame(width: NevenActionIcon.target, height: height)
                .contentShape(Rectangle())
        }
        .accessibilityLabel((open ? "收起" : "展开全部") + label)
        .accessibilityIdentifier(prefix + "FilterExpand-" + row.rawValue)
    }

    private func expandedChoices(_ row: Row, items: [InboxClassificationItem], selected: String?) -> some View {
        let groups = row == .time ? [] : folders.filter { !$0.isUnfiledSection }
        let top = row == .time ? items : items.filter { $0.smart?.isUnsorted == true }
        let content = VStack(alignment: .leading, spacing: 6) {
            FilterWrap {
                chip(nil, row, selected)
                ForEach(top) { chip($0, row, selected) }
            }
            ForEach(groups) { section in
                if !section.isHeaderless || groups.count > 1 {
                    Text(section.name).font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                }
                FilterWrap {
                    ForEach(section.items) { chip($0, row, selected) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        return ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.frame(height: 240)
        }
        .frame(maxHeight: 240, alignment: .top)
    }

    private func chip(_ item: InboxClassificationItem?, _ row: Row, _ selected: String?) -> some View {
        let active = item?.id == selected
        let label = item?.name ?? "全部"
        let key = (row == .time ? "Time-" : "Project-") + (item?.id ?? "all")
        return Button {
            if row == .time { select(filter.choosingOverview(active ? nil : item?.smart)) }
            else { select(filter.choosingTopic(active ? nil : item?.id)) }
        } label: {
            HStack(spacing: 4) {
                if let item, row == .topic, item.symbol != "folder" || item.appearance?.tint != nil {
                    (item.smart?.sidebarIcon ?? .topic(item.symbol))
                        .glyph(15, selected: active)
                        .foregroundStyle(item.appearance?.tint ?? (active ? accent : .secondary))
                        .accessibilityHidden(true)
                }
                Text(verbatim: label).font(chipFont).lineLimit(expanded == row ? 2 : 1)
            }
            .foregroundStyle(active ? accent : Color.primary)
            .padding(.horizontal, 10)
            .frame(minHeight: height - chipInset)
            .background(active ? accent.opacity(0.13) : Color.primary.opacity(0.045),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .frame(maxWidth: expanded == row ? nil : 168, alignment: .leading)
            .fixedSize(horizontal: expanded != row, vertical: true)
            .frame(minHeight: height)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(prefix + key)
        #if os(macOS)
        .help(label)
        #endif
    }
}

/// Use the natural width of Chinese names, constraining only a single very long label.
private struct FilterWrap: Layout {
    private func arrangement(_ width: CGFloat, _ subviews: Subviews) -> ([CGRect], CGFloat) {
        var x: CGFloat = 0, bottom: CGFloat = 0, y: CGFloat = 0
        var rects: [CGRect] = []
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(.init(width: width, height: nil)) }
            if x > 0 && x + size.width > width { x = 0; y = bottom + 3 }
            rects.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + 5
            bottom = max(bottom, y + size.height)
        }
        return (rects, bottom)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320
        return CGSize(width: width, height: arrangement(width, subviews).1)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rects = arrangement(bounds.width, subviews).0
        for (view, rect) in zip(subviews, rects) {
            view.place(at: .init(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY), proposal: .init(rect.size))
        }
    }
}

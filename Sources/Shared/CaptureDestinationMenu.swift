import SwiftUI

/// Only the draft's destination changes. Do not recreate or refocus the text editor.
struct CaptureDestinationMenu: View {
    let category: CaptureCategory
    let topics: [InboxClassificationItem]
    @Binding var selection: String?
    @Binding var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var key: String { "entry.recentTopics." + category.unified.rawValue }
    private var current: InboxClassificationItem? { topics.first { $0.id == selection } }
    private var recent: [InboxClassificationItem] {
        let ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        var chosen = [InboxClassificationItem]()
        if let current { chosen.append(current) }
        for id in ids where id != current?.id {
            if let topic = topics.first(where: { $0.id == id }) { chosen.append(topic) }
        }
        for topic in topics where chosen.count < 4 && !chosen.contains(where: { $0.id == topic.id }) {
            chosen.append(topic)
        }
        return Array(chosen.prefix(4))
    }

    private func choose(_ item: InboxClassificationItem?) {
        if let id = item?.id {
            let previous = UserDefaults.standard.stringArray(forKey: key) ?? []
            UserDefaults.standard.set([id] + previous.filter { $0 != id }.prefix(3), forKey: key)
        }
        selection = item?.id
        toggle()
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.19)) { expanded.toggle() }
    }

    #if os(macOS)
    private let height: CGFloat = 26
    #else
    private let height: CGFloat = 44
    #endif

    private func choice(_ item: InboxClassificationItem?, compact: Bool = false) -> some View {
        let name = item?.name ?? "待分类"
        let selected = item?.id == current?.id
        let tint = item?.appearance?.tint ?? (item == nil ? Color.secondary : .accentColor)
        return Button {
            if compact { toggle() } else { choose(item) }
        } label: {
            HStack(spacing: 4) {
                SidebarIcon.topic(item?.symbol ?? "tray")
                    .glyph(CGFloat(NevenActionIcon.menuSide), selected: selected)
                    .foregroundStyle(tint)
                Text(name).lineLimit(1).truncationMode(.tail).frame(maxWidth: 88)
                    .foregroundStyle(compact || selected ? tint : .primary)
                if selected && !compact { NevenActionIcon.check.image(14).accessibilityHidden(true) }
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, compact ? 5 : 8)
            .frame(height: height - (compact ? 0 : 6))
            .background(tint.opacity(!compact && selected ? 0.13 : 0), in: Capsule())
            .frame(minHeight: height).contentShape(Rectangle())
        }
        .disabled(compact && topics.isEmpty)
        .accessibilityLabel(compact ? "切换分类" : name)
        .accessibilityValue(compact ? name : "")
        .accessibilityAddTraits(!compact && selected ? .isSelected : [])
        .help(compact ? "保存至「" + name + "」" : name)
    }

    private var choices: some View {
        HStack(spacing: 2) {
            choice(nil)
            ForEach(recent) { topic in choice(topic) }
        }
    }

    var body: some View {
        Group {
            if expanded {
                HStack(spacing: 3) {
                    Button(action: toggle) {
                        NevenActionIcon.back.control(target: height)
                    }.accessibilityLabel("收起分类")
                    Menu {
                        Button { choose(nil) } label: { (current == nil ? NevenActionIcon.check : .tray).label("待分类") }
                        ForEach(topics) { item in
                            Button { choose(item) } label: {
                                Label {
                                    Text(item.name)
                                } icon: {
                                    if current?.id == item.id {
                                        NevenActionIcon.check.image(NevenActionIcon.menuSide)
                                    } else {
                                        NevenActionIcon.named(item.symbol, size: NevenActionIcon.menuSide)
                                    }
                                }
                            }
                        }
                    } label: {
                        Text("全部").font(.callout).frame(minWidth: height, minHeight: height)
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton).fixedSize()
                    #endif
                    #if os(macOS)
                    ScrollView(.horizontal, showsIndicators: false) { choices }
                        .frame(height: height)
                    #else
                    choices
                    #endif
                }
            } else {
                choice(current, compact: true)
            }
        }
        .buttonStyle(.plain)
        .onChange(of: category) { expanded = false }
    }
}

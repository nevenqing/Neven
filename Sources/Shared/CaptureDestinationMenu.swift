import SwiftUI

/// Keep the visible destination and the checked menu item tied to the same draft.
struct CaptureDestinationMenu: View {
    let category: CaptureCategory
    let topics: [InboxClassificationItem]
    @Binding var selection: String?

    var body: some View {
        let fallback = category == .task ? "未分类" : "待整理"
        let current = topics.first { $0.id == selection }
        let name = current?.name ?? fallback
        let label = HStack(spacing: 4) {
            Image(systemName: "folder")
            Text(name)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: 88, alignment: .leading)
        }
        #if os(macOS)
        .padding(.horizontal, 5).frame(minHeight: 26)
        .foregroundStyle(current == nil ? SuishouTheme.workspaceSecondaryText : SuishouTheme.workspaceUpcoming)
        #else
        .padding(.horizontal, 8).frame(minHeight: 44)
        .foregroundStyle(current == nil ? PhonePalette.icon : PhonePalette.accent)
        #endif
        .contentShape(Rectangle())

        if topics.isEmpty {
            label.accessibilityElement(children: .ignore).accessibilityLabel(name)
        } else {
            Menu {
                option(fallback, id: nil, selected: current == nil)
                ForEach(topics) { topic in
                    option(topic.name, id: topic.id, selected: topic.id == current?.id)
                }
            } label: {
                label
            }
            #if os(macOS)
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .tint(current == nil ? SuishouTheme.workspaceSecondaryText : SuishouTheme.workspaceUpcoming)
            .help("保存至「" + name + "」")
            #endif
            .accessibilityLabel("切换分类")
            .accessibilityValue(name)
        }
    }

    private func option(_ name: String, id: String?, selected: Bool) -> some View {
        Button { selection = id } label: {
            if selected {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

import SwiftUI

extension TopicAppearance {
    static let colors: [(key: String, name: String, tint: Color)] = [
        ("default", "默认", .secondary), ("blue", "蓝色", .blue), ("indigo", "靛蓝", .indigo),
        ("purple", "紫色", .purple), ("pink", "粉色", .pink), ("red", "红色", .red),
        ("orange", "橙色", .orange), ("green", "绿色", .green), ("teal", "青色", .teal)
    ]
    static let symbols = [
        ("folder", "文件夹"), ("briefcase", "工作"), ("house", "家庭"), ("book", "阅读"),
        ("lightbulb", "灵感"), ("star", "星标"), ("heart", "爱心"), ("flag", "目标"),
        ("cart", "购物"), ("film", "电影"), ("music.note", "音乐"), ("gamecontroller", "游戏"),
        ("camera", "摄影"), ("airplane", "出行"), ("leaf", "自然"), ("fork.knife", "美食"),
        ("graduationcap", "学习"), ("figure.run", "运动"), ("building.2", "办公"), ("megaphone", "推广"),
        ("chart.bar", "数据"), ("desktopcomputer", "电脑"), ("hammer", "工具"), ("person.2", "团队")
    ]
    var tint: Color? { color == "default" ? nil : Self.colors.first { $0.key == color }?.tint }
}

struct TopicAppearancePicker: View {
    @Binding var look: TopicAppearance
    #if os(iOS)
    private let size: CGFloat = 44
    #else
    private let size: CGFloat = 32
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label {
                    Text("图标与颜色")
                } icon: {
                    SidebarIcon.topic(look.icon).glyph(CGFloat(NevenActionIcon.side), selected: true)
                }.foregroundStyle(look.tint ?? Color.primary)
                Spacer()
                Button("恢复默认") { look = .init() }.disabled(look.isDefault)
                    .buttonStyle(.borderless)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: 2)], spacing: 2) {
                ForEach(TopicAppearance.colors, id: \.key) { choice in
                    Button { look.color = choice.key } label: {
                        Circle().fill(choice.tint).frame(width: size * 0.58, height: size * 0.58)
                            .overlay {
                                if choice.key == "default" {
                                    Capsule().fill(.white).frame(width: size * 0.3, height: 2)
                                }
                            }
                            .padding(3).overlay(Circle().stroke(choice.tint, lineWidth: look.color == choice.key ? 2 : 0))
                            .frame(width: size, height: size).contentShape(Rectangle())
                    }
                    .accessibilityLabel(choice.name)
                    .accessibilityAddTraits(look.color == choice.key ? .isSelected : [])
                }
            }
            Divider()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: 2)], spacing: 3) {
                ForEach(TopicAppearance.symbols, id: \.0) { symbol, name in
                    Button { look.icon = symbol } label: {
                        SidebarIcon.topic(symbol).glyph(CGFloat(NevenActionIcon.side), selected: look.icon == symbol)
                            .foregroundStyle(look.tint ?? Color.primary)
                            .frame(width: size, height: size)
                            .background((look.tint ?? .accentColor).opacity(look.icon == symbol ? 0.16 : 0),
                                        in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(look.icon == symbol ? .isSelected : [])
                }
            }
        }.buttonStyle(.plain)
    }
}

struct EditTopicAppearance: View {
    let item: InboxClassificationItem
    let save: (TopicAppearance) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false
    @State private var look: TopicAppearance

    init(item: InboxClassificationItem, save: @escaping (TopicAppearance) -> Bool) {
        self.item = item
        self.save = save
        _look = State(initialValue: item.appearance ?? .init())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Text(item.name).font(.headline).lineLimit(1)
                Spacer()
                Button("完成") {
                    if save(look) { dismiss() } else { failed = true }
                }.keyboardShortcut(.defaultAction)
            }
            if failed { Text("未能保存，请重新打开分类再试。").font(.caption).foregroundStyle(.red) }
            #if os(iOS)
            ScrollView { TopicAppearancePicker(look: $look) }
            #else
            TopicAppearancePicker(look: $look)
            #endif
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 360)
        #else
        .presentationDetents([.height(500), .large])
        #endif
    }
}

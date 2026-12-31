import SwiftUI

extension TopicAppearance {
    static let colors: [(key: String, name: String, tint: Color)] = [
        ("default", "默认", .secondary), ("blue", "蓝色", .blue), ("indigo", "靛蓝", .indigo),
        ("purple", "紫色", .purple), ("pink", "粉色", .pink), ("red", "红色", .red),
        ("orange", "橙色", .orange), ("green", "绿色", .green), ("teal", "青色", .teal)
    ]
    // Keep related choices together even when the phone grid wraps.
    static let symbols = [
        ("folder", "文件夹"), ("briefcase", "工作"), ("house", "家庭"),
        ("book", "阅读"), ("lightbulb", "灵感"), ("star", "星标"),
        ("heart", "爱心"), ("flag", "目标"), ("tag", "标签"),

        ("building.2", "办公"), ("person.2", "团队"), ("bubble.left.and.bubble.right", "沟通"),
        ("megaphone", "推广"), ("chart.bar", "数据"), ("desktopcomputer", "电脑"),
        ("terminal", "开发"), ("hammer", "工具"), ("calendar", "日程"),

        ("graduationcap", "学习"), ("square.and.pencil", "写作"), ("paintpalette", "设计"),
        ("camera", "摄影"), ("film", "电影"), ("music.note", "音乐"),
        ("mic", "播客"), ("globe", "网络"), ("link", "链接"),

        ("cart", "购物"), ("creditcard", "财务"), ("gift", "礼物"),
        ("birthday.cake", "生日"), ("fork.knife", "美食"), ("cup.and.saucer", "咖啡"),
        ("pawprint", "宠物"), ("cross.case", "医疗"), ("gamecontroller", "游戏"),

        ("airplane", "出行"), ("car", "汽车"), ("map", "地图"),
        ("suitcase", "行李"), ("tent", "露营"), ("leaf", "自然"),
        ("bicycle", "骑行"), ("figure.run", "运动"), ("dumbbell", "健身")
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
                        .foregroundStyle(look.tint ?? Color.primary)
                }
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
                    let selected = look.icon == symbol
                    Button { look.icon = symbol } label: {
                        SidebarIcon.topic(symbol).glyph(CGFloat(NevenActionIcon.side), selected: selected)
                            .foregroundStyle(selected ? (look.tint ?? Color.primary) : Color.primary.opacity(0.68))
                            .frame(width: size, height: size)
                            .background((look.tint ?? .accentColor).opacity(selected ? 0.16 : 0),
                                        in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                    }
                    .help(name)
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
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
        .presentationDetents([.height(570), .large])
        #endif
    }
}

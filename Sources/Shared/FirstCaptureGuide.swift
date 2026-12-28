import SwiftUI

extension CaptureCategory {
    var firstCaptureHint: String {
        switch self {
        case .idea, .memo: "记下想法、灵感和讨论"
        case .task: "记下接下来要做的事"
        case .collection: "收藏网页、图片和文件"
        }
    }
}

/// A genuine empty workspace, not a sample library. All three entry points
/// use the corresponding production editor and keep its draft and permissions.
struct FirstCaptureGuide: View {
    static let finishedKey = "workspace.firstCapture.finished"
    let create: (CaptureCategory) -> Void
    let ask: () -> Void
    let explore: () -> Void

    #if os(macOS)
    private let heading = Font.system(size: 21, weight: .semibold)
    private let itemFont = Font.system(size: 14, weight: .medium)
    private let caption = Font.system(size: 12)
    private let rowHeight: CGFloat = 50
    #else
    private let heading = Font.title2.weight(.semibold)
    private let itemFont = Font.body.weight(.medium)
    private let caption = Font.footnote
    private let rowHeight: CGFloat = 58
    #endif

    var body: some View {
        VStack(spacing: 0) {
            BrandMark().frame(width: 43, height: 43).padding(.bottom, 7)
            Text("随手记下，随时找回").font(heading)
                .accessibilityAddTraits(.isHeader)
            Text("无需登录，记录保存在本机").font(caption)
                .foregroundStyle(.secondary).padding(.top, 5).padding(.bottom, 18)
            VStack(spacing: 2) {
                ForEach([CaptureCategory.idea, .task, .collection]) { category in
                    row(name: category == .idea ? "写笔记" : category == .task ? "添加任务" : "添加收藏",
                        hint: category.firstCaptureHint, id: category.rawValue,
                        action: { create(category) }) {
                        category.moduleGlyph.glyph(20).foregroundStyle(.tint)
                    }
                }
                row(name: "试问 AI", hint: "看看怎样从记录里找答案", id: "ai", action: ask) {
                    AIEyeGlyph(size: 23)
                }
            }
            .padding(6)
            #if os(iOS)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 18))
            #endif
            Button("设置与使用指引", action: explore)
                .font(.callout).buttonStyle(.plain).foregroundStyle(.tint)
                .frame(minHeight: NevenActionIcon.target).padding(.top, 12)
                .accessibilityIdentifier("welcomeExplore")
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 336)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("firstCaptureGuide")
    }

    private func row<Icon: View>(name: String, hint: String, id: String,
                                 action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon().frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(itemFont)
                    Text(hint).font(caption).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                NevenActionIcon.forward.image(12).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .frame(minHeight: rowHeight).contentShape(Rectangle())
        }
        .buttonStyle(GuideActionStyle())
        .accessibilityLabel(name).accessibilityHint(hint)
        .accessibilityIdentifier("welcome-" + id)
    }

    private struct GuideActionStyle: ButtonStyle {
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background(Color.primary.opacity(configuration.isPressed ? 0.09 : hovering ? 0.05 : 0),
                            in: RoundedRectangle(cornerRadius: 10))
                .onHover { hovering = $0 }
        }
    }
}

import SwiftUI

enum RecordEditorLayout {
    static let title = Font.system(size: 20, weight: .semibold)
    static let maxWidth: CGFloat = 720
    static let top: CGFloat = 16
    static let paragraphGap: CGFloat = 12

    static func inset(for width: CGFloat) -> CGFloat {
        min(24, max(16, floor(width * 0.06)))
    }

    static func textWidth(in width: CGFloat) -> CGFloat {
        min(maxWidth, max(1, width - 2 * inset(for: width)))
    }

    // Let a portrait screenshot use the reading column, even when it needs
    // a little vertical scrolling. Keep galleries and videos within one page.
    static func mediaBounds(for attachment: CaptureAttachment?, width: CGFloat, viewport: CGFloat) -> CGSize {
        let singleImage: Bool
        switch attachment {
        case .image: singleImage = true
        case .files(let files): singleImage = files.count == 1 && AttachmentFileKind(files[0]) == .image
        case nil: singleImage = false
        }
        let height = singleImage ? min(width * 2.4, viewport * 1.5) : min(width, viewport * 0.75)
        return CGSize(width: floor(width), height: max(90, floor(height)))
    }
}

struct RecordEditorTimestamp: View {
    let date: Date

    var body: some View {
        let full = Text(date, format: .dateTime.year().month().day().hour().minute())
        ViewThatFits(in: .horizontal) {
            full.fixedSize()
            Text(date, format: .dateTime.month().day().hour().minute()).fixedSize()
            Text(date, format: .dateTime.month().day()).fixedSize()
            NevenActionIcon.clock.image(15)
        }
        .lineLimit(1)
        .font(.system(size: 12)).monospacedDigit()
        .foregroundStyle(RecordTimeColor.metadata)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("最后编辑时间")
        .accessibilityValue(full)
        .help(full)
    }
}

private enum RecordEditorInactive: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var recordEditorInactive: Bool {
        get { self[RecordEditorInactive.self] }
        set { self[RecordEditorInactive.self] = newValue }
    }
}

/// Keep the commands tied to the active document, even in global search.
struct RecordEditorToolbar<Metadata: View>: View {
    @Environment(\.recordEditorInactive) private var inactive
    let category: CaptureCategory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var hovering = false
    var compact = false
    var editing = false
    var busy = false
    var originalInput: String? = nil
    var handOffTask: ((_ configure: Bool) -> Void)? = nil
    let format: (TaskMarkdownEditingSession.Format) -> Void
    let attach: () -> Void
    let convert: (CaptureCategory) -> Void
    let close: () -> Void
    @ViewBuilder var metadata: () -> Metadata

    var body: some View {
        GeometryReader { area in
            let width = area.size.width
            let showTools = editing || hovering || voiceOver
            let hasChecklist = showTools && width >= (compact ? 328 : 296)
            let hasTable = showTools && width >= (compact ? 364 : 332)
            HStack(spacing: NevenActionIcon.spacing) {
                if compact { icon(.back, "返回记录列表", action: close).keyboardShortcut(.cancelAction) }
                metadata()
                Spacer(minLength: 2)
                Group {
                    if hasChecklist {
                        icon(.checklist, "插入待办清单") { format(.checklist) }
                            .accessibilityIdentifier("recordEditorChecklist")
                    }
                    if hasTable {
                        icon(.table, "插入表格") { format(.table) }
                            .accessibilityIdentifier("recordEditorTable")
                    }
                    // Expand to the left so the menu under the pointer stays put.
                    formatMenu(checklist: !hasChecklist, table: !hasTable)
                    icon(.attachment, "添加附件", action: attach)
                        .accessibilityIdentifier("recordAddAttachment")
                    moreMenu
                }
                .disabled(busy)
                if !compact {
                    icon(.close, "关闭详情", action: close)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("recordEditorClose")
                }
            }
            .font(.system(size: 14))
            .foregroundStyle(SuishouTheme.workspaceSecondaryText)
            .buttonStyle(WorkspaceControlStyle())
            .padding(.leading, compact || category == .task ? 10 : RecordEditorLayout.inset(for: width))
            .padding(.trailing, 10)
            .frame(height: 44)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showTools)
        }
        .frame(height: 44)
        .disabled(inactive)
        .background(SuishouTheme.paper)
        .accessibilityIdentifier("recordEditorToolbar")
        Rectangle().fill(SuishouTheme.workspaceSeparator).frame(height: 0.5)
    }

    private func icon(_ symbol: NevenActionIcon, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            symbol.control()
        }
        .accessibilityLabel(label).help(label)
    }

    private func formatMenu(checklist: Bool, table: Bool) -> some View {
        Menu {
            NevenActionIcon.title.button("标题") { format(.title) }
            NevenActionIcon.heading.button("小标题") { format(.heading) }
            NevenActionIcon.paragraph.button("正文") { format(.body) }
            Divider()
            NevenActionIcon.bold.button("加粗") { format(.bold) }
            NevenActionIcon.list.button("项目符号") { format(.bullets) }
            if checklist { Button { format(.checklist) } label: { NevenActionIcon.checklist.label("插入待办清单") } }
            if table { Button { format(.table) } label: { NevenActionIcon.table.label("插入表格") } }
            Divider()
            NevenActionIcon.source.button("切换 Markdown 源码与排版") { format(.source) }
        } label: {
            NevenActionIcon.format.control()
        }
        .workspaceIconMenu()
        .accessibilityLabel("文本格式").help("文本格式")
        .accessibilityIdentifier("recordEditorFormat")
    }

    private var moreMenu: some View {
        Menu {
            if category == .task, let handOffTask, let target = AITaskTarget.selected() {
                NevenActionIcon.terminal.button(target.action) { handOffTask(false) }
                    .accessibilityIdentifier("recordEditorCodex")
                if target == .codex {
                    NevenActionIcon.adjust.button("Codex 选项…") { handOffTask(true) }
                        .accessibilityIdentifier("recordEditorCodexOptions")
                }
                Divider()
            }
            if let originalInput {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(originalInput, forType: .string)
                } label: { NevenActionIcon.copy.label(category == .idea ? "复制原始转写" : "复制原始输入") }
                Divider()
            }
            ForEach(CaptureCategory.filingDestinations.filter { $0 != category }) { target in
                Button { convert(target) } label: { target.moduleGlyph.label("转为" + target.label, size: 16) }
            }
        } label: {
            NevenActionIcon.more.control()
        }
        .workspaceIconMenu()
        .accessibilityLabel(category.label + "操作").help("更多操作")
        .accessibilityIdentifier("recordEditorMore")
    }
}

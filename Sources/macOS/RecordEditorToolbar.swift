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
}

struct RecordEditorTimestamp: View {
    let date: Date

    var body: some View {
        let full = Text(date, format: .dateTime.year().month().day().hour().minute())
        ViewThatFits(in: .horizontal) {
            full.fixedSize()
            Text(date, format: .dateTime.month().day().hour().minute()).fixedSize()
            Text(date, format: .dateTime.month().day()).fixedSize()
            Image(systemName: "clock")
        }
        .lineLimit(1)
        .font(.system(size: 12)).monospacedDigit()
        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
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
    var compact = false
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
            let hasChecklist = width >= (compact ? 328 : 296)
            let hasTable = width >= (compact ? 364 : 332)
            HStack(spacing: 2) {
                if compact { icon("chevron.left", "返回记录列表", action: close).keyboardShortcut(.cancelAction) }
                metadata()
                Spacer(minLength: 2)
                Group {
                    formatMenu(checklist: !hasChecklist, table: !hasTable)
                    if hasChecklist {
                        icon("checklist", "插入待办清单") { format(.checklist) }
                            .accessibilityIdentifier("recordEditorChecklist")
                    }
                    if hasTable {
                        icon("tablecells", "插入表格") { format(.table) }
                            .accessibilityIdentifier("recordEditorTable")
                    }
                    icon("paperclip", "添加附件", action: attach)
                        .accessibilityIdentifier("recordAddAttachment")
                    moreMenu
                }
                .disabled(busy)
                if !compact {
                    icon("xmark", "关闭详情", action: close)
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
        }
        .frame(height: 44)
        .disabled(inactive)
        .background(SuishouTheme.paper)
        .accessibilityIdentifier("recordEditorToolbar")
        Rectangle().fill(SuishouTheme.workspaceSeparator).frame(height: 0.5)
    }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 28, height: 28)
        }
        .accessibilityLabel(label).help(label)
    }

    private func formatMenu(checklist: Bool, table: Bool) -> some View {
        Menu {
            Button("标题") { format(.title) }
            Button("小标题") { format(.heading) }
            Button("正文") { format(.body) }
            Divider()
            Button("加粗") { format(.bold) }
            Button("项目符号") { format(.bullets) }
            if checklist { Button("插入待办清单") { format(.checklist) } }
            if table { Button("插入表格") { format(.table) } }
            Divider()
            Button("切换 Markdown 源码与排版") { format(.source) }
        } label: {
            Image(systemName: "textformat").frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(SuishouTheme.workspaceSecondaryText)
        .accessibilityLabel("文本格式").help("文本格式")
        .accessibilityIdentifier("recordEditorFormat")
    }

    private var moreMenu: some View {
        Menu {
            if category == .task, let handOffTask {
                Button("交给 Codex", systemImage: "terminal") { handOffTask(false) }
                    .accessibilityIdentifier("recordEditorCodex")
                Button("Codex 选项…", systemImage: "slider.horizontal.3") { handOffTask(true) }
                    .accessibilityIdentifier("recordEditorCodexOptions")
                Divider()
            }
            if let originalInput {
                Button("复制原始输入", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(originalInput, forType: .string)
                }
                Divider()
            }
            ForEach(CaptureCategory.filingDestinations.filter { $0 != category }) { target in
                Button("转为" + target.label, systemImage: target.symbol) { convert(target) }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(SuishouTheme.workspaceSecondaryText)
        .accessibilityLabel(category.label + "操作").help("更多操作")
        .accessibilityIdentifier("recordEditorMore")
    }
}

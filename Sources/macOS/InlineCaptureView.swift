import AppKit
import SwiftUI

/// The same destination is active before and after the editor opens. Only
/// Finder files belong here; ordinary text and web URLs stay with NSTextView.
extension View {
    func inlineFileDrop(_ receive: @escaping ([URL]) -> Void) -> some View {
        modifier(InlineFileDrop(receive: receive))
    }
}

private struct InlineFileDrop: ViewModifier {
    let receive: ([URL]) -> Void
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(SuishouTheme.accent, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
                receive(urls)
                return true
            } isTargeted: { targeted = $0 }
    }
}

struct InlineSubmitButton: View {
    let enabled: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? Color.white : SuishouTheme.muted)
                .frame(width: 23, height: 23)
                .background(enabled ? SuishouTheme.accent : SuishouTheme.muted.opacity(0.13), in: Circle())
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

@MainActor
struct InlineCaptureView: View {
    @ObservedObject var controller: QuickCaptureController
    let category: CaptureCategory
    let focusID: UUID
    let dismiss: () -> Void
    let onSaved: (Capture, Bool) -> Void
    var showDetail = true

    @State private var input = InlineMarkdownInput()

    private var canSave: Bool { controller.hasDraft && !controller.selectingAttachments }
    private var placeholder: String {
        switch category {
        case .task: "准备做什么？"
        case .idea, .memo: "写下笔记…"
        case .collection: "粘贴或拖入…"
        }
    }

    var body: some View {
        let deadline = controller.visibleDeadline
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            CaptureTextEditor(
                text: $controller.draft,
                highlight: deadline.map { NSRange($0.range, in: controller.draft) },
                save: { submit() },
                cancel: {
                    if controller.showingDatePicker { controller.showingDatePicker = false }
                    else { dismiss() }
                },
                dismissDeadline: controller.dismissDeadline(at:),
                supportsMarkdown: true,
                placeholder: placeholder, fontSize: 14, verticalInset: 8,
                editDeadline: { controller.showingDatePicker = true },
                inlineCategory: category, focusID: focusID, heightRange: 50...146,
                onEditorReady: { input.editor = $0 },
                receiveItems: controller.pasteItems
            )
            .frame(minWidth: 0, maxWidth: .infinity)
            .accessibilityLabel("输入" + category.label)
            .accessibilityIdentifier("inlineCaptureEditor")

            if let attachment = controller.attachment { attachments(attachment) }
            if let link = controller.previewLink {
                EntryLinkCard(url: link).id(link).padding(.horizontal, 8)
            }
            if let error = controller.error {
                Text(error).font(.caption).foregroundStyle(SuishouTheme.overdue)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12)
            }
            toolbar(deadline: deadline)
        }
        .foregroundStyle(SuishouTheme.ink)
        .tint(SuishouTheme.accent)
        .background(SuishouTheme.workspaceEntry, in: shape)
        .overlay { shape.strokeBorder(SuishouTheme.accent.opacity(0.35)).allowsHitTesting(false) }
        .inlineFileDrop { urls in
            controller.pasteFiles(urls)
            input.focus()
        }
        .onInlineClickOutside {
            guard !controller.showingDatePicker, input.editor?.hasMarkedText() != true else { return }
            dismiss()
        }
        .onChange(of: controller.selectingAttachments) { _, busy in
            if !busy { input.focus() }
        }
        .onChange(of: controller.showingDatePicker) { _, open in
            if !open { input.focus() }
        }
        .onDisappear { controller.showingDatePicker = false }
    }

    private func submit(openDetail: Bool = false) {
        guard canSave, !controller.showingDatePicker, input.editor?.hasMarkedText() != true,
              let saved = controller.saveDraft() else { return }
        onSaved(saved, openDetail)
        if category == .task && !openDetail { input.focus() }
    }

    private func toolbar(deadline: CaptureClassifier.DeadlineMatch?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                editingTools(deadline: deadline)
                filingTools
            }
            VStack(alignment: .leading, spacing: 2) {
                if category != .collection {
                    HStack(spacing: 2) { editingTools(deadline: deadline) }
                }
                filingTools
            }
        }
        .buttonStyle(WorkspaceControlStyle())
        .foregroundStyle(SuishouTheme.workspaceSecondaryText)
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 8).padding(.bottom, 7)
    }

    @ViewBuilder
    private func editingTools(deadline: CaptureClassifier.DeadlineMatch?) -> some View {
        if category == .task { dateControl(deadline) }
        if category != .collection { formatMenu }
        if category.unified == .idea {
            tool("checklist", "待办清单") { input.setLinePrefix("- [ ] ") }
        }
    }

    private var filingTools: some View {
        HStack(spacing: 2) {
            if controller.selectingAttachments {
                ProgressView().controlSize(.small).frame(width: 26, height: 26)
            } else {
                tool("paperclip", "添加附件", action: controller.addAttachments)
            }
            if !controller.destinations.isEmpty { folderMenu }
            Spacer(minLength: 0)
            if showDetail {
                tool("arrow.up.left.and.arrow.down.right", "保存并在详情中继续编辑") {
                    submit(openDetail: true)
                }
                .accessibilityIdentifier("inlineCaptureOpenDetail")
                .disabled(!canSave)
                .opacity(canSave ? 1 : 0.4)
            }
            InlineSubmitButton(enabled: canSave, help: category.unified == .idea ? "保存（⌘↩）" : "保存（↩ 或 ⌘↩）") {
                submit()
            }
            .accessibilityIdentifier("inlineCaptureSave")
        }
    }

    private func tool(_ icon: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 26, height: 26) }
            .accessibilityLabel(help).help(help)
    }

    private var formatMenu: some View {
        Menu {
            Button("小标题") { input.setLinePrefix("## ") }
            Button("加粗") { input.bold() }
            Button("项目符号") { input.setLinePrefix("- ") }
            if category == .task {
                Button("待办清单") { input.setLinePrefix("- [ ] ") }
            }
        } label: {
            Image(systemName: "textformat").frame(width: 26, height: 26)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(SuishouTheme.workspaceSecondaryText)
        .accessibilityLabel("文本格式").help("文本格式")
    }

    private var folderMenu: some View {
        let fallback = category == .task ? "未分类" : "待整理"
        let name = controller.destinations.first(where: { $0.id == controller.destinationID })?.name
        return Menu {
            Picker("保存位置", selection: $controller.destinationID) {
                Text(fallback).tag(nil as String?)
                ForEach(controller.destinations) { topic in Text(topic.name).tag(Optional(topic.id)) }
            }
        } label: {
            Image(systemName: name == nil ? "folder" : "folder.fill")
                .foregroundStyle(name == nil ? SuishouTheme.workspaceSecondaryText : SuishouTheme.workspaceUpcoming)
                .frame(width: 26, height: 26)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("保存位置").accessibilityValue(name ?? fallback)
        .help("保存至「" + (name ?? fallback) + "」")
    }

    private func dateControl(_ inferred: CaptureClassifier.DeadlineMatch?) -> some View {
        let schedule = TaskSchedule(date: inferred?.date ?? controller.calendarDate,
                                    precision: inferred?.precision ?? controller.datePrecision ?? .allDay,
                                    recurrence: controller.taskRecurrence ?? inferred?.recurrence(in: controller.draft))
        let date = schedule.label
        let summary = [date, schedule.recurrence?.label].compactMap { $0 }.joined(separator: "，")
        return Button { controller.showingDatePicker.toggle() } label: {
            HStack(spacing: 0) {
                Image(systemName: schedule.recurrence == nil ? "calendar" : "repeat")
                    .frame(width: 26, height: 26)
                if let date {
                    ViewThatFits(in: .horizontal) {
                        Text(date).font(.system(size: 12)).fixedSize().padding(.trailing, 4)
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
            }
            .foregroundStyle(date == nil ? SuishouTheme.workspaceSecondaryText : SuishouTheme.workspaceUpcoming)
        }
        .accessibilityLabel("设置日期和重复").accessibilityValue(summary)
        .accessibilityIdentifier("inlineCaptureDate")
        .help(summary.isEmpty ? "设置日期和重复" : summary)
        .popover(isPresented: $controller.showingDatePicker, arrowEdge: .bottom) {
            TaskDatePicker(schedule: schedule) { selected in
                controller.setTaskSchedule(selected)
                controller.showingDatePicker = false
            }.buttonStyle(.automatic)
        }
    }

    private func attachments(_ attachment: CaptureAttachment) -> some View {
        let items: [CaptureAttachment]
        switch attachment {
        case .image: items = [attachment]
        case .files(let urls): items = urls.map { .files([$0]) }
        }
        return GeometryReader { proxy in
            // Keep the remove button reachable alongside even the longest file name.
            let available = max(60, min(146, proxy.size.width - 30))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        HStack(spacing: 2) {
                            AttachmentPreview(attachment: item, mediaBounds: CGSize(width: 60, height: 42))
                                .frame(maxWidth: available)
                            Button { controller.removeAttachment(at: index) } label: {
                                Image(systemName: "xmark.circle.fill").frame(width: 22, height: 24)
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .disabled(controller.selectingAttachments)
                            .help("移除附件 " + item.title).accessibilityLabel("移除附件 " + item.title)
                        }
                        .padding(3)
                        .background(SuishouTheme.panel, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }
        .frame(height: 50)
        .padding(.horizontal, 8)
    }
}

/// Use the field's own editing and undo machinery. Menu actions need the
/// original selection even while the menu has temporarily taken focus.
@MainActor
private final class InlineMarkdownInput {
    weak var editor: NSTextView?

    func focus() {
        guard let editor, let window = editor.window, window.attachedSheet == nil else { return }
        window.makeFirstResponder(editor)
    }

    func bold() {
        guard let editor, !editor.hasMarkedText() else { return }
        focus()
        let range = editor.selectedRange()
        let value = (editor.string as NSString).substring(with: range)
        editor.insertText("**" + value + "**", replacementRange: range)
        editor.setSelectedRange(NSRange(location: range.location + 2, length: range.length))
    }

    func setLinePrefix(_ prefix: String) {
        guard let editor, !editor.hasMarkedText() else { return }
        focus()
        let text = editor.string as NSString
        let selection = editor.selectedRange()
        let range = text.lineRange(for: selection)
        let original = text.substring(with: range)
        var lines = original.components(separatedBy: "\n")
        if original.hasSuffix("\n") { lines.removeLast() }
        let clear = lines.allSatisfy { $0.hasPrefix(prefix) }
        let updated = lines.map { line -> String in
            if clear { return String(line.dropFirst(prefix.count)) }
            return prefix + line.replacingOccurrences(of: #"^(?:#{1,6}|[-+*](?: \[[ xX]\])?|[0-9]+[.)])\s+"#,
                                                      with: "", options: .regularExpression)
        }
        let replacement = updated.joined(separator: "\n") + (original.hasSuffix("\n") ? "\n" : "")
        editor.insertText(replacement, replacementRange: range)
        let next: NSRange
        if selection.length == 0 {
            let delta = replacement.utf16.count - range.length
            next = NSRange(location: max(range.location, selection.location + delta), length: 0)
        } else {
            next = NSRange(location: range.location, length: replacement.utf16.count)
        }
        editor.setSelectedRange(next)
        editor.scrollRangeToVisible(next)
    }
}
